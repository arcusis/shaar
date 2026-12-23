// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/media/shaar_media_permission.h"

#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <utility>

#include "base/functional/bind.h"
#include "base/memory/scoped_refptr.h"
#include "base/json/json_writer.h"
#include "base/no_destructor.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "base/values.h"
#include "chrome/browser/media/webrtc/media_capture_devices_dispatcher.h"
#include "chrome/browser/media/webrtc/media_stream_capture_indicator.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/lifecycle/shaar_lifecycle.h"
#include "chrome/browser/shaar/permissions/shaar_asking_page.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "components/user_prefs/user_prefs.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/media_stream_request.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "third_party/blink/public/mojom/mediastream/media_stream.mojom.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace shaar::media {
namespace {

struct PendingPermission {
  std::unique_ptr<permissions::AskingPage> page;
  bool audio;
  bool video;
  base::OnceCallback<void(bool)> decision;
};

using PendingMap = std::map<std::string, PendingPermission>;

PendingMap& Pending() {
  static base::NoDestructor<PendingMap> pending;
  return *pending;
}

uint64_t& NextRequestID() {
  static uint64_t next = 0;
  return next;
}

void Finish(std::string_view request_id, bool allowed) {
  auto found = Pending().find(std::string(request_id));
  if (found == Pending().end())
    return;
  auto callback = std::move(found->second.decision);
  Pending().erase(found);
  std::move(callback).Run(allowed);
}

// Ends a question that nobody answered, or whose document is gone.
void Expire(std::string request_id) {
  const auto found = Pending().find(request_id);
  if (found == Pending().end())
    return;
  const permissions::AskingPage& page = *found->second.page;
  if (page.IsStillAsking())
    page.WaitForClick();
  page.TakeBack("websiteMediaDismissed", request_id);
  Finish(request_id, false);
}

class CaptureObserver final : public MediaStreamCaptureIndicator::Observer {
 public:
  explicit CaptureObserver(shaar_engine* engine)
      : engine_(engine),
        indicator_(MediaCaptureDevicesDispatcher::GetInstance()
                       ->GetMediaStreamCaptureIndicator()) {
    indicator_->AddObserver(this);
  }

  ~CaptureObserver() override { indicator_->RemoveObserver(this); }

  void OnIsCapturingVideoChanged(content::WebContents* contents, bool) override {
    Publish(contents);
  }
  void OnIsCapturingAudioChanged(content::WebContents* contents, bool) override {
    Publish(contents);
  }
  void OnIsCapturingTabChanged(content::WebContents* contents, bool) override {
    Publish(contents);
  }
  void OnIsCapturingWindowChanged(content::WebContents* contents, bool) override {
    Publish(contents);
  }
  void OnIsCapturingDisplayChanged(content::WebContents* contents, bool) override {
    Publish(contents);
  }

 private:
  void Publish(content::WebContents* contents) {
    if (!lifecycle::EngineIsReady(engine_))
      return;
    auto identity = windows_tabs::Registry().FindRegularTab(engine_, contents);
    if (!identity)
      return;
    base::DictValue payload;
    payload.Set("schemaVersion", 1);
    payload.Set("kind", "capture_changed");
    payload.Set("camera", indicator_->IsCapturingVideo(contents));
    payload.Set("microphone", indicator_->IsCapturingAudio(contents));
    payload.Set("screen", indicator_->IsCapturingTab(contents) ||
                              indicator_->IsCapturingWindow(contents) ||
                              indicator_->IsCapturingDisplay(contents));
    std::string json;
    if (!base::JSONWriter::Write(payload, &json))
      return;
    shaar::EmitEvent(
        engine_, SHAAR_EVENT_MEDIA,
        {identity->profile_id.data(), identity->profile_id.size()}, {},
        {identity->window_id.data(), identity->window_id.size()},
        {identity->tab_id.data(), identity->tab_id.size()},
        {json.data(), json.size()});
  }

