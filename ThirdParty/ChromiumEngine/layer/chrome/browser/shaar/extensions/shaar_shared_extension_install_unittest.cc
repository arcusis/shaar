// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/extensions/shaar_shared_extension_install.h"

#include <memory>
#include <optional>
#include <string>
#include <utility>

#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/json/json_reader.h"
#include "base/memory/raw_ptr.h"
#include "base/run_loop.h"
#include "base/test/test_future.h"
#include "base/values.h"
#include "chrome/test/base/testing_profile.h"
#include "content/public/test/browser_task_environment.h"
#include "net/http/http_status_code.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/test/test_url_loader_factory.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"

namespace shaar::extensions_host {
namespace {

constexpr char kExtensionId[] = "nngceckbapebfimnlniiiahkandclblb";
constexpr char kUpdateURL[] = "https://clients2.google.com/service/update2/crx";

GURL DownloadURL() {
  return SharedHomeCrxDownloadURL(GURL(kUpdateURL), kExtensionId,
                                  "157.0.8103.51");
}

// Records what the install asked of its steps, and keeps each step's
// completion so a test decides when and how it finishes.
struct StepLog {
  GURL download_url;
  SharedHomeInstallSteps::Downloaded downloaded;
  base::FilePath install_path;
  std::string install_id;
  SharedHomeInstallSteps::Installed installed;
  int downloads = 0;
  int installs = 0;
  bool destroyed = false;
};

class RecordingSteps final : public SharedHomeInstallSteps {
 public:
  explicit RecordingSteps(StepLog* log) : log_(log) {}
  ~RecordingSteps() override { log_->destroyed = true; }

  void Download(const GURL& url, Downloaded done) override {
    ++log_->downloads;
    log_->download_url = url;
    log_->downloaded = std::move(done);
  }

  void Install(const base::FilePath& crx_path,
               const std::string& extension_id,
               Installed done) override {
    ++log_->installs;
    log_->install_path = crx_path;
    log_->install_id = extension_id;
    log_->installed = std::move(done);
  }

 private:
  raw_ptr<StepLog> log_;
};

class SharedHomeInstallTest : public testing::Test {
 protected:
  bool Start(StepLog* log,
             base::test::TestFuture<SharedHomeInstallOutcome>* outcome) {
    return StartSharedHomeInstall(profile_.get(), kExtensionId, DownloadURL(),
                                  std::make_unique<RecordingSteps>(log),
                                  outcome->GetCallback());
  }

