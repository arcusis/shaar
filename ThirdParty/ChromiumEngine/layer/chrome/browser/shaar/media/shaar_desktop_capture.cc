// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/media/shaar_desktop_capture.h"

#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_split.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/uuid.h"
#include "base/values.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/lifecycle/shaar_lifecycle.h"
#include "chrome/browser/shaar/media/shaar_system_capture_picker.h"
#include "chrome/browser/shaar/permissions/shaar_asking_page.h"
#include "content/public/browser/media_stream_request.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_media_capture_id.h"

namespace shaar::desktop_capture {
namespace {

using CaptureError = blink::mojom::MediaStreamRequestResult;
using PickerResult = DesktopMediaPicker::DoneCallbackArgumentType;
using MediaID = content::DesktopMediaID;
using permissions::AskingPage;
using permissions::TabDirectory;

constexpr base::TimeDelta kQuestionLifetime = base::Minutes(2);

std::string KindOf(DesktopMediaList::Type type) {
  switch (type) {
    case DesktopMediaList::Type::kScreen:
      return "screen";
    case DesktopMediaList::Type::kWindow:
      return "window";
    case DesktopMediaList::Type::kWebContents:
    case DesktopMediaList::Type::kCurrentTab:
      return "tab";
    case DesktopMediaList::Type::kNone:
      return {};
  }
  return {};
}

std::set<std::string> KindsOf(
    const std::vector<std::unique_ptr<DesktopMediaList>>& lists) {
  std::set<std::string> kinds;
  for (const auto& list : lists)
    kinds.insert(KindOf(list->GetMediaListType()));
  kinds.erase(std::string());
  return kinds;
}

// What the page wants to happen with its own tab.
std::string_view OwnTabWish(const content::MediaStreamRequest& request) {
  if (request.exclude_self_browser_surface)
    return "excluded";
  if (request.video_type ==
      blink::mojom::MediaStreamType::DISPLAY_VIDEO_CAPTURE_THIS_TAB) {
    return "preferred";
  }
  return "offered";
}

// A source from the reply of the app: "tab:<UUID>:0", "window:<number>:0" and
// "screen:<number>:0", or "window" and "screen" for the picker of macOS.
struct ChosenSource {
  std::string kind;
  std::string tab_id;
  uint32_t native_id = 0;
};

std::optional<ChosenSource> ParseSourceToken(std::string_view token) {
  const std::vector<std::string> parts = base::SplitString(
      token, ":", base::KEEP_WHITESPACE, base::SPLIT_WANT_ALL);
  ChosenSource source{.kind = parts.empty() ? std::string() : parts[0]};
  const bool is_native = source.kind == "window" || source.kind == "screen";
  if (parts.size() == 1 && is_native)
    return source;
  if (parts.size() != 3 || parts[2] != "0")
    return std::nullopt;
  if (is_native) {
    const bool is_number = base::StringToUint(parts[1], &source.native_id) &&
                           source.native_id != 0 &&
                           base::NumberToString(source.native_id) == parts[1];
    return is_number ? std::optional(source) : std::nullopt;
  }
  source.tab_id = parts[1];
  const bool is_tab = source.kind == "tab" &&
                      base::Uuid::ParseCaseInsensitive(parts[1]).is_valid();
  return is_tab ? std::optional(source) : std::nullopt;
}

MediaID::Type NativeType(const ChosenSource& source) {
  return source.kind == "screen" ? MediaID::TYPE_SCREEN : MediaID::TYPE_WINDOW;
}

class CaptureQuestion;

std::map<std::string, raw_ptr<CaptureQuestion>>& Questions() {
  static base::NoDestructor<std::map<std::string, raw_ptr<CaptureQuestion>>>
      questions;
  return *questions;
}

// One request of a page to share something. Chromium owns it until it has the
// answer, and deletes it earlier when the request ends in another way.
class CaptureQuestion final : public DesktopMediaPicker {
 public:
  explicit CaptureQuestion(const content::MediaStreamRequest& request)
      : frame_id_(request.render_process_id, request.render_frame_id),
        own_tab_(OwnTabWish(request)) {}

