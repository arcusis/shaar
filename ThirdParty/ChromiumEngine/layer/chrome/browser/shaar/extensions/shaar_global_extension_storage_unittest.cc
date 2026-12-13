// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>

#include "base/files/file_util.h"
#include "base/files/scoped_temp_dir.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/json/json_reader.h"
#include "base/run_loop.h"
#include "base/test/task_environment.h"
#include "base/values.h"
#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/engine/shaar_module_registry.h"
#include "chrome/browser/shaar/extensions/shaar_extensions.h"
#include "chrome/browser/shaar/extensions/shaar_global_extension_operation.h"
#include "chrome/browser/shaar/extensions/shaar_global_extension_storage.h"
#include "chrome/browser/shaar/extensions/shaar_shared_value_store_cache.h"
#include "chrome/common/scoped_chrome_extensions_client.h"
#include "components/value_store/value_store.h"
#include "extensions/browser/api/storage/backend_task_runner.h"
#include "extensions/browser/api/storage/storage_area_namespace.h"
#include "extensions/common/extension.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace {

using extensions::StorageAreaNamespace;
using extensions::settings_namespace::LOCAL;
using extensions::settings_namespace::SYNC;
using shaar::extensions_host::GlobalExtensionAction;
using shaar::extensions_host::GlobalExtensionStorage;
using shaar::extensions_host::ParseGlobalExtensionRequest;
using shaar::extensions_host::SharedValueStoreCache;

// Extension::Create needs the embedder's ExtensionsClient (permissions, manifest handlers). It
// initializes process-wide registries, so it lives for the whole run rather than per test.
class ExtensionsClientEnvironment final : public testing::Environment {
 public:
  void SetUp() override {
    client_ = std::make_unique<extensions::ScopedChromeExtensionsClient>();
  }
  void TearDown() override { client_.reset(); }

 private:
  std::unique_ptr<extensions::ScopedChromeExtensionsClient> client_;
};

[[maybe_unused]] testing::Environment* const kExtensionsClientEnvironment =
    testing::AddGlobalTestEnvironment(new ExtensionsClientEnvironment);

constexpr char kOtherId[] = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

shaar_bytes Bytes(const std::string& json) {
  return {json.data(), json.size()};
}

class GlobalExtensionStorageTest : public testing::Test {
 protected:
  void SetUp() override {
    ASSERT_TRUE(user_data_.CreateUniqueTempDir());
    ASSERT_TRUE(extension_dir_.CreateUniqueTempDir());
    extension_ = MakeExtension();
    ASSERT_TRUE(extension_);
  }

  scoped_refptr<const extensions::Extension> MakeExtension() {
    auto manifest = base::JSONReader::Read(
        R"({"manifest_version":3,"name":"Storage test","version":"1.0","permissions":["storage"]})",
        base::JSON_PARSE_RFC);
    std::u16string error;
    return extensions::Extension::Create(
        extension_dir_.GetPath(), extensions::mojom::ManifestLocation::kUnpacked,
        manifest->GetDict(), extensions::Extension::NO_FLAGS, &error);
  }

  GlobalExtensionStorage::Environment Environment() {
    const base::FilePath root = user_data_.GetPath();
    return {base::BindRepeating([](base::FilePath root) { return root; }, root),
            base::BindRepeating([]() { return std::vector<Profile*>(); }),
            base::BindRepeating([]() -> size_t { return 0; })};
  }

  base::FilePath SharedRoot() {
    return user_data_.GetPath().AppendASCII(GlobalExtensionStorage::kDirectoryName);
  }

  // Runs `task` on the extensions storage backend sequence and waits.
  void RunOnBackend(base::OnceClosure task) {
    base::RunLoop loop;
    extensions::GetBackendTaskRunner()->PostTaskAndReply(
        FROM_HERE, std::move(task), loop.QuitClosure());
    loop.Run();
  }

