// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/devtools/shaar_devtools.h"
#include "chrome/browser/shaar/devtools/shaar_agent_bridge.h"
#include "chrome/browser/shaar/devtools/shaar_devtools_panel.h"
#include "chrome/browser/shaar/devtools/shaar_devtools_viewports.h"
#include "chrome/browser/devtools/devtools_settings.h"
#include "chrome/browser/shaar/extensions/shaar_extensions.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"

#include <stddef.h>
#include <stdint.h>
#include <limits.h>
#include <sys/stat.h>

#include <cstdio>
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <initializer_list>
#include <iterator>
#include <deque>
#include <map>
#include <set>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "base/auto_reset.h"
#include "base/base64.h"
#include "base/files/file_path.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/containers/span.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/path_service.h"
#include "base/strings/utf_string_conversions.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/task/sequenced_task_runner.h"
#include "base/memory/ref_counted.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "chrome/browser/devtools/devtools_window.h"
#include "chrome/browser/devtools/devtools_ui_bindings.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/lifecycle/shaar_lifecycle.h"
#include "chrome/browser/shaar/windows_tabs/shaar_page_view_binding.h"
#include "chrome/common/chrome_paths.h"
#include "chrome/common/pref_names.h"
#include "components/prefs/pref_service.h"
#include "base/values.h"
#include "content/browser/renderer_host/render_widget_host_impl.h"
#include "content/browser/renderer_host/render_widget_host_view_base.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/devtools_agent_host.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/render_widget_host.h"
#include "third_party/blink/public/common/input/web_mouse_event.h"
#include "third_party/blink/public/common/input/web_mouse_wheel_event.h"
#include "ui/base/ime/text_input_client.h"
#include "ui/gfx/range/range.h"
#include "ui/gfx/geometry/point_f.h"
#include "content/public/browser/visibility.h"
#include "content/public/common/isolated_world_ids.h"
#include "ui/gfx/codec/png_codec.h"
#include "ui/gfx/geometry/size.h"
#include "ui/gfx/image/image.h"
#include "ui/base/page_transition_types.h"
#include "net/http/http_util.h"
#include "url/gurl.h"

namespace shaar::devtools {
namespace {

constexpr size_t kMaxArgumentsBytes = 1024 * 1024;
// A live inspector page already exceeds 8MB. 64MB still rejects a runaway snapshot.
constexpr size_t kMaxHeapSnapshotBytes = 64 * 1024 * 1024;
constexpr int kInspector = 1;
constexpr int kDeveloper = 2;
constexpr int kPanel = 3;
constexpr int kAutomation = 4;
constexpr size_t kMaxAutomationInsertTextBytes = 65536;
constexpr size_t kMaxAutomationFileInputCount = 32;
constexpr size_t kMaxAutomationFilePathBytes = 4096;
constexpr size_t kMaxAutomationPendingRequests = 64;
constexpr size_t kMaxAutomationEphemeralClientsPerHost = 1;
constexpr base::TimeDelta kAutomationIdleLimit = base::Seconds(30);
constexpr base::TimeDelta kProbeCaptureTimeout = base::Seconds(12);
constexpr base::TimeDelta kProbeCaptureLeaseWait = base::Seconds(2);
constexpr base::TimeDelta kProbeCaptureLeaseRetry = base::Milliseconds(25);
// Chromium drops mouse down while first-paint commit deferral is set.
// That deferral lifts only when a main frame runs after 500ms.
// Positions count from the top of the page, and long pages are common.
constexpr int kMaxPagePosition = 10'000'000;
constexpr base::TimeDelta kProbeClickCommitDelay = base::Milliseconds(600);
constexpr base::TimeDelta kProbeClickLeaseHold = base::Milliseconds(50);
constexpr base::TimeDelta kStoreCalloutDismissDelay = base::Milliseconds(400);

bool AutomationWebContentsAllowed(content::WebContents* contents) {
  if (!contents)
    return false;
  content::BrowserContext* browser_context = contents->GetBrowserContext();
  if (!browser_context || browser_context->IsOffTheRecord())
    return false;
  if (contents->GetWebUI())
    return false;
  content::RenderFrameHost* frame = contents->GetPrimaryMainFrame();
  if (!frame || frame->IsErrorDocument() || frame->GetWebUI() ||
      !frame->IsRenderFrameLive())
    return false;
  if (auto* entry = contents->GetController().GetLastCommittedEntry();
      entry && entry->IsViewSourceMode())
    return false;
  return AutomationURLAllowed(contents->GetLastCommittedURL()) &&
         AutomationURLAllowed(contents->GetVisibleURL()) &&
         AutomationURLAllowed(frame->GetLastCommittedURL());
}

class RuntimeServices final : public DevToolsRuntimeServices {
public:
  bool ResolveTarget(shaar_engine *engine, shaar_scope scope,
                     shaar_window *window, shaar_tab *tab,
                     content::WebContents *contents,
                     DevToolsTargetIdentity *identity) override {
    auto &context = shaar::EngineContext();
    if (!engine || !window || !tab || !contents || !identity ||
        !context.browser_tabs ||
        context.browser_tabs->FindWebContents(engine, window, tab) != contents)
      return false;
    const std::string_view window_id =
        context.browser_tabs->WindowID(engine, window);
    const std::string_view tab_id =
        context.browser_tabs->TabID(engine, window, tab);
    if (window_id.empty() || tab_id.empty())
      return false;
    std::string_view profile_id;
    std::string_view session_id;
    Profile *target_profile = nullptr;
    if (scope.profile && !scope.private_session && context.profile_services) {
      target_profile =
          context.profile_services->ResolveProfile(engine, scope.profile);
      profile_id = context.profile_services->ProfileID(engine, scope.profile);
    } else if (scope.private_session && !scope.profile &&
               context.private_sessions) {
      Profile *parent = nullptr;
      context.private_sessions->Resolve(engine, scope.private_session, &parent,
                                        &target_profile, &profile_id,
                                        &session_id);
    }
    if (!target_profile || profile_id.empty() ||
        contents->GetBrowserContext() != target_profile)
      return false;
    *identity = {std::string(profile_id), std::string(session_id),
                 std::string(window_id), std::string(tab_id)};
    return true;
  }

