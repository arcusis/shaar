// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/windows_tabs/shaar_page_view_host.h"

#include "chrome/browser/shaar/windows_tabs/shaar_page_visibility.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"

#include <algorithm>
#include <unordered_map>
#include "base/no_destructor.h"
#include "chrome/browser/devtools/devtools_contents_resizing_strategy.h"
#include "chrome/browser/devtools/devtools_window.h"

#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/web_contents.h"

@interface ShaarPageHostWindow : NSWindow
@property(nonatomic, readonly) BOOL wasShown;
// While YES, WindowVisibility defers Refresh() / OnWindowChanged() notifications
// (ResignKey, ResignMain, ChangeOcclusionState, postOrdered) during a closing
// orderOut so WindowServer removes the window before Chromium hides its page.
@property(nonatomic) BOOL shaarDeferVisibilityUpdates;
@end

@implementation ShaarPageHostWindow {
  BOOL _wasShown;
}

@synthesize shaarDeferVisibilityUpdates = _shaarDeferVisibilityUpdates;
- (BOOL)wasShown { return _wasShown; }
- (void)orderWindow:(NSWindowOrderingMode)place relativeTo:(NSInteger)otherWin {
  if (place != NSWindowOut) _wasShown = YES;
  [super orderWindow:place relativeTo:otherWin];
  [self postOrdered];
}
- (void)setAlphaValue:(CGFloat)alpha {
  [super setAlphaValue:alpha];
  [self postOrdered];
}
- (void)setOpaque:(BOOL)opaque {
  [super setOpaque:opaque];
  [self postOrdered];
}
- (void)setIgnoresMouseEvents:(BOOL)ignores {
  [super setIgnoresMouseEvents:ignores];
  [self postOrdered];
}
- (void)postOrdered {
  [NSNotificationCenter.defaultCenter
      postNotificationName:shaar::windows_tabs::kPageHostWindowOrderedNotification
                    object:self];
}
@end

namespace shaar::windows_tabs {

namespace {
std::unordered_map<void*, PageViewHost*>& SelectedOwners() {
  static base::NoDestructor<std::unordered_map<void*, PageViewHost*>> owners;
  return *owners;
}

void DismissPage(content::WebContents* contents) {
  if (PageVisibility* page = PageVisibility::Get(contents))
    page->Dismiss();
}
}  // namespace

bool HasHiddenNativeWindow(content::WebContents* contents) {
  if (!contents || contents->IsBeingDestroyed())
    return false;
  NSView* view = contents->GetNativeView().GetNativeNSView();
  return view.window && !view.window.isVisible;
}

void UpdateDockedDevTools(content::WebContents* inspected,
                          content::WebContents* frontend) {
  if (!inspected || inspected->IsBeingDestroyed())
    return;
  if (frontend && frontend->IsBeingDestroyed())
    frontend = nullptr;
  NSView* view = inspected->GetNativeView().GetNativeNSView();
  void* key = (__bridge void*)view;
  auto it = SelectedOwners().find(key);
  if (it != SelectedOwners().end()) {
    DevToolsContentsResizingStrategy strategy;
    if (frontend)
      DevToolsWindow::GetInTabWebContents(inspected, &strategy);
    it->second->SetDevToolsContents(frontend);
    it = SelectedOwners().find(key);
    if (it != SelectedOwners().end())
      it->second->SetDevToolsPageBounds(strategy.bounds());
  }
}

PageViewHost::PageViewHost(NSRect frame, NSWindow* window) {
  window_ = window ?: [[ShaarPageHostWindow alloc] initWithContentRect:frame
                                        styleMask:(NSWindowStyleMaskTitled |
                                                   NSWindowStyleMaskClosable |
                                                   NSWindowStyleMaskResizable |
                                                   NSWindowStyleMaskMiniaturizable)
                                          backing:NSBackingStoreBuffered
                                            defer:YES];
  view_ = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width,
                                                  frame.size.height)];
  window_.contentView = view_;
  window_.releasedWhenClosed = NO;
  window_.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
  [window_ orderOut:nil];
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
  view_.postsFrameChangedNotifications = YES;
  frame_observer_ = [center addObserverForName:NSViewFrameDidChangeNotification
      object:view_ queue:nil usingBlock:^(NSNotification*) {
        waiting_place_.reset();
        LayoutPages();
      }];
  visibility_.emplace(window_);
}

bool PageViewHost::NeverShown() const {
  return [window_ isKindOfClass:ShaarPageHostWindow.class] &&
         ![(ShaarPageHostWindow*)window_ wasShown] && !window_.isVisible;
}