  void SetValue(SharedValueStoreCache* cache, const std::string& key,
                const std::string& value) {
    RunOnBackend(base::BindOnce(
        [](SharedValueStoreCache* cache,
           scoped_refptr<const extensions::Extension> extension,
           std::string key, std::string value) {
          cache->RunWithValueStoreForExtension(
              base::BindOnce(
                  [](std::string key, std::string value,
                     value_store::ValueStore* store) {
                    ASSERT_TRUE(store->Set(value_store::ValueStore::DEFAULTS,
                                           key, base::Value(value))
                                    .status()
                                    .ok());
                  },
                  key, value),
              extension);
        },
        cache, extension_, key, value));
  }

  std::string GetValue(SharedValueStoreCache* cache, const std::string& key) {
    std::string found;
    RunOnBackend(base::BindOnce(
        [](SharedValueStoreCache* cache,
           scoped_refptr<const extensions::Extension> extension,
           std::string key, std::string* found) {
          cache->RunWithValueStoreForExtension(
              base::BindOnce(
                  [](std::string key, std::string* found,
                     value_store::ValueStore* store) {
                    auto read = store->Get(key);
                    ASSERT_TRUE(read.status().ok());
                    if (const std::string* value =
                            read.settings().FindString(key))
                      *found = *value;
                  },
                  key, found),
              extension);
        },
        cache, extension_, key, &found));
    return found;
  }

  void DeleteStore(SharedValueStoreCache* cache) {
    RunOnBackend(base::BindOnce(&SharedValueStoreCache::DeleteStorageSoon,
                                base::Unretained(cache), extension_->id()));
  }

  base::test::TaskEnvironment task_environment_;
  base::ScopedTempDir user_data_;
  base::ScopedTempDir extension_dir_;
  scoped_refptr<const extensions::Extension> extension_;
};

TEST_F(GlobalExtensionStorageTest, SharedCacheKeepsOneStorePerExtensionAndArea) {
  SharedValueStoreCache local(SharedRoot(), LOCAL);
  SetValue(&local, "token", "signed-in");
  EXPECT_EQ(GetValue(&local, "token"), "signed-in");
  EXPECT_TRUE(base::DirectoryExists(
      SharedRoot().AppendASCII(extension_->id()).AppendASCII("local")));
  DeleteStore(&local);  // The cache is destroyed on the backend below.
  RunOnBackend(base::DoNothing());
}

TEST_F(GlobalExtensionStorageTest, AllCallersOfTheCacheSeeTheSameValues) {
  SharedValueStoreCache cache(SharedRoot(), LOCAL);
  SetValue(&cache, "token", "from-profile-a");
  // A second profile reads through the same browser-wide cache.
  EXPECT_EQ(GetValue(&cache, "token"), "from-profile-a");
  SetValue(&cache, "token", "from-profile-b");
  EXPECT_EQ(GetValue(&cache, "token"), "from-profile-b");
  DeleteStore(&cache);
}

TEST_F(GlobalExtensionStorageTest, LocalAndSyncAreasStaySeparate) {
  SharedValueStoreCache local(SharedRoot(), LOCAL);
  SharedValueStoreCache sync(SharedRoot(), SYNC);
  SetValue(&local, "key", "local-value");
  SetValue(&sync, "key", "sync-value");
  EXPECT_EQ(GetValue(&local, "key"), "local-value");
  EXPECT_EQ(GetValue(&sync, "key"), "sync-value");

  DeleteStore(&local);
  const base::FilePath folder = SharedRoot().AppendASCII(extension_->id());
  EXPECT_FALSE(base::DirectoryExists(folder.AppendASCII("local")));
  EXPECT_TRUE(base::DirectoryExists(folder.AppendASCII("sync")));
  EXPECT_EQ(GetValue(&sync, "key"), "sync-value");

  DeleteStore(&sync);
  EXPECT_FALSE(base::DirectoryExists(folder));
}

TEST_F(GlobalExtensionStorageTest, SharedStoreSurvivesANewCacheInstance) {
  {
    SharedValueStoreCache first(SharedRoot(), LOCAL);
    SetValue(&first, "token", "persisted");
    RunOnBackend(base::BindOnce([](SharedValueStoreCache*) {},
                                base::Unretained(&first)));
  }
  SharedValueStoreCache second(SharedRoot(), LOCAL);
  EXPECT_EQ(GetValue(&second, "token"), "persisted");
}