  bool IsOperationAllowed(shaar_engine *engine, shaar_scope scope,
                          content::WebContents *contents,
                          shaar_operation operation, int capability) override {
    if (!engine || !contents ||
        ((scope.profile != nullptr) == (scope.private_session != nullptr)))
      return false;
    if (scope.private_session &&
        (operation == SHAAR_OP_DEVTOOLS_CONTROL_ENABLE ||
         operation == SHAAR_OP_DEVTOOLS_CONTROL_DISABLE))
      return false;
    if (operation == SHAAR_OP_DEVTOOLS_CALL && capability == kAutomation) {
      if (scope.private_session != nullptr)
        return false;
      return AutomationWebContentsAllowed(contents);
    }
    return operation != SHAAR_OP_DEVTOOLS_CALL || capability == kInspector ||
           capability == kDeveloper || capability == kPanel;
  }
};

RuntimeServices g_runtime_services;
constexpr char kFrontendStateEvent[] =
    "{\"schemaVersion\":1,\"kind\":\"frontendState\",\"open\":%s}";

struct CommandEntry {
  shaar_devtools_command command;
  const char* method;
  bool inspector;
  bool developer;
  bool automation = false;
};

constexpr CommandEntry kCommands[] = {
    {SHAAR_DEVTOOLS_RUNTIME_EVALUATE, "Runtime.evaluate", true, true},
    {SHAAR_DEVTOOLS_RUNTIME_RELEASE_OBJECT, "Runtime.releaseObject", true,
     true},
    {SHAAR_DEVTOOLS_RUNTIME_GET_PROPERTIES, "Runtime.getProperties", true,
     true},
    {SHAAR_DEVTOOLS_RUNTIME_RELEASE_OBJECT_GROUP, "Runtime.releaseObjectGroup",
     true, true},
    {SHAAR_DEVTOOLS_DOM_ENABLE, "DOM.enable", true, false, true},
    {SHAAR_DEVTOOLS_DOM_GET_DOCUMENT, "DOM.getDocument", true, false, true},
    {SHAAR_DEVTOOLS_DOM_REQUEST_NODE, "DOM.requestNode", true, false},
    {SHAAR_DEVTOOLS_DOM_GET_BOX_MODEL, "DOM.getBoxModel", true, false, true},
    {SHAAR_DEVTOOLS_CSS_ENABLE, "CSS.enable", true, true},
    {SHAAR_DEVTOOLS_CSS_GET_PLATFORM_FONTS_FOR_NODE,
     "CSS.getPlatformFontsForNode", true, false},
    {SHAAR_DEVTOOLS_CSS_GET_BACKGROUND_COLORS, "CSS.getBackgroundColors", true,
     false},
    {SHAAR_DEVTOOLS_CSS_GET_MATCHED_STYLES_FOR_NODE,
     "CSS.getMatchedStylesForNode", true, false},
    {SHAAR_DEVTOOLS_CSS_GET_COMPUTED_STYLE_FOR_NODE,
     "CSS.getComputedStyleForNode", true, false},
    {SHAAR_DEVTOOLS_CSS_GET_STYLESHEET_TEXT, "CSS.getStyleSheetText", true,
     false},
    {SHAAR_DEVTOOLS_PAGE_ENABLE, "Page.enable", true, true},
    {SHAAR_DEVTOOLS_PAGE_GET_RESOURCE_TREE, "Page.getResourceTree", true, true},
    {SHAAR_DEVTOOLS_PAGE_GET_RESOURCE_CONTENT, "Page.getResourceContent", true,
     false},
    {SHAAR_DEVTOOLS_PAGE_CAPTURE_SCREENSHOT, "Page.captureScreenshot", true,
     true, true},
    {SHAAR_DEVTOOLS_OVERLAY_ENABLE, "Overlay.enable", true, true},
    {SHAAR_DEVTOOLS_OVERLAY_DISABLE, "Overlay.disable", true, true},
    {SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_GRID_OVERLAYS,
     "Overlay.setShowGridOverlays", true, false},
    {SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_FLEX_OVERLAYS,
     "Overlay.setShowFlexOverlays", true, false},
    {SHAAR_DEVTOOLS_OVERLAY_GET_GRID_HIGHLIGHT_OBJECTS_FOR_TEST,
     "Overlay.getGridHighlightObjectsForTest", true, false},
    {SHAAR_DEVTOOLS_DOM_DESCRIBE_NODE, "DOM.describeNode", true, false, true},
    {SHAAR_DEVTOOLS_ACCESSIBILITY_GET_PARTIAL_AX_TREE,
     "Accessibility.getPartialAXTree", true, false, true},
    {SHAAR_DEVTOOLS_EMULATION_SET_DEVICE_METRICS_OVERRIDE,
     "Emulation.setDeviceMetricsOverride", false, true},
    {SHAAR_DEVTOOLS_EMULATION_CLEAR_DEVICE_METRICS_OVERRIDE,
     "Emulation.clearDeviceMetricsOverride", false, true},
    {SHAAR_DEVTOOLS_NETWORK_ENABLE, "Network.enable", false, true},
    {SHAAR_DEVTOOLS_NETWORK_EMULATE_NETWORK_CONDITIONS,
     "Network.emulateNetworkConditions", false, true},
    {SHAAR_DEVTOOLS_EMULATION_SET_CPU_THROTTLING_RATE,
     "Emulation.setCPUThrottlingRate", false, true},
    {SHAAR_DEVTOOLS_EMULATION_SET_GEOLOCATION_OVERRIDE,
     "Emulation.setGeolocationOverride", false, true},
    {SHAAR_DEVTOOLS_EMULATION_CLEAR_GEOLOCATION_OVERRIDE,
     "Emulation.clearGeolocationOverride", false, true},
    {SHAAR_DEVTOOLS_EMULATION_SET_TIMEZONE_OVERRIDE,
     "Emulation.setTimezoneOverride", false, true},
    {SHAAR_DEVTOOLS_EMULATION_SET_LOCALE_OVERRIDE,
     "Emulation.setLocaleOverride", false, true},
    {SHAAR_DEVTOOLS_EMULATION_SET_USER_AGENT_OVERRIDE,
     "Emulation.setUserAgentOverride", false, true},
    {SHAAR_DEVTOOLS_EMULATION_SET_EMULATED_MEDIA, "Emulation.setEmulatedMedia",
     false, true},
    {SHAAR_DEVTOOLS_PERFORMANCE_ENABLE, "Performance.enable", false, true},
    {SHAAR_DEVTOOLS_PERFORMANCE_GET_METRICS, "Performance.getMetrics", false,
     true},
    {SHAAR_DEVTOOLS_PAGE_ADD_SCRIPT_TO_EVALUATE_ON_NEW_DOCUMENT,
     "Page.addScriptToEvaluateOnNewDocument", false, true},
    {SHAAR_DEVTOOLS_PAGE_REMOVE_SCRIPT_TO_EVALUATE_ON_NEW_DOCUMENT,
     "Page.removeScriptToEvaluateOnNewDocument", false, true},
    {SHAAR_DEVTOOLS_NETWORK_GET_COOKIES, "Network.getCookies", false, true},
    {SHAAR_DEVTOOLS_NETWORK_SET_COOKIE, "Network.setCookie", false, true},
    {SHAAR_DEVTOOLS_NETWORK_DELETE_COOKIES, "Network.deleteCookies", false,
     true},
    {SHAAR_DEVTOOLS_EMULATION_SET_SAFE_AREA_INSETS_OVERRIDE,
     "Emulation.setSafeAreaInsetsOverride", false, true},
    {SHAAR_DEVTOOLS_PAGE_HANDLE_JAVASCRIPT_DIALOG,
     "Page.handleJavaScriptDialog", false, true},
    {SHAAR_DEVTOOLS_PAGE_DISABLE, "Page.disable", true, true},
    {SHAAR_DEVTOOLS_CSS_FORCE_PSEUDO_STATE, "CSS.forcePseudoState", true,
     false},
    {SHAAR_DEVTOOLS_EMULATION_SET_TOUCH_EMULATION_ENABLED,
     "Emulation.setTouchEmulationEnabled", false, true},
    {SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_PAINT_RECTS, "Overlay.setShowPaintRects",
     false, true},
    {SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_LAYOUT_SHIFT_REGIONS,
     "Overlay.setShowLayoutShiftRegions", false, true},
    {SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_FPS_COUNTER, "Overlay.setShowFPSCounter",
     false, true},
    {SHAAR_DEVTOOLS_NETWORK_SET_CACHE_DISABLED, "Network.setCacheDisabled",
     false, true},
    {SHAAR_DEVTOOLS_EMULATION_SET_IDLE_OVERRIDE, "Emulation.setIdleOverride",
     false, true},
    {SHAAR_DEVTOOLS_EMULATION_CLEAR_IDLE_OVERRIDE,
     "Emulation.clearIdleOverride", false, true},
    {SHAAR_DEVTOOLS_PROFILER_START_PRECISE_COVERAGE,
     "Profiler.startPreciseCoverage", false, true},
    {SHAAR_DEVTOOLS_PROFILER_TAKE_PRECISE_COVERAGE,
     "Profiler.takePreciseCoverage", false, true},
    {SHAAR_DEVTOOLS_PROFILER_STOP_PRECISE_COVERAGE,
     "Profiler.stopPreciseCoverage", false, true},
    {SHAAR_DEVTOOLS_CSS_START_RULE_USAGE_TRACKING,
     "CSS.startRuleUsageTracking", true, true},
    {SHAAR_DEVTOOLS_CSS_STOP_RULE_USAGE_TRACKING, "CSS.stopRuleUsageTracking",
     true, true},
    {SHAAR_DEVTOOLS_HEAP_PROFILER_TAKE_HEAP_SNAPSHOT,
     "HeapProfiler.takeHeapSnapshot", false, true},
    {SHAAR_DEVTOOLS_HEAP_PROFILER_START_TRACKING_HEAP_OBJECTS,
     "HeapProfiler.startTrackingHeapObjects", false, true},
    {SHAAR_DEVTOOLS_HEAP_PROFILER_STOP_TRACKING_HEAP_OBJECTS,
     "HeapProfiler.stopTrackingHeapObjects", false, true},
    {SHAAR_DEVTOOLS_DOM_DEBUGGER_GET_EVENT_LISTENERS,
     "DOMDebugger.getEventListeners", true, false},
    {SHAAR_DEVTOOLS_PROFILER_ENABLE, "Profiler.enable", false, true},
    {SHAAR_DEVTOOLS_DOM_REQUEST_CHILD_NODES, "DOM.requestChildNodes", true, false},
    {SHAAR_DEVTOOLS_DOM_SET_ATTRIBUTE_VALUE, "DOM.setAttributeValue", true, false},
    {SHAAR_DEVTOOLS_DOM_REMOVE_ATTRIBUTE, "DOM.removeAttribute", true, false},
    {SHAAR_DEVTOOLS_DOM_SET_NODE_VALUE, "DOM.setNodeValue", true, false},
    {SHAAR_DEVTOOLS_DOM_REMOVE_NODE, "DOM.removeNode", true, false},
    {SHAAR_DEVTOOLS_DOM_SET_OUTER_HTML, "DOM.setOuterHTML", true, false},
    {SHAAR_DEVTOOLS_DOM_MOVE_TO, "DOM.moveTo", true, false},
    {SHAAR_DEVTOOLS_DOM_MARK_UNDOABLE_STATE, "DOM.markUndoableState", true, false},
    {SHAAR_DEVTOOLS_DOM_UNDO, "DOM.undo", true, false},
    {SHAAR_DEVTOOLS_DOM_PERFORM_SEARCH, "DOM.performSearch", true, false},
    {SHAAR_DEVTOOLS_DOM_GET_SEARCH_RESULTS, "DOM.getSearchResults", true, false},
    {SHAAR_DEVTOOLS_DOM_DISCARD_SEARCH_RESULTS, "DOM.discardSearchResults", true, false},
    {SHAAR_DEVTOOLS_OVERLAY_HIGHLIGHT_NODE, "Overlay.highlightNode", true, false},
    {SHAAR_DEVTOOLS_OVERLAY_HIDE_HIGHLIGHT, "Overlay.hideHighlight", true, false},
    {SHAAR_DEVTOOLS_DOM_RESOLVE_NODE, "DOM.resolveNode", true, false, true},
    {SHAAR_DEVTOOLS_RUNTIME_CALL_FUNCTION_ON, "Runtime.callFunctionOn", true, false, true},
    {SHAAR_DEVTOOLS_DOM_GET_OUTER_HTML, "DOM.getOuterHTML", true, false},
    {SHAAR_DEVTOOLS_INPUT_DISPATCH_MOUSE_EVENT, "Input.dispatchMouseEvent",
     false, false, true},
    {SHAAR_DEVTOOLS_INPUT_DISPATCH_KEY_EVENT, "Input.dispatchKeyEvent",
     false, false, true},
    {SHAAR_DEVTOOLS_INPUT_INSERT_TEXT, "Input.insertText", false, false, true},
    {SHAAR_DEVTOOLS_DOM_SET_FILE_INPUT_FILES, "DOM.setFileInputFiles",
     false, false, true},
    {SHAAR_DEVTOOLS_ACCESSIBILITY_ENABLE, "Accessibility.enable",
     false, false, true},
    {SHAAR_DEVTOOLS_ACCESSIBILITY_GET_FULL_AX_TREE,
     "Accessibility.getFullAXTree", false, false, true},
    {SHAAR_DEVTOOLS_DOM_FOCUS, "DOM.focus", false, false, true},
    {SHAAR_DEVTOOLS_DOM_SCROLL_INTO_VIEW_IF_NEEDED,
     "DOM.scrollIntoViewIfNeeded", false, false, true},
    {SHAAR_DEVTOOLS_EMULATION_SET_FOCUS_EMULATION_ENABLED,
     "Emulation.setFocusEmulationEnabled", false, false, true},
    {SHAAR_DEVTOOLS_DOM_GET_NODE_FOR_LOCATION, "DOM.getNodeForLocation",
     false, false, true},
    {SHAAR_DEVTOOLS_PAGE_GET_LAYOUT_METRICS, "Page.getLayoutMetrics",
     false, false, true},
    {SHAAR_DEVTOOLS_FETCH_ENABLE, "Fetch.enable", false, true},
    {SHAAR_DEVTOOLS_FETCH_DISABLE, "Fetch.disable", false, true},
    {SHAAR_DEVTOOLS_FETCH_FULFILL_REQUEST, "Fetch.fulfillRequest", false, true},
    {SHAAR_DEVTOOLS_FETCH_FAIL_REQUEST, "Fetch.failRequest", false, true},
    {SHAAR_DEVTOOLS_FETCH_CONTINUE_REQUEST, "Fetch.continueRequest", false, true},
    {SHAAR_DEVTOOLS_PAGE_GET_ANNOTATED_PAGE_CONTENT,
     "Page.getAnnotatedPageContent", false, false, true},
};

struct ReplyContext {
  shaar_request_id request_id;
  shaar_reply_fn reply;
  void* context;
};

void DeliverReply(ReplyContext request, shaar_error_code code,
                  std::string payload, std::string message) {
  shaar_result result{};
  result.size = sizeof(result);
  result.request_id = request.request_id;
  result.error.size = sizeof(result.error);
  result.error.code = code;
  result.error.message = {message.data(), message.size()};
  result.payload_json = {payload.data(), payload.size()};
  if (request.reply)
    request.reply(request.context, &result);
}

void Reply(ReplyContext request, shaar_error_code code, std::string payload,
           std::string message = {}) {
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(&DeliverReply, request, code,
                                std::move(payload), std::move(message)));
}

class ProbeCaptureRequest final
    : public base::RefCountedThreadSafe<ProbeCaptureRequest> {
 public:
  explicit ProbeCaptureRequest(ReplyContext reply) : reply_(reply) {}

  void Start(content::WebContents* contents) {
    contents_ = contents->GetWeakPtr();
    auto* view = contents->GetRenderWidgetHostView();
    if (!view) {
      Finish({}, "renderer view is unavailable");
      return;
    }
    // Keep the native window ordered out while briefly making the page visible
    // to Chromium. A first shown transition is needed to produce a frame in a
    // window that has never been ordered in. The scoped lease restores the
    // original page visibility on success, failure, and timeout.
    capturer_ = StartHiddenProbeCapture(contents);
    if (!capturer_) {
      Finish({}, "renderer visibility probe already active");
      return;
    }
    // Visibility observers may replace the renderer view or close the tab.
    auto* live_contents = contents_.get();
    if (!live_contents) {
      Finish({}, "renderer tab closed during capture");
      return;
    }
    view = live_contents->GetRenderWidgetHostView();
    auto* widget = view ? content::RenderWidgetHostImpl::From(
                              view->GetRenderWidgetHost())
                        : nullptr;
    if (!widget) {
      Finish({}, "renderer widget is unavailable");
      return;
    }
    timer_.Start(FROM_HERE, kProbeCaptureTimeout,
                 base::BindOnce(&ProbeCaptureRequest::OnTimeout,
                                base::WrapRefCounted(this)));
    // Chromium's snapshot path forces a renderer redraw before copying from
    // the surface. CopyFromSurface issued immediately after the capture lease
    // can wait for a frame that has not yet been submitted.
    widget->GetSnapshotFromBrowser(
        base::BindOnce(
            [](scoped_refptr<ProbeCaptureRequest> request,
               const gfx::Image& image) {
              std::vector<unsigned char> png;
              if (!image.IsEmpty()) {
                auto encoded = gfx::PNGCodec::EncodeBGRASkBitmap(
                    image.AsBitmap(), /*discard_transparency=*/false);
                if (encoded)
                  png = std::move(*encoded);
              }
              request->OnCopy(std::move(png));
            },
            base::WrapRefCounted(this)),
        /*from_surface=*/true);
  }

 private:
  friend class base::RefCountedThreadSafe<ProbeCaptureRequest>;
  ~ProbeCaptureRequest() = default;

  void OnTimeout() { Finish({}, "renderer capture timed out"); }
  void OnCopy(std::vector<unsigned char> png) {
    Finish(std::move(png), "renderer returned no PNG capture");
  }
  void Finish(std::vector<unsigned char> png, const char* failure) {
    if (finished_)
      return;
    finished_ = true;
    timer_.Stop();
    capturer_.RunAndReset();
    if (png.empty()) {
      Reply(reply_, SHAAR_NOT_READY, {}, failure);
      return;
    }
    base::DictValue result;
    result.Set("data", base::Base64Encode(base::as_byte_span(png)));
    base::DictValue envelope;
    envelope.Set("schemaVersion", 1);
    envelope.Set("result", std::move(result));
    std::string payload;
    if (!base::JSONWriter::Write(base::Value(std::move(envelope)), &payload)) {
      Reply(reply_, SHAAR_CHROMIUM_ERROR, {}, "could not encode renderer capture");
      return;
    }
    Reply(reply_, SHAAR_OK, std::move(payload));
  }

  ReplyContext reply_;
  base::WeakPtr<content::WebContents> contents_;
  base::ScopedClosureRunner capturer_;
  base::OneShotTimer timer_;
  bool finished_ = false;
};

content::RenderWidgetHostImpl* ProbeWidget(content::WebContents* contents) {
  if (!contents)
    return nullptr;
  auto* view = contents->GetRenderWidgetHostView();
  if (!view || !view->GetRenderWidgetHost())
    return nullptr;
  auto* widget =
      content::RenderWidgetHostImpl::From(view->GetRenderWidgetHost());
  if (!widget || !widget->input_router())
    return nullptr;
  return widget;
}

bool ProbeClickInsideView(content::WebContents* contents, int x, int y) {
  if (!contents)
    return false;
  auto* view = contents->GetRenderWidgetHostView();
  if (!view)
    return false;
  const gfx::Size size = view->GetViewBounds().size();
  return x < size.width() && y < size.height();
}

void DispatchTrustedMove(content::RenderWidgetHost* widget, int x, int y) {
  const gfx::PointF point(x, y);
  const base::TimeTicks now = base::TimeTicks::Now();
  widget->ForwardMouseEvent(blink::WebMouseEvent(
      blink::WebInputEvent::Type::kMouseMove, point, point,
      blink::WebPointerProperties::Button::kNoButton, 0,
      blink::WebInputEvent::kNoModifiers, now));
}

void DispatchTrustedClick(content::RenderWidgetHost* widget,
                          int x,
                          int y,
                          bool context_menu = false) {
  const gfx::PointF point(x, y);
  const base::TimeTicks now = base::TimeTicks::Now();
  const auto button = context_menu
                          ? blink::WebPointerProperties::Button::kRight
                          : blink::WebPointerProperties::Button::kLeft;
  const auto modifier = context_menu ? blink::WebInputEvent::kRightButtonDown
                                     : blink::WebInputEvent::kLeftButtonDown;
  DispatchTrustedMove(widget, x, y);
  widget->ForwardMouseEvent(blink::WebMouseEvent(
      blink::WebInputEvent::Type::kMouseDown, point, point, button, 1, modifier,
      now));
  widget->ForwardMouseEvent(blink::WebMouseEvent(
      blink::WebInputEvent::Type::kMouseUp, point, point, button, 1,
      blink::WebInputEvent::kNoModifiers, now));
}

void DispatchTrustedScroll(content::RenderWidgetHost* widget, int x, int y) {
  const gfx::PointF point(x, y);
  blink::WebMouseWheelEvent event(blink::WebInputEvent::Type::kMouseWheel,
                                  blink::WebInputEvent::kNoModifiers,
                                  base::TimeTicks::Now());
  event.SetPositionInWidget(point);
  event.SetPositionInScreen(point);
  event.delta_y = -600;
  event.wheel_ticks_y = -5;
  event.phase = blink::WebMouseWheelEvent::kPhaseBegan;
  event.event_action = blink::WebMouseWheelEvent::EventAction::kScrollVertical;
  widget->ForwardWheelEvent(event);
  event.delta_y = 0;
  event.wheel_ticks_y = 0;
  event.phase = blink::WebMouseWheelEvent::kPhaseEnded;
  widget->ForwardWheelEvent(event);
}

// A never-shown page does not composite, so paint-holding commit deferral
// stays set and the renderer drops mouse down. Show the renderer without
// ordering its window, wait out the deadline, force one frame, then click.
class ProbeTrustedInput final
    : public base::RefCountedThreadSafe<ProbeTrustedInput> {
 public:
  ProbeTrustedInput(ReplyContext reply,
                    int x,
                    int y,
                    std::string element_id,
                    bool scroll = false,
                    std::string text = {})
      : reply_(reply), x_(x), y_(y), element_id_(std::move(element_id)),
        scroll_(scroll), text_(std::move(text)) {}

  void Start(content::WebContents* contents) {
    contents_ = contents->GetWeakPtr();
    timer_.Start(FROM_HERE, kProbeCaptureLeaseWait,
                 base::BindOnce(&ProbeTrustedInput::OnLeaseTimeout,
                                base::WrapRefCounted(this)));
    TryStartCapture();
  }

 private:
  friend class base::RefCountedThreadSafe<ProbeTrustedInput>;
  ~ProbeTrustedInput() = default;

  void TryStartCapture() {
    if (finished_)
      return;
    auto* contents = contents_.get();
    if (!contents) {
      Fail("target unavailable while waiting for capture lease");
      return;
    }
    capturer_ = StartHiddenProbeCapture(contents);
    if (!capturer_) {
      base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
          FROM_HERE,
          base::BindOnce(&ProbeTrustedInput::TryStartCapture,
                         base::WrapRefCounted(this)),
          kProbeCaptureLeaseRetry);
      return;
    }
    timer_.Stop();
    if (!Activate()) {
      Fail("target unavailable at start");
      return;
    }
    timer_.Start(FROM_HERE, kProbeCaptureTimeout,
                 base::BindOnce(&ProbeTrustedInput::OnTimeout,
                                base::WrapRefCounted(this)));
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE,
        base::BindOnce(&ProbeTrustedInput::ForceFrame,
                       base::WrapRefCounted(this)),
        kProbeClickCommitDelay);
  }

  content::RenderWidgetHostImpl* Activate() {
    auto* contents = contents_.get();
    auto* widget = ProbeWidget(contents);
    if (!widget || !ProbeClickInsideView(contents, x_, y_))
      return nullptr;
    widget->input_router()->MakeActive();
    return widget;
  }

  void ForceFrame() {
    if (finished_)
      return;
    auto* widget = Activate();
    if (!widget) {
      Fail("target unavailable before snapshot");
      return;
    }
    widget->GetSnapshotFromBrowser(
        base::BindOnce(&ProbeTrustedInput::OnFrame,
                       base::WrapRefCounted(this)),
        /*from_surface=*/true);
  }

  void OnFrame(const gfx::Image& image) {
    if (finished_)
      return;
    if (image.IsEmpty()) {
      Fail("forced snapshot was empty");
      return;
    }
    auto* contents = contents_.get();
    if (!contents) {
      Fail("tab disappeared after snapshot");
      return;
    }
    if (!Activate()) {
      Fail("target unavailable after snapshot");
      return;
    }
    if (element_id_.empty()) {
      Dispatch(x_, y_);
      return;
    }
    ResolveElementPoint();
  }

  void ResolveElementPoint() {
    if (finished_)
      return;
    auto* contents = contents_.get();
    if (!contents || !Activate()) {
      Fail("store element remained covered");
      return;
    }
    auto* frame = contents->GetPrimaryMainFrame();
    if (!frame) {
      Fail("main frame unavailable after snapshot");
      return;
    }
    const std::string script = element_id_ == "webstore-add-to-chrome"
        ? "(()=>{if(location.origin!=='https://chromewebstore.google.com')return null;"
          "const e=[...document.querySelectorAll('button')].find(b=>"
          "b.innerText.trim().toLowerCase()==='add to chrome'&&!b.disabled&&"
          "b.getAttribute('aria-disabled')!=='true');if(!e)return null;"
          "e.scrollIntoView({block:'center',inline:'center',behavior:'instant'});"
          "const r=e.getBoundingClientRect();if(!r.width||!r.height)return null;"
          "const x=Math.round(r.left+r.width/2),y=Math.round(r.top+r.height/2);"
          "const t=document.elementFromPoint(x,y);"
          "if(t?.tagName==='IFRAME'&&t.name==='callout'&&"
          "t.getAttribute('src')==='about:blank'){"
          "let s=document.getElementById('shaar-probe-store-callout');"
          "if(!s){s=document.createElement('style');"
          "s.id='shaar-probe-store-callout';"
          "s.textContent='iframe[name=\"callout\"],"
          "div:has(>iframe[name=\"callout\"]){pointer-events:none!important}';"
          "document.head.appendChild(s)}}"
          "return {x,y,covered:!e.contains(document.elementFromPoint(x,y)),"
          "viewportWidth:innerWidth,viewportHeight:innerHeight};})()"
        : "(()=>{const e=document.getElementById('" + element_id_ +
          "');if(!e)return null;" +
          (text_.empty()
               ? std::string()
               : "if(e.tagName!=='INPUT'||e.disabled||e.readOnly)return null;") +
          "const r=e.getBoundingClientRect();return "
          "{x:Math.round(r.left+r.width/2),y:Math.round(r.top+r.height/2)};})()";
    frame->ExecuteJavaScriptForTests(
        base::UTF8ToUTF16(script),
        base::BindOnce(&ProbeTrustedInput::OnElementPoint,
                       base::WrapRefCounted(this)),
        content::ISOLATED_WORLD_ID_GLOBAL);
  }

  void OnElementPoint(base::Value result) {
    if (finished_)
      return;
    const base::DictValue* point = result.GetIfDict();
    const std::optional<int> x = point ? point->FindInt("x") : std::nullopt;
    const std::optional<int> y = point ? point->FindInt("y") : std::nullopt;
    const std::optional<int> viewport_width =
        point ? point->FindInt("viewportWidth") : std::nullopt;
    const std::optional<int> viewport_height =
        point ? point->FindInt("viewportHeight") : std::nullopt;
    const bool covered = point && point->FindBool("covered").value_or(false);
    auto* contents = contents_.get();
    auto* view = contents ? contents->GetRenderWidgetHostView() : nullptr;
    int widget_x = x.value_or(-1);
    int widget_y = y.value_or(-1);
    const bool store_target = element_id_ == "webstore-add-to-chrome";
    if (store_target && covered) {
      if (!ShouldRetryCoveredWebStoreClick(store_target, covered,
                                          cover_retries_++)) {
        Fail("store element remained covered after retries");
        return;
      }
      auto* widget = Activate();
      if (!widget) {
        Fail("store target unavailable while clearing callout");
        return;
      }
      // The Store publisher callout can cover the button after the paint
      // wait. Its page script sets a 300 ms hide delay.
      DispatchTrustedMove(widget, 1, 1);
      base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
          FROM_HERE,
          base::BindOnce(&ProbeTrustedInput::ResolveElementPoint,
                         base::WrapRefCounted(this)),
          kStoreCalloutDismissDelay);
      return;
    }
    bool valid_point = false;
    if (view && x && y) {
      if (store_target && viewport_width && viewport_height) {
        valid_point = MapTrustedWebStorePoint(
            *x, *y, *viewport_width, *viewport_height,
            view->GetViewBounds().width(), view->GetViewBounds().height(),
            &widget_x, &widget_y);
      } else if (!store_target) {
        valid_point = *x >= 0 && *y >= 0 &&
                      *x < view->GetViewBounds().width() &&
                      *y < view->GetViewBounds().height();
      }
    }
    if (!valid_point) {
      Fail("element point unavailable or outside view");
      return;
    }
    if (!Activate()) {
      Fail("target unavailable at element point");
      return;
    }
    Dispatch(widget_x, widget_y);
  }

  void Dispatch(int x, int y) {
    auto* widget = Activate();
    if (!widget) {
      Fail("target unavailable before dispatch");
      return;
    }
    // Hidden verification windows never become key. Scope Chromium's test
    // focus to this view and click lease. Leave activation, permissions and
    // exclusive access checks intact for the real fullscreen request.
    if (!scroll_ && text_.empty() && element_id_ == "parity-action" &&
        std::getenv("SHAAR_FULLSCREEN_FRAMEWORK_SHA256") && contents_ &&
        contents_->GetLastCommittedURL().SchemeIs("http") &&
        contents_->GetLastCommittedURL().host() == "127.0.0.1" &&
        contents_->GetLastCommittedURL().path() == "/account/fullscreen" &&
        shaar::windows_tabs::HasHiddenNativeWindow(contents_.get())) {
      if (auto* view = widget->GetView()) {
        view->SetHasFocusForTesting(true);
        reset_focus_ = base::ScopedClosureRunner(base::BindOnce(
            &content::RenderWidgetHostViewBase::SetHasFocusForTesting,
            view->GetWeakPtr(), std::optional<bool>()));
      }
    }
    if (scroll_) {
      DispatchTrustedScroll(widget, x, y);
    } else {
      // The verification process intercepts NSMenu presentation. Only this
      // loopback fixture may send a context click, never a normal site.
      const char* probe = std::getenv("SHAAR_PAGE_MENU_PROBE");
      const bool context_menu =
          probe && std::strcmp(probe, "1") == 0 && text_.empty() &&
          element_id_ == "parity-action" && contents_ &&
          contents_->GetLastCommittedURL().SchemeIs("http") &&
          contents_->GetLastCommittedURL().host() == "127.0.0.1" &&
          contents_->GetLastCommittedURL().path() == "/account/page-context" &&
          shaar::windows_tabs::HasHiddenNativeWindow(contents_.get());
      DispatchTrustedClick(widget, x, y, context_menu);
    }
    if (!text_.empty()) {
      base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
          FROM_HERE,
          base::BindOnce(&ProbeTrustedInput::CommitText,
                         base::WrapRefCounted(this)),
          base::Milliseconds(50));
      return;
    }
    CompleteSuccess();
  }

  void CommitText() {
    if (finished_)
      return;
    auto* contents = contents_.get();
    auto* focused_frame = contents ? contents->GetFocusedFrame() : nullptr;
    auto* focused_widget = focused_frame
        ? content::RenderWidgetHostImpl::From(
              focused_frame->GetRenderWidgetHost())
        : nullptr;
    if (!focused_widget || !focused_widget->input_router()) {
      Fail("focused frame widget unavailable before text commit");
      return;
    }
    focused_widget->input_router()->MakeActive();
    focused_widget->GetWidgetInputHandler()->SetFocus(
        blink::mojom::FocusState::kFocused);
    focused_widget->Focus();
    focused_widget->GetWidgetInputHandler()->ImeCommitText(
        base::UTF8ToUTF16(text_), std::vector<ui::ImeTextSpan>(),
        gfx::Range::InvalidRange(), 0, blink::DOMNodeIdType(),
        base::BindOnce(&ProbeTrustedInput::OnTextCommitted,
                       base::WrapRefCounted(this)));
  }

  void OnTextCommitted() {
    if (finished_)
      return;
    CompleteSuccess();
  }

  void CompleteSuccess() {
    finished_ = true;
    timer_.Stop();
    Reply(reply_, SHAAR_OK, R"({"schemaVersion":1,"submitted":true})");
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE,
        base::BindOnce(&ProbeTrustedInput::ReleaseLease,
                       base::WrapRefCounted(this)),
        kProbeClickLeaseHold);
  }

  void OnTimeout() { Fail("capture timed out"); }

  void OnLeaseTimeout() { Fail("capture lease wait timed out"); }

  void Fail(const char* stage) {
    if (finished_)
      return;
    finished_ = true;
    timer_.Stop();
    capturer_.RunAndReset();
    Reply(reply_, SHAAR_NOT_READY, {},
          std::string("trusted input failed at ") + stage);
  }

  void ReleaseLease() {
    reset_focus_.RunAndReset();
    capturer_.RunAndReset();
  }

  base::ScopedClosureRunner reset_focus_;

  ReplyContext reply_;
  int x_;
  int y_;
  std::string element_id_;
  bool scroll_;
  std::string text_;
  base::WeakPtr<content::WebContents> contents_;
  base::ScopedClosureRunner capturer_;
  base::OneShotTimer timer_;
  bool finished_ = false;
  unsigned cover_retries_ = 0;
};

shaar_error_code Fail(shaar_error* error, shaar_error_code code,
                      const char* message) {
  if (error) {
    const uint32_t supplied = error->size;
    if (supplied >= offsetof(shaar_error, code) + sizeof(error->code))
      error->code = code;
    if (supplied >= offsetof(shaar_error, platform_code) + sizeof(error->platform_code))
      error->platform_code = 0;
    if (supplied >= offsetof(shaar_error, message) + sizeof(error->message))
      error->message = {message, std::strlen(message)};
  }
  return code;
}

bool ExactKeys(const base::DictValue& dict,
               std::initializer_list<std::string_view> keys) {
  for (const auto item : dict) {
    bool found = false;
    for (auto key : keys)
      found |= item.first == key;
    if (!found)
      return false;
  }
  return true;
}

bool ParamsHaveOnly(const base::DictValue& params,
                    std::initializer_list<std::string_view> keys) {
  return ExactKeys(params, keys);
}

bool OptionalBooleanParams(const base::DictValue& params,
                           std::initializer_list<std::string_view> keys) {
  if (!ParamsHaveOnly(params, keys))
    return false;
  for (const auto key : keys) {
    const base::Value* value = params.Find(key);
    if (value && !value->is_bool())
      return false;
  }
  return true;
}

bool CallArgumentIsValid(const base::DictValue& argument) {
  if (argument.size() != 1)
    return false;
  if (const std::string* object_id = argument.FindString("objectId"))
    return !object_id->empty() && object_id->size() <= 512;
  if (argument.FindBool("value").has_value())
    return true;
  const std::string* text = argument.FindString("value");
  return text && text->size() <= 256;
}

bool CallArgumentsAreValid(const base::DictValue& params) {
  if (!params.Find("arguments"))
    return true;
  const base::ListValue* arguments = params.FindList("arguments");
  if (!arguments || arguments->size() > 5)
    return false;
  for (const base::Value& item : *arguments) {
    if (!item.is_dict() || !CallArgumentIsValid(item.GetDict()))
      return false;
  }
  return true;
}

bool ForcedPseudoClassListIsValid(const base::DictValue& params) {
  const base::ListValue* classes = params.FindList("forcedPseudoClasses");
  if (!classes)
    return true;
  if (classes->size() > 5)
    return false;
  bool seen_hover = false;
  bool seen_active = false;
  bool seen_focus = false;
  bool seen_focus_visible = false;
  bool seen_focus_within = false;
  for (const base::Value& item : *classes) {
    if (!item.is_string())
      return false;
    const std::string& name = item.GetString();
    bool* seen = nullptr;
    if (name == "hover")
      seen = &seen_hover;
    else if (name == "active")
      seen = &seen_active;
    else if (name == "focus")
      seen = &seen_focus;
    else if (name == "focus-visible")
      seen = &seen_focus_visible;
    else if (name == "focus-within")
      seen = &seen_focus_within;
    else
      return false;
    if (*seen)
      return false;
    *seen = true;
  }
  return true;
}

bool OptionalBoolean(const base::DictValue& params, std::string_view key) {
  return !params.Find(key) || params.FindBool(key).has_value();
}

bool OptionalBoundedInteger(const base::DictValue& params,
                            std::string_view key,
                            int min_value,
                            int max_value) {
  const base::Value* value = params.Find(key);
  if (!value)
    return true;
  if (!value->is_int())
    return false;
  const int number = value->GetInt();
  return number >= min_value && number <= max_value;
}

bool FiniteNumericInRange(const base::Value* value,
                          double min_value,
                          double max_value) {
  if (!value || (!value->is_int() && !value->is_double()))
    return false;
  const double number = value->GetDouble();
  return std::isfinite(number) && number >= min_value && number <= max_value;
}

bool OptionalFiniteNumeric(const base::DictValue& params,
                           std::string_view key,
                           double min_value,
                           double max_value) {
  const base::Value* value = params.Find(key);
  return !value || FiniteNumericInRange(value, min_value, max_value);
}

bool OptionalBoundedString(const base::DictValue& params,
                           std::string_view key,
                           size_t max_bytes) {
  const base::Value* value = params.Find(key);
  if (!value)
    return true;
  return value->is_string() && value->GetString().size() <= max_bytes;
}