  content::BrowserTaskEnvironment task_environment_;
  std::unique_ptr<TestingProfile> profile_ =
      std::make_unique<TestingProfile>();
};

TEST(SharedHomeCrxDownloadURLTest, AsksTheWebStoreToRedirectToOneCrx3) {
  EXPECT_EQ(DownloadURL().spec(),
            "https://clients2.google.com/service/update2/crx"
            "?response=redirect&prodversion=157.0.8103.51&acceptformat=crx3"
            "&x=id%3Dnngceckbapebfimnlniiiahkandclblb"
            "%26installsource%3Dondemand%26uc");
}

TEST(SharedHomeCrxDownloadURLTest, RejectsUnusableInputs) {
  EXPECT_FALSE(SharedHomeCrxDownloadURL(GURL(), kExtensionId, "1").is_valid());
  EXPECT_FALSE(
      SharedHomeCrxDownloadURL(GURL("file:///crx"), kExtensionId, "1")
          .is_valid());
  EXPECT_FALSE(
      SharedHomeCrxDownloadURL(GURL(std::string(kUpdateURL) + "?a=b"),
                               kExtensionId, "1")
          .is_valid());
  EXPECT_FALSE(SharedHomeCrxDownloadURL(GURL(kUpdateURL), "", "1").is_valid());
  EXPECT_FALSE(
      SharedHomeCrxDownloadURL(GURL(kUpdateURL), kExtensionId, "").is_valid());
}

TEST(SharedHomeInstallEventPayloadTest, ReportsEachOutcomeForTheApp) {
  struct Case {
    SharedHomeInstallOutcome outcome;
    const char* kind;
    const char* reason;
  };
  for (const Case& test : {
           Case{SharedHomeInstallOutcome::kInstalled, "installCompleted",
                nullptr},
           Case{SharedHomeInstallOutcome::kDownloadFailed, "installFailed",
                "download"},
           Case{SharedHomeInstallOutcome::kInstallFailed, "installFailed",
                "install"},
       }) {
    const std::optional<std::string> json =
        SharedHomeInstallEventPayload(kExtensionId, test.outcome);
    ASSERT_TRUE(json);
    const std::optional<base::Value> parsed =
        base::JSONReader::Read(*json, base::JSON_PARSE_RFC);
    ASSERT_TRUE(parsed && parsed->is_dict()) << *json;
    const base::DictValue& payload = parsed->GetDict();
    EXPECT_EQ(payload.FindInt("schemaVersion"), 1);
    EXPECT_EQ(*payload.FindString("kind"), test.kind);
    EXPECT_EQ(*payload.FindString("source"), "sharedHome");
    EXPECT_EQ(*payload.FindString("extensionId"), kExtensionId);
    if (test.reason) {
      EXPECT_EQ(*payload.FindString("reason"), test.reason);
    } else {
      EXPECT_FALSE(payload.contains("reason"));
    }
  }
}

TEST(SharedHomeInstallEventPayloadTest, ReportsNothingForAGoneProfile) {
  EXPECT_FALSE(SharedHomeInstallEventPayload(
      kExtensionId, SharedHomeInstallOutcome::kProfileGone));
}

TEST_F(SharedHomeInstallTest, DownloadsThenInstallsTheSameCrx) {
  StepLog log;
  base::test::TestFuture<SharedHomeInstallOutcome> outcome;
  ASSERT_TRUE(Start(&log, &outcome));
  // The download starts on a later task, never inside Start.
  EXPECT_EQ(log.downloads, 0);
  base::RunLoop().RunUntilIdle();
  ASSERT_EQ(log.downloads, 1);
  EXPECT_EQ(log.download_url, DownloadURL());

  const base::FilePath crx = base::FilePath::FromUTF8Unsafe("/tmp/test.crx");
  std::move(log.downloaded).Run(crx);
  ASSERT_EQ(log.installs, 1);
  EXPECT_EQ(log.install_path, crx);
  EXPECT_EQ(log.install_id, kExtensionId);
  EXPECT_FALSE(outcome.IsReady());

  std::move(log.installed).Run(true);
  EXPECT_EQ(outcome.Get(), SharedHomeInstallOutcome::kInstalled);
  EXPECT_TRUE(log.destroyed);
  EXPECT_EQ(ActiveSharedHomeInstallCountForTesting(), 0u);
}

TEST_F(SharedHomeInstallTest, OneInstallPerExtensionAndProfileAtATime) {
  StepLog first;
  base::test::TestFuture<SharedHomeInstallOutcome> first_outcome;
  ASSERT_TRUE(Start(&first, &first_outcome));

  StepLog duplicate;
  base::test::TestFuture<SharedHomeInstallOutcome> duplicate_outcome;
  EXPECT_FALSE(Start(&duplicate, &duplicate_outcome));
  EXPECT_TRUE(duplicate.destroyed);
  EXPECT_EQ(ActiveSharedHomeInstallCountForTesting(), 1u);

  StepLog other;
  base::test::TestFuture<SharedHomeInstallOutcome> other_outcome;
  auto other_profile = std::make_unique<TestingProfile>();
  EXPECT_TRUE(StartSharedHomeInstall(other_profile.get(), kExtensionId,
                                     DownloadURL(),
                                     std::make_unique<RecordingSteps>(&other),
                                     other_outcome.GetCallback()));
  EXPECT_EQ(ActiveSharedHomeInstallCountForTesting(), 2u);

  base::RunLoop().RunUntilIdle();
  std::move(first.downloaded).Run(base::FilePath());
  EXPECT_EQ(first_outcome.Get(), SharedHomeInstallOutcome::kDownloadFailed);
  EXPECT_FALSE(duplicate_outcome.IsReady());

  // A failed install can be retried at once.
  StepLog retry;
  base::test::TestFuture<SharedHomeInstallOutcome> retry_outcome;
  EXPECT_TRUE(Start(&retry, &retry_outcome));
  EXPECT_EQ(ActiveSharedHomeInstallCountForTesting(), 2u);

  // End both installs while their logs are alive.
  other_profile.reset();
  profile_.reset();
  EXPECT_EQ(other_outcome.Get(), SharedHomeInstallOutcome::kProfileGone);
  EXPECT_EQ(retry_outcome.Get(), SharedHomeInstallOutcome::kProfileGone);
  EXPECT_EQ(ActiveSharedHomeInstallCountForTesting(), 0u);
}

TEST_F(SharedHomeInstallTest, AFailedDownloadNeverInstalls) {
  StepLog log;
  base::test::TestFuture<SharedHomeInstallOutcome> outcome;
  ASSERT_TRUE(Start(&log, &outcome));
  base::RunLoop().RunUntilIdle();
  std::move(log.downloaded).Run(base::FilePath());
  EXPECT_EQ(outcome.Get(), SharedHomeInstallOutcome::kDownloadFailed);
  EXPECT_EQ(log.installs, 0);
  EXPECT_EQ(ActiveSharedHomeInstallCountForTesting(), 0u);
}

TEST_F(SharedHomeInstallTest, ARejectedPackageReportsInstallFailed) {
  StepLog log;
  base::test::TestFuture<SharedHomeInstallOutcome> outcome;
  ASSERT_TRUE(Start(&log, &outcome));
  base::RunLoop().RunUntilIdle();
  std::move(log.downloaded).Run(base::FilePath::FromUTF8Unsafe("/tmp/x.crx"));
  std::move(log.installed).Run(false);
  EXPECT_EQ(outcome.Get(), SharedHomeInstallOutcome::kInstallFailed);
  EXPECT_EQ(ActiveSharedHomeInstallCountForTesting(), 0u);
}

TEST_F(SharedHomeInstallTest, AnInvalidDownloadURLFailsWithoutDownloading) {
  StepLog log;
  base::test::TestFuture<SharedHomeInstallOutcome> outcome;
  ASSERT_TRUE(StartSharedHomeInstall(profile_.get(), kExtensionId, GURL(),
                                     std::make_unique<RecordingSteps>(&log),
                                     outcome.GetCallback()));
  EXPECT_EQ(outcome.Get(), SharedHomeInstallOutcome::kDownloadFailed);
  EXPECT_EQ(log.downloads, 0);
}

// The install must not keep a Profile pointer across the download.
TEST_F(SharedHomeInstallTest, ProfileDestructionStopsTheDownload) {
  StepLog log;
  base::test::TestFuture<SharedHomeInstallOutcome> outcome;
  ASSERT_TRUE(Start(&log, &outcome));
  base::RunLoop().RunUntilIdle();
  ASSERT_EQ(log.downloads, 1);

  profile_.reset();
  ASSERT_TRUE(outcome.IsReady());
  EXPECT_EQ(outcome.Get(), SharedHomeInstallOutcome::kProfileGone);
  EXPECT_TRUE(log.destroyed);
  EXPECT_EQ(ActiveSharedHomeInstallCountForTesting(), 0u);

  // A download that still finishes afterwards reaches nothing.
  std::move(log.downloaded).Run(base::FilePath::FromUTF8Unsafe("/tmp/x.crx"));
  EXPECT_EQ(log.installs, 0);
}

TEST_F(SharedHomeInstallTest, ProfileDestructionBeforeTheFirstTask) {
  StepLog log;
  base::test::TestFuture<SharedHomeInstallOutcome> outcome;
  ASSERT_TRUE(Start(&log, &outcome));
  profile_.reset();
  EXPECT_EQ(outcome.Get(), SharedHomeInstallOutcome::kProfileGone);
  base::RunLoop().RunUntilIdle();
  EXPECT_EQ(log.downloads, 0);
}

TEST_F(SharedHomeInstallTest, ProfileDestructionDuringInstall) {
  StepLog log;
  base::test::TestFuture<SharedHomeInstallOutcome> outcome;
  ASSERT_TRUE(Start(&log, &outcome));
  base::RunLoop().RunUntilIdle();
  std::move(log.downloaded).Run(base::FilePath::FromUTF8Unsafe("/tmp/x.crx"));
  ASSERT_EQ(log.installs, 1);

  profile_.reset();
  EXPECT_EQ(outcome.Get(), SharedHomeInstallOutcome::kProfileGone);
  // The installer's late answer is dropped; the outcome stays kProfileGone.
  std::move(log.installed).Run(true);
  EXPECT_EQ(ActiveSharedHomeInstallCountForTesting(), 0u);
}

// The production download step: no cookies, the CRX lands in a temp file, and
// an HTTP error is a failed download.
class WebStoreDownloadStepTest : public testing::Test {
 protected:
  std::unique_ptr<SharedHomeInstallSteps> Steps() {
    return CreateWebStoreInstallSteps(&profile_,
                                      loader_factory_.GetSafeWeakWrapper());
  }