  CaptureQuestion(const CaptureQuestion&) = delete;
  CaptureQuestion& operator=(const CaptureQuestion&) = delete;
  ~CaptureQuestion() override { CloseSheet(); }

  void Show(const Params& params,
            std::vector<std::unique_ptr<DesktopMediaList>> source_lists,
            DoneCallback done) override {
    done_ = std::move(done);
    kinds_ = KindsOf(source_lists);
    wants_sound_ = params.request_audio;
    auto* frame =
        content::RenderFrameHost::FromID(frame_id_.first, frame_id_.second);
    page_ = AskingPage::For(frame, base::BindOnce(&CaptureQuestion::Refuse,
                                                  weak_factory_.GetWeakPtr()));
    if (!page_ || kinds_.empty()) {
      Refuse();
      return;
    }
    Ask();
  }

  const AskingPage& page() const { return *page_; }

  // The answer of the app, which closed its sheet. This object can be gone
  // after the call.
  shaar_error_code Answer(bool approved, std::string_view token, bool sound) {
    Questions().erase(id_);
    if (!page_->IsStillAsking() || (approved && !page_->IsShown())) {
      Refuse();
      return SHAAR_CANCELLED;
    }
    if (!approved) {
      EndWithNo();
      return SHAAR_OK;
    }
    const std::optional<ChosenSource> source = ParseSourceToken(token);
    if (source && kinds_.contains(source->kind)) {
      if (source->kind == "tab")
        return Share(TabSource(source->tab_id, sound));
      if (uses_system_picker() && !source->native_id)
        return ChooseInMacOS(NativeType(*source));
      if (!uses_system_picker() && source->native_id)
        return Share(MediaID(NativeType(*source), source->native_id));
    }
    return Share(std::nullopt);
  }

  // Ends the request without an answer of the person.
  void Refuse() { Finish(base::unexpected(CaptureError::PERMISSION_DENIED)); }

 private:
  bool uses_system_picker() const {
    return page_->tab().engine->use_system_capture_picker;
  }

  void Ask() {
    id_ = base::Uuid::GenerateRandomV4().AsLowercaseString();
    Questions().emplace(id_, this);
    lifetime_.Start(FROM_HERE, kQuestionLifetime, this,
                    &CaptureQuestion::EndWithNo);
    base::ListValue kinds;
    for (const std::string& kind : kinds_)
      kinds.Append(kind);
    base::DictValue details;
    details.Set("sourceTypes", std::move(kinds));
    details.Set("wantsSound", wants_sound_);
    details.Set("ownTab", own_tab_);
    details.Set("systemPicker", uses_system_picker());
    // The app can answer inside the event, and that deletes this object.
    const auto self = weak_factory_.GetWeakPtr();
    const shaar_error_code asked =
        page_->Ask("desktopCaptureRequested", id_, std::move(details));
    if (asked != SHAAR_OK && self)
      Refuse();
  }

  // A tab of the same profile and session.
  std::optional<MediaID> TabSource(const std::string& tab_id,
                                   bool sound) const {
    const windows_tabs::PageTab& own = page_->tab();
    content::WebContents* target =
        TabDirectory::Get().PageOf(own.engine, tab_id);
    const auto chosen =
        target ? TabDirectory::Get().TabOf(target) : std::nullopt;
    if (!chosen || chosen->profile_id != own.profile_id ||
        chosen->session_id != own.session_id ||
        target->GetBrowserContext() != page_->browser_context() ||
        (chosen->tab == own.tab && own_tab_ == "excluded")) {
      return std::nullopt;
    }
    content::RenderFrameHost* main_frame = target->GetPrimaryMainFrame();
    MediaID source(MediaID::TYPE_WEB_CONTENTS, MediaID::kNullId,
                   content::WebContentsMediaCaptureId(
                       main_frame->GetProcess()->GetID().value(),
                       main_frame->GetRoutingID()));
    source.audio_share = wants_sound_ && sound;
    return source;
  }

