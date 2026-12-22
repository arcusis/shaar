// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/history/shaar_history.h"

#include <cstdint>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/functional/callback.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/memory/raw_ptr.h"
#include "base/run_loop.h"
#include "base/task/cancelable_task_tracker.h"
#include "base/test/bind.h"
#include "base/time/time.h"
#include "base/values.h"
#include "chrome/browser/history/history_service_factory.h"
#include "chrome/browser/shaar/engine/shaar_module_registry.h"
#include "chrome/test/base/testing_profile.h"
#include "components/history/core/browser/history_service.h"
#include "components/history/core/browser/history_types.h"
#include "components/history/core/browser/url_database.h"
#include "content/public/test/browser_task_environment.h"
#include "testing/gmock/include/gmock/gmock.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "ui/base/page_transition_types.h"
#include "url/gurl.h"

namespace {

class FakeProfileServices final : public shaar::ProfileServices {
 public:
  Profile* ResolveProfile(shaar_engine*, shaar_profile*) override {
    return nullptr;
  }
  std::string_view ProfileID(shaar_engine*, shaar_profile*) override {
    return "profile-test";
  }
  KeyedService* GetKeyedService(shaar_engine*, shaar_profile*,
                                KeyedServiceLookup) override {
    return nullptr;
  }
};

class FakeBrowserTabs final : public shaar::BrowserTabRegistry {
 public:
  Browser* FindBrowser(shaar_engine*, shaar_window*) override { return nullptr; }
  content::WebContents* FindWebContents(shaar_engine*, shaar_window*,
                                        shaar_tab*) override {
    return nullptr;
  }
  content::WebContents* FindWebContentsByID(shaar_engine*, shaar_window*,
                                             std::string_view) override {
    return nullptr;
  }
  std::string_view TabID(shaar_engine*, shaar_window*, shaar_tab*) override {
    return {};
  }
  void GetTabs(shaar_engine*, shaar_window*,
               std::unordered_map<std::string, content::WebContents*>*)
      override {}
};

struct CapturedReply {
  shaar_error_code code = SHAAR_OK;
  std::string payload;
  base::OnceClosure done;
};

void Capture(void *context, const shaar_result *result) {
  auto *captured = static_cast<CapturedReply *>(context);
  captured->code = result->error.code;
  if (result->payload_json.size)
    captured->payload.assign(result->payload_json.data,
                             result->payload_json.size);
  if (captured->done)
    std::move(captured->done).Run();
}

shaar_bytes Bytes(const std::string &value) {
  return {value.data(), value.size()};
}

TEST(ShaarHistoryModuleTest, RegistersTheHistoryOperationRange) {
  ShaarModuleRegistry registry;
  shaar_history_register(&registry);
  EXPECT_NE(registry.Find(SHAAR_OP_HISTORY_QUERY), nullptr);
  EXPECT_NE(registry.Find(SHAAR_OP_HISTORY_INSERT), nullptr);
  EXPECT_NE(registry.Find(SHAAR_OP_HISTORY_DELETE), nullptr);
  EXPECT_NE(registry.Find(SHAAR_OP_HISTORY_WATCH), nullptr);
  EXPECT_NE(registry.Find(SHAAR_OP_HISTORY_UNWATCH), nullptr);
}

TEST(ShaarHistoryModuleTest, MapsImportsToChromiumVisitSourceCategories) {
  EXPECT_EQ(shaar_history::VisitSourceForImport("safari"),
            history::SOURCE_SAFARI_IMPORTED);
  EXPECT_EQ(shaar_history::VisitSourceForImport("firefox"),
            history::SOURCE_FIREFOX_IMPORTED);
  EXPECT_EQ(shaar_history::VisitSourceForImport("chrome"),
            history::SOURCE_OS_MIGRATION_IMPORTED);
  EXPECT_EQ(shaar_history::VisitSourceForImport("arc"),
            history::SOURCE_OS_MIGRATION_IMPORTED);
}

TEST(ShaarHistoryModuleTest, StopsWatchStateBeforeEngineTeardown) {
  FakeProfileServices profiles;
  FakeBrowserTabs tabs;
  shaar::ShaarEngineContext context{&profiles, &tabs};
  auto *engine = reinterpret_cast<shaar_engine *>(0x1234);
  shaar_scope invalid_scope{};
  shaar_error immediate{.size = sizeof(shaar_error)};
  EXPECT_EQ(HandleHistoryOperation(&context, engine, invalid_scope, nullptr,
                                   nullptr, SHAAR_OP_HISTORY_QUERY, {}, 1,
                                   nullptr, nullptr, &immediate),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_TRUE(shaar_history::HasWatchStateForTesting(engine));
  shaar_history::StopObservingLifecycle(engine);
  EXPECT_FALSE(shaar_history::HasWatchStateForTesting(engine));
}

TEST(ShaarHistoryModuleTest, RejectsPrivateScopeForEveryHistoryOperation) {
  ShaarModuleRegistry registry;
  shaar_history_register(&registry);
  FakeProfileServices profiles;
  FakeBrowserTabs tabs;
  shaar::ShaarEngineContext context{&profiles, &tabs};
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  shaar_scope private_scope{sizeof(shaar_scope), nullptr,
                            reinterpret_cast<shaar_private_session *>(1)};
  const std::string args = "{\"schemaVersion\":1}";
  for (shaar_operation operation : {SHAAR_OP_HISTORY_QUERY,
                                    SHAAR_OP_HISTORY_INSERT,
                                    SHAAR_OP_HISTORY_DELETE,
                                    SHAAR_OP_HISTORY_WATCH,
                                    SHAAR_OP_HISTORY_UNWATCH}) {
    CapturedReply result;
    shaar_error immediate{};
    immediate.size = sizeof(immediate);
    EXPECT_EQ(registry.Find(operation)(
                  &context, engine, private_scope, nullptr, nullptr, operation,
                  Bytes(args), 42, Capture, &result, &immediate),
              SHAAR_PRIVATE_DISALLOWED) << operation;
    EXPECT_EQ(immediate.code, SHAAR_PRIVATE_DISALLOWED) << operation;
    EXPECT_EQ(result.code, SHAAR_OK) << "immediate failures have no callback";
  }
}

TEST(ShaarHistoryModuleTest, RejectsUnknownQueryFieldsBeforeProfileLookup) {
  ShaarModuleRegistry registry;
  shaar_history_register(&registry);
  FakeProfileServices profiles;
  FakeBrowserTabs tabs;
  shaar::ShaarEngineContext context{&profiles, &tabs};
  shaar_scope regular_scope{sizeof(shaar_scope),
                            reinterpret_cast<shaar_profile *>(1), nullptr};
  const std::string args =
      "{\"schemaVersion\":1,\"maxUrls\":20,\"ignored\":true}";
  CapturedReply result;
  shaar_error immediate{};
  immediate.size = sizeof(immediate);
  EXPECT_EQ(registry.Find(SHAAR_OP_HISTORY_QUERY)(
                &context, reinterpret_cast<shaar_engine*>(1), regular_scope,
                nullptr, nullptr, SHAAR_OP_HISTORY_QUERY, Bytes(args), 7,
                Capture, &result, &immediate),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(immediate.code, SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(result.code, SHAAR_OK);
}

TEST(ShaarHistoryModuleTest, RejectsInvalidDeleteURLBatchBeforeProfileLookup) {
  ShaarModuleRegistry registry;
  shaar_history_register(&registry);
  FakeProfileServices profiles;
  FakeBrowserTabs tabs;
  shaar::ShaarEngineContext context{&profiles, &tabs};
  shaar_scope regular_scope{sizeof(shaar_scope),
                            reinterpret_cast<shaar_profile *>(1), nullptr};
  const std::vector<std::string> requests = {
      R"("urls":["not an address"])",
      R"("urls":[""])",
      R"("urls":["https://"])",
      R"("urls":["https://example.test/","not an address"])",
      R"("urls":["https://example.test/","https://example.test/"])",
      R"("urls":["file:///tmp/page.html","file:///tmp/page.html"])",
      R"("urls":["https://example.test/"],"all":true)",
      R"("urls":["https://example.test/"],"all":false)",
      R"("all":false)",
      R"("all":1)",
      R"("all":null)",
  };
  for (const std::string& request : requests) {
    const std::string args = R"({"schemaVersion":1,)" + request + "}";
    CapturedReply result;
    shaar_error immediate{};
    immediate.size = sizeof(immediate);
    EXPECT_EQ(registry.Find(SHAAR_OP_HISTORY_DELETE)(
                  &context, reinterpret_cast<shaar_engine*>(1), regular_scope,
                  nullptr, nullptr, SHAAR_OP_HISTORY_DELETE, Bytes(args), 8,
                  Capture, &result, &immediate),
              SHAAR_INVALID_ARGUMENT)
        << request;
    EXPECT_EQ(immediate.code, SHAAR_INVALID_ARGUMENT) << request;
    EXPECT_EQ(result.code, SHAAR_OK) << request;
  }
}

TEST(ShaarHistoryModuleTest, RejectsWrongQueryFieldTypes) {
  ShaarModuleRegistry registry;
  shaar_history_register(&registry);
  FakeProfileServices profiles;
  FakeBrowserTabs tabs;
  shaar::ShaarEngineContext context{&profiles, &tabs};
  shaar_scope regular_scope{sizeof(shaar_scope),
                            reinterpret_cast<shaar_profile *>(1), nullptr};
  const std::string args = "{\"schemaVersion\":1,\"maxUrls\":\"500\"}";
  CapturedReply result;
  shaar_error immediate{};
  immediate.size = sizeof(immediate);
  EXPECT_EQ(registry.Find(SHAAR_OP_HISTORY_QUERY)(
                &context, reinterpret_cast<shaar_engine*>(1), regular_scope,
                nullptr, nullptr, SHAAR_OP_HISTORY_QUERY, Bytes(args), 9,
                Capture, &result, &immediate),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(immediate.code, SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(result.code, SHAAR_OK);
}

class LoadedProfileServices final : public shaar::ProfileServices {
 public:
  LoadedProfileServices(Profile* first, Profile* second)
      : first_(first), second_(second) {}
  static shaar_profile* Handle(int number) {
    return reinterpret_cast<shaar_profile*>(static_cast<uintptr_t>(number));
  }
  Profile* ResolveProfile(shaar_engine*, shaar_profile* handle) override {
    return handle == Handle(2) ? second_ : first_;
  }
  std::string_view ProfileID(shaar_engine*, shaar_profile*) override {
    return "profile-test";
  }
  KeyedService* GetKeyedService(shaar_engine* engine, shaar_profile* handle,
                                KeyedServiceLookup lookup) override {
    return lookup(ResolveProfile(engine, handle));
  }

 private:
  const raw_ptr<Profile> first_;
  const raw_ptr<Profile> second_;
};

std::unique_ptr<TestingProfile> ProfileWithHistory() {
  TestingProfile::Builder builder;
  builder.AddTestingFactory(HistoryServiceFactory::GetInstance(),
                            HistoryServiceFactory::GetDefaultFactory());
  return builder.Build();
}

// Runs the operations against real history databases. Without a number they
// use the first of the two profiles.
class ShaarHistoryLoadedTest : public testing::Test {
 public:
  void TearDown() override {
    shaar_history::StopObservingLifecycle(engine());
  }

 protected:
  shaar_engine* engine() { return reinterpret_cast<shaar_engine*>(1); }

  history::HistoryService* History(int profile = 1) {
    return HistoryServiceFactory::GetForProfile(
        services_.ResolveProfile(engine(),
                                 LoadedProfileServices::Handle(profile)),
        ServiceAccessType::EXPLICIT_ACCESS);
  }

  void Visit(const std::string& address, int profile = 1) {
    History(profile)->AddPage(GURL(address), base::Time::Now(),
                              history::SOURCE_BROWSED);
  }

  // The way Chromium records a page that answered with a 404.
  void VisitMissingPage(const std::string& address) {
    history::HistoryAddPageArgs visit;
    visit.url = GURL(address);
    visit.time = base::Time::Now();
    visit.hidden = true;
    visit.response_code_category = history::VisitResponseCodeCategory::k404;
    visit.context_annotations.emplace().response_code = 404;
    History()->AddPage(std::move(visit));
  }

  void Type(const std::string& address) {
    history::HistoryAddPageArgs visit;
    visit.url = GURL(address);
    visit.time = base::Time::Now();
    visit.transition = ui::PAGE_TRANSITION_TYPED;
    History()->AddPage(std::move(visit));
  }

  // Counts what the database holds, listed or not.
  int Visits() {
    base::RunLoop loop;
    base::CancelableTaskTracker tracker;
    history::HistoryCountResult found;
    History()->GetHistoryCount(
        base::Time(), base::Time::Max(),
        history::VisitQuery404sPolicy::kInclude404s,
        base::BindLambdaForTesting([&](history::HistoryCountResult result) {
          found = result;
          loop.Quit();
        }),
        &tracker);
    loop.Run();
    EXPECT_TRUE(found.success);
    return found.count;
  }

  // The addresses that the address field would suggest for this beginning.
  size_t Suggestions(const std::string& beginning) {
    history::URLDatabase* database = History()->InMemoryDatabase();
    if (!database) {
      ADD_FAILURE() << "the database for suggestions is not loaded";
      return 0;
    }
    history::URLRows rows;
    database->AutocompleteForPrefix(beginning, 10, /*typed_only=*/true, &rows);
    return rows.size();
  }

  CapturedReply Submit(shaar_operation operation, base::DictValue arguments,
                       int profile = 1) {
    std::string args;
    arguments.Set("schemaVersion", 1);
    base::JSONWriter::Write(base::Value(std::move(arguments)), &args);
    shaar::ShaarEngineContext context{&services_, &tabs_};
    shaar_scope scope{sizeof(shaar_scope),
                      LoadedProfileServices::Handle(profile), nullptr};
    shaar_error immediate{};
    immediate.size = sizeof(immediate);
    base::RunLoop loop;
    CapturedReply reply;
    reply.done = loop.QuitClosure();
    const shaar_error_code status =
        HandleHistoryOperation(&context, engine(), scope, nullptr, nullptr,
                               operation, Bytes(args), 1, Capture, &reply,
                               &immediate);
    if (status == SHAAR_OK)
      loop.Run();
    else
      reply.code = status;
    return reply;
  }

  std::vector<std::string> Addresses(int profile = 1) {
    const CapturedReply reply = Submit(SHAAR_OP_HISTORY_QUERY, {}, profile);
    EXPECT_EQ(reply.code, SHAAR_OK);
    std::vector<std::string> addresses;
    std::optional<base::Value> payload =
        base::JSONReader::Read(reply.payload, base::JSON_PARSE_RFC);
    if (!payload || !payload->is_dict() ||
        !payload->GetDict().FindList("entries")) {
      ADD_FAILURE() << "unexpected query result: " << reply.payload;
      return addresses;
    }
    for (const base::Value& entry : *payload->GetDict().FindList("entries"))
      addresses.push_back(*entry.GetDict().FindString("url"));
    return addresses;
  }

  shaar_error_code Delete(const std::vector<std::string>& addresses) {
    base::ListValue urls;
    for (const std::string& address : addresses)
      urls.Append(address);
    return Submit(SHAAR_OP_HISTORY_DELETE,
                  base::DictValue().Set("urls", std::move(urls)))
        .code;
  }

  CapturedReply DeleteAll() {
    return Submit(SHAAR_OP_HISTORY_DELETE, base::DictValue().Set("all", true));
  }

  shaar_error_code Import(const std::string& address) {
    base::DictValue page =
        base::DictValue()
            .Set("url", address)
            .Set("visits", base::ListValue().Append(1700000000000.0));
    return Submit(SHAAR_OP_HISTORY_INSERT,
                  base::DictValue()
                      .Set("source", "safari")
                      .Set("pages", base::ListValue().Append(std::move(page))))
        .code;
  }

 private:
  content::BrowserTaskEnvironment task_environment_;
  const std::unique_ptr<TestingProfile> first_ = ProfileWithHistory();
  const std::unique_ptr<TestingProfile> second_ = ProfileWithHistory();
  LoadedProfileServices services_{first_.get(), second_.get()};
  FakeBrowserTabs tabs_;
};

TEST_F(ShaarHistoryLoadedTest, DeletesEveryAddressTheQueryReturns) {
  const std::vector<std::string> visited = {
      "https://example.test/", "http://example.test/page",
      "file:///tmp/local%20page.html", "data:text/html,page"};
  for (const std::string& address : visited)
    Visit(address);
  const std::vector<std::string> listed = Addresses();
  ASSERT_THAT(listed, testing::UnorderedElementsAreArray(visited));

  EXPECT_EQ(Delete(listed), SHAAR_OK);
  EXPECT_THAT(Addresses(), testing::IsEmpty());
}

TEST_F(ShaarHistoryLoadedTest, DeletesOneLocalFileAndKeepsTheRest) {
  Visit("https://example.test/");
  Visit("file:///tmp/page.html");
  ASSERT_EQ(Addresses().size(), 2u);

  EXPECT_EQ(Delete({"file:///tmp/page.html"}), SHAAR_OK);
  EXPECT_THAT(Addresses(), testing::ElementsAre("https://example.test/"));
}

TEST_F(ShaarHistoryLoadedTest, DeleteAllAlsoDeletesWhatTheQueryDoesNotList) {
  Visit("https://example.test/");
  Visit("file:///tmp/page.html");
  VisitMissingPage("https://example.test/missing");
  ASSERT_THAT(Addresses(),
              testing::UnorderedElementsAre("https://example.test/",
                                            "file:///tmp/page.html"));
  ASSERT_EQ(Visits(), 3);

  const CapturedReply reply = DeleteAll();
  EXPECT_EQ(reply.code, SHAAR_OK);
  EXPECT_EQ(reply.payload, R"({"all":true,"schemaVersion":1})");
  EXPECT_THAT(Addresses(), testing::IsEmpty());
  EXPECT_EQ(Visits(), 0);
}

TEST_F(ShaarHistoryLoadedTest, DeleteAllKeepsTheHistoryOfOtherProfiles) {
  Visit("https://example.test/");
  Visit("https://other.example.test/", 2);
  Visit("file:///tmp/other.html", 2);

  EXPECT_EQ(DeleteAll().code, SHAAR_OK);
  EXPECT_THAT(Addresses(), testing::IsEmpty());
  EXPECT_THAT(Addresses(2),
              testing::UnorderedElementsAre("https://other.example.test/",
                                            "file:///tmp/other.html"));
}

TEST_F(ShaarHistoryLoadedTest, DeleteAllLeavesNoAddressToSuggest) {
  Type("https://example.test/typed");
  ASSERT_EQ(Addresses().size(), 1u);
  ASSERT_EQ(Suggestions("https://exam"), 1u);

  EXPECT_EQ(DeleteAll().code, SHAAR_OK);
  EXPECT_EQ(Suggestions("https://exam"), 0u);
}

TEST_F(ShaarHistoryLoadedTest, DeleteAllAcceptsAnEmptyHistory) {
  EXPECT_EQ(DeleteAll().code, SHAAR_OK);
}

TEST_F(ShaarHistoryLoadedTest, ImportStillAcceptsWebAddressesOnly) {
  EXPECT_EQ(Import("file:///tmp/page.html"), SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(Import("data:text/html,page"), SHAAR_INVALID_ARGUMENT);
  EXPECT_THAT(Addresses(), testing::IsEmpty());

  EXPECT_EQ(Import("https://example.test/"), SHAAR_OK);
  EXPECT_THAT(Addresses(), testing::ElementsAre("https://example.test/"));
}

} // namespace