  content::BrowserTaskEnvironment task_environment_;
  TestingProfile profile_;
  network::TestURLLoaderFactory loader_factory_;
};

TEST_F(WebStoreDownloadStepTest, SavesTheCrxWithoutCredentials) {
  std::optional<network::mojom::CredentialsMode> credentials;
  loader_factory_.SetInterceptor(base::BindRepeating(
      [](std::optional<network::mojom::CredentialsMode>* credentials,
         const network::ResourceRequest& request) {
        *credentials = request.credentials_mode;
      },
      &credentials));
  loader_factory_.AddResponse(DownloadURL().spec(), "Cr24 package bytes");

  auto steps = Steps();
  base::test::TestFuture<base::FilePath> downloaded;
  steps->Download(DownloadURL(), downloaded.GetCallback());
  const base::FilePath crx = downloaded.Get();
  ASSERT_FALSE(crx.empty());
  EXPECT_EQ(credentials, network::mojom::CredentialsMode::kOmit);
  std::string contents;
  ASSERT_TRUE(base::ReadFileToString(crx, &contents));
  EXPECT_EQ(contents, "Cr24 package bytes");
  ASSERT_TRUE(base::DeleteFile(crx));
}

TEST_F(WebStoreDownloadStepTest, AnHttpErrorIsAFailedDownload) {
  loader_factory_.AddResponse(DownloadURL().spec(), "", net::HTTP_NOT_FOUND);
  auto steps = Steps();
  base::test::TestFuture<base::FilePath> downloaded;
  steps->Download(DownloadURL(), downloaded.GetCallback());
  EXPECT_TRUE(downloaded.Get().empty());
}

TEST_F(WebStoreDownloadStepTest, DestroyingTheStepsCancelsTheDownload) {
  bool called = false;
  auto steps = Steps();
  steps->Download(DownloadURL(),
                  base::BindOnce([](bool* called, base::FilePath) {
                    *called = true;
                  }, &called));
  base::RunLoop().RunUntilIdle();
  ASSERT_EQ(loader_factory_.NumPending(), 1);
  steps.reset();
  loader_factory_.AddResponse(DownloadURL().spec(), "late bytes");
  base::RunLoop().RunUntilIdle();
  EXPECT_FALSE(called);
}

}  // namespace
}  // namespace shaar::extensions_host