TEST_F(GlobalExtensionStorageTest, OnlyGlobalExtensionsUseSharedAreas) {
  GlobalExtensionStorage storage(Environment());
  storage.SetGlobalIds({extension_->id()});
  for (auto area : {StorageAreaNamespace::kLocal, StorageAreaNamespace::kSync,
                    StorageAreaNamespace::kSession}) {
    EXPECT_TRUE(storage.UsesSharedStorage(extension_->id(), area));
    EXPECT_FALSE(storage.UsesSharedStorage(kOtherId, area));
  }
  EXPECT_FALSE(storage.UsesSharedStorage(extension_->id(),
                                         StorageAreaNamespace::kManaged));
  EXPECT_EQ(storage.GetValueStoreCache(extensions::settings_namespace::MANAGED),
            nullptr);
  EXPECT_NE(storage.GetValueStoreCache(LOCAL), nullptr);
  EXPECT_NE(storage.GetValueStoreCache(SYNC), nullptr);
  EXPECT_NE(storage.GetValueStoreCache(LOCAL), storage.GetValueStoreCache(SYNC));
}

TEST_F(GlobalExtensionStorageTest, DemotedExtensionsReturnToProfileStorage) {
  GlobalExtensionStorage storage(Environment());
  storage.SetGlobalIds({extension_->id(), kOtherId});
  storage.SetGlobalIds({kOtherId});
  EXPECT_FALSE(storage.UsesSharedStorage(extension_->id(),
                                         StorageAreaNamespace::kLocal));
  EXPECT_TRUE(storage.UsesSharedStorage(kOtherId, StorageAreaNamespace::kLocal));
}

TEST_F(GlobalExtensionStorageTest, GlobalIdsSurviveARestart) {
  {
    GlobalExtensionStorage storage(Environment());
    storage.SetGlobalIds({extension_->id()});
    RunOnBackend(base::DoNothing());
  }
  GlobalExtensionStorage restarted(Environment());
  EXPECT_TRUE(restarted.IsGlobal(extension_->id()));
  EXPECT_FALSE(restarted.IsGlobal(kOtherId));
}

