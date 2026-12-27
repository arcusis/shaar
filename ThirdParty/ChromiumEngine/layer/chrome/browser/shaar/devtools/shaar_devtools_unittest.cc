// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/devtools/shaar_devtools.h"
#include "chrome/browser/shaar/devtools/shaar_agent_bridge.h"
#include "chrome/browser/shaar/devtools/shaar_devtools_panel.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"

#include <algorithm>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/containers/span.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/files/scoped_temp_dir.h"
#include "base/scoped_environment_variable_override.h"
#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/memory/ref_counted.h"
#include "base/task/sequenced_task_runner.h"
#include "base/test/task_environment.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "content/public/browser/devtools_agent_host.h"
#include "content/public/browser/devtools_agent_host_client.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/visibility.h"
#include "content/public/test/mock_devtools_agent_host.h"
#include "content/public/test/navigation_simulator.h"
#include "content/public/test/test_browser_context.h"
#include "content/public/test/test_renderer_host.h"
#include "net/base/net_errors.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"

namespace shaar::devtools {
namespace {

TEST(ShaarAgentBridgeTest, RejectsUntrustedProtocolMethods) {
  EXPECT_TRUE(shaar::agent_bridge::AllowsPageMethod("DOM.getDocument"));
  EXPECT_TRUE(shaar::agent_bridge::AllowsPageMethod("Runtime.evaluate"));
  EXPECT_FALSE(shaar::agent_bridge::AllowsPageMethod("Input.dispatchMouseEvent"));
  EXPECT_FALSE(shaar::agent_bridge::AllowsPageMethod("Browser.setDownloadBehavior"));
  EXPECT_FALSE(shaar::agent_bridge::AllowsPageMethod("Page.setWebLifecycleState"));
  EXPECT_FALSE(shaar::agent_bridge::AllowsPageMethod("IO.read"));
}

TEST(ShaarAgentBridgeTest, RequiresExactBearerHeaderShape) {
  EXPECT_TRUE(shaar::agent_bridge::IsBearerToken(
      "Bearer AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"));
  EXPECT_FALSE(shaar::agent_bridge::IsBearerToken("Bearer short"));
  EXPECT_FALSE(shaar::agent_bridge::IsBearerToken(
      "Basic AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"));
  EXPECT_FALSE(shaar::agent_bridge::IsBearerToken(
      "Bearer AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA?"));
}

TEST(ShaarAgentBridgeTest, DefaultHasNoGrantAndRotatedSecretsDiffer) {
  EXPECT_FALSE(shaar::agent_bridge::HasActiveGrantForTesting());
  const std::string first = shaar::agent_bridge::GenerateBearerToken();
  const std::string second = shaar::agent_bridge::GenerateBearerToken();
  EXPECT_NE(first, second);
  EXPECT_TRUE(shaar::agent_bridge::IsBearerToken("Bearer " + first));
  EXPECT_TRUE(shaar::agent_bridge::IsBearerToken("Bearer " + second));
}

TEST(ShaarAgentBridgeTest, RejectsOtherTargets) {
  EXPECT_TRUE(shaar::agent_bridge::IsBoundTarget("tab-target", "tab-target"));
  EXPECT_FALSE(shaar::agent_bridge::IsBoundTarget("other", "tab-target"));
  EXPECT_FALSE(shaar::agent_bridge::IsBoundTarget("", "tab-target"));
}

TEST(ShaarAgentBridgeTest, PrivateScopeIsDeniedBeforeServerCreation) {
  shaar_scope scope{};
  scope.size = sizeof(scope);
  scope.private_session = reinterpret_cast<shaar_private_session*>(1);
  shaar_error error{};
  error.size = sizeof(error);
  EXPECT_EQ(shaar::agent_bridge::HandleOperation(
                nullptr, scope, nullptr, nullptr, nullptr, {},
                SHAAR_OP_DEVTOOLS_CONTROL_ENABLE, 1,
                [](void*, const shaar_result*) {}, nullptr, &error),
            SHAAR_PRIVATE_DISALLOWED);
}

shaar_bytes Bytes(const std::string& value) {
  return {value.data(), value.size()};
}

TEST(ShaarDevToolsTest, ProbeInputPolicyAndPayloads) {
  int x = -1;
  int y = -1;
  std::string element_id;
  EXPECT_TRUE(ParseProbeClickArguments(
      Bytes(R"({"schemaVersion":1,"x":20,"y":30})"), &x, &y,
      &element_id));
  EXPECT_EQ(20, x);
  EXPECT_EQ(30, y);
  EXPECT_TRUE(element_id.empty());
  EXPECT_TRUE(ParseProbeClickArguments(
      Bytes(R"({"schemaVersion":1,"elementID":"parity-action"})"), &x,
      &y, &element_id));
  EXPECT_EQ("parity-action", element_id);
  EXPECT_TRUE(ParseProbeScrollArguments(
      Bytes(R"({"schemaVersion":1,"elementID":"feed"})"), &element_id));
  EXPECT_EQ("feed", element_id);
  EXPECT_FALSE(ParseProbeScrollArguments(
      Bytes(R"({"schemaVersion":1,"x":20,"y":30})"), &element_id));
  std::string text;
  for (const char* field : {"username", "password", "card-name", "card-number",
                            "card-exp-month", "card-exp-year", "address-name",
                            "address-street", "address-city", "address-region",
                            "address-postal", "address-country", "address-email"}) {
    const std::string payload =
        std::string(R"({"schemaVersion":1,"elementID":")") + field +
        R"(","text":"fixture"})";
    EXPECT_TRUE(ParseProbeTextArguments(Bytes(payload), &element_id, &text));
    EXPECT_EQ(field, element_id);
    EXPECT_EQ("fixture", text);
  }
  for (const std::string invalid : {
           R"({"schemaVersion":1,"elementID":"parity-action","text":"x"})",
           R"({"schemaVersion":1,"elementID":"password","text":""})",
           R"({"schemaVersion":1,"elementID":"password","text":"x\ny"})",
           R"({"schemaVersion":1,"elementID":"password","text":"x","extra":true})",
           R"({"schemaVersion":2,"elementID":"password","text":"x"})"}) {
    EXPECT_FALSE(ParseProbeTextArguments(Bytes(invalid), &element_id, &text));
  }
  for (const std::string invalid : {
           R"({"schemaVersion":1,"x":-1,"y":2})",
           R"({"schemaVersion":1,"x":20,"y":8192})",
           R"({"schemaVersion":1,"x":20.5,"y":2})",
           R"({"schemaVersion":1,"x":20,"y":2,"method":"open"})",
           R"({"schemaVersion":2,"x":20,"y":2})",
           "{\"schemaVersion\":1,\"elementID\":\"bad';alert(1)\"}"}) {
    EXPECT_FALSE(ParseProbeClickArguments(Bytes(invalid), &x, &y,
                                          &element_id));
  }
  int port = 0;
  EXPECT_TRUE(ParseNodeProbePort(
      Bytes(R"({"schemaVersion":1,"nodeInspectPort":9229})"), &port));
  EXPECT_EQ(9229, port);
  EXPECT_FALSE(ParseNodeProbePort(
      Bytes(R"({"schemaVersion":1,"nodeInspectPort":0})"), &port));
  EXPECT_FALSE(ParseNodeProbePort(
      Bytes(R"({"schemaVersion":1,"nodeInspectPort":65536})"), &port));
  EXPECT_FALSE(ParseNodeProbePort(
      Bytes(R"({"schemaVersion":1,"nodeInspectPort":9229,"url":"remote"})"),
      &port));
  const GURL fixture("http://127.0.0.1:8123/cross-site-a");
  EXPECT_TRUE(ProbeWindowAllowed(true, true, true, true, fixture));
  EXPECT_FALSE(ProbeWindowAllowed(false, true, true, true, fixture));
  EXPECT_FALSE(ProbeWindowAllowed(true, false, true, true, fixture));
  EXPECT_FALSE(ProbeWindowAllowed(true, true, false, true, fixture));
  EXPECT_FALSE(ProbeWindowAllowed(true, true, true, false, fixture));
  EXPECT_TRUE(TrustedInputProbeWindowAllowed(true, true, true, false, true,
                                             fixture));
  EXPECT_FALSE(TrustedInputProbeWindowAllowed(false, true, true, false, true,
                                              fixture));
  EXPECT_FALSE(TrustedInputProbeWindowAllowed(true, false, true, false, true,
                                              fixture));
  EXPECT_FALSE(TrustedInputProbeWindowAllowed(true, true, false, false, true,
                                              fixture));
  EXPECT_FALSE(TrustedInputProbeWindowAllowed(true, true, true, false, false,
                                              fixture));
  EXPECT_FALSE(TrustedInputProbeWindowAllowed(true, true, true, false, true,
                                              GURL("https://example.com/")));
  EXPECT_FALSE(ProbeWindowAllowed(true, true, true, true,
                                 GURL("https://example.com/")));
}

TEST(ShaarDevToolsTest, PopupProbeArgumentsStayBoundToOneHiddenPopup) {
  const char* popup = "11111111-2222-4333-8444-555555555555";
  std::string id;
  std::string expression;
  EXPECT_TRUE(ParseProbePopupArguments(
      Bytes(std::string(R"({"schemaVersion":1,"popupId":")") + popup +
            R"(","expression":"window.probeState"})"),
      true, &id, &expression));
  EXPECT_EQ(popup, id);
  EXPECT_EQ("window.probeState", expression);
  EXPECT_TRUE(ParseProbePopupArguments(
      Bytes(std::string(R"({"schemaVersion":1,"popupId":")") + popup + "\"}"),
      false, &id, nullptr));
  EXPECT_FALSE(ParseProbePopupArguments(
      Bytes(std::string(R"({"schemaVersion":1,"popupId":")") + popup +
            R"(","expression":"1","awaitPromise":true})"),
      true, &id, &expression));
  EXPECT_FALSE(ParseProbePopupArguments(
      Bytes(R"({"schemaVersion":1,"popupId":"NOT-A-POPUP","expression":"1"})"),
      true, &id, &expression));
  EXPECT_FALSE(ParseProbePopupArguments(
      Bytes(std::string(R"({"schemaVersion":1,"popupId":")") + popup +
            R"(","expression":""})"),
      true, &id, &expression));
}

TEST(ShaarDevToolsTest, FrontendProbeArgumentsAreStrict) {
  std::string expression;
  EXPECT_TRUE(ParseProbeFrontendArguments(
      Bytes(R"({"schemaVersion":1,"expression":"document.title"})"), &expression));
  EXPECT_EQ("document.title", expression);
  EXPECT_TRUE(ParseProbeFrontendArguments(Bytes(R"({"schemaVersion":1})"), nullptr));
  EXPECT_FALSE(ParseProbeFrontendArguments(
      Bytes(R"({"schemaVersion":1,"expression":"1"})"), nullptr));
  EXPECT_FALSE(ParseProbeFrontendArguments(Bytes(R"({"schemaVersion":1})"),
                                           &expression));
  EXPECT_FALSE(ParseProbeFrontendArguments(
      Bytes(R"({"schemaVersion":2,"expression":"1"})"), &expression));
  EXPECT_FALSE(ParseProbeFrontendArguments(
      Bytes(R"({"schemaVersion":1,"expression":""})"), &expression));
  EXPECT_FALSE(ParseProbeFrontendArguments(
      Bytes(R"({"schemaVersion":1,"expression":"1","popupId":"x"})"),
      &expression));
  EXPECT_FALSE(ParseProbeFrontendArguments(
      Bytes(std::string(R"({"schemaVersion":1,"expression":")") +
            std::string(8193, 'x') + "\"}"),
      &expression));
}

TEST(ShaarDevToolsTest, TrustedStoreClickRequiresExactOriginAndHiddenProbe) {
  const GURL store("https://chromewebstore.google.com/detail/example");
  constexpr std::string_view target = "webstore-add-to-chrome";
  EXPECT_TRUE(TrustedWebStoreClickAllowed(true, true, true, true, store, target));
  EXPECT_FALSE(TrustedWebStoreClickAllowed(false, true, true, true, store, target));
  EXPECT_FALSE(TrustedWebStoreClickAllowed(true, false, true, true, store, target));
  EXPECT_FALSE(TrustedWebStoreClickAllowed(true, true, false, true, store, target));
  EXPECT_FALSE(TrustedWebStoreClickAllowed(true, true, true, false, store, target));
  EXPECT_FALSE(TrustedWebStoreClickAllowed(true, true, true, true, store, "other"));
  for (const char* url : {"http://chromewebstore.google.com/",
                          "https://chromewebstore.google.com:8443/",
                          "https://sub.chromewebstore.google.com/",
                          "https://example.com/"}) {
    EXPECT_FALSE(TrustedWebStoreClickAllowed(true, true, true, true,
                                             GURL(url), target));
  }
}

TEST(ShaarDevToolsTest, TrustedStoreClickMapsVisibleCssPointToWidget) {
  int x = -1;
  int y = -1;
  EXPECT_TRUE(MapTrustedWebStorePoint(822, 154, 984, 729, 984, 729, &x, &y));
  EXPECT_EQ(822, x);
  EXPECT_EQ(154, y);
  EXPECT_TRUE(MapTrustedWebStorePoint(1103, 154, 1281, 949, 984, 729, &x, &y));
  EXPECT_EQ(847, x);
  EXPECT_EQ(118, y);
  EXPECT_FALSE(MapTrustedWebStorePoint(1087, 154, 984, 729, 984, 729, &x, &y));
  EXPECT_FALSE(MapTrustedWebStorePoint(822, 154, 0, 729, 984, 729, &x, &y));
  EXPECT_FALSE(MapTrustedWebStorePoint(822, 154, 984, 729, 0, 729, &x, &y));
  EXPECT_FALSE(MapTrustedWebStorePoint(-1, 154, 984, 729, 984, 729, &x, &y));
}

TEST(ShaarDevToolsTest, TrustedStoreClickRetriesCoveredButtonOnly) {
  EXPECT_TRUE(ShouldRetryCoveredWebStoreClick(true, true, 0));
  EXPECT_TRUE(ShouldRetryCoveredWebStoreClick(true, true, 3));
  EXPECT_FALSE(ShouldRetryCoveredWebStoreClick(true, true, 4));
  EXPECT_FALSE(ShouldRetryCoveredWebStoreClick(true, false, 0));
  EXPECT_FALSE(ShouldRetryCoveredWebStoreClick(false, true, 0));
}

class FakeDevToolsRuntime final : public DevToolsRuntimeServices {
 public:
  bool ResolveTarget(shaar_engine*, shaar_scope, shaar_window*, shaar_tab*,
                     content::WebContents*,
                     DevToolsTargetIdentity* identity) override {
    if (!allow_target || !identity)
      return false;
    *identity = {"profile-a", session_id, "window-a", "tab-a"};
    return true;
  }
  bool IsOperationAllowed(shaar_engine*, shaar_scope, content::WebContents*,
                          shaar_operation, int) override {
    return allow_operation;
  }
  bool allow_target = true;
  bool allow_operation = true;
  std::string session_id;
};

struct CapturedEvent {
  shaar_event event{};
  std::string profile;
  std::string session;
  std::string window;
  std::string tab;
  std::string payload;
};

void CaptureEvent(void* opaque, const shaar_event* event) {
  auto* captured = static_cast<CapturedEvent*>(opaque);
  captured->event = *event;
  captured->profile.assign(event->profile_id.data, event->profile_id.size);
  captured->session.assign(event->session_id.data, event->session_id.size);
  captured->window.assign(event->window_id.data, event->window_id.size);
  captured->tab.assign(event->tab_id.data, event->tab_id.size);
  captured->payload.assign(event->payload_json.data, event->payload_json.size);
}

class ReplyingAgentHost final : public content::MockDevToolsAgentHost {
 public:
  explicit ReplyingAgentHost(
      std::string response = R"({"id":44,"result":{"value":7}})")
      : response_(std::move(response)) {}
  void DispatchProtocolMessage(content::DevToolsAgentHostClient* client,
                               base::span<const uint8_t> message) override {
    request.assign(reinterpret_cast<const char*>(message.data()), message.size());
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&ReplyingAgentHost::SendReply,
                                  base::WrapRefCounted(this), client));
  }
  std::string request;

 private:
  ~ReplyingAgentHost() override = default;
  void SendReply(content::DevToolsAgentHostClient* client) {
    client->DispatchProtocolMessage(this, base::as_byte_span(response_));
  }
  std::string response_;
};

class MainFrameContextAgentHost final : public content::MockDevToolsAgentHost {
 public:
  explicit MainFrameContextAgentHost(std::string frame_id)
      : frame_id_(std::move(frame_id)) {}

  void DispatchProtocolMessage(content::DevToolsAgentHostClient* client,
                               base::span<const uint8_t> message) override {
    auto parsed = base::JSONReader::Read(
        std::string_view(reinterpret_cast<const char*>(message.data()),
                         message.size()), base::JSON_PARSE_RFC);
    ASSERT_TRUE(parsed);
    ASSERT_TRUE(parsed->is_dict());
    const auto* method = parsed->GetDict().FindString("method");
    ASSERT_NE(nullptr, method);
    if (*method == "Runtime.enable") {
      ++runtime_enables;
      base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
          FROM_HERE, base::BindOnce(&MainFrameContextAgentHost::SendContexts,
                                    base::WrapRefCounted(this), client));
      return;
    }
    ASSERT_EQ("Runtime.evaluate", *method);
    evaluation = parsed->GetDict().Clone();
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&MainFrameContextAgentHost::SendEvaluation,
                                  base::WrapRefCounted(this), client));
  }

  base::DictValue evaluation;
  int runtime_enables = 0;
  void NavigateToNewContext() {
    context_id_ = 81;
    Send(client_, R"({"method":"Runtime.executionContextsCleared"})");
  }

 private:
  ~MainFrameContextAgentHost() override = default;

  void Send(content::DevToolsAgentHostClient* client,
            const std::string& message) {
    client->DispatchProtocolMessage(this, base::as_byte_span(message));
  }

  void SendContexts(content::DevToolsAgentHostClient* client) {
    Send(client, R"({"id":-1,"result":{}})");
    Send(client, R"({"method":"Runtime.executionContextCreated","params":{"context":{"id":11,"auxData":{"frameId":"stale-frame","isDefault":true}}}})");
    Send(client, "{\"method\":\"Runtime.executionContextCreated\",\"params\":{\"context\":{\"id\":" + std::to_string(context_id_) + ",\"auxData\":{\"frameId\":\"" +
                     frame_id_ + "\",\"isDefault\":true}}}}");
  }

  void SendEvaluation(content::DevToolsAgentHostClient* client) {
    Send(client, R"({"id":44,"result":{"result":{"type":"object","value":{"documentElementPresent":true}}}})");
  }

  std::string frame_id_;
  int context_id_ = 27;
};

