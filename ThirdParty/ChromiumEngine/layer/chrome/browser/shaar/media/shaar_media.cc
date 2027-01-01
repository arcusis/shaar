// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/media/shaar_media.h"
#include "chrome/browser/shaar/media/shaar_media_permission.h"
#include "chrome/browser/shaar/media/shaar_desktop_capture.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <initializer_list>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/no_destructor.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "base/memory/weak_ptr.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/picture_in_picture/picture_in_picture_window_manager.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/permissions/shaar_permission_prompt.h"
#include "chrome/browser/ui/tabs/tab_enums.h"
#include "chrome/browser/ui/tabs/tab_muted_utils.h"
#include "chrome/common/chrome_isolated_world_ids.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/common/content_settings.h"
#include "components/content_settings/core/common/content_settings_types.h"
#include "content/public/browser/media_player_id.h"
#include "content/public/browser/media_session.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/weak_document_ptr.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_contents_user_data.h"
#include "mojo/public/cpp/bindings/receiver.h"
#include "services/media_session/public/mojom/media_session.mojom.h"
#include "third_party/blink/public/mojom/frame/user_activation_notification_type.mojom.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace {

constexpr size_t kMaximumArgumentsBytes = 64 * 1024;
constexpr base::TimeDelta kOutcomePollInterval = base::Milliseconds(25);
constexpr int kMaxOutcomePolls = 80;

struct ElementSample {
  base::DictValue state;
  content::WeakDocumentPtr owner;
  int element_id;
  bool video_only;
  base::TimeTicks sampled_at = base::TimeTicks::Now();
};

using ElementStateMap = std::unordered_map<content::WebContents*, ElementSample>;

ElementStateMap& ElementStates() {
  static base::NoDestructor<ElementStateMap> states;
  return *states;
}

bool IsCurrentFrame(content::WebContents* contents,
                    content::RenderFrameHost* frame) {
  return contents && frame && frame->IsActive() && frame->IsRenderFrameLive() &&
         !frame->IsNestedWithinFencedFrame() &&
         frame->GetOutermostMainFrame() == contents->GetPrimaryMainFrame() &&
         content::WebContents::FromRenderFrameHost(frame) == contents;
}

content::RenderFrameHost* CurrentFrame(content::WebContents* contents,
                                       const content::WeakDocumentPtr& document) {
  auto* frame = document.AsRenderFrameHostIfValid();
  return IsCurrentFrame(contents, frame) ? frame : nullptr;
}

const ElementSample* SelectedElement(content::WebContents* contents) {
  const auto found = ElementStates().find(contents);
  if (found == ElementStates().end() ||
      !CurrentFrame(contents, found->second.owner))
    return nullptr;
  const ElementSample& sample = found->second;
  // A detached player can coexist with a muted preview or a
  // paused preloaded clip. Keep its native controls instead of targeting
  // the unrelated element. A PiP video always owns its own controls.
  const auto* playback = sample.state.FindString("playbackState");
  const auto* pip = sample.state.FindString("pipVideoState");
  if ((!pip || *pip != "inPictureInPicture") &&
      sample.state.FindBool("hasVideo") == true &&
      (sample.video_only || sample.state.FindBool("silent") == true ||
       (playback && *playback == "paused"))) {
    auto* session = content::MediaSession::GetIfExists(contents);
    if (session) {
      const auto info = session->GetMediaSessionInfoSync();
      if (info && (info->is_controllable || contents->IsCurrentlyAudible()) &&
          info->audio_video_states &&
          std::find(info->audio_video_states->begin(),
                    info->audio_video_states->end(),
                    media_session::mojom::MediaAudioVideoState::kAudioOnly) !=
              info->audio_video_states->end())
        return nullptr;
    }
  }
  return &sample;
}

shaar_bytes Bytes(const std::string& value) {
  return {value.data(), value.size()};
}

base::Value PositionValue(double position, std::optional<double> duration,
                          double rate, double age_ms) {
  if (!shaar::media::ValidPosition(position, duration, rate, age_ms))
    return base::Value();
  base::DictValue value;
  value.Set("position", position);
  value.Set("duration", duration ? base::Value(*duration) : base::Value());
  value.Set("rate", rate);
  value.Set("ageMs", age_ms);
  return base::Value(std::move(value));
}

base::Value VideoPosition(const ElementSample* sample) {
  if (!sample)
    return base::Value();
  const auto* clock = sample->state.FindDict("position");
  if (!clock)
    return base::Value();
  const double age = (base::TimeTicks::Now() - sample->sampled_at).InMillisecondsF();
  return PositionValue(clock->FindDouble("position").value_or(-1),
                       clock->FindDouble("duration"),
                       clock->FindDouble("rate").value_or(-1),
                       age + clock->FindDouble("ageMs").value_or(0));
}

base::DictValue OverlayElementState(content::WebContents* contents,
                                    base::DictValue state) {
  const ElementSample* sample = SelectedElement(contents);
  if (sample) {
    for (auto item : sample->state) {
      if (item.first != "position")
        state.Set(item.first, item.second.Clone());
    }
  }
  if (contents->HasPictureInPictureVideo())
    state.Set("position", VideoPosition(sample));
  shaar::media::ApplyPictureInPictureState(
      state, contents->HasPictureInPictureVideo());
  if (!sample)
    return state;
  if (const auto playable = sample->state.FindBool("elementPlayable")) {
    base::ListValue actions;
    const bool can_seek = sample->state.FindBool("canSeek") == true;
    if (const auto* existing = state.FindList("supportedActions")) {
      for (const auto& action : *existing) {
        if (action.is_int() && !can_seek &&
            (action.GetInt() == SHAAR_MEDIA_SEEK_BACKWARD ||
             action.GetInt() == SHAAR_MEDIA_SEEK_FORWARD ||
             action.GetInt() == SHAAR_MEDIA_SEEK_TO))
          continue;
        actions.Append(action.Clone());
      }
    }
    auto append_action = [&actions](int action) {
      for (const auto& existing : actions)
        if (existing.is_int() && existing.GetInt() == action)
          return;
      actions.Append(action);
    };
    if (*playable) {
      append_action(SHAAR_MEDIA_PLAY);
      append_action(SHAAR_MEDIA_PAUSE);
    }
    if (can_seek) {
      append_action(SHAAR_MEDIA_SEEK_BACKWARD);
      append_action(SHAAR_MEDIA_SEEK_FORWARD);
    }
    state.Set("supportedActions", std::move(actions));
    state.Remove("elementPlayable");
  }
  return state;
}

struct ReplyContext {
  shaar_request_id request_id;
  shaar_reply_fn callback;
  void* context;
};

void DeliverReply(ReplyContext request,
                  shaar_error_code code,
                  std::string payload,
                  std::string message) {
  shaar_result result{};
  result.size = sizeof(result);
  result.request_id = request.request_id;
  result.error.size = sizeof(result.error);
  result.error.code = code;
  result.error.platform_code = 0;
  result.error.message = {message.data(), message.size()};
  result.payload_json = {payload.data(), payload.size()};
  request.callback(request.context, &result);
}

void Reply(const ReplyContext& request, base::DictValue payload) {
  std::string json;
  base::JSONWriter::Write(base::Value(std::move(payload)), &json);
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(&DeliverReply, request, SHAAR_OK,
                                std::move(json), std::string()));
}

shaar_error_code Fail(shaar_error* error,
                      shaar_error_code code,
                      const char* message) {
  if (error) {
    const uint32_t size = error->size;
    if (size >= offsetof(shaar_error, code) + sizeof(error->code))
      error->code = code;
    if (size >= offsetof(shaar_error, platform_code) + sizeof(error->platform_code))
      error->platform_code = 0;
    if (size >= offsetof(shaar_error, message) + sizeof(error->message))
      error->message = {message, std::strlen(message)};
  }
  return code;
}

std::optional<base::DictValue> ParseArguments(shaar_bytes bytes) {
  if (!bytes.data || bytes.size == 0 || bytes.size > kMaximumArgumentsBytes)
    return std::nullopt;
  auto parsed = base::JSONReader::Read(
      std::string_view(bytes.data, bytes.size), base::JSON_PARSE_RFC);
  if (!parsed || !parsed->is_dict())
    return std::nullopt;
  return std::move(parsed->GetDict());
}

bool HasOnlyKeys(const base::DictValue& dict,
                 std::initializer_list<std::string_view> allowed) {
  for (const auto item : dict) {
    if (std::find(allowed.begin(), allowed.end(), item.first) == allowed.end())
      return false;
  }
  return true;
}

const char* PlaybackStateName(
    media_session::mojom::MediaPlaybackState state) {
  switch (state) {
    case media_session::mojom::MediaPlaybackState::kPlaying:
      return "playing";
    case media_session::mojom::MediaPlaybackState::kPaused:
      return "paused";
  }
  return "none";
}

