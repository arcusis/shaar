// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/site_data/shaar_site_data.h"

#include <memory>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "base/memory/raw_ptr.h"
#include "base/test/run_until.h"
#include "chrome/test/base/testing_profile.h"
#include "content/public/browser/browsing_data_remover.h"
#include "content/public/test/browser_task_environment.h"
#include "testing/gmock/include/gmock/gmock.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"

namespace {

class OneProfile final : public shaar::ProfileServices {
 public:
  void Set(Profile* profile) { profile_ = profile; }
  Profile* ResolveProfile(shaar_engine*, shaar_profile*) override {
    return profile_;
  }
  std::string_view ProfileID(shaar_engine*, shaar_profile*) override {
    return "profile-test";
  }
  KeyedService* GetKeyedService(shaar_engine*, shaar_profile*,
                                KeyedServiceLookup lookup) override {
    return lookup(profile_);
  }

 private:
  raw_ptr<Profile> profile_ = nullptr;
};

struct Answer {
  shaar_request_id request;
  shaar_error_code code;
  std::string payload;
};

// Engine 70 clears the data too, but it never answers any of these requests.
class ShaarSiteDataClearTest : public testing::Test {
 public:
  void SetUp() override {
    static constexpr char kDataRoot[] = ".";
    shaar_config config = {};
    config.size = sizeof(config);
    config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
    config.data_root = {kDataRoot, sizeof(kDataRoot) - 1};
    config.on_event = &ShaarSiteDataClearTest::OnEvent;
    config.event_context = this;
    shaar_error error = {.size = sizeof(shaar_error)};
    ASSERT_EQ(shaar_engine_create(&config, &engine_, &error), SHAAR_OK);
    profile_ = std::make_unique<TestingProfile>();
    profiles_.Set(profile_.get());
    // The parts of Chrome that also delete data are not under test here.
    profile_->GetBrowsingDataRemover()->SetEmbedderDelegate(nullptr);
  }

  void TearDown() override {
    CloseProfile();
    ReleaseEngine();
  }

 protected:
  static void OnEvent(void* context, const shaar_event* event) {
    static_cast<ShaarSiteDataClearTest*>(context)->events_.emplace_back(
        event->payload_json.data, event->payload_json.size);
  }

  static void OnReply(void* context, const shaar_result* result) {
    static_cast<ShaarSiteDataClearTest*>(context)->answers_.push_back(
        {result->request_id, result->error.code,
         std::string(result->payload_json.data ? result->payload_json.data : "",
                     result->payload_json.size)});
  }

  shaar_error_code Submit(shaar_operation operation, std::string_view args,
                          shaar_request_id request = 1) {
    shaar::ShaarEngineContext context{&profiles_, nullptr};
    shaar_scope scope{sizeof(shaar_scope), reinterpret_cast<shaar_profile*>(1),
                      nullptr};
    shaar_error error = {.size = sizeof(shaar_error)};
    return HandleSiteDataOperation(&context, engine_, scope, nullptr, nullptr,
                                   operation, {args.data(), args.size()},
                                   request, OnReply, this, &error);
  }

  void ExpectOneSuccess(std::string_view payload) {
    ASSERT_TRUE(base::test::RunUntil([&] { return !answers_.empty(); }));
    task_environment_.RunUntilIdle();
    ASSERT_EQ(answers_.size(), 1u);
    EXPECT_EQ(answers_[0].request, 1u);
    EXPECT_EQ(answers_[0].code, SHAAR_OK);
    EXPECT_EQ(answers_[0].payload, payload);
    EXPECT_THAT(events_, testing::ElementsAre(
                             R"({"kind":"clearCompleted","schemaVersion":1})"));
  }

  void CloseProfile() {
    profiles_.Set(nullptr);
    profile_.reset();
  }

  void ReleaseEngine() {
    shaar_engine_release(std::exchange(engine_, nullptr));
  }

  content::BrowserTaskEnvironment task_environment_;
  shaar_engine* engine_ = nullptr;
  std::unique_ptr<TestingProfile> profile_;
  OneProfile profiles_;
  std::vector<Answer> answers_;
  std::vector<std::string> events_;
};

constexpr std::string_view kClearCache =
    R"({"schemaVersion":1,"types":["cache"]})";

}  // namespace

TEST_F(ShaarSiteDataClearTest, AnswersOnceWhenProfileDataIsCleared) {
  ASSERT_EQ(Submit(SHAAR_OP_BROWSING_DATA_CLEAR,
                   R"({"schemaVersion":1,"types":["cache","siteData"]})"),
            SHAAR_OK);
  ExpectOneSuccess(
      R"({"clearedTypes":["cache","siteData"],"complete":true,"schemaVersion":1})");
}

