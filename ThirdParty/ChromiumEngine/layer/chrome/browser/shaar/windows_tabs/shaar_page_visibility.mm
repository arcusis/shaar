// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/windows_tabs/shaar_page_visibility.h"

#include <os/log.h>

#include <unordered_map>
#include <unordered_set>

#include "base/functional/bind.h"
#include "base/no_destructor.h"
#include "chrome/browser/shaar/windows_tabs/shaar_window_cover.h"
#include "content/public/browser/shaar_page_place.h"
#include "content/public/browser/web_contents.h"
#include "url/gurl.h"

@protocol ShaarVisibilityDeferringWindow <NSObject>
@optional
@property(nonatomic) BOOL shaarDeferVisibilityUpdates;
@end

namespace shaar::windows_tabs {

NSNotificationName const kPageHostWindowOrderedNotification =
    @"ShaarPageHostWindowOrdered";

namespace {

std::unordered_map<void*, WindowVisibility*>& Windows() {
  static base::NoDestructor<std::unordered_map<void*, WindowVisibility*>>
      windows;
  return *windows;
}

std::unordered_set<PageVisibility*>& Pages() {
  static base::NoDestructor<std::unordered_set<PageVisibility*>> pages;
  return *pages;
}

bool IsChromeWebStoreOrigin(const GURL& url) {
  return url.SchemeIs("https") && url.host() == "chromewebstore.google.com" &&
         url.EffectiveIntPort() == 443;
}

bool IsDeferringVisibilityUpdates(NSWindow* window) {
  return [window respondsToSelector:@selector(shaarDeferVisibilityUpdates)] &&
         [static_cast<id<ShaarVisibilityDeferringWindow>>(window)
             shaarDeferVisibilityUpdates];
}

bool ReportedVisible(NSWindow* window) {
  return window.occlusionState & NSWindowOcclusionStateVisible;
}

}  // namespace

WindowVisibility::WindowVisibility(NSWindow* window) : window_(window) {
  Windows()[(__bridge void*)window] = this;
  observers_ = [NSMutableArray array];
  workspace_observers_ = [NSMutableArray array];
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
  auto observe = [&](NSNotificationName name, id object,
                     void (^block)(NSNotification*)) {
    [observers_ addObject:[center addObserverForName:name
                                              object:object
                                               queue:nil
                                          usingBlock:block]];
  };
  // The observers are removed in the destructor, before `this` goes away.
  auto refresh = ^(NSNotification*) { Refresh(); };
  observe(NSWindowDidChangeOcclusionStateNotification, window, refresh);
  for (NSNotificationName name in @[
         NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification,
         NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification
       ]) {
    observe(name, window, refresh);
  }
  auto changed = ^(NSNotification*) { OnWindowChanged(); };
  for (NSNotificationName name in @[
         NSWindowDidMiniaturizeNotification,
         NSWindowDidDeminiaturizeNotification,
         kPageHostWindowOrderedNotification, NSWindowWillMoveNotification,
         NSWindowDidMoveNotification, NSWindowWillStartLiveResizeNotification,
         NSWindowDidResizeNotification,
         NSWindowWillCloseNotification
       ]) {
    observe(name, window, changed);
  }
  observe(NSWindowDidEndLiveResizeNotification, window, changed);
  auto fullscreen_started = ^(NSNotification*) { FullscreenChangeStarted(); };
  auto fullscreen_ended = ^(NSNotification*) { FullscreenChangeEnded(); };
  observe(NSWindowWillEnterFullScreenNotification, window, fullscreen_started);
  observe(NSWindowWillExitFullScreenNotification, window, fullscreen_started);
  observe(NSWindowDidEnterFullScreenNotification, window, fullscreen_ended);
  observe(NSWindowDidExitFullScreenNotification, window, fullscreen_ended);
  observe(NSApplicationDidHideNotification, nil, refresh);
  observe(NSApplicationDidUnhideNotification, nil,
          ^(NSNotification*) { AppUnhidden(); });

  NSNotificationCenter* workspace = NSWorkspace.sharedWorkspace.notificationCenter;
  [workspace_observers_
      addObject:[workspace
                    addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification
                                object:nil
                                 queue:nil
                            usingBlock:refresh]];
  auto observe_displays = [&](NSNotificationName name, bool asleep) {
    [workspace_observers_
        addObject:[workspace addObserverForName:name
                                         object:nil
                                          queue:nil
                                     usingBlock:^(NSNotification*) {
                                       DisplaysAsleep(asleep);
                                     }]];
  };
  observe_displays(NSWorkspaceScreensDidSleepNotification, true);
  observe_displays(NSWorkspaceScreensDidWakeNotification, false);
  ReadWindow();
}

WindowVisibility::~WindowVisibility() {
  for (id observer in observers_)
    [NSNotificationCenter.defaultCenter removeObserver:observer];
  for (id observer in workspace_observers_)
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:observer];
  Windows().erase((__bridge void*)window_);
  UpdateCovers(nil);
  PageVisibility::ForgetWindow(this);
  PageVisibility::UpdatePages();
}