TEST_F(GlobalExtensionStorageTest, IgnoresInvalidPersistedIds) {
  ASSERT_TRUE(base::CreateDirectory(SharedRoot()));
  ASSERT_TRUE(base::WriteFile(
      SharedRoot().AppendASCII("global-extensions.json"),
      R"({"schemaVersion":1,"extensionIds":["../escape","aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",7]})"));
  GlobalExtensionStorage storage(Environment());
  EXPECT_EQ(storage.GlobalIds(),
            std::set<std::string>({"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}));
}

TEST_F(GlobalExtensionStorageTest, IgnoresWrongSchemaVersion) {
  ASSERT_TRUE(base::CreateDirectory(SharedRoot()));
  ASSERT_TRUE(base::WriteFile(
      SharedRoot().AppendASCII("global-extensions.json"),
      R"({"schemaVersion":2,"extensionIds":["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]})"));
  GlobalExtensionStorage storage(Environment());
  EXPECT_TRUE(storage.GlobalIds().empty());
}

TEST_F(GlobalExtensionStorageTest, SessionStorageIsOneStoreForEveryProfile) {
  GlobalExtensionStorage storage(Environment());
  auto* session = storage.GetSessionStorageManager();
  ASSERT_NE(session, nullptr);
  EXPECT_EQ(session, storage.GetSessionStorageManager());

  std::map<std::string, base::Value> values;
  values.emplace("token", base::Value("session-secret"));
  std::vector<extensions::SessionStorageManager::ValueChange> changes;
  std::string error;
  ASSERT_TRUE(session->Set(extension_->id(), std::move(values), changes, &error));
  const base::Value* stored = session->Get(extension_->id(), "token");
  ASSERT_NE(stored, nullptr);
  EXPECT_EQ(stored->GetString(), "session-secret");
}

TEST_F(GlobalExtensionStorageTest, DeletingSharedDataRemovesEveryArea) {
  GlobalExtensionStorage storage(Environment());
  storage.SetGlobalIds({extension_->id()});
  SetValue(storage.SharedCache(LOCAL), "key", "value");
  SetValue(storage.SharedCache(SYNC), "key", "value");
  std::map<std::string, base::Value> values;
  values.emplace("key", base::Value("value"));
  std::vector<extensions::SessionStorageManager::ValueChange> changes;
  std::string error;
  ASSERT_TRUE(storage.GetSessionStorageManager()->Set(
      extension_->id(), std::move(values), changes, &error));

  storage.DeleteSharedData(extension_->id());
  RunOnBackend(base::DoNothing());

  EXPECT_FALSE(base::DirectoryExists(SharedRoot().AppendASCII(extension_->id())));
  EXPECT_TRUE(storage.GetSessionStorageManager()
                  ->GetKeys(extension_->id())
                  .empty());
}

TEST_F(GlobalExtensionStorageTest, UninstallingOneCopyKeepsSharedData) {
  EXPECT_FALSE(GlobalExtensionStorage::ShouldDeleteSharedData(true, 2, 2));
}

TEST_F(GlobalExtensionStorageTest, LastCopyRemovedDeletesSharedData) {
  EXPECT_TRUE(GlobalExtensionStorage::ShouldDeleteSharedData(false, 2, 2));
}

TEST_F(GlobalExtensionStorageTest, UnloadedProfileMayStillHoldACopy) {
  EXPECT_FALSE(GlobalExtensionStorage::ShouldDeleteSharedData(false, 3, 2));
}

TEST_F(GlobalExtensionStorageTest, ProfileDeletionWithoutLoadedProfilesIsSafe) {
  GlobalExtensionStorage storage(Environment());
  storage.SetGlobalIds({extension_->id()});
  SetValue(storage.SharedCache(LOCAL), "key", "value");
  // No loaded profile and no known profile: the deleter reports an uninstall.
  storage.OnProfileStorageDeleted(nullptr, extension_->id());
  RunOnBackend(base::DoNothing());
  EXPECT_FALSE(base::DirectoryExists(SharedRoot().AppendASCII(extension_->id())));
}

TEST_F(GlobalExtensionStorageTest, UninstallOfNonGlobalExtensionLeavesSharedData) {
  GlobalExtensionStorage storage(Environment());
  SetValue(storage.SharedCache(LOCAL), "key", "value");
  storage.OnProfileStorageDeleted(nullptr, extension_->id());
  RunOnBackend(base::DoNothing());
  EXPECT_TRUE(base::DirectoryExists(SharedRoot().AppendASCII(extension_->id())));
}

TEST_F(GlobalExtensionStorageTest, ChangesWithNoOtherProfilesAreIgnored) {
  GlobalExtensionStorage storage(Environment());
  storage.OnSharedSettingsChanged(nullptr, extension_->id(),
                                  StorageAreaNamespace::kLocal,
                                  base::Value(base::DictValue()));
}

// ---- ABI request parsing and validation ----

constexpr char kId[] = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

TEST(ShaarGlobalExtensionRequestTest, ParsesSync) {
  const std::string json =
      R"({"schemaVersion":1,"action":"sync","extensionIds":["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]})";
  auto request = ParseGlobalExtensionRequest(Bytes(json));
  ASSERT_TRUE(request);
  EXPECT_EQ(request->action, GlobalExtensionAction::kSync);
  EXPECT_EQ(request->extension_ids, std::set<std::string>({kId}));
}

TEST(ShaarGlobalExtensionRequestTest, ParsesPromoteAndDemote) {
  auto promote = ParseGlobalExtensionRequest(Bytes(
      R"({"schemaVersion":1,"action":"promote","extensionId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","extensionIds":["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]})"));
  ASSERT_TRUE(promote);
  EXPECT_EQ(promote->action, GlobalExtensionAction::kPromote);
  EXPECT_EQ(promote->extension_id, kId);
  auto demote = ParseGlobalExtensionRequest(Bytes(
      R"({"schemaVersion":1,"action":"demote","extensionId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","extensionIds":[]})"));
  ASSERT_TRUE(demote);
  EXPECT_EQ(demote->action, GlobalExtensionAction::kDemote);
  EXPECT_TRUE(demote->extension_ids.empty());
}

