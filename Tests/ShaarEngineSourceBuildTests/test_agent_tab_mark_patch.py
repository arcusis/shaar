# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A tab can keep its pages away from local addresses, and agents can read the layout metrics (ABI 1.31)."""

import hashlib
import json
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

from test_agent_automation_patch import reconstruct_patched_layer

ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCHES = ENGINE / "patches"
MARK = PATCHES / "0205-shaar-tabs-without-local-network.patch"
METRICS = PATCHES / "0206-shaar-agent-layout-metrics.patch"
WORKERS = PATCHES / "0207-shaar-tabs-without-shared-workers.patch"
LAYER = ENGINE / "layer/chrome/browser/shaar"
RULE = LAYER / "local_network/shaar_local_network_rule.cc"
LIFECYCLE = LAYER / "windows_tabs/shaar_windows_tabs_lifecycle.cc"
SHAAR = "chrome/browser/shaar"
BRIDGE = ROOT / "Sources/ChromiumBridge"
FUNCTIONS = ("shaar_tab_set_local_network_refused", "shaar_tab_load_allowed_local_url")


def file_change(patch, path):
    """The part of `patch` that changes `path`."""
    return patch.split(f"diff --git a/{path} b/{path}\n", 1)[1].split("\ndiff --git ", 1)[0]


def added(change):
    return "\n".join(line[1:] for line in change.splitlines()
                     if line.startswith("+") and not line.startswith("+++"))


def body(source, signature):
    """The function whose definition starts with `signature`."""
    definition = re.search(re.escape(signature) + r"\([^;{]*\)(?: const)? \{\n(.*?)\n\}\n", source, re.S)
    if not definition:
        raise AssertionError(f"{signature} is not defined")
    return definition.group(1)


class AgentTabMarkTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temporary.cleanup)
        cls.tree = Path(temporary.name)
        reconstruct_patched_layer(cls.tree, last_patch=None)
        cls.header = (cls.tree / SHAAR / "public/shaar_engine.h").read_text()
        cls.devtools = (cls.tree / SHAAR / "devtools/shaar_devtools.cc").read_text()
        cls.mark = MARK.read_text()
        cls.workers = WORKERS.read_text()

    def test_the_patches_are_listed_in_order_with_their_digests(self):
        listed = json.loads((ENGINE / "source-build.json").read_text())["patches"]
        mark, metrics, workers = ({"file": str(patch.relative_to(ROOT)),
                          "sha256": hashlib.sha256(patch.read_bytes()).hexdigest()}
                         for patch in (MARK, METRICS, WORKERS))
        self.assertLess(listed.index(mark), listed.index(metrics))
        self.assertLess(listed.index(metrics), listed.index(workers))

    def test_the_interface_has_the_functions_since_1_31(self):
        minor = re.search(r"#define SHAAR_ENGINE_ABI_MINOR (\d+)u", self.header)
        self.assertGreaterEqual(int(minor[1]), 31)
        exports = (LAYER / "shaar_engine.exports").read_text().split()
        optional = json.loads((ENGINE / "abi-optional-symbols.json").read_text())["symbols"]
        for function in FUNCTIONS:
            self.assertEqual(self.header.count(f"SHAAR_EXPORT shaar_error_code {function}("), 1)
            self.assertIn(f"_{function}", exports)
            self.assertIn(function, optional)

    def test_the_refusal_is_decided_before_every_other_rule(self):
        checker = added(file_change(self.mark, "services/network/local_network_access_checker.cc"))
        self.assertIn("if (IsLocalNetworkRefused() &&", checker)
        change = file_change(self.mark, "services/network/local_network_access_checker.cc")
        refusal = change.index("+  if (IsLocalNetworkRefused() &&")
        same_origin = change.index("   if (is_potentially_trustworthy_same_origin_) {")
        self.assertLess(refusal, same_origin)

    def test_a_tab_without_the_mark_keeps_its_load_options(self):
        for path, guard in {
            "content/browser/renderer_host/local_network_access_util.cc": "if (!refusal) {\n    return;",
            "content/browser/download/download_manager_impl.cc":
                "if (client_security_state || factory_builder.RequiresFreshFactory())",
        }.items():
            self.assertIn(guard, added(file_change(self.mark, path)))
        rule = RULE.read_text()
        self.assertIn("if (!rule)\n    return nullptr;", body(rule, "RefusalFor"))
        self.assertIn("if (!IsRefused(contents))\n    return;", body(rule, "void ApplyToRendererPreferences"))
        # Without the mark the field is null, and every other place builds the state as before.
        self.assertIn("[MinVersion=1] LocalNetworkRefusal? local_network_refusal;", self.mark)

    def test_every_way_to_send_a_request_asks_the_rule(self):
        for path in (
            "content/browser/renderer_host/render_frame_host_impl.cc",
            "content/browser/renderer_host/navigation_request.cc",
            "content/browser/url_loader_factory_params_helper.cc",
            "content/browser/download/download_manager_impl.cc",
        ):
            with self.subTest(path=path):
                self.assertIn("ApplyLocalNetworkRefusal(", added(file_change(self.mark, path)))
        worker = added(file_change(self.mark, "content/browser/worker_host/dedicated_worker_host.cc"))
        self.assertIn("creator_client_security_state_->local_network_refusal.Clone()", worker)
        hints = added(file_change(self.mark, "chrome/browser/predictors/network_hints_handler_impl.cc"))
        self.assertEqual(hints.count("|| IsLocalNetworkRefused(render_frame_host))"), 2)

    def test_new_tabs_and_woken_tabs_carry_the_mark(self):
        for path in (
            "chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate.cc",
            "chrome/browser/ui/navigator/browser_navigator.cc",
        ):
            self.assertIn("shaar::local_network::Inherit(", added(file_change(self.mark, path)))
        retarget = body(LIFECYCLE.read_text(), "void RetargetDiscardedTab")
        self.assertIn("shaar::local_network::CarryOver(tab->web_contents(), new_contents);", retarget)

    def test_a_page_of_a_marked_tab_gets_no_window(self):
        navigator = added(file_change(self.mark, "chrome/browser/ui/navigator/browser_navigator.cc"))
        self.assertIn("if (refused_source && !shaar::local_network::KeepInItsWindow(params)) {\n    return nullptr;",
                      navigator)

    def test_a_popup_of_a_marked_tab_gets_no_window_either(self):
        """`window.open` does not come through the navigator."""
        adopt = body(LIFECYCLE.read_text(), "bool AdoptPageWebContents")
        rule = adopt.index("shaar::local_network::DispositionWithoutWindow(disposition,")
        self.assertIn("disposition = *without_window;", adopt)
        for use in ("ClassifyLocalFileLinkOpen(", "shaar::RequestAppWindow(", "DecidePageAdoptionAction("):
            self.assertLess(rule, adopt.index(use))

    def test_the_browser_itself_loads_nothing_for_a_marked_tab(self):
        """Such a load belongs to no tab, so the check of its address would not know the mark."""
        binders = added(file_change(self.mark, "chrome/browser/chrome_browser_interface_binders.cc"))
        self.assertIn("return !shaar::local_network::IsRefused(", binders)
        self.assertIn("  if (frame_host->IsNestedWithinFencedFrame() ||\n      !MayLetBrowserLoad(frame_host)) {", binders)
        for binder, call in {"BindPaymentRequest": "payments::CreatePaymentRequest(",
                             "BindWebInstallService": "web_app::WebInstallServiceImpl::CreateIfAllowed("}.items():
            with self.subTest(binder=binder):
                self.assertIn(f"if (MayLetBrowserLoad(frame_host)) {{\n    {call}", body(binders, f"void {binder}"))
                self.assertIn(f"&{binder});", binders)
        passkeys = file_change(self.mark, "content/browser/webauth/webauth_request_security_checker_impl.cc")
        self.assertIn("+  if (IsLocalNetworkRefused(\n", passkeys)

    def test_a_public_address_of_this_mac_is_judged_for_a_marked_tab_only(self):
        checker = added(file_change(self.mark, "services/network/local_network_access_checker.cc"))
        self.assertIn("if (address_space != mojom::IPAddressSpace::kPublic ||\n"
                      "      !IsLocalNetworkRefused()) {\n    return address_space;", checker)
        # Without the addresses nothing is let through.
        self.assertIn("!own_networks || own_networks->MayContain(endpoint.address());", checker)
        self.assertEqual(checker.count(" AddressSpaceThatCounts("), 2)
        own = added(self.mark.split("+++ b/services/network/own_networks.cc\n", 1)[1].split("\ndiff --git ", 1)[0])
        self.assertIn("return !addresses_ ||", body(own, "bool OwnNetworks::MayContain"))
        self.assertIn("addresses_.reset();\n  Read();", body(own, "void OwnNetworks::OnIPAddressChanged"))
        self.assertIn("base::ThreadPool::PostTaskAndReplyWithResult(", body(own, "void OwnNetworks::Read"))
        service = added(file_change(self.mark, "services/network/network_service.cc"))
        self.assertIn("own_networks_ = std::make_unique<OwnNetworks>();", service)
        self.assertIn('"own_networks.cc",', added(file_change(self.mark, "services/network/BUILD.gn")))

    def test_the_allowance_is_only_for_the_load_of_the_app(self):
        rule = RULE.read_text()
        started = rule.split("void DidStartNavigation(", 1)[1].split("void DidFinishNavigation(", 1)[0]
        self.assertIn("if (handle->IsRendererInitiated() || handle->IsHistory())\n      EndAllowance();", started)
        load = body(LIFECYCLE.read_text(), "shaar_tab_load_allowed_local_url")
        self.assertIn("if (started != SHAAR_OK)\n    shaar::local_network::EndAllowance(contents);", load)

    def test_the_mark_needs_no_switch_of_chromium(self):
        for path in ("services/network/websocket.cc", "services/network/web_transport.cc"):
            with self.subTest(path=path):
                change = file_change(self.mark, path)
                self.assertIn("+  if (!is_local_network_refused &&\n+      !base::FeatureList::IsEnabled(", change)

    def test_a_download_keeps_the_rule_from_its_start(self):
        """The frame may be gone when the question about several downloads is answered."""
        change = file_change(self.mark, "content/browser/download/download_manager_impl.cc")
        read = change.index("+      ReadLocalNetworkRefusal(rfh);")
        self.assertLess(read, change.index("   if (rfh && content_initiated) {"))
        self.assertEqual(change.count("+              storage_partition_config, std::move(client_security_state));"), 1)
        self.assertEqual(change.count("+      storage_partition_config, std::move(client_security_state),"), 1)

    def test_a_download_needs_the_frame_that_asked_for_it(self):
        """The tab may be closed, or still open with the frame gone. Both ways into a download note the frame."""
        change = added(file_change(self.mark, "content/browser/download/download_manager_impl.cc"))
        for read in ("client_security_state =\n      ReadLocalNetworkRefusal(rfh);",
                     "storage_partition, render_frame_host,\n          ReadLocalNetworkRefusal(render_frame_host)),"):
            self.assertIn(read, change)
        noted = body(change, "DownloadManagerImpl::ReadLocalNetworkRefusal")
        self.assertIn("if (client_security_state) {\n"
                      "    local_network_refused_frames_.insert(rfh->GetGlobalId());", noted)
        gone = change[change.index("if (local_network_refused_frames_.contains(frame_id) &&"):]
        self.assertTrue(gone.startswith(
            "if (local_network_refused_frames_.contains(frame_id) &&\n"
            "      !WebContentsImpl::FromRenderFrameHostID(frame_id)) {\n"
            "    std::move(callback).Run(std::move(info), nullptr, base::FilePath(),"))
        self.assertLess(gone.index("OnDownloadStarted(nullptr, std::move(on_started));"), gone.index("return;"))

    def test_a_download_is_judged_before_it_becomes_an_entry(self):
        change = file_change(self.mark, "content/browser/download/download_manager_impl.cc")
        self.assertLess(change.index("+    OnDownloadStarted(nullptr"),
                        change.index("   download::DownloadItemImpl* download = CreateActiveItem(id, *info);"))

    def test_a_marked_tab_uses_no_service_worker(self):
        """A worker belongs to a site. It could answer for a refused address, or use the site's Allow."""
        contents = added(file_change(self.workers, "content/browser/web_contents/web_contents_impl.cc"))
        # Chromium asks this when a load starts, and leaves the worker out.
        self.assertIn("return IsLocalNetworkRefused(this) ||\n         (privileged_params_ &&\n"
                      "          privileged_params_->disallow_service_worker_control);", contents)
        for path, meaning in {
            "content/browser/service_worker/service_worker_client.cc": "a worker takes over a page later",
            "content/browser/service_worker/service_worker_container_host.cc": "a page registers a worker",
        }.items():
            with self.subTest(meaning=meaning):
                self.assertIn("web_contents->DoesWebContentsDisallowServiceWorkerControl()",
                              added(file_change(self.workers, path)))
        download = added(file_change(self.workers, "content/browser/download/download_manager_impl.cc"))
        self.assertIn("!client_security_state &&", download)

    def test_a_worker_of_a_marked_tab_has_no_service_worker(self):
        """A dedicated worker finds the site's service worker by its own address, not through its page."""
        host = added(file_change(self.workers, "content/browser/worker_host/dedicated_worker_host.cc"))
        # The nearest frame, so workers that a worker starts are included.
        self.assertIn("if (IsLocalNetworkRefused(WebContents::FromRenderFrameHost(\n"
                      "          nearest_ancestor_render_frame_host))) {\n"
                      "    service_worker_handle_->DisallowServiceWorkerControl();", host)
        handle = file_change(self.workers, "content/browser/service_worker/service_worker_main_resource_handle.cc")
        self.assertIn("service_worker_client()->SetDisallowsServiceWorkerControl();", added(handle))
        container = added(file_change(self.workers, "content/browser/service_worker/service_worker_container_host.cc"))
        self.assertIn("if (service_worker_client().disallows_service_worker_control()) {\n    return false;", container)

    def test_a_marked_tab_connects_to_no_shared_worker(self):
        contents = added(file_change(self.workers, "content/browser/web_contents/web_contents_impl.cc"))
        self.assertIn("return IsLocalNetworkRefused(this) ||\n"
                      "         (privileged_params_ && privileged_params_->disallow_shared_workers);", contents)
        service = added(file_change(self.workers, "content/browser/worker_host/shared_worker_service_impl.cc"))
        self.assertIn("if (web_contents->DoesWebContentsDisallowSharedWorkers())", service)

    def test_other_tabs_keep_chromiums_own_answer_about_workers(self):
        """The answer is Chromium's own unless the tab has the mark, and only the mark is asked."""
        util = added(file_change(self.mark, "content/browser/renderer_host/local_network_access_util.cc"))
        self.assertIn("->GetLocalNetworkRefusal(web_contents, /*requester=*/std::nullopt)", util)
        base = added(file_change(self.mark, "content/public/browser/content_browser_client.cc"))
        self.assertIn("return nullptr;", base)

    def test_the_allowed_address_needs_the_mark(self):
        load = body(LIFECYCLE.read_text(), "shaar_tab_load_allowed_local_url")
        self.assertLess(load.index("return Result(SHAAR_CONFLICT, error);"), load.index("AllowHostOf("))

    def test_agents_read_the_layout_metrics_without_parameters(self):
        self.assertRegex(self.header, r"\bSHAAR_DEVTOOLS_PAGE_GET_LAYOUT_METRICS = 92\b")
        self.assertRegex(self.devtools,
                         r'\{SHAAR_DEVTOOLS_PAGE_GET_LAYOUT_METRICS, "Page.getLayoutMetrics",\s*false, false, true\}')
        self.assertRegex(self.devtools,
                         r"case SHAAR_DEVTOOLS_PAGE_GET_LAYOUT_METRICS:\s*return params\.empty\(\);")
        self.assertIn("id <= SHAAR_DEVTOOLS_PAGE_GET_LAYOUT_METRICS;", self.devtools)
        self.assertIn("constexpr int kMaxPagePosition = 10'000'000;", self.devtools)

    def test_the_bridge_knows_both_read_commands(self):
        devtools = (BRIDGE / "ChromiumDevTools.mm").read_text()
        self.assertIn('@"DOM.getNodeForLocation": @91', devtools)
        self.assertIn('@"Page.getLayoutMetrics": @92', devtools)

    def test_the_bridge_answers_no_with_an_older_engine(self):
        backend = (BRIDGE / "ChromiumShaarBackend.mm").read_text()
        required = backend.split("return library && abi_major", 1)[1].split(";", 1)[0]
        for symbol, method in {
            "tab_set_local_network_refused": "- (BOOL)setLocalNetworkRefused:",
            "tab_load_allowed_local_url": "- (BOOL)loadAllowedLocalURL:",
        }.items():
            with self.subTest(symbol=symbol):
                self.assertIn(f"decltype(&shaar_{symbol}) {symbol} = nullptr;", backend)
                self.assertIn(f"SHAAR_LOAD({symbol}, {symbol});", backend)
                self.assertNotIn(symbol, required)
                code = backend.split(method, 1)[1].split("\n}\n", 1)[0]
                self.assertRegex(code, rf"if \(!_symbols\.{symbol} \|\| !tab.*\) return NO;")
                # An agent's tab need not be the selected one.
                self.assertIn("[self tabHandleForID:tabID", code)


if __name__ == "__main__":
    unittest.main()