// Synthetic hosts use literal CDP messages in place of the ABI decoder.
bool StartProtocolRequest(scoped_refptr<content::DevToolsAgentHost> host,
                          shaar_request_id id, shaar_reply_fn reply, void* context,
                          std::string_view json, std::string frame = {},
                          base::ScopedClosureRunner lease = {}) {
  auto command = base::JSONReader::ReadDict(json, base::JSON_PARSE_RFC);
  return command && shaar::devtools::StartProtocolRequest(
      std::move(host), id, reply, context, std::move(*command),
      std::move(frame), std::move(lease));
}

bool StartAutomationProtocolRequest(
    scoped_refptr<content::DevToolsAgentHost> host, shaar_request_id id,
    shaar_reply_fn reply, void* context, std::string_view json,
    bool allow_file_input = false) {
  auto command = base::JSONReader::ReadDict(json, base::JSON_PARSE_RFC);
  return command && shaar::devtools::StartAutomationProtocolRequest(
      std::move(host), id, reply, context, std::move(*command), allow_file_input);
}

struct CapturedReply {
  shaar_request_id request_id = 0;
  shaar_error_code code = SHAAR_CHROMIUM_ERROR;
  std::string payload;
  std::string message;
};

void CaptureReply(void* opaque, const shaar_result* result) {
  auto* captured = static_cast<CapturedReply*>(opaque);
  captured->request_id = result->request_id;
  captured->code = result->error.code;
  captured->payload.assign(result->payload_json.data, result->payload_json.size);
  captured->message.assign(result->error.message.data,
                           result->error.message.size);
}

// Remote objects and enabled domains belong to one CDP attachment.
class InspectorSessionHost final : public content::MockDevToolsAgentHost {
 public:
  bool AttachClient(content::DevToolsAgentHostClient* client) override {
    ++attachments;
    return MockDevToolsAgentHost::AttachClient(client);
  }
  bool DetachClient(content::DevToolsAgentHostClient* client) override {
    dom_enabled = css_enabled = object_created = false;
    return MockDevToolsAgentHost::DetachClient(client);
  }
  void DispatchProtocolMessage(content::DevToolsAgentHostClient* client,
                               base::span<const uint8_t> message) override {
    auto parsed = base::JSONReader::Read(std::string_view(
        reinterpret_cast<const char*>(message.data()), message.size()),
        base::JSON_PARSE_RFC);
    ASSERT_TRUE(parsed && parsed->is_dict());
    const auto& command = parsed->GetDict();
    const auto* method = command.FindString("method");
    ASSERT_TRUE(method);
    base::DictValue response;
    response.Set("id", command.FindInt("id").value());
    base::DictValue result;
    if (*method == "DOM.enable") dom_enabled = true;
    if (*method == "CSS.enable") css_enabled = true;
    if (*method == "DOM.getDocument") {
      EXPECT_TRUE(dom_enabled);
      result.Set("root", base::DictValue().Set("nodeId", 7));
    }
    if (*method == "Runtime.evaluate") {
      object_created = true;
      result.Set("result", base::DictValue().Set("objectId", "session-object"));
    }
    if (*method == "DOM.requestNode") {
      EXPECT_TRUE(dom_enabled);
      EXPECT_TRUE(css_enabled);
      EXPECT_TRUE(object_created);
      EXPECT_EQ("session-object", *command.FindDict("params")->FindString("objectId"));
      result.Set("nodeId", 7);
    }
    response.Set("result", std::move(result));
    std::string json;
    base::JSONWriter::Write(response, &json);
    client->DispatchProtocolMessage(this, base::as_byte_span(json));
  }
  int attachments = 0;
  bool dom_enabled = false;
  bool css_enabled = false;
  bool object_created = false;
 private:
  ~InspectorSessionHost() override = default;
};

TEST(ShaarDevToolsTest, InspectorSequenceKeepsDomainsNodesAndObjectsInOneSession) {
  base::test::TaskEnvironment tasks;
  auto host = base::MakeRefCounted<InspectorSessionHost>();
  const char* commands[] = {
      R"({"id":1,"method":"Page.enable"})",
      R"({"id":2,"method":"DOM.enable"})",
      R"({"id":3,"method":"DOM.getDocument"})",
      R"({"id":4,"method":"CSS.enable"})",
      R"({"id":5,"method":"Runtime.evaluate","params":{"expression":"document.body"}})",
      R"({"id":6,"method":"DOM.requestNode","params":{"objectId":"session-object"}})"};
  for (size_t i = 0; i < std::size(commands); ++i) {
    CapturedReply reply;
    ASSERT_TRUE(StartProtocolRequest(host, i + 1, &CaptureReply, &reply, commands[i]));
    tasks.RunUntilIdle();
    EXPECT_EQ(SHAAR_OK, reply.code);
  }
  EXPECT_EQ(1, host->attachments);
  EXPECT_TRUE(host->IsAttached());
  auto other = base::MakeRefCounted<InspectorSessionHost>();
  EXPECT_FALSE(other->dom_enabled);
  CloseProtocolSessionForTesting(host.get());
  EXPECT_FALSE(host->IsAttached());
}

class PendingSessionHost final : public content::MockDevToolsAgentHost {
 public:
  void DispatchProtocolMessage(content::DevToolsAgentHostClient*,
                               base::span<const uint8_t>) override {}
  void CloseTarget() {
    auto* client = client_.get();
    client_ = nullptr;
    client->AgentHostClosed(this);
  }
 private:
  ~PendingSessionHost() override = default;
};

TEST(ShaarDevToolsTest, TargetClosureFailsActiveAndQueuedRequests) {
  base::test::TaskEnvironment tasks;
  auto host = base::MakeRefCounted<PendingSessionHost>();
  CapturedReply first, second;
  ASSERT_TRUE(StartProtocolRequest(host, 1, &CaptureReply, &first,
                                  R"({"id":1,"method":"DOM.enable"})"));
  ASSERT_TRUE(StartProtocolRequest(host, 2, &CaptureReply, &second,
                                  R"({"id":2,"method":"DOM.getDocument"})"));
  host->CloseTarget();
  tasks.RunUntilIdle();
  EXPECT_EQ(SHAAR_NOT_FOUND, first.code);
  EXPECT_EQ(SHAAR_NOT_FOUND, second.code);
  EXPECT_EQ(1u, first.request_id);
  EXPECT_EQ(2u, second.request_id);
  EXPECT_FALSE(host->IsAttached());
}

TEST(ShaarDevToolsTest, PersistentSessionDropsExecutionContextOnNavigation) {
  base::test::TaskEnvironment tasks;
  auto host = base::MakeRefCounted<MainFrameContextAgentHost>("main-frame");
  const std::string command = R"({"id":44,"method":"Runtime.evaluate","params":{"expression":"document.body"}})";
  CapturedReply before, after;
  ASSERT_TRUE(StartProtocolRequest(host, 44, &CaptureReply, &before, command, "main-frame"));
  tasks.RunUntilIdle();
  EXPECT_EQ(SHAAR_OK, before.code);
  EXPECT_EQ(27, host->evaluation.FindDict("params")->FindInt("contextId"));
  host->NavigateToNewContext();
  ASSERT_TRUE(StartProtocolRequest(host, 44, &CaptureReply, &after, command, "main-frame"));
  tasks.RunUntilIdle();
  EXPECT_EQ(SHAAR_OK, after.code);
  EXPECT_EQ(81, host->evaluation.FindDict("params")->FindInt("contextId"));
  EXPECT_EQ(2, host->runtime_enables);
  CloseProtocolSessionForTesting(host.get());
}

TEST(ShaarDevToolsTest, CommandMapIsCapabilityScoped) {
  EXPECT_STREQ("DOM.getDocument",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                              SHAAR_DEVTOOLS_DOM_GET_DOCUMENT));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                           SHAAR_DEVTOOLS_DOM_GET_DOCUMENT));
  EXPECT_STREQ("Emulation.setLocaleOverride",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_EMULATION_SET_LOCALE_OVERRIDE));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                           SHAAR_DEVTOOLS_NETWORK_GET_COOKIES));
  EXPECT_STREQ("Network.deleteCookies",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_NETWORK_DELETE_COOKIES));
  EXPECT_STREQ("Page.captureScreenshot",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_PAGE_CAPTURE_SCREENSHOT));
  EXPECT_STREQ("Page.handleJavaScriptDialog",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_PAGE_HANDLE_JAVASCRIPT_DIALOG));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                           SHAAR_DEVTOOLS_PAGE_HANDLE_JAVASCRIPT_DIALOG));
}

TEST(ShaarDevToolsTest, QuitDialogCancellationIsRestrictedToTestingProbes) {
  const std::string envelope =
      R"({"schemaVersion":1,"capability":2,"command":45,"probeQuitDialogCancellation":true,"params":{"accept":false}})";
  std::string encoded;
  std::string reason;
  {
    base::ScopedEnvironmentVariableOverride env("SHAAR_ENGINE_TESTING", "0");
    EXPECT_EQ(SHAAR_POLICY_BLOCKED,
              EncodeProtocolRequest(Bytes(envelope), 44, &encoded, &reason));
  }
  base::ScopedEnvironmentVariableOverride env("SHAAR_ENGINE_TESTING", "1");
  EXPECT_EQ(SHAAR_OK,
            EncodeProtocolRequest(Bytes(envelope), 44, &encoded, &reason))
      << reason;
  EXPECT_NE(std::string::npos, encoded.find("Page.handleJavaScriptDialog"));
  EXPECT_EQ(std::string::npos, encoded.find("probeQuitDialogCancellation"));
  for (const std::string invalid : {
           R"({"schemaVersion":1,"capability":2,"command":45,"params":{"accept":false}})",
           R"({"schemaVersion":1,"capability":2,"command":45,"probeQuitDialogCancellation":true,"params":{"accept":true}})",
           R"({"schemaVersion":1,"capability":2,"command":45,"probeQuitDialogCancellation":true,"params":{"accept":false,"promptText":"unused"}})",
           R"({"schemaVersion":1,"capability":1,"command":45,"probeQuitDialogCancellation":true,"params":{"accept":false}})"}) {
    EXPECT_NE(SHAAR_OK,
              EncodeProtocolRequest(Bytes(invalid), 44, &encoded, &reason));
  }
}

TEST(ShaarDevToolsTest, SafeAreaInsetsAreBoundedAndDeveloperOnly) {
  EXPECT_STREQ("Emulation.setSafeAreaInsetsOverride",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_EMULATION_SET_SAFE_AREA_INSETS_OVERRIDE));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                           SHAAR_DEVTOOLS_EMULATION_SET_SAFE_AREA_INSETS_OVERRIDE));
  for (const std::string args : {
           R"({"schemaVersion":1,"capability":2,"command":44,"params":{"insets":{"top":59,"bottom":34,"topMax":59,"bottomMax":34}}})",
           R"({"schemaVersion":1,"capability":2,"command":44,"params":{"insets":{}}})"}) {
    std::string output;
    std::string reason;
    EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(Bytes(args), 44, &output, &reason))
        << reason;
    EXPECT_NE(std::string::npos,
              output.find("Emulation.setSafeAreaInsetsOverride"));
  }
  for (const std::string args : {
           R"({"schemaVersion":1,"capability":1,"command":44,"params":{"insets":{}}})",
           R"({"schemaVersion":1,"capability":2,"command":44,"params":{}})",
           R"({"schemaVersion":1,"capability":2,"command":44,"params":{"insets":{"top":-1}}})",
           R"({"schemaVersion":1,"capability":2,"command":44,"params":{"insets":{"top":201}}})",
           R"({"schemaVersion":1,"capability":2,"command":44,"params":{"insets":{"top":1.5}}})",
           R"({"schemaVersion":1,"capability":2,"command":44,"params":{"insets":{"unreviewed":1}}})"}) {
    std::string output;
    std::string reason;
    EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(Bytes(args), 44, &output, &reason));
    EXPECT_TRUE(output.empty());
  }
}

TEST(ShaarDevToolsTest, PageDisableUsesId63WithoutChangingDialogProbe) {
  for (int capability : {1, 2}) {
    std::string output;
    std::string reason;
    const std::string args = "{\"schemaVersion\":1,\"capability\":" +
                             std::to_string(capability) +
                             ",\"command\":63,\"params\":{}}";
    EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(Bytes(args), 63, &output, &reason))
        << reason;
    EXPECT_NE(std::string::npos, output.find("Page.disable"));
  }
  std::string output;
  std::string reason;
  EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":63,"params":{"extra":true}})"),
      63, &output, &reason));
  EXPECT_EQ(SHAAR_DEVTOOLS_PAGE_HANDLE_JAVASCRIPT_DIALOG, 45);
}

TEST(ShaarDevToolsTest, ForcePseudoStateIsInspectorOnlyAndCommand64) {
  std::string output;
  std::string reason;
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":1,"command":64,"params":{"nodeId":7,"forcedPseudoClasses":["hover","focus-visible"]}})"),
      64, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("CSS.forcePseudoState"));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":1,"command":64,"params":{"nodeId":7,"forcedPseudoClasses":[]}})"),
      64, &output, &reason)) << reason;
  EXPECT_STREQ("CSS.forcePseudoState",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                              SHAAR_DEVTOOLS_CSS_FORCE_PSEUDO_STATE));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                           SHAAR_DEVTOOLS_CSS_FORCE_PSEUDO_STATE));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":1,"command":63,"params":{}})"),
      63, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Page.disable"));
  EXPECT_EQ(std::string::npos, output.find("CSS.forcePseudoState"));
  for (const char* args : {
           R"({"schemaVersion":1,"capability":2,"command":64,"params":{"nodeId":7,"forcedPseudoClasses":["hover"]}})",
           R"({"schemaVersion":1,"capability":1,"command":64,"params":{"nodeId":7,"forcedPseudoClasses":["target"]}})",
           R"({"schemaVersion":1,"capability":1,"command":64,"params":{"nodeId":7,"forcedPseudoClasses":["hover","hover"]}})",
           R"({"schemaVersion":1,"capability":1,"command":64,"params":{"nodeId":7,"forcedPseudoClasses":["hover","active","focus","focus-visible","focus-within","hover"]}})",
           R"({"schemaVersion":1,"capability":1,"command":64,"params":{"forcedPseudoClasses":["hover"]}})",
           R"({"schemaVersion":1,"capability":1,"command":64,"params":{"nodeId":7}})",
           R"({"schemaVersion":1,"capability":1,"command":64,"params":{"nodeId":7,"forcedPseudoClasses":["hover"],"extra":true}})",
           R"({"schemaVersion":1,"capability":1,"command":62,"params":{"nodeId":7,"forcedPseudoClasses":["hover"]}})"}) {
    EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(Bytes(args), 64, &output, &reason))
        << args;
  }
}

TEST(ShaarDevToolsTest, TouchEmulationIsDeveloperOnlyAndCommand65) {
  std::string output;
  std::string reason;
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":65,"params":{"enabled":true}})"),
      65, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Emulation.setTouchEmulationEnabled"));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":65,"params":{"enabled":false}})"),
      65, &output, &reason)) << reason;
  EXPECT_STREQ("Emulation.setTouchEmulationEnabled",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_EMULATION_SET_TOUCH_EMULATION_ENABLED));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                           SHAAR_DEVTOOLS_EMULATION_SET_TOUCH_EMULATION_ENABLED));
  for (const char* args : {
           R"({"schemaVersion":1,"capability":1,"command":65,"params":{"enabled":true}})",
           R"({"schemaVersion":1,"capability":2,"command":65,"params":{}})",
           R"({"schemaVersion":1,"capability":2,"command":65,"params":{"enabled":true,"extra":1}})",
           R"({"schemaVersion":1,"capability":2,"command":66,"params":{"enabled":true}})"}) {
    EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(Bytes(args), 65, &output, &reason))
        << args;
  }
}

TEST(ShaarDevToolsTest, RenderingOverlayCommandsAreDeveloperOnly) {
  std::string output;
  std::string reason;
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":19,"params":{}})"),
      19, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Overlay.enable"));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":20,"params":{}})"),
      20, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Overlay.disable"));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":66,"params":{"result":true}})"),
      66, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Overlay.setShowPaintRects"));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":67,"params":{"result":false}})"),
      67, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Overlay.setShowLayoutShiftRegions"));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":68,"params":{"show":true}})"),
      68, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Overlay.setShowFPSCounter"));
  EXPECT_STREQ("Overlay.setShowPaintRects",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_PAINT_RECTS));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                           SHAAR_DEVTOOLS_OVERLAY_SET_SHOW_PAINT_RECTS));
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":66,"params":{}})"),
      66, &output, &reason));
  EXPECT_EQ("DevTools command is missing required parameters", reason);
  EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":66,"params":{"result":true,"extra":true}})"),
      66, &output, &reason));
  EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":68,"params":{"result":true}})"),
      68, &output, &reason));
  EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":1,"command":66,"params":{"result":true}})"),
      66, &output, &reason));
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":99,"params":{}})"),
      93, &output, &reason));
  EXPECT_EQ("unknown DevTools capability or command", reason);
}

