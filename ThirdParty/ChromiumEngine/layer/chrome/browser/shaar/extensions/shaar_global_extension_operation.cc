// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/extensions/shaar_global_extension_operation.h"

#include <algorithm>
#include <initializer_list>
#include <string_view>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/values.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/shaar/extensions/shaar_extension_reply.h"
#include "chrome/browser/shaar/extensions/shaar_global_extension_storage.h"
#include "chrome/browser/shaar/extensions/shaar_global_extension_transfer.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/common/extension.h"

namespace shaar::extensions_host {

namespace {

constexpr size_t kMaxGlobalExtensions = 10000;

bool ValidExtensionId(const std::string& id) {
  return id.size() == 32 &&
         std::all_of(id.begin(), id.end(),
                     [](char c) { return c >= 'a' && c <= 'p'; });
}

bool HasOnlyKeys(const base::DictValue& dict,
                 std::initializer_list<std::string_view> keys) {
  return std::all_of(dict.begin(), dict.end(), [&](const auto& entry) {
    return std::find(keys.begin(), keys.end(), entry.first) != keys.end();
  });
}

std::optional<GlobalExtensionAction> ParseAction(const std::string& name) {
  if (name == "sync")
    return GlobalExtensionAction::kSync;
  if (name == "promote")
    return GlobalExtensionAction::kPromote;
  if (name == "demote")
    return GlobalExtensionAction::kDemote;
  return std::nullopt;
}

std::optional<std::set<std::string>> ParseIds(const base::ListValue* list) {
  if (!list || list->size() > kMaxGlobalExtensions)
    return std::nullopt;
  std::set<std::string> ids;
  for (const auto& entry : *list) {
    if (!entry.is_string() || !ValidExtensionId(entry.GetString()))
      return std::nullopt;
    ids.insert(entry.GetString());
  }
  return ids;
}

std::string EncodeReply(const std::set<std::string>& ids) {
  base::ListValue list;
  for (const auto& id : ids)
    list.Append(id);
  base::DictValue reply;
  reply.Set("schemaVersion", 1);
  reply.Set("applied", true);
  reply.Set("globalExtensionIds", std::move(list));
  return base::WriteJson(reply).value_or(std::string());
}

void Complete(ExtensionReply reply, bool success) {
  if (!success) {
    ReplyLater(reply, SHAAR_IO_ERROR, std::string());
    return;
  }
  ReplyLater(reply, SHAAR_OK,
             EncodeReply(GlobalExtensionStorage::Get().GlobalIds()));
}

scoped_refptr<const extensions::Extension> InstalledExtension(
    Profile* profile,
    const std::string& id) {
  auto* registry = extensions::ExtensionRegistry::Get(profile);
  return registry ? base::WrapRefCounted(registry->GetInstalledExtension(id))
                  : nullptr;
}

// Extensions entering the global set that the acting profile has installed.
std::vector<scoped_refptr<const extensions::Extension>> ExtensionsToSeed(
    Profile* profile,
    const std::set<std::string>& before,
    const std::set<std::string>& after) {
  std::vector<scoped_refptr<const extensions::Extension>> entering;
  for (const auto& id : after) {
    if (before.contains(id))
      continue;
    if (auto extension = InstalledExtension(profile, id))
      entering.push_back(std::move(extension));
  }
  return entering;
}

// Seeds every entering extension, then switches the set. Seeding comes first
// so the acting profile's own storage is still reachable while it is copied.
void SeedThenSetIds(
    base::WeakPtr<Profile> profile,
    std::vector<scoped_refptr<const extensions::Extension>> entering,
    std::set<std::string> ids,
    ExtensionReply reply,
    bool previous_ok) {
  if (!previous_ok) {
    Complete(reply, false);
    return;
  }
  if (entering.empty()) {
    GlobalExtensionStorage::Get().SetGlobalIds(std::move(ids));
    Complete(reply, true);
    return;
  }
  auto next = std::move(entering.back());
  entering.pop_back();
  SeedSharedStorage(
      profile, std::move(next),
      base::BindOnce(&SeedThenSetIds, profile, std::move(entering),
                     std::move(ids), reply));
}

void Promote(Profile* profile,
             const GlobalExtensionRequest& request,
             ExtensionReply reply) {
  auto& storage = GlobalExtensionStorage::Get();
  auto entering =
      ExtensionsToSeed(profile, storage.GlobalIds(), request.extension_ids);
  SeedThenSetIds(profile->GetWeakPtr(), std::move(entering),
                 request.extension_ids, reply, true);
}

// The loaded regular profiles whose own storage a demotion restores: every
// profile that has the extension installed, the acting profile included when
// it is one of them. The acting profile need not be one.
std::vector<Profile*> DemotionTargets(Profile* acting,
                                      const std::string& extension_id) {
  std::vector<Profile*> targets =
      GlobalExtensionStorage::Get().ProfilesWithCopy(extension_id);
  if (std::find(targets.begin(), targets.end(), acting) == targets.end() &&
      InstalledExtension(acting, extension_id))
    targets.push_back(acting);
  return targets;
}

std::vector<RestoreStep> RestoreStepsFor(const std::vector<Profile*>& targets,
                                         const std::string& extension_id) {
  std::vector<RestoreStep> steps;
  for (Profile* target : targets) {
    steps.push_back(base::BindOnce(&RestoreProfileStorage,
                                   target->GetWeakPtr(),
                                   InstalledExtension(target, extension_id)));
  }
  return steps;
}

void Demote(Profile* profile,
            const GlobalExtensionRequest& request,
            ExtensionReply reply) {
  DemoteExtension(
      GlobalExtensionStorage::Get(), request.extension_id,
      request.extension_ids,
      RestoreStepsFor(DemotionTargets(profile, request.extension_id),
                      request.extension_id),
      base::BindOnce(&Complete, reply));
}

}  // namespace

std::optional<GlobalExtensionRequest> ParseGlobalExtensionRequest(
    shaar_bytes args) {
  if (!args.data || !args.size)
    return std::nullopt;
  auto parsed = base::JSONReader::ReadDict(std::string_view(args.data, args.size),
                                           base::JSON_PARSE_RFC);
  if (!parsed || parsed->FindInt("schemaVersion") != 1)
    return std::nullopt;
  const std::string* action_name = parsed->FindString("action");
  auto action = action_name ? ParseAction(*action_name) : std::nullopt;
  auto ids = ParseIds(parsed->FindList("extensionIds"));
  if (!action || !ids)
    return std::nullopt;

  GlobalExtensionRequest request;
  request.action = *action;
  request.extension_ids = std::move(*ids);
  if (*action == GlobalExtensionAction::kSync) {
    if (!HasOnlyKeys(*parsed, {"schemaVersion", "action", "extensionIds"}))
      return std::nullopt;
    return request;
  }
  const std::string* id = parsed->FindString("extensionId");
  if (!HasOnlyKeys(*parsed,
                   {"schemaVersion", "action", "extensionId", "extensionIds"}) ||
      !id || !ValidExtensionId(*id))
    return std::nullopt;
  request.extension_id = *id;
  const bool listed = request.extension_ids.contains(*id);
  if (listed != (*action == GlobalExtensionAction::kPromote))
    return std::nullopt;
  return request;
}

}  // namespace shaar::extensions_host