TEST_F(ShaarSiteDataClearTest, AnswersOnceWhenTheDataOfOneSiteIsCleared) {
  ASSERT_EQ(Submit(SHAAR_OP_SITE_DATA_CLEAR,
                   R"({"schemaVersion":1,"origin":"https://example.test"})"),
            SHAAR_OK);
  ExpectOneSuccess(R"({"complete":true,"schemaVersion":1})");
}

TEST_F(ShaarSiteDataClearTest, AnswersOnceWhenTheCookiesOfOneSiteAreCleared) {
  shaar_error error = {.size = sizeof(shaar_error)};
  ASSERT_EQ(ClearSiteCookiesForTesting(
                profile_.get(), GURL("https://example.test"), engine_,
                "profile-test", OnReply, this, 1, &error),
            SHAAR_OK);
  ExpectOneSuccess(R"({"complete":true,"schemaVersion":1})");
}

TEST_F(ShaarSiteDataClearTest, AnswersEachOfTwoRequestsOnce) {
  ASSERT_EQ(Submit(SHAAR_OP_BROWSING_DATA_CLEAR, kClearCache, 1), SHAAR_OK);
  ASSERT_EQ(Submit(SHAAR_OP_BROWSING_DATA_CLEAR, kClearCache, 2), SHAAR_OK);
  ASSERT_TRUE(base::test::RunUntil([&] { return answers_.size() >= 2; }));
  task_environment_.RunUntilIdle();
  ASSERT_EQ(answers_.size(), 2u);
  EXPECT_EQ(answers_[0].request, 1u);
  EXPECT_EQ(answers_[1].request, 2u);
}

TEST_F(ShaarSiteDataClearTest, AnswersOnceWithAFailureWhenTheProfileShutsDown) {
  ASSERT_EQ(Submit(SHAAR_OP_BROWSING_DATA_CLEAR, kClearCache), SHAAR_OK);
  ASSERT_TRUE(answers_.empty());

  CloseProfile();
  task_environment_.RunUntilIdle();
  ASSERT_EQ(answers_.size(), 1u);
  EXPECT_EQ(answers_[0].code, SHAAR_CHROMIUM_ERROR);
  EXPECT_THAT(events_, testing::ElementsAre(
                           R"({"kind":"clearFailed","schemaVersion":1})"));
}

TEST_F(ShaarSiteDataClearTest, SendsNoEventToAnEngineThatIsReleased) {
  ASSERT_EQ(Submit(SHAAR_OP_BROWSING_DATA_CLEAR, kClearCache), SHAAR_OK);

  ReleaseEngine();
  CloseProfile();
  EXPECT_EQ(answers_.size(), 1u);
  EXPECT_THAT(events_, testing::IsEmpty());
}

TEST(ShaarSiteDataTest, AcceptsExactHttpOrigins) {
  EXPECT_TRUE(IsValidSiteDataOriginForTesting("https://example.com"));
  EXPECT_TRUE(IsValidSiteDataOriginForTesting("http://localhost:8080/"));
}

TEST(ShaarSiteDataTest, RejectsNonOriginAndUnsafeSchemes) {
  EXPECT_FALSE(IsValidSiteDataOriginForTesting("https://example.com/path"));
  EXPECT_FALSE(IsValidSiteDataOriginForTesting("https://example.com?q=1"));
  EXPECT_FALSE(IsValidSiteDataOriginForTesting("file:///tmp/page"));
  EXPECT_FALSE(IsValidSiteDataOriginForTesting("https://user@example.com"));
  EXPECT_FALSE(IsValidSiteDataOriginForTesting(""));
}

TEST(ShaarSiteDataTest, RegistersItsOperationRangeAndModuleID) {
  ShaarModuleRegistry registry;
  shaar_site_data_register(&registry);
  EXPECT_EQ(registry.Find(SHAAR_OP_SITE_SETTINGS_GET), &HandleSiteDataOperation);
  EXPECT_EQ(registry.Find(SHAAR_OP_THIRD_PARTY_COOKIES_SET),
            &HandleSiteDataOperation);
  EXPECT_NE(registry.FindModule(SHAAR_MODULE_SITE_DATA), nullptr);
}

TEST(ShaarSiteDataTest, SecurityInfoRequiresSelectedRegularTabScope) {
  shaar_scope scope{};
  scope.size = sizeof(scope);
  shaar_bytes output{};
  shaar_error error{};
  error.size = sizeof(error);
  EXPECT_EQ(shaar_site_security_info(nullptr, scope, nullptr, nullptr, &output,
                                     &error),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(error.code, SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(output.size, 0u);
}

TEST(ShaarSiteDataTest, SecurityLevelRejectsCertificateErrorsAndNonWebPages) {
  EXPECT_EQ(SiteSecurityLevelForTesting("https://example.com", false),
            "secure");
  EXPECT_EQ(SiteSecurityLevelForTesting("https://example.com", true),
            "certificateError");
  EXPECT_EQ(SiteSecurityLevelForTesting("http://example.com", false),
            "insecure");
  EXPECT_EQ(SiteSecurityLevelForTesting("file:///tmp/page", false),
            "unavailable");
}