TEST(ShaarDevToolsTest, CacheDisabledIsDeveloperOnlyAndCommand69) {
  EXPECT_STREQ("Network.setCacheDisabled",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_NETWORK_SET_CACHE_DISABLED));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                           SHAAR_DEVTOOLS_NETWORK_SET_CACHE_DISABLED));
  const std::string allowed =
      R"({"schemaVersion":1,"capability":2,"command":69,"params":{"cacheDisabled":true}})";
  std::string output;
  std::string reason;
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(Bytes(allowed), 44, &output, &reason))
      << reason;
  EXPECT_NE(std::string::npos, output.find("Network.setCacheDisabled"));
  EXPECT_NE(std::string::npos, output.find("cacheDisabled"));
  for (const std::string args : {
           R"({"schemaVersion":1,"capability":1,"command":69,"params":{"cacheDisabled":true}})",
           R"({"schemaVersion":1,"capability":2,"command":69,"params":{}})",
           R"({"schemaVersion":1,"capability":2,"command":69,"params":{"cacheDisabled":true,"extra":1}})",
           R"({"schemaVersion":1,"capability":2,"command":99,"params":{"cacheDisabled":true}})"}) {
    std::string rejected;
    std::string rejectReason;
    EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(Bytes(args), 44, &rejected, &rejectReason));
    EXPECT_TRUE(rejected.empty());
  }
}

TEST(ShaarDevToolsTest, EmptyTimezoneAndLocaleClearTheOverride) {
  std::string output;
  std::string reason;
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":33,"params":{"timezoneId":""}})"),
      33, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Emulation.setTimezoneOverride"));
  EXPECT_NE(std::string::npos, output.find("\"timezoneId\":\"\""));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":34,"params":{"locale":""}})"),
      34, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Emulation.setLocaleOverride"));
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":33,"params":{}})"),
      33, &output, &reason));
  EXPECT_EQ("DevTools command is missing required parameters", reason);
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":34,"params":{}})"),
      34, &output, &reason));
}

TEST(ShaarDevToolsTest, IdleOverrideIsDeveloperOnly) {
  std::string output;
  std::string reason;
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":70,"params":{"isUserActive":false,"isScreenUnlocked":true}})"),
      70, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Emulation.setIdleOverride"));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":71,"params":{}})"),
      71, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Emulation.clearIdleOverride"));
  EXPECT_STREQ("Emulation.setIdleOverride",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_EMULATION_SET_IDLE_OVERRIDE));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                           SHAAR_DEVTOOLS_EMULATION_SET_IDLE_OVERRIDE));
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":70,"params":{}})"),
      70, &output, &reason));
  EXPECT_EQ("DevTools command is missing required parameters", reason);
  EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":70,"params":{"isUserActive":true}})"),
      70, &output, &reason));
  EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":1,"command":70,"params":{"isUserActive":true,"isScreenUnlocked":true}})"),
      70, &output, &reason));
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":99,"params":{}})"),
      93, &output, &reason));
  EXPECT_EQ("unknown DevTools capability or command", reason);
}

TEST(ShaarDevToolsTest, CoverageCommandsStayWithinCapabilities) {
  std::string output;
  std::string reason;
  EXPECT_STREQ("CSS.enable", ProtocolMethod(
      SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER, SHAAR_DEVTOOLS_CSS_ENABLE));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":72,"params":{"detailed":true}})"),
      72, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Profiler.startPreciseCoverage"));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":73,"params":{}})"),
      73, &output, &reason)) << reason;
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":1,"command":75,"params":{}})"),
      75, &output, &reason)) << reason;
  EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":1,"command":72,"params":{}})"),
      72, &output, &reason));
  EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":72,"params":{"detailed":"yes"}})"),
      72, &output, &reason));
}

TEST(ShaarDevToolsTest, HeapProfilerIsDeveloperOnlyAndCommands77Through79) {
  std::string output;
  std::string reason;
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":77,"params":{}})"),
      77, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("HeapProfiler.takeHeapSnapshot"));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":77,"params":{"reportProgress":true,"captureNumericValue":false,"exposeInternals":true}})"),
      77, &output, &reason)) << reason;
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":78,"params":{"trackAllocations":true}})"),
      78, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("HeapProfiler.startTrackingHeapObjects"));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":79,"params":{"reportProgress":false,"treatGlobalObjectsAsRoots":true,"captureNumericValue":false,"exposeInternals":false}})"),
      79, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("HeapProfiler.stopTrackingHeapObjects"));
  EXPECT_STREQ("HeapProfiler.takeHeapSnapshot",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_HEAP_PROFILER_TAKE_HEAP_SNAPSHOT));
  EXPECT_STREQ("HeapProfiler.startTrackingHeapObjects",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_HEAP_PROFILER_START_TRACKING_HEAP_OBJECTS));
  EXPECT_STREQ("HeapProfiler.stopTrackingHeapObjects",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_HEAP_PROFILER_STOP_TRACKING_HEAP_OBJECTS));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                           SHAAR_DEVTOOLS_HEAP_PROFILER_TAKE_HEAP_SNAPSHOT));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                           SHAAR_DEVTOOLS_HEAP_PROFILER_START_TRACKING_HEAP_OBJECTS));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                           SHAAR_DEVTOOLS_HEAP_PROFILER_STOP_TRACKING_HEAP_OBJECTS));
  EXPECT_STREQ("Emulation.setTouchEmulationEnabled",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_EMULATION_SET_TOUCH_EMULATION_ENABLED));
  EXPECT_STREQ("Network.setCacheDisabled",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_NETWORK_SET_CACHE_DISABLED));
  EXPECT_STREQ("Emulation.setIdleOverride",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_EMULATION_SET_IDLE_OVERRIDE));
  EXPECT_STREQ("Emulation.clearIdleOverride",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_EMULATION_CLEAR_IDLE_OVERRIDE));
  EXPECT_STREQ("Profiler.startPreciseCoverage",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_PROFILER_START_PRECISE_COVERAGE));
  EXPECT_STREQ("CSS.stopRuleUsageTracking",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_CSS_STOP_RULE_USAGE_TRACKING));
  for (const char* args : {
           R"({"schemaVersion":1,"capability":1,"command":77,"params":{}})",
           R"({"schemaVersion":1,"capability":1,"command":78,"params":{"trackAllocations":true}})",
           R"({"schemaVersion":1,"capability":1,"command":79,"params":{}})",
           R"({"schemaVersion":1,"capability":2,"command":77,"params":{"reportProgress":1}})",
           R"({"schemaVersion":1,"capability":2,"command":78,"params":{"trackAllocations":"yes"}})",
           R"({"schemaVersion":1,"capability":2,"command":79,"params":{"extra":true}})",
           R"({"schemaVersion":1,"capability":2,"command":77,"params":{"reportProgress":true,"unreviewed":false}})"}) {
    EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(Bytes(args), 77, &output, &reason))
        << args;
  }
}

TEST(ShaarDevToolsTest, EventListenersAreInspectorOnlyAndBounded) {
  std::string output;
  std::string reason;
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":1,"command":80,"params":{"objectId":"node-1","depth":1}})"),
      80, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("DOMDebugger.getEventListeners"));
  EXPECT_EQ(nullptr, ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                                    SHAAR_DEVTOOLS_DOM_DEBUGGER_GET_EVENT_LISTENERS));
  EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":1,"command":80,"params":{"objectId":""}})"),
      80, &output, &reason));
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":1,"command":61,"params":{"objectId":"node-1","functionDeclaration":"function(type, listener, useCapture){this.removeEventListener(type, listener, useCapture);}","arguments":[{"value":"click"},{"objectId":"handler-1"},{"value":false}]}})"),
      61, &output, &reason)) << reason;
}

TEST(ShaarDevToolsTest, EncodesOnlyFixedMethodsWithNumericRequestIDs) {
  const std::string args =
      R"({"schemaVersion":1,"capability":1,"command":6,"params":{"depth":2}})";
  std::string output;
  std::string reason;
  EXPECT_EQ(SHAAR_OK,
            EncodeProtocolRequest(Bytes(args), 44, &output, &reason));
  EXPECT_NE(std::string::npos, output.find("DOM.getDocument"));
  EXPECT_NE(std::string::npos, output.find("\"id\":44"));
  EXPECT_EQ(std::string::npos, output.find("methodName"));
}

TEST(ShaarDevToolsTest, RejectsUnknownFieldsMalformedJSONAndForbiddenCommands) {
  for (const std::string args : {
           R"({"schemaVersion":1,"capability":1,"command":6,"params":{},"method":"Page.navigate"})",
           R"({bad json)",
           R"({"schemaVersion":1,"capability":1,"command":41,"params":{}})",
           R"({"schemaVersion":1,"capability":1,"command":6,"params":{"depth":2,"unreviewed":true}})",
           R"({"schemaVersion":1,"capability":3,"command":6,"params":{}})"}) {
    std::string output;
    std::string reason;
    EXPECT_NE(SHAAR_OK,
              EncodeProtocolRequest(Bytes(args), 7, &output, &reason));
    EXPECT_TRUE(output.empty());
  }
}

TEST(ShaarDevToolsTest, DeveloperCookieCommandsRequireScopedParameters) {
  for (
      const std::string args :
      {R"({"schemaVersion":1,"capability":2,"command":41,"params":{"urls":["https://example.com"]}})",
       R"({"schemaVersion":1,"capability":2,"command":42,"params":{"name":"session","value":"v","url":"https://example.com"}})",
       R"({"schemaVersion":1,"capability":2,"command":43,"params":{"name":"session","url":"https://example.com"}})"}) {
    std::string output;
    std::string reason;
    EXPECT_EQ(SHAAR_OK,
              EncodeProtocolRequest(Bytes(args), 44, &output, &reason))
        << reason;
    EXPECT_NE(std::string::npos, output.find("Network."));
  }
  for (
      const std::string args :
      {R"({"schemaVersion":1,"capability":2,"command":42,"params":{"name":"session","url":"https://example.com"}})",
       R"({"schemaVersion":1,"capability":2,"command":43,"params":{"name":"session"}})",
       R"({"schemaVersion":1,"capability":1,"command":41,"params":{}})"}) {
    std::string output;
    std::string reason;
    EXPECT_NE(SHAAR_OK,
              EncodeProtocolRequest(Bytes(args), 44, &output, &reason));
  }
}

TEST(ShaarDevToolsTest, RejectsEmptyZeroAndOutOfRangeRequestIDs) {
  const std::string args =
      R"({"schemaVersion":1,"capability":2,"command":15,"params":{}})";
  std::string output;
  std::string reason;
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
            EncodeProtocolRequest(Bytes(args), 0, &output, &reason));
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
            EncodeProtocolRequest(Bytes(args), UINT64_MAX, &output, &reason));
}

TEST(ShaarDevToolsTest, RequiresTypedParametersForStateChangingCommands) {
  for (const std::string args : {
           R"({"schemaVersion":1,"capability":1,"command":1,"params":{}})",
           R"({"schemaVersion":1,"capability":1,"command":12,"params":{"nodeId":"7"}})",
           R"({"schemaVersion":1,"capability":2,"command":29,"params":{"offline":true}})"}) {
    std::string output;
    std::string reason;
    EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
              EncodeProtocolRequest(Bytes(args), 8, &output, &reason));
    EXPECT_EQ("DevTools command is missing required parameters", reason);
  }
}

TEST(ShaarDevToolsTest, RuntimeEvaluationCannotRequestElevatedPrivileges) {
  for (const std::string args : {
           R"({"schemaVersion":1,"capability":1,"command":1,"params":{"expression":"1","includeCommandLineAPI":true}})",
           R"({"schemaVersion":1,"capability":2,"command":1,"params":{"expression":"1","userGesture":true}})",
           R"({"schemaVersion":1,"capability":1,"command":1,"params":{"expression":"1","allowUnsafeEvalBlockedByCSP":true}})"}) {
    std::string output;
    std::string reason;
    EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
              EncodeProtocolRequest(Bytes(args), 9, &output, &reason));
    EXPECT_EQ("DevTools command parameters are invalid", reason);
  }
}

TEST(ShaarDevToolsTest, ScopeIdentityAndRuntimePolicyFailClosed) {
  shaar_scope regular{sizeof(shaar_scope),
                      reinterpret_cast<shaar_profile*>(1), nullptr};
  DevToolsTargetIdentity identity{"profile-a", "", "window-a", "tab-a"};
  EXPECT_TRUE(IsValidTargetIdentity(regular, "tab-a", identity));
  EXPECT_FALSE(IsValidTargetIdentity(regular, "tab-b", identity));
  identity.session_id = "private-a";
  EXPECT_FALSE(IsValidTargetIdentity(regular, "tab-a", identity));

  FakeDevToolsRuntime runtime;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* contents = reinterpret_cast<content::WebContents*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* tab = reinterpret_cast<shaar_tab*>(3);
  DevToolsTargetIdentity resolved;
  EXPECT_TRUE(runtime.ResolveTarget(engine, regular, window, tab, contents,
                                    &resolved));
  EXPECT_TRUE(IsValidTargetIdentity(regular, "tab-a", resolved));
  runtime.allow_target = false;
  EXPECT_FALSE(runtime.ResolveTarget(engine, regular, window, tab, contents,
                                     &resolved));
  runtime.allow_target = true;
  EXPECT_TRUE(PolicyAllowsOperation(&runtime, engine, regular, contents,
                                    SHAAR_OP_DEVTOOLS_UI_SHOW, 0));
  EXPECT_FALSE(PolicyAllowsOperation(nullptr, engine, regular, contents,
                                     SHAAR_OP_DEVTOOLS_UI_SHOW, 0));
  EXPECT_FALSE(PolicyAllowsOperation(&runtime, engine, regular, contents,
                                     SHAAR_OP_DEVTOOLS_CONTROL_ENABLE, 0));
  runtime.allow_operation = false;
  EXPECT_FALSE(PolicyAllowsOperation(&runtime, engine, regular, contents,
                                     SHAAR_OP_DEVTOOLS_CALL, 1));

  shaar_scope private_scope{sizeof(shaar_scope), nullptr,
                            reinterpret_cast<shaar_private_session*>(4)};
  runtime.session_id = "private-a";
  EXPECT_TRUE(runtime.ResolveTarget(engine, private_scope, window, tab, contents,
                                    &resolved));
  EXPECT_TRUE(IsValidTargetIdentity(private_scope, "tab-a", resolved));
}

TEST(ShaarDevToolsTest, FrontendStateEventCarriesOnlyExactScopeAndState) {
  CapturedEvent captured;
  shaar_engine engine;
  engine.on_event = &CaptureEvent;
  engine.event_context = &captured;
  const DevToolsTargetIdentity identity{"profile-a", "private-a", "window-a",
                                        "tab-a"};
  EmitFrontendStateEvent(&engine, identity, true);
  EXPECT_EQ(SHAAR_EVENT_DEVTOOLS, captured.event.kind);
  EXPECT_EQ("profile-a", captured.profile);
  EXPECT_EQ("private-a", captured.session);
  EXPECT_EQ("window-a", captured.window);
  EXPECT_EQ("tab-a", captured.tab);
  EXPECT_EQ(
      R"({"schemaVersion":1,"kind":"frontendState","open":true})",
      captured.payload);
  EXPECT_EQ(1u, captured.event.sequence);
}

TEST(ShaarDevToolsTest, ProtocolClientKeepsSessionUntilTargetCloses) {
  base::test::TaskEnvironment tasks;
  auto host = base::MakeRefCounted<ReplyingAgentHost>();
  CapturedReply captured;
  ASSERT_TRUE(StartProtocolRequest(host, 44, &CaptureReply, &captured,
                                   R"({"id":44,"method":"DOM.getDocument"})"));
  EXPECT_TRUE(host->IsAttached());
  EXPECT_NE(std::string::npos, host->request.find("DOM.getDocument"));
  tasks.RunUntilIdle();
  EXPECT_TRUE(host->IsAttached());
  CloseProtocolSessionForTesting(host.get());
  EXPECT_FALSE(host->IsAttached());
  EXPECT_EQ(44u, captured.request_id);
  EXPECT_EQ(SHAAR_OK, captured.code);
  auto payload = base::JSONReader::Read(captured.payload, base::JSON_PARSE_RFC);
  ASSERT_TRUE(payload);
  ASSERT_TRUE(payload->is_dict());
  EXPECT_EQ(1, payload->GetDict().FindInt("schemaVersion"));
  const auto* result = payload->GetDict().FindDict("result");
  ASSERT_NE(nullptr, result);
  EXPECT_EQ(7, result->FindInt("value"));
}

TEST(ShaarDevToolsTest, ProtocolClientPreservesProtocolErrorMessage) {
  base::test::TaskEnvironment tasks;
  auto host = base::MakeRefCounted<ReplyingAgentHost>(
      R"({"id":44,"error":{"code":-32601,"message":"Method not found"}})");
  CapturedReply captured;
  ASSERT_TRUE(StartProtocolRequest(host, 44, &CaptureReply, &captured,
                                   R"({"id":44,"method":"Runtime.evaluate"})"));
  tasks.RunUntilIdle();
  EXPECT_TRUE(host->IsAttached());
  CloseProtocolSessionForTesting(host.get());
  EXPECT_FALSE(host->IsAttached());
  EXPECT_EQ(SHAAR_CHROMIUM_ERROR, captured.code);
  EXPECT_EQ("Method not found", captured.message);
}

class ScopedProtocolHost final : public content::MockDevToolsAgentHost {
 public:
  ScopedProtocolHost(content::WebContents* contents, std::string type)
      : contents_(contents), type_(std::move(type)) {}
  content::WebContents* GetWebContents() override { return contents_; }
  std::string GetType() override { return type_; }

 private:
  ~ScopedProtocolHost() override = default;
  content::WebContents* contents_;
  std::string type_;
};