std::optional<uint32_t> AbiAction(
    media_session::mojom::MediaSessionAction action) {
  using media_session::mojom::MediaSessionAction;
  switch (action) {
    case MediaSessionAction::kToggleMicrophone: return SHAAR_MEDIA_TOGGLE_MICROPHONE;
    case MediaSessionAction::kToggleCamera: return SHAAR_MEDIA_TOGGLE_CAMERA;
    case MediaSessionAction::kHangUp: return SHAAR_MEDIA_HANG_UP;
    case MediaSessionAction::kPlay: return SHAAR_MEDIA_PLAY;
    case MediaSessionAction::kPause: return SHAAR_MEDIA_PAUSE;
    case MediaSessionAction::kPreviousTrack: return SHAAR_MEDIA_PREVIOUS_TRACK;
    case MediaSessionAction::kNextTrack: return SHAAR_MEDIA_NEXT_TRACK;
    case MediaSessionAction::kSeekBackward: return SHAAR_MEDIA_SEEK_BACKWARD;
    case MediaSessionAction::kSeekForward: return SHAAR_MEDIA_SEEK_FORWARD;
    case MediaSessionAction::kSeekTo: return SHAAR_MEDIA_SEEK_TO;
    case MediaSessionAction::kEnterPictureInPicture: return SHAAR_MEDIA_PIP_ENTER;
    case MediaSessionAction::kExitPictureInPicture: return SHAAR_MEDIA_PIP_EXIT;
    default: return std::nullopt;
  }
}

base::DictValue EmptyStateFor(content::WebContents* contents) {
  base::DictValue state;
  state.Set("schemaVersion", 1);
  state.Set("playbackState", "none");
  state.Set("position", base::Value());
  state.Set("microphone", base::Value());
  state.Set("camera", base::Value());
  state.Set("title", "");
  state.Set("artist", "");
  state.Set("album", "");
  state.Set("artwork", base::Value());
  state.Set("supportedActions", base::ListValue());
  state.Set("canSeek", false);
  state.Set("hasVideo", false);
  state.Set("tabMuted", contents->IsAudioMuted());
  state.Set("pageVolume", base::Value());
  state.Set("silent", base::Value());
  state.Set("pipVideoState", base::Value());
  state.Set("pipVideoIsLive", base::Value());
  state.Set("videoWidth", base::Value());
  state.Set("videoHeight", base::Value());
  return state;
}

base::DictValue StateFor(content::WebContents* contents) {
  base::DictValue state = EmptyStateFor(contents);
  content::MediaSession* session = content::MediaSession::GetIfExists(contents);
  if (!session)
    return OverlayElementState(contents, std::move(state));

  const auto info = session->GetMediaSessionInfoSync();
  const bool inactive = info &&
      info->state == media_session::mojom::MediaSessionInfo::SessionState::kInactive &&
      info->playback_state == media_session::mojom::MediaPlaybackState::kPaused;
  const auto actions = session->GetMediaSessionActionsSync();
  using Action = media_session::mojom::MediaSessionAction;
  const bool call = std::any_of(actions.begin(), actions.end(), [](Action action) {
    return action == Action::kToggleMicrophone || action == Action::kToggleCamera ||
           action == Action::kHangUp;
  });
  if (const auto position = session->GetMediaSessionPosition()) {
    const auto updated = position->last_updated_time();
    std::optional<double> duration;
    if (!position->duration().is_max())
      duration = position->duration().InSecondsF();
    state.Set("position", PositionValue(
        position->GetPositionAtTime(updated).InSecondsF(), duration,
        position->playback_rate(),
        (base::TimeTicks::Now() - updated).InMillisecondsF()));
  }
  if (info) {
    using media_session::mojom::MicrophoneState;
    using media_session::mojom::CameraState;
    if (info->microphone_state == MicrophoneState::kMuted)
      state.Set("microphone", "muted");
    if (info->microphone_state == MicrophoneState::kUnmuted)
      state.Set("microphone", "on");
    if (info->camera_state == CameraState::kTurnedOn)
      state.Set("camera", "on");
    if (info->camera_state == CameraState::kTurnedOff)
      state.Set("camera", "off");
    // A silent canvas stream may never acquire system audio focus. Its
    // document can still publish metadata and transport handlers.
    if (inactive && !call && !contents->HasPictureInPictureVideo() &&
        !SelectedElement(contents)) {
      return state;
    }
    state.Set("playbackState", PlaybackStateName(info->playback_state));
    using media_session::mojom::MediaAudioVideoState;
    const bool has_video = info->audio_video_states && std::any_of(
        info->audio_video_states->begin(), info->audio_video_states->end(),
        [](MediaAudioVideoState player) {
          return player == MediaAudioVideoState::kAudioVideo ||
                 player == MediaAudioVideoState::kVideoOnly;
        });
    state.Set("hasVideo", has_video);
  }
  const auto& metadata = session->GetMediaSessionMetadata();
  state.Set("title", base::UTF16ToUTF8(metadata.title));
  state.Set("artist", base::UTF16ToUTF8(metadata.artist));
  state.Set("album", base::UTF16ToUTF8(metadata.album));
  base::ListValue supported_actions;
  for (auto action : actions) {
    if (const auto abi_action = AbiAction(action))
      supported_actions.Append(static_cast<int>(*abi_action));
  }
  state.Set("supportedActions", std::move(supported_actions));
  state.Set("canSeek",
            std::find(actions.begin(), actions.end(),
                      media_session::mojom::MediaSessionAction::kSeekTo) !=
                    actions.end() ||
                std::find(actions.begin(), actions.end(),
                          media_session::mojom::MediaSessionAction::kSeekBackward) !=
                    actions.end() ||
                std::find(actions.begin(), actions.end(),
                          media_session::mojom::MediaSessionAction::kSeekForward) !=
                    actions.end());
  return OverlayElementState(contents, std::move(state));
}

bool ValidScopeForTab(shaar::ShaarEngineContext* context,
                      shaar_engine* engine,
                      shaar_scope scope,
                      shaar_window* window,
                      shaar_tab* tab,
                      content::WebContents** contents) {
  if (!context || !context->browser_tabs || !window || !tab ||
      scope.size < sizeof(shaar_scope) ||
      ((scope.profile != nullptr) == (scope.private_session != nullptr))) {
    return false;
  }
  *contents = context->browser_tabs->FindWebContents(engine, window, tab);
  if (!*contents)
    return false;
  if (scope.profile) {
    if (!context->profile_services)
      return false;
    Profile* profile = context->profile_services->ResolveProfile(engine, scope.profile);
    return profile && !profile->IsOffTheRecord() &&
           profile == Profile::FromBrowserContext((*contents)->GetBrowserContext());
  }
  return (*contents)->GetBrowserContext()->IsOffTheRecord() &&
         context->media_services &&
         context->media_services->OwnsPrivateTab(engine, scope, window, tab,
                                                  *contents);
}

// The app cancels a screen-sharing request it cannot route to a tab it knows,
// so getDisplayMedia ends at once instead of at the two-minute expiry (#3849).
// The scope names the requesting regular profile; there is no window or tab.
shaar_error_code CancelUnroutedCapture(shaar::ShaarEngineContext* context,
                                       shaar_engine* engine,
                                       shaar_scope scope,
                                       shaar_window* window,
                                       shaar_tab* tab,
                                       shaar_bytes bytes,
                                       shaar_request_id request_id,
                                       shaar_reply_fn reply,
                                       void* reply_context,
                                       shaar_error* error) {
  if (window || tab || !scope.profile || !reply || !request_id)
    return Fail(error, SHAAR_INVALID_ARGUMENT,
                "capture cancel takes a profile scope and no tab");
  if (!context || !context->profile_services)
    return Fail(error, SHAAR_NOT_READY, "profile services are unavailable");
  Profile* profile =
      context->profile_services->ResolveProfile(engine, scope.profile);
  if (!profile || profile->IsOffTheRecord())
    return Fail(error, SHAAR_WRONG_PROFILE, "capture cancel profile is invalid");
  auto args = ParseArguments(bytes);
  const std::string* prompt_id = args ? args->FindString("promptID") : nullptr;
  if (!args || args->FindInt("schemaVersion") != 1 ||
      !HasOnlyKeys(*args, {"schemaVersion", "promptID"}) || !prompt_id ||
      prompt_id->empty() || prompt_id->size() > 64)
    return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid capture cancel");
  if (!shaar::desktop_capture::CancelForProfile(
          engine, context->profile_services->ProfileID(engine, scope.profile),
          *prompt_id))
    return Fail(error, SHAAR_NOT_FOUND, "capture request is not pending");
  Reply(ReplyContext{request_id, reply, reply_context},
        base::DictValue().Set("schemaVersion", 1));
  return SHAAR_OK;
}