  shaar_engine* engine_;
  scoped_refptr<MediaStreamCaptureIndicator> indicator_;
};

std::unique_ptr<CaptureObserver> g_capture_observer;

}  // namespace

void StartCaptureObserving(shaar_engine* engine) {
  if (engine && !g_capture_observer)
    g_capture_observer = std::make_unique<CaptureObserver>(engine);
}

void StopCaptureObserving() {
  g_capture_observer.reset();
}

void StopCapturing(content::WebContents* contents) {
  constexpr int kEverything = MediaStreamCaptureIndicator::kUserMedia |
                              MediaStreamCaptureIndicator::kDisplayMedia;
  MediaCaptureDevicesDispatcher::GetInstance()
      ->GetMediaStreamCaptureIndicator()
      ->StopMediaCapturing(contents, kEverything);
}

void RequestWebsiteMediaPermission(
    content::WebContents* contents, const content::MediaStreamRequest& request,
    base::OnceCallback<void(bool)> decision) {
  auto* frame = content::RenderFrameHost::FromID(request.render_process_id,
                                                 request.render_frame_id);
  const bool audio = request.audio_type ==
                     blink::mojom::MediaStreamType::DEVICE_AUDIO_CAPTURE;
  const bool video = request.video_type ==
                     blink::mojom::MediaStreamType::DEVICE_VIDEO_CAPTURE;
  const std::string id = std::to_string(++NextRequestID());
  auto page = permissions::AskingPage::For(frame, base::BindOnce(&Expire, id));
  if (!page || content::WebContents::FromRenderFrameHost(frame) != contents ||
      page->origin().GetURL() != request.security_origin ||
      (!audio && !video)) {
    std::move(decision).Run(false);
    return;
  }

  base::ListValue kinds;
  if (video)
    kinds.Append("camera");
  if (audio)
    kinds.Append("microphone");
  base::DictValue details;
  details.Set("permissions", std::move(kinds));
  // The app can answer inside the event, and that deletes the page.
  const permissions::AskingPage& asking = *page;
  Pending().emplace(id, PendingPermission{std::move(page), audio, video,
                                          std::move(decision)});
  base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE, base::BindOnce(&Expire, id), base::Minutes(2));
  if (asking.Ask("websiteMediaRequested", id, std::move(details)) != SHAAR_OK)
    Finish(id, false);
}

std::optional<bool> ResolveWebsiteMediaPermission(
    shaar_engine* engine, content::WebContents* contents,
    std::string_view request_id, bool accepted,
    const MediaDeviceChoice& devices) {
  auto found = Pending().find(std::string(request_id));
  if (found == Pending().end())
    return std::nullopt;
  const PendingPermission& pending = found->second;
  // Only an answer that a person could give to a question they saw counts.
  const bool allowed = accepted && pending.page->tab().engine == engine &&
                       pending.page->contents() == contents &&
                       pending.page->IsStillAsking() && pending.page->IsShown();
  if (!accepted)
    pending.page->WaitForClick();
  if (!allowed) {
    Finish(request_id, false);
    return false;
  }
  // Chromium picks the granted devices synchronously inside the decision
  // callback, so the preference only needs to hold while Finish runs.
  MediaDeviceChoice requested;
  if (pending.audio)
    requested.audio_device_id = devices.audio_device_id;
  if (pending.video)
    requested.video_device_id = devices.video_device_id;
  const MediaCaptureDevicesDispatcher* dispatcher =
      MediaCaptureDevicesDispatcher::GetInstance();
  ScopedPreferredCaptureDevices preferred(
      *user_prefs::UserPrefs::Get(contents->GetBrowserContext()), requested,
      dispatcher->GetAudioCaptureDevices(),
      dispatcher->GetVideoCaptureDevices());
  Finish(request_id, true);
  return true;
}

}  // namespace shaar::media