TEST(ShaarDevToolsTest, ProtocolRequiresExactPageTargetForScopedTab) {
  auto* tab = reinterpret_cast<content::WebContents*>(1);
  auto* other_tab = reinterpret_cast<content::WebContents*>(2);
  auto page = base::MakeRefCounted<ScopedProtocolHost>(
      tab, content::DevToolsAgentHost::kTypePage);
  auto tab_target = base::MakeRefCounted<ScopedProtocolHost>(
      tab, content::DevToolsAgentHost::kTypeTab);
  EXPECT_TRUE(IsProtocolPageTargetFor(tab, page.get()));
  EXPECT_FALSE(IsProtocolPageTargetFor(other_tab, page.get()));
  EXPECT_FALSE(IsProtocolPageTargetFor(tab, tab_target.get()));
  EXPECT_FALSE(IsProtocolPageTargetFor(nullptr, page.get()));
  EXPECT_FALSE(IsProtocolPageTargetFor(tab, nullptr));
}

TEST(ShaarDevToolsTest, CaptureRejectsUnownedWindowTabPair) {
  shaar::windows_tabs::BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* owned_window = reinterpret_cast<shaar_window*>(2);
  auto* other_window = reinterpret_cast<shaar_window*>(3);
  auto* tab = reinterpret_cast<shaar_tab*>(4);
  auto* browser = reinterpret_cast<Browser*>(5);
  auto* contents = reinterpret_cast<content::WebContents*>(6);
  registry.BindWindow(engine, owned_window, browser);
  registry.BindTab(engine, owned_window, tab, "tab-a", browser, contents);
  shaar::ShaarEngineContext context{};
  context.browser_tabs = &registry;
  shaar_scope scope{sizeof(shaar_scope), reinterpret_cast<shaar_profile*>(7), nullptr};
  CapturedReply captured;
  shaar_error error{};
  error.size = sizeof(error);
  EXPECT_EQ(SHAAR_NOT_FOUND,
            HandleDevToolsOperation(&context, engine, scope, other_window, tab,
                                    SHAAR_OP_PROBE_CAPTURE_TAB,
                                    Bytes(R"({"schemaVersion":1})"), 44,
                                    &CaptureReply, &captured, &error));
  EXPECT_EQ(SHAAR_NOT_FOUND, error.code);
  EXPECT_EQ(0u, captured.request_id);
}

class ShaarPrivateDevToolsPageTargetTest
    : public content::RenderViewHostTestHarness {
 protected:
  std::unique_ptr<content::BrowserContext> CreateBrowserContext() override {
    auto context = std::make_unique<content::TestBrowserContext>();
    context->set_is_off_the_record(true);
    return context;
  }
};

TEST_F(ShaarPrivateDevToolsPageTargetTest, ProtocolUsesPrivatePageTarget) {
  ASSERT_TRUE(browser_context()->IsOffTheRecord());
  auto host = ProtocolAgentHostFor(web_contents());
  ASSERT_TRUE(host);
  EXPECT_EQ(content::DevToolsAgentHost::kTypePage, host->GetType());
  EXPECT_EQ(web_contents(), host->GetWebContents());
  auto tab_host =
      content::DevToolsAgentHost::GetOrCreateForTab(web_contents());
  ASSERT_TRUE(tab_host);
  EXPECT_NE(tab_host.get(), host.get());
}

TEST_F(ShaarPrivateDevToolsPageTargetTest,
       CrossSiteNavigationEvaluatesCurrentMainFrameDocument) {
  NavigateAndCommit(GURL("https://first.example.test/"));
  const std::string first_frame_id =
      web_contents()->GetPrimaryMainFrame()->GetDevToolsFrameToken().ToString();
  NavigateAndCommit(GURL("https://second.example.test/"));
  const std::string frame_id =
      web_contents()->GetPrimaryMainFrame()->GetDevToolsFrameToken().ToString();
  // CDP frame identity is stable across document navigations; the execution
  // context must be selected again for the newly committed document.
  ASSERT_EQ(first_frame_id, frame_id);
  ASSERT_EQ(GURL("https://second.example.test/"),
            web_contents()->GetLastCommittedURL());
  auto host = base::MakeRefCounted<MainFrameContextAgentHost>(frame_id);
  CapturedReply captured;
  ASSERT_TRUE(StartProtocolRequest(
      host, 44, &CaptureReply, &captured,
      R"({"id":44,"method":"Runtime.evaluate","params":{"expression":"!!document.documentElement","returnByValue":true}})",
      frame_id));
  task_environment()->RunUntilIdle();
  CloseProtocolSessionForTesting(host.get());
  const auto* params = host->evaluation.FindDict("params");
  ASSERT_NE(nullptr, params);
  EXPECT_EQ(27, params->FindInt("contextId"));
  EXPECT_EQ("!!document.documentElement", params->FindString("expression")
                                             ? *params->FindString("expression") : "");
  EXPECT_EQ(SHAAR_OK, captured.code);
  EXPECT_NE(std::string::npos,
            captured.payload.find("documentElementPresent"));
}

TEST_F(ShaarPrivateDevToolsPageTargetTest,
       HiddenProbeCaptureTemporarilyShowsRendererAndRestoresHiddenState) {
  web_contents()->WasHidden();
  ASSERT_EQ(content::Visibility::HIDDEN, web_contents()->GetVisibility());
  ASSERT_FALSE(web_contents()->IsBeingCaptured());

  auto capture = StartHiddenProbeCapture(web_contents());
  EXPECT_EQ(content::Visibility::VISIBLE, web_contents()->GetVisibility());
  EXPECT_TRUE(web_contents()->IsBeingCaptured());

  capture.RunAndReset();
  EXPECT_EQ(content::Visibility::HIDDEN, web_contents()->GetVisibility());
  EXPECT_FALSE(web_contents()->IsBeingCaptured());
}

TEST_F(ShaarPrivateDevToolsPageTargetTest,
       HiddenProbeCaptureRestoresOccludedState) {
  web_contents()->WasOccluded();
  ASSERT_EQ(content::Visibility::OCCLUDED, web_contents()->GetVisibility());

  auto capture = StartHiddenProbeCapture(web_contents());
  EXPECT_EQ(content::Visibility::VISIBLE, web_contents()->GetVisibility());

  capture.RunAndReset();
  EXPECT_EQ(content::Visibility::OCCLUDED, web_contents()->GetVisibility());
}


TEST(ShaarDevToolsTest, RendererVisibilityProbeIsExplicitTestingOnlyAndNotForwarded) {
  const std::string envelope = R"({"schemaVersion":1,"capability":2,"command":1,"probeVisibleForRenderer":true,"params":{"expression":"document.visibilityState","awaitPromise":true,"returnByValue":true}})";
  std::string encoded, reason;
  {
    base::ScopedEnvironmentVariableOverride env("SHAAR_ENGINE_TESTING", "0");
    EXPECT_EQ(SHAAR_POLICY_BLOCKED,
              EncodeProtocolRequest(Bytes(envelope), 44, &encoded, &reason));
  }
  base::ScopedEnvironmentVariableOverride env("SHAAR_ENGINE_TESTING", "1");
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(Bytes(envelope), 44, &encoded, &reason));
  EXPECT_EQ(std::string::npos, encoded.find("probeVisibleForRenderer"));
  auto value = base::JSONReader::Read(envelope, base::JSON_PARSE_RFC);
  value->GetDict().Set("capability", 1);
  std::string invalid;
  base::JSONWriter::Write(*value, &invalid);
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
            EncodeProtocolRequest(Bytes(invalid), 44, &encoded, &reason));
  value->GetDict().Set("capability", 2);
  value->GetDict().FindDict("params")->Set("awaitPromise", false);
  base::JSONWriter::Write(*value, &invalid);
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
            EncodeProtocolRequest(Bytes(invalid), 44, &encoded, &reason));
}

TEST(ShaarDevToolsTest, ProtocolReleasesVisibilityLeaseBeforeSuccessAndErrorReply) {
  base::test::TaskEnvironment tasks;
  for (const std::string response : {
           R"({"id":44,"result":{}})",
           R"({"id":44,"error":{"message":"failed"}})"}) {
    auto host = base::MakeRefCounted<ReplyingAgentHost>(response);
    bool restored = false;
    bool replied = false;
    std::pair<bool*, bool*> flags(&restored, &replied);
    ASSERT_TRUE(StartProtocolRequest(
        host, 44, [](void* context, const shaar_result*) {
          auto* flags = static_cast<std::pair<bool*, bool*>*>(context);
          EXPECT_TRUE(*flags->first);
          *flags->second = true;
        }, &flags, R"({"id":44,"method":"Runtime.evaluate"})", {},
        base::ScopedClosureRunner(base::BindOnce([](bool* flag) { *flag = true; }, &restored))));
    EXPECT_FALSE(restored);
    tasks.RunUntilIdle();
    EXPECT_TRUE(replied);
    CloseProtocolSessionForTesting(host.get());
  }
}

TEST(ShaarDevToolsTest, ProtocolReleasesVisibilityLeaseOnTimeoutAndClose) {
  base::test::TaskEnvironment tasks(base::test::TaskEnvironment::TimeSource::MOCK_TIME);
  for (bool timeout : {false, true}) {
    auto host = base::MakeRefCounted<content::MockDevToolsAgentHost>();
    bool restored = false;
    CapturedReply captured;
    ASSERT_TRUE(StartProtocolRequest(host, 44, &CaptureReply, &captured,
        R"({"id":44,"method":"Runtime.evaluate"})", {},
        base::ScopedClosureRunner(base::BindOnce([](bool* flag) { *flag = true; }, &restored))));
    if (timeout)
      tasks.FastForwardBy(base::Seconds(16));
    else
      CloseProtocolSessionForTesting(host.get());
    EXPECT_TRUE(restored);
    tasks.RunUntilIdle();
    EXPECT_EQ(timeout ? SHAAR_NOT_READY : SHAAR_NOT_FOUND, captured.code);
    if (timeout)
      CloseProtocolSessionForTesting(host.get());
  }
}

class HoldingEvaluateHost final : public content::MockDevToolsAgentHost {
 public:
  void DispatchProtocolMessage(content::DevToolsAgentHostClient* client,
                               base::span<const uint8_t> message) override {
    client_ = client;
    auto parsed = base::JSONReader::Read(
        std::string_view(reinterpret_cast<const char*>(message.data()),
                         message.size()),
        base::JSON_PARSE_RFC);
    ASSERT_TRUE(parsed && parsed->is_dict());
    const auto& command = parsed->GetDict();
    const auto* method = command.FindString("method");
    ASSERT_NE(nullptr, method);
    if (*method == "Runtime.enable") {
      base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
          FROM_HERE, base::BindOnce(&HoldingEvaluateHost::SendContext,
                                    base::WrapRefCounted(this)));
      return;
    }
    methods_.push_back(*method);
    if (*method == "Runtime.evaluate") {
      evaluate_id_ = command.FindInt("id");
      return;
    }
    const int id = command.FindInt("id").value_or(0);
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&HoldingEvaluateHost::SendResult,
                                  base::WrapRefCounted(this), id));
  }

  void ReplyToEvaluate() {
    if (evaluate_id_)
      SendResult(*evaluate_id_);
  }

  const std::vector<std::string>& methods() const { return methods_; }

 private:
  ~HoldingEvaluateHost() override = default;

  void SendContext() {
    if (!client_)
      return;
    const std::string message =
        R"({"method":"Runtime.executionContextCreated","params":{"context":{"id":27,"auxData":{"frameId":"main-frame","isDefault":true}}}})";
    client_->DispatchProtocolMessage(this, base::as_byte_span(message));
  }

  void SendResult(int id) {
    if (!client_)
      return;
    const std::string message =
        "{\"id\":" + std::to_string(id) + ",\"result\":{}}";
    client_->DispatchProtocolMessage(this, base::as_byte_span(message));
  }

  content::DevToolsAgentHostClient* client_ = nullptr;
  std::vector<std::string> methods_;
  std::optional<int> evaluate_id_;
};

TEST(ShaarDevToolsTest, AwaitPromiseEvaluateParksSoTheNextCommandCanRun) {
  base::test::TaskEnvironment tasks;
  auto host = base::MakeRefCounted<HoldingEvaluateHost>();
  CapturedReply hold;
  CapturedReply next;
  ASSERT_TRUE(StartProtocolRequest(
      host, 7, &CaptureReply, &hold,
      R"json({"id":7,"method":"Runtime.evaluate","params":{"expression":"new Promise(()=>{})","awaitPromise":true}})json",
      "main-frame"));
  ASSERT_TRUE(StartProtocolRequest(
      host, 8, &CaptureReply, &next,
      R"({"id":8,"method":"Page.disable","params":{}})"));
  tasks.RunUntilIdle();
  ASSERT_EQ(2u, host->methods().size());
  EXPECT_EQ("Runtime.evaluate", host->methods()[0]);
  EXPECT_EQ("Page.disable", host->methods()[1]);
  EXPECT_EQ(SHAAR_OK, next.code);
  EXPECT_EQ(SHAAR_CHROMIUM_ERROR, hold.code);
  host->ReplyToEvaluate();
  tasks.RunUntilIdle();
  EXPECT_EQ(SHAAR_OK, hold.code);
  CloseProtocolSessionForTesting(host.get());
}

TEST(ShaarDevToolsTest, EvaluateWithoutAwaitPromiseStaysSerial) {
  base::test::TaskEnvironment tasks;
  auto host = base::MakeRefCounted<HoldingEvaluateHost>();
  CapturedReply hold;
  CapturedReply next;
  ASSERT_TRUE(StartProtocolRequest(
      host, 7, &CaptureReply, &hold,
      R"({"id":7,"method":"Runtime.evaluate","params":{"expression":"1"}})",
      "main-frame"));
  ASSERT_TRUE(StartProtocolRequest(
      host, 8, &CaptureReply, &next,
      R"({"id":8,"method":"Page.disable","params":{}})"));
  tasks.RunUntilIdle();
  ASSERT_EQ(1u, host->methods().size());
  EXPECT_EQ("Runtime.evaluate", host->methods()[0]);
  EXPECT_EQ(SHAAR_CHROMIUM_ERROR, next.code);
  host->ReplyToEvaluate();
  tasks.RunUntilIdle();
  EXPECT_EQ(SHAAR_OK, hold.code);
  ASSERT_EQ(2u, host->methods().size());
  EXPECT_EQ("Page.disable", host->methods()[1]);
  EXPECT_EQ(SHAAR_OK, next.code);
  CloseProtocolSessionForTesting(host.get());
}

TEST_F(ShaarPrivateDevToolsPageTargetTest, RendererVisibilityRejectsOverlappingLease) {
  web_contents()->WasHidden();
  auto first = StartHiddenProbeCapture(web_contents());
  ASSERT_TRUE(first);
  auto second = StartHiddenProbeCapture(web_contents());
  EXPECT_FALSE(second);
  first.RunAndReset();
  EXPECT_EQ(content::Visibility::HIDDEN, web_contents()->GetVisibility());
  EXPECT_TRUE(StartHiddenProbeCapture(web_contents()));
  EXPECT_EQ(content::Visibility::HIDDEN, web_contents()->GetVisibility());
}

TEST(ShaarDevToolsTest, LifecycleEntryRegistersOnlyItsOperationRange) {
  ShaarModuleRegistry registry;
  shaar_devtools_register(&registry);
  EXPECT_NE(nullptr, registry.Find(SHAAR_OP_DEVTOOLS_CALL));
  EXPECT_NE(nullptr, registry.Find(SHAAR_OP_PROBE_CAPTURE_TAB));
  EXPECT_EQ(&HandleDevToolsOperation, registry.Find(SHAAR_OP_PROBE_TRUSTED_CLICK));
  EXPECT_EQ(&HandleDevToolsOperation, registry.Find(SHAAR_OP_PROBE_TRUSTED_SCROLL));
  EXPECT_EQ(&HandleDevToolsOperation, registry.Find(SHAAR_OP_PROBE_TRUSTED_TEXT));
  EXPECT_EQ(&HandleDevToolsOperation, registry.Find(SHAAR_OP_PROBE_NODE_LIVE));
  EXPECT_EQ(&HandleDevToolsOperation,
            registry.Find(SHAAR_OP_PROBE_POPUP_EVALUATE));
  EXPECT_EQ(&HandleDevToolsOperation,
            registry.Find(SHAAR_OP_PROBE_POPUP_CAPTURE));
  EXPECT_EQ(&HandleDevToolsOperation,
            registry.Find(SHAAR_OP_PROBE_POPUP_TRUSTED_CLICK));
  EXPECT_EQ(&HandleDevToolsOperation,
            registry.Find(SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_EVALUATE));
  EXPECT_EQ(&HandleDevToolsOperation,
            registry.Find(SHAAR_OP_PROBE_DEVTOOLS_FRONTEND_CAPTURE));
  EXPECT_NE(nullptr, registry.Find(SHAAR_OP_DEVTOOLS_UI_SHOW));
  EXPECT_NE(nullptr, registry.Find(SHAAR_OP_DEVTOOLS_CONTROL_STATUS));
  EXPECT_NE(nullptr, registry.Find(SHAAR_OP_DEVTOOLS_PANEL_OPEN));
  EXPECT_NE(nullptr, registry.Find(SHAAR_OP_DEVTOOLS_PANEL_SCREENCAST));
  EXPECT_NE(nullptr, registry.Find(SHAAR_OP_DEVTOOLS_PANEL_CLOSE));
  EXPECT_NE(nullptr, registry.Find(SHAAR_OP_DEVTOOLS_PANEL_GET_RESPONSE_BODY));
  EXPECT_NE(nullptr, registry.Find(SHAAR_OP_DEVTOOLS_PANEL_PHASE2_COMMAND));
  EXPECT_NE(nullptr, registry.Find(SHAAR_OP_DEVTOOLS_PANEL_NETWORK_RULES));
  EXPECT_EQ(nullptr, registry.Find(SHAAR_OP_MEDIA_GET_STATE));
  EXPECT_NE(nullptr, registry.FindModule(SHAAR_MODULE_DEVTOOLS));
}