shaar_error_code HandleGlobalExtensionOperation(
    shaar::ShaarEngineContext* context,
    shaar_engine* engine,
    shaar_scope scope,
    shaar_window*,
    shaar_tab*,
    shaar_operation operation,
    shaar_bytes args,
    shaar_request_id request_id,
    shaar_reply_fn reply,
    void* reply_context,
    shaar_error* error) {
  using shaar::extensions_host::ExtensionFail;
  if (operation != SHAAR_OP_EXTENSION_GLOBAL_SET)
    return ExtensionFail(SHAAR_UNSUPPORTED_CAPABILITY,
                         "unknown extension operation", error);
  if (scope.size < sizeof(shaar_scope) ||
      ((scope.profile != nullptr) == (scope.private_session != nullptr)))
    return ExtensionFail(SHAAR_INVALID_ARGUMENT, "invalid extension scope",
                         error);
  if (scope.private_session)
    return ExtensionFail(SHAAR_PRIVATE_DISALLOWED,
                         "global extensions require a regular profile", error);
  if (!engine || !context || !context->profile_services || !reply ||
      !request_id)
    return ExtensionFail(SHAAR_INVALID_ARGUMENT, "invalid extension request",
                         error);
  auto request = shaar::extensions_host::ParseGlobalExtensionRequest(args);
  if (!request)
    return ExtensionFail(SHAAR_INVALID_ARGUMENT,
                         "invalid global extension request", error);

  Profile* profile =
      context->profile_services->ResolveProfile(engine, scope.profile);
  if (!profile || profile->IsOffTheRecord() ||
      profile->GetOriginalProfile() != profile)
    return ExtensionFail(SHAAR_NOT_FOUND, "profile handle is stale", error);

  const shaar::extensions_host::ExtensionReply completion = {reply, reply_context,
                                                             request_id};
  using shaar::extensions_host::GlobalExtensionAction;
  if (request->action == GlobalExtensionAction::kDemote) {
    shaar::extensions_host::Demote(profile, *request, completion);
    return SHAAR_OK;
  }
  if (request->action == GlobalExtensionAction::kPromote &&
      !shaar::extensions_host::InstalledExtension(profile,
                                                  request->extension_id))
    return ExtensionFail(SHAAR_NOT_FOUND, "extension is not installed", error);
  shaar::extensions_host::Promote(profile, *request, completion);
  return SHAAR_OK;
}
