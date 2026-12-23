// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_PERMISSIONS_SHAAR_ASKING_PAGE_TEST_SUPPORT_H_
#define CHROME_BROWSER_SHAAR_PERMISSIONS_SHAAR_ASKING_PAGE_TEST_SUPPORT_H_

#include <cstdint>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "base/functional/callback.h"
#include "base/json/json_reader.h"
#include "base/test/task_environment.h"
#include "base/values.h"
#include "chrome/browser/shaar/permissions/shaar_asking_page.h"
#include "chrome/browser/shaar/public/shaar_engine.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "chrome/test/base/testing_profile.h"
#include "content/public/browser/web_contents.h"
#include "content/public/test/mock_render_process_host.h"
#include "content/public/test/navigation_simulator.h"
#include "content/public/test/test_renderer_host.h"
#include "content/public/test/web_contents_tester.h"
#include "url/gurl.h"

namespace shaar::permissions {

// What a question says to the app.
struct SentEvent {
  std::string session_id;
  std::string tab_id;
  base::DictValue payload;

  std::string Text(std::string_view key) const {
    const std::string* text = payload.FindString(key);
    return text ? *text : std::string();
  }
};

// Pages in tabs that exist only for the test, and an app that writes down what
// it is asked. No window opens.
class AskingPageTest : public content::RenderViewHostTestHarness,
                       public TabDirectory {
 protected:
  static constexpr char kSite[] = "https://site.test/call";
  static constexpr char kAskingTab[] = "11111111-1111-4111-8111-111111111111";
  static constexpr char kOtherTab[] = "22222222-2222-4222-8222-222222222222";

  AskingPageTest()
      : content::RenderViewHostTestHarness(
            base::test::TaskEnvironment::TimeSource::MOCK_TIME) {}

  void SetUp() override {
    content::RenderViewHostTestHarness::SetUp();
    TabDirectory::SetForTesting(this);
    StartEngine(/*use_system_capture_picker=*/true);
    AddTab(web_contents(), kAskingTab);
    Load(kSite);
  }

  void TearDown() override {
    // Every question ends with its page.
    DeleteContents();
    task_environment()->RunUntilIdle();
    TabDirectory::SetForTesting(nullptr);
    tabs_.clear();
    answer_inside_.Reset();
    shaar_engine_release(engine_);
    engine_ = nullptr;
    content::RenderViewHostTestHarness::TearDown();
  }

  std::unique_ptr<content::BrowserContext> CreateBrowserContext() override {
    return std::make_unique<TestingProfile>();
  }

  // TabDirectory:
  std::optional<windows_tabs::PageTab> TabOf(
      content::WebContents* contents) override {
    const auto found = tabs_.find(contents);
    return found == tabs_.end() ? std::nullopt : std::optional(found->second);
  }
  content::WebContents* PageOf(shaar_engine* engine,
                               std::string_view tab_id) override {
    for (const auto& [contents, tab] : tabs_) {
      if (tab.engine == engine && tab.tab_id == tab_id)
        return contents;
    }
    return nullptr;
  }

  void ShowTabBehind(content::WebContents* contents) override {
    shown_.push_back(contents);
  }

  // The app answers each question inside the event, as it does with a saved
  // answer.
  void AnswerInside(base::RepeatingClosure answer) {
    answer_inside_ = std::move(answer);
  }
  const std::vector<content::WebContents*>& shown() const { return shown_; }

  void StartEngine(bool use_system_capture_picker) {
    static constexpr char kDataRoot[] = ".";
    shaar_engine_release(engine_);
    shaar_config config = {};
    config.size = sizeof(config);
    config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
    config.data_root = {kDataRoot, sizeof(kDataRoot) - 1};
    config.on_event = &AskingPageTest::WriteDown;
    config.event_context = this;
    config.use_system_capture_picker = use_system_capture_picker;
    shaar_error error = {.size = sizeof(shaar_error)};
    ASSERT_EQ(shaar_engine_create(&config, &engine_, &error), SHAAR_OK);
    for (auto& [contents, tab] : tabs_)
      tab.engine = engine_;
  }

  // A shown tab in a window of its own.
  windows_tabs::PageTab& AddTab(content::WebContents* contents,
                                std::string tab_id) {
    const uintptr_t number = tabs_.size() + 1;
    windows_tabs::PageTab& tab = tabs_[contents];
    tab.engine = engine_;
    tab.window = reinterpret_cast<shaar_window*>(number * 1024);
    tab.tab = reinterpret_cast<shaar_tab*>(number * 1024 + 512);
    tab.profile_id = "profile";
    tab.window_id = "window-" + tab_id;
    tab.tab_id = std::move(tab_id);
    tab.selected = true;
    return tab;
  }

  windows_tabs::PageTab& TabFor(content::WebContents* contents) {
    return tabs_.at(contents);
  }
  windows_tabs::PageTab& tab() { return TabFor(web_contents()); }

  void Load(const char* url) {
    content::NavigationSimulator::NavigateAndCommitFromBrowser(web_contents(),
                                                               GURL(url));
  }

  // The page loads another document, or itself again.
  void LoadFromPage(const char* url) {
    content::NavigationSimulator::NavigateAndCommitFromDocument(GURL(url),
                                                                main_rfh());
  }

  content::RenderFrameHost* AddFrame(const char* url) {
    content::RenderFrameHost* frame =
        content::RenderFrameHostTester::For(main_rfh())->AppendChild("frame");
    return content::NavigationSimulator::NavigateAndCommitFromDocument(
        GURL(url), frame);
  }

  // The person clicks in the page.
  void Click() {
    content::WebContentsTester::For(web_contents())
        ->TestDidReceiveMouseDownEvent();
  }

  // The address changes, and the document stays.
  void ChangeAddress(const char* url) {
    auto change = content::NavigationSimulator::CreateRendererInitiated(
        GURL(url), main_rfh());
    change->CommitSameDocument();
  }

  shaar_engine* engine() { return engine_; }
  const std::vector<SentEvent>& sent() const { return sent_; }
  std::string LastKind() const {
    return sent_.empty() ? std::string() : sent_.back().Text("kind");
  }
  std::string LastID() const {
    return sent_.empty() ? std::string() : sent_.back().Text("id");
  }

 private:
  static void WriteDown(void* context, const shaar_event* event) {
    const std::string_view json(event->payload_json.data,
                                event->payload_json.size);
    std::optional<base::DictValue> payload =
        base::JSONReader::ReadDict(json, base::JSON_PARSE_RFC);
    ASSERT_TRUE(payload);
    auto* test = static_cast<AskingPageTest*>(context);
    test->sent_.push_back(
        SentEvent{std::string(event->session_id.data ? event->session_id.data
                                                     : "",
                              event->session_id.size),
                  std::string(event->tab_id.data ? event->tab_id.data : "",
                              event->tab_id.size),
                  *std::move(payload)});
    if (test->answer_inside_ && test->LastKind().ends_with("Requested"))
      test->answer_inside_.Run();
  }

  shaar_engine* engine_ = nullptr;
  std::map<content::WebContents*, windows_tabs::PageTab> tabs_;
  std::vector<SentEvent> sent_;
  std::vector<content::WebContents*> shown_;
  base::RepeatingClosure answer_inside_;
};

}  // namespace shaar::permissions

#endif  // CHROME_BROWSER_SHAAR_PERMISSIONS_SHAAR_ASKING_PAGE_TEST_SUPPORT_H_