TEST(ShaarDevToolsPanelTest, NetworkRulesUseOnlyValidatedFetchPatterns) {
  std::string output;
  EXPECT_TRUE(BuildNetworkRulesCommandForTesting(
      R"([{"method":"GET","url":"https://example.test/api?q=1","kind":"mock","status":201,"headers":[],"bodyBase64":"b2s=","redirectURL":"","delayMilliseconds":0},{"method":"GET","url":"https://example.test/api?q=1","kind":"responseHeaders","status":200,"headers":[{"name":"X-Test","value":"yes"}],"bodyBase64":"","redirectURL":"","delayMilliseconds":0}])",
      &output));
  EXPECT_NE(std::string::npos, output.find("Fetch.enable"));
  EXPECT_NE(std::string::npos, output.find("Request"));
  EXPECT_NE(std::string::npos, output.find("Response"));
  EXPECT_NE(std::string::npos, output.find("api\\\\?q=1"));
  EXPECT_TRUE(BuildNetworkRulesCommandForTesting("[]", &output));
  EXPECT_NE(std::string::npos, output.find("Fetch.disable"));
}

TEST(ShaarDevToolsPanelTest, NetworkRulesRejectUnboundedOrUnknownActions) {
  std::string output;
  EXPECT_FALSE(BuildNetworkRulesCommandForTesting(
      R"([{"method":"GET","url":"file:///secret","kind":"mock","status":200,"headers":[],"bodyBase64":"","redirectURL":"","delayMilliseconds":0}])",
      &output));
  EXPECT_FALSE(BuildNetworkRulesCommandForTesting(
      R"([{"method":"GET","url":"https://example.test/","kind":"evaluate","status":200,"headers":[],"bodyBase64":"","redirectURL":"","delayMilliseconds":0}])",
      &output));
  EXPECT_FALSE(BuildNetworkRulesCommandForTesting(
      R"([{"method":"GET","url":"https://example.test/","kind":"responseHeaders","status":200,"headers":[{"name":"X-Test","value":"bad\r\nheader"}],"bodyBase64":"","redirectURL":"","delayMilliseconds":0}])",
      &output));
}

TEST(ShaarDevToolsPanelTest, ProjectsBoundedDOMChanges) {
  std::string output;
  EXPECT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"DOM.childNodeInserted","params":{"parentNodeId":2,"previousNodeId":0,"node":{"nodeId":3,"nodeType":1,"nodeName":"DIV","nodeValue":"","attributes":["class","card"]},"secret":"not-projected"}})",
      9, &output));
  EXPECT_NE(std::string::npos, output.find("\"eventID\":21"));
  EXPECT_EQ(std::string::npos, output.find("not-projected"));
  EXPECT_FALSE(ProjectPanelEventForTesting(
      R"({"method":"DOM.childNodeInserted","params":{"parentNodeId":2}})",
      9, &output));
}

TEST(ShaarDevToolsPanelTest, ProjectsOnlyNamedFieldsFromAllowlistedEvents) {
  std::string output;
  EXPECT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Network.requestWillBeSent","params":{"requestId":"r1","request":{"url":"https://example.test","method":"GET","headers":{"Cookie":"secret"},"postData":"secret"}}})",
      42, &output));
  auto parsed = base::JSONReader::Read(output, base::JSON_PARSE_RFC);
  ASSERT_TRUE(parsed && parsed->is_dict());
  EXPECT_EQ(4, parsed->GetDict().FindInt("eventID"));
  EXPECT_EQ(42, parsed->GetDict().FindInt("leaseID"));
  EXPECT_EQ("r1", *parsed->GetDict().FindDict("data")->FindString("requestID"));
  EXPECT_EQ(std::string::npos, output.find("secret"));
  EXPECT_NE(std::string::npos, output.find("[redacted]"));
  EXPECT_FALSE(ProjectPanelEventForTesting(
      R"({"method":"Runtime.evaluate","params":{"expression":"secret"}})",
      42, &output));
  EXPECT_FALSE(ProjectPanelEventForTesting(
      R"({"method":"Page.screencastFrame","params":{"data":"raw"}})",
      42, &output));
  EXPECT_FALSE(ProjectPanelEventForTesting(
      R"({"method":"Network.requestWillBeSent","params":{}})",
      0, &output));
}

TEST(ShaarDevToolsPanelTest, ProjectsWebSocketLifecycleAndFrames) {
  std::string output;
  EXPECT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Network.webSocketCreated","params":{"requestId":"ws-1","url":"ws://example.test/socket","initiator":{"type":"script","stack":{"callFrames":[{"url":"secret"}]}}}})",
      42, &output));
  EXPECT_NE(std::string::npos, output.find("ws://example.test/socket"));
  EXPECT_EQ(std::string::npos, output.find("secret"));
  EXPECT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Network.webSocketHandshakeResponseReceived","params":{"requestId":"ws-1","response":{"status":101,"headers":{"Set-Cookie":"secret"}}}})",
      42, &output));
  EXPECT_NE(std::string::npos, output.find("101"));
  EXPECT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Network.webSocketFrameReceived","params":{"requestId":"ws-1","response":{"opcode":1,"payloadData":"echo-ready"}}})",
      42, &output));
  EXPECT_NE(std::string::npos, output.find("echo-ready"));
  EXPECT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Network.webSocketClosed","params":{"requestId":"ws-1","timestamp":1}})",
      42, &output));
}

TEST(ShaarDevToolsPanelTest, ProjectsCommittedDocumentFallbackWithMethod) {
  std::string request;
  std::string response;
  ASSERT_TRUE(ProjectCommittedDocumentForTesting(
      "navigation-17", "https://example.test/", "GET", 200, 42,
      &request, &response));
  auto request_event = base::JSONReader::Read(request, base::JSON_PARSE_RFC);
  auto response_event = base::JSONReader::Read(response, base::JSON_PARSE_RFC);
  ASSERT_TRUE(request_event && request_event->is_dict());
  ASSERT_TRUE(response_event && response_event->is_dict());
  const auto& request_data = *request_event->GetDict().FindDict("data");
  const auto& response_data = *response_event->GetDict().FindDict("data");
  EXPECT_EQ(4, request_event->GetDict().FindInt("eventID"));
  EXPECT_EQ("GET", *request_data.FindString("method"));
  EXPECT_EQ("navigation-17", *request_data.FindString("requestID"));
  EXPECT_EQ("https://example.test/", *request_data.FindString("url"));
  EXPECT_EQ(5, response_event->GetDict().FindInt("eventID"));
  EXPECT_EQ("navigation-17", *response_data.FindString("requestID"));
  EXPECT_EQ(200, response_data.FindInt("status"));
}

TEST(ShaarDevToolsPanelTest, ProjectsBoundedNetworkHeadersAndExtraInfo) {
  std::string output;
  ASSERT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Network.responseReceived","params":{"requestId":"r1","response":{"url":"https://example.test/","status":200,"headers":{"Content-Type":"text/html","Set-Cookie":"secret"}}}})",
      42, &output));
  auto parsed = base::JSONReader::Read(output, base::JSON_PARSE_RFC);
  ASSERT_TRUE(parsed && parsed->is_dict());
  const auto* headers = parsed->GetDict().FindDict("data")->FindList("responseHeaders");
  ASSERT_NE(nullptr, headers);
  EXPECT_EQ(2u, headers->size());
  EXPECT_EQ(std::string::npos, output.find("secret"));
  EXPECT_NE(std::string::npos, output.find("[redacted]"));
  ASSERT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Network.requestWillBeSentExtraInfo","params":{"requestId":"r1","headers":{"Accept":"text/html"}}})",
      42, &output));
  parsed = base::JSONReader::Read(output, base::JSON_PARSE_RFC);
  ASSERT_TRUE(parsed && parsed->is_dict());
  EXPECT_EQ(4, parsed->GetDict().FindInt("eventID"));
  EXPECT_EQ(1u, parsed->GetDict().FindDict("data")
                    ->FindList("requestHeaders")->size());
}

TEST(ShaarDevToolsPanelTest, ProjectsLoggedObjectHandleWithoutRawProperties) {
  std::string output;
  EXPECT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"type":"string","value":"probe"},{"type":"object","description":"Object","objectId":"panel-object","preview":{"properties":[{"name":"secret","value":"not-in-event"}]}}]}})",
      42, &output));
  auto parsed = base::JSONReader::Read(output, base::JSON_PARSE_RFC);
  ASSERT_TRUE(parsed && parsed->is_dict());
  const auto* data = parsed->GetDict().FindDict("data");
  ASSERT_NE(nullptr, data);
  EXPECT_EQ("panel-object", *data->FindString("objectID"));
  EXPECT_EQ(std::string::npos, output.find("not-in-event"));
}

TEST(ShaarDevToolsPanelTest, ClipsTextAndRejectsUnboundedProtocolInput) {
  std::string output;
  const std::string message =
      R"({"method":"Log.entryAdded","params":{"entry":{"text":")" +
      std::string(4097, 'x') + R"(","level":"warning"}}})";
  EXPECT_TRUE(ProjectPanelEventForTesting(message, 1, &output));
  auto parsed = base::JSONReader::Read(output, base::JSON_PARSE_RFC);
  ASSERT_TRUE(parsed && parsed->is_dict());
  const auto* data = parsed->GetDict().FindDict("data");
  ASSERT_NE(nullptr, data);
  EXPECT_EQ(4096u, data->FindString("text")->size());
  EXPECT_EQ(true, data->FindBool("truncated"));
  EXPECT_FALSE(ProjectPanelEventForTesting(
      std::string(257 * 1024, 'x'), 1, &output));
}

TEST(ShaarDevToolsPanelTest, ProjectsBoundedConsoleStack) {
  std::string output;
  EXPECT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"value":"plain"}]}})",
      4, &output));
  EXPECT_EQ(std::string::npos, output.find("stack"));
  EXPECT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Runtime.consoleAPICalled","params":{"type":"error","args":[{"value":"boom"}],"stackTrace":{"callFrames":[{"functionName":"loadOrders","url":"http://127.0.0.1/orders.ts","lineNumber":16,"columnNumber":2,"scriptId":"secret"},{"functionName":"","url":"","lineNumber":3}],"parent":{"secret":"not-projected"}},"secret":"not-projected"}})",
      4, &output));
  EXPECT_EQ(std::string::npos, output.find("not-projected"));
  EXPECT_EQ(std::string::npos, output.find("columnNumber"));
  EXPECT_EQ(std::string::npos, output.find("scriptId"));
  auto parsed = base::JSONReader::Read(output, base::JSON_PARSE_RFC);
  ASSERT_TRUE(parsed && parsed->is_dict());
  const auto* data = parsed->GetDict().FindDict("data");
  ASSERT_NE(nullptr, data);
  const auto* stack = data->FindList("stack");
  ASSERT_NE(nullptr, stack);
  ASSERT_EQ(2u, stack->size());
  EXPECT_EQ("loadOrders", *stack->front().GetDict().FindString("function"));
  EXPECT_EQ("http://127.0.0.1/orders.ts:17",
            *stack->front().GetDict().FindString("source"));
  EXPECT_EQ("(anonymous)", *stack->back().GetDict().FindString("function"));
  EXPECT_EQ("(unknown):4", *stack->back().GetDict().FindString("source"));
  EXPECT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Runtime.exceptionThrown","params":{"exceptionDetails":{"text":"Error","stackTrace":{"callFrames":[{"functionName":"raise","url":"app.js","lineNumber":0}]}}}})",
      4, &output));
  EXPECT_NE(std::string::npos, output.find("raise"));
  EXPECT_NE(std::string::npos, output.find("app.js:1"));
  EXPECT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Log.entryAdded","params":{"entry":{"text":"late","level":"warning","stackTrace":{"callFrames":[{"functionName":"logLine","url":"log.js","lineNumber":8}]}}}})",
      4, &output));
  EXPECT_NE(std::string::npos, output.find("logLine"));
  EXPECT_NE(std::string::npos, output.find("log.js:9"));
  std::string frames = R"([)";
  for (int index = 0; index < 9; ++index) {
    if (index)
      frames += ",";
    frames += R"({"functionName":"frame","url":"app.js","lineNumber":)" +
              std::to_string(index) + "}";
  }
  frames += "]";
  EXPECT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Runtime.consoleAPICalled","params":{"type":"log","args":[{"value":"many"}],"stackTrace":{"callFrames":)" +
          frames + "}}}",
      4, &output));
  parsed = base::JSONReader::Read(output, base::JSON_PARSE_RFC);
  ASSERT_TRUE(parsed && parsed->is_dict());
  data = parsed->GetDict().FindDict("data");
  ASSERT_NE(nullptr, data);
  stack = data->FindList("stack");
  ASSERT_NE(nullptr, stack);
  EXPECT_EQ(8u, stack->size());
  EXPECT_EQ(true, data->FindBool("truncated"));
}

TEST(ShaarDevToolsPanelTest, SaysWhatWasThrown) {
  const auto text_of = [](base::DictValue details) {
    base::DictValue message =
        base::DictValue()
            .Set("method", "Runtime.exceptionThrown")
            .Set("params",
                 base::DictValue().Set("exceptionDetails", std::move(details)));
    std::string output;
    EXPECT_TRUE(
        ProjectPanelEventForTesting(*base::WriteJson(message), 4, &output));
    const auto parsed =
        base::JSONReader::ReadDict(output, base::JSON_PARSE_RFC);
    const std::string* text =
        parsed ? parsed->FindStringByDottedPath("data.text") : nullptr;
    return text ? *text : std::string("no text");
  };
  const auto thrown = [](const char* text, const char* key, const char* what) {
    return base::DictValue()
        .Set("text", text)
        .Set("exception", base::DictValue().Set(key, what));
  };
  EXPECT_EQ("Uncaught TypeError: orders is not a function",
            text_of(thrown("Uncaught", "description",
                           "TypeError: orders is not a function\n"
                           "    at load (http://127.0.0.1/orders.js:3:9)")));
  EXPECT_EQ("Uncaught (in promise) Error: two\nlines",
            text_of(thrown("Uncaught (in promise)", "description",
                           "Error: two\nlines\n    at a.js:1:1")));
  EXPECT_EQ("Uncaught harbour closed",
            text_of(thrown("Uncaught", "value", "harbour closed")));
  EXPECT_EQ("Uncaught SyntaxError: Unexpected token",
            text_of(base::DictValue().Set(
                "text", "Uncaught SyntaxError: Unexpected token")));
}

TEST(ShaarDevToolsPanelTest, Phase2CommandsHaveFixedMethodsAndBoundedPages) {
  std::string output;
  EXPECT_TRUE(BuildPhase2CommandForTesting(
      SHAAR_DEVTOOLS_PHASE2_DOM_STORAGE_ITEMS,
      R"({"isLocalStorage":false,"skipCount":0,"pageSize":50})",
      "https://example.test", &output));
  EXPECT_NE(std::string::npos, output.find("DOMStorage.getDOMStorageItems"));
  EXPECT_NE(std::string::npos, output.find("https://example.test"));
  EXPECT_FALSE(BuildPhase2CommandForTesting(
      SHAAR_DEVTOOLS_PHASE2_DOM_STORAGE_ITEMS,
      R"({"isLocalStorage":true,"skipCount":0,"pageSize":51})",
      "https://example.test", &output));
  EXPECT_FALSE(BuildPhase2CommandForTesting(
      SHAAR_DEVTOOLS_PHASE2_DOM_STORAGE_ITEMS,
      R"({"isLocalStorage":true,"skipCount":0,"pageSize":1,"securityOrigin":"https://other.test"})",
      "https://example.test", &output));
  EXPECT_FALSE(BuildPhase2CommandForTesting(
      99, "{}", "https://example.test", &output));
}

TEST(ShaarDevToolsPanelTest, Phase2EventsRejectOtherOriginsAndPayloadFields) {
  std::string output;
  EXPECT_TRUE(ProjectPhase2EventForTesting(
      R"({"method":"DOMStorage.domStorageItemAdded","params":{"storageId":{"securityOrigin":"https://example.test","isLocalStorage":true},"key":"a","newValue":"b","secret":"not-projected"}})",
      "https://example.test", 42, &output));
  EXPECT_NE(std::string::npos, output.find("\"eventID\":12"));
  EXPECT_EQ(std::string::npos, output.find("not-projected"));
  EXPECT_FALSE(ProjectPhase2EventForTesting(
      R"({"method":"DOMStorage.domStorageItemAdded","params":{"storageId":{"securityOrigin":"https://other.test","isLocalStorage":true},"key":"a","newValue":"b"}})",
      "https://example.test", 42, &output));
  EXPECT_FALSE(ProjectPhase2EventForTesting(
      R"({"method":"Network.getCookies","params":{}})",
      "https://example.test", 42, &output));
}

TEST(ShaarDevToolsTest, ProfilerEnableIsDeveloperOnlyAndCommand81) {
  std::string output;
  std::string reason;
  EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":81,"params":{}})"),
      81, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Profiler.enable"));
  EXPECT_STREQ("Profiler.enable",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                              SHAAR_DEVTOOLS_PROFILER_ENABLE));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                           SHAAR_DEVTOOLS_PROFILER_ENABLE));
  EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":1,"command":81,"params":{}})"),
      81, &output, &reason));
  EXPECT_NE(SHAAR_OK, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":81,"params":{"extra":true}})"),
      81, &output, &reason));
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT, EncodeProtocolRequest(
      Bytes(R"({"schemaVersion":1,"capability":2,"command":99,"params":{}})"),
      93, &output, &reason));
  EXPECT_EQ("unknown DevTools capability or command", reason);
}

