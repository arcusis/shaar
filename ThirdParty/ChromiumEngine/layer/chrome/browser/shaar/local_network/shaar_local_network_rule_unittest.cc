// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/local_network/shaar_local_network_rule.h"

#include <memory>
#include <optional>
#include <vector>

#include "base/functional/bind.h"
#include "chrome/browser/media/webrtc/media_capture_devices_dispatcher.h"
#include "chrome/browser/media/webrtc/media_stream_capture_indicator.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/renderer_preferences_util.h"
#include "chrome/common/pref_names.h"
#include "chrome/test/base/testing_profile.h"
#include "components/prefs/pref_service.h"
#include "content/public/browser/media_stream_request.h"
#include "content/public/browser/web_contents.h"
#include "content/public/test/mock_render_process_host.h"
#include "content/public/test/navigation_simulator.h"
#include "content/public/test/test_renderer_host.h"
#include "content/public/test/test_utils.h"
#include "content/public/test/web_contents_tester.h"
#include "net/base/net_errors.h"
#include "services/network/local_network_access_checker.h"
#include "services/network/public/cpp/local_network_access_check_result.h"
#include "services/network/public/mojom/client_security_state.mojom.h"
#include "services/network/public/mojom/ip_address_space.mojom.h"
#include "services/network/public/mojom/url_loader_factory.mojom.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "third_party/blink/public/common/peerconnection/webrtc_ip_handling_policy.h"
#include "third_party/blink/public/common/renderer_preferences/renderer_preferences.h"
#include "third_party/blink/public/common/renderer_preferences/renderer_preferences_mojom_traits.h"
#include "third_party/blink/public/mojom/renderer_preferences.mojom.h"
#include "ui/base/window_open_disposition.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace shaar::local_network {
namespace {

using Result = network::LocalNetworkAccessCheckResult;
using Space = network::mojom::IPAddressSpace;

constexpr char kPublicPage[] = "https://site.test/";
constexpr char kLocalPage[] = "http://localhost:8123/app";

class LocalNetworkRuleTest : public content::RenderViewHostTestHarness {
 protected:
  std::unique_ptr<content::BrowserContext> CreateBrowserContext() override {
    return std::make_unique<TestingProfile>();
  }

  void Load(const char* url) {
    content::NavigationSimulator::NavigateAndCommitFromBrowser(web_contents(),
                                                               GURL(url));
  }

  // The allowed address of the main page, or nothing without the mark.
  std::optional<std::string> Allowed() {
    const auto refusal = RefusalFor(web_contents(), std::nullopt);
    return refusal ? std::optional(refusal->allowed_host_and_port)
                   : std::nullopt;
  }

  // The settings of the page as they are sent to its process.
  std::vector<uint8_t> SentPreferences() {
    return blink::mojom::RendererPreferences::Serialize(
        web_contents()->GetMutableRendererPrefs());
  }

