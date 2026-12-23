// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/memory/scoped_refptr.h"
#include "base/task/sequenced_task_runner.h"
#include "base/test/bind.h"
#include "base/test/scoped_feature_list.h"
#include "base/test/task_environment.h"
#include "base/values.h"
#include "components/os_crypt/async/browser/os_crypt_async.h"
#include "components/os_crypt/async/browser/test_utils.h"
#include "components/os_crypt/async/common/encryptor.h"
#include "components/prefs/pref_registry_simple.h"
#include "components/prefs/testing_pref_service.h"
#include "mojo/public/cpp/bindings/pending_remote.h"
#include "services/preferences/public/cpp/tracked/configuration.h"
#include "services/preferences/public/cpp/tracked/pref_names.h"
#include "services/preferences/tracked/features.h"
#include "services/preferences/tracked/pref_hash_filter.h"
#include "services/preferences/tracked/pref_hash_store_impl.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace {

using Metadata = prefs::mojom::TrackedPreferenceMetadata;

constexpr char kPlain[] = "plain";
constexpr char kByEntry[] = "by_entry";

// Several starts with the same stored settings, each with or without the key of
// the Keychain. Chromium stores extensions entry by entry, and most other
// settings as one value.
class StoredSettingsKeyTest : public testing::Test {
 protected:
  // Hands out one encryptor.
  class OneEncryptor : public os_crypt_async::OSCryptAsync {
   public:
    explicit OneEncryptor(scoped_refptr<os_crypt_async::Encryptor> encryptor)
        : OSCryptAsync({}), encryptor_(std::move(encryptor)) {}

    void GetInstance(InitCallback callback) override {
      base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
          FROM_HERE, base::BindOnce(std::move(callback), encryptor_));
    }

   private:
    scoped_refptr<os_crypt_async::Encryptor> encryptor_;
  };

  void SetUp() override {
    feature_list_.InitAndEnableFeature(tracked::kEncryptedPrefHashing);
    Start(key_);
    Change(kPlain, base::Value("chosen"));
    Change(kByEntry, base::Value(base::DictValue()
                                     .Set("one", "first")
                                     .Set("two", "second")));
    Quit();
    ASSERT_TRUE(stored_.FindByDottedPath("protection.macs"));
  }

  void TearDown() override {
    if (filter_) {
      Quit();
    }
  }

  // Loads what is stored, as a start of the browser does.
  void Start(scoped_refptr<os_crypt_async::Encryptor> encryptor) {
    os_crypt_ = std::make_unique<OneEncryptor>(std::move(encryptor));
    service_ = std::make_unique<TestingPrefServiceSimple>();
    service_->registry()->RegisterStringPref(kPlain, "");
    service_->registry()->RegisterDictionaryPref(kByEntry);
    service_->registry()->RegisterListPref(
        user_prefs::kTrackedPreferencesReset);
    service_->registry()->RegisterStringPref(user_prefs::kPreferenceResetTime,
                                             "0");
    service_->registry()->RegisterStringPref(user_prefs::kScheduleToFlushToDisk,
                                             "0");
    const std::vector<prefs::TrackedPreferenceMetadata> metadata = {
        {0, kPlain, Metadata::EnforcementLevel::ENFORCE_ON_LOAD,
         Metadata::PrefTrackingStrategy::ATOMIC,
         Metadata::ValueType::IMPERSONAL},
        {1, kByEntry, Metadata::EnforcementLevel::ENFORCE_ON_LOAD,
         Metadata::PrefTrackingStrategy::SPLIT,
         Metadata::ValueType::IMPERSONAL}};
    filter_ = std::make_unique<PrefHashFilter>(
        std::make_unique<PrefHashStoreImpl>("seed", /*use_super_hmac=*/true,
                                            /*use_super_encrypted_hash=*/true),
        PrefHashFilter::StoreContentsPair(),
        prefs::ConstructTrackedConfiguration(metadata), mojo::NullRemote(),
        nullptr, metadata.size(), os_crypt_.get());
    filter_->SetPrefService(service_.get());
    filter_->FilterOnLoad(
        base::BindLambdaForTesting([&](base::DictValue loaded, bool) {
          stored_ = std::move(loaded);
          for (const char* path : {kPlain, kByEntry}) {
            if (const base::Value* value = stored_.FindByDottedPath(path)) {
              service_->SetUserPref(path, value->Clone());
            }
          }
        }),
        std::move(stored_));
    task_environment_.RunUntilIdle();
  }

  void Change(const char* path, base::Value value) {
    service_->SetUserPref(path, std::move(value));
    filter_->FilterUpdate(path);
  }

  // Stores what the running browser holds.
  void Quit() {
    for (const char* path : {kPlain, kByEntry}) {
      if (const base::Value* value = service_->GetUserPrefValue(path)) {
        stored_.SetByDottedPath(path, value->Clone());
      } else {
        stored_.RemoveByDottedPath(path);
      }
    }
    filter_->FilterUpdate(kPlain);
    filter_->FilterSerializeData(stored_);
    filter_->SetPrefService(nullptr);
    filter_.reset();
    service_.reset();
    os_crypt_.reset();
  }

  void ExpectKept(const std::string& atomic, const base::DictValue& split) {
    EXPECT_EQ(atomic, service_->GetString(kPlain));
    EXPECT_EQ(split, service_->GetDict(kByEntry));
    EXPECT_TRUE(
        service_->GetList(user_prefs::kTrackedPreferencesReset).empty());
  }

  base::test::SingleThreadTaskEnvironment task_environment_;
  base::test::ScopedFeatureList feature_list_;
  const scoped_refptr<os_crypt_async::Encryptor> key_ =
      os_crypt_async::GetTestEncryptorForTesting();
  const scoped_refptr<os_crypt_async::Encryptor> no_key_ =
      os_crypt_async::GetTestEncryptorWithoutKeysForTesting();
  base::DictValue stored_;
  std::unique_ptr<OneEncryptor> os_crypt_;
  std::unique_ptr<TestingPrefServiceSimple> service_;
  std::unique_ptr<PrefHashFilter> filter_;
};

TEST_F(StoredSettingsKeyTest, EntriesStayWithoutTheKeyAndAfterIt) {
  const auto split =
      base::DictValue().Set("one", "first").Set("two", "second");
  for (const auto& encryptor : {key_, no_key_, no_key_, key_, key_}) {
    Start(encryptor);
    ExpectKept("chosen", split);
    Quit();
  }
}

TEST_F(StoredSettingsKeyTest, ChangesMadeWithoutTheKeyStay) {
  const auto split = base::DictValue().Set("two", "new").Set("three", "third");
  Start(no_key_);
  Change(kPlain, base::Value("other"));
  Change(kByEntry, base::Value(split.Clone()));
  Quit();
  for (const auto& encryptor : {key_, no_key_, key_}) {
    Start(encryptor);
    ExpectKept("other", split);
    Quit();
  }
}

TEST_F(StoredSettingsKeyTest, AChangeFromOutsideIsResetWithoutTheKeyToo) {
  for (const auto& encryptor : {no_key_, key_}) {
    Start(no_key_);
    Change(kPlain, base::Value("chosen"));
    Quit();
    stored_.SetByDottedPath(kPlain, "from outside");
    Start(encryptor);
    EXPECT_FALSE(service_->GetUserPrefValue(kPlain));
    Quit();
  }
}

}  // namespace