// static
WindowVisibility* WindowVisibility::For(NSWindow* window) {
  auto found = Windows().find((__bridge void*)window);
  return found == Windows().end() ? nullptr : found->second;
}

// static
content::Visibility WindowVisibility::DecideOnce(NSWindow* window) {
  return Decide(window, Stage::kShown);
}

// static
content::Visibility WindowVisibility::Decide(NSWindow* window, Stage stage) {
  if (window.isMiniaturized)
    return content::Visibility::HIDDEN;
  if (!window.isVisible) {
    return stage == Stage::kOpening ? content::Visibility::VISIBLE
                                    : content::Visibility::HIDDEN;
  }
  if (ReportedVisible(window) || stage != Stage::kShown)
    return content::Visibility::VISIBLE;
  return content::Visibility::OCCLUDED;
}

content::Visibility WindowVisibility::Decide() const {
  const content::Visibility visibility = Decide(window_, stage_);
  const bool covered =
      displays_asleep_ || (covered_ && stage_ == Stage::kShown);
  return covered && visibility == content::Visibility::VISIBLE
             ? content::Visibility::OCCLUDED
             : visibility;
}

bool WindowVisibility::IsOrderedOut() const {
  return !window_.isVisible && !window_.isMiniaturized;
}

void WindowVisibility::ExpectToBeShown() {
  if (stage_ == Stage::kNotShown)
    SetStage(Stage::kOpening);
  Refresh();
}

void WindowVisibility::Refresh() {
  if (IsDeferringVisibilityUpdates(window_))
    return;
  ReadWindow();
  UpdateCovers(nil);
  PageVisibility::UpdatePages();
}

void WindowVisibility::OnWindowChanged() {
  if (IsDeferringVisibilityUpdates(window_))
    return;
  ReadWindow();
  UpdateCovers(window_);
  PageVisibility::UpdatePages();
}

void WindowVisibility::ReadWindow() {
  if (window_.isMiniaturized || !window_.isVisible) {
    fullscreen_change_ = false;
    if (window_.isMiniaturized || stage_ != Stage::kOpening)
      SetStage(Stage::kNotShown);
    return;
  }
  if (stage_ == Stage::kFullscreenGrace && !CanWaitForFullscreen()) {
    fullscreen_change_ = false;
    SetStage(Stage::kShown);
    return;
  }
  if (stage_ == Stage::kNotShown || stage_ == Stage::kOpening)
    SetStage(Stage::kAppearing);
  if (ReportedVisible(window_) && !fullscreen_change_)
    SetStage(Stage::kShown);
}

void WindowVisibility::SetStage(Stage stage) {
  stage_ = stage;
  if (stage == Stage::kOpening || stage == Stage::kAppearing) {
    shown_limit_.Start(FROM_HERE, kWindowShownLimit, this,
                       &WindowVisibility::OnShownLimit);
  } else if (stage == Stage::kFullscreenGrace) {
    shown_limit_.Start(FROM_HERE, kFullscreenGrace, this,
                       &WindowVisibility::OnShownLimit);
  } else {
    shown_limit_.Stop();
  }
}

bool WindowVisibility::CanWaitForFullscreen() const {
  return fullscreen_change_ && window_.isVisible && !window_.isMiniaturized &&
         window_.isKeyWindow && window_.isOnActiveSpace;
}