bool OptionalNonEmptyBoundedString(const base::DictValue& params,
                                   std::string_view key,
                                   size_t max_bytes) {
  const base::Value* value = params.Find(key);
  if (!value)
    return true;
  return value->is_string() && !value->GetString().empty() &&
         value->GetString().size() <= max_bytes;
}

bool ValidMouseEventType(std::string_view type) {
  return type == "mousePressed" || type == "mouseReleased" ||
         type == "mouseMoved" || type == "mouseWheel";
}

bool ValidMouseButton(std::string_view button) {
  return button == "none" || button == "left" || button == "middle" ||
         button == "right";
}

bool ValidPointerType(std::string_view pointer_type) {
  return pointer_type == "mouse" || pointer_type == "pen";
}

bool ValidKeyEventType(std::string_view type) {
  return type == "keyDown" || type == "keyUp" || type == "rawKeyDown" ||
         type == "char";
}

bool ValidScreenshotFormat(std::string_view format) {
  return format == "jpeg" || format == "png" || format == "webp";
}

bool EqualsASCIIFold(std::string_view a, std::string_view b) {
  auto fold = [](char ch) {
    const unsigned char c = static_cast<unsigned char>(ch);
    return (c >= 'A' && c <= 'Z') ? static_cast<unsigned char>(c - 'A' + 'a')
                                  : c;
  };
  return std::equal(a.begin(), a.end(), b.begin(), b.end(),
                    [&](char lhs, char rhs) { return fold(lhs) == fold(rhs); });
}

bool IsUnconditionalClipboardKey(std::string_view value) {
  return EqualsASCIIFold(value, "copy") || EqualsASCIIFold(value, "paste") ||
         EqualsASCIIFold(value, "cut");
}

bool IsCtrlClipboardKeyString(std::string_view value) {
  return EqualsASCIIFold(value, "c") || EqualsASCIIFold(value, "v") ||
         EqualsASCIIFold(value, "x") || value == "\x03" || value == "\x16" ||
         value == "\x18" || EqualsASCIIFold(value, "keyc") ||
         EqualsASCIIFold(value, "keyv") || EqualsASCIIFold(value, "keyx") ||
         EqualsASCIIFold(value, "insert") ||
         EqualsASCIIFold(value, "u+0043") || EqualsASCIIFold(value, "u+0056") ||
         EqualsASCIIFold(value, "u+0058");
}

bool IsShiftClipboardKeyString(std::string_view value) {
  return EqualsASCIIFold(value, "insert") || EqualsASCIIFold(value, "delete") ||
         EqualsASCIIFold(value, "u+007f");
}

bool IsCtrlClipboardVirtualKey(int code) {
  return code == 45 || code == 67 || code == 86 || code == 88;
}

bool IsCtrlClipboardNativeVirtualKey(int code) {
  return IsCtrlClipboardVirtualKey(code) || code == 7 || code == 8 ||
         code == 9 || code == 114 || code == 117;
}

bool IsShiftClipboardVirtualKey(int code) {
  return code == 45 || code == 46;
}

bool IsShiftClipboardNativeVirtualKey(int code) {
  return IsShiftClipboardVirtualKey(code) || code == 114 || code == 117;
}

bool AutomationKeyEventAllowed(const base::DictValue& params) {
  for (const char* field : {"key", "code", "keyIdentifier"}) {
    if (const std::string* value = params.FindString(field);
        value && IsUnconditionalClipboardKey(*value)) {
      return false;
    }
  }
  const int modifiers = params.FindInt("modifiers").value_or(0);
  // Disallow all Meta/Command shortcuts (e.g. Cmd+C / Cmd+V / Cmd+X).
  if ((modifiers & 4) != 0)
    return false;
  if ((modifiers & 2) != 0) {
    for (const char* field :
         {"key", "code", "text", "unmodifiedText", "keyIdentifier"}) {
      if (const std::string* value = params.FindString(field);
          value && IsCtrlClipboardKeyString(*value)) {
        return false;
      }
    }
    if (const auto vk = params.FindInt("windowsVirtualKeyCode");
        vk && IsCtrlClipboardVirtualKey(*vk)) {
      return false;
    }
    if (const auto nvk = params.FindInt("nativeVirtualKeyCode");
        nvk && IsCtrlClipboardNativeVirtualKey(*nvk)) {
      return false;
    }
  }
  if ((modifiers & 8) != 0) {
    for (const char* field : {"key", "code", "keyIdentifier"}) {
      if (const std::string* value = params.FindString(field);
          value && IsShiftClipboardKeyString(*value)) {
        return false;
      }
    }
    if (const auto vk = params.FindInt("windowsVirtualKeyCode");
        vk && IsShiftClipboardVirtualKey(*vk)) {
      return false;
    }
    if (const auto nvk = params.FindInt("nativeVirtualKeyCode");
        nvk && IsShiftClipboardNativeVirtualKey(*nvk)) {
      return false;
    }
  }
  return true;
}

bool ValidScrollRect(const base::DictValue& params) {
  const base::Value* value = params.Find("rect");
  if (!value)
    return true;
  const base::DictValue* rect = value->GetIfDict();
  if (!rect || !ParamsHaveOnly(*rect, {"x", "y", "width", "height"}))
    return false;
  return FiniteNumericInRange(rect->Find("x"), -1e6, 1e6) &&
         FiniteNumericInRange(rect->Find("y"), -1e6, 1e6) &&
         FiniteNumericInRange(rect->Find("width"), 0.0, 1e6) &&
         FiniteNumericInRange(rect->Find("height"), 0.0, 1e6);
}

bool ValidScreenshotClip(const base::DictValue& params) {
  const base::Value* value = params.Find("clip");
  if (!value)
    return true;
  const base::DictValue* clip = value->GetIfDict();
  if (!clip ||
      !ParamsHaveOnly(*clip, {"x", "y", "width", "height", "scale"}))
    return false;
  const base::Value* width = clip->Find("width");
  const base::Value* height = clip->Find("height");
  if (!FiniteNumericInRange(clip->Find("x"), -1e6, 1e6) ||
      !FiniteNumericInRange(clip->Find("y"), -1e6, 1e6) ||
      !FiniteNumericInRange(width, 0.0, 16384.0) || width->GetDouble() <= 0.0 ||
      !FiniteNumericInRange(height, 0.0, 16384.0) ||
      height->GetDouble() <= 0.0) {
    return false;
  }
  double scale_value = 1.0;
  if (const base::Value* scale = clip->Find("scale")) {
    if (!FiniteNumericInRange(scale, 0.0, 4.0) || scale->GetDouble() <= 0.0)
      return false;
    scale_value = scale->GetDouble();
  }
  return width->GetDouble() * scale_value <= 16384.0 &&
         height->GetDouble() * scale_value <= 16384.0;
}

bool ValidAutomationFilePath(const std::string& path) {
  if (path.size() <= 1 || path.size() > kMaxAutomationFilePathBytes ||
      path.front() != '/' || path.back() == '/')
    return false;
  for (unsigned char ch : path) {
    if (ch < 0x20 || ch == 0x7F)
      return false;
  }
  const std::string_view path_view(path);
  size_t pos = 1;
  while (pos < path_view.size()) {
    size_t next = path_view.find('/', pos);
    if (next == std::string_view::npos)
      next = path_view.size();
    const std::string_view segment = path_view.substr(pos, next - pos);
    if (segment.empty() || segment == "." || segment == "..")
      return false;
    pos = next + 1;
  }
  return true;
}

bool PathIsSameOrUnder(const base::FilePath& candidate,
                       const base::FilePath& root) {
  if (root.empty())
    return false;
  return candidate == root || root.IsParent(candidate);
}

std::optional<std::string> ResolveCanonicalPath(const std::string& path) {
  char* resolved = realpath(path.c_str(), nullptr);
  if (!resolved)
    return std::nullopt;
  std::string canonical(resolved);
  std::free(resolved);
  return canonical;
}

bool FileInputFilesAreValid(const base::DictValue& params) {
  const base::Value* value = params.Find("files");
  if (!value)
    return true;
  const base::ListValue* files = value->GetIfList();
  if (!files || files->empty() || files->size() > kMaxAutomationFileInputCount)
    return false;
  for (const base::Value& item : *files) {
    if (!item.is_string() || !ValidAutomationFilePath(item.GetString()))
      return false;
  }
  return true;
}

bool ValidFetchPatterns(const base::DictValue& params) {
  // Fetch.authRequired has no reply command on this capability.
  if (!ParamsHaveOnly(params, {"patterns", "handleAuthRequests"}) ||
      (params.contains("handleAuthRequests") &&
       params.FindBool("handleAuthRequests") != false))
    return false;
  if (!params.contains("patterns"))
    return true;
  const auto* patterns = params.FindList("patterns");
  if (!patterns || patterns->size() > 128)
    return false;
  for (const auto& value : *patterns) {
    const auto* pattern = value.GetIfDict();
    if (!pattern ||
        !ParamsHaveOnly(*pattern, {"urlPattern", "resourceType", "requestStage"}) ||
        !OptionalBoundedString(*pattern, "urlPattern", 4096) ||
        !OptionalNonEmptyBoundedString(*pattern, "resourceType", 64))
      return false;
    if (pattern->contains("requestStage")) {
      const auto* stage = pattern->FindString("requestStage");
      if (!stage || (*stage != "Request" && *stage != "Response"))
        return false;
    }
  }
  return true;
}

bool ValidFetchHeaders(const base::DictValue& params, std::string_view key) {
  if (!params.contains(key))
    return true;
  const auto* headers = params.FindList(key);
  if (!headers || headers->size() > 256)
    return false;
  for (const auto& entry : *headers) {
    const auto* header = entry.GetIfDict();
    if (!header || !ExactKeys(*header, {"name", "value"}))
      return false;
    const auto* name = header->FindString("name");
    const auto* value = header->FindString("value");
    if (!name || !value || !net::HttpUtil::IsValidHeaderName(*name) ||
        !net::HttpUtil::IsValidHeaderValue(*value))
      return false;
  }
  return true;
}

bool ValidateParams(shaar_devtools_command command,
                    const base::DictValue& params) {
  switch (command) {
    case SHAAR_DEVTOOLS_RUNTIME_EVALUATE:
      return ParamsHaveOnly(params, {"expression", "objectGroup",
          "silent", "contextId", "returnByValue", "generatePreview",
          "awaitPromise", "timeout", "uniqueContextId",
          "serializationOptions"});
    case SHAAR_DEVTOOLS_RUNTIME_RELEASE_OBJECT:
      return ParamsHaveOnly(params, {"objectId"});
    case SHAAR_DEVTOOLS_RUNTIME_GET_PROPERTIES:
      return ParamsHaveOnly(params, {"objectId", "ownProperties",
          "accessorPropertiesOnly", "generatePreview", "nonIndexedPropertiesOnly",
          "generateNativeGetters"});
    case SHAAR_DEVTOOLS_RUNTIME_RELEASE_OBJECT_GROUP:
      return ParamsHaveOnly(params, {"objectGroup"});
    case SHAAR_DEVTOOLS_DOM_ENABLE:
    case SHAAR_DEVTOOLS_CSS_ENABLE:
    case SHAAR_DEVTOOLS_PAGE_ENABLE:
    case SHAAR_DEVTOOLS_PAGE_DISABLE:
    case SHAAR_DEVTOOLS_PAGE_GET_RESOURCE_TREE:
    case SHAAR_DEVTOOLS_OVERLAY_ENABLE:
    case SHAAR_DEVTOOLS_OVERLAY_DISABLE:
    case SHAAR_DEVTOOLS_OVERLAY_GET_GRID_HIGHLIGHT_OBJECTS_FOR_TEST:
    case SHAAR_DEVTOOLS_EMULATION_CLEAR_DEVICE_METRICS_OVERRIDE:
    case SHAAR_DEVTOOLS_NETWORK_ENABLE:
    case SHAAR_DEVTOOLS_EMULATION_CLEAR_GEOLOCATION_OVERRIDE:
    case SHAAR_DEVTOOLS_PERFORMANCE_ENABLE:
    case SHAAR_DEVTOOLS_PERFORMANCE_GET_METRICS:
    case SHAAR_DEVTOOLS_DOM_MARK_UNDOABLE_STATE:
    case SHAAR_DEVTOOLS_DOM_UNDO:
    case SHAAR_DEVTOOLS_OVERLAY_HIDE_HIGHLIGHT:
      return ParamsHaveOnly(params, {});
    case SHAAR_DEVTOOLS_DOM_GET_DOCUMENT:
      return ParamsHaveOnly(params, {"depth", "pierce"});
    case SHAAR_DEVTOOLS_DOM_REQUEST_CHILD_NODES:
      return ParamsHaveOnly(params, {"nodeId", "depth", "pierce"});
    case SHAAR_DEVTOOLS_DOM_SET_ATTRIBUTE_VALUE:
      return ParamsHaveOnly(params, {"nodeId", "name", "value"}) &&
             params.FindString("name") && params.FindString("name")->size() <= 256 &&
             params.FindString("value") && params.FindString("value")->size() <= 16384;
    case SHAAR_DEVTOOLS_DOM_REMOVE_ATTRIBUTE:
      return ParamsHaveOnly(params, {"nodeId", "name"});
    case SHAAR_DEVTOOLS_DOM_SET_NODE_VALUE:
      return ParamsHaveOnly(params, {"nodeId", "value"}) &&
             params.FindString("value") && params.FindString("value")->size() <= 16384;
    case SHAAR_DEVTOOLS_DOM_REMOVE_NODE:
    case SHAAR_DEVTOOLS_DOM_GET_OUTER_HTML:
      return ParamsHaveOnly(params, {"nodeId"});
    case SHAAR_DEVTOOLS_DOM_SET_OUTER_HTML:
      return ParamsHaveOnly(params, {"nodeId", "outerHTML"}) &&
             params.FindString("outerHTML") &&
             params.FindString("outerHTML")->size() <= 262144;
    case SHAAR_DEVTOOLS_DOM_MOVE_TO:
      return ParamsHaveOnly(params, {"nodeId", "targetNodeId", "insertBeforeNodeId"});
    case SHAAR_DEVTOOLS_DOM_PERFORM_SEARCH:
      return ParamsHaveOnly(params, {"query", "includeUserAgentShadowDOM"}) &&
             params.FindString("query") && params.FindString("query")->size() <= 512;
    case SHAAR_DEVTOOLS_DOM_GET_SEARCH_RESULTS:
      return ParamsHaveOnly(params, {"searchId", "fromIndex", "toIndex"});
    case SHAAR_DEVTOOLS_DOM_DISCARD_SEARCH_RESULTS:
      return ParamsHaveOnly(params, {"searchId"});
    case SHAAR_DEVTOOLS_OVERLAY_HIGHLIGHT_NODE:
      return ParamsHaveOnly(params, {"highlightConfig", "nodeId"});
    case SHAAR_DEVTOOLS_RUNTIME_CALL_FUNCTION_ON:
      return ParamsHaveOnly(params, {"objectId", "functionDeclaration",
                                     "returnByValue", "arguments"}) &&
             params.FindString("functionDeclaration") &&
             params.FindString("functionDeclaration")->size() <= 4096 &&
             CallArgumentsAreValid(params);
    case SHAAR_DEVTOOLS_DOM_REQUEST_NODE:
      return ParamsHaveOnly(params, {"objectId"});
    case SHAAR_DEVTOOLS_DOM_GET_BOX_MODEL:
      return ParamsHaveOnly(params, {"nodeId", "backendNodeId", "objectId"});
    case SHAAR_DEVTOOLS_CSS_GET_MATCHED_STYLES_FOR_NODE:
      return ParamsHaveOnly(params, {"nodeId", "includePseudo", "includeInherited",
          "includeImportant", "nodeForPopover", "navigateContext"});
    case SHAAR_DEVTOOLS_CSS_GET_PLATFORM_FONTS_FOR_NODE:
    case SHAAR_DEVTOOLS_CSS_GET_BACKGROUND_COLORS:
    case SHAAR_DEVTOOLS_CSS_GET_COMPUTED_STYLE_FOR_NODE:
      return ParamsHaveOnly(params, {"nodeId"});
    case SHAAR_DEVTOOLS_CSS_GET_STYLESHEET_TEXT:
      return ParamsHaveOnly(params, {"styleSheetId"});
    case SHAAR_DEVTOOLS_PAGE_GET_RESOURCE_CONTENT:
      return ParamsHaveOnly(params, {"frameId", "url"});
    case SHAAR_DEVTOOLS_PAGE_CAPTURE_SCREENSHOT:
      return ParamsHaveOnly(params, {"format", "quality", "clip", "fromSurface",
          "captureBeyondViewport", "optimizeForSpeed"});
    case SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_GRID_OVERLAYS:
      return ParamsHaveOnly(params, {"gridNodeHighlightConfigs"});
    case SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_FLEX_OVERLAYS:
      return ParamsHaveOnly(params, {"flexNodeHighlightConfigs"});
    case SHAAR_DEVTOOLS_DOM_DESCRIBE_NODE:
      return ParamsHaveOnly(params, {"nodeId", "backendNodeId", "objectId", "depth",
          "pierce"});
    case SHAAR_DEVTOOLS_ACCESSIBILITY_GET_PARTIAL_AX_TREE:
      return ParamsHaveOnly(params, {"objectId", "backendNodeId", "nodeId",
          "fetchRelatives"});
    case SHAAR_DEVTOOLS_EMULATION_SET_SAFE_AREA_INSETS_OVERRIDE: {
      if (!ParamsHaveOnly(params, {"insets"}))
        return false;
      const auto* insets = params.FindDict("insets");
      if (!insets || insets->size() > 8)
        return false;
      for (const auto item : *insets) {
        if (item.first != "top" && item.first != "right" &&
            item.first != "bottom" && item.first != "left" &&
            item.first != "topMax" && item.first != "rightMax" &&
            item.first != "bottomMax" && item.first != "leftMax")
          return false;
        if (!item.second.is_int() || item.second.GetInt() < 0 ||
            item.second.GetInt() > 200)
          return false;
      }
      return true;
    }
    case SHAAR_DEVTOOLS_EMULATION_SET_DEVICE_METRICS_OVERRIDE:
      return ParamsHaveOnly(params, {"width", "height", "deviceScaleFactor",
          "mobile", "scale", "screenWidth", "screenHeight", "positionX",
          "positionY", "dontSetVisibleSize", "screenOrientation", "viewport"});
    case SHAAR_DEVTOOLS_NETWORK_EMULATE_NETWORK_CONDITIONS:
      return ParamsHaveOnly(params, {"offline", "latency", "downloadThroughput",
          "uploadThroughput", "connectionType", "packetLoss", "packetQueueLength",
          "packetReordering"});
    case SHAAR_DEVTOOLS_EMULATION_SET_CPU_THROTTLING_RATE:
      return ParamsHaveOnly(params, {"rate"});
    case SHAAR_DEVTOOLS_EMULATION_SET_GEOLOCATION_OVERRIDE:
      return ParamsHaveOnly(params, {"latitude", "longitude", "accuracy",
          "altitude", "altitudeAccuracy", "heading", "speed"});
    case SHAAR_DEVTOOLS_EMULATION_SET_TIMEZONE_OVERRIDE:
      return ParamsHaveOnly(params, {"timezoneId"});
    case SHAAR_DEVTOOLS_EMULATION_SET_LOCALE_OVERRIDE:
      return ParamsHaveOnly(params, {"locale"});
    case SHAAR_DEVTOOLS_EMULATION_SET_USER_AGENT_OVERRIDE:
      return ParamsHaveOnly(params, {"userAgent", "acceptLanguage", "platform",
          "userAgentMetadata"});
    case SHAAR_DEVTOOLS_EMULATION_SET_EMULATED_MEDIA:
      return ParamsHaveOnly(params, {"media", "features"});
    case SHAAR_DEVTOOLS_PAGE_ADD_SCRIPT_TO_EVALUATE_ON_NEW_DOCUMENT:
      return ParamsHaveOnly(params, {"source", "worldName", "includeCommandLineAPI",
          "runImmediately", "worldContextId"});
    case SHAAR_DEVTOOLS_PAGE_REMOVE_SCRIPT_TO_EVALUATE_ON_NEW_DOCUMENT:
      return ParamsHaveOnly(params, {"identifier"});
    case SHAAR_DEVTOOLS_PAGE_HANDLE_JAVASCRIPT_DIALOG:
      return ParamsHaveOnly(params, {"accept", "promptText"});
    case SHAAR_DEVTOOLS_CSS_FORCE_PSEUDO_STATE:
      return ParamsHaveOnly(params, {"nodeId", "forcedPseudoClasses"}) &&
             ForcedPseudoClassListIsValid(params);
    case SHAAR_DEVTOOLS_EMULATION_SET_TOUCH_EMULATION_ENABLED:
      return ParamsHaveOnly(params, {"enabled"});
    case SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_PAINT_RECTS:
    case SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_LAYOUT_SHIFT_REGIONS:
      return ParamsHaveOnly(params, {"result"});
    case SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_FPS_COUNTER:
      return ParamsHaveOnly(params, {"show"});
    case SHAAR_DEVTOOLS_NETWORK_SET_CACHE_DISABLED:
      return ParamsHaveOnly(params, {"cacheDisabled"});
    case SHAAR_DEVTOOLS_EMULATION_SET_IDLE_OVERRIDE:
      return ParamsHaveOnly(params, {"isUserActive", "isScreenUnlocked"});
    case SHAAR_DEVTOOLS_EMULATION_CLEAR_IDLE_OVERRIDE:
      return ParamsHaveOnly(params, {});
    case SHAAR_DEVTOOLS_PROFILER_START_PRECISE_COVERAGE:
      return ParamsHaveOnly(params, {"callCount", "detailed",
                                      "allowTriggeredUpdates"}) &&
             OptionalBoolean(params, "callCount") &&
             OptionalBoolean(params, "detailed") &&
             OptionalBoolean(params, "allowTriggeredUpdates");
    case SHAAR_DEVTOOLS_PROFILER_TAKE_PRECISE_COVERAGE:
    case SHAAR_DEVTOOLS_PROFILER_STOP_PRECISE_COVERAGE:
    case SHAAR_DEVTOOLS_CSS_START_RULE_USAGE_TRACKING:
    case SHAAR_DEVTOOLS_CSS_STOP_RULE_USAGE_TRACKING:
    case SHAAR_DEVTOOLS_PROFILER_ENABLE:
      return ParamsHaveOnly(params, {});
    case SHAAR_DEVTOOLS_HEAP_PROFILER_TAKE_HEAP_SNAPSHOT:
      return OptionalBooleanParams(
          params, {"reportProgress", "captureNumericValue", "exposeInternals"});
    case SHAAR_DEVTOOLS_HEAP_PROFILER_START_TRACKING_HEAP_OBJECTS:
      return OptionalBooleanParams(params, {"trackAllocations"});
    case SHAAR_DEVTOOLS_HEAP_PROFILER_STOP_TRACKING_HEAP_OBJECTS:
      return OptionalBooleanParams(
          params, {"reportProgress", "treatGlobalObjectsAsRoots",
                   "captureNumericValue", "exposeInternals"});
    case SHAAR_DEVTOOLS_DOM_DEBUGGER_GET_EVENT_LISTENERS: {
      if (!ParamsHaveOnly(params, {"objectId", "depth", "pierce"}))
        return false;
      const std::string* object_id = params.FindString("objectId");
      if (!object_id || object_id->empty() || object_id->size() > 512)
        return false;
      if (params.Find("depth") && !params.FindInt("depth"))
        return false;
      return OptionalBoolean(params, "pierce");
    }
    case SHAAR_DEVTOOLS_NETWORK_GET_COOKIES:
      return ParamsHaveOnly(params, {"urls"});
    case SHAAR_DEVTOOLS_NETWORK_SET_COOKIE:
      return ParamsHaveOnly(
          params, {"name", "value", "url", "domain", "path", "secure",
                   "httpOnly", "sameSite", "expires", "priority", "sameParty",
                   "sourceScheme", "sourcePort", "partitionKey"});
    case SHAAR_DEVTOOLS_NETWORK_DELETE_COOKIES:
      return ParamsHaveOnly(params,
                            {"name", "url", "domain", "path", "partitionKey"});
    case SHAAR_DEVTOOLS_INPUT_DISPATCH_MOUSE_EVENT: {
      if (!ParamsHaveOnly(params, {"type", "x", "y", "modifiers", "timestamp",
                                   "button", "buttons", "clickCount", "deltaX",
                                   "deltaY", "pointerType"}))
        return false;
      if (const base::Value* type = params.Find("type")) {
        if (!type->is_string() || !ValidMouseEventType(type->GetString()))
          return false;
      }
      if (const base::Value* button = params.Find("button")) {
        if (!button->is_string() || !ValidMouseButton(button->GetString()))
          return false;
      }
      if (const base::Value* pointer = params.Find("pointerType")) {
        if (!pointer->is_string() || !ValidPointerType(pointer->GetString()))
          return false;
      }
      return OptionalFiniteNumeric(params, "x", -1e6, 1e6) &&
             OptionalFiniteNumeric(params, "y", -1e6, 1e6) &&
             OptionalBoundedInteger(params, "modifiers", 0, 15) &&
             OptionalFiniteNumeric(params, "timestamp", 0.0, 1e15) &&
             OptionalBoundedInteger(params, "buttons", 0, 7) &&
             OptionalBoundedInteger(params, "clickCount", 0, 3) &&
             OptionalFiniteNumeric(params, "deltaX", -1e6, 1e6) &&
             OptionalFiniteNumeric(params, "deltaY", -1e6, 1e6);
    }
    case SHAAR_DEVTOOLS_INPUT_DISPATCH_KEY_EVENT: {
      if (!ParamsHaveOnly(params, {"type", "modifiers", "timestamp", "text",
                                   "unmodifiedText", "keyIdentifier", "code",
                                   "key", "windowsVirtualKeyCode",
                                   "nativeVirtualKeyCode", "autoRepeat",
                                   "isKeypad", "location"}))
        return false;
      if (const base::Value* type = params.Find("type")) {
        if (!type->is_string() || !ValidKeyEventType(type->GetString()))
          return false;
      }
      return OptionalBoundedInteger(params, "modifiers", 0, 15) &&
             OptionalFiniteNumeric(params, "timestamp", 0.0, 1e15) &&
             OptionalBoundedString(params, "text", 256) &&
             OptionalBoundedString(params, "unmodifiedText", 256) &&
             OptionalBoundedString(params, "keyIdentifier", 256) &&
             OptionalBoundedString(params, "code", 256) &&
             OptionalBoundedString(params, "key", 256) &&
             OptionalBoundedInteger(params, "windowsVirtualKeyCode", 0, 255) &&
             OptionalBoundedInteger(params, "nativeVirtualKeyCode", 0, 255) &&
             OptionalBoolean(params, "autoRepeat") &&
             OptionalBoolean(params, "isKeypad") &&
             OptionalBoundedInteger(params, "location", 0, 3) &&
             AutomationKeyEventAllowed(params);
    }
    case SHAAR_DEVTOOLS_INPUT_INSERT_TEXT:
      return ParamsHaveOnly(params, {"text"}) &&
             OptionalBoundedString(params, "text", kMaxAutomationInsertTextBytes);
    case SHAAR_DEVTOOLS_DOM_SET_FILE_INPUT_FILES:
      return ParamsHaveOnly(params, {"files", "backendNodeId"}) &&
             OptionalBoundedInteger(params, "backendNodeId", 1, INT_MAX) &&
             FileInputFilesAreValid(params);
    case SHAAR_DEVTOOLS_ACCESSIBILITY_ENABLE:
      return ParamsHaveOnly(params, {});
    case SHAAR_DEVTOOLS_ACCESSIBILITY_GET_FULL_AX_TREE:
      return ParamsHaveOnly(params, {"depth", "frameId"}) &&
             OptionalBoundedInteger(params, "depth", 1, 64) &&
             OptionalNonEmptyBoundedString(params, "frameId", 256);
    case SHAAR_DEVTOOLS_DOM_FOCUS:
      return ParamsHaveOnly(params, {"nodeId", "backendNodeId"}) &&
             OptionalBoundedInteger(params, "nodeId", 1, INT_MAX) &&
             OptionalBoundedInteger(params, "backendNodeId", 1, INT_MAX);
    case SHAAR_DEVTOOLS_DOM_SCROLL_INTO_VIEW_IF_NEEDED:
      return ParamsHaveOnly(params, {"nodeId", "backendNodeId", "rect"}) &&
             OptionalBoundedInteger(params, "nodeId", 1, INT_MAX) &&
             OptionalBoundedInteger(params, "backendNodeId", 1, INT_MAX) &&
             ValidScrollRect(params);
    case SHAAR_DEVTOOLS_EMULATION_SET_FOCUS_EMULATION_ENABLED:
      return ParamsHaveOnly(params, {"enabled"}) &&
             OptionalBoolean(params, "enabled");
    case SHAAR_DEVTOOLS_DOM_GET_NODE_FOR_LOCATION:
      // The options of this command are refused, because the answer must be the
      // element that a click would reach.
      return ParamsHaveOnly(params, {"x", "y"}) &&
             OptionalBoundedInteger(params, "x", -kMaxPagePosition,
                                    kMaxPagePosition) &&
             OptionalBoundedInteger(params, "y", -kMaxPagePosition,
                                    kMaxPagePosition);
    case SHAAR_DEVTOOLS_DOM_RESOLVE_NODE:
      return ParamsHaveOnly(params, {"nodeId", "backendNodeId"}) &&
             params.contains("nodeId") != params.contains("backendNodeId") &&
             OptionalBoundedInteger(params, "nodeId", 1, INT_MAX) &&
             OptionalBoundedInteger(params, "backendNodeId", 1, INT_MAX);
    case SHAAR_DEVTOOLS_PAGE_GET_ANNOTATED_PAGE_CONTENT:
      return ParamsHaveOnly(params, {"includeActionableInformation"}) &&
             OptionalBoolean(params, "includeActionableInformation");
    case SHAAR_DEVTOOLS_FETCH_ENABLE:
      return ValidFetchPatterns(params);
    case SHAAR_DEVTOOLS_FETCH_FULFILL_REQUEST:
      return ParamsHaveOnly(params, {"requestId", "responseCode", "responseHeaders",
                                     "binaryResponseHeaders", "body", "responsePhrase"}) &&
             params.FindInt("responseCode").has_value() &&
             OptionalBoundedInteger(params, "responseCode", 100, 599) &&
             !(params.contains("responseHeaders") && params.contains("binaryResponseHeaders")) &&
             ValidFetchHeaders(params, "responseHeaders") &&
             OptionalBoundedString(params, "binaryResponseHeaders", 65536) &&
             OptionalBoundedString(params, "body", kMaxArgumentsBytes) &&
             OptionalBoundedString(params, "responsePhrase", 512);
    case SHAAR_DEVTOOLS_FETCH_FAIL_REQUEST:
      return ParamsHaveOnly(params, {"requestId", "errorReason"}) &&
             params.FindString("errorReason") &&
             OptionalNonEmptyBoundedString(params, "errorReason", 64);
    case SHAAR_DEVTOOLS_FETCH_CONTINUE_REQUEST:
      return ParamsHaveOnly(params, {"requestId", "url", "method", "postData",
                                     "headers", "interceptResponse"}) &&
             OptionalNonEmptyBoundedString(params, "url", 16384) &&
             OptionalNonEmptyBoundedString(params, "method", 64) &&
             OptionalBoundedString(params, "postData", kMaxArgumentsBytes) &&
             ValidFetchHeaders(params, "headers") &&
             OptionalBoolean(params, "interceptResponse");
    case SHAAR_DEVTOOLS_FETCH_DISABLE:
    case SHAAR_DEVTOOLS_PAGE_GET_LAYOUT_METRICS:
      return params.empty();
  }
  return false;
}

