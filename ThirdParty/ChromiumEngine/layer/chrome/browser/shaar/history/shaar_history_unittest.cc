// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/history/shaar_history.h"

#include <algorithm>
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
#include "base/memory/raw_ref.h"
#include "base/run_loop.h"
#include "base/strings/string_number_conversions.h"
#include "base/synchronization/waitable_event.h"
#include "base/task/cancelable_task_tracker.h"
#include "base/test/bind.h"
#include "base/test/scoped_command_line.h"
#include "base/time/time.h"
#include "base/values.h"
#include "chrome/browser/history/history_service_factory.h"
#include "chrome/browser/shaar/engine/shaar_module_registry.h"
#include "chrome/test/base/testing_profile.h"
#include "components/history/core/browser/history_db_task.h"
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
  EXPECT_NE(registry.Find(SHAAR_OP_HISTORY_KEEP), nullptr);
  EXPECT_NE(registry.Find(SHAAR_OP_HISTORY_DAYS), nullptr);
  EXPECT_NE(registry.Find(SHAAR_OP_HISTORY_COUNT_DAYS), nullptr);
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
                                    SHAAR_OP_HISTORY_UNWATCH,
                                    SHAAR_OP_HISTORY_KEEP,
                                    SHAAR_OP_HISTORY_DAYS,
                                    SHAAR_OP_HISTORY_COUNT_DAYS}) {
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
      R"("from":1000,"all":true)",
      R"("from":1000,"urls":["https://example.test/"])",
      R"("from":1000,"website":"example.test")",
      R"("from":2000,"to":2000)",
      R"("from":2000,"to":1000)",
      R"("from":-1)",
      R"("from":1.5)",
      R"("to":"1000")",
      R"("website":"")",
      R"("website":"www.example.test")",
      R"("website":"example.test/page")",
      R"("website":7)",
      R"("ignored":true)",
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

TEST(ShaarHistoryModuleTest, RejectsInvalidTimesToKeepAndQuestionsAboutDays) {
  ShaarModuleRegistry registry;
  shaar_history_register(&registry);
  FakeProfileServices profiles;
  FakeBrowserTabs tabs;
  shaar::ShaarEngineContext context{&profiles, &tabs};
  shaar_scope regular_scope{sizeof(shaar_scope),
                            reinterpret_cast<shaar_profile *>(1), nullptr};
  const std::vector<std::pair<shaar_operation, std::string>> requests = {
      {SHAAR_OP_HISTORY_KEEP, R"("days":0)"},
      {SHAAR_OP_HISTORY_KEEP, R"("days":-90)"},
      {SHAAR_OP_HISTORY_KEEP, R"("days":36501)"},
      {SHAAR_OP_HISTORY_KEEP, R"("days":"90")"},
      {SHAAR_OP_HISTORY_KEEP, R"("days":90,"ignored":true)"},
      {SHAAR_OP_HISTORY_DAYS, R"("enoughVisits":0)"},
      {SHAAR_OP_HISTORY_DAYS, R"("enoughVisits":5001)"},
      {SHAAR_OP_HISTORY_DAYS, R"("enoughVisits":"500")"},
      {SHAAR_OP_HISTORY_DAYS, R"("before":"now")"},
      {SHAAR_OP_HISTORY_DAYS, R"("search":7)"},
      {SHAAR_OP_HISTORY_DAYS, R"("website":"Example.test")"},
      {SHAAR_OP_HISTORY_DAYS, R"("ignored":true)"},
      {SHAAR_OP_HISTORY_COUNT_DAYS, R"("enoughVisits":500)"},
      {SHAAR_OP_HISTORY_COUNT_DAYS, R"("after":-1)"},
      {SHAAR_OP_HISTORY_COUNT_DAYS, R"("website":"")"},
  };
  for (const auto& [operation, request] : requests) {
    const std::string args = R"({"schemaVersion":1,)" + request + "}";
    shaar_error immediate{};
    immediate.size = sizeof(immediate);
    EXPECT_EQ(registry.Find(operation)(
                  &context, reinterpret_cast<shaar_engine*>(1), regular_scope,
                  nullptr, nullptr, operation, Bytes(args), 8, Capture, nullptr,
                  &immediate),
              SHAAR_INVALID_ARGUMENT)
        << request;
  }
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
  // The clock of the tests starts in 1970, and a time before that is refused.
  void SetUp() override { task_environment_.AdvanceClock(base::Days(20000)); }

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

  void VisitAt(base::Time time, const std::string& address,
               const std::u16string& title = u"") {
    history::HistoryAddPageArgs visit;
    visit.url = GURL(address);
    visit.time = time;
    visit.title = title;
    History()->AddPage(std::move(visit));
  }

  static double Milliseconds(base::Time time) {
    return static_cast<double>(
        (time - base::Time::UnixEpoch()).InMilliseconds());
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

  shaar_error_code Start(shaar_operation operation, base::DictValue arguments,
                         CapturedReply& reply, int profile = 1) {
    std::string args;
    arguments.Set("schemaVersion", 1);
    base::JSONWriter::Write(base::Value(std::move(arguments)), &args);
    shaar::ShaarEngineContext context{&services_, &tabs_};
    shaar_scope scope{sizeof(shaar_scope),
                      LoadedProfileServices::Handle(profile), nullptr};
    shaar_error immediate{};
    immediate.size = sizeof(immediate);
    return HandleHistoryOperation(&context, engine(), scope, nullptr, nullptr,
                                  operation, Bytes(args), 1, Capture, &reply,
                                  &immediate);
  }

  CapturedReply Submit(shaar_operation operation, base::DictValue arguments,
                       int profile = 1) {
    base::RunLoop loop;
    CapturedReply reply;
    reply.done = loop.QuitClosure();
    const shaar_error_code status =
        Start(operation, std::move(arguments), reply, profile);
    if (status == SHAAR_OK)
      loop.Run();
    else
      reply.code = status;
    return reply;
  }

  base::DictValue Days(base::DictValue question) {
    const CapturedReply reply =
        Submit(SHAAR_OP_HISTORY_DAYS, std::move(question));
    EXPECT_EQ(reply.code, SHAAR_OK);
    std::optional<base::Value> payload =
        base::JSONReader::Read(reply.payload, base::JSON_PARSE_RFC);
    if (!payload || !payload->is_dict() ||
        !payload->GetDict().FindList("visits")) {
      ADD_FAILURE() << "unexpected answer: " << reply.payload;
      return base::DictValue().Set("visits", base::ListValue());
    }
    return std::move(payload->GetDict());
  }

  static std::vector<std::string> AddressesIn(const base::DictValue& days) {
    std::vector<std::string> addresses;
    for (const base::Value& visit : *days.FindList("visits"))
      addresses.push_back(*visit.GetDict().FindString("url"));
    return addresses;
  }

  // The start of each day and its number of pages.
  std::vector<std::pair<double, int>> CountDays(base::DictValue question) {
    const CapturedReply reply =
        Submit(SHAAR_OP_HISTORY_COUNT_DAYS, std::move(question));
    EXPECT_EQ(reply.code, SHAAR_OK);
    std::vector<std::pair<double, int>> counted;
    std::optional<base::Value> payload =
        base::JSONReader::Read(reply.payload, base::JSON_PARSE_RFC);
    if (!payload || !payload->is_dict() ||
        !payload->GetDict().FindList("days")) {
      ADD_FAILURE() << "unexpected answer: " << reply.payload;
      return counted;
    }
    for (const base::Value& day : *payload->GetDict().FindList("days")) {
      counted.emplace_back(*day.GetDict().FindDouble("start"),
                           *day.GetDict().FindInt("pages"));
    }
    return counted;
  }

  std::vector<std::string> Found(const std::string& search) {
    return AddressesIn(Days(base::DictValue().Set("search", search)));
  }

  void FastForwardBy(base::TimeDelta time) {
    task_environment_.FastForwardBy(time);
  }

  shaar_error_code Keep(int days) {
    return Submit(SHAAR_OP_HISTORY_KEEP, base::DictValue().Set("days", days))
        .code;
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
  // Before the profiles, because they read it when they open their databases.
  class ShaarCommandLine {
   public:
    ShaarCommandLine() {
      command_line_.GetProcessCommandLine()->AppendSwitch("shaar-embedder");
    }

   private:
    base::test::ScopedCommandLine command_line_;
  } command_line_;
  content::BrowserTaskEnvironment task_environment_{
      base::test::TaskEnvironment::TimeSource::MOCK_TIME};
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

TEST_F(ShaarHistoryLoadedTest, ListsAPageOnceForEachDay) {
  const base::Time today = base::Time::Now().LocalMidnight();
  const base::Time noon = today - base::Hours(12);
  const base::Time day_before = noon - base::Days(1);
  VisitAt(day_before, "https://example.test/", u"Page");
  VisitAt(noon, "https://example.test/", u"Page");
  VisitAt(noon + base::Minutes(1), "https://other.example.test/");
  VisitAt(noon + base::Minutes(2), "https://example.test/", u"Page");

  const base::DictValue days = Days({});
  EXPECT_THAT(AddressesIn(days),
              testing::ElementsAre("https://example.test/",
                                   "https://other.example.test/",
                                   "https://example.test/"));
  const base::DictValue& newest = (*days.FindList("visits"))[0].GetDict();
  EXPECT_EQ(newest.FindDouble("time"),
            Milliseconds(noon + base::Minutes(2)));
  EXPECT_EQ(*newest.FindString("title"), "Page");
  EXPECT_EQ(days.FindDouble("oldest"), Milliseconds(day_before));
  EXPECT_FALSE(days.Find("nextBefore"));
}

TEST_F(ShaarHistoryLoadedTest, AnEmptyHistoryHasNoOldestVisit) {
  const base::DictValue days = Days({});
  EXPECT_THAT(AddressesIn(days), testing::IsEmpty());
  EXPECT_FALSE(days.Find("oldest"));
}

TEST_F(ShaarHistoryLoadedTest, ListsOnlyVisitsBetweenTwoTimes) {
  const base::Time noon =
      base::Time::Now().LocalMidnight() - base::Hours(12);
  VisitAt(noon - base::Minutes(1), "https://before.test/");
  VisitAt(noon, "https://first.test/");
  VisitAt(noon + base::Minutes(1), "https://after.test/");

  const base::DictValue days =
      Days(base::DictValue()
               .Set("after", Milliseconds(noon))
               .Set("before", Milliseconds(noon + base::Minutes(1))));
  EXPECT_THAT(AddressesIn(days), testing::ElementsAre("https://first.test/"));
}

// 12,000 visits are more than one read of the database. The pages have to fit
// together without a gap and without a page twice for the same day.
TEST_F(ShaarHistoryLoadedTest, GoesThroughALongHistoryInWholeDays) {
  const base::Time newest =
      base::Time::Now().LocalMidnight() - base::Hours(1);
  constexpr int kVisits = 12000;
  for (int visit = 0; visit < kVisits; ++visit) {
    VisitAt(newest - base::Minutes(visit),
            "https://example.test/" + base::NumberToString(visit % 7000));
  }

  std::vector<std::pair<std::string, base::Time>> seen;
  base::DictValue question;
  for (int answers = 0; answers < 100; ++answers) {
    const base::DictValue days = Days(question.Clone());
    for (const base::Value& visit : *days.FindList("visits")) {
      const base::Time time =
          base::Time::UnixEpoch() +
          base::Milliseconds(*visit.GetDict().FindDouble("time"));
      seen.emplace_back(*visit.GetDict().FindString("url"),
                        time.LocalMidnight());
    }
    const std::optional<double> next = days.FindDouble("nextBefore");
    if (!next)
      break;
    question.Set("before", *next);
  }
  EXPECT_EQ(seen.size(), static_cast<size_t>(kVisits));
  std::ranges::sort(seen);
  EXPECT_EQ(std::ranges::adjacent_find(seen), seen.end());
}

TEST_F(ShaarHistoryLoadedTest, CountsAPageOnceForEachDay) {
  const base::Time today = base::Time::Now().LocalMidnight();
  const base::Time noon = today - base::Hours(12);
  VisitAt(noon - base::Days(3), "https://example.test/", u"Page");
  VisitAt(noon, "https://example.test/", u"Page");
  VisitAt(noon + base::Minutes(1), "https://www.other.test/");
  VisitAt(noon + base::Minutes(2), "https://example.test/", u"Page");

  const double newest = Milliseconds(noon.LocalMidnight());
  const double oldest = Milliseconds((noon - base::Days(3)).LocalMidnight());
  EXPECT_THAT(CountDays({}), testing::ElementsAre(std::pair(newest, 2),
                                                  std::pair(oldest, 1)));
  EXPECT_THAT(CountDays(base::DictValue().Set("after", newest)),
              testing::ElementsAre(std::pair(newest, 2)));
  EXPECT_THAT(CountDays(base::DictValue().Set("before", newest)),
              testing::ElementsAre(std::pair(oldest, 1)));
  EXPECT_THAT(CountDays(base::DictValue().Set("website", "other.test")),
              testing::ElementsAre(std::pair(newest, 1)));
  EXPECT_THAT(CountDays(base::DictValue().Set("search", "page")),
              testing::ElementsAre(std::pair(newest, 1), std::pair(oldest, 1)));
  EXPECT_THAT(CountDays(base::DictValue().Set("search", "nothing")),
              testing::IsEmpty());
}

// More visits than one read of the database.
TEST_F(ShaarHistoryLoadedTest, CountsAsManyPagesAsTheListOfALongHistory) {
  const base::Time newest =
      base::Time::Now().LocalMidnight() - base::Hours(1);
  constexpr int kVisits = 12000;
  for (int visit = 0; visit < kVisits; ++visit) {
    VisitAt(newest - base::Minutes(visit),
            "https://example.test/" + base::NumberToString(visit % 7000));
  }
  const auto days = CountDays({});
  EXPECT_THAT(days, testing::SizeIs(9));
  int pages = 0;
  for (const auto& [start, count] : days)
    pages += count;
  EXPECT_EQ(pages, kVisits);
}

TEST_F(ShaarHistoryLoadedTest, FindsPartsOfWordsInTitlesAndAddresses) {
  const base::Time noon =
      base::Time::Now().LocalMidnight() - base::Hours(12);
  VisitAt(noon, "https://billing.example.test/2231", u"Invoice 2231");
  VisitAt(noon - base::Days(400), "https://billing.example.test/7",
          u"Caf\u00e9 invoice");
  VisitAt(noon - base::Days(1), "https://example.test/caf%C3%A9");
  VisitAt(noon - base::Days(2), "https://hebrew.test/",
          u"\u05d7\u05e9\u05d1\u05d5\u05e0\u05d9\u05ea");

  EXPECT_THAT(Found("voice"),
              testing::ElementsAre("https://billing.example.test/2231",
                                   "https://billing.example.test/7"));
  EXPECT_THAT(Found("  INVOICE   billing 22 "),
              testing::ElementsAre("https://billing.example.test/2231"));
  EXPECT_THAT(Found("cafe"),
              testing::ElementsAre("https://example.test/caf%C3%A9",
                                   "https://billing.example.test/7"));
  EXPECT_THAT(Found("caf\u00e9"), testing::SizeIs(2));
  EXPECT_THAT(Found("\u05e9\u05d1\u05d5"),
              testing::ElementsAre("https://hebrew.test/"));
  EXPECT_THAT(Found("nothing"), testing::IsEmpty());
}

TEST_F(ShaarHistoryLoadedTest, ListsAndDeletesOneWebsiteOnly) {
  const base::Time noon =
      base::Time::Now().LocalMidnight() - base::Hours(12);
  VisitAt(noon, "https://www.example.test/a");
  VisitAt(noon - base::Days(1), "http://example.test:8080/b");
  VisitAt(noon - base::Days(2), "https://mail.example.test/");
  VisitAt(noon - base::Days(3), "https://notexample.test/");

  EXPECT_THAT(AddressesIn(Days(base::DictValue().Set("website", "example.test"))),
              testing::ElementsAre("https://www.example.test/a",
                                   "http://example.test:8080/b"));
  EXPECT_EQ(Submit(SHAAR_OP_HISTORY_DELETE,
                   base::DictValue().Set("website", "example.test"))
                .code,
            SHAAR_OK);
  EXPECT_THAT(AddressesIn(Days({})),
              testing::ElementsAre("https://mail.example.test/",
                                   "https://notexample.test/"));
}

TEST_F(ShaarHistoryLoadedTest, DeletesADayAndKeepsTheOtherVisitsOfItsPages) {
  const base::Time midnight =
      base::Time::Now().LocalMidnight() - base::Days(3);
  VisitAt(midnight - base::Milliseconds(1), "https://example.test/");
  VisitAt(midnight, "https://example.test/");
  VisitAt(midnight + base::Hours(12), "https://only.test/");
  VisitAt(midnight + base::Days(1) + base::Hours(2), "https://example.test/");

  const CapturedReply reply =
      Submit(SHAAR_OP_HISTORY_DELETE,
             base::DictValue()
                 .Set("from", Milliseconds(midnight))
                 .Set("to", Milliseconds(midnight + base::Days(1))));
  EXPECT_EQ(reply.code, SHAAR_OK);
  EXPECT_EQ(reply.payload, R"({"between":true,"schemaVersion":1})");
  EXPECT_THAT(AddressesIn(Days({})),
              testing::ElementsAre("https://example.test/",
                                   "https://example.test/"));
  EXPECT_EQ(Visits(), 2);
}

TEST_F(ShaarHistoryLoadedTest, DeletesTheLastHourWithItsMissingPages) {
  VisitAt(base::Time::Now() - base::Hours(2), "https://example.test/");
  VisitAt(base::Time::Now() - base::Minutes(5), "https://recent.test/");
  VisitMissingPage("https://recent.test/missing");

  EXPECT_EQ(Submit(SHAAR_OP_HISTORY_DELETE,
                   base::DictValue().Set(
                       "from",
                       Milliseconds(base::Time::Now() - base::Hours(1))))
                .code,
            SHAAR_OK);
  EXPECT_THAT(Addresses(), testing::ElementsAre("https://example.test/"));
  EXPECT_EQ(Visits(), 1);
}

TEST_F(ShaarHistoryLoadedTest, KeepsHistoryForTheChosenTime) {
  const base::Time now = base::Time::Now();
  VisitAt(now - base::Days(3650), "https://ten-years.test/");
  VisitAt(now - base::Days(364), "https://this-year.test/");
  VisitAt(now - base::Days(80), "https://this-season.test/");

  EXPECT_EQ(Keep(36500), SHAAR_OK);
  EXPECT_EQ(Visits(), 3);
  EXPECT_EQ(Keep(365), SHAAR_OK);
  EXPECT_THAT(Addresses(),
              testing::ElementsAre("https://this-season.test/",
                                   "https://this-year.test/"));
  EXPECT_EQ(Keep(90), SHAAR_OK);
  EXPECT_THAT(Addresses(), testing::ElementsAre("https://this-season.test/"));
}

// The app may be late with the time, or not be able to read it.
TEST_F(ShaarHistoryLoadedTest, DeletesNothingByAgeBeforeTheAppNamesATime) {
  VisitAt(base::Time::Now() - base::Days(364), "https://this-year.test/");
  ASSERT_EQ(Visits(), 1);

  FastForwardBy(base::Hours(2));
  EXPECT_EQ(Visits(), 1);
  EXPECT_EQ(Keep(365), SHAAR_OK);
  EXPECT_EQ(Visits(), 1);
  FastForwardBy(base::Days(2));
  EXPECT_EQ(Visits(), 0);
}

// Keeps the database busy, so that the work behind it has not begun.
class WaitingTask final : public history::HistoryDBTask {
 public:
  explicit WaitingTask(base::WaitableEvent& event) : event_(event) {}
  bool RunOnDBThread(history::HistoryBackend*,
                     history::HistoryDatabase*) override {
    event_->Wait();
    return true;
  }
  void DoneRunOnMainThread() override {}

 private:
  const raw_ref<base::WaitableEvent> event_;
};

TEST_F(ShaarHistoryLoadedTest, ANewSearchStopsTheLastOneOfTheSameSearcher) {
  for (int page = 0; page < 3000; ++page)
    Visit("https://example.test/" + base::NumberToString(page));
  ASSERT_EQ(Visits(), 3000);

  const auto search = [](const std::string& searcher) {
    return base::DictValue().Set("search", "example").Set("searcher", searcher);
  };
  base::WaitableEvent all_have_started;
  base::CancelableTaskTracker tracker;
  History()->ScheduleDBTask(
      FROM_HERE, std::make_unique<WaitingTask>(all_have_started), &tracker);
  CapturedReply stopped, other, newest;
  Start(SHAAR_OP_HISTORY_DAYS, search("window"), stopped);
  Start(SHAAR_OP_HISTORY_DAYS, search("other window"), other);
  Start(SHAAR_OP_HISTORY_DAYS, search("window"), newest);
  all_have_started.Signal();
  // Queued behind the searches.
  EXPECT_EQ(Visits(), 3000);
  EXPECT_EQ(stopped.code, SHAAR_CANCELLED);
  EXPECT_EQ(other.code, SHAAR_OK);
  EXPECT_FALSE(other.payload.empty());
  EXPECT_EQ(newest.code, SHAAR_OK);
  EXPECT_FALSE(newest.payload.empty());
}

TEST_F(ShaarHistoryLoadedTest, ImportStillAcceptsWebAddressesOnly) {
  EXPECT_EQ(Import("file:///tmp/page.html"), SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(Import("data:text/html,page"), SHAAR_INVALID_ARGUMENT);
  EXPECT_THAT(Addresses(), testing::IsEmpty());

  EXPECT_EQ(Import("https://example.test/"), SHAAR_OK);
  EXPECT_THAT(Addresses(), testing::ElementsAre("https://example.test/"));
}

} // namespace