bool IsMarkedMediaProbe(shaar_engine* engine, content::WebContents* contents) {
  const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
  if (!testing || std::strcmp(testing, "1") != 0 || !engine || !contents)
    return false;
  const base::FilePath data_root = base::MakeAbsoluteFilePath(
      base::FilePath::FromUTF8Unsafe(engine->data_root));
  if (data_root.empty())
    return false;
  const base::FilePath root = data_root.DirName();
  if (data_root != root.Append("Chromium") ||
      root.BaseName().value().rfind("arcusis-engine-probe-", 0) != 0)
    return false;
  std::string marker;
  if (!base::ReadFileToString(root.Append(".arcusis-probe"), &marker) ||
      marker != "arcusis-engine-probe-v1\n")
    return false;
  const GURL& url = contents->GetLastCommittedURL();
  return url.SchemeIs("http") &&
         (url.host() == "127.0.0.1" || url.host() == "localhost" ||
          url.host() == "[::1]");
}

bool HasAction(content::MediaSession* session,
               media_session::mojom::MediaSessionAction action) {
  const auto actions = session->GetMediaSessionActionsSync();
  return std::find(actions.begin(), actions.end(), action) != actions.end();
}

class RuntimeServices final : public shaar::MediaRuntimeServices {
public:
  bool OwnsPrivateTab(shaar_engine *engine, shaar_scope scope,
                      shaar_window *window, shaar_tab *tab,
                      content::WebContents *contents) override {
    auto &context = shaar::EngineContext();
    if (!context.private_sessions || !context.browser_tabs || !engine ||
        !scope.private_session || scope.profile || !contents ||
        context.browser_tabs->FindWebContents(engine, window, tab) != contents)
      return false;
    Profile *parent = nullptr;
    Profile *otr = nullptr;
    std::string_view profile_id;
    std::string_view session_id;
    return context.private_sessions->Resolve(engine, scope.private_session,
                                             &parent, &otr, &profile_id,
                                             &session_id) &&
           parent && otr && !session_id.empty() &&
           contents->GetBrowserContext() == otr;
  }

  shaar_error_code SubmitSupplementalOperation(
      shaar_engine *engine, shaar_scope scope, shaar_window *window,
      shaar_tab *tab, shaar_operation operation, shaar_bytes args_json,
      shaar_request_id request_id, shaar_reply_fn reply, void *reply_context,
      shaar_error *error) override {
    if (operation == SHAAR_OP_MEDIA_CAPTURE_REPLY) {
      auto args = ParseArguments(args_json);
      const std::string *prompt_id =
          args ? args->FindString("promptID") : nullptr;
      const std::string *decision =
          args ? args->FindString("decision") : nullptr;
      const std::string *source_token =
          args ? args->FindString("sourceToken") : nullptr;
      const bool sound = args && args->FindBool("sound").value_or(false);
      if (!prompt_id || !decision || !source_token || !reply || !request_id)
        return Fail(error, SHAAR_INVALID_ARGUMENT,
                    "capture reply is missing required fields");
      const shaar_error_code result = shaar::desktop_capture::Resolve(
          engine, window, tab, *prompt_id, *decision, *source_token, sound);
      if (result != SHAAR_OK)
        return Fail(error, result, "capture prompt is stale or invalid");
      Reply(ReplyContext{request_id, reply, reply_context},
            base::DictValue().Set("schemaVersion", 1));
      return SHAAR_OK;
    }
    if (operation != SHAAR_OP_MEDIA_SET_AUTO_PIP)
      return Fail(error, SHAAR_UNSUPPORTED_CAPABILITY,
                  "media capture controls are not connected");
    auto args = ParseArguments(args_json);
    if (!args || !args->FindBool("allowed").has_value() || !reply ||
        !request_id)
      return Fail(error, SHAAR_INVALID_ARGUMENT,
                  "automatic PiP requires an allowed boolean");
    auto &context = shaar::EngineContext();
    content::WebContents *contents =
        context.browser_tabs
            ? context.browser_tabs->FindWebContents(engine, window, tab)
            : nullptr;
    if (!contents)
      return Fail(error, SHAAR_NOT_FOUND, "media tab is unavailable");
    Profile *profile =
        Profile::FromBrowserContext(contents->GetBrowserContext());
    const GURL &url = contents->GetLastCommittedURL();
    if (!profile || !url.SchemeIsHTTPOrHTTPS())
      return Fail(error, SHAAR_INVALID_ARGUMENT,
                  "automatic PiP requires a web origin");
    HostContentSettingsMap *settings =
        HostContentSettingsMapFactory::GetForProfile(profile);
    if (!settings)
      return Fail(error, SHAAR_NOT_READY,
                  "automatic PiP content settings are unavailable");
    const GURL origin = url::Origin::Create(url).GetURL();
    settings->SetContentSettingDefaultScope(
        origin, origin, ContentSettingsType::AUTO_PICTURE_IN_PICTURE,
        *args->FindBool("allowed") ? CONTENT_SETTING_ALLOW
                                   : CONTENT_SETTING_BLOCK);
    Reply(ReplyContext{request_id, reply, reply_context},
          base::DictValue().Set("schemaVersion", 1));
    return SHAAR_OK;
  }
};

RuntimeServices g_runtime_services;