void WindowVisibility::OnShownLimit() {
  if (stage_ == Stage::kAppearing) {
    if (fullscreen_change_ || !ReportedVisible(window_)) {
      os_log(OS_LOG_DEFAULT,
             "Shaar visibility deadline window=%{public}ld changing=%{public}d "
             "key=%{public}d active_space=%{public}d visible=%{public}d",
             window_.windowNumber, fullscreen_change_, window_.isKeyWindow,
             window_.isOnActiveSpace, ReportedVisible(window_));
    }
    if (CanWaitForFullscreen()) {
      SetStage(Stage::kFullscreenGrace);
      return;
    }
  }
  // From here on the window counts as macOS reports it.
  fullscreen_change_ = false;
  SetStage(stage_ == Stage::kOpening ? Stage::kNotShown : Stage::kShown);
  Refresh();
}

// static
void WindowVisibility::UpdateCovers(NSWindow* changed) {
  // Occlusion notifications also reach the windows behind the resizing one.
  // Defer the whole scan until the last live resize ends.
  for (const auto& [_, window] : Windows()) {
    if (window->window_.inLiveResize)
      return;
  }
  for (const auto& [_, window] : Windows())
    window->UpdateCover(changed);
}

void WindowVisibility::UpdateCover(NSWindow* changed) {
  NSWindow* cover = FindCover();
  if (!cover || changed == cover || changed == window_) {
    cover_limit_.Stop();
    covered_ = false;
  }
  if (cover && !covered_ && !cover_limit_.IsRunning()) {
    cover_limit_.Start(FROM_HERE, kCoverLimit, this,
                       &WindowVisibility::OnCoverLimit);
  }
}

void WindowVisibility::OnCoverLimit() {
  covered_ = FindCover() != nil;
  PageVisibility::UpdatePages();
}

NSWindow* WindowVisibility::FindCover() const {
  if (stage_ != Stage::kShown)
    return nil;
  NSArray<NSWindow*>* front_to_back = NSApp.orderedWindows;
  std::vector<WindowFacts> facts;
  for (NSWindow* window in front_to_back) {
    facts.push_back(ReadWindowFacts(window));
    if (WindowVisibility* host = For(window)) {
      facts.back().hosts_pages = true;
      facts.back().in_fullscreen_change = host->fullscreen_change_;
    }
    if (window == window_) {
      const auto cover = FindCoveringWindow(facts, facts.size() - 1);
      return cover ? front_to_back[*cover] : nil;
    }
  }
  return nil;
}

void WindowVisibility::FullscreenChangeStarted() {
  if (fullscreen_change_)
    return;
  fullscreen_change_ = true;
  SetStage(Stage::kAppearing);
  Refresh();
}

void WindowVisibility::FullscreenChangeEnded() {
  fullscreen_change_ = false;
  // macOS can report the window covered once more before it shows the window in
  // its new place.
  SetStage(Stage::kAppearing);
  Refresh();
}

void WindowVisibility::AppUnhidden() {
  if (stage_ == Stage::kShown)
    SetStage(Stage::kAppearing);
  Refresh();
}

void WindowVisibility::DisplaysAsleep(bool asleep) {
  displays_asleep_ = asleep;
  Refresh();
}

WEB_CONTENTS_USER_DATA_KEY_IMPL(PageVisibility);

PageVisibility::PageVisibility(content::WebContents* contents)
    : content::WebContentsUserData<PageVisibility>(*contents) {
  Pages().insert(this);
}

PageVisibility::~PageVisibility() {
  Pages().erase(this);
}

// static
PageVisibility& PageVisibility::Own(content::WebContents* contents) {
  if (PageVisibility* page = FromWebContents(contents))
    return *page;
  CreateForWebContents(contents);
  PageVisibility* page = FromWebContents(contents);
  content::SetPagePlaceChangedCallback(
      contents, base::BindRepeating(&PageVisibility::PlaceChanged,
                                    page->weak_factory_.GetWeakPtr()));
  return *page;
}

// static
PageVisibility* PageVisibility::Get(content::WebContents* contents) {
  if (!contents || contents->IsBeingDestroyed())
    return nullptr;
  return FromWebContents(contents);
}

// static
void PageVisibility::GiveBack(content::WebContents* contents) {
  if (!Get(contents))
    return;
  contents->RemoveUserData(UserDataKey());
  content::SetPagePlaceChangedCallback(contents, {});
}

void PageVisibility::Select(WindowVisibility* window) {
  selected_ = true;
  SetWindow(window);
  PlaceChanged();
}