PageViewHost::~PageViewHost() {
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
  [center removeObserver:frame_observer_];
  SetSelectedWebContents(nullptr);
  if (selected_view_)
    Detach(selected_view_);
  visibility_.reset();
  [window_ close];
}

std::optional<NSRect> PageViewHost::PlaceOf(NSView* tab_view) const {
  NSView* container = tab_view.window == window_ ? tab_view.superview : nil;
  if (container && container != view_ && !NSIsEmptyRect(container.bounds))
    return [view_ convertRect:container.bounds fromView:container];
  return selected_view_ == tab_view ? waiting_place_ : std::nullopt;
}

bool PageViewHost::Attach(NSView* tab_view) {
  if (!tab_view || tab_view == view_)
    return false;
  // Chromium's ViewsHostableDetach hides the NSView before giving up its
  // compositor. Shaar owns presentation now; clearing this per-view flag does
  // not order the NSWindow in or change hidden-window renderer visibility.
  tab_view.hidden = NO;
  if (selected_view_ == tab_view && tab_view.window == window_)
    return true;
  // Remember pane geometry in case Chromium takes the page back before the
  // next attachment. Keep a page already in a Swift pane in place.
  const std::optional<NSRect> place = PlaceOf(tab_view);
  void* identity = (__bridge void*)tab_view;
  auto prior = SelectedOwners().find(identity);
  if (prior != SelectedOwners().end() && prior->second != this)
    prior->second->ReleaseSelectedView();
  if (selected_view_ == tab_view)
    ReleaseSelectedView();
  else if (selected_view_)
    Detach(selected_view_);
  waiting_place_ = place;
  if (tab_view.window != window_ || !tab_view.superview) {
    [tab_view removeFromSuperview];
    tab_view.frame = place.value_or(view_.bounds);
    tab_view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [view_ addSubview:tab_view];
  }
  selected_view_ = tab_view;
  tab_view.postsFrameChangedNotifications = YES;
  page_frame_observer_ = [NSNotificationCenter.defaultCenter
      addObserverForName:NSViewFrameDidChangeNotification object:tab_view
      queue:nil usingBlock:^(NSNotification*) {
        if (devtools_view_)
          LayoutPages();
      }];
  LayoutPages();
  SelectedOwners()[identity] = this;
  return true;
}

bool PageViewHost::Detach(NSView* tab_view) {
  if (!tab_view || selected_view_ != tab_view)
    return false;
  base::WeakPtr<content::WebContents> contents = selected_contents_;
  ReleaseSelectedView();
  DismissPage(contents.get());
  return true;
}

void PageViewHost::ReleaseSelectedView() {
  [NSNotificationCenter.defaultCenter removeObserver:page_frame_observer_];
  page_frame_observer_ = nil;
  [selected_view_ removeFromSuperview];
  SelectedOwners().erase((__bridge void*)selected_view_);
  selected_view_ = nil;
  waiting_place_.reset();
  SelectContents(nullptr);
}

void PageViewHost::SetSelectedWebContents(content::WebContents* contents) {
  content::WebContents* previous = selected_contents_.get();
  if (previous != contents)
    DismissPage(previous);
  SelectContents(contents);
  if (contents)
    PageVisibility::Own(contents).Select(&*visibility_);
}

void PageViewHost::SelectContents(content::WebContents* contents) {
  selected_contents_ = contents ? contents->GetWeakPtr()
                                : base::WeakPtr<content::WebContents>();
  Observe(contents);
  DevToolsContentsResizingStrategy strategy;
  content::WebContents* frontend = contents
      ? DevToolsWindow::GetInTabWebContents(contents, &strategy) : nullptr;
  SetDevToolsContents(frontend);
  SetDevToolsPageBounds(strategy.bounds());
}

void PageViewHost::ExpectPopup(content::WebContents* contents) {
  visibility_->ExpectToBeShown();
  if (contents)
    SetSelectedWebContents(contents);
}

void PageViewHost::RefreshVisibility() {
  visibility_->Refresh();
}

void PageViewHost::DidFinishNavigation(
    content::NavigationHandle* navigation_handle) {
  if (navigation_handle->HasCommitted() && navigation_handle->IsInMainFrame())
    RefreshVisibility();
}

void PageViewHost::Resize(NSSize size) {
  if (size.width < 0 || size.height < 0)
    return;
  [view_ setFrameSize:size];
  LayoutPages();
}