  shaar_error_code Share(std::optional<MediaID> source) {
    if (!source) {
      Refuse();
      return SHAAR_PERMISSION_DENIED;
    }
    Finish(base::ok(*source));
    return SHAAR_OK;
  }

  // The sheet of the app is done; the person now chooses in macOS.
  shaar_error_code ChooseInMacOS(MediaID::Type type) {
    lifetime_.Stop();
    if (OpenSystemPicker(type, base::BindOnce(&CaptureQuestion::OnSystemChoice,
                                              weak_factory_.GetWeakPtr()))) {
      return SHAAR_OK;
    }
    Refuse();
    return SHAAR_CONFLICT;
  }

  // The answer can come minutes after the question, so look at the page again.
  void OnSystemChoice(std::optional<MediaID> choice) {
    if (!choice) {
      EndWithNo();
      return;
    }
    if (!page_->IsStillAsking()) {
      ReleaseSystemChoice(*choice);
      Refuse();
      return;
    }
    Finish(base::ok(*choice));
  }

  void EndWithNo() {
    page_->WaitForClick();
    Finish(base::unexpected(CaptureError::PERMISSION_DENIED_BY_USER));
  }

  // Takes the sheet away when the app still shows it.
  void CloseSheet() {
    if (Questions().erase(id_) > 0)
      page_->TakeBack("desktopCaptureDismissed", id_);
  }

  // Chromium deletes this object inside the callback.
  void Finish(PickerResult result) {
    lifetime_.Stop();
    CloseSheet();
    if (done_)
      std::move(done_).Run(std::move(result));
  }

  const std::pair<int, int> frame_id_;
  const std::string own_tab_;
  std::string id_;
  std::set<std::string> kinds_;
  bool wants_sound_ = false;
  DoneCallback done_;
  std::unique_ptr<AskingPage> page_;
  base::OneShotTimer lifetime_;
  base::WeakPtrFactory<CaptureQuestion> weak_factory_{this};
};

CaptureQuestion* FindQuestion(std::string_view prompt_id) {
  const auto found = Questions().find(std::string(prompt_id));
  return found == Questions().end() ? nullptr : found->second.get();
}

}  // namespace

bool IsActive() {
  return lifecycle::ActiveEngine() != nullptr;
}

std::unique_ptr<DesktopMediaPicker> CreatePicker(
    const content::MediaStreamRequest& request) {
  return std::make_unique<CaptureQuestion>(request);
}

shaar_error_code Resolve(shaar_engine* engine,
                         shaar_window* window,
                         shaar_tab* tab,
                         std::string_view prompt_id,
                         std::string_view decision,
                         std::string_view source_token,
                         bool sound) {
  CaptureQuestion* question = FindQuestion(prompt_id);
  if (!question)
    return SHAAR_NOT_FOUND;
  if (!question->page().IsAskedBy(engine, window, tab)) {
    question->Refuse();
    return SHAAR_CANCELLED;
  }
  if (decision != "approve" && decision != "cancel") {
    question->Refuse();
    return SHAAR_INVALID_ARGUMENT;
  }
  return question->Answer(decision == "approve", source_token, sound);
}

bool CancelForProfile(shaar_engine* engine,
                      std::string_view profile_id,
                      std::string_view prompt_id) {
  CaptureQuestion* question = FindQuestion(prompt_id);
  if (!question || question->page().tab().engine != engine ||
      profile_id.empty() ||
      question->page().tab().profile_id != profile_id) {
    return false;
  }
  question->Refuse();
  return true;
}

}  // namespace shaar::desktop_capture
