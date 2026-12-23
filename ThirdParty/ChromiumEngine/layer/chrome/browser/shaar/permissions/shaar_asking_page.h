// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_PERMISSIONS_SHAAR_ASKING_PAGE_H_
#define CHROME_BROWSER_SHAAR_PERMISSIONS_SHAAR_ASKING_PAGE_H_

#include <memory>
#include <optional>
#include <string_view>

#include "base/functional/callback.h"
#include "base/memory/weak_ptr.h"
#include "base/values.h"
#include "chrome/browser/shaar/permissions/shaar_permission_prompt.h"
#include "chrome/browser/shaar/public/shaar_engine.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "content/public/browser/global_routing_id.h"
#include "content/public/browser/web_contents_observer.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace content {
class BrowserContext;
class RenderFrameHost;
class WebContents;
}  // namespace content

namespace shaar::permissions {

FrameSnapshot SnapshotFor(content::WebContents* contents,
                          content::RenderFrameHost* frame);

// Tells once, in a task of its own, that the asking document is gone: its frame
// was removed or crashed, or another document took its place. A page that waits
// in the back-forward cache is gone as well.
class FrameWatcher final : public content::WebContentsObserver {
 public:
  FrameWatcher(content::WebContents* contents,
               FrameSnapshot stored,
               base::OnceClosure left);
  ~FrameWatcher() override;

  // Ends it as if the document had gone.
  void End();
  bool ended() const { return !left_; }

  void DidFinishNavigation(content::NavigationHandle* handle) override;
  void RenderFrameDeleted(content::RenderFrameHost* frame) override;
  void PrimaryPageChanged(content::Page& page) override;

 private:
  const FrameSnapshot stored_;
  base::OnceClosure left_;
};

// The tabs that can ask and be shared. Tests bring their own.
class TabDirectory {
 public:
  virtual ~TabDirectory() = default;
  virtual std::optional<windows_tabs::PageTab> TabOf(
      content::WebContents* contents) = 0;
  virtual content::WebContents* PageOf(shaar_engine* engine,
                                       std::string_view tab_id) = 0;
  // Shows the tab behind a floating document window.
  virtual void ShowTabBehind(content::WebContents* contents) = 0;
  static TabDirectory& Get();
  static void SetForTesting(TabDirectory* directory);
};

// The page behind a question. It is bound to the document that asked, in its
// tab and its session, and not to the address or to the shown tab: a
// call changes its address while the question is open, and a person may look
// at another tab before they answer.
class AskingPage {
 public:
  // Null when nobody can be asked for this frame: it is not in a tab, it is no
  // web page, its tab carries the mark of an agent's tab, or its page waits for
  // a click. `left` runs once, in a task of its own, when the document goes or
  // its tab gets the mark.
  static std::unique_ptr<AskingPage> For(content::RenderFrameHost* frame,
                                         base::OnceClosure left);
  // Ends the open questions of a tab.
  static void EndAllOf(content::WebContents* contents);

  ~AskingPage();
  AskingPage(const AskingPage&) = delete;
  AskingPage& operator=(const AskingPage&) = delete;

  const windows_tabs::PageTab& tab() const { return tab_; }
  const url::Origin& origin() const { return origin_; }
  content::BrowserContext* browser_context() const;
  content::WebContents* contents() const { return contents_.get(); }

  bool IsAskedBy(shaar_engine* engine,
                 shaar_window* window,
                 shaar_tab* tab) const;
  // The same document still asks from the same tab.
  bool IsStillAsking() const;
  // Its tab is the one that its window shows, so a person can see the question.
  bool IsShown() const;

  // Sends a question about this page to the app, with the site that asks. The
  // app can answer inside this call, and that can delete this object.
  shaar_error_code Ask(std::string_view kind,
                       std::string_view id,
                       base::DictValue details) const;
  // After a no, or a question that ended by itself, the page may ask nothing
  // until the person clicks or types in it. That ends other waiting requests
  // too. A page cannot help itself with a new document.
  void WaitForClick() const;

  // Takes the question back, in a task of its own: the caller may be in the
  // middle of its end, and the app answers events at once.
  void TakeBack(std::string_view kind, std::string_view id) const;

 private:
  AskingPage(content::RenderFrameHost* frame,
             windows_tabs::PageTab tab,
             base::OnceClosure left);

  // A click in the floating window of a page can start a question of the page,
  // which is then shown in its tab.
  void ShowTabOfFloatingWindow() const;

  const windows_tabs::PageTab tab_;
  const base::WeakPtr<content::WebContents> contents_;
  const content::GlobalRenderFrameHostId frame_id_;
  const FrameSnapshot frame_;
  const url::Origin origin_;
  FrameWatcher watcher_;
  base::WeakPtrFactory<AskingPage> weak_factory_{this};
};

}  // namespace shaar::permissions

#endif  // CHROME_BROWSER_SHAAR_PERMISSIONS_SHAAR_ASKING_PAGE_H_