bool HasRequiredString(const base::DictValue& params,
                       std::string_view key) {
  const std::string* value = params.FindString(key);
  return value && !value->empty();
}

bool HasRequiredInteger(const base::DictValue& params,
                        std::string_view key) {
  return params.FindInt(key).has_value();
}

bool HasRequiredBoolean(const base::DictValue& params,
                        std::string_view key) {
  return params.FindBool(key).has_value();
}

bool HasNumericValue(const base::DictValue& params,
                     std::string_view key) {
  const base::Value* value = params.Find(key);
  return value && (value->is_int() || value->is_double());
}

bool ValidateAutomationParams(shaar_devtools_command command,
                              const base::DictValue& params) {
  switch (command) {
    case SHAAR_DEVTOOLS_ACCESSIBILITY_GET_PARTIAL_AX_TREE:
      return (params.contains("nodeId") + params.contains("backendNodeId") +
              params.contains("objectId") == 1) &&
             OptionalBoundedInteger(params, "nodeId", 1, INT_MAX) &&
             OptionalBoundedInteger(params, "backendNodeId", 1, INT_MAX) &&
             OptionalNonEmptyBoundedString(params, "objectId", 512) &&
             OptionalBoolean(params, "fetchRelatives");
    case SHAAR_DEVTOOLS_RUNTIME_CALL_FUNCTION_ON:
      return OptionalNonEmptyBoundedString(params, "objectId", 512) &&
             OptionalBoolean(params, "returnByValue");
    case SHAAR_DEVTOOLS_DOM_ENABLE:
      return ParamsHaveOnly(params, {});
    case SHAAR_DEVTOOLS_DOM_GET_DOCUMENT:
      return ParamsHaveOnly(params, {"depth", "pierce"}) &&
             OptionalBoundedInteger(params, "depth", 0, 64) &&
             OptionalBoolean(params, "pierce");
    case SHAAR_DEVTOOLS_DOM_GET_BOX_MODEL:
      return ParamsHaveOnly(params, {"nodeId", "backendNodeId"}) &&
             (HasRequiredInteger(params, "nodeId") ||
              HasRequiredInteger(params, "backendNodeId")) &&
             OptionalBoundedInteger(params, "nodeId", 1, INT_MAX) &&
             OptionalBoundedInteger(params, "backendNodeId", 1, INT_MAX);
    case SHAAR_DEVTOOLS_PAGE_CAPTURE_SCREENSHOT: {
      if (!ParamsHaveOnly(params, {"format", "quality", "clip", "fromSurface",
                                   "captureBeyondViewport",
                                   "optimizeForSpeed"}))
        return false;
      if (const base::Value* format = params.Find("format")) {
        if (!format->is_string() || !ValidScreenshotFormat(format->GetString()))
          return false;
      }
      return OptionalBoundedInteger(params, "quality", 0, 100) &&
             ValidScreenshotClip(params) &&
             OptionalBoolean(params, "fromSurface") &&
             OptionalBoolean(params, "captureBeyondViewport") &&
             OptionalBoolean(params, "optimizeForSpeed");
    }
    case SHAAR_DEVTOOLS_DOM_DESCRIBE_NODE:
      return ParamsHaveOnly(params,
                            {"nodeId", "backendNodeId", "depth", "pierce"}) &&
             (HasRequiredInteger(params, "nodeId") ||
              HasRequiredInteger(params, "backendNodeId")) &&
             OptionalBoundedInteger(params, "nodeId", 1, INT_MAX) &&
             OptionalBoundedInteger(params, "backendNodeId", 1, INT_MAX) &&
             OptionalBoundedInteger(params, "depth", 0, 64) &&
             OptionalBoolean(params, "pierce");
    default:
      return true;
  }
}

bool HasRequiredFields(shaar_devtools_command command,
                       const base::DictValue& params) {
  switch (command) {
    case SHAAR_DEVTOOLS_FETCH_FULFILL_REQUEST:
    case SHAAR_DEVTOOLS_FETCH_FAIL_REQUEST:
    case SHAAR_DEVTOOLS_FETCH_CONTINUE_REQUEST:
      return HasRequiredString(params, "requestId") &&
             OptionalNonEmptyBoundedString(params, "requestId", 128);
    case SHAAR_DEVTOOLS_RUNTIME_EVALUATE:
      return HasRequiredString(params, "expression");
    case SHAAR_DEVTOOLS_RUNTIME_RELEASE_OBJECT:
    case SHAAR_DEVTOOLS_RUNTIME_GET_PROPERTIES:
      return HasRequiredString(params, "objectId");
    case SHAAR_DEVTOOLS_RUNTIME_RELEASE_OBJECT_GROUP:
      return HasRequiredString(params, "objectGroup");
    case SHAAR_DEVTOOLS_DOM_GET_BOX_MODEL:
      return HasRequiredInteger(params, "nodeId") ||
             HasRequiredInteger(params, "backendNodeId") ||
             HasRequiredString(params, "objectId");
    case SHAAR_DEVTOOLS_DOM_REQUEST_NODE:
      return HasRequiredString(params, "objectId");
    case SHAAR_DEVTOOLS_DOM_REQUEST_CHILD_NODES:
    case SHAAR_DEVTOOLS_DOM_REMOVE_NODE:
    case SHAAR_DEVTOOLS_DOM_GET_OUTER_HTML:
      return HasRequiredInteger(params, "nodeId");
    case SHAAR_DEVTOOLS_DOM_SET_ATTRIBUTE_VALUE:
      return HasRequiredInteger(params, "nodeId") &&
             HasRequiredString(params, "name");
    case SHAAR_DEVTOOLS_DOM_REMOVE_ATTRIBUTE:
      return HasRequiredInteger(params, "nodeId") &&
             HasRequiredString(params, "name");
    case SHAAR_DEVTOOLS_DOM_SET_NODE_VALUE:
    case SHAAR_DEVTOOLS_DOM_SET_OUTER_HTML:
      return HasRequiredInteger(params, "nodeId");
    case SHAAR_DEVTOOLS_DOM_MOVE_TO:
      return HasRequiredInteger(params, "nodeId") &&
             HasRequiredInteger(params, "targetNodeId");
    case SHAAR_DEVTOOLS_DOM_PERFORM_SEARCH:
      return HasRequiredString(params, "query");
    case SHAAR_DEVTOOLS_DOM_GET_SEARCH_RESULTS:
      return HasRequiredString(params, "searchId") &&
             HasRequiredInteger(params, "fromIndex") &&
             HasRequiredInteger(params, "toIndex");
    case SHAAR_DEVTOOLS_DOM_DISCARD_SEARCH_RESULTS:
      return HasRequiredString(params, "searchId");
    case SHAAR_DEVTOOLS_OVERLAY_HIGHLIGHT_NODE:
      return HasRequiredInteger(params, "nodeId") &&
             params.FindDict("highlightConfig") != nullptr;
    case SHAAR_DEVTOOLS_RUNTIME_CALL_FUNCTION_ON:
      return HasRequiredString(params, "objectId") &&
             HasRequiredString(params, "functionDeclaration");
    case SHAAR_DEVTOOLS_CSS_GET_MATCHED_STYLES_FOR_NODE:
    case SHAAR_DEVTOOLS_CSS_GET_PLATFORM_FONTS_FOR_NODE:
    case SHAAR_DEVTOOLS_CSS_GET_BACKGROUND_COLORS:
    case SHAAR_DEVTOOLS_CSS_GET_COMPUTED_STYLE_FOR_NODE:
      return HasRequiredInteger(params, "nodeId");
    case SHAAR_DEVTOOLS_CSS_GET_STYLESHEET_TEXT:
      return HasRequiredString(params, "styleSheetId");
    case SHAAR_DEVTOOLS_PAGE_GET_RESOURCE_CONTENT:
      return HasRequiredString(params, "frameId") &&
             HasRequiredString(params, "url");
    case SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_GRID_OVERLAYS:
      return params.FindList("gridNodeHighlightConfigs") != nullptr;
    case SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_FLEX_OVERLAYS:
      return params.FindList("flexNodeHighlightConfigs") != nullptr;
    case SHAAR_DEVTOOLS_DOM_DESCRIBE_NODE:
    case SHAAR_DEVTOOLS_ACCESSIBILITY_GET_PARTIAL_AX_TREE:
      return HasRequiredInteger(params, "nodeId") ||
             HasRequiredInteger(params, "backendNodeId") ||
             HasRequiredString(params, "objectId");
    case SHAAR_DEVTOOLS_EMULATION_SET_SAFE_AREA_INSETS_OVERRIDE:
      return params.FindDict("insets") != nullptr;
    case SHAAR_DEVTOOLS_EMULATION_SET_DEVICE_METRICS_OVERRIDE:
      return HasRequiredInteger(params, "width") &&
             HasRequiredInteger(params, "height") &&
             HasNumericValue(params, "deviceScaleFactor") &&
             HasRequiredBoolean(params, "mobile");
    case SHAAR_DEVTOOLS_NETWORK_EMULATE_NETWORK_CONDITIONS:
      return params.FindBool("offline").has_value() &&
             HasNumericValue(params, "latency") &&
             HasNumericValue(params, "downloadThroughput") &&
             HasNumericValue(params, "uploadThroughput");
    case SHAAR_DEVTOOLS_EMULATION_SET_CPU_THROTTLING_RATE:
      return HasNumericValue(params, "rate");
    case SHAAR_DEVTOOLS_EMULATION_SET_GEOLOCATION_OVERRIDE:
      return HasNumericValue(params, "latitude") &&
             HasNumericValue(params, "longitude") &&
             HasNumericValue(params, "accuracy");
    case SHAAR_DEVTOOLS_EMULATION_SET_TIMEZONE_OVERRIDE:
      return params.FindString("timezoneId") != nullptr;
    case SHAAR_DEVTOOLS_EMULATION_SET_LOCALE_OVERRIDE:
      return params.FindString("locale") != nullptr;
    case SHAAR_DEVTOOLS_EMULATION_SET_USER_AGENT_OVERRIDE:
      return HasRequiredString(params, "userAgent");
    case SHAAR_DEVTOOLS_EMULATION_SET_EMULATED_MEDIA:
      return params.FindString("media") != nullptr ||
             params.FindList("features") != nullptr;
    case SHAAR_DEVTOOLS_PAGE_ADD_SCRIPT_TO_EVALUATE_ON_NEW_DOCUMENT:
      return HasRequiredString(params, "source");
    case SHAAR_DEVTOOLS_PAGE_REMOVE_SCRIPT_TO_EVALUATE_ON_NEW_DOCUMENT:
      return HasRequiredString(params, "identifier");
    case SHAAR_DEVTOOLS_PAGE_HANDLE_JAVASCRIPT_DIALOG:
      return HasRequiredBoolean(params, "accept");
    case SHAAR_DEVTOOLS_CSS_FORCE_PSEUDO_STATE:
      return HasRequiredInteger(params, "nodeId") &&
             params.FindList("forcedPseudoClasses") != nullptr;
    case SHAAR_DEVTOOLS_EMULATION_SET_TOUCH_EMULATION_ENABLED:
      return HasRequiredBoolean(params, "enabled");
    case SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_PAINT_RECTS:
    case SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_LAYOUT_SHIFT_REGIONS:
      return HasRequiredBoolean(params, "result");
    case SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_FPS_COUNTER:
      return HasRequiredBoolean(params, "show");
    case SHAAR_DEVTOOLS_NETWORK_SET_CACHE_DISABLED:
      return HasRequiredBoolean(params, "cacheDisabled");
    case SHAAR_DEVTOOLS_EMULATION_SET_IDLE_OVERRIDE:
      return HasRequiredBoolean(params, "isUserActive") &&
             HasRequiredBoolean(params, "isScreenUnlocked");
    case SHAAR_DEVTOOLS_EMULATION_CLEAR_IDLE_OVERRIDE:
      return true;
    case SHAAR_DEVTOOLS_DOM_DEBUGGER_GET_EVENT_LISTENERS:
      return HasRequiredString(params, "objectId");
    case SHAAR_DEVTOOLS_NETWORK_GET_COOKIES:
      return !params.Find("urls") || params.FindList("urls") != nullptr;
    case SHAAR_DEVTOOLS_NETWORK_SET_COOKIE:
      return HasRequiredString(params, "name") &&
             params.FindString("value") != nullptr &&
             (HasRequiredString(params, "url") ||
              HasRequiredString(params, "domain"));
    case SHAAR_DEVTOOLS_NETWORK_DELETE_COOKIES:
      return HasRequiredString(params, "name") &&
             (HasRequiredString(params, "url") ||
              HasRequiredString(params, "domain"));
    case SHAAR_DEVTOOLS_INPUT_DISPATCH_MOUSE_EVENT:
      return HasRequiredString(params, "type") &&
             HasNumericValue(params, "x") &&
             HasNumericValue(params, "y");
    case SHAAR_DEVTOOLS_INPUT_DISPATCH_KEY_EVENT:
      return HasRequiredString(params, "type");
    case SHAAR_DEVTOOLS_INPUT_INSERT_TEXT:
      return HasRequiredString(params, "text");
    case SHAAR_DEVTOOLS_DOM_SET_FILE_INPUT_FILES:
      return params.FindList("files") != nullptr &&
             HasRequiredInteger(params, "backendNodeId");
    case SHAAR_DEVTOOLS_DOM_FOCUS:
    case SHAAR_DEVTOOLS_DOM_SCROLL_INTO_VIEW_IF_NEEDED:
      return HasRequiredInteger(params, "nodeId") ||
             HasRequiredInteger(params, "backendNodeId");
    case SHAAR_DEVTOOLS_EMULATION_SET_FOCUS_EMULATION_ENABLED:
      return HasRequiredBoolean(params, "enabled");
    case SHAAR_DEVTOOLS_DOM_GET_NODE_FOR_LOCATION:
      return HasRequiredInteger(params, "x") && HasRequiredInteger(params, "y");
    default:
      return true;
  }
}