TEST(ShaarDevToolsTest, AutomationCapabilityAllowsCommands82Through89AndBlocksPrivileged) {
  EXPECT_STREQ("DOM.enable",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_DOM_ENABLE));
  EXPECT_STREQ("DOM.getDocument",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_DOM_GET_DOCUMENT));
  EXPECT_STREQ("DOM.getBoxModel",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_DOM_GET_BOX_MODEL));
  EXPECT_STREQ("Page.captureScreenshot",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_PAGE_CAPTURE_SCREENSHOT));
  EXPECT_STREQ("DOM.describeNode",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_DOM_DESCRIBE_NODE));
  EXPECT_STREQ("Input.dispatchMouseEvent",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_INPUT_DISPATCH_MOUSE_EVENT));
  EXPECT_STREQ("Input.dispatchKeyEvent",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_INPUT_DISPATCH_KEY_EVENT));
  EXPECT_STREQ("Input.insertText",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_INPUT_INSERT_TEXT));
  EXPECT_STREQ("DOM.setFileInputFiles",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_DOM_SET_FILE_INPUT_FILES));
  EXPECT_STREQ("Accessibility.enable",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_ACCESSIBILITY_ENABLE));
  EXPECT_STREQ("Accessibility.getFullAXTree",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_ACCESSIBILITY_GET_FULL_AX_TREE));
  EXPECT_STREQ("DOM.focus",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_DOM_FOCUS));
  EXPECT_STREQ("DOM.scrollIntoViewIfNeeded",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_DOM_SCROLL_INTO_VIEW_IF_NEEDED));

  for (shaar_devtools_command cmd : {
           SHAAR_DEVTOOLS_INPUT_DISPATCH_MOUSE_EVENT,
           SHAAR_DEVTOOLS_INPUT_DISPATCH_KEY_EVENT,
           SHAAR_DEVTOOLS_INPUT_INSERT_TEXT,
           SHAAR_DEVTOOLS_DOM_SET_FILE_INPUT_FILES,
           SHAAR_DEVTOOLS_ACCESSIBILITY_ENABLE,
           SHAAR_DEVTOOLS_ACCESSIBILITY_GET_FULL_AX_TREE,
           SHAAR_DEVTOOLS_DOM_FOCUS,
           SHAAR_DEVTOOLS_DOM_SCROLL_INTO_VIEW_IF_NEEDED}) {
    EXPECT_EQ(nullptr, ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR, cmd));
    EXPECT_EQ(nullptr, ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER, cmd));
  }

  for (shaar_devtools_command blocked : {
           SHAAR_DEVTOOLS_RUNTIME_EVALUATE,
           SHAAR_DEVTOOLS_FETCH_ENABLE,
           SHAAR_DEVTOOLS_NETWORK_GET_COOKIES,
           SHAAR_DEVTOOLS_NETWORK_SET_COOKIE,
           SHAAR_DEVTOOLS_NETWORK_DELETE_COOKIES,
           SHAAR_DEVTOOLS_HEAP_PROFILER_TAKE_HEAP_SNAPSHOT,
           SHAAR_DEVTOOLS_DOM_SET_OUTER_HTML}) {
    EXPECT_EQ(nullptr,
              ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION, blocked));
  }
  EXPECT_STREQ("Accessibility.getPartialAXTree",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
                              SHAAR_DEVTOOLS_ACCESSIBILITY_GET_PARTIAL_AX_TREE));
  EXPECT_EQ(nullptr,
            ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER,
                           SHAAR_DEVTOOLS_ACCESSIBILITY_GET_PARTIAL_AX_TREE));

  std::string output;
  std::string reason;
  EXPECT_EQ(
      SHAAR_UNSUPPORTED_CAPABILITY,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":1,"params":{"expression":"1"}})json"),
          1, &output, &reason));
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":25,"params":{"backendNodeId":7,"fetchRelatives":true}})json"),
          25, &output, &reason));
  EXPECT_EQ(
      SHAAR_UNSUPPORTED_CAPABILITY,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":41,"params":{}})json"),
          41, &output, &reason));
  EXPECT_EQ(
      SHAAR_INVALID_ARGUMENT,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":99,"params":{}})json"),
          93, &output, &reason));
  EXPECT_EQ("unknown DevTools capability or command", reason);

  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":86,"params":{}})json"),
          86, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Accessibility.enable"));
  EXPECT_EQ(
      SHAAR_INVALID_ARGUMENT,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":86,"params":{"extra":true}})json"),
          86, &output, &reason));

  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":87,"params":{"depth":3,"frameId":"frame-1"}})json"),
          87, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Accessibility.getFullAXTree"));
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":87,"params":{"depth":64}})json"),
          87, &output, &reason)) << reason;
  // Omitted depth defaults to the explicit cap of 64.
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":87,"params":{}})json"),
          87, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("\"depth\":64"));
  for (const std::string invalid : {
           R"json({"schemaVersion":1,"capability":4,"command":87,"params":{"unknown":1}})json",
           R"json({"schemaVersion":1,"capability":4,"command":87,"params":{"depth":0}})json",
           R"json({"schemaVersion":1,"capability":4,"command":87,"params":{"depth":65}})json",
           R"json({"schemaVersion":1,"capability":4,"command":87,"params":{"frameId":""}})json"}) {
    EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
              EncodeProtocolRequest(Bytes(invalid), 87, &output, &reason))
        << invalid;
  }

  // Pre-existing read commands exposed to automation forbid objectId, bound
  // depth, and validate finite screenshot clip bounds.
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":5,"params":{}})json"),
          5, &output, &reason)) << reason;
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":6,"params":{"depth":2,"pierce":true}})json"),
          6, &output, &reason)) << reason;
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":8,"params":{"backendNodeId":7}})json"),
          8, &output, &reason)) << reason;
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":18,"params":{"format":"png","clip":{"x":0,"y":0,"width":100,"height":50,"scale":1}}})json"),
          18, &output, &reason)) << reason;
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":24,"params":{"backendNodeId":7,"depth":2}})json"),
          24, &output, &reason)) << reason;
  for (const std::string invalid : {
           R"json({"schemaVersion":1,"capability":4,"command":5,"params":{"extra":true}})json",
           R"json({"schemaVersion":1,"capability":4,"command":6,"params":{"depth":-1}})json",
           R"json({"schemaVersion":1,"capability":4,"command":6,"params":{"depth":65}})json",
           R"json({"schemaVersion":1,"capability":4,"command":8,"params":{"objectId":"obj-1"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":18,"params":{"format":"bmp"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":18,"params":{"clip":{"x":0,"y":0,"width":0,"height":50}}})json",
           R"json({"schemaVersion":1,"capability":4,"command":18,"params":{"clip":{"x":0,"y":0,"width":100,"height":50,"scale":5}}})json",
           R"json({"schemaVersion":1,"capability":4,"command":18,"params":{"clip":{"x":0,"y":0,"width":10000,"height":100,"scale":2}}})json",
           R"json({"schemaVersion":1,"capability":4,"command":24,"params":{"objectId":"obj-1"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":24,"params":{"backendNodeId":7,"depth":-1}})json"}) {
    EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
              EncodeProtocolRequest(Bytes(invalid), 18, &output, &reason))
        << invalid;
  }

  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":88,"params":{"backendNodeId":12}})json"),
          88, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("DOM.focus"));
  for (const std::string invalid : {
           R"json({"schemaVersion":1,"capability":4,"command":88,"params":{}})json",
           R"json({"schemaVersion":1,"capability":4,"command":88,"params":{"objectId":"obj-1"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":88,"params":{"nodeId":0}})json"}) {
    EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
              EncodeProtocolRequest(Bytes(invalid), 88, &output, &reason))
        << invalid;
  }

  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":89,"params":{"nodeId":9}})json"),
          89, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("DOM.scrollIntoViewIfNeeded"));
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":89,"params":{"backendNodeId":9,"rect":{"x":1,"y":2,"width":10,"height":20}}})json"),
          89, &output, &reason)) << reason;
  for (const std::string invalid : {
           R"json({"schemaVersion":1,"capability":4,"command":89,"params":{}})json",
           R"json({"schemaVersion":1,"capability":4,"command":89,"params":{"objectId":"obj-1"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":89,"params":{"nodeId":9,"rect":{"x":1,"y":2,"width":-1,"height":20}}})json",
           R"json({"schemaVersion":1,"capability":4,"command":89,"params":{"nodeId":9,"rect":{"x":1,"y":2,"width":10,"height":20,"extra":1}}})json"}) {
    EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
              EncodeProtocolRequest(Bytes(invalid), 89, &output, &reason))
        << invalid;
  }
}

TEST(ShaarDevToolsTest, DeveloperFetchAndAutomationCommandsStayScoped) {
  std::string output;
  std::string reason;
  for (const auto command : {SHAAR_DEVTOOLS_FETCH_ENABLE,
                             SHAAR_DEVTOOLS_FETCH_DISABLE,
                             SHAAR_DEVTOOLS_FETCH_FULFILL_REQUEST,
                             SHAAR_DEVTOOLS_FETCH_FAIL_REQUEST,
                             SHAAR_DEVTOOLS_FETCH_CONTINUE_REQUEST}) {
    EXPECT_NE(nullptr, ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER, command));
    EXPECT_EQ(nullptr, ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR, command));
    EXPECT_EQ(nullptr, ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION, command));
  }
  for (const std::string valid : {
           R"({"schemaVersion":1,"capability":2,"command":93,"params":{"patterns":[{"urlPattern":"*"}]}})",
           R"({"schemaVersion":1,"capability":2,"command":94,"params":{}})",
           R"({"schemaVersion":1,"capability":2,"command":95,"params":{"requestId":"a","responseCode":200,"body":"b2s="}})",
           R"({"schemaVersion":1,"capability":2,"command":96,"params":{"requestId":"a","errorReason":"Aborted"}})",
           R"({"schemaVersion":1,"capability":2,"command":97,"params":{"requestId":"a"}})",
           R"({"schemaVersion":1,"capability":4,"command":60,"params":{"backendNodeId":2}})",
           R"({"schemaVersion":1,"capability":4,"command":61,"params":{"objectId":"a","functionDeclaration":"function(){return this.id}","returnByValue":true}})",
           R"({"schemaVersion":1,"capability":4,"command":98,"params":{"includeActionableInformation":true}})"}) {
    EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(Bytes(valid), 1, &output, &reason))
        << valid << reason;
  }
  for (const std::string invalid : {
           R"({"schemaVersion":1,"capability":2,"command":93,"params":{"handleAuthRequests":true}})",
           R"({"schemaVersion":1,"capability":2,"command":94,"params":{"patterns":[]}})",
           R"({"schemaVersion":1,"capability":2,"command":95,"params":{"requestId":"a","responseCode":0}})",
           R"({"schemaVersion":1,"capability":2,"command":96,"params":{"requestId":"a"}})",
           R"({"schemaVersion":1,"capability":2,"command":97,"params":{"requestId":""}})",
           R"({"schemaVersion":1,"capability":4,"command":25,"params":{"nodeId":0}})",
           R"({"schemaVersion":1,"capability":4,"command":60,"params":{"nodeId":1,"backendNodeId":2}})",
           R"({"schemaVersion":1,"capability":4,"command":61,"params":{"functionDeclaration":"function(){}"}})",
           R"({"schemaVersion":1,"capability":4,"command":98,"params":{"includeActionableInformation":1}})"}) {
    EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
              EncodeProtocolRequest(Bytes(invalid), 1, &output, &reason)) << invalid;
  }
}

TEST(ShaarDevToolsPanelTest, StreamAndFetchEventsExposeOnlyProjectedFields) {
  std::string output;
  ASSERT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Network.eventSourceMessageReceived","params":{"requestId":"s","eventName":"tick","eventId":"42","data":"hello","timestamp":2.5,"headers":"secret"}})",
      7, &output));
  EXPECT_NE(std::string::npos, output.find(R"("eventID":36)"));
  EXPECT_NE(std::string::npos, output.find(R"("data":"hello")"));
  EXPECT_NE(std::string::npos, output.find(R"("eventId":"42")"));
  EXPECT_EQ(std::string::npos, output.find("secret"));
  EXPECT_FALSE(ProjectPanelEventForTesting(
      R"({"method":"Network.eventSourceMessageReceived","params":{"data":"x"}})",
      7, &output));
  ASSERT_TRUE(ProjectPanelEventForTesting(
      R"({"method":"Fetch.requestPaused","params":{"requestId":"f","request":{"url":"https://example.test/","method":"POST","postData":"secret"}}})",
      7, &output));
  EXPECT_NE(std::string::npos, output.find(R"("eventID":37)"));
  EXPECT_NE(std::string::npos, output.find(R"("requestID":"f")"));
  EXPECT_EQ(std::string::npos, output.find("secret"));
}

TEST(ShaarDevToolsTest, FocusEmulationAndNodeForLocationAreAutomationOnly) {
  for (shaar_devtools_command command :
       {SHAAR_DEVTOOLS_EMULATION_SET_FOCUS_EMULATION_ENABLED,
        SHAAR_DEVTOOLS_DOM_GET_NODE_FOR_LOCATION}) {
    EXPECT_EQ(nullptr,
              ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR, command));
    EXPECT_EQ(nullptr,
              ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER, command));
  }
  EXPECT_EQ(90, SHAAR_DEVTOOLS_EMULATION_SET_FOCUS_EMULATION_ENABLED);
  EXPECT_EQ(91, SHAAR_DEVTOOLS_DOM_GET_NODE_FOR_LOCATION);

  std::string output;
  std::string reason;
  for (const std::string valid : {
           R"json({"schemaVersion":1,"capability":4,"command":90,"params":{"enabled":true}})json",
           R"json({"schemaVersion":1,"capability":4,"command":90,"params":{"enabled":false}})json"}) {
    EXPECT_EQ(SHAAR_OK,
              EncodeProtocolRequest(Bytes(valid), 90, &output, &reason))
        << valid << " (" << reason << ")";
    EXPECT_NE(std::string::npos,
              output.find("Emulation.setFocusEmulationEnabled"));
  }
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":91,"params":{"x":0,"y":1200}})json"),
          91, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("DOM.getNodeForLocation"));

  for (const std::string invalid : {
           R"json({"schemaVersion":1,"capability":1,"command":90,"params":{"enabled":true}})json",
           R"json({"schemaVersion":1,"capability":2,"command":90,"params":{"enabled":true}})json",
           R"json({"schemaVersion":1,"capability":4,"command":90,"params":{}})json",
           R"json({"schemaVersion":1,"capability":4,"command":90,"params":{"enabled":1}})json",
           R"json({"schemaVersion":1,"capability":4,"command":90,"params":{"enabled":true,"extra":1}})json",
           R"json({"schemaVersion":1,"capability":2,"command":91,"params":{"x":1,"y":2}})json",
           R"json({"schemaVersion":1,"capability":4,"command":91,"params":{"x":1}})json",
           R"json({"schemaVersion":1,"capability":4,"command":91,"params":{"x":1.5,"y":2}})json",
           R"json({"schemaVersion":1,"capability":4,"command":91,"params":{"x":1,"y":10000001}})json",
           R"json({"schemaVersion":1,"capability":4,"command":91,"params":{"x":1,"y":2,"ignorePointerEventsNone":true}})json"}) {
    EXPECT_NE(SHAAR_OK,
              EncodeProtocolRequest(Bytes(invalid), 90, &output, &reason))
        << invalid;
  }
}

TEST(ShaarDevToolsTest, NodeForLocationReachesTheEndOfALongPage) {
  std::string output;
  std::string reason;
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":91,"params":{"x":0,"y":10000000}})json"),
          91, &output, &reason)) << reason;
}

TEST(ShaarDevToolsTest, LayoutMetricsIsAutomationOnlyAndTakesNoParameters) {
  EXPECT_EQ(92, SHAAR_DEVTOOLS_PAGE_GET_LAYOUT_METRICS);
  for (shaar_devtools_capability capability :
       {SHAAR_DEVTOOLS_CAPABILITY_INSPECTOR,
        SHAAR_DEVTOOLS_CAPABILITY_DEVELOPER}) {
    EXPECT_EQ(nullptr, ProtocolMethod(capability,
                                      SHAAR_DEVTOOLS_PAGE_GET_LAYOUT_METRICS));
  }
  EXPECT_STREQ("Page.getLayoutMetrics",
               ProtocolMethod(SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION,
                              SHAAR_DEVTOOLS_PAGE_GET_LAYOUT_METRICS));

  std::string output;
  std::string reason;
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":92,"params":{}})json"),
          92, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Page.getLayoutMetrics"));

  for (const std::string invalid : {
           R"json({"schemaVersion":1,"capability":1,"command":92,"params":{}})json",
           R"json({"schemaVersion":1,"capability":2,"command":92,"params":{}})json",
           R"json({"schemaVersion":1,"capability":4,"command":92,"params":{"frameId":"A"}})json"}) {
    EXPECT_NE(SHAAR_OK,
              EncodeProtocolRequest(Bytes(invalid), 92, &output, &reason))
        << invalid;
  }
}

TEST(ShaarDevToolsTest, AutomationFileInputValidationRejectsUnsafePaths) {
  std::string output;
  std::string reason;
  for (const std::string valid : {
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/upload.txt"],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/report..v2.pdf","/tmp/b.png"],"backendNodeId":42}})json"}) {
    EXPECT_EQ(SHAAR_OK, EncodeProtocolRequest(Bytes(valid), 85, &output, &reason))
        << valid << " (" << reason << ")";
    EXPECT_NE(std::string::npos, output.find("DOM.setFileInputFiles"));
  }

  for (const std::string invalid : {
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/upload.txt"],"nodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":[],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/a.txt"]}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/doc.pdf"],"objectId":"obj-1"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["relative/file.txt"],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp//a.txt"],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["//tmp/a.txt"],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/./a.txt"],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/."],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/../etc/passwd"],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/.."],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/../secret"],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/bad\u0000name.txt"],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/bad\nname.txt"],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/bad\tname.txt"],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/bad\u007fname.txt"],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/"],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":[123],"backendNodeId":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"files":["/tmp/a.txt"],"backendNodeId":7,"extra":true}})json"}) {
    EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
              EncodeProtocolRequest(Bytes(invalid), 85, &output, &reason))
        << invalid;
  }

  std::string too_many =
      R"json({"schemaVersion":1,"capability":4,"command":85,"params":{"backendNodeId":7,"files":[)json";
  for (int i = 0; i < 33; ++i) {
    if (i > 0)
      too_many += ",";
    too_many += "\"/tmp/file" + std::to_string(i) + ".txt\"";
  }
  too_many += "]}}";
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
            EncodeProtocolRequest(Bytes(too_many), 85, &output, &reason));
}

