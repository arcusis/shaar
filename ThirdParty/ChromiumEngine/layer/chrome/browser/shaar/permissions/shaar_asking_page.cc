// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/permissions/shaar_asking_page.h"

#include <set>
#include <string>
#include <utility>

#include "base/functional/bind.h"
#include "base/json/json_writer.h"
#include "base/memory/ptr_util.h"
#include "base/no_destructor.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/local_network/shaar_local_network_rule.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_user_data.h"
#include "third_party/blink/public/common/input/web_input_event.h"
#include "ui/base/page_transition_types.h"

namespace shaar::permissions {
namespace {

class RealTabDirectory final : public TabDirectory {
 public:
  std::optional<windows_tabs::PageTab> TabOf(
      content::WebContents* contents) override {
    return windows_tabs::FindTabOfPage(contents);
  }
  content::WebContents* PageOf(shaar_engine* engine,
                               std::string_view tab_id) override {
    return windows_tabs::Registry().FindWebContentsByID(engine, tab_id);
  }
  void ShowTabBehind(content::WebContents* contents) override {
    windows_tabs::RequestPictureInPictureOpener(contents);
  }
};

TabDirectory* g_directory_for_testing = nullptr;

std::set<AskingPage*>& OpenQuestions() {
  static base::NoDestructor<std::set<AskingPage*>> questions;
  return *questions;
}

// Longer than Chromium counts a click as fresh.
constexpr base::TimeDelta kOldClick = base::Seconds(6);

// Belongs to a page that has to wait for the next click of the person.
class ClickWait final : public content::WebContentsObserver,
                        public content::WebContentsUserData<ClickWait> {
 public:
  ~ClickWait() override = default;

  // A click in a floating window counts for the page behind it, but arrives
  // there only as a fresh click of the frame.
  static bool IsOver(content::WebContents* contents,
                     content::RenderFrameHost* frame) {
    const auto* wait = FromWebContents(contents);
    return !wait || (base::TimeTicks::Now() - wait->since_ > kOldClick &&
                     frame->HasTransientUserActivation());
  }

  void DidGetUserInteraction(const blink::WebInputEvent& event) override {
    if (event.GetType() != blink::WebInputEvent::Type::kGestureScrollBegin)
      End();
  }
  // The person loads the page again or goes to another address.
  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame() && handle->HasCommitted() &&
        !handle->IsRendererInitiated() &&
        !(handle->GetPageTransition() & ui::PAGE_TRANSITION_FORWARD_BACK)) {
      End();
    }
  }

 private:
  friend class content::WebContentsUserData<ClickWait>;
  explicit ClickWait(content::WebContents* contents)
      : content::WebContentsObserver(contents),
        content::WebContentsUserData<ClickWait>(*contents) {}

  void End() { web_contents()->RemoveUserData(UserDataKey()); }

  const base::TimeTicks since_ = base::TimeTicks::Now();
  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(ClickWait);

shaar_bytes Bytes(const std::string& text) {
  return {text.data(), text.size()};
}

// Has its own copy of the tab, because the app can end the question inside the
// event.
shaar_error_code Send(windows_tabs::PageTab tab, base::DictValue payload) {
  std::string json;
  if (!shaar::EngineIsLive(tab.engine) ||
      !base::JSONWriter::Write(payload, &json)) {
    return SHAAR_NOT_READY;
  }
  return shaar::EmitEvent(tab.engine, SHAAR_EVENT_PERMISSION,
                          Bytes(tab.profile_id), Bytes(tab.session_id),
                          Bytes(tab.window_id), Bytes(tab.tab_id), Bytes(json));
}

}  // namespace

FrameSnapshot SnapshotFor(content::WebContents* contents,
                          content::RenderFrameHost* frame) {
  FrameSnapshot live;
  if (!contents || !frame)
    return live;
  live.token = frame->GetFrameToken().ToString();
  live.active = frame->IsActive();
  live.same_contents =
      content::WebContents::FromRenderFrameHost(frame) == contents;
  live.navigation_id = frame->GetNavigationId();
  return live;
}

FrameWatcher::FrameWatcher(content::WebContents* contents,
                           FrameSnapshot stored,
                           base::OnceClosure left)
    : content::WebContentsObserver(contents),
      stored_(std::move(stored)),
      left_(std::move(left)) {}

FrameWatcher::~FrameWatcher() = default;

void FrameWatcher::End() {
  if (left_) {
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(FROM_HERE,
                                                             std::move(left_));
  }
}

void FrameWatcher::DidFinishNavigation(content::NavigationHandle* handle) {
  if (!handle || !handle->HasCommitted())
    return;
  const FrameSnapshot live =
      SnapshotFor(web_contents(), handle->GetRenderFrameHost());
  if (FrameLeftTheRequest(stored_, live, handle->IsSameDocument(), false))
    End();
}

void FrameWatcher::RenderFrameDeleted(content::RenderFrameHost* frame) {
  const FrameSnapshot live = SnapshotFor(web_contents(), frame);
  if (FrameLeftTheRequest(stored_, live, false, true))
    End();
}

void FrameWatcher::PrimaryPageChanged(content::Page&) {
  End();
}