bool HasEmptyVersionedSchema(shaar_bytes args_json) {
  if (!args_json.data || args_json.size == 0 ||
      args_json.size > kMaxArgumentsBytes)
    return false;
  auto parsed = base::JSONReader::Read(
      std::string_view(args_json.data, args_json.size), base::JSON_PARSE_RFC);
  if (!parsed || !parsed->is_dict())
    return false;
  const auto& root = parsed->GetDict();
  return ExactKeys(root, {"schemaVersion"}) &&
         root.FindInt("schemaVersion") == 1;
}

// A target keeps its domains and remote object/node IDs for the lifetime of the
// inspected tab. HandleDevToolsOperation still validates scope and capability
// before every submission; this map is not an authorization cache.
// A synchronous CDP response must not call back into the app before Submit
// returns. Asynchronous responses already on UI need no extra task.
thread_local bool g_submitting_protocol_request = false;

void ReplyToProtocol(ReplyContext request, shaar_error_code code,
                     std::string payload, std::string message) {
  if (!g_submitting_protocol_request &&
      content::BrowserThread::CurrentlyOn(content::BrowserThread::UI)) {
    DeliverReply(request, code, std::move(payload), std::move(message));
    return;
  }
  Reply(request, code, std::move(payload), std::move(message));
}

std::string SuccessPayload(base::DictValue result) {
  base::DictValue wrapped;
  wrapped.Set("schemaVersion", 1);
  wrapped.Set("result", std::move(result));
  std::string output;
  base::JSONWriter::Write(base::Value(std::move(wrapped)), &output);
  return output;
}

class ProtocolClient;
auto& ProtocolClients() {
  static base::NoDestructor<std::map<content::DevToolsAgentHost*, ProtocolClient*>> clients;
  return *clients;
}

class ProtocolClient final : public content::DevToolsAgentHostClient {
 public:
  explicit ProtocolClient(scoped_refptr<content::DevToolsAgentHost> host)
      : host_(std::move(host)) {}

  bool Attach() {
    attached_ = host_->AttachClient(this);
    if (attached_ && HasDOMPanelLeaseForHost(host_.get()))
      EnableDOMForPanel();
    return attached_;
  }

  void EnableDOMForPanel() {
    if (!attached_ || dom_enabled_)
      return;
    dom_enabled_ = true;
    const std::string enable = R"({"id":-2,"method":"DOM.enable"})";
    host_->DispatchProtocolMessage(this, base::as_byte_span(enable));
  }

  ~ProtocolClient() override {
    if (attached_)
      host_->DetachClient(this);
  }

  bool Submit(ReplyContext request, base::DictValue command,
              std::string main_frame_id, base::ScopedClosureRunner visibility_lease) {
    if (command.FindInt("id") != static_cast<int>(request.request_id))
      return false;
    base::AutoReset<bool> submitting(&g_submitting_protocol_request, true);
    if (visibility_lease && (!pending_.empty() || parked_))
      return false;
    pending_.push_back({request, std::move(command), std::move(main_frame_id),
                        std::move(visibility_lease)});
    if (!active_)
      StartNext();
    return true;
  }

  void DispatchProtocolMessage(content::DevToolsAgentHost*,
                               base::span<const uint8_t> message) override {
    const std::string_view input(reinterpret_cast<const char*>(message.data()),
                                 message.size());
    auto parsed = base::JSONReader::Read(input, base::JSON_PARSE_RFC);
    if (!parsed || !parsed->is_dict()) {
      if (active_)
        Finish(SHAAR_CHROMIUM_ERROR, {}, "invalid protocol response");
      return;
    }
    auto& dict = parsed->GetDict();
    const auto* method = dict.FindString("method");
    if (method) {
      if (collecting_heap_snapshot_ && active_ &&
          *method == "HeapProfiler.addHeapSnapshotChunk") {
        TakeHeapSnapshotChunk(dict);
        return;
      }
      if (*method == "Fetch.requestPaused" || method->starts_with("DOM.")) {
        const auto* params = dict.FindDict("params");
        if (!params)
          return;
        if (*method == "Fetch.requestPaused") {
          HandleFetchPause(*params, message.size());
        } else {
          RouteProtocolPanelEvent(host_.get(), *method, *params, message.size());
        }
        return;
      }
      if (*method == "Runtime.executionContextsCleared") {
        contexts_.clear();
      } else if (*method == "Runtime.executionContextDestroyed") {
        const auto* params = dict.FindDict("params");
        const auto id = params ? params->FindInt("executionContextId") : std::nullopt;
        if (id)
          std::erase_if(contexts_, [id](const auto& item) { return item.second == *id; });
      } else if (*method == "Runtime.executionContextCreated") {
        const auto* params = dict.FindDict("params");
        const auto* context = params ? params->FindDict("context") : nullptr;
        const auto* aux = context ? context->FindDict("auxData") : nullptr;
        const auto* frame = aux ? aux->FindString("frameId") : nullptr;
        const auto id = context ? context->FindInt("id") : std::nullopt;
        if (frame && id && aux->FindBool("isDefault").value_or(false)) {
          contexts_[*frame] = *id;
          MaybeEvaluate();
        }
      }
      return;
    }
    if (CompleteParkedReply(dict))
      return;
    if (!active_)
      return;
    if (dict.FindInt("id") == -1) {
      if (dict.FindDict("error") && awaiting_context_)
        Finish(SHAAR_CHROMIUM_ERROR, {}, "Runtime.enable failed");
      return;
    }
    if (dict.FindInt("id") != static_cast<int>(pending_.front().request.request_id))
      return;
    if (const auto* error = dict.FindDict("error")) {
      const auto* detail = error->FindString("message");
      Finish(SHAAR_CHROMIUM_ERROR, {},
             detail && !detail->empty() ? *detail : "protocol command failed");
      return;
    }
    auto* result = dict.FindDict("result");
    if (!result) {
      Finish(SHAAR_CHROMIUM_ERROR, {}, "protocol response has no result");
      return;
    }
    if (collecting_heap_snapshot_) {
      std::string failure;
      if (!AttachHeapSnapshot(result, &failure)) {
        Finish(SHAAR_CHROMIUM_ERROR, {}, std::move(failure));
        return;
      }
    }
    Finish(SHAAR_OK, SuccessPayload(std::move(*result)), {});
  }

  void AgentHostClosed(content::DevToolsAgentHost*) override {
    attached_ = false;
    Close();
  }

  void Close() {
    if (closing_)
      return;
    closing_ = true;
    timer_.Stop();
    hold_timer_.Stop();
    ProtocolClients().erase(host_.get());
    if (parked_) {
      Pending held = std::move(*parked_);
      parked_.reset();
      held.visibility_lease.RunAndReset();
      Reply(held.request, SHAAR_NOT_FOUND, {}, "DevTools target closed");
    }
    auto pending = std::move(pending_);
    for (auto& request : pending) {
      request.visibility_lease.RunAndReset();
      Reply(request.request, SHAAR_NOT_FOUND, {}, "DevTools target closed");
    }
    delete this;
  }

 private:
  struct Pending {
    ReplyContext request;
    base::DictValue command;
    std::string main_frame_id;
    base::ScopedClosureRunner visibility_lease;
  };

  // Only the session that intercepted the request can resolve its ID. Never
  // strand a navigation if the panel is missing, full or stops responding.
  void HandleFetchPause(const base::DictValue& params, size_t size) {
    const auto* id = params.FindString("requestId");
    if (!id || id->empty())
      return;
    if (fetch_deadlines_.size() >= 128 ||
        !RouteProtocolPanelEvent(host_.get(), "Fetch.requestPaused", params, size)) {
      ContinueFetch(*id);
      return;
    }
    fetch_deadlines_[*id].Start(
        FROM_HERE, base::Seconds(15),
        base::BindOnce(&ProtocolClient::ContinueFetch, weak_factory_.GetWeakPtr(), *id));
  }

  void ContinueFetch(std::string id) {
    fetch_deadlines_.erase(id);
    base::DictValue params;
    params.Set("requestId", std::move(id));
    base::DictValue command;
    command.Set("id", -3);
    command.Set("method", "Fetch.continueRequest");
    command.Set("params", std::move(params));
    std::string json;
    if (base::JSONWriter::Write(command, &json))
      host_->DispatchProtocolMessage(this, base::as_byte_span(json));
  }

  void TakeHeapSnapshotChunk(const base::DictValue& event) {
    const base::DictValue* params = event.FindDict("params");
    const std::string* chunk = params ? params->FindString("chunk") : nullptr;
    if (!chunk) {
      Finish(SHAAR_CHROMIUM_ERROR, {}, "heap snapshot chunk is invalid");
      return;
    }
    if (chunk->size() > kMaxHeapSnapshotBytes ||
        heap_snapshot_chunks_.size() > kMaxHeapSnapshotBytes - chunk->size()) {
      Finish(SHAAR_CHROMIUM_ERROR, {}, "heap snapshot is too large");
      return;
    }
    heap_snapshot_chunks_.append(*chunk);
  }

  bool AttachHeapSnapshot(base::DictValue* result, std::string* failure) {
    if (heap_snapshot_chunks_.empty()) {
      *failure = "heap snapshot is empty";
      return false;
    }
    auto snapshot = base::JSONReader::Read(
        heap_snapshot_chunks_, base::JSON_PARSE_RFC);
    if (!snapshot || !snapshot->is_dict()) {
      *failure = "heap snapshot is invalid";
      return false;
    }
    result->Set("snapshot", std::move(*snapshot));
    return true;
  }

  void StartNext() {
    if (active_ || pending_.empty())
      return;
    active_ = true;
    auto& pending = pending_.front();
    const auto& command = pending.command;
    const auto* method = command.FindString("method");
    const auto* params = command.FindDict("params");
    if (method && method->starts_with("Fetch.")) {
      disabling_fetch_ = *method == "Fetch.disable";
      if (params) {
        if (const auto* id = params->FindString("requestId"))
          resolving_fetch_ = *id;
      }
    }
    awaiting_context_ = method && *method == "Runtime.evaluate" && params &&
        !params->Find("contextId") && !params->Find("uniqueContextId") &&
        !pending.main_frame_id.empty();
    collecting_heap_snapshot_ = method &&
        (*method == "HeapProfiler.takeHeapSnapshot" ||
         *method == "HeapProfiler.stopTrackingHeapObjects");
    heap_snapshot_chunks_.clear();
    base::TimeDelta timeout = base::Seconds(15);
    if (collecting_heap_snapshot_)
      timeout = base::Seconds(60);
    timer_.Start(FROM_HERE, timeout, this, &ProtocolClient::OnTimeout);
    if (awaiting_context_) {
      if (contexts_.contains(pending.main_frame_id)) {
        MaybeEvaluate();
      } else {
        const std::string enable = R"({"id":-1,"method":"Runtime.enable"})";
        host_->DispatchProtocolMessage(this, base::as_byte_span(enable));
      }
    } else {
      std::string json;
      if (!base::JSONWriter::Write(base::Value(std::move(pending.command)), &json)) {
        Finish(SHAAR_INVALID_ARGUMENT, {}, "could not serialize DevTools command");
        return;
      }
      host_->DispatchProtocolMessage(this, base::as_byte_span(json));
    }
  }

  void MaybeEvaluate() {
    if (!active_ || !awaiting_context_)
      return;
    auto& pending = pending_.front();
    const auto context = contexts_.find(pending.main_frame_id);
    if (context == contexts_.end())
      return;
    auto* params = pending.command.FindDict("params");
    params->Set("contextId", context->second);
    const bool hold =
        !parked_ && params->FindBool("awaitPromise").value_or(false);
    std::string json;
    if (!base::JSONWriter::Write(base::Value(std::move(pending.command)), &json)) {
      Finish(SHAAR_INVALID_ARGUMENT, {}, "could not serialize evaluation");
      return;
    }
    awaiting_context_ = false;
    base::WeakPtr<ProtocolClient> weak;
    if (hold) {
      ParkFront();
      weak = weak_factory_.GetWeakPtr();
    }
    host_->DispatchProtocolMessage(this, base::as_byte_span(json));
    if (!hold || !weak || active_ || pending_.empty())
      return;
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&ProtocolClient::StartNext, weak));
  }

  void ParkFront() {
    parked_ = std::move(pending_.front());
    pending_.pop_front();
    active_ = false;
    timer_.Stop();
    hold_timer_.Start(FROM_HERE, base::Seconds(35), this,
                      &ProtocolClient::OnHoldTimeout);
  }

  void OnHoldTimeout() {
    if (!parked_)
      return;
    CompleteParked(SHAAR_NOT_READY, {}, "DevTools protocol request timed out");
  }

  bool CompleteParkedReply(base::DictValue& dict) {
    if (!parked_)
      return false;
    const std::optional<int> id = dict.FindInt("id");
    if (!id || *id != static_cast<int>(parked_->request.request_id))
      return false;
    if (const auto* error = dict.FindDict("error")) {
      const auto* detail = error->FindString("message");
      CompleteParked(SHAAR_CHROMIUM_ERROR, {},
                     detail && !detail->empty() ? *detail
                                                : "protocol command failed");
      return true;
    }
    auto* result = dict.FindDict("result");
    if (!result) {
      CompleteParked(SHAAR_CHROMIUM_ERROR, {},
                     "protocol response has no result");
      return true;
    }
    CompleteParked(SHAAR_OK, SuccessPayload(std::move(*result)), {});
    return true;
  }

  void CompleteParked(shaar_error_code code, std::string payload,
                      std::string message) {
    if (!parked_)
      return;
    hold_timer_.Stop();
    Pending held = std::move(*parked_);
    parked_.reset();
    auto lease = std::move(held.visibility_lease);
    const ReplyContext request = held.request;
    const bool resume = !active_;
    auto weak = weak_factory_.GetWeakPtr();
    lease.RunAndReset();
    ReplyToProtocol(request, code, std::move(payload), std::move(message));
    if (!weak || !resume || active_ || pending_.empty())
      return;
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&ProtocolClient::StartNext, weak));
  }

  void OnTimeout() {
    Finish(SHAAR_NOT_READY, {}, awaiting_context_
               ? "main frame execution context timed out"
               : "DevTools protocol request timed out");
  }

  void Finish(shaar_error_code code, std::string payload, std::string message) {
    timer_.Stop();
    collecting_heap_snapshot_ = false;
    heap_snapshot_chunks_.clear();
    if (code == SHAAR_OK) {
      if (disabling_fetch_)
        fetch_deadlines_.clear();
      else if (!resolving_fetch_.empty())
        fetch_deadlines_.erase(resolving_fetch_);
    }
    resolving_fetch_.clear();
    disabling_fetch_ = false;
    const ReplyContext request = pending_.front().request;
    auto lease = std::move(pending_.front().visibility_lease);
    pending_.pop_front();
    active_ = false;
    awaiting_context_ = false;
    auto weak = weak_factory_.GetWeakPtr();
    lease.RunAndReset();
    ReplyToProtocol(request, code, std::move(payload), std::move(message));
    if (!weak || active_ || pending_.empty())
      return;
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&ProtocolClient::StartNext, weak));
  }

  scoped_refptr<content::DevToolsAgentHost> host_;
  std::deque<Pending> pending_;
  std::optional<Pending> parked_;
  std::map<std::string, int> contexts_;
  std::map<std::string, base::OneShotTimer> fetch_deadlines_;
  std::string resolving_fetch_;
  bool disabling_fetch_ = false;
  base::OneShotTimer timer_;
  base::OneShotTimer hold_timer_;
  bool closing_ = false;
  bool active_ = false;
  bool awaiting_context_ = false;
  bool attached_ = false;
  bool dom_enabled_ = false;
  bool collecting_heap_snapshot_ = false;
  std::string heap_snapshot_chunks_;
  base::WeakPtrFactory<ProtocolClient> weak_factory_{this};
};

class AutomationProtocolClient;
auto& AutomationProtocolClients() {
  static base::NoDestructor<
      std::map<content::DevToolsAgentHost*, AutomationProtocolClient*>>
      clients;
  return *clients;
}

auto& EphemeralAutomationClientCounts() {
  static base::NoDestructor<std::map<content::DevToolsAgentHost*, size_t>>
      counts;
  return *counts;
}

void DecrementEphemeralAutomationClientCount(content::DevToolsAgentHost* host) {
  auto& counts = EphemeralAutomationClientCounts();
  auto it = counts.find(host);
  if (it == counts.end())
    return;
  if (it->second <= 1) {
    counts.erase(it);
  } else {
    --it->second;
  }
}

// Dedicated CDP client for SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION. Kept isolated
// from ProtocolClients() so automation never shares Inspector/Developer session
// state, Runtime.enable contexts, heap snapshot state, or DOM panel event
// routing. Persistent sessions keep MayReadLocalFiles() and
// MayWriteLocalFiles() permanently false. Because Chromium's DOMHandler
// captures client->MayReadLocalFiles() during AttachSession() to authorize
// DOM.setFileInputFiles, command 85 uses an ephemeral single-request client
// that detaches asynchronously upon reply, timeout, or target close.
class AutomationProtocolClient final : public content::DevToolsAgentHostClient {
 public:
  AutomationProtocolClient(scoped_refptr<content::DevToolsAgentHost> host,
                           bool allow_file_input,
                           bool ephemeral)
      : host_(std::move(host)),
        allow_file_input_(allow_file_input),
        ephemeral_(ephemeral) {}

  ~AutomationProtocolClient() override {
    if (counted_ephemeral_) {
      counted_ephemeral_ = false;
      DecrementEphemeralAutomationClientCount(host_.get());
    }
    if (attached_) {
      attached_ = false;
      host_->DetachClient(this);
    }
  }

  bool Attach() {
    attached_ = host_->AttachClient(this);
    return attached_;
  }

  void MarkCountedEphemeral() { counted_ephemeral_ = true; }

  bool MayAttachToURL(const GURL& url, bool is_webui) override {
    return !is_webui && AutomationURLAllowed(url);
  }

  bool MayAttachToRenderFrameHost(content::RenderFrameHost* frame) override {
    if (!frame || frame->IsErrorDocument() || frame->GetWebUI() ||
        !frame->IsRenderFrameLive())
      return false;
    content::WebContents* contents =
        content::WebContents::FromRenderFrameHost(frame);
    if (!contents || contents != host_->GetWebContents())
      return false;
    const GURL& frame_url = frame->GetLastCommittedURL();
    if (!frame_url.is_empty() && !AutomationURLAllowed(frame_url))
      return false;
    return AutomationWebContentsAllowed(contents);
  }

  bool MayReadLocalFiles() override { return allow_file_input_; }

  bool MayWriteLocalFiles() override { return false; }

  bool Submit(ReplyContext request, base::DictValue command) {
    if (closing_ || retiring_ || pending_.size() >= kMaxAutomationPendingRequests)
      return false;
    if (ephemeral_ && (active_ || !pending_.empty()))
      return false;
    if (command.FindInt("id") != static_cast<int>(request.request_id))
      return false;
    base::AutoReset<bool> submitting(&g_submitting_protocol_request, true);
    std::optional<bool> focus;
    const auto* method = command.FindString("method");
    if (method && *method == "Emulation.setFocusEmulationEnabled") {
      const auto* params = command.FindDict("params");
      focus = params ? params->FindBool("enabled") : std::nullopt;
      if (!focus)
        return false;
    }
    std::string json;
    if (!base::JSONWriter::Write(command, &json))
      return false;
    idle_timer_.Stop();
    pending_.push_back({request, std::move(json), focus});
    if (!active_)
      StartNext();
    return true;
  }

  void DispatchProtocolMessage(content::DevToolsAgentHost*,
                               base::span<const uint8_t> message) override {
    if (closing_ || retiring_)
      return;
    const std::string_view input(reinterpret_cast<const char*>(message.data()),
                                 message.size());
    auto parsed = base::JSONReader::Read(input, base::JSON_PARSE_RFC);
    if (!parsed || !parsed->is_dict()) {
      if (active_ && !pending_.empty())
        Finish(SHAAR_CHROMIUM_ERROR, {}, "invalid protocol response");
      return;
    }
    auto& dict = parsed->GetDict();
    if (dict.FindString("method"))
      return;
    if (!active_ || pending_.empty())
      return;
    if (dict.FindInt("id") !=
        static_cast<int>(pending_.front().request.request_id))
      return;
    if (const auto* error = dict.FindDict("error")) {
      const auto* detail = error->FindString("message");
      Finish(SHAAR_CHROMIUM_ERROR, {},
             detail && !detail->empty() ? *detail : "protocol command failed");
      return;
    }
    auto* result = dict.FindDict("result");
    if (!result) {
      Finish(SHAAR_CHROMIUM_ERROR, {}, "protocol response has no result");
      return;
    }
    Finish(SHAAR_OK, SuccessPayload(std::move(*result)), {});
  }