  std::unique_ptr<content::WebContents> AnotherTab() {
    return content::WebContentsTester::CreateTestWebContents(browser_context(),
                                                             nullptr);
  }
};

TEST_F(LocalNetworkRuleTest, OrdinaryTabIsNotTouched) {
  Load(kPublicPage);
  EXPECT_FALSE(IsRefused(web_contents()));
  EXPECT_FALSE(RefusalFor(web_contents(), std::nullopt));
  EXPECT_FALSE(AllowHostOf(web_contents(), GURL(kLocalPage)));

  const std::vector<uint8_t> before = SentPreferences();
  ApplyToRendererPreferences(web_contents(),
                             web_contents()->GetMutableRendererPrefs());
  EXPECT_EQ(before, SentPreferences());

  std::unique_ptr<content::WebContents> opened = AnotherTab();
  Inherit(web_contents(), opened.get());
  CarryOver(web_contents(), opened.get());
  EXPECT_FALSE(IsRefused(opened.get()));
  EXPECT_FALSE(IsRefused(nullptr));
}

TEST_F(LocalNetworkRuleTest, MarkOutlivesPagesUntilItIsRemoved) {
  // An ordinary tab with a setting of its own, so that its return is seen.
  Profile::FromBrowserContext(browser_context())
      ->GetPrefs()
      ->SetString(prefs::kWebRTCIPHandlingPolicy,
                  blink::kWebRTCIPHandlingDefaultPublicInterfaceOnly);
  // Marked while the tab is still blank.
  ASSERT_TRUE(SetRefused(web_contents(), true));
  EXPECT_TRUE(SetRefused(web_contents(), true));
  Load(kPublicPage);
  Load("https://other.test/");
  EXPECT_EQ("", Allowed());
  EXPECT_EQ(blink::mojom::WebRtcIpHandlingPolicy::kDisableNonProxiedUdp,
            web_contents()->GetMutableRendererPrefs()->webrtc_ip_handling_policy);

  process()->SimulateCrash();
  EXPECT_EQ("", Allowed());
  Load(kPublicPage);
  EXPECT_EQ("", Allowed());

  ASSERT_TRUE(SetRefused(web_contents(), false));
  EXPECT_FALSE(IsRefused(web_contents()));
  EXPECT_EQ(blink::mojom::WebRtcIpHandlingPolicy::kDefaultPublicInterfaceOnly,
            web_contents()->GetMutableRendererPrefs()->webrtc_ip_handling_policy);
  Load(kPublicPage);
  EXPECT_FALSE(IsRefused(web_contents()));
}

TEST_F(LocalNetworkRuleTest, KeepsTheStrictRouteWhenTheSettingsChange) {
  Load(kPublicPage);
  ASSERT_TRUE(SetRefused(web_contents(), true));
  auto* prefs = Profile::FromBrowserContext(browser_context())->GetPrefs();
  for (const char* policy : {blink::kWebRTCIPHandlingDefault,
                             blink::kWebRTCIPHandlingDefaultPublicInterfaceOnly}) {
    prefs->SetString(prefs::kWebRTCIPHandlingPolicy, policy);
    // What Chromium does with every tab after a change of the settings.
    auto* sent = web_contents()->GetMutableRendererPrefs();
    renderer_preferences_util::UpdateFromSystemSettings(
        sent, Profile::FromBrowserContext(browser_context()));
    ApplyToRendererPreferences(web_contents(), sent);
    EXPECT_EQ(sent->webrtc_ip_handling_policy,
              blink::mojom::WebRtcIpHandlingPolicy::kDisableNonProxiedUdp);
  }
}

TEST_F(LocalNetworkRuleTest, MarkEndsWhatThePageRecords) {
  Load(kPublicPage);
  blink::mojom::StreamDevices devices;
  devices.video_device = blink::MediaStreamDevice(
      blink::mojom::MediaStreamType::DEVICE_VIDEO_CAPTURE, "camera", "Camera");
  std::unique_ptr<content::MediaStreamUI> stream =
      MediaCaptureDevicesDispatcher::GetInstance()
          ->GetMediaStreamCaptureIndicator()
          ->RegisterMediaStream(web_contents(), devices);
  int stopped = 0;
  stream->OnStarted(
      base::BindRepeating([](int* stopped) { ++*stopped; }, &stopped),
      content::MediaStreamUI::SourceCallback(), std::string(), {},
      content::MediaStreamUI::StateChangeCallback());
  EXPECT_EQ(stopped, 0);
  ASSERT_TRUE(SetRefused(web_contents(), true));
  EXPECT_EQ(stopped, 1);
}

TEST_F(LocalNetworkRuleTest, AllowanceEndsForGoodWithTheMainPage) {
  ASSERT_TRUE(SetRefused(web_contents(), true));
  Load(kPublicPage);
  ASSERT_TRUE(AllowHostOf(web_contents(), GURL(kLocalPage)));
  Load(kLocalPage);
  Load("http://localhost:8123/second");
  EXPECT_EQ("localhost:8123", Allowed());

  Load("http://localhost:8124/");
  EXPECT_EQ("", Allowed());
  Load(kLocalPage);
  EXPECT_EQ("", Allowed());
}

TEST_F(LocalNetworkRuleTest, AllowanceEndsWhenTheAddressDoesNotBecomeThePage) {
  ASSERT_TRUE(SetRefused(web_contents(), true));
  Load(kPublicPage);
  ASSERT_TRUE(AllowHostOf(web_contents(), GURL(kLocalPage)));
  auto navigation = content::NavigationSimulator::CreateBrowserInitiated(
      GURL(kLocalPage), web_contents());
  navigation->Start();
  navigation->Fail(net::ERR_ABORTED);
  EXPECT_EQ("", Allowed());
}

// The page that was there before is still open after each of these attempts.
TEST_F(LocalNetworkRuleTest, PageFromBeforeCannotUseTheAllowance) {
  ASSERT_TRUE(SetRefused(web_contents(), true));
  Load(kPublicPage);
  Load("https://other.test/");

  ASSERT_TRUE(AllowHostOf(web_contents(), GURL(kLocalPage)));
  content::NavigationSimulator::CreateRendererInitiated(
      GURL("http://localhost:8123/chosen-by-the-page"), main_rfh())
      ->Start();
  EXPECT_EQ("", Allowed());

  ASSERT_TRUE(AllowHostOf(web_contents(), GURL(kLocalPage)));
  content::NavigationSimulator::CreateHistoryNavigation(
      -1, web_contents(), /*is_renderer_initiated=*/true)
      ->Start();
  EXPECT_EQ("", Allowed());
}

TEST_F(LocalNetworkRuleTest, AllowedPageKeepsTheAllowanceForItsOwnLinks) {
  ASSERT_TRUE(SetRefused(web_contents(), true));
  ASSERT_TRUE(AllowHostOf(web_contents(), GURL(kLocalPage)));
  Load(kLocalPage);
  content::NavigationSimulator::NavigateAndCommitFromDocument(
      GURL("http://localhost:8123/second"), main_rfh());
  EXPECT_EQ("localhost:8123", Allowed());
}

TEST_F(LocalNetworkRuleTest, AllowanceIsTakenBackWhenTheLoadDoesNotStart) {
  ASSERT_TRUE(SetRefused(web_contents(), true));
  ASSERT_TRUE(AllowHostOf(web_contents(), GURL(kLocalPage)));
  EndAllowance(web_contents());
  EXPECT_EQ("", Allowed());
  EXPECT_TRUE(IsRefused(web_contents()));
}

TEST_F(LocalNetworkRuleTest, PageInsideAPageFollowsTheTab) {
  Load(kPublicPage);
  content::RenderFrameHost* const frame =
      content::RenderFrameHostTester::For(main_rfh())->AppendChild("inner");
  content::WebContents* const inner =
      content::CreateAndAttachInnerContents(frame);
  ASSERT_TRUE(inner);
  EXPECT_FALSE(IsRefused(inner));
  ASSERT_TRUE(SetRefused(web_contents(), true));
  EXPECT_TRUE(IsRefused(inner));
}

TEST_F(LocalNetworkRuleTest, OnlyWebAddressesCanBeAllowed) {
  ASSERT_TRUE(SetRefused(web_contents(), true));
  EXPECT_FALSE(AllowHostOf(web_contents(), GURL("about:blank")));
  EXPECT_FALSE(AllowHostOf(web_contents(), GURL("file:///etc/hosts")));
  EXPECT_FALSE(AllowHostOf(web_contents(), GURL()));
  EXPECT_EQ("", Allowed());
}

TEST_F(LocalNetworkRuleTest, FramesOfOtherSitesGetNoAllowance) {
  ASSERT_TRUE(SetRefused(web_contents(), true));
  ASSERT_TRUE(AllowHostOf(web_contents(), GURL(kLocalPage)));
  const auto allowed_for = [&](const url::Origin& requester) {
    return RefusalFor(web_contents(), requester)->allowed_host_and_port;
  };
  const url::Origin local = url::Origin::Create(GURL(kLocalPage));
  EXPECT_EQ("localhost:8123", allowed_for(local));
  EXPECT_EQ("localhost:8123", allowed_for(local.DeriveNewOpaqueOrigin()));
  EXPECT_EQ("", allowed_for(url::Origin::Create(GURL(kPublicPage))));
  EXPECT_EQ("", allowed_for(url::Origin()));
}

TEST_F(LocalNetworkRuleTest, NewTabsGetTheMarkButNotTheAllowance) {
  ASSERT_TRUE(SetRefused(web_contents(), true));
  ASSERT_TRUE(AllowHostOf(web_contents(), GURL(kLocalPage)));
  std::unique_ptr<content::WebContents> opened = AnotherTab();
  Inherit(web_contents(), opened.get());
  ASSERT_TRUE(IsRefused(opened.get()));
  EXPECT_EQ("", RefusalFor(opened.get(), std::nullopt)->allowed_host_and_port);

  // A sleeping tab is the same tab when it wakes up.
  std::unique_ptr<content::WebContents> woken = AnotherTab();
  CarryOver(web_contents(), woken.get());
  EXPECT_EQ("localhost:8123",
            RefusalFor(woken.get(), std::nullopt)->allowed_host_and_port);
}

TEST(LocalNetworkRuleWindowTest, WindowsBecomeTabs) {
  using Disposition = WindowOpenDisposition;
  // A tab in the background does not bring a new one to the front either.
  for (Disposition window :
       {Disposition::NEW_POPUP, Disposition::NEW_WINDOW,
        Disposition::SINGLETON_TAB, Disposition::NEW_FOREGROUND_TAB}) {
    EXPECT_EQ(Disposition::NEW_FOREGROUND_TAB,
              DispositionWithoutWindow(window, true));
    EXPECT_EQ(Disposition::NEW_BACKGROUND_TAB,
              DispositionWithoutWindow(window, false));
  }
  EXPECT_EQ(std::nullopt,
            DispositionWithoutWindow(Disposition::NEW_PICTURE_IN_PICTURE, true));
  for (Disposition other :
       {Disposition::CURRENT_TAB, Disposition::NEW_BACKGROUND_TAB}) {
    EXPECT_EQ(other, DispositionWithoutWindow(other, true));
    EXPECT_EQ(other, DispositionWithoutWindow(other, false));
  }
}

class RefusedRequestTest : public testing::Test {
 protected:
  static network::mojom::ClientSecurityStatePtr State(const char* allowed) {
    auto state = network::mojom::ClientSecurityState::New();
    state->is_web_secure_context = true;
    state->ip_address_space = Space::kLoopback;
    if (allowed) {
      state->local_network_refusal =
          network::mojom::LocalNetworkRefusal::New(allowed);
    }
    return state;
  }