TEST(ShaarGlobalExtensionRequestTest, RejectsInconsistentOrUnknownRequests) {
  const std::vector<std::string> rejected = {
      "",
      "not json",
      R"({"schemaVersion":2,"action":"sync","extensionIds":[]})",
      R"({"schemaVersion":1,"action":"sync"})",
      R"({"schemaVersion":1,"action":"reset","extensionIds":[]})",
      R"({"schemaVersion":1,"action":"sync","extensionIds":["../bad"]})",
      R"({"schemaVersion":1,"action":"sync","extensionIds":[],"extra":1})",
      // Promote must list the promoted ID; demote must not.
      R"({"schemaVersion":1,"action":"promote","extensionId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","extensionIds":[]})",
      R"({"schemaVersion":1,"action":"demote","extensionId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","extensionIds":["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]})",
      R"({"schemaVersion":1,"action":"promote","extensionIds":["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]})",
      R"({"schemaVersion":1,"action":"sync","extensionId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","extensionIds":[]})",
  };
  for (const auto& json : rejected)
    EXPECT_FALSE(ParseGlobalExtensionRequest(Bytes(json))) << json;
}

class CountingProfileServices final : public shaar::ProfileServices {
 public:
  Profile* ResolveProfile(shaar_engine*, shaar_profile*) override {
    ++resolve_calls;
    return nullptr;
  }
  std::string_view ProfileID(shaar_engine*, shaar_profile*) override {
    return {};
  }
  KeyedService* GetKeyedService(shaar_engine*,
                                shaar_profile*,
                                KeyedServiceLookup) override {
    return nullptr;
  }
  int resolve_calls = 0;
};

shaar_error_code SubmitGlobal(shaar::ShaarEngineContext* context,
                              shaar_scope scope,
                              const std::string& json) {
  shaar_error error = {};
  error.size = sizeof(error);
  return HandleGlobalExtensionOperation(
      context, reinterpret_cast<shaar_engine*>(1), scope, nullptr, nullptr,
      SHAAR_OP_EXTENSION_GLOBAL_SET, Bytes(json), 1,
      [](void*, const shaar_result*) {}, nullptr, &error);
}

constexpr char kSyncJson[] =
    R"({"schemaVersion":1,"action":"sync","extensionIds":[]})";

TEST(ShaarGlobalExtensionOperationTest, RejectsPrivateScopeBeforeProfileLookup) {
  CountingProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.private_session = reinterpret_cast<shaar_private_session*>(1);
  EXPECT_EQ(SubmitGlobal(&context, scope, kSyncJson), SHAAR_PRIVATE_DISALLOWED);
  EXPECT_EQ(profiles.resolve_calls, 0);
}

TEST(ShaarGlobalExtensionOperationTest, RequiresExactlyOneScope) {
  CountingProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope none = {};
  none.size = sizeof(none);
  EXPECT_EQ(SubmitGlobal(&context, none, kSyncJson), SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(profiles.resolve_calls, 0);
}

TEST(ShaarGlobalExtensionOperationTest, RejectsMalformedBodyBeforeProfileLookup) {
  CountingProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = reinterpret_cast<shaar_profile*>(1);
  EXPECT_EQ(SubmitGlobal(&context, scope,
                         R"({"schemaVersion":1,"action":"sync","extensionIds":["x"]})"),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(profiles.resolve_calls, 0);
}

TEST(ShaarGlobalExtensionOperationTest, StaleProfileIsNotFound) {
  CountingProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = reinterpret_cast<shaar_profile*>(1);
  EXPECT_EQ(SubmitGlobal(&context, scope, kSyncJson), SHAAR_NOT_FOUND);
  EXPECT_EQ(profiles.resolve_calls, 1);
}

TEST(ShaarGlobalExtensionOperationTest, RegistrationAddsTheGlobalSetOperation) {
  ShaarModuleRegistry registry;
  shaar_extensions_register(&registry);
  EXPECT_NE(registry.Find(SHAAR_OP_EXTENSION_GLOBAL_SET), nullptr);
}

}  // namespace