  void AgentHostClosed(content::DevToolsAgentHost*) override {
    attached_ = false;
    Close();
  }

  void Close() {
    CloseWithError(SHAAR_NOT_FOUND, "DevTools target closed");
  }

 private:
  struct Pending {
    ReplyContext request;
    std::string json;
    std::optional<bool> focus;
  };

  void CloseWithError(shaar_error_code code, std::string message) {
    if (closing_)
      return;
    closing_ = true;
    active_ = false;
    timer_.Stop();
    if (counted_ephemeral_) {
      counted_ephemeral_ = false;
      DecrementEphemeralAutomationClientCount(host_.get());
    } else if (!ephemeral_) {
      auto it = AutomationProtocolClients().find(host_.get());
      if (it != AutomationProtocolClients().end() && it->second == this)
        AutomationProtocolClients().erase(it);
    }
    if (attached_) {
      attached_ = false;
      host_->DetachClient(this);
    }
    auto pending = std::move(pending_);
    for (auto& request : pending) {
      Reply(request.request, code, {}, message);
    }
    delete this;
  }

  void StartNext() {
    if (closing_ || retiring_ || active_ || pending_.empty())
      return;
    if (!AutomationWebContentsAllowed(host_->GetWebContents())) {
      CloseWithError(
          SHAAR_POLICY_BLOCKED,
          "DevTools automation requires a committed http or https page");
      return;
    }
    active_ = true;
    // Check at the head of the queue, after any earlier disable or failure.
    if (pending_.front().focus == true && focus_emulated_) {
      Finish(SHAAR_OK, SuccessPayload(base::DictValue()), {});
      return;
    }
    timer_.Start(FROM_HERE, base::Seconds(15), this,
                 &AutomationProtocolClient::OnTimeout);
    const std::string json = std::move(pending_.front().json);
    host_->DispatchProtocolMessage(this, base::as_byte_span(json));
  }

  void OnTimeout() {
    if (closing_ || retiring_ || !active_ || pending_.empty())
      return;
    Finish(SHAAR_NOT_READY, {}, "DevTools automation request timed out");
  }

  void Finish(shaar_error_code code, std::string payload, std::string message) {
    if (closing_ || retiring_ || pending_.empty())
      return;
    timer_.Stop();
    const ReplyContext request = pending_.front().request;
    if (const auto focus = pending_.front().focus) {
      focus_emulated_ = code == SHAAR_OK && *focus;
      // A timed-out enable may still have taken effect in Chromium.
      focus_cleanup_needed_ = code != SHAAR_OK;
    }
    pending_.pop_front();
    active_ = false;
    auto weak = weak_factory_.GetWeakPtr();
    ReplyToProtocol(request, code, std::move(payload), std::move(message));
    if (!weak || closing_)
      return;
    if (ephemeral_) {
      retiring_ = true;
      base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
          FROM_HERE, base::BindOnce(&AutomationProtocolClient::Close, weak));
      return;
    }
    if (active_)
      return;
    if (pending_.empty()) {
      if (!focus_emulated_ && !focus_cleanup_needed_)
        return;
      idle_timer_.Start(FROM_HERE, kAutomationIdleLimit, this,
                        &AutomationProtocolClient::StopFocusEmulation);
      return;
    }
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE,
        base::BindOnce(&AutomationProtocolClient::StartNext, weak));
  }

  // Focus emulation makes Chromium count the page as captured, so a page in the
  // background keeps drawing. Ends that for an app that went silent. Has no
  // effect when focus emulation is off. ID 0 belongs to no request, so the
  // answer is ignored.
  void StopFocusEmulation() {
    focus_emulated_ = false;
    focus_cleanup_needed_ = false;
    static constexpr std::string_view kRequest =
        R"json({"id":0,"method":"Emulation.setFocusEmulationEnabled","params":{"enabled":false}})json";
    host_->DispatchProtocolMessage(this, base::as_byte_span(kRequest));
  }

  scoped_refptr<content::DevToolsAgentHost> host_;
  const bool allow_file_input_;
  const bool ephemeral_;
  std::deque<Pending> pending_;
  base::OneShotTimer timer_;
  base::OneShotTimer idle_timer_;
  bool closing_ = false;
  bool retiring_ = false;
  bool focus_emulated_ = false;
  bool focus_cleanup_needed_ = false;
  bool active_ = false;
  bool attached_ = false;
  bool counted_ephemeral_ = false;
  base::WeakPtrFactory<AutomationProtocolClient> weak_factory_{this};
};

bool KnownDevToolsCommand(int id) {
  return id >= 1 && id <= SHAAR_DEVTOOLS_PAGE_GET_ANNOTATED_PAGE_CONTENT;
}

struct DecodedOperation {
  shaar_devtools_capability capability;
  shaar_devtools_command command;
  base::DictValue protocol;
  bool probe_visible = false;
};

shaar_error_code DecodeOperation(shaar_bytes args_json,
                                 shaar_request_id request_id,
                                 shaar_engine* engine,
                                 DecodedOperation* decoded,
                                 std::string* reason) {
  if (!request_id || request_id > static_cast<uint64_t>(INT_MAX)) {
    *reason = "invalid DevTools request ID";
    return SHAAR_INVALID_ARGUMENT;
  }
  if (!args_json.data || args_json.size == 0 || args_json.size > kMaxArgumentsBytes) {
    *reason = "invalid DevTools arguments";
    return SHAAR_INVALID_ARGUMENT;
  }
  auto parsed = base::JSONReader::Read(
      std::string_view(args_json.data, args_json.size), base::JSON_PARSE_RFC);
  if (!parsed || !parsed->is_dict()) {
    *reason = "invalid DevTools JSON";
    return SHAAR_INVALID_ARGUMENT;
  }
  auto& root = parsed->GetDict();
  decoded->probe_visible = root.contains("probeVisibleForRenderer");
  if (engine && (decoded->probe_visible || root.contains("probeQuitDialogCancellation")) &&
      !shaar::lifecycle::HasOwnedProbeRoot(engine)) {
    *reason = "DevTools test command requires an owned probe root";
    return SHAAR_POLICY_BLOCKED;
  }
  if (!(ExactKeys(root, {"schemaVersion", "capability", "command", "params"}) ||
        ExactKeys(root, {"schemaVersion", "capability", "command", "params",
                         "probeVisibleForRenderer"}) ||
        ExactKeys(root, {"schemaVersion", "capability", "command", "params",
                         "probeQuitDialogCancellation"})) ||
      root.FindInt("schemaVersion") != 1 ||
      !root.FindInt("capability") || !root.FindInt("command") ||
      !root.FindDict("params")) {
    *reason = "invalid DevTools call schema";
    return SHAAR_INVALID_ARGUMENT;
  }
  const int cap = *root.FindInt("capability");
  const int id = *root.FindInt("command");
  if ((cap != kInspector && cap != kDeveloper && cap != kAutomation) ||
      !KnownDevToolsCommand(id)) {
    *reason = "unknown DevTools capability or command";
    return SHAAR_INVALID_ARGUMENT;
  }
  decoded->capability = static_cast<shaar_devtools_capability>(cap);
  decoded->command = static_cast<shaar_devtools_command>(id);
  const char* method = ProtocolMethod(decoded->capability, decoded->command);
  if (!method) {
    *reason = "DevTools command is not allowed for this capability";
    return SHAAR_UNSUPPORTED_CAPABILITY;
  }
  auto* params = root.FindDict("params");
  if (id == SHAAR_DEVTOOLS_PAGE_HANDLE_JAVASCRIPT_DIALOG ||
      root.contains("probeQuitDialogCancellation")) {
    const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
    if (!testing || std::strcmp(testing, "1") != 0) {
      *reason = "quit dialog cancellation probe requires testing mode";
      return SHAAR_POLICY_BLOCKED;
    }
    if (id != SHAAR_DEVTOOLS_PAGE_HANDLE_JAVASCRIPT_DIALOG ||
        cap != kDeveloper ||
        root.FindBool("probeQuitDialogCancellation") != true ||
        params->size() != 1 ||
        params->FindBool("accept") != false) {
      *reason = "invalid quit dialog cancellation probe";
      return SHAAR_INVALID_ARGUMENT;
    }
  }
  if (!ValidateParams(decoded->command, *params) ||
      (decoded->capability == SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION &&
       !ValidateAutomationParams(decoded->command, *params))) {
    *reason = "DevTools command parameters are invalid";
    return SHAAR_INVALID_ARGUMENT;
  }
  if (!HasRequiredFields(decoded->command, *params)) {
    *reason = "DevTools command is missing required parameters";
    return SHAAR_INVALID_ARGUMENT;
  }
  if (root.contains("probeVisibleForRenderer")) {
    const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
    if (!testing || std::strcmp(testing, "1") != 0) {
      *reason = "renderer visibility probe requires testing mode";
      return SHAAR_POLICY_BLOCKED;
    }
    if (root.FindBool("probeVisibleForRenderer") != true ||
        cap != kDeveloper || id != SHAAR_DEVTOOLS_RUNTIME_EVALUATE ||
        params->FindBool("awaitPromise") != true ||
        params->FindBool("returnByValue") != true) {
      *reason = "invalid renderer visibility probe";
      return SHAAR_INVALID_ARGUMENT;
    }
  }
  if (decoded->command == SHAAR_DEVTOOLS_ACCESSIBILITY_GET_FULL_AX_TREE &&
      !params->Find("depth")) {
    params->Set("depth", 64);
  }
  decoded->protocol.Set("id", static_cast<int>(request_id));
  decoded->protocol.Set("method", method);
  decoded->protocol.Set("params", std::move(*params));
  return SHAAR_OK;
}

}  // namespace

namespace {

struct ProbeCaptureLeaseRegistry {
  uint64_t next_id = 1;
  std::map<uint64_t, base::WeakPtr<content::WebContents>> leases;
};

ProbeCaptureLeaseRegistry& GetProbeCaptureLeaseRegistry() {
  static base::NoDestructor<ProbeCaptureLeaseRegistry> registry;
  return *registry;
}

std::optional<uint64_t> RegisterProbeCaptureLease(
    content::WebContents* contents) {
  auto& registry = GetProbeCaptureLeaseRegistry();
  for (auto it = registry.leases.begin(); it != registry.leases.end();) {
    if (!it->second)
      it = registry.leases.erase(it);
    else {
      if (it->second.get() == contents)
        return std::nullopt;
      ++it;
    }
  }
  const uint64_t lease_id = registry.next_id++;
  registry.leases.emplace(lease_id, contents->GetWeakPtr());
  return lease_id;
}

void ReleaseProbeCaptureLease(uint64_t lease_id) {
  GetProbeCaptureLeaseRegistry().leases.erase(lease_id);
}

}  // namespace

base::ScopedClosureRunner StartHiddenProbeCapture(content::WebContents* contents) {
  auto lease_id = RegisterProbeCaptureLease(contents);
  if (!lease_id)
    return {};
  const content::Visibility original_visibility = contents->GetVisibility();
  auto weak_contents = contents->GetWeakPtr();
  auto capturer = contents->IncrementCapturerCount(
      gfx::Size(), /*stay_hidden=*/true, /*stay_awake=*/true,
      /*is_activity=*/false);
  if (auto hold = shaar::windows_tabs::HoldPageVisible(weak_contents.get())) {
    return base::ScopedClosureRunner(base::BindOnce(
        [](uint64_t lease_id, base::ScopedClosureRunner hold,
           base::ScopedClosureRunner capturer) {
          hold.RunAndReset();
          capturer.RunAndReset();
          ReleaseProbeCaptureLease(lease_id);
        },
        *lease_id, std::move(hold), std::move(capturer)));
  }
  // Shaar does not present this page, for example an extension popup.
  // UpdateWebContentsVisibility handles the first shown transition even when
  // GetVisibility() already reports VISIBLE for a never-shown WebContents.
  if (weak_contents)
    weak_contents->UpdateWebContentsVisibility(content::Visibility::VISIBLE);
  return base::ScopedClosureRunner(base::BindOnce(
      [](uint64_t lease_id,
         base::WeakPtr<content::WebContents> weak_contents,
         content::Visibility visibility,
         base::ScopedClosureRunner capturer) {
        if (weak_contents && visibility != content::Visibility::VISIBLE &&
            weak_contents->GetVisibility() == content::Visibility::VISIBLE)
          weak_contents->UpdateWebContentsVisibility(visibility);
        capturer.RunAndReset();
        ReleaseProbeCaptureLease(lease_id);
      },
      *lease_id, std::move(weak_contents), original_visibility,
      std::move(capturer)));
}

void BindRuntimeServices() {
  shaar::SetDevToolsRuntimeServices(&g_runtime_services);
}

namespace {
struct PendingNodeFrontend {
  uint64_t id;
  Profile* profile;
  std::string url;
  scoped_refptr<content::DevToolsAgentHost> host;
};

std::vector<PendingNodeFrontend>& PendingNodeFrontends() {
  static base::NoDestructor<std::vector<PendingNodeFrontend>> pending;
  return *pending;
}
uint64_t next_pending_node_frontend_id = 0;
}  // namespace

bool RequestNodeFrontend(Profile* profile,
                         content::WebContents* source,
                         const GURL& url,
                         scoped_refptr<content::DevToolsAgentHost> host) {
  if (!profile || !host || !url.is_valid() ||
      !url.SchemeIs("devtools"))
    return false;
  auto& pending = PendingNodeFrontends();
  const uint64_t id = ++next_pending_node_frontend_id;
  pending.push_back({id, profile, url.spec(), std::move(host)});
  if (shaar::windows_tabs::RouteDevToolsOpenURL(source, profile, url)) {
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE, base::BindOnce([](uint64_t expired_id) {
          std::erase_if(PendingNodeFrontends(),
                        [expired_id](const PendingNodeFrontend& entry) {
                          return entry.id == expired_id;
                        });
        }, id), base::Seconds(15));
    return true;
  }
  std::erase_if(PendingNodeFrontends(),
                [id](const PendingNodeFrontend& entry) {
                  return entry.id == id;
                });
  return false;
}

bool HasPendingNodeFrontend(Profile* profile, const GURL& url) {
  const auto& pending = PendingNodeFrontends();
  return std::ranges::any_of(pending, [&](const PendingNodeFrontend& entry) {
    return entry.profile == profile && entry.url == url.spec();
  });
}

bool OpenPendingNodeFrontend(content::WebContents* contents,
                             Profile* profile,
                             const GURL& url) {
  if (!contents || !profile)
    return false;
  auto& pending = PendingNodeFrontends();
  auto found = std::ranges::find_if(pending, [&](const PendingNodeFrontend& e) {
    return e.profile == profile && e.url == url.spec();
  });
  if (found == pending.end())
    return false;
  PendingNodeFrontend entry = std::move(*found);
  pending.erase(found);
  content::NavigationController::LoadURLParams params(url);
  params.transition_type = ui::PAGE_TRANSITION_AUTO_TOPLEVEL;
  contents->GetController().LoadURLWithParams(params);
  DevToolsUIBindings* bindings = DevToolsUIBindings::ForWebContents(contents);
  if (!bindings)
    return false;
  bindings->AttachTo(entry.host);
  return true;
}

bool StartProtocolRequest(scoped_refptr<content::DevToolsAgentHost> host,
                          shaar_request_id request_id,
                          shaar_reply_fn reply,
                          void* reply_context,
                          base::DictValue command,
                          std::string main_frame_id,
                          base::ScopedClosureRunner visibility_lease) {
  if (!host)
    return false;
  auto it = ProtocolClients().find(host.get());
  ProtocolClient* client = it == ProtocolClients().end() ? nullptr : it->second;
  if (!client) {
    client = new ProtocolClient(host);
    if (!client->Attach()) {
      delete client;
      return false;
    }
    ProtocolClients()[host.get()] = client;
  }
  return client->Submit({request_id, reply, reply_context}, std::move(command),
                         std::move(main_frame_id), std::move(visibility_lease));
}

void EnableProtocolDOMForPanel(content::DevToolsAgentHost* host) {
  auto found = ProtocolClients().find(host);
  if (found != ProtocolClients().end())
    found->second->EnableDOMForPanel();
}

void CloseProtocolSessionForTesting(content::DevToolsAgentHost* host) {
  const auto it = ProtocolClients().find(host);
  if (it != ProtocolClients().end())
    it->second->Close();
}

bool StartAutomationProtocolRequest(
    scoped_refptr<content::DevToolsAgentHost> host,
    shaar_request_id request_id,
    shaar_reply_fn reply,
    void* reply_context,
    base::DictValue command,
    bool allow_file_input) {
  if (!host)
    return false;
  if (allow_file_input) {
    auto& counts = EphemeralAutomationClientCounts();
    const auto existing = counts.find(host.get());
    if (existing != counts.end() &&
        existing->second >= kMaxAutomationEphemeralClientsPerHost) {
      return false;
    }
    auto* client = new AutomationProtocolClient(
        host, /*allow_file_input=*/true, /*ephemeral=*/true);
    if (!client->Attach()) {
      delete client;
      return false;
    }
    ++counts[host.get()];
    client->MarkCountedEphemeral();
    if (!client->Submit({request_id, reply, reply_context}, std::move(command))) {
      client->Close();
      return false;
    }
    return true;
  }
  auto it = AutomationProtocolClients().find(host.get());
  AutomationProtocolClient* client =
      it == AutomationProtocolClients().end() ? nullptr : it->second;
  bool created = false;
  if (!client) {
    client = new AutomationProtocolClient(
        host, /*allow_file_input=*/false, /*ephemeral=*/false);
    if (!client->Attach()) {
      delete client;
      return false;
    }
    AutomationProtocolClients()[host.get()] = client;
    created = true;
  }
  if (!client->Submit({request_id, reply, reply_context}, std::move(command))) {
    if (created)
      client->Close();
    return false;
  }
  return true;
}

void CloseAutomationProtocolSessionForTesting(content::DevToolsAgentHost* host) {
  const auto it = AutomationProtocolClients().find(host);
  if (it != AutomationProtocolClients().end())
    it->second->Close();
}

const char* ProtocolMethod(shaar_devtools_capability capability,
                           shaar_devtools_command command) {
  for (const auto& entry : kCommands) {
    if (entry.command != command)
      continue;
    if ((capability == SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR && entry.inspector) ||
        (capability == SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER && entry.developer) ||
        (capability == SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION && entry.automation))
      return entry.method;
  }
  return nullptr;
}

bool AutomationURLAllowed(const GURL& url) {
  return url.is_valid() && url.SchemeIsHTTPOrHTTPS() && url.has_host() &&
         !url.has_username() && !url.has_password();
}

bool AutomationFileInputPathAllowed(const std::string& path,
                                    content::WebContents* contents) {
  if (!ValidAutomationFilePath(path))
    return false;
  struct stat st {};
  if (lstat(path.c_str(), &st) != 0 || !S_ISREG(st.st_mode))
    return false;
  const std::optional<std::string> canonical = ResolveCanonicalPath(path);
  if (!canonical || *canonical != path)
    return false;
  const base::FilePath candidate = base::FilePath::FromUTF8Unsafe(*canonical);
  if (PathIsSameOrUnder(candidate, base::FilePath("/dev")) ||
      PathIsSameOrUnder(candidate, base::FilePath("/private/dev"))) {
    return false;
  }
  base::FilePath user_data_dir;
  if (base::PathService::Get(chrome::DIR_USER_DATA, &user_data_dir) &&
      !user_data_dir.empty()) {
    if (PathIsSameOrUnder(candidate, user_data_dir))
      return false;
    if (const auto canonical_root =
            ResolveCanonicalPath(user_data_dir.AsUTF8Unsafe());
        canonical_root &&
        PathIsSameOrUnder(candidate,
                          base::FilePath::FromUTF8Unsafe(*canonical_root))) {
      return false;
    }
  }
  if (contents && contents->GetBrowserContext()) {
    const base::FilePath profile_dir = contents->GetBrowserContext()->GetPath();
    if (!profile_dir.empty()) {
      if (PathIsSameOrUnder(candidate, profile_dir))
        return false;
      if (const auto canonical_profile =
              ResolveCanonicalPath(profile_dir.AsUTF8Unsafe());
          canonical_profile &&
          PathIsSameOrUnder(
              candidate, base::FilePath::FromUTF8Unsafe(*canonical_profile))) {
        return false;
      }
    }
  }
  return true;
}

bool IsValidTargetIdentity(shaar_scope scope,
                           std::string_view registered_tab_id,
                           const DevToolsTargetIdentity& identity) {
  if ((scope.profile == nullptr) == (scope.private_session == nullptr) ||
      identity.profile_id.empty() || identity.window_id.empty() ||
      identity.tab_id.empty() || identity.tab_id != registered_tab_id)
    return false;
  if (identity.profile_id.find('\0') != std::string::npos ||
      identity.session_id.find('\0') != std::string::npos ||
      identity.window_id.find('\0') != std::string::npos ||
      identity.tab_id.find('\0') != std::string::npos)
    return false;
  return scope.private_session ? !identity.session_id.empty()
                               : identity.session_id.empty();
}