void PageViewHost::SetDevToolsContents(content::WebContents* frontend) {
  if (frontend && frontend->IsBeingDestroyed())
    frontend = nullptr;
  base::WeakPtr<content::WebContents> previous = devtools_contents_;
  devtools_contents_ = frontend ? frontend->GetWeakPtr() : base::WeakPtr<content::WebContents>();
  if (frontend)
    PageVisibility::Own(frontend);
  SetDevToolsView(frontend ? frontend->GetNativeView().GetNativeNSView() : nil);
  // An undocked frontend belongs to Chromium's own window.
  if (previous && previous.get() != frontend)
    PageVisibility::GiveBack(previous.get());
}

void PageViewHost::SetDevToolsView(NSView* frontend) {
  if (devtools_view_ != frontend) {
    [devtools_view_ removeFromSuperview];
    devtools_view_ = frontend;
  }
  if (frontend) {
    frontend.hidden = NO;
    frontend.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  } else {
    devtools_page_bounds_ = gfx::Rect();
  }
  LayoutPages();
}

void PageViewHost::SetDevToolsPageBounds(const gfx::Rect& bounds) {
  devtools_page_bounds_ = devtools_view_ ? bounds : gfx::Rect();
  LayoutPages();
}

bool PageViewHost::GetDevToolsGeometry(shaar_devtools_geometry* out) const {
  if (!out || !selected_view_ || !devtools_view_ ||
      devtools_page_bounds_.IsEmpty())
    return false;
  NSView* container = selected_view_.superview;
  if (!container || devtools_view_.superview != container)
    return false;
  out->container_width = NSWidth(container.bounds);
  out->inspected_page_right = NSMaxX(selected_view_.frame);
  out->frontend_placeholder_right = devtools_page_bounds_.right();
  out->frontend_width = NSWidth(devtools_view_.frame);
  return true;
}

void PageViewHost::LayoutPages() {
  if (laying_out_pages_)
    return;
  laying_out_pages_ = true;
  // SwiftUI can borrow the page into its content container below the toolbar.
  // Dock beside that page, not over the outer window/sidebar. Its layout may
  // reset the borrowed page frame; the frame observer reapplies this split.
  NSView* container = selected_view_.superview ?: view_;
  if (devtools_view_ && devtools_view_.superview != container) {
    [devtools_view_ removeFromSuperview];
    [container addSubview:devtools_view_];
  }
  const NSRect bounds = container == view_
                            ? waiting_place_.value_or(view_.bounds)
                            : container.bounds;
  if (container != view_ && NSIsEmptyRect(bounds)) {
    laying_out_pages_ = false;
    return;
  }
  NSRect page_frame = bounds;
  if (devtools_view_) {
    // Chromium's DevTools frontend owns the splitter and paints a placeholder
    // for the inspected page. It must see the full container. Cropping the
    // frontend to a side strip leaves its placeholder as an empty dark gap.
    devtools_view_.frame = bounds;
    if (devtools_page_bounds_.IsEmpty()) {
      page_frame.size.width = bounds.size.width * 0.6;
    } else {
      const CGFloat width = NSWidth(bounds);
      const CGFloat height = NSHeight(bounds);
      const CGFloat left = std::clamp(
          static_cast<CGFloat>(devtools_page_bounds_.x()), 0.0, width);
      const CGFloat right = std::clamp(
          static_cast<CGFloat>(devtools_page_bounds_.right()), left, width);
      const CGFloat top = std::clamp(
          static_cast<CGFloat>(devtools_page_bounds_.y()), 0.0, height);
      const CGFloat bottom = std::clamp(
          static_cast<CGFloat>(devtools_page_bounds_.bottom()), top, height);
      page_frame = NSMakeRect(NSMinX(bounds) + left,
                              NSMinY(bounds) + height - bottom,
                              right - left, bottom - top);
    }
    // The inspected page covers the frontend placeholder and receives input.
    if (selected_view_) {
      NSUInteger page_index = [container.subviews indexOfObject:selected_view_];
      NSUInteger frontend_index =
          [container.subviews indexOfObject:devtools_view_];
      if (page_index != NSNotFound && frontend_index != NSNotFound &&
          page_index < frontend_index)
        [container addSubview:selected_view_ positioned:NSWindowAbove
                                            relativeTo:devtools_view_];
    }
  }
  if (selected_view_)
    selected_view_.frame = page_frame;
  laying_out_pages_ = false;
}

bool PageViewHost::Focus(NSView* tab_view) {
  NSWindow* target = tab_view.window;
  if (!tab_view || selected_view_ != tab_view || !target.isKeyWindow)
    return false;
  if (![target makeFirstResponder:tab_view])
    return false;
  if (content::WebContents* contents = selected_contents_.get())
    contents->Focus();
  return true;
}

}  // namespace shaar::windows_tabs