// static
TabDirectory& TabDirectory::Get() {
  static base::NoDestructor<RealTabDirectory> real;
  return g_directory_for_testing ? *g_directory_for_testing : *real;
}

// static
void TabDirectory::SetForTesting(TabDirectory* directory) {
  g_directory_for_testing = directory;
}

// static
void AskingPage::EndAllOf(content::WebContents* contents) {
  for (AskingPage* page : OpenQuestions()) {
    if (page->contents() == contents)
      page->watcher_.End();
  }
}

// static
std::unique_ptr<AskingPage> AskingPage::For(content::RenderFrameHost* frame,
                                            base::OnceClosure left) {
  auto* contents =
      frame ? content::WebContents::FromRenderFrameHost(frame) : nullptr;
  // A floating document window is no tab. What it recorded would have no sign.
  std::optional<windows_tabs::PageTab> tab =
      contents ? TabDirectory::Get().TabOf(contents) : std::nullopt;
  // A window with a session of its own has no sign yet that a page uses the
  // camera or the screen, so nothing there may start that.
  if (!tab || !tab->session_id.empty() || !frame->IsActive() ||
      !frame->IsRenderFrameLive() ||
      !contents->GetLastCommittedURL().SchemeIsHTTPOrHTTPS() ||
      !frame->GetLastCommittedOrigin().GetURL().SchemeIsHTTPOrHTTPS() ||
      local_network::IsRefused(contents) ||
      !ClickWait::IsOver(contents, frame)) {
    return nullptr;
  }
  return base::WrapUnique(
      new AskingPage(frame, *std::move(tab), std::move(left)));
}

AskingPage::AskingPage(content::RenderFrameHost* frame,
                       windows_tabs::PageTab tab,
                       base::OnceClosure left)
    : tab_(std::move(tab)),
      contents_(
          content::WebContents::FromRenderFrameHost(frame)->GetWeakPtr()),
      frame_id_(frame->GetGlobalId()),
      frame_(SnapshotFor(contents_.get(), frame)),
      origin_(frame->GetLastCommittedOrigin()),
      watcher_(contents_.get(), frame_, std::move(left)) {
  OpenQuestions().insert(this);
}

AskingPage::~AskingPage() {
  OpenQuestions().erase(this);
}

content::BrowserContext* AskingPage::browser_context() const {
  return contents_ ? contents_->GetBrowserContext() : nullptr;
}

bool AskingPage::IsAskedBy(shaar_engine* engine,
                           shaar_window* window,
                           shaar_tab* tab) const {
  return tab_.engine == engine && tab_.window == window && tab_.tab == tab;
}

bool AskingPage::IsStillAsking() const {
  auto* frame = content::RenderFrameHost::FromID(frame_id_);
  if (watcher_.ended() || !contents_ ||
      !FrameStillBound(frame_, SnapshotFor(contents_.get(), frame)) ||
      !frame->IsRenderFrameLive() ||
      frame->GetLastCommittedOrigin() != origin_ ||
      local_network::IsRefused(contents_.get())) {
    return false;
  }
  const auto now = TabDirectory::Get().TabOf(contents_.get());
  return now && IsAskedBy(now->engine, now->window, now->tab) &&
         now->profile_id == tab_.profile_id &&
         now->session_id == tab_.session_id && now->tab_id == tab_.tab_id;
}

bool AskingPage::IsShown() const {
  const auto now = contents_
                       ? TabDirectory::Get().TabOf(contents_.get())
                       : std::nullopt;
  return now && now->selected;
}

shaar_error_code AskingPage::Ask(std::string_view kind,
                                 std::string_view id,
                                 base::DictValue details) const {
  if (!contents_)
    return SHAAR_NOT_FOUND;
  details.Set("schemaVersion", 1);
  details.Set("kind", kind);
  details.Set("id", id);
  details.Set("pageURL", contents_->GetLastCommittedURL().spec());
  details.Set("origin", origin_.GetURL().spec());
  details.Set("frameID", frame_.token);
  const base::WeakPtr<const AskingPage> self = weak_factory_.GetWeakPtr();
  const shaar_error_code sent = Send(tab_, std::move(details));
  if (sent == SHAAR_OK && self)
    ShowTabOfFloatingWindow();
  return sent;
}

void AskingPage::WaitForClick() const {
  if (!contents_)
    return;
  // Always a new one: an old one may be over by now.
  contents_->RemoveUserData(ClickWait::UserDataKey());
  ClickWait::CreateForWebContents(contents_.get());
}

void AskingPage::TakeBack(std::string_view kind, std::string_view id) const {
  base::DictValue payload;
  payload.Set("schemaVersion", 1);
  payload.Set("kind", kind);
  payload.Set("id", id);
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(base::IgnoreResult(&Send), tab_,
                                std::move(payload)));
}

void AskingPage::ShowTabOfFloatingWindow() const {
  auto* frame = content::RenderFrameHost::FromID(frame_id_);
  if (frame && frame->HasTransientUserActivation() && !IsShown())
    TabDirectory::Get().ShowTabBehind(contents_.get());
}

}  // namespace shaar::permissions