// The observer and commands must agree on the same element. A negative
// command samples state without granting activation or mutating playback.
std::u16string ElementActionScript(int command, double value,
                                   uint64_t ticket = 0,
                                   bool probe = false,
                                   bool probe_pip = false,
                                   int element_id = 0,
                                   bool video_only = false,
                                   uint64_t audio_start = 0) {
  const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
  const bool debug = testing && std::strcmp(testing, "1") == 0;
  const std::string prefix =
      "(()=>{const command=" + std::to_string(command) +
      ",value=" + std::to_string(value) +
      ",ticket=" + std::to_string(ticket) +
      ",ownerID=" + std::to_string(element_id) +
      ",videoOnly=" + (video_only ? "true" : "false") +
      ",audioStart=" + std::to_string(audio_start) +
      ",debug=" + (debug ? "true" : "false") +
      ",probe=" + (probe ? "true" : "false") +
      ",probePiP=" + (probe_pip ? "true" : "false") + ";";
  const std::string body = R"JS(
    // ExecuteJavaScriptInIsolatedWorld does not await promises. Keep their
    // outcomes in that isolated world, scoped to a unique request and document.
    const observe=promise=>{
      const key='__shaarMedia'+ticket;
      globalThis[key]=2;
      // Retain this ticket past the browser-side deadline even if the UI
      // thread stalls before receiving the first renderer reply.
      const lifetime=probe || command===12 || command===13 ? 10000 : 3000;
      setTimeout(()=>{delete globalThis[key];},lifetime);
      const settle=result=>{if(globalThis[key]===2) globalThis[key]=result;};
      promise.then(()=>settle(1),error=>{
        settle(0);
        if(debug && (command===12 || probePiP))
          document.documentElement.setAttribute('data-shaar-pip-error',error.name+':'+error.message);
      });
      return 2;
    };
    if(probe) {
      const media=document.getElementById(probePiP?'clip':'video');
      if(!media) return 0;
      if(probePiP) media.currentTime=5;
      return observe(probePiP ? media.play().then(()=>media.requestPictureInPicture())
                              : media.play());
    }
    const pip=document.pictureInPictureElement;
    if(command===13) return pip ? observe(document.exitPictureInPicture()) : 0;
    if(command===12 && (pip || !document.pictureInPictureEnabled)) return 0;
    if((command===9 || command===10 || command===11 || command===18) && !pip) return 0;
    // IDs belong to this isolated document. A command for an older sample
    // must never fall through to a different player in the same frame.
    const previous=globalThis.__shaarMediaOwner;
    // Track the native start seen during playback. A paused DOM element
    // cannot own a newer, detached Audio() start. Its own stop notification
    // can lag behind pause(), so the same start must not retire it.
    const starts=globalThis.__shaarAudioStarts ??= new WeakMap();
    const owns=element=>previous && previous.id===ownerID &&
        previous.element===element;
    let best=null, score=-1;
    // A seek drops readyState until new data arrives, also each time a loop
    // starts over. The video keeps its size and Chromium still accepts PiP.
    const decoded=element=>element instanceof HTMLVideoElement &&
        (element.seeking || element.readyState>=HTMLMediaElement.HAVE_CURRENT_DATA) &&
        element.videoWidth>0 && element.videoHeight>0;
    const silent=element=>element.muted || element.volume===0;
    const seekable=element=>Number.isFinite(element.duration) &&
        element.duration>0 && element.seekable.length>0;
    for(const element of pip ? [pip] : document.querySelectorAll('audio,video')) {
      if(!(element instanceof HTMLMediaElement)) continue;
      if(!pip && (element.ended || (!element.currentSrc && !element.srcObject))) continue;
      const playing=!element.paused && !element.ended;
      if(!pip && element instanceof HTMLAudioElement) {
        if(command<0) {
          if(playing) starts.set(element,audioStart);
          else if(audioStart && starts.get(element)!==audioStart) starts.set(element,null);
        }
        if(starts.get(element)===null) continue;
      }
      // A preloaded player in a fresh document is not a paused session.
      if(!playing && !pip && !owns(element) && !element.played.length) continue;
      if(command>=0 && !owns(element)) continue;
      const area=decoded(element) ? element.videoWidth*element.videoHeight : 0;
      // Keep a paused or zero-volume track ahead of autoplay previews,
      // including previews in other frames, until real playback takes over.
      // A video with no audio track can have muted=false and volume=1.
      // Keep its own controls and PiP, but don't let size outrank music.
      const priority=videoOnly && area && playing && !silent(element) ? 1.025e12 :
          playing && !silent(element) ? 1.1e12 :
          owns(element) && previous.active ? 1.05e12 : playing ? 1e12 : 0;
      const candidate=(pip?2e12:0)+priority+area;
      if(candidate>score){score=candidate;best=element;}
    }
    if(!best) {
      if(command>=0) return 0;
      delete globalThis.__shaarMediaOwner;
      return null;
    }
    const playing=!best.paused && !best.ended;
    if(command<0) {
      const elementID=previous?.element===best ? previous.id :
          (globalThis.__shaarMediaNextID=(globalThis.__shaarMediaNextID||0)+1);
      globalThis.__shaarMediaOwner={id:elementID,element:best,
        active:(playing && !silent(best)) || !!(owns(best) && previous.active)};
      let artwork=null;
      try {
        const entry=navigator.mediaSession?.metadata?.artwork?.[0];
        if(entry?.src) {
          const url=new URL(entry.src,document.baseURI);
          if((url.protocol==='http:'||url.protocol==='https:') && url.href.length<4096)
            artwork=url.href;
        }
      } catch (_) {}
      const video=decoded(best), canSeek=seekable(best);
      // Keep one anchor per video between changes. Reading the existing
      // sample again must not publish a new position on every refresh.
      let timing = {};
      if(pip) {
        const anchors = globalThis.__shaarVideoClocks ??= new WeakMap();
        if(!anchors.has(best)) {
          const reset = () => anchors.set(best, null);
          for(const event of ['seeking','playing','waiting','pause','ratechange','durationchange'])
            best.addEventListener(event, reset);
          reset();
        }
        const now = performance.now();
        const rate = playing && !best.seeking && best.readyState >= 3 ? best.playbackRate : 0;
        const duration = canSeek ? best.duration : null;
        let anchor = anchors.get(best);
        if(!anchor || anchor.rate !== rate || anchor.duration !== duration) {
          anchor = {position:best.currentTime, duration, rate, time:now};
          anchors.set(best, anchor);
        }
        timing.position = {position:anchor.position, duration, rate, ageMs:now-anchor.time};
      }
      return {...timing,elementPlayable:true,playbackState:playing?'playing':'paused',
        pageVolume:best.volume,silent:silent(best),hasVideo:video,canSeek,
        videoOnlyClip:videoOnly && video && !best.srcObject && Number.isFinite(best.duration),
        pipVideoState:pip?'inPictureInPicture':'none',
        pipVideoIsLive:!!pip && !canSeek,
        videoWidth:video?best.videoWidth:null,videoHeight:video?best.videoHeight:null,
        artwork,score,elementID};
    }
    if(command===0 || command===9) return observe(best.play());
    if(command===1 || command===10){best.pause();return 1;}
    if(command===4 || command===5 || command===6 || command===11 || command===18){
      if(!seekable(best)) return 0;
      if(command===18 && value>best.duration) return 0;
      const destination=(command===6 || command===18)?value:best.currentTime+(command===4?-value:value);
      best.currentTime=Math.max(0,Math.min(best.duration,destination));
      return 1;
    }
    if(command===8){
      if(!playing && !previous.active) return 0;
      best.volume=value;
      if(value>0) best.muted=false;
      return 1;
    }
    if(command===12) {
      if(!playing || !decoded(best) || best.disablePictureInPicture ||
          (silent(best) && !best.srcObject)) return 0;
      return observe(best.requestPictureInPicture());
    }
    return 0;
  })())JS";
  return base::UTF8ToUTF16(prefix + body);
}

struct ElementActionRequest : std::enable_shared_from_this<ElementActionRequest> {
  ElementActionRequest(ReplyContext reply_context,
                       content::WebContents* contents,
                       content::RenderFrameHost* frame,
                       bool probe,
                       bool probe_pip,
                       bool unmute)
      : reply_context(reply_context), contents(contents->GetWeakPtr()),
        document(frame->GetWeakDocumentPtr()), probe(probe),
        probe_pip(probe_pip), unmute(unmute) {}

  void Finish(bool success) {
    if (finished)
      return;
    finished = true;
    timer.Stop();
    if (success && CurrentFrame(contents.get(), document)) {
      if (unmute)
        shaar::media::SetTabMuted(contents.get(), false);
      base::DictValue result;
      result.Set("schemaVersion", 1);
      if (probe)
        result.Set(probe_pip ? "opened" : "started", true);
      Reply(reply_context, std::move(result));
    } else {
      base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
          FROM_HERE, base::BindOnce(&DeliverReply, reply_context,
                                    SHAAR_UNSUPPORTED_CAPABILITY,
                                    std::string(),
                                    std::string("media command did not complete")));
    }
  }

  void OnResult(base::Value value) {
    if (finished)
      return;
    if (value.is_int() && value.GetInt() == 2 && polls < kMaxOutcomePolls) {
      ++polls;
      base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
          FROM_HERE, base::BindOnce(&ElementActionRequest::CheckOutcome,
                                    shared_from_this()),
          kOutcomePollInterval);
      return;
    }
    Finish(value.is_int() && value.GetInt() == 1);
  }

  void CheckOutcome() {
    if (finished)
      return;
    auto* frame = CurrentFrame(contents.get(), document);
    if (!frame) {
      Finish(false);
      return;
    }
    const std::string script =
        "(()=>{const key='__shaarMedia" + std::to_string(ticket) +
        "',v=globalThis[key];if(v!==2)delete globalThis[key];return v;})()";
    frame->ExecuteJavaScriptInIsolatedWorld(
        base::UTF8ToUTF16(script),
        base::BindOnce(&ElementActionRequest::OnResult, shared_from_this()),
        ISOLATED_WORLD_ID_CHROME_INTERNAL);
  }

  ReplyContext reply_context;
  base::WeakPtr<content::WebContents> contents;
  content::WeakDocumentPtr document;
  const bool probe;
  const bool probe_pip;
  const bool unmute;
  bool finished = false;
  int polls = 0;
  uint64_t ticket = 0;
  base::OneShotTimer timer;
};

}  // namespace

