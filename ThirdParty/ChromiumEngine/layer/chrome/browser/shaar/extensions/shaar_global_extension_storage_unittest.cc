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
#include "chrome/browser/shaar/extensions/shaar_global_extension_transfer.h"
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
using shaar::extensions_host::ClassifyRestoreTarget;
using shaar::extensions_host::DemoteExtension;
using shaar::extensions_host::GlobalExtensionStorage;
using shaar::extensions_host::RestoreStep;
using shaar::extensions_host::RestoreTargetState;
using shaar::extensions_host::RestoreThenCommit;
using shaar::extensions_host::TransferDone;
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

  // `loaded` profile pointers that are only ever counted, never used.
  GlobalExtensionStorage::Environment EnvironmentWithProfiles(size_t known,
                                                              size_t loaded) {
    GlobalExtensionStorage::Environment environment = Environment();
    environment.loaded_profiles = base::BindRepeating(
        [](size_t count) {
          return std::vector<Profile*>(count, reinterpret_cast<Profile*>(1));
        },
        loaded);
    environment.known_profile_count =
        base::BindRepeating([](size_t count) { return count; }, known);
    return environment;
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

// ---- Demotion: restore every holder, then flip, then delete ----

// One fake profile's restore. It records what the global set and the shared
// store looked like while it ran, then reports `success`.
struct RestoreLog {
  std::vector<std::string> events;
  std::vector<TransferDone> deferred;
};

RestoreStep ImmediateRestore(GlobalExtensionStorage* storage,
                             const std::string& extension_id,
                             const std::string& name,
                             bool success,
                             RestoreLog* log) {
  return base::BindOnce(
      [](GlobalExtensionStorage* storage, std::string extension_id,
         std::string name, bool success, RestoreLog* log, TransferDone done) {
        log->events.push_back(name + (storage->IsGlobal(extension_id)
                                          ? " while global"
                                          : " after flip"));
        std::move(done).Run(success);
      },
      storage, extension_id, name, success, log);
}

RestoreStep DeferredRestore(RestoreLog* log) {
  return base::BindOnce(
      [](RestoreLog* log, TransferDone done) {
        log->deferred.push_back(std::move(done));
      },
      log);
}

struct DemotionResult {
  bool finished = false;
  bool success = false;
};

TransferDone Record(DemotionResult* result) {
  return base::BindOnce(
      [](DemotionResult* result, bool success) {
        result->finished = true;
        result->success = success;
      },
      result);
}

TEST_F(GlobalExtensionStorageTest, DemotionRestoresEveryHolderBeforeTheGlobalSetChanges) {
  GlobalExtensionStorage storage(EnvironmentWithProfiles(3, 3));
  const std::string id = extension_->id();
  storage.SetGlobalIds({id, kOtherId});
  SetValue(storage.SharedCache(LOCAL), "token", "signed-in");

  RestoreLog log;
  std::vector<RestoreStep> restores;
  for (const char* name : {"profile A", "profile B", "profile C"})
    restores.push_back(ImmediateRestore(&storage, id, name, true, &log));
  DemotionResult result;
  DemoteExtension(storage, id, {kOtherId}, std::move(restores), Record(&result));
  RunOnBackend(base::DoNothing());

  EXPECT_TRUE(result.finished);
  EXPECT_TRUE(result.success);
  // All three profiles were restored while the extension was still global.
  EXPECT_EQ(log.events,
            std::vector<std::string>({"profile A while global",
                                      "profile B while global",
                                      "profile C while global"}));
  EXPECT_FALSE(storage.IsGlobal(id));
  EXPECT_TRUE(storage.IsGlobal(kOtherId));
  // Every known profile is loaded and restored, so the shared data is gone.
  EXPECT_FALSE(base::DirectoryExists(SharedRoot().AppendASCII(id)));
}

TEST_F(GlobalExtensionStorageTest, DemotionWaitsForTheSlowestRestore) {
  GlobalExtensionStorage storage(EnvironmentWithProfiles(2, 2));
  const std::string id = extension_->id();
  storage.SetGlobalIds({id});
  SetValue(storage.SharedCache(LOCAL), "token", "signed-in");

  RestoreLog log;
  std::vector<RestoreStep> restores;
  restores.push_back(DeferredRestore(&log));
  restores.push_back(DeferredRestore(&log));
  DemotionResult result;
  DemoteExtension(storage, id, {}, std::move(restores), Record(&result));
  ASSERT_EQ(log.deferred.size(), 2u);

  std::move(log.deferred[0]).Run(true);
  RunOnBackend(base::DoNothing());
  EXPECT_FALSE(result.finished);
  EXPECT_TRUE(storage.IsGlobal(id)) << "one holder is still copying";
  EXPECT_EQ(GetValue(storage.SharedCache(LOCAL), "token"), "signed-in");

  std::move(log.deferred[1]).Run(true);
  RunOnBackend(base::DoNothing());
  EXPECT_TRUE(result.finished);
  EXPECT_TRUE(result.success);
  EXPECT_FALSE(storage.IsGlobal(id));
}

TEST_F(GlobalExtensionStorageTest, FailedRestoreLeavesTheExtensionGlobalWithItsData) {
  GlobalExtensionStorage storage(EnvironmentWithProfiles(2, 2));
  const std::string id = extension_->id();
  storage.SetGlobalIds({id});
  SetValue(storage.SharedCache(LOCAL), "token", "signed-in");

  RestoreLog log;
  std::vector<RestoreStep> restores;
  restores.push_back(ImmediateRestore(&storage, id, "profile A", true, &log));
  restores.push_back(ImmediateRestore(&storage, id, "profile B", false, &log));
  DemotionResult result;
  DemoteExtension(storage, id, {}, std::move(restores), Record(&result));
  RunOnBackend(base::DoNothing());

  EXPECT_TRUE(result.finished);
  EXPECT_FALSE(result.success);
  EXPECT_TRUE(storage.IsGlobal(id));
  EXPECT_EQ(GetValue(storage.SharedCache(LOCAL), "token"), "signed-in");
}

TEST_F(GlobalExtensionStorageTest, ProfileGoneMidDemotionFailsAndStaysGlobal) {
  GlobalExtensionStorage storage(EnvironmentWithProfiles(2, 2));
  const std::string id = extension_->id();
  storage.SetGlobalIds({id});
  SetValue(storage.SharedCache(LOCAL), "token", "signed-in");

  // The profile's weak pointer is already dead when its restore starts.
  std::vector<RestoreStep> restores;
  restores.push_back(base::BindOnce(
      &shaar::extensions_host::RestoreProfileStorage, base::WeakPtr<Profile>(),
      extension_));
  DemotionResult result;
  DemoteExtension(storage, id, {}, std::move(restores), Record(&result));
  RunOnBackend(base::DoNothing());

  EXPECT_TRUE(result.finished);
  EXPECT_FALSE(result.success);
  EXPECT_TRUE(storage.IsGlobal(id));
  EXPECT_EQ(GetValue(storage.SharedCache(LOCAL), "token"), "signed-in");
}

TEST_F(GlobalExtensionStorageTest, DemotionFromAProfileWithoutTheExtensionStillRestoresHolders) {
  // The acting profile has no copy, so only the other holder has a step.
  GlobalExtensionStorage storage(EnvironmentWithProfiles(3, 3));
  const std::string id = extension_->id();
  storage.SetGlobalIds({id});
  SetValue(storage.SharedCache(LOCAL), "token", "signed-in");

  RestoreLog log;
  std::vector<RestoreStep> restores;
  restores.push_back(ImmediateRestore(&storage, id, "other holder", true, &log));
  DemotionResult result;
  DemoteExtension(storage, id, {}, std::move(restores), Record(&result));
  RunOnBackend(base::DoNothing());

  EXPECT_TRUE(result.success);
  EXPECT_EQ(log.events, std::vector<std::string>({"other holder while global"}));
  EXPECT_FALSE(storage.IsGlobal(id));
}

TEST_F(GlobalExtensionStorageTest, DemotionWithNoHolderDeletesSharedDataWhenEveryProfileIsLoaded) {
  GlobalExtensionStorage storage(EnvironmentWithProfiles(2, 2));
  const std::string id = extension_->id();
  storage.SetGlobalIds({id});
  SetValue(storage.SharedCache(LOCAL), "token", "orphaned");

  DemotionResult result;
  DemoteExtension(storage, id, {}, {}, Record(&result));
  RunOnBackend(base::DoNothing());

  EXPECT_TRUE(result.success);
  EXPECT_FALSE(storage.IsGlobal(id));
  EXPECT_FALSE(base::DirectoryExists(SharedRoot().AppendASCII(id)));
}

TEST_F(GlobalExtensionStorageTest, DemotionKeepsSharedDataWhileAKnownProfileIsNotLoaded) {
  // Three profiles exist, two are loaded: the third may still hold a copy.
  GlobalExtensionStorage storage(EnvironmentWithProfiles(3, 2));
  const std::string id = extension_->id();
  storage.SetGlobalIds({id});
  SetValue(storage.SharedCache(LOCAL), "token", "signed-in");

  RestoreLog log;
  std::vector<RestoreStep> restores;
  restores.push_back(ImmediateRestore(&storage, id, "profile A", true, &log));
  DemotionResult result;
  DemoteExtension(storage, id, {}, std::move(restores), Record(&result));
  RunOnBackend(base::DoNothing());

  EXPECT_TRUE(result.success);
  EXPECT_FALSE(storage.IsGlobal(id));
  EXPECT_TRUE(base::DirectoryExists(SharedRoot().AppendASCII(id)));
}

TEST_F(GlobalExtensionStorageTest, DemotingANonGlobalExtensionRestoresNothing) {
  GlobalExtensionStorage storage(EnvironmentWithProfiles(2, 2));
  const std::string id = extension_->id();
  storage.SetGlobalIds({kOtherId});
  SetValue(storage.SharedCache(LOCAL), "token", "unrelated");

  RestoreLog log;
  std::vector<RestoreStep> restores;
  restores.push_back(ImmediateRestore(&storage, id, "profile A", true, &log));
  DemotionResult result;
  DemoteExtension(storage, id, {kOtherId}, std::move(restores), Record(&result));

  EXPECT_TRUE(result.success);
  EXPECT_TRUE(log.events.empty());
  EXPECT_TRUE(storage.IsGlobal(kOtherId));
}

TEST_F(GlobalExtensionStorageTest, RestoreThenCommitRunsCommitOnlyAfterEveryStepSucceeded) {
  RestoreLog log;
  std::vector<RestoreStep> restores;
  restores.push_back(DeferredRestore(&log));
  restores.push_back(DeferredRestore(&log));
  bool committed = false;
  DemotionResult result;
  RestoreThenCommit(
      std::move(restores),
      base::BindOnce([](bool* committed) { *committed = true; }, &committed),
      Record(&result));
  std::move(log.deferred[1]).Run(true);
  EXPECT_FALSE(committed);
  std::move(log.deferred[0]).Run(true);
  EXPECT_TRUE(committed);
  EXPECT_TRUE(result.success);
}

TEST_F(GlobalExtensionStorageTest, RestoreThenCommitSkipsCommitWhenAnyStepFails) {
  RestoreLog log;
  std::vector<RestoreStep> restores;
  restores.push_back(DeferredRestore(&log));
  restores.push_back(DeferredRestore(&log));
  bool committed = false;
  DemotionResult result;
  RestoreThenCommit(
      std::move(restores),
      base::BindOnce([](bool* committed) { *committed = true; }, &committed),
      Record(&result));
  std::move(log.deferred[0]).Run(false);
  std::move(log.deferred[1]).Run(true);
  EXPECT_FALSE(committed);
  EXPECT_TRUE(result.finished);
  EXPECT_FALSE(result.success);
}

TEST_F(GlobalExtensionStorageTest, AllKnownProfilesLoadedNeedsEveryProfileOnDisk) {
  GlobalExtensionStorage all(EnvironmentWithProfiles(2, 2));
  EXPECT_TRUE(all.AllKnownProfilesLoaded());
  GlobalExtensionStorage some(EnvironmentWithProfiles(3, 2));
  EXPECT_FALSE(some.AllKnownProfilesLoaded());
}

TEST(ShaarGlobalExtensionRestoreTargetTest, AGoneProfileOrFrontendIsAFailedRestore) {
  EXPECT_EQ(ClassifyRestoreTarget(false, true, true), RestoreTargetState::kGone);
  EXPECT_EQ(ClassifyRestoreTarget(true, false, true), RestoreTargetState::kGone);
  EXPECT_EQ(ClassifyRestoreTarget(false, false, false), RestoreTargetState::kGone);
}

TEST(ShaarGlobalExtensionRestoreTargetTest, AnAreaThisBuildLacksHasNothingToRestore) {
  EXPECT_EQ(ClassifyRestoreTarget(true, true, false),
            RestoreTargetState::kNothingToRestore);
  EXPECT_EQ(ClassifyRestoreTarget(true, true, true), RestoreTargetState::kReady);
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