bool PolicyAllowsOperation(DevToolsRuntimeServices* runtime,
                           shaar_engine* engine,
                           shaar_scope scope,
                           content::WebContents* contents,
                           shaar_operation operation,
                           int capability) {
  if (!runtime || !engine || !contents)
    return false;
  switch (operation) {
    case SHAAR_OP_DEVTOOLS_CALL:
    case SHAAR_OP_DEVTOOLS_UI_SHOW:
    case SHAAR_OP_DEVTOOLS_UI_CLOSE:
    case SHAAR_OP_DEVTOOLS_UI_STATE:
    case SHAAR_OP_DEVTOOLS_PANEL_OPEN:
    case SHAAR_OP_DEVTOOLS_PANEL_CLOSE:
    case SHAAR_OP_DEVTOOLS_PANEL_GET_RESPONSE_BODY:
    case SHAAR_OP_DEVTOOLS_PANEL_NETWORK_RULES:
    case SHAAR_OP_DEVTOOLS_PANEL_PHASE2_COMMAND:
    case SHAAR_OP_DEVTOOLS_PANEL_SCREENCAST:
    case SHAAR_OP_DEVTOOLS_VIEWPORT_OPEN:
    case SHAAR_OP_DEVTOOLS_VIEWPORT_CLOSE:
    case SHAAR_OP_DEVTOOLS_VIEWPORT_ADD:
    case SHAAR_OP_DEVTOOLS_VIEWPORT_REMOVE:
    case SHAAR_OP_DEVTOOLS_VIEWPORT_ACTION:
    case SHAAR_OP_DEVTOOLS_VIEWPORT_FRAME:
      break;
    case SHAAR_OP_DEVTOOLS_UI_SET_DOCK:
    case SHAAR_OP_DEVTOOLS_CONTROL_ENABLE:
    case SHAAR_OP_DEVTOOLS_CONTROL_DISABLE:
    case SHAAR_OP_DEVTOOLS_CONTROL_STATUS:
    default:
      return false;
  }
  const bool panel_operation =
      operation == SHAAR_OP_DEVTOOLS_PANEL_NETWORK_RULES ||
      operation == SHAAR_OP_DEVTOOLS_PANEL_OPEN ||
      operation == SHAAR_OP_DEVTOOLS_PANEL_CLOSE ||
      operation == SHAAR_OP_DEVTOOLS_PANEL_GET_RESPONSE_BODY ||
      operation == SHAAR_OP_DEVTOOLS_PANEL_PHASE2_COMMAND ||
      operation == SHAAR_OP_DEVTOOLS_PANEL_SCREENCAST ||
      operation == SHAAR_OP_DEVTOOLS_VIEWPORT_OPEN ||
      operation == SHAAR_OP_DEVTOOLS_VIEWPORT_CLOSE ||
      operation == SHAAR_OP_DEVTOOLS_VIEWPORT_ADD ||
      operation == SHAAR_OP_DEVTOOLS_VIEWPORT_REMOVE ||
      operation == SHAAR_OP_DEVTOOLS_VIEWPORT_ACTION ||
      operation == SHAAR_OP_DEVTOOLS_VIEWPORT_FRAME;
  if ((operation == SHAAR_OP_DEVTOOLS_CALL && capability != kInspector &&
       capability != kDeveloper && capability != kAutomation) ||
      (panel_operation && capability != kPanel) ||
      (!panel_operation && operation != SHAAR_OP_DEVTOOLS_CALL && capability != 0))
    return false;
  if (operation == SHAAR_OP_DEVTOOLS_CALL && capability == kAutomation &&
      scope.private_session != nullptr)
    return false;
  return runtime->IsOperationAllowed(engine, scope, contents, operation,
                                     capability);
}

shaar_error_code EncodeProtocolRequest(shaar_bytes args_json,
                                       shaar_request_id request_id,
                                       std::string* request_json,
                                       std::string* reason) {
  if (!request_json || !reason)
    return SHAAR_INVALID_ARGUMENT;
  DecodedOperation decoded;
  const auto status = DecodeOperation(args_json, request_id, nullptr, &decoded, reason);
  if (status != SHAAR_OK)
    return status;
  if (!base::JSONWriter::Write(decoded.protocol, request_json)) {
    *reason = "could not serialize DevTools command";
    return SHAAR_INVALID_ARGUMENT;
  }
  return SHAAR_OK;
}

bool IsProtocolPageTargetFor(content::WebContents* contents,
                             content::DevToolsAgentHost* host) {
  return contents && host &&
         host->GetType() == content::DevToolsAgentHost::kTypePage &&
         host->GetWebContents() == contents;
}
scoped_refptr<content::DevToolsAgentHost> ProtocolAgentHostFor(
    content::WebContents* contents) {
  if (!contents)
    return nullptr;
  // A tab target accepts Target/Tracing but not Runtime or Page methods.
  auto host = content::DevToolsAgentHost::GetOrCreateFor(contents);
  return IsProtocolPageTargetFor(contents, host.get()) ? host : nullptr;
}

bool ParseProbeClickArguments(shaar_bytes args_json,
                              int* x,
                              int* y,
                              std::string* element_id) {
  if (!x || !y || !element_id || !args_json.data || args_json.size == 0 ||
      args_json.size > 256)
    return false;
  auto value = base::JSONReader::Read(
      std::string_view(args_json.data, args_json.size), base::JSON_PARSE_RFC);
  if (!value || !value->is_dict() ||
      value->GetDict().FindInt("schemaVersion") != 1)
    return false;
  const auto& dict = value->GetDict();
  const std::string* requested_element = dict.FindString("elementID");
  if (requested_element && ExactKeys(dict, {"schemaVersion", "elementID"})) {
    if (requested_element->empty() || requested_element->size() > 128)
      return false;
    for (const char character : *requested_element) {
      if (!((character >= 'a' && character <= 'z') ||
            (character >= 'A' && character <= 'Z') ||
            (character >= '0' && character <= '9') || character == '_' ||
            character == '-'))
        return false;
    }
    *x = 0;
    *y = 0;
    *element_id = *requested_element;
    return true;
  }
  if (!ExactKeys(dict, {"schemaVersion", "x", "y"}))
    return false;
  auto point_x = dict.FindInt("x");
  auto point_y = dict.FindInt("y");
  if (!point_x || !point_y || *point_x < 0 || *point_y < 0 ||
      *point_x >= 8192 || *point_y >= 8192)
    return false;
  *x = *point_x;
  *y = *point_y;
  element_id->clear();
  return true;
}

bool ParseProbeScrollArguments(shaar_bytes args_json,
                               std::string* element_id) {
  int x = 0;
  int y = 0;
  return element_id &&
         ParseProbeClickArguments(args_json, &x, &y, element_id) &&
         !element_id->empty();
}

bool ParseProbeTextArguments(shaar_bytes args_json,
                             std::string* element_id,
                             std::string* text) {
  if (!element_id || !text || !args_json.data || args_json.size == 0 ||
      args_json.size > 512)
    return false;
  auto value = base::JSONReader::Read(
      std::string_view(args_json.data, args_json.size), base::JSON_PARSE_RFC);
  if (!value || !value->is_dict() ||
      !ExactKeys(value->GetDict(), {"schemaVersion", "elementID", "text"}) ||
      value->GetDict().FindInt("schemaVersion") != 1)
    return false;
  const std::string* requested_element = value->GetDict().FindString("elementID");
  const std::string* requested_text = value->GetDict().FindString("text");
  static constexpr std::string_view kAllowedFields[] = {
      "username", "password", "card-name", "card-number", "card-exp-month",
      "card-exp-year", "address-name", "address-street", "address-city",
      "address-region", "address-postal", "address-country", "address-email"};
  if (!requested_element || !requested_text || requested_text->empty() ||
      requested_text->size() > 64 ||
      std::find(std::begin(kAllowedFields), std::end(kAllowedFields),
                *requested_element) == std::end(kAllowedFields) ||
      requested_text->find_first_of("\r\n\t") != std::string::npos)
    return false;
  *element_id = *requested_element;
  *text = *requested_text;
  return true;
}

bool ParseNodeProbePort(shaar_bytes args_json, int* port) {
  if (!port || !args_json.data || args_json.size > 128)
    return false;
  auto value = base::JSONReader::Read(
      std::string_view(args_json.data, args_json.size), base::JSON_PARSE_RFC);
  if (!value || !value->is_dict() ||
      !ExactKeys(value->GetDict(), {"schemaVersion", "nodeInspectPort"}) ||
      value->GetDict().FindInt("schemaVersion") != 1)
    return false;
  auto value_port = value->GetDict().FindInt("nodeInspectPort");
  if (!value_port || *value_port < 1 || *value_port > 65535)
    return false;
  *port = *value_port;
  return true;
}

bool ParseProbePopupArguments(shaar_bytes args_json, bool evaluate,
                              std::string* popup_id, std::string* expression) {
  if (!popup_id || (evaluate && !expression) || !args_json.data ||
      args_json.size == 0 || args_json.size > 16384)
    return false;
  auto value = base::JSONReader::Read(
      std::string_view(args_json.data, args_json.size), base::JSON_PARSE_RFC);
  if (!value || !value->is_dict() ||
      value->GetDict().FindInt("schemaVersion") != 1)
    return false;
  const auto& dict = value->GetDict();
  if (evaluate ? !ExactKeys(dict, {"schemaVersion", "popupId", "expression"})
               : !ExactKeys(dict, {"schemaVersion", "popupId"}))
    return false;
  const std::string* id = dict.FindString("popupId");
  if (!id || id->size() != 36)
    return false;
  for (size_t i = 0; i < id->size(); ++i) {
    const char c = (*id)[i];
    if (i == 8 || i == 13 || i == 18 || i == 23) {
      if (c != '-') return false;
    } else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) {
      return false;
    }
  }
  *popup_id = *id;
  if (!evaluate)
    return true;
  const std::string* script = dict.FindString("expression");
  if (!script || script->empty() || script->size() > 8192)
    return false;
  *expression = *script;
  return true;
}

bool ParseProbeFrontendArguments(shaar_bytes args_json, std::string* expression) {
  if (!args_json.data || args_json.size == 0 || args_json.size > 16384)
    return false;
  auto value = base::JSONReader::Read(
      std::string_view(args_json.data, args_json.size), base::JSON_PARSE_RFC);
  if (!value || !value->is_dict() ||
      value->GetDict().FindInt("schemaVersion") != 1)
    return false;
  const auto& dict = value->GetDict();
  if (!expression)
    return ExactKeys(dict, {"schemaVersion"});
  if (!ExactKeys(dict, {"schemaVersion", "expression"}))
    return false;
  const std::string* script = dict.FindString("expression");
  if (!script || script->empty() || script->size() > 8192)
    return false;
  *expression = *script;
  return true;
}

bool ParseProbePopupClickArguments(shaar_bytes args_json,
                                   std::string* popup_id,
                                   std::string* element_id) {
  if (!popup_id || !element_id || !args_json.data || args_json.size == 0 ||
      args_json.size > 256)
    return false;
  auto value = base::JSONReader::Read(
      std::string_view(args_json.data, args_json.size), base::JSON_PARSE_RFC);
  if (!value || !value->is_dict() ||
      !ExactKeys(value->GetDict(), {"schemaVersion", "popupId", "elementID"}) ||
      value->GetDict().FindInt("schemaVersion") != 1)
    return false;
  const std::string* id = value->GetDict().FindString("popupId");
  const std::string* element = value->GetDict().FindString("elementID");
  if (!id || id->size() != 36 || !element || *element != "engine-window-create")
    return false;
  for (size_t i = 0; i < id->size(); ++i) {
    const char c = (*id)[i];
    if (i == 8 || i == 13 || i == 18 || i == 23) {
      if (c != '-') return false;
    } else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) {
      return false;
    }
  }
  *popup_id = *id;
  *element_id = *element;
  return true;
}

bool ProbeWindowAllowed(bool testing, bool owned_root, bool selected,
                       bool never_shown, const GURL& url) {
  return testing && owned_root && selected && never_shown &&
         url.SchemeIs("http") &&
         (url.host() == "127.0.0.1" || url.host() == "localhost");
}

bool TrustedInputProbeWindowAllowed(bool testing, bool owned_root,
                                    bool selected, bool never_shown,
                                    bool transparent_verification_host,
                                    const GURL& url) {
  return ProbeWindowAllowed(testing, owned_root, selected,
                            never_shown || transparent_verification_host, url);
}

bool TrustedWebStoreClickAllowed(bool testing, bool owned_root,
                                 bool selected, bool never_shown,
                                 const GURL& url, std::string_view element_id) {
  return testing && owned_root && selected && never_shown &&
         element_id == "webstore-add-to-chrome" && url.SchemeIs("https") &&
         url.host() == "chromewebstore.google.com" &&
         url.EffectiveIntPort() == 443;
}

bool MapTrustedWebStorePoint(int css_x, int css_y,
                             int viewport_width, int viewport_height,
                             int widget_width, int widget_height,
                             int* widget_x, int* widget_y) {
  if (!widget_x || !widget_y || viewport_width <= 0 || viewport_height <= 0 ||
      widget_width <= 0 || widget_height <= 0 || css_x < 0 || css_y < 0 ||
      css_x >= viewport_width || css_y >= viewport_height)
    return false;
  const int64_t mapped_x =
      (int64_t{css_x} * widget_width + viewport_width / 2) / viewport_width;
  const int64_t mapped_y =
      (int64_t{css_y} * widget_height + viewport_height / 2) / viewport_height;
  if (mapped_x >= widget_width || mapped_y >= widget_height)
    return false;
  *widget_x = static_cast<int>(mapped_x);
  *widget_y = static_cast<int>(mapped_y);
  return true;
}

bool ShouldRetryCoveredWebStoreClick(bool store_target, bool covered,
                                    unsigned retries) {
  return store_target && covered && retries < 4;
}

void EmitFrontendStateEvent(shaar_engine* engine,
                            const DevToolsTargetIdentity& identity,
                            bool open) {
  if (identity.profile_id.empty() || identity.window_id.empty() ||
      identity.tab_id.empty())
    return;
  char payload[sizeof(kFrontendStateEvent) + 8];
  const int length = std::snprintf(payload, sizeof(payload), kFrontendStateEvent,
                                   open ? "true" : "false");
  if (length <= 0 || static_cast<size_t>(length) >= sizeof(payload))
    return;
  const shaar_bytes profile{identity.profile_id.data(), identity.profile_id.size()};
  const shaar_bytes session{identity.session_id.data(), identity.session_id.size()};
  const shaar_bytes window{identity.window_id.data(), identity.window_id.size()};
  const shaar_bytes tab{identity.tab_id.data(), identity.tab_id.size()};
  const shaar_bytes body{payload, static_cast<size_t>(length)};
  EmitEvent(engine, SHAAR_EVENT_DEVTOOLS, profile, session, window, tab, body);
}