namespace shaar::media {

void ApplyPictureInPictureState(base::DictValue& state, bool active) {
  // A stale element sample or an unrelated frame winning the sample must
  // never create or close a WebContents' video window. Only the PiP element
  // can tell us whether that window supports seeking.
  const auto* sampled = state.FindString("pipVideoState");
  if (!active || !sampled || *sampled != "inPictureInPicture")
    state.Set("pipVideoIsLive", base::Value());
  if (active)
    state.Set("hasVideo", true);
  state.Set("pipVideoState", active ? "inPictureInPicture" : "none");
}

class MediaTracker final : public content::WebContentsObserver,
                           public media_session::mojom::MediaSessionObserver {
 public:
  MediaTracker(shaar_engine* engine, content::WebContents* contents,
               std::string profile_id, std::string session_id,
               std::string window_id, std::string tab_id)
      : content::WebContentsObserver(contents),
        engine_(engine), contents_(contents), profile_id_(std::move(profile_id)),
        session_id_(std::move(session_id)), window_id_(std::move(window_id)),
        tab_id_(std::move(tab_id)) {}

  ~MediaTracker() override {
    timer_.Stop();
    ElementStates().erase(contents_);
  }

  void MediaSessionInfoChanged(media_session::mojom::MediaSessionInfoPtr) override {
    EmitChangedState();
  }

  void MediaSessionActionsChanged(
      const std::vector<media_session::mojom::MediaSessionAction>&) override {
    EmitChangedState();
  }

  void MediaSessionMetadataChanged(
      const std::optional<media_session::MediaMetadata>&) override {}
  void MediaSessionImagesChanged(
      const base::flat_map<media_session::mojom::MediaSessionImageType,
                           std::vector<media_session::MediaImage>>&) override {}

  void MediaSessionPositionChanged(
      const std::optional<media_session::MediaPosition>&) override {
    if (contents_ && contents_->HasPictureInPictureVideo())
      Refresh();
    else
      EmitChangedState();
  }

  void MediaStartedPlaying(const MediaPlayerInfo& info,
                           const content::MediaPlayerId& id) override {
    players_[id] = {info.has_video, info.has_audio};
    if (info.has_audio && !info.has_video)
      ++audio_start_;
    timer_.Stop();
    Refresh();
  }

  void MediaStoppedPlaying(const MediaPlayerInfo&, const content::MediaPlayerId& id,
                           MediaStoppedReason) override {
    players_.erase(id);
    timer_.Stop();
    Refresh();
  }

  void MediaMetadataChanged(const MediaPlayerInfo& info,
                            const content::MediaPlayerId& id) override {
    if (auto found = players_.find(id); found != players_.end())
      found->second = {info.has_video, info.has_audio};
    Refresh();
  }

  void MediaDestroyed(const content::MediaPlayerId& id) override {
    players_.erase(id);
  }

  void MediaPictureInPictureChanged(bool) override {
    EmitChangedState();
    Refresh();
  }
  void OnAudioStateChanged(bool) override { Refresh(); }
  void DidUpdateAudioMutingState(bool) override { Refresh(); }
  void MediaMutedStatusChanged(const content::MediaPlayerId&, bool) override {
    Refresh();
  }

  void DidFinishNavigation(content::NavigationHandle* navigation) override {
    if (!navigation->HasCommitted() || !navigation->IsInPrimaryMainFrame() ||
        navigation->IsSameDocument())
      return;
    const bool was_sampling = pending_ || refresh_queued_ || timer_.IsRunning();
    ResetSample();
    // At commit Chromium can still expose the previous document's session.
    // Clear it before querying any players in the new document.
    EmitState(EmptyStateFor(contents_));
    if (was_sampling)
      Refresh();
  }

  void AboutToBeDiscarded(content::WebContents* new_contents) override {
    if (!new_contents || new_contents == contents_)
      return;
    ResetSample();
    contents_ = new_contents;
    Observe(new_contents);
  }

  void WebContentsDestroyed() override {
    ResetSample();
    contents_ = nullptr;
  }

  void OnFrameIsCapturingMediaStreamChanged(content::RenderFrameHost*,
                                             bool capturing) override {
    if (capturing)
      ObserveSession();
  }

  void MediaSessionCreated(content::MediaSession*) override {
    ObserveSession();
  }

  bool ObservesSessionForTesting() const {
    return session_receiver_.has_value();
  }

 private:
  // Creating a session just to observe an empty tab also publishes its empty
  // metadata and position. Wait for media and reuse Chromium's own session.
  void ObserveSession() {
    if (!contents_ || session_receiver_)
      return;
    if (auto* session = content::MediaSession::GetIfExists(contents_)) {
      session_receiver_.emplace(this);
      session->AddObserver(session_receiver_->BindNewPipeAndPassRemote());
    }
  }

  // Player IDs aren't DOM element IDs. Infer a missing soundtrack only if
  // every playing video in this frame has no audio track.
  bool VideosHaveNoAudio(content::RenderFrameHost* frame) const {
    bool has_video = false;
    for (const auto& [id, tracks] : players_) {
      if (id.frame_routing_id != frame->GetGlobalId() || !tracks.video)
        continue;
      if (tracks.audio)
        return false;
      has_video = true;
    }
    return has_video;
  }

  void ResetSample() {
    session_receiver_.reset();
    // A callback for the previous document must never replace a new sample.
    weak_factory_.InvalidateWeakPtrs();
    sample_deadline_.Stop();
    timer_.Stop();
    pending_ = 0;
    owner_pending_ = false;
    refresh_queued_ = false;
    best_owner_ = {};
    players_.clear();
    ElementStates().erase(contents_);
  }

  void Refresh() {
    if (!contents_)
      return;
    if (!players_.empty() || contents_->HasPictureInPictureVideo())
      ObserveSession();
    if (pending_) {
      refresh_queued_ = true;
      return;
    }
    refresh_queued_ = false;
    timer_.Stop();
    content::RenderFrameHost* primary = contents_->GetPrimaryMainFrame();
    if (!primary || !primary->IsRenderFrameLive()) {
      EmitChangedState();
      return;
    }
    std::vector<content::RenderFrameHost*> frames;
    primary->ForEachRenderFrameHost([&](content::RenderFrameHost* frame) {
      if (IsCurrentFrame(contents_, frame))
        frames.push_back(frame);
    });
    if (frames.empty()) {
      EmitChangedState();
      return;
    }
    pending_ = static_cast<int>(frames.size());
    best_score_ = -1;
    best_state_.clear();
    best_owner_ = {};
    // Publish available samples before the host's 400 ms activation fallback
    // even if a slow or destroyed subframe never replies.
    sample_deadline_.Start(FROM_HERE, base::Milliseconds(250), this,
                           &MediaTracker::OnSampleTimeout);
    const auto* previous = SelectedElement(contents_);
    auto* owner = previous ? CurrentFrame(contents_, previous->owner) : nullptr;
    const uint64_t previous_element_id = previous ? previous->element_id : 0;
    owner_pending_ = owner != nullptr;
    const bool audio_playing = std::any_of(
        players_.begin(), players_.end(), [](const auto& player) {
          return player.second.audio && !player.second.video;
        });
    const uint64_t audio_start = audio_playing ? audio_start_ : 0;
    const auto script = ElementActionScript(-1, 0, 0, false, false, 0, false,
                                            audio_start);
    for (content::RenderFrameHost* frame : frames) {
      const bool video_only = VideosHaveNoAudio(frame);
      frame->ExecuteJavaScriptInIsolatedWorld(
          frame == owner || video_only
              ? ElementActionScript(-1, 0, 0, false, false,
                                    frame == owner ? previous_element_id : 0,
                                    video_only, audio_start)
              : script,
          base::BindOnce(&MediaTracker::OnFrameState,
                         weak_factory_.GetWeakPtr(), frame->GetWeakDocumentPtr(),
                         frame == owner),
          ISOLATED_WORLD_ID_CHROME_INTERNAL);
    }
  }

  void OnFrameState(content::WeakDocumentPtr document, bool owner_frame,
                    base::Value value) {
    if (!contents_ || pending_ <= 0)
      return;
    if (owner_frame)
      owner_pending_ = false;
    if (value.is_dict() && CurrentFrame(contents_, document)) {
      base::DictValue candidate = std::move(value.GetDict());
      double score = -1;
      if (const base::Value* score_item = candidate.Find("score")) {
        if (score_item->is_double())
          score = score_item->GetDouble();
        else if (score_item->is_int())
          score = score_item->GetInt();
      }
      const int element_id = candidate.FindInt("elementID").value_or(0);
      const bool prefer_main_frame =
          score == best_score_ && document.AsRenderFrameHostIfValid() ==
                                      contents_->GetPrimaryMainFrame();
      if (element_id > 0 && (score > best_score_ || prefer_main_frame)) {
        best_owner_ = document;
        best_element_id_ = element_id;
        best_score_ = score;
        candidate.Remove("score");
        candidate.Remove("elementID");
        best_state_ = std::move(candidate);
      }
    }
    if (--pending_ != 0)
      return;
    sample_deadline_.Stop();
    CompleteSample(false);
  }

  void OnSampleTimeout() {
    weak_factory_.InvalidateWeakPtrs();
    pending_ = 0;
    CompleteSample(true);
  }

  void CompleteSample(bool timed_out) {
    auto* frame = CurrentFrame(contents_, best_owner_);
    const bool valid = best_score_ >= 0 && frame;
    const bool video_only = valid && best_state_.FindBool("hasVideo") == true &&
                            VideosHaveNoAudio(frame);
    const auto* pip = best_state_.FindString("pipVideoState");
    const auto* playback = best_state_.FindString("playbackState");
    const bool playing = playback && *playback == "playing";
    const bool sampled_pip = valid && pip && *pip == "inPictureInPicture";
    const bool takes_over =
        sampled_pip || (valid && playing && !video_only &&
                        best_state_.FindBool("silent") == false);
    // Missing the owner's reply is different from observing it stop. Keep
    // its element ID for the retry unless real playback or PiP took over.
    if ((timed_out && owner_pending_ && SelectedElement(contents_) && !takes_over) ||
        (contents_->HasPictureInPictureVideo() && !sampled_pip)) {
      timer_.Start(FROM_HERE, base::Seconds(2), this, &MediaTracker::Refresh);
    } else if (!valid) {
      ElementStates().erase(contents_);
      timer_.Stop();
      // Detached music players can change tracks without an element event.
      const auto state = StateFor(contents_);
      const auto* native_playback = state.FindString("playbackState");
      if (timed_out || (native_playback && *native_playback == "playing"))
        timer_.Start(FROM_HERE, base::Seconds(2), this, &MediaTracker::Refresh);
    } else {
      ElementStates()[contents_] = {std::move(best_state_), best_owner_,
                                    best_element_id_, video_only};
      // Observer callbacks handle play/pause promptly. Back off while paused,
      // and schedule the next sample after this one has completed so slow
      // renderers cannot accumulate UI-thread work.
      timer_.Start(FROM_HERE, playing ? base::Seconds(2) : base::Seconds(10),
                   this, &MediaTracker::Refresh);
    }
    EmitChangedState();
    if (refresh_queued_) {
      refresh_queued_ = false;
      Refresh();
    }
  }

  void EmitChangedState() {
    if (!contents_)
      return;
    EmitState(StateFor(contents_));
  }

  void EmitState(base::DictValue state) {
    std::string state_json;
    auto comparable = state.Clone();
    if (auto* position = comparable.FindDict("position"))
      position->Remove("ageMs");
    base::JSONWriter::Write(base::Value(std::move(comparable)), &state_json);
    if (state_json == previous_state_)
      return;
    const std::string* pip = state.FindString("pipVideoState");
    const std::string pip_state = pip ? *pip : "none";
    base::DictValue payload;
    payload.Set("schemaVersion", 1);
    payload.Set("kind", "state_changed");
    payload.Set("state", std::move(state));
    std::string json;
    base::JSONWriter::Write(base::Value(std::move(payload)), &json);
    shaar::EmitEvent(engine_, SHAAR_EVENT_MEDIA, Bytes(profile_id_),
                     Bytes(session_id_), Bytes(window_id_), Bytes(tab_id_),
                     Bytes(json));
    if (pip_state != previous_pip_) {
      base::DictValue pip_event;
      pip_event.Set("schemaVersion", 1);
      pip_event.Set("kind", "pip_changed");
      pip_event.Set("state", pip_state);
      base::JSONWriter::Write(base::Value(std::move(pip_event)), &json);
      shaar::EmitEvent(engine_, SHAAR_EVENT_MEDIA, Bytes(profile_id_),
                       Bytes(session_id_), Bytes(window_id_), Bytes(tab_id_),
                       Bytes(json));
      previous_pip_ = pip_state;
    }
    previous_state_ = std::move(state_json);
  }

  shaar_engine* engine_;
  content::WebContents* contents_;
  std::string profile_id_, session_id_, window_id_, tab_id_;
  base::OneShotTimer timer_;
  base::OneShotTimer sample_deadline_;
  struct Tracks {
    bool video;
    bool audio;
  };
  std::map<content::MediaPlayerId, Tracks> players_;
  uint64_t audio_start_ = 0;
  int pending_ = 0;
  bool owner_pending_ = false;
  bool refresh_queued_ = false;
  double best_score_ = -1;
  int best_element_id_ = 0;
  base::DictValue best_state_;
  content::WeakDocumentPtr best_owner_;
  std::string previous_state_, previous_pip_ = "none";
  std::optional<mojo::Receiver<media_session::mojom::MediaSessionObserver>>
      session_receiver_;
  base::WeakPtrFactory<MediaTracker> weak_factory_{this};
};

MediaTrackerPtr CreateMediaTracker(shaar_engine* engine,
                                   content::WebContents* contents,
                                   std::string profile_id,
                                   std::string session_id,
                                   std::string window_id,
                                   std::string tab_id) {
  return MediaTrackerPtr(
      new MediaTracker(engine, contents, std::move(profile_id),
                       std::move(session_id), std::move(window_id),
                       std::move(tab_id)),
      [](MediaTracker* tracker) { delete tracker; });
}

bool ObservesSessionForTesting(const MediaTracker* tracker) {
  return tracker->ObservesSessionForTesting();
}

void RetargetMediaTracker(MediaTracker* tracker,
                          content::WebContents* new_contents) {
  if (tracker)
    tracker->AboutToBeDiscarded(new_contents);
}

void BindRuntimeServices() {
  shaar::SetMediaRuntimeServices(&g_runtime_services);
}

std::u16string VolumeScriptForTesting(double value) {
  return ElementActionScript(SHAAR_MEDIA_SET_ELEMENT_VOLUME, value);
}

std::u16string ElementActionScriptForTesting(uint32_t command, double value) {
  return ElementActionScript(command, value);
}

shaar_error_code ApplyElementAction(content::WebContents* contents,
                                    uint32_t command, double value,
                                    ReplyContext reply_context,
                                    shaar_error* error,
                                    bool probe = false,
                                    bool probe_pip = false) {
  // Read-only sampling visits every eligible document. Only the winning
  // document receives a command or transient activation. Authored loopback
  // gestures are bound to the main document, including before playback.
  const auto* sample = SelectedElement(contents);
  const uint64_t sample_element_id = sample ? sample->element_id : 0;
  auto* frame = probe ? contents->GetPrimaryMainFrame() : nullptr;
  if (!probe && sample)
    frame = CurrentFrame(contents, sample->owner);
  if (!IsCurrentFrame(contents, frame))
    return Fail(error, SHAAR_NOT_READY, "media document is no longer available");

  auto request = std::make_shared<ElementActionRequest>(
      reply_context, contents, frame, probe, probe_pip,
      command == SHAAR_MEDIA_SET_ELEMENT_VOLUME && value > 0);
  static uint64_t next_ticket = 0;
  request->ticket = ++next_ticket;
  // PiP creation can block the browser UI thread while the renderer settles
  // its promise. Bound normal polling by actual reads (80 x 25 ms), with a
  // separate backstop for stalled IPC. Never repeat the original gesture.
  const bool wait_for_gesture = probe || command == SHAAR_MEDIA_PIP_ENTER ||
                                command == SHAAR_MEDIA_PIP_EXIT;
  request->timer.Start(
      FROM_HERE, wait_for_gesture ? base::Seconds(8) : base::Seconds(2),
      base::BindOnce(&ElementActionRequest::Finish, request, false));
  if (command == SHAAR_MEDIA_PIP_ENTER || probe) {
    frame->NotifyUserActivation(
        blink::mojom::UserActivationNotificationType::kInteraction);
  }
  frame->ExecuteJavaScriptInIsolatedWorld(
      ElementActionScript(command, value, request->ticket, probe, probe_pip,
                          sample_element_id),
      base::BindOnce(&ElementActionRequest::OnResult, request),
      ISOLATED_WORLD_ID_CHROME_INTERNAL);
  return SHAAR_OK;
}

void SetTabMuted(content::WebContents* contents, bool muted) {
  SetTabAudioMuted(contents, muted, TabMutedReason::kAudioIndicator,
                   std::string());
}

class ShaarDuckingController
    : public content::WebContentsUserData<ShaarDuckingController>,
      public content::WebContentsObserver {
 public:
  ~ShaarDuckingController() override { ramp_timer_.Stop(); }

  void SetDucking(double multiplier) {
    const double clamped = std::clamp(multiplier, 0.0, 1.0);
    if (clamped < 1.0) {
      ramp_timer_.Stop();
      ducked_ = true;
      current_multiplier_ = clamped;
      if (auto* session = content::MediaSession::Get(web_contents())) {
        session->SetEmbedderVolumeMultiplier(clamped);
      }
      return;
    }
    if (!ducked_ && !ramp_timer_.IsRunning()) {
      if (auto* session = content::MediaSession::GetIfExists(web_contents())) {
        session->SetEmbedderVolumeMultiplier(1.0);
      }
      return;
    }
    ducked_ = false;
    ramp_start_multiplier_ = current_multiplier_;
    ramp_step_ = 0;
    ramp_timer_.Start(FROM_HERE, kRampStepInterval, this,
                      &ShaarDuckingController::OnRampTick);
  }

  void WebContentsDestroyed() override { ramp_timer_.Stop(); }

 private:
  friend class content::WebContentsUserData<ShaarDuckingController>;
  static constexpr int kRampSteps = 10;
  static constexpr base::TimeDelta kRampStepInterval = base::Milliseconds(25);

  explicit ShaarDuckingController(content::WebContents* contents)
      : content::WebContentsUserData<ShaarDuckingController>(*contents),
        content::WebContentsObserver(contents) {}

  void OnRampTick() {
    ++ramp_step_;
    auto* session = content::MediaSession::GetIfExists(web_contents());
    if (!session || ramp_step_ >= kRampSteps) {
      ramp_timer_.Stop();
      current_multiplier_ = 1.0;
      if (session) {
        session->SetEmbedderVolumeMultiplier(1.0);
      }
      return;
    }
    const double t = static_cast<double>(ramp_step_) / kRampSteps;
    const double eased = 1.0 - (1.0 - t) * (1.0 - t);
    current_multiplier_ =
        ramp_start_multiplier_ + (1.0 - ramp_start_multiplier_) * eased;
    session->SetEmbedderVolumeMultiplier(current_multiplier_);
  }

  bool ducked_ = false;
  double current_multiplier_ = 1.0;
  double ramp_start_multiplier_ = 1.0;
  int ramp_step_ = 0;
  base::RepeatingTimer ramp_timer_;
  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(ShaarDuckingController);

void SetTabDucking(content::WebContents* contents, double multiplier) {
  if (!contents)
    return;
  ShaarDuckingController::CreateForWebContents(contents);
  ShaarDuckingController::FromWebContents(contents)->SetDucking(multiplier);
}

void CarryMuteOver(content::WebContents* old_contents,
                   content::WebContents* new_contents) {
  // Chromium takes a mute without a reason back with the next page.
  const auto* mute = LastMuteMetadata::FromWebContents(old_contents);
  if (!old_contents->IsAudioMuted() || !mute ||
      mute->reason == TabMutedReason::kNone) {
    return;
  }
  SetTabAudioMuted(new_contents, true, mute->reason, mute->extension_id);
}

bool ValidPosition(double position, std::optional<double> duration,
                   double rate, double age_ms) {
  return std::isfinite(position) && position >= 0 &&
         (!duration || (std::isfinite(*duration) && *duration > 0 &&
                        position <= *duration)) &&
         std::isfinite(rate) && rate >= 0 && rate <= 16 &&
         std::isfinite(age_ms) && age_ms >= 0;
}

bool IsValidControl(uint32_t command, double value, bool has_value) {
  if (command > SHAAR_MEDIA_PIP_SEEK_TO)
    return false;
  if (command == SHAAR_MEDIA_SET_TAB_MUTED)
    return has_value && (value == 0 || value == 1);
  if (command == SHAAR_MEDIA_SET_ELEMENT_VOLUME ||
      command == SHAAR_MEDIA_SET_DUCKING ||
      command == SHAAR_MEDIA_PIP_SEEK_TO || command == SHAAR_MEDIA_SEEK_TO) {
    return has_value && std::isfinite(value) && value >= 0 && value <= 86400 &&
           ((command != SHAAR_MEDIA_SET_ELEMENT_VOLUME &&
             command != SHAAR_MEDIA_SET_DUCKING) || value <= 1);
  }
  if (command == SHAAR_MEDIA_PIP_SKIP)
    return has_value && std::isfinite(value) && value != 0 && value >= -86400 &&
           value <= 86400;
  if (command == SHAAR_MEDIA_SEEK_BACKWARD ||
      command == SHAAR_MEDIA_SEEK_FORWARD)
    return !has_value || (std::isfinite(value) && value > 0 && value <= 86400);
  return !has_value;
}

bool PerformCallAction(content::MediaSession* session,
                       media_session::mojom::MediaSessionAction action) {
  if (!session || !HasAction(session, action))
    return false;
  using Action = media_session::mojom::MediaSessionAction;
  switch (action) {
    case Action::kToggleMicrophone:
      session->ToggleMicrophone();
      return true;
    case Action::kToggleCamera:
      session->ToggleCamera();
      return true;
    case Action::kHangUp:
      session->HangUp();
      return true;
    default:
      return false;
  }
}

bool MapSessionAction(uint32_t command,
                      media_session::mojom::MediaSessionAction* action) {
  if (!action)
    return false;
  using media_session::mojom::MediaSessionAction;
  switch (command) {
    case SHAAR_MEDIA_TOGGLE_MICROPHONE: *action = MediaSessionAction::kToggleMicrophone; return true;
    case SHAAR_MEDIA_TOGGLE_CAMERA: *action = MediaSessionAction::kToggleCamera; return true;
    case SHAAR_MEDIA_HANG_UP: *action = MediaSessionAction::kHangUp; return true;
    case SHAAR_MEDIA_PLAY: *action = MediaSessionAction::kPlay; return true;
    case SHAAR_MEDIA_PAUSE: *action = MediaSessionAction::kPause; return true;
    case SHAAR_MEDIA_PREVIOUS_TRACK: *action = MediaSessionAction::kPreviousTrack; return true;
    case SHAAR_MEDIA_NEXT_TRACK: *action = MediaSessionAction::kNextTrack; return true;
    case SHAAR_MEDIA_SEEK_BACKWARD: *action = MediaSessionAction::kSeekBackward; return true;
    case SHAAR_MEDIA_SEEK_FORWARD: *action = MediaSessionAction::kSeekForward; return true;
    case SHAAR_MEDIA_SEEK_TO: *action = MediaSessionAction::kSeekTo; return true;
    case SHAAR_MEDIA_PIP_PLAY: *action = MediaSessionAction::kPlay; return true;
    case SHAAR_MEDIA_PIP_PAUSE: *action = MediaSessionAction::kPause; return true;
    case SHAAR_MEDIA_PIP_ENTER: *action = MediaSessionAction::kEnterPictureInPicture; return true;
    case SHAAR_MEDIA_PIP_EXIT: *action = MediaSessionAction::kExitPictureInPicture; return true;
    default: return false;
  }
}

}  // namespace shaar::media

shaar_error_code HandleMediaOperation(
    shaar::ShaarEngineContext* context,
    shaar_engine* engine,
    shaar_scope scope,
    shaar_window* window,
    shaar_tab* tab,
    shaar_operation operation,
    shaar_bytes bytes,
    shaar_request_id request_id,
    shaar_reply_fn reply,
    void* reply_context,
    shaar_error* immediate_error) {
  content::WebContents* contents = nullptr;
  if (scope.size < sizeof(shaar_scope) ||
      ((scope.profile != nullptr) == (scope.private_session != nullptr)))
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT, "invalid media scope");
  if (operation == SHAAR_OP_MEDIA_CAPTURE_CANCEL)
    return CancelUnroutedCapture(context, engine, scope, window, tab, bytes,
                                 request_id, reply, reply_context,
                                 immediate_error);
  if (scope.private_session && (!context || !context->media_services))
    return Fail(immediate_error, SHAAR_UNSUPPORTED_CAPABILITY,
                "private media scope validation is not connected");
  if (!ValidScopeForTab(context, engine, scope, window, tab, &contents))
    return Fail(immediate_error,
                scope.private_session ? SHAAR_WRONG_SESSION : SHAAR_WRONG_PROFILE,
                "media tab does not belong to the supplied scope");
  auto args = ParseArguments(bytes);
  if (!args || args->FindInt("schemaVersion") != 1 || !reply || !request_id)
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "invalid media request envelope");

  const ReplyContext request{request_id, reply, reply_context};
  if (operation == SHAAR_OP_MEDIA_PERMISSION_DECISION) {
    const std::string* permission_id = args->FindString("id");
    const auto accepted = args->FindBool("accepted");
    // ABI 1.21 adds the optional camera and microphone the user chose.
    const auto devices = shaar::media::ParseMediaDeviceChoice(*args);
    // ABI 1.27 adds optional decision ("allow", "dismiss", or "block").
    const base::Value* raw_decision = args->Find("decision");
    std::optional<shaar::permissions::PermissionDecision> decision;
    if (!raw_decision) {
      if (accepted) {
        decision = *accepted ? shaar::permissions::PermissionDecision::kAllow
                             : shaar::permissions::PermissionDecision::kDismiss;
      }
    } else if (const std::string* text = raw_decision->GetIfString()) {
      if (*text == "allow" && accepted && *accepted)
        decision = shaar::permissions::PermissionDecision::kAllow;
      else if (*text == "dismiss" && accepted && !*accepted)
        decision = shaar::permissions::PermissionDecision::kDismiss;
      else if (*text == "block" && accepted && !*accepted)
        decision = shaar::permissions::PermissionDecision::kBlock;
    }
    if (!HasOnlyKeys(*args, {"schemaVersion", "id", "accepted", "decision",
                             "audioDeviceID", "videoDeviceID"}) ||
        !permission_id || permission_id->empty() || permission_id->size() > 128 ||
        !accepted || !devices || !decision)
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "invalid website media decision");
    std::optional<bool> allowed = shaar::media::ResolveWebsiteMediaPermission(
        engine, contents, *permission_id, *accepted, *devices);
    if (!allowed) {
      allowed = shaar::permissions::ResolveWebsitePermission(
          engine, contents, *permission_id, *decision);
    }
    if (!allowed)
      return Fail(immediate_error, SHAAR_NOT_FOUND,
                  "website media request is unavailable");
    base::DictValue result;
    result.Set("schemaVersion", 1);
    result.Set("accepted", *allowed);
    Reply(request, std::move(result));
    return SHAAR_OK;
  }
  if (operation == SHAAR_OP_PROBE_MEDIA_GESTURE) {
    if (!IsMarkedMediaProbe(engine, contents))
      return Fail(immediate_error, SHAAR_POLICY_BLOCKED,
                  "media gesture requires an owned loopback probe");
    const std::string* action = args->FindString("action");
    const std::string* element_id = args->FindString("elementID");
    const bool start_video = action && element_id &&
                             *action == "play" && *element_id == "video";
    const bool open_clip = action && element_id &&
                           *action == "playPiP" && *element_id == "clip";
    if (!HasOnlyKeys(*args, {"schemaVersion", "action", "elementID"}) ||
        (!start_video && !open_clip))
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "probe supports only authored media gestures");
    return shaar::media::ApplyElementAction(contents, SHAAR_MEDIA_PLAY, 0,
                                           request, immediate_error, true,
                                           open_clip);
  }
  if (operation == SHAAR_OP_MEDIA_GET_STATE) {
    if (!HasOnlyKeys(*args, {"schemaVersion"}))
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "getState accepts no additional fields");
    Reply(request, StateFor(contents));
    return SHAAR_OK;
  }
  if (operation == SHAAR_OP_MEDIA_CONTROL) {
    if (!HasOnlyKeys(*args, {"schemaVersion", "command", "value"}))
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "invalid media control fields");
    const auto command = args->FindInt("command");
    const base::Value* value_item = args->Find("value");
    const bool has_value = value_item != nullptr;
    double value = 0;
    if (value_item && value_item->is_double())
      value = value_item->GetDouble();
    else if (value_item && value_item->is_int())
      value = value_item->GetInt();
    else if (value_item && value_item->is_bool() &&
             command == SHAAR_MEDIA_SET_TAB_MUTED)
      value = value_item->GetBool() ? 1 : 0;
    else if (value_item)
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "invalid media control value type");
    if (!command || !shaar::media::IsValidControl(*command, value, has_value))
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "media control value is invalid");
    if (*command == SHAAR_MEDIA_SET_TAB_MUTED) {
      if (!value_item || !value_item->is_bool())
        return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                    "tab mute requires a boolean value");
      shaar::media::SetTabMuted(contents, value != 0);
      Reply(request, base::DictValue().Set("schemaVersion", 1));
      return SHAAR_OK;
    }
    if (*command == SHAAR_MEDIA_SET_DUCKING) {
      shaar::media::SetTabDucking(contents, value);
      Reply(request, base::DictValue().Set("schemaVersion", 1));
      return SHAAR_OK;
    }
    if (*command == SHAAR_MEDIA_SET_ELEMENT_VOLUME)
      return shaar::media::ApplyElementAction(contents, *command, value,
                                              request, immediate_error);
    content::MediaSession* session = content::MediaSession::GetIfExists(contents);
    media_session::mojom::MediaSessionAction action;
    const bool action_mapped =
        shaar::media::MapSessionAction(*command, &action);
    if (*command == SHAAR_MEDIA_TOGGLE_MICROPHONE ||
        *command == SHAAR_MEDIA_TOGGLE_CAMERA || *command == SHAAR_MEDIA_HANG_UP) {
      if (!action_mapped || !shaar::media::PerformCallAction(session, action))
        return Fail(immediate_error, SHAAR_UNSUPPORTED_CAPABILITY,
                    "media session does not advertise this action");
      Reply(request, base::DictValue().Set("schemaVersion", 1));
      return SHAAR_OK;
    }
    const bool relative_seek = *command == SHAAR_MEDIA_SEEK_BACKWARD ||
                               *command == SHAAR_MEDIA_SEEK_FORWARD;
    if (relative_seek && !has_value)
      value = 10;
    if ((relative_seek || *command == SHAAR_MEDIA_SEEK_TO) &&
        !SelectedElement(contents) && session && action_mapped &&
        HasAction(session, action)) {
      if (relative_seek) {
        const auto offset = base::Seconds(
            *command == SHAAR_MEDIA_SEEK_BACKWARD ? -value : value);
        if (offset.is_zero())
          return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                      "media seek offset is too small");
        session->Seek(offset);
      } else {
        session->SeekTo(base::Seconds(value));
      }
      Reply(request, base::DictValue().Set("schemaVersion", 1));
      return SHAAR_OK;
    }
    if (action_mapped && session && HasAction(session, action) &&
        *command != SHAAR_MEDIA_SEEK_BACKWARD &&
        *command != SHAAR_MEDIA_SEEK_FORWARD &&
        *command != SHAAR_MEDIA_SEEK_TO &&
        *command != SHAAR_MEDIA_PIP_PLAY &&
        *command != SHAAR_MEDIA_PIP_PAUSE) {
      // Chromium advertises play/pause for controllable players even when
      // the site has no Media Session handler. UI commands support both.
      const auto info = session->GetMediaSessionInfoSync();
      using SuspendType = content::MediaSession::SuspendType;
      if (info && info->is_controllable && *command == SHAAR_MEDIA_PLAY)
        session->Resume(SuspendType::kUI);
      else if (info && info->is_controllable && *command == SHAAR_MEDIA_PAUSE)
        session->Suspend(SuspendType::kUI);
      else
        session->DidReceiveAction(action);
      Reply(request, base::DictValue().Set("schemaVersion", 1));
      return SHAAR_OK;
    }
    if (*command == SHAAR_MEDIA_PIP_SEEK_TO ||
        *command == SHAAR_MEDIA_PIP_SKIP ||
        *command == SHAAR_MEDIA_SEEK_BACKWARD ||
        *command == SHAAR_MEDIA_SEEK_FORWARD ||
        *command == SHAAR_MEDIA_SEEK_TO ||
        *command == SHAAR_MEDIA_PIP_PLAY ||
        *command == SHAAR_MEDIA_PIP_PAUSE ||
        *command == SHAAR_MEDIA_PLAY || *command == SHAAR_MEDIA_PAUSE) {
      return shaar::media::ApplyElementAction(contents, *command, value,
                                             request, immediate_error);
    }
    if (!session || !action_mapped || !HasAction(session, action))
      return Fail(immediate_error, SHAAR_UNSUPPORTED_CAPABILITY,
                  "media session does not advertise this action");
    session->DidReceiveAction(action);
    Reply(request, base::DictValue().Set("schemaVersion", 1));
    return SHAAR_OK;
  }
  if (operation == SHAAR_OP_MEDIA_ENTER_PIP ||
      operation == SHAAR_OP_MEDIA_EXIT_PIP) {
    if (!HasOnlyKeys(*args, {"schemaVersion"}))
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "PiP operation accepts no additional fields");
    // Chromium shows one picture-in-picture window, so the app's automatic
    // video request would close the document window the page opened.
    if (operation == SHAAR_OP_MEDIA_ENTER_PIP &&
        PictureInPictureWindowManager::GetInstance()->GetChildWebContents()) {
      return Fail(immediate_error, SHAAR_CONFLICT,
                  "a picture-in-picture document is open");
    }
    return shaar::media::ApplyElementAction(
        contents, operation == SHAAR_OP_MEDIA_ENTER_PIP
                      ? SHAAR_MEDIA_PIP_ENTER : SHAAR_MEDIA_PIP_EXIT,
        0, request, immediate_error);
  }
  if (operation == SHAAR_OP_MEDIA_SET_AUTO_PIP) {
    if (!HasOnlyKeys(*args, {"schemaVersion", "allowed"}) ||
        !args->FindBool("allowed"))
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "setAutoPiP requires an allowed boolean");
  }
  if (operation == SHAAR_OP_MEDIA_LIST_CAPTURE_SOURCES ||
      operation == SHAAR_OP_MEDIA_CAPTURE_REPLY) {
    if (operation == SHAAR_OP_MEDIA_LIST_CAPTURE_SOURCES &&
        !HasOnlyKeys(*args, {"schemaVersion"}))
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "listCaptureSources accepts no additional fields");
    if (operation == SHAAR_OP_MEDIA_CAPTURE_REPLY &&
        (!HasOnlyKeys(*args, {"schemaVersion", "promptID", "decision",
                              "sourceToken", "sound"}) ||
         (args->Find("sound") && !args->FindBool("sound"))))
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "captureReply has invalid fields");
    if (operation == SHAAR_OP_MEDIA_CAPTURE_REPLY) {
      const std::string* prompt_id = args->FindString("promptID");
      const std::string* decision = args->FindString("decision");
      const std::string* source_token = args->FindString("sourceToken");
      if (!prompt_id || prompt_id->empty() || !decision ||
          (*decision != "approve" && *decision != "cancel") ||
          ((*decision == "approve") != (source_token && !source_token->empty())))
        return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                    "captureReply requires a prompt and matching decision token");
    }
  }
  if (operation == SHAAR_OP_MEDIA_SET_AUTO_PIP ||
      operation == SHAAR_OP_MEDIA_LIST_CAPTURE_SOURCES ||
      operation == SHAAR_OP_MEDIA_CAPTURE_REPLY) {
    if (!context->media_services)
      return Fail(immediate_error, SHAAR_UNSUPPORTED_CAPABILITY,
                  "media runtime services are not connected");
    return context->media_services->SubmitSupplementalOperation(
        engine, scope, window, tab, operation, bytes, request_id, reply,
        reply_context, immediate_error);
  }
  return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
              "unknown media operation");
}