TEST(ShaarDevToolsTest, AutomationInputCommandsValidateKeysAndRequiredFields) {
  std::string output;
  std::string reason;
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":82,"params":{"type":"mousePressed","x":120.5,"y":44,"button":"left","buttons":1,"clickCount":1,"modifiers":0,"pointerType":"mouse"}})json"),
          82, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Input.dispatchMouseEvent"));
  for (const std::string invalid : {
           R"json({"schemaVersion":1,"capability":4,"command":82,"params":{"x":10,"y":20}})json",
           R"json({"schemaVersion":1,"capability":4,"command":82,"params":{"type":"mousePressed","y":20}})json",
           R"json({"schemaVersion":1,"capability":4,"command":82,"params":{"type":"mousePressed","x":10}})json",
           R"json({"schemaVersion":1,"capability":4,"command":82,"params":{"type":"mousePressed","x":10,"y":20,"unknown":1}})json",
           R"json({"schemaVersion":1,"capability":4,"command":82,"params":{"type":"click","x":10,"y":20}})json",
           R"json({"schemaVersion":1,"capability":4,"command":82,"params":{"type":"mousePressed","x":10,"y":20,"button":"back"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":82,"params":{"type":"mousePressed","x":10,"y":20,"button":"forward"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":82,"params":{"type":"mousePressed","x":10,"y":20,"modifiers":16}})json",
           R"json({"schemaVersion":1,"capability":4,"command":82,"params":{"type":"mousePressed","x":10,"y":20,"clickCount":4}})json",
           R"json({"schemaVersion":1,"capability":4,"command":82,"params":{"type":"mousePressed","x":10,"y":20,"buttons":8}})json",
           R"json({"schemaVersion":1,"capability":4,"command":82,"params":{"type":"mousePressed","x":10000000,"y":20}})json"}) {
    EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
              EncodeProtocolRequest(Bytes(invalid), 82, &output, &reason))
        << invalid;
  }

  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","key":"Enter","code":"Enter","windowsVirtualKeyCode":13,"nativeVirtualKeyCode":36,"autoRepeat":false,"isKeypad":false,"location":0}})json"),
          83, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Input.dispatchKeyEvent"));
  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","key":"a","modifiers":2}})json"),
          83, &output, &reason)) << reason;
  for (const std::string invalid : {
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"key":"Enter"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","extra":true}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","commands":["Paste"]}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","isSystemKey":true}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":16}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":4,"key":"v","code":"KeyV","windowsVirtualKeyCode":86}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":4,"key":"c"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":2,"key":"v"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":2,"code":"KeyC"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":2,"windowsVirtualKeyCode":88}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":2,"key":"Insert"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":8,"key":"Insert"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":0,"key":"Paste"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":0,"code":"Copy"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":0,"keyIdentifier":"cut"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":8,"key":"Delete"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":8,"keyIdentifier":"u+007f"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":8,"windowsVirtualKeyCode":46}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":8,"nativeVirtualKeyCode":117}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":2,"nativeVirtualKeyCode":9}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":2,"nativeVirtualKeyCode":8}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":2,"nativeVirtualKeyCode":7}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":2,"nativeVirtualKeyCode":114}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","modifiers":2,"keyIdentifier":"u+0056"}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","windowsVirtualKeyCode":256}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"keyDown","location":4}})json",
           R"json({"schemaVersion":1,"capability":4,"command":83,"params":{"type":"press"}})json"}) {
    EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
              EncodeProtocolRequest(Bytes(invalid), 83, &output, &reason))
        << invalid;
  }

  EXPECT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":84,"params":{"text":"hello world"}})json"),
          84, &output, &reason)) << reason;
  EXPECT_NE(std::string::npos, output.find("Input.insertText"));
  for (const std::string invalid : {
           R"json({"schemaVersion":1,"capability":4,"command":84,"params":{}})json",
           R"json({"schemaVersion":1,"capability":4,"command":84,"params":{"text":""}})json",
           R"json({"schemaVersion":1,"capability":4,"command":84,"params":{"text":"hi","extra":1}})json"}) {
    EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
              EncodeProtocolRequest(Bytes(invalid), 84, &output, &reason))
        << invalid;
  }
  const std::string oversized =
      std::string(R"json({"schemaVersion":1,"capability":4,"command":84,"params":{"text":")json") +
      std::string(65537, 'a') + R"json("}})json";
  EXPECT_EQ(SHAAR_INVALID_ARGUMENT,
            EncodeProtocolRequest(Bytes(oversized), 84, &output, &reason));
}

TEST(ShaarDevToolsTest, AutomationURLPolicyAllowsOnlyHTTPAndHTTPS) {
  EXPECT_TRUE(AutomationURLAllowed(GURL("http://example.test/")));
  EXPECT_TRUE(AutomationURLAllowed(GURL("https://example.test/path?q=1")));
  EXPECT_TRUE(AutomationURLAllowed(GURL("http://127.0.0.1:8080/")));
  for (const char* blocked : {
           "https://user:pass@example.test/",
           "https://user@example.test/",
           "chrome://settings/",
           "shaar://settings/",
           "chrome-extension://abcdefghijklmnopabcdefghijklmnop/popup.html",
           "devtools://devtools/bundled/inspector.html",
           "file:///tmp/test.html",
           "data:text/html,<h1>hi</h1>",
           "javascript:alert(1)",
           "blob:https://example.test/1234",
           "about:blank",
           ""}) {
    EXPECT_FALSE(AutomationURLAllowed(GURL(blocked))) << blocked;
  }
}

TEST_F(ShaarPrivateDevToolsPageTargetTest,
       AutomationRejectsPrivateSessionWithPrivateDisallowed) {
  NavigateAndCommit(GURL("https://example.test/"));
  shaar::windows_tabs::BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* tab = reinterpret_cast<shaar_tab*>(3);
  auto* browser = reinterpret_cast<Browser*>(4);
  registry.BindWindow(engine, window, browser);
  registry.BindTab(engine, window, tab, "tab-a", browser, web_contents());
  FakeDevToolsRuntime runtime;
  runtime.session_id = "private-a";
  shaar::ShaarEngineContext context{};
  context.browser_tabs = &registry;
  context.devtools_runtime = &runtime;
  shaar_scope private_scope{sizeof(shaar_scope), nullptr,
                            reinterpret_cast<shaar_private_session*>(5)};
  CapturedReply captured;
  shaar_error error{};
  error.size = sizeof(error);
  EXPECT_EQ(
      SHAAR_PRIVATE_DISALLOWED,
      HandleDevToolsOperation(
          &context, engine, private_scope, window, tab,
          SHAAR_OP_DEVTOOLS_CALL,
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":84,"params":{"text":"hello"}})json"),
          44, &CaptureReply, &captured, &error));
  EXPECT_EQ(SHAAR_PRIVATE_DISALLOWED, error.code);
  EXPECT_EQ(0u, captured.request_id);

  auto* previous = shaar::EngineContext().devtools_runtime;
  BindRuntimeServices();
  auto* live_runtime = shaar::EngineContext().devtools_runtime;
  EXPECT_FALSE(PolicyAllowsOperation(live_runtime, engine, private_scope,
                                     web_contents(), SHAAR_OP_DEVTOOLS_CALL,
                                     SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION));
  shaar_scope regular_scope{sizeof(shaar_scope),
                            reinterpret_cast<shaar_profile*>(6), nullptr};
  EXPECT_FALSE(PolicyAllowsOperation(live_runtime, engine, regular_scope,
                                     web_contents(), SHAAR_OP_DEVTOOLS_CALL,
                                     SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION));
  shaar::SetDevToolsRuntimeServices(previous);
}

class ShaarRegularDevToolsAutomationTest
    : public content::RenderViewHostTestHarness {};

TEST_F(ShaarRegularDevToolsAutomationTest,
       RuntimeServicesEnforcesCommittedHTTPOrHTTPSForAutomation) {
  auto* previous = shaar::EngineContext().devtools_runtime;
  BindRuntimeServices();
  auto* runtime = shaar::EngineContext().devtools_runtime;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  shaar_scope regular{sizeof(shaar_scope),
                      reinterpret_cast<shaar_profile*>(2), nullptr};
  shaar_scope private_scope{sizeof(shaar_scope), nullptr,
                            reinterpret_cast<shaar_private_session*>(3)};

  NavigateAndCommit(GURL("https://example.test/"));
  EXPECT_TRUE(PolicyAllowsOperation(runtime, engine, regular, web_contents(),
                                    SHAAR_OP_DEVTOOLS_CALL,
                                    SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION));
  EXPECT_FALSE(PolicyAllowsOperation(runtime, engine, private_scope,
                                     web_contents(), SHAAR_OP_DEVTOOLS_CALL,
                                     SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION));

  NavigateAndCommit(GURL("http://127.0.0.1:8080/"));
  EXPECT_TRUE(PolicyAllowsOperation(runtime, engine, regular, web_contents(),
                                    SHAAR_OP_DEVTOOLS_CALL,
                                    SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION));

  NavigateAndCommit(GURL("about:blank"));
  EXPECT_FALSE(PolicyAllowsOperation(runtime, engine, regular, web_contents(),
                                     SHAAR_OP_DEVTOOLS_CALL,
                                     SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION));

  NavigateAndCommit(GURL("data:text/html,hello"));
  EXPECT_FALSE(PolicyAllowsOperation(runtime, engine, regular, web_contents(),
                                     SHAAR_OP_DEVTOOLS_CALL,
                                     SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION));

  NavigateAndCommit(GURL("view-source:https://example.test/"));
  EXPECT_FALSE(PolicyAllowsOperation(runtime, engine, regular, web_contents(),
                                     SHAAR_OP_DEVTOOLS_CALL,
                                     SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION));

  content::NavigationSimulator::NavigateAndFailFromBrowser(
      web_contents(), GURL("https://example.test/error"),
      net::ERR_NAME_NOT_RESOLVED);
  ASSERT_TRUE(main_rfh()->IsErrorDocument());
  EXPECT_FALSE(PolicyAllowsOperation(runtime, engine, regular, web_contents(),
                                     SHAAR_OP_DEVTOOLS_CALL,
                                     SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION));
  shaar::SetDevToolsRuntimeServices(previous);
}

TEST_F(ShaarRegularDevToolsAutomationTest,
       AutomationFileInputPathAllowedEnforcesRegularCanonicalOutsideProfileAndDev) {
  NavigateAndCommit(GURL("https://example.test/"));
  base::ScopedTempDir temp;
  ASSERT_TRUE(temp.CreateUniqueTempDir());
  const base::FilePath canonical_dir = base::MakeAbsoluteFilePath(temp.GetPath());
  ASSERT_FALSE(canonical_dir.empty());

  const base::FilePath regular_file = canonical_dir.AppendASCII("upload.txt");
  ASSERT_TRUE(base::WriteFile(regular_file, "hello"));
  EXPECT_TRUE(AutomationFileInputPathAllowed(regular_file.AsUTF8Unsafe(),
                                             web_contents()));

  const base::FilePath linked_file = canonical_dir.AppendASCII("linked.txt");
  ASSERT_TRUE(base::CreateSymbolicLink(regular_file, linked_file));
  EXPECT_FALSE(AutomationFileInputPathAllowed(linked_file.AsUTF8Unsafe(),
                                              web_contents()));
  EXPECT_FALSE(AutomationFileInputPathAllowed(canonical_dir.AsUTF8Unsafe(),
                                              web_contents()));
  EXPECT_FALSE(AutomationFileInputPathAllowed(
      canonical_dir.AppendASCII("missing.txt").AsUTF8Unsafe(), web_contents()));
  EXPECT_FALSE(AutomationFileInputPathAllowed("/dev/null", web_contents()));

  const base::FilePath profile_dir =
      base::MakeAbsoluteFilePath(browser_context()->GetPath());
  ASSERT_FALSE(profile_dir.empty());
  const base::FilePath profile_secret = profile_dir.AppendASCII("Cookies");
  ASSERT_TRUE(base::WriteFile(profile_secret, "secret"));
  EXPECT_FALSE(AutomationFileInputPathAllowed(profile_secret.AsUTF8Unsafe(),
                                              web_contents()));
}

class MultiClientAutomationHost final : public content::MockDevToolsAgentHost {
 public:
  explicit MultiClientAutomationHost(content::WebContents* contents,
                                     bool synchronous_reply = false,
                                     bool auto_reply = true,
                                     std::string result_json = "{}")
      : contents_(contents),
        synchronous_reply_(synchronous_reply),
        auto_reply_(auto_reply),
        result_json_(std::move(result_json)) {}

  content::WebContents* GetWebContents() override { return contents_; }

  bool AttachClient(content::DevToolsAgentHostClient* client) override {
    attached_clients.push_back(client);
    last_attached = client;
    return true;
  }

  bool DetachClient(content::DevToolsAgentHostClient* client) override {
    std::erase(attached_clients, client);
    if (last_attached == client)
      last_attached = nullptr;
    ++detach_count;
    return true;
  }

  void DispatchProtocolMessage(content::DevToolsAgentHostClient* client,
                               base::span<const uint8_t> message) override {
    last_request.assign(reinterpret_cast<const char*>(message.data()),
                        message.size());
    auto parsed = base::JSONReader::Read(last_request, base::JSON_PARSE_RFC);
    ASSERT_TRUE(parsed && parsed->is_dict());
    const int id = parsed->GetDict().FindInt("id").value_or(0);
    const std::string reply =
        "{\"id\":" + std::to_string(id) + ",\"result\":" + result_json_ + "}";
    if (!auto_reply_) {
      deferred_replies.push_back({client, reply});
      return;
    }
    if (synchronous_reply_) {
      Deliver(client, reply);
      return;
    }
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&MultiClientAutomationHost::Deliver,
                                  base::WrapRefCounted(this), client, reply));
  }

  void DeliverNextDeferred() {
    ASSERT_FALSE(deferred_replies.empty());
    auto next = std::move(deferred_replies.front());
    deferred_replies.erase(deferred_replies.begin());
    Deliver(next.first, std::move(next.second));
  }

  void CloseHost() {
    auto clients = attached_clients;
    attached_clients.clear();
    last_attached = nullptr;
    for (auto* client : clients) {
      client->AgentHostClosed(this);
    }
  }

  std::vector<content::DevToolsAgentHostClient*> attached_clients;
  content::DevToolsAgentHostClient* last_attached = nullptr;
  std::vector<std::pair<content::DevToolsAgentHostClient*, std::string>>
      deferred_replies;
  std::string last_request;
  int detach_count = 0;

 private:
  ~MultiClientAutomationHost() override = default;

  void Deliver(content::DevToolsAgentHostClient* client, std::string reply) {
    if (std::find(attached_clients.begin(), attached_clients.end(), client) ==
        attached_clients.end())
      return;
    client->DispatchProtocolMessage(this, base::as_byte_span(reply));
  }

  content::WebContents* contents_;
  const bool synchronous_reply_;
  const bool auto_reply_;
  const std::string result_json_;
};

TEST_F(ShaarRegularDevToolsAutomationTest, FetchWithoutAPanelResumesImmediately) {
  NavigateAndCommit(GURL("https://example.test/"));
  auto host = base::MakeRefCounted<MultiClientAutomationHost>(
      web_contents(), /*synchronous_reply=*/true);
  CapturedReply reply;
  ASSERT_TRUE(StartProtocolRequest(
      host, 1, &CaptureReply, &reply, R"({"id":1,"method":"Fetch.enable"})"));
  EXPECT_EQ(0u, reply.request_id);
  task_environment()->RunUntilIdle();
  EXPECT_EQ(SHAAR_OK, reply.code);
  constexpr std::string_view paused =
      R"({"method":"Fetch.requestPaused","params":{"requestId":"f","request":{"url":"https://example.test/","method":"GET"}}})";
  host->last_attached->DispatchProtocolMessage(host.get(), base::as_byte_span(paused));
  EXPECT_NE(std::string::npos, host->last_request.find("Fetch.continueRequest"));
  EXPECT_NE(std::string::npos, host->last_request.find(R"("requestId":"f")"));
  CloseProtocolSessionForTesting(host.get());
}

TEST_F(ShaarRegularDevToolsAutomationTest, OnlyAcknowledgedFocusIsReused) {
  NavigateAndCommit(GURL("https://example.test/"));
  auto host = base::MakeRefCounted<MultiClientAutomationHost>(
      web_contents(), /*synchronous_reply=*/false, /*auto_reply=*/false);
  CapturedReply replies[4];
  for (int i = 0; i < 4; ++i) {
    const std::string command = R"({"id":)" + std::to_string(i + 1) +
        R"(,"method":"Emulation.setFocusEmulationEnabled","params":{"enabled":)" +
        (i == 2 ? "false}}" : "true}}");
    ASSERT_TRUE(StartAutomationProtocolRequest(
        host, i + 1, &CaptureReply, &replies[i], command));
  }
  EXPECT_EQ(0u, replies[1].request_id);
  for (int id : {1, 3, 4}) {
    ASSERT_EQ(1u, host->deferred_replies.size());
    EXPECT_NE(std::string::npos, host->last_request.find(
        R"("id":)" + std::to_string(id)));
    host->DeliverNextDeferred();
    // A response arriving on UI completes before another task has to run.
    EXPECT_EQ(SHAAR_OK, replies[id - 1].code);
    task_environment()->RunUntilIdle();
  }
  for (int i = 0; i < 4; ++i) {
    EXPECT_EQ(i + 1u, replies[i].request_id);
    EXPECT_EQ(SHAAR_OK, replies[i].code);
  }
  CloseAutomationProtocolSessionForTesting(host.get());
}