void PageVisibility::Dismiss() {
  selected_ = false;
  place_lost_.Stop();
  SetWindow(nullptr);
  Update();
}

void PageVisibility::PlaceChanged() {
  // A key-window notification can arrive after the native view has gone
  // but before WebContents releases its user data.
  if (GetWebContents().IsBeingDestroyed())
    return;
  if (WindowVisibility::For(view().window)) {
    SettlePlace();
    return;
  }
  const bool shown = window_ || GetWebContents().GetVisibility() !=
                                    content::Visibility::HIDDEN;
  if (shown && !AwaitsWindow() && !place_lost_.IsRunning()) {
    place_lost_.Start(FROM_HERE, kPlaceLostLimit, this,
                      &PageVisibility::SettlePlace);
  }
  Update();
}

void PageVisibility::SettlePlace() {
  if (GetWebContents().IsBeingDestroyed())
    return;
  place_lost_.Stop();
  WindowVisibility* window = WindowWithView();
  if (window || !AwaitsWindow())
    SetWindow(window);
  Update();
}

bool PageVisibility::AwaitsWindow() const {
  // The app attaches the page of a popup while it opens the window.
  return selected_ && window_ && window_->IsOpening();
}

void PageVisibility::SetWindow(WindowVisibility* window) {
  window_ = window ? window->weak_factory_.GetWeakPtr() : nullptr;
}

base::ScopedClosureRunner PageVisibility::Hold() {
  ++holds_;
  auto release = base::BindOnce(&PageVisibility::ReleaseHold,
                                weak_factory_.GetWeakPtr());
  Update();
  return base::ScopedClosureRunner(std::move(release));
}

void PageVisibility::ReleaseHold() {
  --holds_;
  Update();
}

void PageVisibility::Update() {
  if (GetWebContents().IsBeingDestroyed())
    return;
  // A page without a window that waits for a place keeps its visibility.
  if (!holds_ && !window_ && place_lost_.IsRunning())
    return;
  // Observers may destroy the page or change its visibility again.
  base::WeakPtr<PageVisibility> weak = weak_factory_.GetWeakPtr();
  content::WebContents& contents = GetWebContents();
  contents.UpdateWebContentsVisibility(Decide());
  // Chromium does not hide a page that was never visible, because its window is
  // usually about to be shown. Shaar has already taken that into account.
  if (weak && Decide() == content::Visibility::HIDDEN &&
      contents.GetVisibility() != content::Visibility::HIDDEN) {
    contents.WasHidden();
  }
}

content::Visibility PageVisibility::Decide() {
  if (holds_)
    return content::Visibility::VISIBLE;
  if (!window_)
    return content::Visibility::HIDDEN;
  const content::Visibility visibility = window_->Decide();
  // The store commits its installable button state in requestAnimationFrame.
  // Keep the selected store document rendering in a hidden host so the queued
  // update can run without ordering the native window on screen.
  if (visibility == content::Visibility::HIDDEN && selected_ &&
      window_->IsOrderedOut() &&
      IsChromeWebStoreOrigin(GetWebContents().GetLastCommittedURL())) {
    return content::Visibility::VISIBLE;
  }
  return visibility;
}

NSView* PageVisibility::view() {
  if (GetWebContents().IsBeingDestroyed())
    return nil;
  return GetWebContents().GetNativeView().GetNativeNSView();
}

WindowVisibility* PageVisibility::WindowWithView() {
  return view().isHiddenOrHasHiddenAncestor
             ? nullptr
             : WindowVisibility::For(view().window);
}

// static
std::vector<base::WeakPtr<PageVisibility>> PageVisibility::PagesInWindows() {
  std::vector<base::WeakPtr<PageVisibility>> pages;
  for (PageVisibility* page : Pages()) {
    if (page->window_ && !page->GetWebContents().IsBeingDestroyed())
      pages.push_back(page->weak_factory_.GetWeakPtr());
  }
  return pages;
}

// static
void PageVisibility::UpdatePages() {
  for (const auto& page : PagesInWindows()) {
    if (page && page->window_)
      page->PlaceChanged();
  }
}

// static
void PageVisibility::ForgetWindow(WindowVisibility* window) {
  for (const auto& page : PagesInWindows()) {
    if (!page || page->window_.get() != window)
      continue;
    page->SetWindow(nullptr);
    page->SettlePlace();
  }
}

}  // namespace shaar::windows_tabs