  // `allowed` is null for an ordinary tab. The page asks for its own address,
  // which is the case that Chromium's rules let through.
  static Result Check(const char* allowed,
                      const char* url,
                      Space space,
                      const char* redirected_to = nullptr,
                      const char* then_to = nullptr) {
    const auto state = State(allowed);
    network::LocalNetworkAccessChecker checker(
        GURL(url), url::Origin::Create(GURL(url)), Space::kUnknown, state.get(),
        network::mojom::kURLLoadOptionNone);
    for (const char* next : {redirected_to, then_to}) {
      if (next)
        checker.ResetForRedirect(GURL(next));
    }
    return checker.CheckAddressSpace(space);
  }
};

TEST_F(RefusedRequestTest, LocalAddressesAreRefused) {
  for (Space space : {Space::kLocal, Space::kLoopback}) {
    EXPECT_EQ(Result::kBlockedByPolicyBlock,
              Check("", "http://localhost:8123/", space));
    // A public name can lead to a local address.
    EXPECT_EQ(Result::kBlockedByPolicyBlock,
              Check("", "https://site.test/", space));
    EXPECT_EQ(Result::kBlockedByPolicyBlock,
              Check("", "ws://127.0.0.1:8123/", space));
  }
  EXPECT_NE(Result::kBlockedByPolicyBlock,
            Check("", "https://site.test/", Space::kPublic));
}

TEST_F(RefusedRequestTest, OrdinaryTabKeepsChromiumsAnswer) {
  EXPECT_EQ(Result::kAllowedPotentiallyTrustworthySameOrigin,
            Check(nullptr, "http://localhost:8123/", Space::kLoopback));
  EXPECT_EQ(Result::kAllowedByPolicyAllow,
            Check(nullptr, "http://10.0.0.5/", Space::kLocal));
}

TEST_F(RefusedRequestTest, ExactlyOneHostAndPortStaysReachable) {
  constexpr char kAllowed[] = "localhost:8123";
  for (const char* url :
       {"http://localhost:8123/a", "https://localhost:8123/a",
        "ws://localhost:8123/a"}) {
    EXPECT_EQ(Result::kAllowedByPolicyAllow,
              Check(kAllowed, url, Space::kLoopback));
  }
  for (const char* url : {"http://localhost:8124/", "http://localhost/",
                          "http://127.0.0.1:8123/", "http://10.0.0.5:8123/"}) {
    EXPECT_EQ(Result::kBlockedByPolicyBlock,
              Check(kAllowed, url, Space::kLoopback));
  }
}

TEST_F(RefusedRequestTest, RedirectsCannotRegainTheAllowance) {
  constexpr char kAllowed[] = "localhost:8123";
  EXPECT_EQ(Result::kAllowedByPolicyAllow,
            Check(kAllowed, "http://localhost:8123/", Space::kLoopback,
                  "http://localhost:8123/next"));
  EXPECT_EQ(Result::kBlockedByPolicyBlock,
            Check(kAllowed, "https://site.test/", Space::kLoopback,
                  "http://localhost:8123/"));
  EXPECT_EQ(Result::kBlockedByPolicyBlock,
            Check(kAllowed, "http://localhost:8123/", Space::kLoopback,
                  "https://site.test/", "http://localhost:8123/"));
}

}  // namespace
}  // namespace shaar::local_network
