// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/extensions/shaar_extensions.h"
#include "chrome/browser/shaar/extensions/shaar_extension_install.h"

#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/files/file_util.h"
#include "base/files/scoped_temp_dir.h"
#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/strings/utf_string_conversions.h"
#include "base/time/time.h"
#include "base/values.h"
#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "content/public/test/browser_task_environment.h"
#include "crypto/sha2.h"
#include "base/logging.h"
#include "extensions/browser/extension_error.h"
#include "extensions/browser/extension_install_prompt_client.h"
#include "extensions/common/install_warning.h"
#include "extensions/common/stack_frame.h"
#include "extensions/browser/install_prompt_data.h"
#include "extensions/common/extension.h"
#include "extensions/common/permissions/api_permission_set.h"
#include "extensions/common/permissions/manifest_permission_set.h"
#include "extensions/common/permissions/permission_set.h"
#include "extensions/common/permissions/permissions_data.h"
#include "extensions/common/url_pattern.h"
#include "extensions/common/url_pattern_set.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"

namespace {

TEST(ShaarExtensionsModuleTest,
     UnpackedConsentUsesParsedContentScriptHostPermissions) {
  base::ScopedTempDir extension_dir;
  ASSERT_TRUE(extension_dir.CreateUniqueTempDir());
  ASSERT_TRUE(base::WriteFile(extension_dir.GetPath().AppendASCII("content.js"),
                              "void 0;"));
  auto manifest = base::JSONReader::Read(
      R"({"manifest_version":3,"name":"Host access test","version":"1.0","permissions":["storage"],"content_scripts":[{"matches":["https://example.com/*"],"js":["content.js"]}]})",
      base::JSON_PARSE_RFC);
  ASSERT_TRUE(manifest && manifest->is_dict());
  std::u16string error;
  auto extension = extensions::Extension::Create(
      extension_dir.GetPath(), extensions::mojom::ManifestLocation::kUnpacked,
      manifest->GetDict(), extensions::Extension::NO_FLAGS, &error);
  ASSERT_TRUE(extension) << base::UTF16ToUTF8(error);
  ASSERT_TRUE(extension->permissions_data());

  extensions::InstallPromptData prompt(
      extensions::InstallPromptData::INSTALL_PROMPT);
  prompt.set_extension(extension.get());
  prompt.AddPermissionSet(extension->permissions_data()->active_permissions());
  ASSERT_GT(prompt.GetPermissionCount(), 0u);
  bool prompt_mentions_content_script_host = false;
  for (size_t index = 0; index < prompt.GetPermissionCount(); ++index) {
    if (prompt.GetPermission(index).find(u"example.com") !=
        std::u16string::npos) {
      prompt_mentions_content_script_host = true;
    }
  }
  EXPECT_TRUE(prompt_mentions_content_script_host);

  bool content_script_host_is_active = false;
  for (const auto& host :
       extension->permissions_data()->active_permissions().effective_hosts()) {
    if (host.GetAsString() == "https://example.com/*")
      content_script_host_is_active = true;
  }
  EXPECT_TRUE(content_script_host_is_active);
}

TEST(ShaarExtensionsModuleTest,
     EncodeExtensionErrorsIncludesConsoleAndInstallWarningsBounded) {
  const std::string ext_id(32, 'a');
  extensions::ErrorList console_errors;
  console_errors.push_back(std::make_unique<extensions::ManifestError>(
      ext_id, u"Invalid manifest permission", "permissions", u"unknown"));

  auto runtime_error = std::make_unique<extensions::RuntimeError>(
      ext_id, false, u"background.js", u"Uncaught ReferenceError: boom",
      extensions::StackTrace(), GURL("chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/background.js"),
      logging::LOGGING_ERROR, 0, 0, true);
  runtime_error->set_occurrences(4);
  console_errors.push_back(std::move(runtime_error));

  std::vector<extensions::InstallWarning> warnings;
  // Duplicate of manifest error message must not be repeated.
  warnings.emplace_back("Invalid manifest permission", "permissions");
  warnings.emplace_back("Unrecognized manifest key 'foo'.", "foo");

  base::ListValue encoded =
      shaar::extensions_host::EncodeExtensionErrors(console_errors, warnings);
  ASSERT_EQ(encoded.size(), 3u);

  const auto& first = encoded[0].GetDict();
  EXPECT_EQ(*first.FindString("type"), "manifest");
  EXPECT_EQ(*first.FindString("severity"), "warning");
  EXPECT_EQ(*first.FindString("message"), "Invalid manifest permission");
  EXPECT_EQ(*first.FindInt("occurrences"), 1);

  const auto& second = encoded[1].GetDict();
  EXPECT_EQ(*second.FindString("type"), "runtime");
  EXPECT_EQ(*second.FindString("severity"), "error");
  EXPECT_EQ(*second.FindString("message"), "Uncaught ReferenceError: boom");
  EXPECT_EQ(*second.FindString("source"), "background.js");
  EXPECT_EQ(*second.FindInt("occurrences"), 4);

  const auto& third = encoded[2].GetDict();
  EXPECT_EQ(*third.FindString("type"), "manifest");
  EXPECT_EQ(*third.FindString("severity"), "warning");
  EXPECT_EQ(*third.FindString("message"), "Unrecognized manifest key 'foo'.");
  EXPECT_EQ(*third.FindString("source"), "foo");
  EXPECT_EQ(*third.FindInt("occurrences"), 1);

  // Bounded at 50 entries even when many warnings are present.
  std::vector<extensions::InstallWarning> many_warnings;
  for (int i = 0; i < 80; ++i) {
    many_warnings.emplace_back("Warning #" + std::to_string(i), "key");
  }
  base::ListValue bounded = shaar::extensions_host::EncodeExtensionErrors(
      extensions::ErrorList(), many_warnings);
  EXPECT_EQ(bounded.size(), 50u);
}

TEST(ShaarExtensionsModuleTest, ComponentExtensionsStayInternal) {
  using extensions::mojom::ManifestLocation;
  EXPECT_FALSE(
      shaar::extensions_host::ShouldListLocation(ManifestLocation::kComponent));
  EXPECT_FALSE(shaar::extensions_host::ShouldListLocation(
      ManifestLocation::kExternalComponent));
  EXPECT_TRUE(
      shaar::extensions_host::ShouldListLocation(ManifestLocation::kInternal));
}

TEST(ShaarExtensionsModuleTest, WebStoreFitAllowsLoopbackOnlyInTesting) {
  using shaar::extensions_host::WebStoreFitURLAllowed;
  EXPECT_TRUE(WebStoreFitURLAllowed(
      GURL("https://chromewebstore.google.com/detail/example"), false));
  EXPECT_TRUE(WebStoreFitURLAllowed(
      GURL("http://127.0.0.1:43129/web-store-fit"), true));
  EXPECT_FALSE(WebStoreFitURLAllowed(
      GURL("http://127.0.0.1:43129/web-store-fit"), false));
  EXPECT_FALSE(WebStoreFitURLAllowed(
      GURL("http://localhost:43129/web-store-fit"), true));
  EXPECT_FALSE(WebStoreFitURLAllowed(
      GURL("http://127.0.0.2:43129/web-store-fit"), true));
  EXPECT_FALSE(WebStoreFitURLAllowed(
      GURL("http://127.0.0.1:43129/other"), true));
}

TEST(ShaarExtensionsModuleTest, FrameworkDevToolsHavePinnedIdentities) {
  EXPECT_EQ(shaar::extensions_host::FrameworkDevToolsID("react"),
            "fmkadmapgofadopljbjfkapdkoienihi");
  EXPECT_EQ(shaar::extensions_host::FrameworkDevToolsID("vue"),
            "nhdogjmejiglipccpnnnanhbledajbpd");
  EXPECT_EQ(shaar::extensions_host::FrameworkDevToolsID("angular"),
            "ienfalfjdbdpebioblfackkekamfmbnh");
  EXPECT_TRUE(shaar::extensions_host::FrameworkDevToolsID("other").empty());
}

TEST(ShaarExtensionsModuleTest, FrameworkDevToolsPathCannotEscapeBundle) {
  base::ScopedTempDir bundle;
  ASSERT_TRUE(bundle.CreateUniqueTempDir());
  const base::FilePath root = bundle.GetPath().Append("FrameworkDevTools");
  ASSERT_TRUE(base::CreateDirectory(root.Append("react")));
  EXPECT_TRUE(shaar::extensions_host::ValidFrameworkDevToolsPath(
      root, root.Append("react")));
  EXPECT_FALSE(shaar::extensions_host::ValidFrameworkDevToolsPath(
      root, root.Append("../foreign")));
  EXPECT_FALSE(shaar::extensions_host::ValidFrameworkDevToolsPath(
      root, root.Append("missing")));
  ASSERT_TRUE(
      base::CreateSymbolicLink(root.Append("react"), root.Append("linked")));
  EXPECT_FALSE(shaar::extensions_host::ValidFrameworkDevToolsPath(
      root, root.Append("linked")));
}

TEST(ShaarExtensionsModuleTest, FrameworkDevToolsManifestRejectsRemoteHosts) {
  const std::string local =
      R"({"host_permissions":["http://localhost/*"],"content_scripts":[{"matches":["http://127.0.0.1/*"]}],"web_accessible_resources":[{"matches":["https://localhost/*"]}]})";
  const std::string remote =
      R"({"host_permissions":["https://example.com/*"],"content_scripts":[{"matches":["http://localhost/*"]}]})";
  const std::string remote_script =
      R"({"host_permissions":["http://localhost/*"],"content_scripts":[{"matches":["<all_urls>"]}]})";
  EXPECT_TRUE(shaar::extensions_host::FrameworkDevToolsManifestIsLocal(local));
  EXPECT_FALSE(
      shaar::extensions_host::FrameworkDevToolsManifestIsLocal(remote));
  EXPECT_FALSE(
      shaar::extensions_host::FrameworkDevToolsManifestIsLocal(remote_script));
}

class EmptyProfileServices final : public shaar::ProfileServices {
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

shaar_error_code Submit(shaar::ShaarEngineContext* context,
                        shaar_scope scope,
                        shaar_operation operation,
                        const std::string& args,
                        shaar_error* error) {
  return HandleExtensionsOperation(
      context, reinterpret_cast<shaar_engine*>(1), scope, nullptr, nullptr,
      operation, {args.data(), args.size()}, 1,
      [](void*, const shaar_result*) {}, nullptr, error);
}

TEST(ShaarExtensionsModuleTest, RegistrationAddsOnlyExtensionOperationRange) {
  ShaarModuleRegistry registry;
  shaar_extensions_register(&registry);
  EXPECT_NE(registry.Find(SHAAR_OP_EXTENSION_LIST), nullptr);
  EXPECT_NE(registry.Find(SHAAR_OP_EXTENSION_POPUP_CLOSE), nullptr);
  EXPECT_NE(registry.Find(SHAAR_OP_EXTENSION_WEB_STORE_ZOOM), nullptr);
  EXPECT_NE(registry.Find(SHAAR_OP_EXTENSION_ACTION_STATE), nullptr);
  EXPECT_NE(registry.Find(SHAAR_OP_EXTENSION_MANAGER_OPEN), nullptr);
  EXPECT_EQ(registry.Find(SHAAR_OP_TAB_FIND), nullptr);
  const auto* module = static_cast<const shaar::ExtensionsModuleHandlers*>(
      registry.FindModule(SHAAR_MODULE_EXTENSIONS));
  ASSERT_NE(module, nullptr);
  EXPECT_EQ(module->submit, &HandleExtensionsOperation);
}

TEST(ShaarExtensionsModuleTest, RejectsUnknownListFieldsBeforeProfileLookup) {
  EmptyProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = reinterpret_cast<shaar_profile*>(1);
  shaar_error error = {};
  error.size = sizeof(error);
  EXPECT_EQ(Submit(&context, scope, SHAAR_OP_EXTENSION_LIST,
                   R"({"schemaVersion":1,"unexpected":true})", &error),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(profiles.resolve_calls, 0);
}

TEST(ShaarExtensionsModuleTest,
     RejectsPrivateMutationWithoutResolvingRegularProfile) {
  EmptyProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.private_session = reinterpret_cast<shaar_private_session*>(1);
  shaar_error error = {};
  error.size = sizeof(error);
  EXPECT_EQ(
      Submit(
          &context, scope, SHAAR_OP_EXTENSION_MANAGE,
          R"({"schemaVersion":1,"action":"uninstall","extensionId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"})",
          &error),
      SHAAR_PRIVATE_DISALLOWED);
  EXPECT_EQ(profiles.resolve_calls, 0);
}

TEST(ShaarExtensionsModuleTest, RejectsMalformedExtensionIDs) {
  EmptyProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = reinterpret_cast<shaar_profile*>(1);
  shaar_error error = {};
  error.size = sizeof(error);
  EXPECT_EQ(
      Submit(
          &context, scope, SHAAR_OP_EXTENSION_MANAGE,
          R"({"schemaVersion":1,"action":"uninstall","extensionId":"../bad"})",
          &error),
      SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(profiles.resolve_calls, 0);
}

TEST(ShaarExtensionsModuleTest,
     RejectsMalformedWebStoreFitBeforeProfileLookup) {
  EmptyProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = reinterpret_cast<shaar_profile*>(1);
  shaar_error error = {};
  error.size = sizeof(error);
  EXPECT_EQ(
      Submit(&context, scope, SHAAR_OP_EXTENSION_WEB_STORE_ZOOM,
             R"({"schemaVersion":1,"zoomFactor":-5,"appliedZoom":1})", &error),
      SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(profiles.resolve_calls, 0);
}

TEST(ShaarExtensionsModuleTest,
     RejectsMalformedActionStateBeforeProfileLookup) {
  EmptyProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = reinterpret_cast<shaar_profile*>(1);
  shaar_error error = {};
  error.size = sizeof(error);
  EXPECT_EQ(Submit(&context, scope, SHAAR_OP_EXTENSION_ACTION_STATE,
                   R"({"schemaVersion":1,"extensionId":"../bad"})", &error),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(profiles.resolve_calls, 0);
}

TEST(ShaarExtensionsModuleTest, SharedInstallRequiresApprovedVersion) {
  EmptyProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = reinterpret_cast<shaar_profile*>(1);
  shaar_error error = {};
  error.size = sizeof(error);
  EXPECT_EQ(
      Submit(
          &context, scope, SHAAR_OP_EXTENSION_MANAGE,
          R"({"schemaVersion":1,"action":"install","extensionId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","source":"sharedHome"})",
          &error),
      SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(profiles.resolve_calls, 0);
  EXPECT_EQ(
      Submit(
          &context, scope, SHAAR_OP_EXTENSION_MANAGE,
          R"({"schemaVersion":1,"action":"install","extensionId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","source":"sharedHome","approvedVersion":"1.2.3"})",
          &error),
      SHAAR_NOT_FOUND);
  EXPECT_EQ(profiles.resolve_calls, 1);
}

TEST(ShaarExtensionsModuleTest,
     ManagerOpenRejectsUntrustedFieldsBeforeProfileLookup) {
  EmptyProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = reinterpret_cast<shaar_profile*>(1);
  shaar_error error = {};
  error.size = sizeof(error);
  EXPECT_EQ(Submit(&context, scope, SHAAR_OP_EXTENSION_MANAGER_OPEN,
                   R"({"schemaVersion":1,"bundlePath":"../ExtensionManager"})",
                   &error),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(profiles.resolve_calls, 0);
}

TEST(ShaarExtensionsModuleTest,
     PopupCloseRejectsUnknownFieldsBeforeProfileLookup) {
  EmptyProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope scope = {};
  scope.size = sizeof(scope);
  scope.profile = reinterpret_cast<shaar_profile*>(1);
  shaar_error error = {};
  error.size = sizeof(error);
  EXPECT_EQ(
      Submit(&context, scope, SHAAR_OP_EXTENSION_POPUP_CLOSE,
             R"({"schemaVersion":1,"popupId":"popup","other":1})", &error),
      SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(profiles.resolve_calls, 0);
}

TEST(ShaarExtensionsModuleTest, PopupViewRejectsMissingOwner) {
  constexpr char kPopup[] = "popup";
  EXPECT_EQ(shaar_extension_popup_view(nullptr, nullptr,
                                       {kPopup, sizeof(kPopup) - 1}),
            nullptr);
}

TEST(ShaarExtensionsModuleTest, PopupURLMustBelongToOwningExtension) {
  EXPECT_TRUE(shaar::extensions_host::ValidPopupOrigin(
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      GURL("chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/popup.html")));
  EXPECT_FALSE(shaar::extensions_host::ValidPopupOrigin(
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      GURL("chrome-extension://bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/popup.html")));
  EXPECT_FALSE(shaar::extensions_host::ValidPopupOrigin(
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", GURL("https://example.com/popup")));
}

TEST(ShaarExtensionsModuleTest, ProbeComponentRequiresOwnedMarkedDirectory) {
  base::ScopedTempDir temp;
  ASSERT_TRUE(temp.CreateUniqueTempDir());
  const auto root = temp.GetPath().Append("arcusis-engine-probe-owned");
  const auto data_root = root.Append("Chromium");
  const auto extension = root.Append("Extension");
  ASSERT_TRUE(base::CreateDirectory(data_root));
  ASSERT_TRUE(base::CreateDirectory(extension));
  EXPECT_FALSE(
      shaar::extensions_host::ValidProbeExtensionPath(data_root, extension));
  ASSERT_TRUE(base::WriteFile(root.Append(".arcusis-probe"),
                              "arcusis-engine-probe-v1\n"));
  EXPECT_TRUE(
      shaar::extensions_host::ValidProbeExtensionPath(data_root, extension));
  EXPECT_FALSE(shaar::extensions_host::ValidProbeExtensionPath(
      data_root, root.Append("Other")));
  const auto outside = temp.GetPath().Append("outside");
  ASSERT_TRUE(base::CreateDirectory(outside));
  EXPECT_FALSE(
      shaar::extensions_host::ValidProbeExtensionPath(data_root, outside));
}

TEST(ShaarExtensionsModuleTest, ProbeComponentRejectsMissingEngineAndProfile) {
  shaar_error error = {};
  error.size = sizeof(error);
  shaar_bytes extension_id = {};
  constexpr char kPath[] = "/tmp/fixture/Extension";
  EXPECT_EQ(
      shaar_test_load_component_extension(
          nullptr, nullptr, {kPath, sizeof(kPath) - 1}, &extension_id, &error),
      SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(extension_id.data, nullptr);
}

TEST(ShaarExtensionsModuleTest, SharedInstallDoesNotConfirmOlderVersion) {
  EXPECT_FALSE(SharedHomeVersionSatisfied("1.1", "1.2"));
  EXPECT_TRUE(SharedHomeVersionSatisfied("1.2", "1.2"));
  EXPECT_TRUE(SharedHomeVersionSatisfied("1.3", "1.2"));
}

struct ManageFixture {
  EmptyProfileServices profiles;
  shaar::ShaarEngineContext context{&profiles, nullptr};
  shaar_scope scope = {};
  shaar_error error = {};

  ManageFixture() {
    scope.size = sizeof(scope);
    scope.profile = reinterpret_cast<shaar_profile*>(1);
    error.size = sizeof(error);
  }

  shaar_error_code Send(shaar_operation operation, const std::string& json) {
    return Submit(&context, scope, operation, json, &error);
  }
};

std::string ManifestV3() {
  return R"({"manifest_version":3,"name":"Probe","version":"1.0.0"})";
}

TEST(ShaarExtensionsModuleTest, DeveloperModeSchemaStopsBeforeProfileLookup) {
  ManageFixture fixture;
  EXPECT_EQ(fixture.Send(SHAAR_OP_EXTENSION_MANAGE,
                         R"({"schemaVersion":1,"action":"setDeveloperMode"})"),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(fixture.profiles.resolve_calls, 0);
  EXPECT_EQ(
      fixture.Send(
          SHAAR_OP_EXTENSION_MANAGE,
          R"({"schemaVersion":1,"action":"setDeveloperMode","enabled":true,"other":1})"),
      SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(fixture.profiles.resolve_calls, 0);
}

TEST(ShaarExtensionsModuleTest, DeveloperModeReachesProfileWhenSchemaIsValid) {
  ManageFixture fixture;
  EXPECT_EQ(
      fixture.Send(
          SHAAR_OP_EXTENSION_MANAGE,
          R"({"schemaVersion":1,"action":"setDeveloperMode","enabled":true})"),
      SHAAR_NOT_FOUND);
  EXPECT_EQ(fixture.profiles.resolve_calls, 1);
}

TEST(ShaarExtensionsModuleTest, UnpackedSchemaRejectsUnsafePaths) {
  ManageFixture fixture;
  EXPECT_EQ(fixture.Send(
                SHAAR_OP_EXTENSION_MANAGE,
                R"({"schemaVersion":1,"action":"loadUnpacked","path":"ext"})"),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(
      fixture.Send(
          SHAAR_OP_EXTENSION_MANAGE,
          R"({"schemaVersion":1,"action":"loadUnpacked","path":"/tmp/shaar/../etc"})"),
      SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(fixture.profiles.resolve_calls, 0);
}

TEST(ShaarExtensionsModuleTest, UnpackedSchemaRejectsManifestVersion2) {
  base::ScopedTempDir temp;
  ASSERT_TRUE(temp.CreateUniqueTempDir());
  ASSERT_TRUE(base::WriteFile(
      temp.GetPath().Append("manifest.json"),
      R"({"manifest_version":2,"name":"Probe","version":"1.0.0"})"));
  ManageFixture fixture;
  const std::string json =
      std::string(R"({"schemaVersion":1,"action":"loadUnpacked","path":")") +
      temp.GetPath().AsUTF8Unsafe() + "\"}";
  EXPECT_EQ(fixture.Send(SHAAR_OP_EXTENSION_MANAGE, json),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(fixture.profiles.resolve_calls, 0);
}

TEST(ShaarExtensionsModuleTest, UnpackedManifestV3ReachesProfileLookup) {
  base::ScopedTempDir temp;
  ASSERT_TRUE(temp.CreateUniqueTempDir());
  ASSERT_TRUE(
      base::WriteFile(temp.GetPath().Append("manifest.json"), ManifestV3()));
  ManageFixture fixture;
  const std::string json =
      std::string(R"({"schemaVersion":1,"action":"loadUnpacked","path":")") +
      temp.GetPath().AsUTF8Unsafe() + "\"}";
  EXPECT_EQ(fixture.Send(SHAAR_OP_EXTENSION_MANAGE, json), SHAAR_NOT_FOUND);
  EXPECT_EQ(fixture.profiles.resolve_calls, 1);
}

TEST(ShaarExtensionsModuleTest, UnpackedFolderRejectsSymlink) {
  base::ScopedTempDir temp;
  ASSERT_TRUE(temp.CreateUniqueTempDir());
  const base::FilePath real = temp.GetPath().Append("real");
  ASSERT_TRUE(base::CreateDirectory(real));
  ASSERT_TRUE(base::WriteFile(real.Append("manifest.json"), ManifestV3()));
  const base::FilePath linked = temp.GetPath().Append("linked");
  ASSERT_TRUE(base::CreateSymbolicLink(real, linked));
  const base::FilePath absolute_real = base::MakeAbsoluteFilePath(real);
  ASSERT_FALSE(absolute_real.empty());
  base::FilePath resolved;
  EXPECT_EQ(shaar::extensions_host::InspectUnpackedFolder(linked, &resolved),
            shaar::extensions_host::UnpackedFolderStatus::kOk);
  EXPECT_EQ(resolved, absolute_real);
  EXPECT_EQ(shaar::extensions_host::InspectUnpackedFolder(real, &resolved),
            shaar::extensions_host::UnpackedFolderStatus::kOk);
  EXPECT_EQ(resolved, absolute_real);

  const base::FilePath outside = temp.GetPath().Append("outside.json");
  ASSERT_TRUE(base::WriteFile(outside, ManifestV3()));
  const base::FilePath escaped = temp.GetPath().Append("escaped");
  ASSERT_TRUE(base::CreateDirectory(escaped));
  ASSERT_TRUE(
      base::CreateSymbolicLink(outside, escaped.Append("manifest.json")));
  EXPECT_EQ(shaar::extensions_host::InspectUnpackedFolder(escaped),
            shaar::extensions_host::UnpackedFolderStatus::kInvalid);
}

TEST(ShaarExtensionsModuleTest, AcceptedFolderMustStillBeTheSame) {
  using shaar::extensions_host::CheckAcceptedFolder;
  using shaar::extensions_host::InstallDecline;
  base::ScopedTempDir temp;
  ASSERT_TRUE(temp.CreateUniqueTempDir());
  const base::FilePath manifest = temp.GetPath().Append("manifest.json");
  ASSERT_TRUE(base::WriteFile(manifest, ManifestV3()));
  const std::string accepted = crypto::SHA256HashString(ManifestV3());
  base::FilePath resolved;
  EXPECT_EQ(CheckAcceptedFolder(true, temp.GetPath(), accepted, &resolved),
            std::nullopt);
  EXPECT_EQ(resolved, base::MakeAbsoluteFilePath(temp.GetPath()));
  EXPECT_EQ(CheckAcceptedFolder(false, temp.GetPath(), accepted, &resolved),
            InstallDecline::kDeveloperModeOff);
  ASSERT_TRUE(base::AppendToFile(manifest, " "));
  EXPECT_EQ(CheckAcceptedFolder(true, temp.GetPath(), accepted, &resolved),
            InstallDecline::kFolderChanged);
  ASSERT_TRUE(base::DeleteFile(manifest));
  EXPECT_EQ(CheckAcceptedFolder(true, temp.GetPath(), accepted, &resolved),
            InstallDecline::kFolderChanged);
}

TEST(ShaarExtensionsModuleTest, SiteAccessSchemaStopsBeforeProfileLookup) {
  ManageFixture fixture;
  EXPECT_EQ(
      fixture.Send(
          SHAAR_OP_EXTENSION_MANAGE,
          R"({"schemaVersion":1,"action":"setSiteAccess","extensionId":"../bad","access":"onClick","origin":"https://example.com"})"),
      SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(
      fixture.Send(
          SHAAR_OP_EXTENSION_MANAGE,
          R"({"schemaVersion":1,"action":"setSiteAccess","extensionId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","access":"everywhere","origin":"https://example.com"})"),
      SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(
      fixture.Send(
          SHAAR_OP_EXTENSION_MANAGE,
          R"({"schemaVersion":1,"action":"setSiteAccess","extensionId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","access":"onClick","origin":"https://example.com/path"})"),
      SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(fixture.profiles.resolve_calls, 0);
}

TEST(ShaarExtensionsModuleTest, SiteAccessReachesProfileWhenSchemaIsValid) {
  ManageFixture fixture;
  EXPECT_EQ(
      fixture.Send(
          SHAAR_OP_EXTENSION_MANAGE,
          R"({"schemaVersion":1,"action":"setSiteAccess","extensionId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","access":"onSite","origin":"https://example.com"})"),
      SHAAR_NOT_FOUND);
  EXPECT_EQ(fixture.profiles.resolve_calls, 1);
}

TEST(ShaarExtensionsModuleTest, UnknownManageActionStopsBeforeProfileLookup) {
  ManageFixture fixture;
  EXPECT_EQ(
      fixture.Send(
          SHAAR_OP_EXTENSION_MANAGE,
          R"({"schemaVersion":1,"action":"pin","extensionId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"})"),
      SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(fixture.profiles.resolve_calls, 0);
}

TEST(ShaarExtensionsModuleTest, InstallDecisionSchemaReachesProfileLookup) {
  ManageFixture fixture;
  EXPECT_EQ(fixture.Send(
                SHAAR_OP_EXTENSION_INSTALL_DECISION,
                R"({"schemaVersion":1,"consentRequestId":"","accepted":true})"),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(fixture.profiles.resolve_calls, 0);
  EXPECT_EQ(
      fixture.Send(
          SHAAR_OP_EXTENSION_INSTALL_DECISION,
          R"({"schemaVersion":1,"consentRequestId":"7","accepted":false})"),
      SHAAR_NOT_FOUND);
  EXPECT_EQ(fixture.profiles.resolve_calls, 1);
}

TEST(ShaarExtensionsModuleTest, InstallPromptTypesMatchTheApp) {
  using shaar::extensions_host::InstallPromptEventType;
  const auto install = InstallPromptEventType(0);
  const auto external = InstallPromptEventType(5);
  const auto remote = InstallPromptEventType(8);
  const auto reenable = InstallPromptEventType(3);
  const auto permissions = InstallPromptEventType(4);
  const auto repair = InstallPromptEventType(9);
  ASSERT_TRUE(install.has_value());
  ASSERT_TRUE(external.has_value());
  ASSERT_TRUE(remote.has_value());
  ASSERT_TRUE(reenable.has_value());
  ASSERT_TRUE(permissions.has_value());
  ASSERT_TRUE(repair.has_value());
  EXPECT_EQ(*install, "install");
  EXPECT_EQ(*external, "install");
  EXPECT_EQ(*remote, "install");
  EXPECT_EQ(*reenable, "re-enable");
  EXPECT_EQ(*permissions, "permissions");
  EXPECT_EQ(*repair, "repair");
  EXPECT_FALSE(InstallPromptEventType(13).has_value());
  EXPECT_FALSE(InstallPromptEventType(15).has_value());
}

using shaar::extensions_host::CheckInstallPrompt;
using shaar::extensions_host::DeclinedInstall;
using shaar::extensions_host::DeclineInstall;
using shaar::extensions_host::InstallDecline;
using shaar::extensions_host::InstallPromptFacts;
using PromptClient = extensions::ExtensionInstallPromptClient;

struct SeenEvent {
  shaar_event_kind kind;
  std::string profile_id;
  std::string window_id;
  std::string tab_id;
  base::DictValue payload;
};

// Engine 70 ends each of these prompts without an event.
class ShaarInstallDeclineTest : public testing::Test {
 protected:
  void SetUp() override {
    static constexpr char kDataRoot[] = ".";
    shaar_config config = {};
    config.size = sizeof(config);
    config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
    config.data_root = {kDataRoot, sizeof(kDataRoot) - 1};
    config.on_event = &ShaarInstallDeclineTest::OnEvent;
    config.event_context = this;
    shaar_error error = {.size = sizeof(shaar_error)};
    ASSERT_EQ(shaar_engine_create(&config, &engine_, &error), SHAAR_OK);
  }

  void TearDown() override { shaar_engine_release(engine_); }

  static void OnEvent(void* context, const shaar_event* event) {
    auto* test = static_cast<ShaarInstallDeclineTest*>(context);
    auto payload = base::JSONReader::Read(
        std::string(event->payload_json.data, event->payload_json.size),
        base::JSON_PARSE_RFC);
    ASSERT_TRUE(payload && payload->is_dict());
    test->events_.push_back(
        {event->kind,
         std::string(event->profile_id.data, event->profile_id.size),
         std::string(event->window_id.data, event->window_id.size),
         std::string(event->tab_id.data, event->tab_id.size),
         std::move(payload->GetDict())});
    if (test->decline_during_event_) {
      test->decline_during_event_ = false;
      test->Decline(InstallDecline::kEventNotDelivered);
    }
  }

  shaar::windows_tabs::SelectedRegularTab Tab() {
    return {engine_, nullptr, nullptr, "profile-a", "window-a", "tab-a"};
  }

  PromptClient::DoneCallback Done() {
    return base::BindOnce(
        [](std::vector<PromptClient::Result>* results,
           PromptClient::DoneCallbackPayload payload) {
          results->push_back(payload.result);
        },
        &results_);
  }

  void Decline(InstallDecline reason) {
    DeclinedInstall declined;
    declined.tab = Tab();
    declined.user_gesture = true;
    DeclineInstall(reason, std::move(declined), Done());
  }

  static void OnReply(void* context, const shaar_result* result) {
    static_cast<ShaarInstallDeclineTest*>(context)->replies_.emplace_back(
        result->payload_json.data, result->payload_json.size);
  }

  // Answers "request-a", whose page no longer exists.
  void Answer(bool accepted) {
    shaar_error error = {.size = sizeof(shaar_error)};
    EXPECT_EQ(shaar::extensions_host::ResolveInstallDecision(
                  nullptr, engine_, nullptr, nullptr, nullptr, "profile-a",
                  "request-a", accepted, &ShaarInstallDeclineTest::OnReply,
                  this, 1, &error),
              SHAAR_OK);
  }

  content::BrowserTaskEnvironment task_environment_{
      base::test::TaskEnvironment::TimeSource::MOCK_TIME};
  std::vector<std::string> replies_;
  shaar_engine* engine_ = nullptr;
  std::vector<SeenEvent> events_;
  std::vector<PromptClient::Result> results_;
  bool decline_during_event_ = false;
};

TEST_F(ShaarInstallDeclineTest, EveryReasonCancelsThePromptAndReachesTheApp) {
  const std::pair<InstallDecline, const char*> reasons[] = {
      {InstallDecline::kNoCallback, "noCallback"},
      {InstallDecline::kEngineNotReady, "engineNotReady"},
      {InstallDecline::kInvalidMetadata, "invalidMetadata"},
      {InstallDecline::kNoSelectedTab, "noSelectedTab"},
      {InstallDecline::kPageNotAllowed, "pageNotAllowed"},
      {InstallDecline::kTooManyPending, "tooManyPending"},
      {InstallDecline::kSerializationFailed, "serializationFailed"},
      {InstallDecline::kEventNotDelivered, "eventNotDelivered"},
      {InstallDecline::kTimedOut, "timedOut"},
      {InstallDecline::kPageChanged, "pageChanged"},
      {InstallDecline::kDeveloperModeOff, "developerModeOff"},
      {InstallDecline::kFolderChanged, "folderChanged"},
      {InstallDecline::kLoadFailed, "loadFailed"},
  };
  for (const auto& [reason, text] : reasons) {
    SCOPED_TRACE(text);
    events_.clear();
    results_.clear();
    Decline(reason);
    task_environment_.RunUntilIdle();
    EXPECT_EQ(results_, std::vector<PromptClient::Result>{
                            PromptClient::Result::USER_CANCELED});
    ASSERT_EQ(events_.size(), 1u);
    EXPECT_EQ(events_[0].kind, SHAAR_EVENT_EXTENSION);
    EXPECT_EQ(events_[0].profile_id, "profile-a");
    EXPECT_EQ(events_[0].window_id, "window-a");
    EXPECT_EQ(events_[0].tab_id, "tab-a");
    // The whole payload: no address, title, extension or profile in it.
    EXPECT_EQ(events_[0].payload, base::DictValue()
                                      .Set("schemaVersion", 1)
                                      .Set("kind", "installDeclined")
                                      .Set("reason", text)
                                      .Set("userGesture", true));
  }
}

TEST_F(ShaarInstallDeclineTest, MissingCallbackStillReachesTheApp) {
  DeclinedInstall declined;
  declined.tab = Tab();
  DeclineInstall(InstallDecline::kNoCallback, std::move(declined), {});
  task_environment_.RunUntilIdle();
  ASSERT_EQ(events_.size(), 1u);
  EXPECT_EQ(events_[0].payload.FindBool("userGesture"), false);
}

TEST_F(ShaarInstallDeclineTest, UnansweredRequestTimesOutWithItsRequestID) {
  shaar::extensions_host::AddPendingInstallForTesting("request-a", Tab(), true,
                                                      Done());
  task_environment_.FastForwardBy(base::Minutes(2) - base::Seconds(1));
  EXPECT_TRUE(results_.empty());
  EXPECT_TRUE(events_.empty());
  task_environment_.FastForwardBy(base::Seconds(1));
  EXPECT_EQ(results_.size(), 1u);
  ASSERT_EQ(events_.size(), 1u);
  const std::string* reason = events_[0].payload.FindString("reason");
  const std::string* request_id = events_[0].payload.FindString("requestId");
  ASSERT_TRUE(reason && request_id);
  EXPECT_EQ(*reason, "timedOut");
  EXPECT_EQ(*request_id, "request-a");
  EXPECT_EQ(events_[0].payload.FindBool("userGesture"), true);
}

TEST_F(ShaarInstallDeclineTest, AcceptedRequestWhosePageIsGoneReachesTheApp) {
  shaar::extensions_host::AddPendingInstallForTesting("request-a", Tab(), false,
                                                      Done());
  Answer(true);
  task_environment_.RunUntilIdle();
  EXPECT_EQ(results_, std::vector<PromptClient::Result>{
                          PromptClient::Result::USER_CANCELED});
  EXPECT_EQ(replies_, std::vector<std::string>{
                          R"({"schemaVersion":1,"installed":false})"});
  ASSERT_EQ(events_.size(), 1u);
  EXPECT_EQ(events_[0].payload, base::DictValue()
                                    .Set("schemaVersion", 1)
                                    .Set("kind", "installDeclined")
                                    .Set("reason", "pageChanged")
                                    .Set("userGesture", true)
                                    .Set("requestId", "request-a"));
}

TEST_F(ShaarInstallDeclineTest, RequestThePersonRefusedSendsNoEvent) {
  shaar::extensions_host::AddPendingInstallForTesting("request-a", Tab(), true,
                                                      Done());
  Answer(false);
  task_environment_.RunUntilIdle();
  EXPECT_EQ(results_.size(), 1u);
  EXPECT_EQ(replies_.size(), 1u);
  EXPECT_TRUE(events_.empty());
}

TEST_F(ShaarInstallDeclineTest, DeclineInsideAnotherEventIsStillDelivered) {
  decline_during_event_ = true;
  Decline(InstallDecline::kPageNotAllowed);
  task_environment_.RunUntilIdle();
  ASSERT_EQ(events_.size(), 2u);
  const std::string* reason = events_[1].payload.FindString("reason");
  ASSERT_TRUE(reason);
  EXPECT_EQ(*reason, "eventNotDelivered");
}

TEST_F(ShaarInstallDeclineTest, NoTabOrNoEngineOnlyCancelsThePrompt) {
  DeclineInstall(InstallDecline::kNoSelectedTab, DeclinedInstall(), Done());
  Decline(InstallDecline::kEngineNotReady);
  shaar_engine_release(engine_);
  task_environment_.RunUntilIdle();
  EXPECT_EQ(results_.size(), 2u);
  EXPECT_TRUE(events_.empty());
}

TEST(ShaarExtensionsModuleTest, InstallPromptCheckNamesTheFirstProblem) {
  InstallPromptFacts facts = {.has_callback = true,
                              .engine_ready = true,
                              .metadata_valid = true,
                              .has_selected_tab = true,
                              .page_allowed = true,
                              .pending_count = 7};
  EXPECT_EQ(CheckInstallPrompt(facts), std::nullopt);
  facts.pending_count = 8;
  EXPECT_EQ(CheckInstallPrompt(facts), InstallDecline::kTooManyPending);
  facts.page_allowed = false;
  EXPECT_EQ(CheckInstallPrompt(facts), InstallDecline::kPageNotAllowed);
  facts.has_selected_tab = false;
  EXPECT_EQ(CheckInstallPrompt(facts), InstallDecline::kNoSelectedTab);
  facts.metadata_valid = false;
  EXPECT_EQ(CheckInstallPrompt(facts), InstallDecline::kInvalidMetadata);
  facts.engine_ready = false;
  EXPECT_EQ(CheckInstallPrompt(facts), InstallDecline::kEngineNotReady);
  facts.has_callback = false;
  EXPECT_EQ(CheckInstallPrompt(facts), InstallDecline::kNoCallback);
}

TEST(ShaarExtensionsModuleTest,
     PopupTargetRequiresSameRegularProfileAndWindow) {
  using shaar::extensions_host::CanUsePopupTarget;
  using shaar::extensions_host::PopupTargetFacts;

  const PopupTargetFacts valid = {
      .engine_quitting = false,
      .window_closing = false,
      .browser_closing = false,
      .browser_is_off_the_record = false,
      .browser_matches_window_profile = true,
      .browser_is_active_in_window = true,
      .active_tab_matches_browser = true,
      .active_tab_matches_window = true,
      .active_tab_is_closing_tab = false,
  };
  EXPECT_TRUE(CanUsePopupTarget(valid, /*require_active_browser=*/false));
  EXPECT_TRUE(CanUsePopupTarget(valid, /*require_active_browser=*/true));

  // Retargeting on owner tab close works even when the profile's browser is
  // temporarily inactive (e.g., hidden behind a WebKit tab), while prompts
  // require the profile's browser to be active in the window.
  PopupTargetFacts hidden_profile = valid;
  hidden_profile.browser_is_active_in_window = false;
  EXPECT_TRUE(
      CanUsePopupTarget(hidden_profile, /*require_active_browser=*/false));
  EXPECT_FALSE(
      CanUsePopupTarget(hidden_profile, /*require_active_browser=*/true));

  // Never retarget to the closing tab itself (no remaining tab in profile).
  PopupTargetFacts last_tab = valid;
  last_tab.active_tab_is_closing_tab = true;
  EXPECT_FALSE(CanUsePopupTarget(last_tab, false));
  EXPECT_FALSE(CanUsePopupTarget(last_tab, true));

  // Never cross profiles.
  PopupTargetFacts other_profile = valid;
  other_profile.active_tab_matches_browser = false;
  EXPECT_FALSE(CanUsePopupTarget(other_profile, false));
  EXPECT_FALSE(CanUsePopupTarget(other_profile, true));

  PopupTargetFacts unregistered_browser = valid;
  unregistered_browser.browser_matches_window_profile = false;
  EXPECT_FALSE(CanUsePopupTarget(unregistered_browser, false));

  // Never cross windows.
  PopupTargetFacts other_window = valid;
  other_window.active_tab_matches_window = false;
  EXPECT_FALSE(CanUsePopupTarget(other_window, false));
  EXPECT_FALSE(CanUsePopupTarget(other_window, true));

  // Never target a private / off-the-record window.
  PopupTargetFacts private_window = valid;
  private_window.browser_is_off_the_record = true;
  EXPECT_FALSE(CanUsePopupTarget(private_window, false));
  EXPECT_FALSE(CanUsePopupTarget(private_window, true));

  // Close when window, browser, or engine is tearing down.
  PopupTargetFacts closing_window = valid;
  closing_window.window_closing = true;
  EXPECT_FALSE(CanUsePopupTarget(closing_window, false));

  PopupTargetFacts closing_browser = valid;
  closing_browser.browser_closing = true;
  EXPECT_FALSE(CanUsePopupTarget(closing_browser, false));

  PopupTargetFacts quitting_engine = valid;
  quitting_engine.engine_quitting = true;
  EXPECT_FALSE(CanUsePopupTarget(quitting_engine, false));
}

TEST(ShaarExtensionsModuleTest,
     PopupRetargetDoesNotLeakActiveTabGrantToAnotherTab) {
  base::ScopedTempDir extension_dir;
  ASSERT_TRUE(extension_dir.CreateUniqueTempDir());
  auto manifest = base::JSONReader::Read(
      R"({"manifest_version":3,"name":"ActiveTab Isolation","version":"1.0","permissions":["activeTab"]})",
      base::JSON_PARSE_RFC);
  ASSERT_TRUE(manifest && manifest->is_dict());
  std::u16string error;
  auto extension = extensions::Extension::Create(
      extension_dir.GetPath(), extensions::mojom::ManifestLocation::kUnpacked,
      manifest->GetDict(), extensions::Extension::NO_FLAGS, &error);
  ASSERT_TRUE(extension) << base::UTF16ToUTF8(error);

  constexpr int kTabA = 101;
  constexpr int kTabB = 102;
  const GURL url_a("https://alpha.example/login");
  const GURL url_b("https://beta.example/account");

  // Simulate opening the popup on Tab A: activeTab grants host access only for
  // Tab A's ID and origin.
  URLPattern pattern_a(URLPattern::SCHEME_ALL, "https://alpha.example/*");
  extensions::URLPatternSet hosts_a;
  hosts_a.AddPattern(pattern_a);
  extensions::PermissionSet tab_a_grant(
      extensions::APIPermissionSet(), extensions::ManifestPermissionSet(),
      std::move(hosts_a), extensions::URLPatternSet());
  extension->permissions_data()->UpdateTabSpecificPermissions(kTabA,
                                                              tab_a_grant);

  EXPECT_EQ(extension->permissions_data()->GetPageAccess(url_a, kTabA, nullptr),
            extensions::PermissionsData::PageAccess::kAllowed);

  // Switching or retargeting the popup to Tab B does NOT grant activeTab on
  // Tab B — even for the same origin or a different origin.
  EXPECT_EQ(extension->permissions_data()->GetPageAccess(url_b, kTabB, nullptr),
            extensions::PermissionsData::PageAccess::kDenied);
  EXPECT_EQ(extension->permissions_data()->GetPageAccess(url_a, kTabB, nullptr),
            extensions::PermissionsData::PageAccess::kDenied);
}

}  // namespace