TEST_F(ShaarRegularDevToolsAutomationTest,
       AutomationProtocolClientEnforcesAttachPolicyAndIsolatesFromProtocolClients) {
  NavigateAndCommit(GURL("https://example.test/"));
  auto host = base::MakeRefCounted<MultiClientAutomationHost>(web_contents());
  CapturedReply protocol_reply;
  CapturedReply automation_reply;
  ASSERT_TRUE(StartProtocolRequest(
      host, 10, &CaptureReply, &protocol_reply,
      R"json({"id":10,"method":"DOM.getDocument","params":{}})json"));
  content::DevToolsAgentHostClient* protocol_client = host->last_attached;
  ASSERT_NE(nullptr, protocol_client);

  ASSERT_TRUE(StartAutomationProtocolRequest(
      host, 84, &CaptureReply, &automation_reply,
      R"json({"id":84,"method":"Input.insertText","params":{"text":"hi"}})json"));
  content::DevToolsAgentHostClient* automation_client = host->last_attached;
  ASSERT_NE(nullptr, automation_client);
  EXPECT_NE(protocol_client, automation_client);
  EXPECT_EQ(2u, host->attached_clients.size());

  EXPECT_TRUE(
      automation_client->MayAttachToURL(GURL("https://example.test/"), false));
  EXPECT_TRUE(
      automation_client->MayAttachToURL(GURL("http://127.0.0.1:8080/"), false));
  EXPECT_FALSE(automation_client->MayAttachToURL(
      GURL("https://user:pass@example.test/"), false));
  EXPECT_FALSE(
      automation_client->MayAttachToURL(GURL("https://example.test/"), true));
  EXPECT_FALSE(
      automation_client->MayAttachToURL(GURL("chrome://settings/"), true));
  EXPECT_FALSE(
      automation_client->MayAttachToURL(GURL("shaar://settings/"), false));
  EXPECT_FALSE(
      automation_client->MayAttachToURL(GURL("file:///tmp/a.html"), false));
  EXPECT_TRUE(automation_client->MayAttachToRenderFrameHost(main_rfh()));
  EXPECT_FALSE(automation_client->MayAttachToRenderFrameHost(nullptr));
  EXPECT_FALSE(automation_client->MayReadLocalFiles());
  EXPECT_FALSE(automation_client->MayWriteLocalFiles());

  task_environment()->RunUntilIdle();
  EXPECT_EQ(SHAAR_OK, protocol_reply.code);
  EXPECT_EQ(SHAAR_OK, automation_reply.code);

  // Ephemeral file-input client allows MayReadLocalFiles() only for command 85,
  // keeps MayWriteLocalFiles() false, enforces concurrency cap, and detaches.
  CapturedReply upload_reply;
  ASSERT_TRUE(StartAutomationProtocolRequest(
      host, 85, &CaptureReply, &upload_reply,
      R"json({"id":85,"method":"DOM.setFileInputFiles","params":{"files":["/tmp/a.txt"],"backendNodeId":7}})json",
      /*allow_file_input=*/true));
  content::DevToolsAgentHostClient* upload_client = host->last_attached;
  EXPECT_NE(automation_client, upload_client);
  EXPECT_TRUE(upload_client->MayReadLocalFiles());
  EXPECT_FALSE(upload_client->MayWriteLocalFiles());
  EXPECT_FALSE(upload_client->MayAttachToURL(GURL("file:///tmp/a.txt"), false));

  // Second concurrent ephemeral file-input request on same host is rejected.
  CapturedReply overlapping_upload;
  EXPECT_FALSE(StartAutomationProtocolRequest(
      host, 86, &CaptureReply, &overlapping_upload,
      R"json({"id":86,"method":"DOM.setFileInputFiles","params":{"files":["/tmp/b.txt"],"backendNodeId":7}})json",
      /*allow_file_input=*/true));

  task_environment()->RunUntilIdle();
  EXPECT_EQ(SHAAR_OK, upload_reply.code);
  EXPECT_EQ(1, host->detach_count);
  EXPECT_EQ(nullptr, host->last_attached);
  EXPECT_EQ(2u, host->attached_clients.size());

  // Failed Submit() on a newly created persistent client detaches cleanly.
  auto bad_host =
      base::MakeRefCounted<MultiClientAutomationHost>(web_contents());
  CapturedReply bad_reply;
  EXPECT_FALSE(StartAutomationProtocolRequest(
      bad_host, 99, &CaptureReply, &bad_reply, "not-valid-json"));
  // Malformed JSON never reaches the host. A mismatched ID fails in Submit.
  EXPECT_EQ(0, bad_host->detach_count);
  EXPECT_FALSE(StartAutomationProtocolRequest(
      bad_host, 99, &CaptureReply, &bad_reply,
      R"({"id":100,"method":"DOM.enable","params":{}})"));
  EXPECT_TRUE(bad_host->attached_clients.empty());
  EXPECT_EQ(1, bad_host->detach_count);

  // Queue cap rejects the 65th pending request on a persistent client.
  auto capped_host = base::MakeRefCounted<MultiClientAutomationHost>(
      web_contents(), /*synchronous_reply=*/false, /*auto_reply=*/false);
  std::vector<CapturedReply> queued_replies(65);
  for (int i = 1; i <= 64; ++i) {
    ASSERT_TRUE(StartAutomationProtocolRequest(
        capped_host, i, &CaptureReply, &queued_replies[i - 1],
        "{\"id\":" + std::to_string(i) +
            ",\"method\":\"Input.insertText\",\"params\":{\"text\":\"a\"}}"));
  }
  EXPECT_FALSE(StartAutomationProtocolRequest(
      capped_host, 65, &CaptureReply, &queued_replies[64],
      R"json({"id":65,"method":"Input.insertText","params":{"text":"a"}})json"));
  CloseAutomationProtocolSessionForTesting(capped_host.get());
  task_environment()->RunUntilIdle();
  EXPECT_TRUE(capped_host->attached_clients.empty());
  EXPECT_EQ(SHAAR_NOT_FOUND, queued_replies[0].code);
  EXPECT_EQ(SHAAR_NOT_FOUND, queued_replies[63].code);

  CloseProtocolSessionForTesting(host.get());
  EXPECT_EQ(1u, host->attached_clients.size());
  EXPECT_EQ(automation_client, host->attached_clients.front());
  CloseAutomationProtocolSessionForTesting(host.get());
  EXPECT_TRUE(host->attached_clients.empty());
}

TEST_F(ShaarRegularDevToolsAutomationTest,
       AutomationEphemeralSynchronousReplyAndAgentHostClosedAreSafe) {
  NavigateAndCommit(GURL("https://example.test/"));
  // Synchronous CDP reply on ephemeral command 85 must defer Close()/detach.
  auto sync_host = base::MakeRefCounted<MultiClientAutomationHost>(
      web_contents(), /*synchronous_reply=*/true, /*auto_reply=*/true);
  CapturedReply sync_reply;
  ASSERT_TRUE(StartAutomationProtocolRequest(
      sync_host, 85, &CaptureReply, &sync_reply,
      R"json({"id":85,"method":"DOM.setFileInputFiles","params":{"files":["/tmp/a.txt"],"backendNodeId":7}})json",
      /*allow_file_input=*/true));
  EXPECT_EQ(0, sync_host->detach_count);
  task_environment()->RunUntilIdle();
  EXPECT_EQ(SHAAR_OK, sync_reply.code);
  EXPECT_EQ(1, sync_host->detach_count);
  EXPECT_TRUE(sync_host->attached_clients.empty());

  // AgentHostClosed during an active ephemeral request and queued persistent
  // requests replies SHAAR_NOT_FOUND cleanly without UAF.
  auto manual_host = base::MakeRefCounted<MultiClientAutomationHost>(
      web_contents(), /*synchronous_reply=*/false, /*auto_reply=*/false);
  CapturedReply queued_first;
  CapturedReply queued_second;
  CapturedReply active_ephemeral;
  ASSERT_TRUE(StartAutomationProtocolRequest(
      manual_host, 1, &CaptureReply, &queued_first,
      R"json({"id":1,"method":"Input.insertText","params":{"text":"a"}})json"));
  ASSERT_TRUE(StartAutomationProtocolRequest(
      manual_host, 2, &CaptureReply, &queued_second,
      R"json({"id":2,"method":"Input.insertText","params":{"text":"b"}})json"));
  ASSERT_TRUE(StartAutomationProtocolRequest(
      manual_host, 3, &CaptureReply, &active_ephemeral,
      R"json({"id":3,"method":"DOM.setFileInputFiles","params":{"files":["/tmp/a.txt"],"backendNodeId":7}})json",
      /*allow_file_input=*/true));
  manual_host->CloseHost();
  task_environment()->RunUntilIdle();
  EXPECT_EQ(SHAAR_NOT_FOUND, queued_first.code);
  EXPECT_EQ(SHAAR_NOT_FOUND, queued_second.code);
  EXPECT_EQ(SHAAR_NOT_FOUND, active_ephemeral.code);
  EXPECT_TRUE(manual_host->attached_clients.empty());
}

TEST_F(ShaarRegularDevToolsAutomationTest,
       AutomationMidQueueNavigationBlocksQueuedRequestsAndDetaches) {
  auto run_mid_queue_case = [&](auto navigate_away) {
    NavigateAndCommit(GURL("https://example.test/"));
    auto host = base::MakeRefCounted<MultiClientAutomationHost>(
        web_contents(), /*synchronous_reply=*/false, /*auto_reply=*/false);
    CapturedReply first;
    CapturedReply second;
    ASSERT_TRUE(StartAutomationProtocolRequest(
        host, 1, &CaptureReply, &first,
        R"json({"id":1,"method":"Input.insertText","params":{"text":"one"}})json"));
    ASSERT_TRUE(StartAutomationProtocolRequest(
        host, 2, &CaptureReply, &second,
        R"json({"id":2,"method":"Input.insertText","params":{"text":"two"}})json"));
    content::DevToolsAgentHostClient* client = host->last_attached;
    ASSERT_NE(nullptr, client);
    EXPECT_TRUE(client->MayAttachToRenderFrameHost(main_rfh()));

    navigate_away();
    EXPECT_FALSE(client->MayAttachToRenderFrameHost(main_rfh()));

    host->DeliverNextDeferred();
    task_environment()->RunUntilIdle();
    EXPECT_EQ(SHAAR_OK, first.code);
    EXPECT_EQ(SHAAR_POLICY_BLOCKED, second.code);
    EXPECT_TRUE(host->attached_clients.empty());
    EXPECT_EQ(1, host->detach_count);
  };

  run_mid_queue_case([&] { NavigateAndCommit(GURL("about:blank")); });
  run_mid_queue_case(
      [&] { NavigateAndCommit(GURL("view-source:https://example.test/")); });
  run_mid_queue_case([&] {
    content::NavigationSimulator::NavigateAndFailFromBrowser(
        web_contents(), GURL("https://example.test/fail"),
        net::ERR_NAME_NOT_RESOLVED);
    ASSERT_TRUE(main_rfh()->IsErrorDocument());
  });
}

TEST_F(ShaarRegularDevToolsAutomationTest,
       AutomationDispatchRoundtripInsertTextAndFullAXTree) {
  NavigateAndCommit(GURL("https://example.test/"));
  std::string insert_request;
  std::string reason;
  ASSERT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":84,"params":{"text":"hello world"}})json"),
          84, &insert_request, &reason)) << reason;
  auto insert_host = base::MakeRefCounted<MultiClientAutomationHost>(
      web_contents(), /*synchronous_reply=*/false, /*auto_reply=*/true);
  CapturedReply insert_reply;
  ASSERT_TRUE(StartAutomationProtocolRequest(insert_host, 84, &CaptureReply,
                                             &insert_reply, insert_request));
  EXPECT_NE(std::string::npos,
            insert_host->last_request.find("Input.insertText"));
  EXPECT_NE(std::string::npos, insert_host->last_request.find("hello world"));
  task_environment()->RunUntilIdle();
  CloseAutomationProtocolSessionForTesting(insert_host.get());
  EXPECT_EQ(SHAAR_OK, insert_reply.code);

  std::string ax_request;
  ASSERT_EQ(
      SHAAR_OK,
      EncodeProtocolRequest(
          Bytes(R"json({"schemaVersion":1,"capability":4,"command":87,"params":{"depth":2}})json"),
          87, &ax_request, &reason)) << reason;
  auto ax_host = base::MakeRefCounted<MultiClientAutomationHost>(
      web_contents(), /*synchronous_reply=*/false, /*auto_reply=*/true,
      R"json({"nodes":[{"nodeId":"1","role":{"value":"RootWebArea"}}]})json");
  CapturedReply ax_reply;
  ASSERT_TRUE(StartAutomationProtocolRequest(ax_host, 87, &CaptureReply,
                                             &ax_reply, ax_request));
  EXPECT_NE(std::string::npos,
            ax_host->last_request.find("Accessibility.getFullAXTree"));
  task_environment()->RunUntilIdle();
  CloseAutomationProtocolSessionForTesting(ax_host.get());
  EXPECT_EQ(SHAAR_OK, ax_reply.code);
  EXPECT_NE(std::string::npos, ax_reply.payload.find("RootWebArea"));
}

class ShaarFocusEmulationTest : public content::RenderViewHostTestHarness {
 protected:
  ShaarFocusEmulationTest()
      : content::RenderViewHostTestHarness(
            base::test::TaskEnvironment::TimeSource::MOCK_TIME) {}

  void SetUp() override {
    content::RenderViewHostTestHarness::SetUp();
    NavigateAndCommit(GURL("https://example.test/"));
    web_contents()->WasHidden();
    host_ = ProtocolAgentHostFor(web_contents());
  }

  void TearDown() override {
    CloseAutomationProtocolSessionForTesting(host_.get());
    host_ = nullptr;
    content::RenderViewHostTestHarness::TearDown();
  }

  // Chromium's own handler answers in the browser process. The renderer of this
  // harness never does, so every command ends at its time limit.
  void Send(int id, const std::string& method, const std::string& params) {
    CapturedReply reply;
    ASSERT_TRUE(StartAutomationProtocolRequest(
        host_, id, &CaptureReply, &reply,
        "{\"id\":" + std::to_string(id) + ",\"method\":\"" + method +
            "\",\"params\":" + params + "}"));
    task_environment()->FastForwardBy(base::Seconds(15));
    ASSERT_EQ(SHAAR_NOT_READY, reply.code);
  }

  void SetFocusEmulation(int id, bool enabled) {
    Send(id, "Emulation.setFocusEmulationEnabled",
         enabled ? R"json({"enabled":true})json"
                 : R"json({"enabled":false})json");
  }

  scoped_refptr<content::DevToolsAgentHost> host_;
};

TEST_F(ShaarFocusEmulationTest, CapturesThePageWithoutChangingItsVisibility) {
  ASSERT_FALSE(web_contents()->IsBeingVisiblyCaptured());
  SetFocusEmulation(1, true);
  EXPECT_TRUE(web_contents()->IsBeingVisiblyCaptured());
  EXPECT_EQ(content::Visibility::HIDDEN, web_contents()->GetVisibility());

  // Switching on twice takes one hold only.
  SetFocusEmulation(2, true);
  SetFocusEmulation(3, false);
  EXPECT_FALSE(web_contents()->IsBeingVisiblyCaptured());
  EXPECT_EQ(content::Visibility::HIDDEN, web_contents()->GetVisibility());
}

TEST_F(ShaarFocusEmulationTest, VisibilitySetDuringTheHoldCountsAfterIt) {
  SetFocusEmulation(1, true);
  web_contents()->WasOccluded();
  EXPECT_TRUE(web_contents()->IsBeingVisiblyCaptured());
  SetFocusEmulation(2, false);
  EXPECT_FALSE(web_contents()->IsBeingVisiblyCaptured());
  EXPECT_EQ(content::Visibility::OCCLUDED, web_contents()->GetVisibility());
}

TEST_F(ShaarFocusEmulationTest, EndsWhenTheSessionCloses) {
  SetFocusEmulation(1, true);
  CloseAutomationProtocolSessionForTesting(host_.get());
  EXPECT_FALSE(web_contents()->IsBeingVisiblyCaptured());
}

TEST_F(ShaarFocusEmulationTest, EndsAfterThirtySecondsWithoutACommand) {
  SetFocusEmulation(1, true);
  task_environment()->FastForwardBy(base::Seconds(29));
  EXPECT_TRUE(web_contents()->IsBeingVisiblyCaptured());

  // Every command starts the time again.
  Send(2, "DOM.getDocument", "{}");
  task_environment()->FastForwardBy(base::Seconds(29));
  EXPECT_TRUE(web_contents()->IsBeingVisiblyCaptured());
  task_environment()->FastForwardBy(base::Seconds(2));
  EXPECT_FALSE(web_contents()->IsBeingVisiblyCaptured());

  // The session itself stays usable.
  SetFocusEmulation(3, true);
  EXPECT_TRUE(web_contents()->IsBeingVisiblyCaptured());
}

TEST_F(ShaarFocusEmulationTest, FileInputClientLeavesTheHoldAlone) {
  SetFocusEmulation(1, true);
  CapturedReply reply;
  ASSERT_TRUE(StartAutomationProtocolRequest(
      host_, 2, &CaptureReply, &reply,
      R"json({"id":2,"method":"DOM.setFileInputFiles","params":{"files":["/tmp/a.txt"],"backendNodeId":7}})json",
      /*allow_file_input=*/true));
  task_environment()->FastForwardBy(base::Seconds(16));
  EXPECT_EQ(SHAAR_NOT_READY, reply.code);
  EXPECT_TRUE(web_contents()->IsBeingVisiblyCaptured());
}

TEST(ShaarDevToolsPanelTest, ParsedScriptsProjectOnlyOwnedScriptIdentity) {
  std::string output;
  EXPECT_TRUE(ProjectPhase2EventForTesting(
      R"({"method":"Debugger.scriptParsed","params":{"scriptId":"42","url":"https://example.test/src/App.vue","sourceMapURL":"data:application/json;base64,e30=","hash":"private"}})",
      "https://example.test", 7, &output));
  EXPECT_NE(std::string::npos, output.find("\"eventID\":30"));
  EXPECT_NE(std::string::npos, output.find("App.vue"));
  EXPECT_EQ(std::string::npos, output.find("private"));
  EXPECT_FALSE(ProjectPhase2EventForTesting(
      R"({"method":"Debugger.scriptParsed","params":{"scriptId":"42","url":"https://other.test/app.js"}})",
      "https://example.test", 7, &output));
}

}  // namespace
}  // namespace shaar::devtools