shaar_error_code HandleDevToolsOperation(
    shaar::ShaarEngineContext* context,
    shaar_engine* engine,
    shaar_scope scope,
    shaar_window* window,
    shaar_tab* tab,
    shaar_operation operation,
    shaar_bytes args_json,
    shaar_request_id request_id,
    shaar_reply_fn reply,
    void* reply_context,
    shaar_error* error) {
  if (!context || !context->browser_tabs || !engine || !window || !tab ||
      !reply || !request_id)
    return Fail(error, SHAAR_INVALID_ARGUMENT, "missing DevTools owner");
  content::WebContents* contents =
      context->browser_tabs->FindWebContents(engine, window, tab);
  if (!contents)
    return Fail(error, SHAAR_NOT_FOUND, "DevTools target is not available");

  // The window/tab registry establishes the exact owner pair. Regular-profile
  // scopes are additionally checked against the resolved Chromium Profile.
  if (scope.size < sizeof(shaar_scope) ||
      (scope.profile == nullptr) == (scope.private_session == nullptr))
    return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid DevTools scope");
  if (scope.profile) {
    Profile* profile = context->profile_services
                           ? context->profile_services->ResolveProfile(engine,
                                                                        scope.profile)
                           : nullptr;
    if (!profile)
      return Fail(error, SHAAR_NOT_FOUND, "DevTools profile is unavailable");
    if (contents->GetBrowserContext() != profile)
      return Fail(error, SHAAR_WRONG_PROFILE, "DevTools tab is outside profile scope");
  } else {
    if (!context->devtools_runtime)
      return Fail(error, SHAAR_NOT_READY,
                  "DevTools runtime services are unavailable");
    content::BrowserContext* target_context = contents->GetBrowserContext();
    if (!target_context || !target_context->IsOffTheRecord())
      return Fail(error, SHAAR_WRONG_SESSION,
                  "DevTools tab is outside private scope");
  }

  if (!context->devtools_runtime)
    return Fail(error, SHAAR_NOT_READY,
                "DevTools runtime services are unavailable");
  DevToolsTargetIdentity identity;
  if (!context->devtools_runtime->ResolveTarget(engine, scope, window, tab,
                                                contents, &identity))
    return Fail(error, scope.private_session ? SHAAR_WRONG_SESSION
                                             : SHAAR_WRONG_PROFILE,
                "DevTools target is outside the requested scope");
  if (!IsValidTargetIdentity(
          scope, context->browser_tabs->TabID(engine, window, tab), identity))
    return Fail(error, SHAAR_WRONG_SESSION,
                "DevTools target identity is incomplete or inconsistent");
  if (scope.profile && context->profile_services &&
      identity.profile_id != context->profile_services->ProfileID(engine,
                                                                  scope.profile))
    return Fail(error, SHAAR_WRONG_PROFILE,
                "DevTools profile identity does not match the requested scope");

  if (operation == SHAAR_OP_PROBE_NODE_LIVE) {
    const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
    const bool selected = context->browser_tabs->IsSelectedWebContents(
        engine, window, tab, contents);
    if (!ProbeWindowAllowed(testing && std::strcmp(testing, "1") == 0,
                           shaar::lifecycle::HasOwnedProbeRoot(engine), selected,
                           shaar::windows_tabs::HasNeverShownPageHost(window, contents),
                           contents->GetLastCommittedURL()) || !scope.profile ||
        scope.private_session)
      return Fail(error, SHAAR_POLICY_BLOCKED, "Node inspector probe is unavailable");
    int port = 0;
    if (!ParseNodeProbePort(args_json, &port))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid Node inspector port");
    Profile* profile = Profile::FromBrowserContext(contents->GetBrowserContext());
    base::ListValue locations;
    locations.Append("127.0.0.1:" + std::to_string(port));
    profile->GetPrefs()->SetBoolean(prefs::kDevToolsDiscoverTCPTargetsEnabled,
                                    true);
    profile->GetPrefs()->SetList(prefs::kDevToolsTCPDiscoveryConfig,
                                 std::move(locations));
    DevToolsWindow::OpenNodeFrontendWindow(
        profile, DevToolsOpenedByAction::kOpenForNodeFromAnotherTarget, contents);
    Reply({request_id, reply, reply_context}, SHAAR_OK,
          R"({"schemaVersion":1,"submitted":true})");
    return SHAAR_OK;
  }
  if (operation == SHAAR_OP_PROBE_TRUSTED_CLICK ||
      operation == SHAAR_OP_PROBE_TRUSTED_SCROLL ||
      operation == SHAAR_OP_PROBE_TRUSTED_TEXT) {
    const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
    const bool selected = context->browser_tabs->IsSelectedWebContents(
        engine, window, tab, contents);
    int x = 0;
    int y = 0;
    std::string element_id;
    const bool scroll = operation == SHAAR_OP_PROBE_TRUSTED_SCROLL;
    std::string text;
    const bool trusted_text = operation == SHAAR_OP_PROBE_TRUSTED_TEXT;
    const bool parsed = trusted_text
        ? ParseProbeTextArguments(args_json, &element_id, &text)
        : (scroll ? ParseProbeScrollArguments(args_json, &element_id)
                  : ParseProbeClickArguments(args_json, &x, &y, &element_id));
    if (!parsed)
      return Fail(error, SHAAR_INVALID_ARGUMENT,
                  trusted_text ? "invalid trusted text input"
                               : (scroll ? "invalid trusted scroll element"
                                         : "invalid trusted click point"));
    const bool testing_enabled = testing && std::strcmp(testing, "1") == 0;
    const bool owned_root = shaar::lifecycle::HasOwnedProbeRoot(engine);
    const bool never_shown =
        shaar::windows_tabs::HasNeverShownPageHost(window, contents);
    const bool fixture_allowed = TrustedInputProbeWindowAllowed(
        testing_enabled, owned_root, selected, never_shown,
        shaar::windows_tabs::HasTransparentVerificationPageHost(window, contents),
        contents->GetLastCommittedURL());
    const bool store_click_allowed = operation == SHAAR_OP_PROBE_TRUSTED_CLICK &&
        TrustedWebStoreClickAllowed(testing_enabled, owned_root, selected,
                                   never_shown, contents->GetLastCommittedURL(),
                                   element_id);
    if ((!fixture_allowed && !store_click_allowed) || !scope.profile ||
        scope.private_session)
      return Fail(error, SHAAR_POLICY_BLOCKED, "trusted input probe is unavailable");
    auto* view = contents->GetRenderWidgetHostView();
    if (!view || !view->GetRenderWidgetHost() ||
        (element_id.empty() &&
         (x >= view->GetViewBounds().width() || y >= view->GetViewBounds().height())))
      return Fail(error, SHAAR_NOT_READY, "trusted input viewport unavailable");
    base::MakeRefCounted<ProbeTrustedInput>(
        ReplyContext{request_id, reply, reply_context}, x, y,
        std::move(element_id), scroll, std::move(text))
        ->Start(contents);
    return SHAAR_OK;
  }
  if (operation == SHAAR_OP_PROBE_POPUP_TRUSTED_CLICK) {
    const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
    const bool selected = context->browser_tabs->IsSelectedWebContents(
        engine, window, tab, contents);
    if (!ProbeWindowAllowed(testing && std::strcmp(testing, "1") == 0,
                            shaar::lifecycle::HasOwnedProbeRoot(engine), selected,
                            shaar::windows_tabs::HasNeverShownPageHost(window, contents),
                            contents->GetLastCommittedURL()) || !scope.profile ||
        scope.private_session)
      return Fail(error, SHAAR_POLICY_BLOCKED, "popup click probe is unavailable");
    std::string popup_id;
    std::string element_id;
    if (!ParseProbePopupClickArguments(args_json, &popup_id, &element_id))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid popup click arguments");
    content::WebContents* popup = shaar::extensions_host::ProbePopupContents(
        engine, scope.profile, window, tab, popup_id);
    if (!popup || !popup->GetRenderWidgetHostView() ||
        !popup->GetRenderWidgetHostView()->GetRenderWidgetHost())
      return Fail(error, SHAAR_NOT_READY, "popup click target is unavailable");
    base::MakeRefCounted<ProbeTrustedInput>(
        ReplyContext{request_id, reply, reply_context}, 0, 0,
        std::move(element_id))->Start(popup);
    return SHAAR_OK;
  }
  if (operation == SHAAR_OP_PROBE_POPUP_EVALUATE ||
      operation == SHAAR_OP_PROBE_POPUP_CAPTURE) {
    const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
    const bool selected = context->browser_tabs->IsSelectedWebContents(
        engine, window, tab, contents);
    const bool evaluate = operation == SHAAR_OP_PROBE_POPUP_EVALUATE;
    if (!ProbeWindowAllowed(testing && std::strcmp(testing, "1") == 0,
                            shaar::lifecycle::HasOwnedProbeRoot(engine), selected,
                            shaar::windows_tabs::HasNeverShownPageHost(window, contents),
                            contents->GetLastCommittedURL()) || !scope.profile ||
        scope.private_session)
      return Fail(error, SHAAR_POLICY_BLOCKED, "popup probe is unavailable");
    if (request_id > static_cast<uint64_t>(INT_MAX))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid popup probe request");
    std::string popup_id;
    std::string expression;
    if (!ParseProbePopupArguments(args_json, evaluate, &popup_id,
                                  evaluate ? &expression : nullptr))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid popup probe arguments");
    content::WebContents* popup = shaar::extensions_host::ProbePopupContents(
        engine, scope.profile, window, tab, popup_id);
    if (!popup)
      return Fail(error, SHAAR_NOT_FOUND, "popup probe target is unavailable");
    if (!evaluate) {
      base::MakeRefCounted<ProbeCaptureRequest>(
          ReplyContext{request_id, reply, reply_context})->Start(popup);
      return SHAAR_OK;
    }
    auto* frame = popup->GetPrimaryMainFrame();
    if (!frame)
      return Fail(error, SHAAR_NOT_READY, "popup probe frame is unavailable");
    base::DictValue params;
    params.Set("expression", expression);
    params.Set("returnByValue", true);
    base::DictValue protocol;
    protocol.Set("id", static_cast<int>(request_id));
    protocol.Set("method", "Runtime.evaluate");
    protocol.Set("params", std::move(params));
    if (!StartProtocolRequest(ProtocolAgentHostFor(popup), request_id, reply,
                              reply_context, std::move(protocol),
                              frame->GetDevToolsFrameToken().ToString(), {}))
      return Fail(error, SHAAR_NOT_READY, "popup probe attach was denied");
    return SHAAR_OK;
  }
  if (operation == SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_EVALUATE ||
      operation == SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_CAPTURE) {
    const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
    if (!testing || std::strcmp(testing, "1") != 0 ||
        !shaar::lifecycle::HasOwnedProbeRoot(engine) || scope.private_session)
      return Fail(error, SHAAR_POLICY_BLOCKED,
                  "DevTools frontend probe requires testing mode and owned probe root");
    if (!context->browser_tabs->IsSelectedWebContents(engine, window, tab,
                                                        contents))
      return Fail(error, SHAAR_NOT_READY,
                  "DevTools frontend probe requires selected tab");
    if (request_id > static_cast<uint64_t>(INT_MAX))
      return Fail(error, SHAAR_INVALID_ARGUMENT,
                  "invalid DevTools frontend probe request");
    const bool evaluate =
        operation == SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_EVALUATE;
    std::string expression;
    if (!ParseProbeFrontendArguments(args_json,
                                     evaluate ? &expression : nullptr))
      return Fail(error, SHAAR_INVALID_ARGUMENT,
                  "invalid DevTools frontend probe arguments");
    auto* devtools = DevToolsWindow::GetInstanceForInspectedWebContents(contents);
    content::WebContents* frontend =
        devtools ? devtools->GetDevToolsWebContents() : nullptr;
    if (!frontend)
      return Fail(error, SHAAR_NOT_READY, "DevTools frontend is not open");
    if (!evaluate) {
      base::MakeRefCounted<ProbeCaptureRequest>(
          ReplyContext{request_id, reply, reply_context})->Start(frontend);
      return SHAAR_OK;
    }
    auto* frame = frontend->GetPrimaryMainFrame();
    if (!frame)
      return Fail(error, SHAAR_NOT_READY,
                  "DevTools frontend frame is unavailable");
    base::DictValue params;
    params.Set("expression", expression);
    params.Set("returnByValue", true);
    params.Set("awaitPromise", true);
    base::DictValue protocol;
    protocol.Set("id", static_cast<int>(request_id));
    protocol.Set("method", "Runtime.evaluate");
    protocol.Set("params", std::move(params));
    // The frontend is not a tab, so its agent host is not a page target.
    if (!StartProtocolRequest(content::DevToolsAgentHost::GetOrCreateFor(frontend),
                              request_id, reply, reply_context, std::move(protocol),
                              frame->GetDevToolsFrameToken().ToString(), {}))
      return Fail(error, SHAAR_NOT_READY,
                  "DevTools frontend probe attach was denied");
    return SHAAR_OK;
  }
  if (operation >= SHAAR_OP_PROBE_DEVTOOLS_OPEN_URL &&
      operation <= SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_ATTACHED) {
    const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
    if (!testing || std::strcmp(testing, "1") != 0 ||
        !shaar::lifecycle::HasOwnedProbeRoot(engine))
      return Fail(error, SHAAR_POLICY_BLOCKED,
                  "DevTools route probe requires testing mode and owned probe root");
    if (!context->browser_tabs->IsSelectedWebContents(engine, window, tab,
                                                        contents))
      return Fail(error, SHAAR_NOT_READY,
                  "DevTools route probe requires selected tab");
    const ReplyContext probe_reply{request_id, reply, reply_context};
    if (operation == SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_ATTACHED) {
      if (!HasEmptyVersionedSchema(args_json))
        return Fail(error, SHAAR_INVALID_ARGUMENT,
                    "invalid frontend attachment probe schema");
      auto* bindings = DevToolsUIBindings::ForWebContents(contents);
      const bool attached = bindings && bindings->agent_host();
      Reply(probe_reply, SHAAR_OK,
            attached ? R"({"schemaVersion":1,"attached":true})"
                     : R"({"schemaVersion":1,"attached":false})");
      return SHAAR_OK;
    }
    if (!HasEmptyVersionedSchema(args_json) &&
        operation == SHAAR_OP_PROBE_NODE_FRONTEND)
      return Fail(error, SHAAR_INVALID_ARGUMENT,
                  "invalid Node frontend probe schema");
    auto* devtools = DevToolsWindow::GetInstanceForInspectedWebContents(contents);
    if (!devtools)
      return Fail(error, SHAAR_NOT_READY, "DevTools frontend is not open");
    if (operation == SHAAR_OP_PROBE_NODE_FRONTEND) {
      DevToolsWindow::OpenNodeFrontendWindow(
          Profile::FromBrowserContext(contents->GetBrowserContext()),
          DevToolsOpenedByAction::kOpenForNodeFromAnotherTarget, contents);
    } else {
      auto envelope = base::JSONReader::Read(
          std::string_view(args_json.data, args_json.size), base::JSON_PARSE_RFC);
      const base::DictValue* dict = envelope && envelope->is_dict()
                                        ? &envelope->GetDict() : nullptr;
      const std::string* requested = dict ? dict->FindString("url") : nullptr;
      if (!dict || dict->FindInt("schemaVersion") != 1 || !requested ||
          *requested != "https://github.com/ChromeDevTools/chrome-devtools-mcp")
        return Fail(error, SHAAR_INVALID_ARGUMENT,
                    "invalid DevTools URL probe schema");
      auto* bindings = DevToolsUIBindings::ForWebContents(
          devtools->GetDevToolsWebContents());
      if (!bindings)
        return Fail(error, SHAAR_NOT_READY,
                    "DevTools frontend bindings are unavailable");
      bindings->ShaarProbeOpenInNewTab(*requested);
    }
    Reply(probe_reply, SHAAR_OK, R"({"schemaVersion":1,"submitted":true})");
    return SHAAR_OK;
  }

  if (operation == SHAAR_OP_DEVTOOLS_CONTROL_ENABLE ||
      operation == SHAAR_OP_DEVTOOLS_CONTROL_DISABLE ||
      operation == SHAAR_OP_DEVTOOLS_CONTROL_STATUS) {
    if (!HasEmptyVersionedSchema(args_json))
      return Fail(error, SHAAR_INVALID_ARGUMENT,
                  "invalid agent bridge operation schema");
    return agent_bridge::HandleOperation(
        engine, scope, window, tab, contents, identity, operation, request_id,
        reply, reply_context, error);
  }

  if (operation == SHAAR_OP_DEVTOOLS_PANEL_OPEN ||
      operation == SHAAR_OP_DEVTOOLS_PANEL_CLOSE ||
      operation == SHAAR_OP_DEVTOOLS_PANEL_SCREENCAST ||
      operation == SHAAR_OP_DEVTOOLS_PANEL_GET_RESPONSE_BODY ||
      operation == SHAAR_OP_DEVTOOLS_PANEL_PHASE2_COMMAND ||
      operation == SHAAR_OP_DEVTOOLS_PANEL_NETWORK_RULES) {
    if (!PolicyAllowsOperation(context->devtools_runtime, engine, scope,
                               contents, operation, kPanel))
      return Fail(error, SHAAR_POLICY_BLOCKED, "DevTools panel is blocked");
    return HandlePanelOperation(context, engine, scope, window, tab, contents,
                                identity, operation, args_json, request_id,
                                reply, reply_context, error);
  }
  if (operation == SHAAR_OP_DEVTOOLS_VIEWPORT_OPEN ||
      operation == SHAAR_OP_DEVTOOLS_VIEWPORT_CLOSE ||
      operation == SHAAR_OP_DEVTOOLS_VIEWPORT_ADD ||
      operation == SHAAR_OP_DEVTOOLS_VIEWPORT_REMOVE ||
      operation == SHAAR_OP_DEVTOOLS_VIEWPORT_ACTION ||
      operation == SHAAR_OP_DEVTOOLS_VIEWPORT_FRAME) {
    if (!PolicyAllowsOperation(context->devtools_runtime, engine, scope,
                               contents, operation, kPanel))
      return Fail(error, SHAAR_POLICY_BLOCKED, "DevTools Viewports is blocked");
    return HandleViewportOperation(context, engine, scope, window, tab, contents,
                                   identity, operation, args_json, request_id,
                                   reply, reply_context, error);
  }
  if (operation >= SHAAR_OP_PROBE_DEVTOOLS_OPEN_URL &&
      operation <= SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_ATTACHED) {
    const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
    if (!testing || std::strcmp(testing, "1") != 0 ||
        !shaar::lifecycle::HasOwnedProbeRoot(engine))
      return Fail(error, SHAAR_POLICY_BLOCKED,
                  "DevTools route probe requires testing mode and owned probe root");
    if (!context->browser_tabs->IsSelectedWebContents(engine, window, tab,
                                                        contents))
      return Fail(error, SHAAR_NOT_READY,
                  "DevTools route probe requires selected tab");
    const ReplyContext probe_reply{request_id, reply, reply_context};
    if (operation == SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_ATTACHED) {
      if (!HasEmptyVersionedSchema(args_json))
        return Fail(error, SHAAR_INVALID_ARGUMENT,
                    "invalid frontend attachment probe schema");
      auto* bindings = DevToolsUIBindings::ForWebContents(contents);
      const bool attached = bindings && bindings->agent_host();
      Reply(probe_reply, SHAAR_OK,
            attached ? R"({"schemaVersion":1,"attached":true})"
                     : R"({"schemaVersion":1,"attached":false})");
      return SHAAR_OK;
    }
    if (!HasEmptyVersionedSchema(args_json) &&
        operation == SHAAR_OP_PROBE_NODE_FRONTEND)
      return Fail(error, SHAAR_INVALID_ARGUMENT,
                  "invalid Node frontend probe schema");
    auto* devtools = DevToolsWindow::GetInstanceForInspectedWebContents(contents);
    if (!devtools)
      return Fail(error, SHAAR_NOT_READY, "DevTools frontend is not open");
    if (operation == SHAAR_OP_PROBE_NODE_FRONTEND) {
      DevToolsWindow::OpenNodeFrontendWindow(
          Profile::FromBrowserContext(contents->GetBrowserContext()),
          DevToolsOpenedByAction::kOpenForNodeFromAnotherTarget, contents);
    } else {
      auto envelope = base::JSONReader::Read(
          std::string_view(args_json.data, args_json.size), base::JSON_PARSE_RFC);
      const base::DictValue* dict = envelope && envelope->is_dict()
                                        ? &envelope->GetDict() : nullptr;
      const std::string* requested = dict ? dict->FindString("url") : nullptr;
      if (!dict || dict->FindInt("schemaVersion") != 1 || !requested ||
          *requested != "https://github.com/ChromeDevTools/chrome-devtools-mcp")
        return Fail(error, SHAAR_INVALID_ARGUMENT,
                    "invalid DevTools URL probe schema");
      auto* bindings = DevToolsUIBindings::ForWebContents(
          devtools->GetDevToolsWebContents());
      if (!bindings)
        return Fail(error, SHAAR_NOT_READY,
                    "DevTools frontend bindings are unavailable");
      bindings->ShaarProbeOpenInNewTab(*requested);
    }
    Reply(probe_reply, SHAAR_OK, R"({"schemaVersion":1,"submitted":true})");
    return SHAAR_OK;
  }

  if (operation == SHAAR_OP_PROBE_CAPTURE_TAB) {
    if (!HasEmptyVersionedSchema(args_json))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid capture probe schema");
    const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
    if (!testing || std::strcmp(testing, "1") != 0 ||
        !shaar::lifecycle::HasOwnedProbeRoot(engine))
      return Fail(error, SHAAR_POLICY_BLOCKED,
                  "capture probe requires testing mode and owned probe root");
    if (!context->browser_tabs->IsSelectedWebContents(engine, window, tab,
                                                        contents))
      return Fail(error, SHAAR_NOT_READY, "capture probe requires selected tab");
    base::MakeRefCounted<ProbeCaptureRequest>(
        ReplyContext{request_id, reply, reply_context})->Start(contents);
    return SHAAR_OK;
  }

  int capability = 0;
  DecodedOperation decoded;
  if (operation == SHAAR_OP_DEVTOOLS_CALL) {
    std::string reason;
    const auto status = DecodeOperation(args_json, request_id, engine, &decoded, &reason);
    if (status != SHAAR_OK)
      return Fail(error, status, reason.c_str());
    capability = static_cast<int>(decoded.capability);
    if (capability == kAutomation) {
      if (scope.private_session != nullptr)
        return Fail(error, SHAAR_PRIVATE_DISALLOWED,
                    "DevTools automation is not allowed in private sessions");
      if (!AutomationWebContentsAllowed(contents))
        return Fail(error, SHAAR_POLICY_BLOCKED,
                    "DevTools automation requires a committed http or https page");
      if (decoded.command == SHAAR_DEVTOOLS_DOM_SET_FILE_INPUT_FILES) {
        const auto* files = decoded.protocol.FindDict("params")->FindList("files");
        if (!files || files->empty())
          return Fail(error, SHAAR_INVALID_ARGUMENT,
                      "DevTools automation file input requires files");
        for (const base::Value& item : *files) {
          if (!item.is_string() ||
              !AutomationFileInputPathAllowed(item.GetString(), contents)) {
            return Fail(error, SHAAR_POLICY_BLOCKED,
                        "DevTools automation file input path is not allowed");
          }
        }
      }
    }
  }
  if (!PolicyAllowsOperation(context->devtools_runtime, engine, scope,
                              contents, operation, capability))
    return Fail(error, SHAAR_POLICY_BLOCKED,
                "DevTools operation is blocked by runtime policy");

  const ReplyContext request{request_id, reply, reply_context};
  if (operation == SHAAR_OP_DEVTOOLS_CALL) {
    auto host = ProtocolAgentHostFor(contents);
    if (!host)
      return Fail(error, SHAAR_NOT_READY, "DevTools protocol target is unavailable");
    std::string main_frame_id;
    if (decoded.command == SHAAR_DEVTOOLS_RUNTIME_EVALUATE) {
      auto* frame = contents->GetPrimaryMainFrame();
      if (!frame)
        return Fail(error, SHAAR_NOT_READY,
                    "DevTools main frame is unavailable");
      main_frame_id = frame->GetDevToolsFrameToken().ToString();
    }
    base::ScopedClosureRunner visibility_lease;
    if (decoded.probe_visible) {
      const auto& url = contents->GetLastCommittedURL();
      if (!scope.private_session || !url.SchemeIs("http") ||
          url.host() != "127.0.0.1" ||
          !context->browser_tabs->IsSelectedWebContents(engine, window, tab, contents) ||
          !windows_tabs::HasHiddenNativeWindow(contents))
        return Fail(error, SHAAR_POLICY_BLOCKED, "visibility probe requires selected hidden private loopback tab");
      auto weak_contents = contents->GetWeakPtr();
      visibility_lease = StartHiddenProbeCapture(contents);
      if (!visibility_lease)
        return Fail(error, SHAAR_NOT_READY, "renderer visibility probe already active");
      if (!weak_contents ||
          context->browser_tabs->FindWebContents(engine, window, tab) != weak_contents.get() ||
          !context->browser_tabs->IsSelectedWebContents(engine, window, tab, weak_contents.get()) ||
          !windows_tabs::HasHiddenNativeWindow(weak_contents.get()) ||
          !weak_contents->GetPrimaryMainFrame() ||
          weak_contents->GetPrimaryMainFrame()->GetDevToolsFrameToken().ToString() != main_frame_id)
        return Fail(error, SHAAR_NOT_READY, "visibility probe target changed");
    }
    const bool started = (capability == kAutomation)
        ? StartAutomationProtocolRequest(
              std::move(host), request_id, reply, reply_context,
              std::move(decoded.protocol),
              decoded.command == SHAAR_DEVTOOLS_DOM_SET_FILE_INPUT_FILES)
        : StartProtocolRequest(std::move(host), request_id, reply,
                               reply_context, std::move(decoded.protocol),
                               std::move(main_frame_id),
                               std::move(visibility_lease));
    if (!started) {
      return Fail(error, SHAAR_NOT_READY, "DevTools protocol attach was denied");
    }
    return SHAAR_OK;
  }

  if (operation == SHAAR_OP_DEVTOOLS_UI_SHOW ||
      operation == SHAAR_OP_DEVTOOLS_UI_CLOSE ||
      operation == SHAAR_OP_DEVTOOLS_UI_STATE ||
      operation == SHAAR_OP_DEVTOOLS_CONTROL_ENABLE ||
      operation == SHAAR_OP_DEVTOOLS_CONTROL_DISABLE ||
      operation == SHAAR_OP_DEVTOOLS_CONTROL_STATUS) {
    if (!HasEmptyVersionedSchema(args_json))
      return Fail(error, SHAAR_INVALID_ARGUMENT,
                  "invalid DevTools operation schema");
  }
  if (operation == SHAAR_OP_DEVTOOLS_UI_SET_DOCK) {
    // Docking remains unavailable until Chromium exposes Shaar's borrowed
    // frontend view and resize strategy through the shared window host.
    return Fail(error, SHAAR_UNSUPPORTED_CAPABILITY,
                "DevTools docking is not available");
  }

  const bool frontend_was_open =
      DevToolsWindow::GetInstanceForInspectedWebContents(contents) != nullptr;
  if (operation == SHAAR_OP_DEVTOOLS_UI_SHOW) {
    // Shaar owns the frontend dock, including non-primary OTR profiles.
    Profile* page_profile =
        Profile::FromBrowserContext(contents->GetBrowserContext());
    if (page_profile && !page_profile->IsOffTheRecord()) {
      std::string failure;
      shaar::extensions_host::RegisterBundledFrameworkDevTools(
          page_profile, &failure);
    }
    if (!DevToolsWindow::GetInstanceForInspectedWebContents(contents))
      DevToolsSettings(Profile::FromBrowserContext(contents->GetBrowserContext()))
          .Set("currentDockState", "\"right\"");
    DevToolsWindow::OpenDevToolsWindow(
        contents, Profile::FromBrowserContext(contents->GetBrowserContext()),
        DevToolsOpenedByAction::kUnknown, {});
    if (!DevToolsWindow::GetInstanceForInspectedWebContents(contents))
      return Fail(error, SHAAR_NOT_READY, "DevTools frontend could not open");
    windows_tabs::UpdateDockedDevTools(contents,
        DevToolsWindow::GetInstanceForInspectedWebContents(contents)->GetDevToolsWebContents());
  } else if (operation == SHAAR_OP_DEVTOOLS_UI_CLOSE) {
    if (auto* devtools =
            DevToolsWindow::GetInstanceForInspectedWebContents(contents)) {
      devtools->GetDevToolsWebContents()->ClosePage();
    }
  } else if (operation == SHAAR_OP_DEVTOOLS_UI_STATE) {
    const bool open =
        DevToolsWindow::GetInstanceForInspectedWebContents(contents) != nullptr;
    std::string payload = open
                              ? "{\"schemaVersion\":1,\"open\":true}"
                              : "{\"schemaVersion\":1,\"open\":false}";
    Reply(request, SHAAR_OK, std::move(payload));
    return SHAAR_OK;
  } else if (operation == SHAAR_OP_DEVTOOLS_CONTROL_ENABLE ||
             operation == SHAAR_OP_DEVTOOLS_CONTROL_DISABLE ||
             operation == SHAAR_OP_DEVTOOLS_CONTROL_STATUS) {
    // Shaar does not expose remote debugging until the tab-bound auth and
    // docking hooks are available. Chromium's global remote server is never
    // started by these operations.
    return Fail(error, SHAAR_UNSUPPORTED_CAPABILITY,
                "DevTools remote control or docking is not available");
  } else {
    return Fail(error, SHAAR_INVALID_ARGUMENT, "unknown DevTools operation");
  }
  if ((operation == SHAAR_OP_DEVTOOLS_UI_SHOW ||
       operation == SHAAR_OP_DEVTOOLS_UI_CLOSE) &&
      frontend_was_open !=
          (DevToolsWindow::GetInstanceForInspectedWebContents(contents) != nullptr)) {
    const bool open =
        DevToolsWindow::GetInstanceForInspectedWebContents(contents) != nullptr;
    EmitFrontendStateEvent(engine, identity, open);
  }
  Reply(request, SHAAR_OK, "{\"schemaVersion\":1}");
  return SHAAR_OK;
}

}  // namespace shaar::devtools
