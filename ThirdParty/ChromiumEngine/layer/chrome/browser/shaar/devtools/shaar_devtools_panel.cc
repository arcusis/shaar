// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
#include "chrome/browser/shaar/devtools/shaar_devtools_panel.h"

#include <stddef.h>
#include <stdint.h>

#include <algorithm>
#include <climits>
#include <cmath>
#include <cstring>
#include <deque>
#include <iterator>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "base/base64.h"
#include "base/containers/span.h"
#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/strcat.h"
#include "base/strings/string_util.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "base/values.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "content/public/browser/devtools_agent_host.h"
#include "content/public/browser/devtools_agent_host_client.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "net/http/http_response_headers.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace shaar::devtools {
namespace {
constexpr size_t kMaxInputBytes = 32 * 1024 * 1024;
constexpr size_t kMaxEventInputBytes = 256 * 1024;
constexpr size_t kMaxFieldBytes = 4 * 1024;
constexpr size_t kMaxEventBytes = 32 * 1024;
constexpr size_t kMaxDOMChildrenEventBytes = 64 * 1024;
constexpr size_t kMaxFrameBytes = 384 * 1024;
constexpr size_t kMaxFrameBase64Bytes = 340 * 1024;
constexpr size_t kMaxBodyBytes = 1024 * 1024;
constexpr size_t kMaxQueuedEvents = 256;
constexpr size_t kMaxQueuedBytes = 2 * 1024 * 1024;
constexpr size_t kMaxRequestIDs = 512;
constexpr size_t kMaxPendingBodies = 16;
constexpr size_t kMaxParsedScripts = 4096;
constexpr size_t kMaxScriptSourceBytes = 5 * 1024 * 1024;

struct ParsedScript {
  std::string id;
  std::string source_map_url;
};
constexpr size_t kMaxHeaderCount = 64;
constexpr size_t kMaxHeaderBytes = 16 * 1024;
constexpr size_t kMaxPhase2Rows = 50;
constexpr size_t kMaxPhase2ReplyBytes = 128 * 1024;
constexpr size_t kMaxRuleInputBytes = 2 * 1024 * 1024;
constexpr size_t kMaxRules = 100;
constexpr size_t kMaxConsoleFrames = 8;
constexpr size_t kMaxConsoleFunctionBytes = 128;
constexpr size_t kMaxConsoleSourceBytes = 512;

struct NetworkRule {
  std::string method;
  std::string url;
  std::string kind;
  int status = 200;
  base::ListValue headers;
  std::string body_base64;
  std::string redirect_url;
  int delay_ms = 0;
};

struct ReplyTarget {
  shaar_request_id id;
  shaar_reply_fn callback;
  void* context;
};

constexpr char kReproMaskCSS[] =
    "input,textarea,select,option,[contenteditable],[contenteditable] *"
    "{color:transparent!important;-webkit-text-security:disc!important;"
    "text-shadow:none!important}input::placeholder,textarea::placeholder"
    "{color:transparent!important}";

std::string MaskExpression(bool install) {
  std::string quoted;
  base::JSONWriter::Write(base::Value(std::string(kReproMaskCSS)), &quoted);
  if (install) {
    return "(() => { let s=document.getElementById('shaar-repro-mask');"
           "if(!s){s=document.createElement('style');s.id='shaar-repro-mask';"
           "document.documentElement.appendChild(s)}s.textContent=" + quoted +
           ";const field=document.querySelector('input,textarea,select');"
           "if(field)getComputedStyle(field).color;return !!s.sheet})()";
  }
  return "(() => {const s=document.getElementById('shaar-repro-mask');"
         "if(!s||!s.isConnected||!s.sheet||s.textContent!==" + quoted +
         ")return false;const all=document.querySelectorAll('*');"
         "if(all.length>2000)return false;for(const e of all){"
         "if(e.localName.includes('-'))return false;"
         "if(!e.matches('input,textarea,select,option,[contenteditable],"
         "[contenteditable] *'))continue;"
         "const c=getComputedStyle(e).color;"
         "if(c!=='rgba(0, 0, 0, 0)'&&c!=='transparent')return false;}"
         "return true})()";
}

shaar_error_code Fail(shaar_error* error, shaar_error_code code,
                      const char* message) {
  if (error) {
    const uint32_t size = error->size;
    if (size >= offsetof(shaar_error, code) + sizeof(error->code))
      error->code = code;
    if (size >= offsetof(shaar_error, platform_code) + sizeof(error->platform_code))
      error->platform_code = 0;
    if (size >= offsetof(shaar_error, message) + sizeof(error->message))
      error->message = {message, std::strlen(message)};
  }
  return code;
}

void Deliver(ReplyTarget target, shaar_error_code code, std::string payload,
             std::string message) {
  shaar_result result{};
  result.size = sizeof(result);
  result.request_id = target.id;
  result.error.size = sizeof(result.error);
  result.error.code = code;
  result.error.message = {message.data(), message.size()};
  result.payload_json = {payload.data(), payload.size()};
  target.callback(target.context, &result);
}

void Reply(ReplyTarget target, shaar_error_code code, std::string payload,
           std::string message = {}) {
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(&Deliver, target, code, std::move(payload),
                                std::move(message)));
}

bool HasKeys(const base::DictValue& value,
             std::initializer_list<std::string_view> expected) {
  if (value.size() != expected.size())
    return false;
  for (const auto item : value) {
    if (std::find(expected.begin(), expected.end(), item.first) == expected.end())
      return false;
  }
  return true;
}

bool ValidRuleURL(const std::string& value) {
  if (value.empty() || value.size() > 4096)
    return false;
  const GURL url(value);
  return url.is_valid() && url.SchemeIsHTTPOrHTTPS() &&
         !url.has_username() && !url.has_password() && !url.has_ref();
}

bool ValidHeaderName(std::string_view name) {
  if (name.empty() || name.size() > 128)
    return false;
  constexpr std::string_view punctuation = "!#$%&'*+-.^_`|~";
  for (unsigned char byte : name) {
    if ((byte >= '0' && byte <= '9') || (byte >= 'A' && byte <= 'Z') ||
        (byte >= 'a' && byte <= 'z') || punctuation.find(byte) != punctuation.npos)
      continue;
    return false;
  }
  return true;
}

bool ParseNetworkRule(const base::Value& value, NetworkRule* output) {
  if (!value.is_dict())
    return false;
  const auto& row = value.GetDict();
  if (!HasKeys(row, {"method", "url", "kind", "status", "headers",
                     "bodyBase64", "redirectURL", "delayMilliseconds"}))
    return false;
  const auto* method = row.FindString("method");
  const auto* url = row.FindString("url");
  const auto* kind = row.FindString("kind");
  const auto* headers = row.FindList("headers");
  const auto* body = row.FindString("bodyBase64");
  const auto* redirect = row.FindString("redirectURL");
  auto status = row.FindInt("status");
  auto delay = row.FindInt("delayMilliseconds");
  if (!method || !url || !kind || !headers || !body || !redirect ||
      !status || !delay || !ValidRuleURL(*url) ||
      *status < 100 || *status > 599 || *delay < 0 || *delay > 30000 ||
      headers->size() > 32 || body->size() > 1398104)
    return false;
  if (*method != "GET" && *method != "POST" && *method != "PUT" &&
      *method != "PATCH" && *method != "DELETE" && *method != "HEAD" &&
      *method != "OPTIONS")
    return false;
  if (*kind != "mock" && *kind != "redirect" && *kind != "delay" &&
      *kind != "requestHeaders" && *kind != "responseHeaders")
    return false;
  for (const auto& header : *headers) {
    if (!header.is_dict() || !HasKeys(header.GetDict(), {"name", "value"}))
      return false;
    const auto* name = header.GetDict().FindString("name");
    const auto* content = header.GetDict().FindString("value");
    if (!name || !content || !ValidHeaderName(*name) ||
        content->size() > 4096 || content->find('\0') != std::string::npos ||
        content->find('\r') != std::string::npos ||
        content->find('\n') != std::string::npos)
      return false;
  }
  if (*kind == "mock") {
    auto decoded = base::Base64Decode(*body);
    if (!decoded || decoded->size() > kMaxBodyBytes)
      return false;
  } else if (!body->empty()) {
    return false;
  }
  if (*kind == "redirect" ? !ValidRuleURL(*redirect) : !redirect->empty())
    return false;
  if (*kind != "delay" && *delay != 0)
    return false;
  if ((*kind == "requestHeaders" || *kind == "responseHeaders") &&
      headers->empty())
    return false;
  output->method = *method;
  output->url = *url;
  output->kind = *kind;
  output->status = *status;
  output->headers = headers->Clone();
  output->body_base64 = *body;
  output->redirect_url = *redirect;
  output->delay_ms = *delay;
  return true;
}

base::ListValue MergeHeaders(const base::ListValue& existing,
                             const base::ListValue& changes) {
  base::ListValue merged;
  for (const auto& item : existing) {
    const auto* name = item.is_dict() ? item.GetDict().FindString("name") : nullptr;
    if (!name)
      continue;
    bool replaced = false;
    for (const auto& change : changes) {
      const auto* replacement = change.GetDict().FindString("name");
      if (replacement && base::EqualsCaseInsensitiveASCII(*name, *replacement)) {
        replaced = true;
        break;
      }
    }
    if (!replaced)
      merged.Append(item.Clone());
  }
  for (const auto& item : changes)
    merged.Append(item.Clone());
  return merged;
}

base::ListValue RequestHeaders(const base::DictValue& source) {
  base::ListValue headers;
  for (const auto item : source) {
    if (!item.second.is_string())
      continue;
    base::DictValue header;
    header.Set("name", item.first);
    header.Set("value", item.second.GetString());
    headers.Append(std::move(header));
  }
  return headers;
}

std::string FetchURLPattern(std::string_view url) {
  std::string pattern;
  for (char character : url) {
    if (character == '*' || character == '?' || character == '\\')
      pattern.push_back('\\');
    pattern.push_back(character);
  }
  return pattern;
}

bool ParseNetworkRules(const base::ListValue& input,
                       std::vector<NetworkRule>* output) {
  if (input.size() > kMaxRules)
    return false;
  output->reserve(input.size());
  for (const auto& item : input) {
    NetworkRule rule;
    if (!ParseNetworkRule(item, &rule))
      return false;
    output->push_back(std::move(rule));
  }
  return true;
}

base::DictValue FetchEnableParams(const std::vector<NetworkRule>& rules) {
  base::DictValue params;
  base::ListValue patterns;
  std::set<std::pair<std::string, std::string>> unique;
  for (const auto& rule : rules) {
    const std::string stage = rule.kind == "responseHeaders" ? "Response" : "Request";
    if (!unique.emplace(rule.url, stage).second)
      continue;
    base::DictValue pattern;
    pattern.Set("urlPattern", FetchURLPattern(rule.url));
    pattern.Set("requestStage", stage);
    patterns.Append(std::move(pattern));
  }
  params.Set("patterns", std::move(patterns));
  return params;
}

std::string Clipped(const std::string* source, bool* truncated) {
  if (!source)
    return {};
  if (source->size() <= kMaxFieldBytes)
    return *source;
  *truncated = true;
  std::string result = source->substr(0, kMaxFieldBytes);
  while (!result.empty() &&
         (static_cast<unsigned char>(result.back()) & 0xc0) == 0x80)
    result.pop_back();
  return result;
}

void PutString(base::DictValue* output, std::string_view key,
               const std::string* value, bool* truncated) {
  if (value)
    output->Set(key, Clipped(value, truncated));
}

bool SensitiveHeader(std::string_view name) {
  const std::string lower = base::ToLowerASCII(name);
  return lower == "authorization" || lower == "proxy-authorization" ||
         lower == "cookie" || lower == "set-cookie" ||
         lower == "x-api-key";
}

void CopyHeaders(base::DictValue* output, std::string_view key,
                 const base::DictValue* source, bool* truncated) {
  if (!source)
    return;
  base::ListValue headers;
  size_t bytes = 0;
  for (const auto item : *source) {
    const std::string& name = item.first;
    if (!item.second.is_string() || name.empty() || name.size() > 128) {
      *truncated = true;
      continue;
    }
    const std::string value = SensitiveHeader(name)
                                  ? "[redacted]"
                                  : item.second.GetString();
    if (value.size() > 1024 || headers.size() == kMaxHeaderCount ||
        bytes + name.size() + value.size() > kMaxHeaderBytes) {
      *truncated = true;
      break;
    }
    base::DictValue header;
    header.Set("name", name);
    header.Set("value", value);
    headers.Append(std::move(header));
    bytes += name.size() + value.size();
  }
  output->Set(key, std::move(headers));
}

std::string ConsoleText(const base::ListValue* args, bool* truncated) {
  std::string text;
  if (!args)
    return text;
  size_t count = 0;
  for (const auto& arg : *args) {
    if (++count > 8) {
      *truncated = true;
      break;
    }
    if (!arg.is_dict())
      continue;
    const auto& object = arg.GetDict();
    std::string piece;
    if (const auto* description = object.FindString("description")) {
      piece = *description;
    } else if (const auto* value = object.Find("value")) {
      if (value->is_string())
        piece = value->GetString();
      else if (value->is_int())
        piece = std::to_string(value->GetInt());
      else if (value->is_double())
        piece = std::to_string(value->GetDouble());
      else if (value->is_bool())
        piece = value->GetBool() ? "true" : "false";
    }
    if (piece.empty())
      continue;
    if (!text.empty())
      text += ' ';
    text += piece;
    if (text.size() > kMaxFieldBytes) {
      text = Clipped(&text, truncated);
      break;
    }
  }
  return text;
}

// "Uncaught" and what was thrown. The description of an error ends with its
// stack, which has a field of its own.
std::string ExceptionText(const base::DictValue& details, bool* truncated) {
  base::ListValue thrown;
  if (const auto* exception = details.FindDict("exception")) {
    thrown.Append(exception->Clone());
  }
  bool is_cut = false;
  std::string text = ConsoleText(&thrown, &is_cut);
  const size_t stack = text.find("\n    at ");
  if (stack != std::string::npos) {
    text.resize(stack);
  } else if (is_cut) {
    *truncated = true;
  }
  if (const auto* prefix = details.FindString("text")) {
    text = text.empty() ? *prefix : base::StrCat({*prefix, " ", text});
  }
  return Clipped(&text, truncated);
}

std::string ClipTo(std::string value, size_t limit, bool* truncated) {
  if (value.size() <= limit)
    return value;
  *truncated = true;
  value.resize(limit);
  while (!value.empty() &&
         (static_cast<unsigned char>(value.back()) & 0xc0) == 0x80)
    value.pop_back();
  return value;
}

void CopyConsoleStack(base::DictValue* data, const base::DictValue* trace,
                      bool* truncated) {
  if (!trace)
    return;
  const auto* frames = trace->FindList("callFrames");
  if (!frames)
    return;
  base::ListValue stack;
  for (const auto& item : *frames) {
    if (stack.size() == kMaxConsoleFrames) {
      *truncated = true;
      break;
    }
    if (!item.is_dict()) {
      *truncated = true;
      continue;
    }
    const auto& frame = item.GetDict();
    const auto* name = frame.FindString("functionName");
    std::string function = name && !name->empty() ? *name : "(anonymous)";
    function = ClipTo(std::move(function), kMaxConsoleFunctionBytes, truncated);
    if (function.empty())
      function = "(anonymous)";
    const auto* url = frame.FindString("url");
    std::string source = url && !url->empty() ? *url : "(unknown)";
    if (auto line = frame.FindInt("lineNumber");
        line && *line >= 0 && *line < 1000000) {
      source += ":" + std::to_string(*line + 1);
    }
    source = ClipTo(std::move(source), kMaxConsoleSourceBytes, truncated);
    if (source.empty())
      continue;
    base::DictValue copy;
    copy.Set("function", function);
    copy.Set("source", source);
    stack.Append(std::move(copy));
  }
  if (!stack.empty())
    data->Set("stack", std::move(stack));
}

bool CopyDOMNode(const base::DictValue* node, base::DictValue* copy,
                 bool* truncated, size_t* nested_budget = nullptr) {
  if (!node || !node->FindInt("nodeId") || !node->FindInt("nodeType") ||
      !node->FindString("nodeName"))
    return false;
  copy->Set("nodeId", *node->FindInt("nodeId"));
  copy->Set("nodeType", *node->FindInt("nodeType"));
  PutString(copy, "nodeName", node->FindString("nodeName"), truncated);
  PutString(copy, "nodeValue", node->FindString("nodeValue"), truncated);
  if (auto count = node->FindInt("childNodeCount"))
    copy->Set("childNodeCount", *count);
  if (const auto* attributes = node->FindList("attributes")) {
    base::ListValue values;
    for (const auto& value : *attributes) {
      if (!value.is_string() || values.size() == 32) {
        *truncated = true;
        break;
      }
      values.Append(Clipped(&value.GetString(), truncated));
    }
    copy->Set("attributes", std::move(values));
  }
  if (nested_budget) {
    if (const auto* children = node->FindList("children")) {
      base::ListValue copies;
      for (const auto& child : *children) {
        if (!child.is_dict() || *nested_budget == 0) {
          *truncated = true;
          break;
        }
        base::DictValue child_copy;
        if (!CopyDOMNode(&child.GetDict(), &child_copy, truncated)) {
          *truncated = true;
          continue;
        }
        copies.Append(std::move(child_copy));
        --*nested_budget;
      }
      copy->Set("children", std::move(copies));
    }
  }
  return true;
}

struct Projection {
  shaar_devtools_panel_event_id id;
  base::DictValue data;
  bool truncated = false;
};

std::string CommittedNavigationMethod(content::NavigationHandle* navigation) {
  std::string method = navigation->GetRequestMethod();
  if (!method.empty())
    return method;
  return navigation->IsPost() ? "POST" : "GET";
}

Projection CommittedDocumentRequest(std::string_view request_id,
                                    const std::string& url,
                                    const std::string& method) {
  Projection projection{};
  projection.id = SHAAR_DEVTOOLS_PANEL_REQUEST_WILL_BE_SENT;
  projection.data.Set("requestID", std::string(request_id));
  PutString(&projection.data, "url", &url, &projection.truncated);
  PutString(&projection.data, "method", &method, &projection.truncated);
  projection.data.Set("truncated", projection.truncated);
  return projection;
}

Projection CommittedDocumentResponse(std::string_view request_id,
                                     const std::string& url, int status) {
  Projection projection{};
  projection.id = SHAAR_DEVTOOLS_PANEL_RESPONSE_RECEIVED;
  projection.data.Set("requestID", std::string(request_id));
  PutString(&projection.data, "url", &url, &projection.truncated);
  projection.data.Set("status", status);
  projection.data.Set("truncated", projection.truncated);
  return projection;
}

// Only these fixed protocol notifications can cross the ABI. Each projection
// copies bounded named fields. Sensitive header values, cookies, post data and
// protocol JSON never enter the event envelope.
bool Project(std::string_view method, const base::DictValue& params,
             Projection* result) {
  auto& data = result->data;
  if (method.starts_with("Network.")) {
    const auto* request_id = params.FindString("requestId");
    if (!request_id || request_id->empty() || request_id->size() > 128)
      return false;
  }
  if (method == "DOM.documentUpdated") {
    result->id = SHAAR_DEVTOOLS_PANEL_DOM_DOCUMENT_UPDATED;
  } else if (method == "DOM.childNodeInserted" ||
             method == "DOM.shadowRootPushed") {
    result->id = method == "DOM.childNodeInserted"
        ? SHAAR_DEVTOOLS_PANEL_DOM_CHILD_INSERTED
        : SHAAR_DEVTOOLS_PANEL_DOM_SHADOW_ROOT_PUSHED;
    auto parent = method == "DOM.shadowRootPushed"
        ? params.FindInt("hostId") : params.FindInt("parentNodeId");
    if (!parent) return false;
    data.Set("parentNodeId", *parent);
    data.Set("previousNodeId", params.FindInt("previousNodeId").value_or(0));
    base::DictValue node;
    if (!CopyDOMNode(params.FindDict("node"), &node, &result->truncated))
      return false;
    data.Set("node", std::move(node));
  } else if (method == "DOM.setChildNodes") {
    result->id = SHAAR_DEVTOOLS_PANEL_DOM_CHILDREN_SET;
    auto parent = params.FindInt("parentId");
    const auto* nodes = params.FindList("nodes");
    if (!parent || !nodes) return false;
    data.Set("parentNodeId", *parent);
    base::ListValue copies;
    size_t nested_budget = 256;
    for (const auto& value : *nodes) {
      if (!value.is_dict() || copies.size() == 256) {
        result->truncated = true;
        break;
      }
      base::DictValue node;
      if (!CopyDOMNode(&value.GetDict(), &node, &result->truncated,
                       &nested_budget))
        return false;
      copies.Append(std::move(node));
    }
    data.Set("nodes", std::move(copies));
  } else if (method == "DOM.childNodeRemoved" ||
             method == "DOM.shadowRootPopped") {
    result->id = method == "DOM.childNodeRemoved"
        ? SHAAR_DEVTOOLS_PANEL_DOM_CHILD_REMOVED
        : SHAAR_DEVTOOLS_PANEL_DOM_SHADOW_ROOT_POPPED;
    auto parent = method == "DOM.shadowRootPopped"
        ? params.FindInt("hostId") : params.FindInt("parentNodeId");
    auto node = method == "DOM.shadowRootPopped"
        ? params.FindInt("rootId") : params.FindInt("nodeId");
    if (!parent || !node) return false;
    data.Set("parentNodeId", *parent);
    data.Set("nodeId", *node);
  } else if (method == "DOM.attributeModified") {
    result->id = SHAAR_DEVTOOLS_PANEL_DOM_ATTRIBUTE_MODIFIED;
    auto node = params.FindInt("nodeId");
    if (!node || !params.FindString("name")) return false;
    data.Set("nodeId", *node);
    PutString(&data, "name", params.FindString("name"), &result->truncated);
    PutString(&data, "value", params.FindString("value"), &result->truncated);
  } else if (method == "DOM.characterDataModified") {
    result->id = SHAAR_DEVTOOLS_PANEL_DOM_CHARACTER_DATA_MODIFIED;
    auto node = params.FindInt("nodeId");
    if (!node) return false;
    data.Set("nodeId", *node);
    PutString(&data, "value", params.FindString("characterData"), &result->truncated);
  } else if (method == "DOM.childNodeCountUpdated") {
    result->id = SHAAR_DEVTOOLS_PANEL_DOM_CHILD_COUNT_UPDATED;
    auto node = params.FindInt("nodeId");
    auto count = params.FindInt("childNodeCount");
    if (!node || !count) return false;
    data.Set("nodeId", *node);
    data.Set("childNodeCount", *count);
  } else if (method == "Runtime.consoleAPICalled") {
    result->id = SHAAR_DEVTOOLS_PANEL_CONSOLE_API_CALLED;
    PutString(&data, "level", params.FindString("type"), &result->truncated);
    data.Set("text", ConsoleText(params.FindList("args"), &result->truncated));
    if (const auto* args = params.FindList("args")) {
      for (const auto& arg : *args) {
        if (!arg.is_dict())
          continue;
        const auto* object_id = arg.GetDict().FindString("objectId");
        if (object_id && !object_id->empty() && object_id->size() <= kMaxFieldBytes)
          data.Set("objectID", *object_id);
      }
    }
    CopyConsoleStack(&data, params.FindDict("stackTrace"), &result->truncated);
  } else if (method == "Runtime.exceptionThrown") {
    result->id = SHAAR_DEVTOOLS_PANEL_EXCEPTION_THROWN;
    const auto* detail = params.FindDict("exceptionDetails");
    if (detail) {
      data.Set("text", ExceptionText(*detail, &result->truncated));
      CopyConsoleStack(&data, detail->FindDict("stackTrace"),
                       &result->truncated);
    }
  } else if (method == "Log.entryAdded") {
    result->id = SHAAR_DEVTOOLS_PANEL_LOG_ENTRY_ADDED;
    const auto* entry = params.FindDict("entry");
    PutString(&data, "text", entry ? entry->FindString("text") : nullptr,
              &result->truncated);
    PutString(&data, "level", entry ? entry->FindString("level") : nullptr,
              &result->truncated);
    if (entry)
      CopyConsoleStack(&data, entry->FindDict("stackTrace"), &result->truncated);
  } else if (method == "Network.requestWillBeSent") {
    result->id = SHAAR_DEVTOOLS_PANEL_REQUEST_WILL_BE_SENT;
    const auto* request = params.FindDict("request");
    PutString(&data, "requestID", params.FindString("requestId"),
              &result->truncated);
    PutString(&data, "url", request ? request->FindString("url") : nullptr,
              &result->truncated);
    PutString(&data, "method", request ? request->FindString("method") : nullptr,
              &result->truncated);
    CopyHeaders(&data, "requestHeaders",
                request ? request->FindDict("headers") : nullptr,
                &result->truncated);
  } else if (method == "Fetch.requestPaused") {
    const auto* id = params.FindString("requestId");
    const auto* request = params.FindDict("request");
    const auto* url = request ? request->FindString("url") : nullptr;
    if (!id || id->empty() || id->size() > 128 || !url || !ValidRuleURL(*url))
      return false;
    result->id = SHAAR_DEVTOOLS_PANEL_FETCH_REQUEST_PAUSED;
    data.Set("requestID", *id);
    data.Set("url", *url);
    PutString(&data, "method", request->FindString("method"), &result->truncated);
    PutString(&data, "resourceType", params.FindString("resourceType"),
              &result->truncated);
    if (auto status = params.FindInt("responseStatusCode"))
      data.Set("responseStatusCode", *status);
  } else if (method == "Network.eventSourceMessageReceived") {
    const auto* message = params.FindString("data");
    if (!message)
      return false;
    result->id = SHAAR_DEVTOOLS_PANEL_EVENT_SOURCE_MESSAGE_RECEIVED;
    PutString(&data, "requestID", params.FindString("requestId"),
              &result->truncated);
    PutString(&data, "eventName", params.FindString("eventName"),
              &result->truncated);
    PutString(&data, "eventId", params.FindString("eventId"), &result->truncated);
    PutString(&data, "data", message, &result->truncated);
    if (auto timestamp = params.FindDouble("timestamp"))
      data.Set("timestamp", *timestamp);
  } else if (method == "Network.webSocketCreated") {
    result->id = SHAAR_DEVTOOLS_PANEL_WEB_SOCKET_CREATED;
    PutString(&data, "requestID", params.FindString("requestId"),
              &result->truncated);
    PutString(&data, "url", params.FindString("url"), &result->truncated);
  } else if (method == "Network.webSocketHandshakeResponseReceived") {
    result->id = SHAAR_DEVTOOLS_PANEL_WEB_SOCKET_HANDSHAKE;
    const auto* response = params.FindDict("response");
    PutString(&data, "requestID", params.FindString("requestId"),
              &result->truncated);
    if (response) {
      if (auto status = response->FindInt("status"))
        data.Set("status", *status);
    }
  } else if (method == "Network.webSocketFrameSent" ||
             method == "Network.webSocketFrameReceived") {
    result->id = method == "Network.webSocketFrameSent"
                     ? SHAAR_DEVTOOLS_PANEL_WEB_SOCKET_FRAME_SENT
                     : SHAAR_DEVTOOLS_PANEL_WEB_SOCKET_FRAME_RECEIVED;
    const auto* response = params.FindDict("response");
    PutString(&data, "requestID", params.FindString("requestId"),
              &result->truncated);
    if (response) {
      if (auto opcode = response->FindInt("opcode"))
        data.Set("opcode", *opcode);
      PutString(&data, "payload", response->FindString("payloadData"),
                &result->truncated);
    }
  } else if (method == "Network.webSocketClosed") {
    result->id = SHAAR_DEVTOOLS_PANEL_WEB_SOCKET_CLOSED;
    PutString(&data, "requestID", params.FindString("requestId"),
              &result->truncated);
  } else if (method == "Network.requestWillBeSentExtraInfo") {
    result->id = SHAAR_DEVTOOLS_PANEL_REQUEST_WILL_BE_SENT;
    PutString(&data, "requestID", params.FindString("requestId"),
              &result->truncated);
    CopyHeaders(&data, "requestHeaders", params.FindDict("headers"),
                &result->truncated);
  } else if (method == "Network.responseReceived") {
    result->id = SHAAR_DEVTOOLS_PANEL_RESPONSE_RECEIVED;
    const auto* response = params.FindDict("response");
    PutString(&data, "requestID", params.FindString("requestId"),
              &result->truncated);
    PutString(&data, "url", response ? response->FindString("url") : nullptr,
              &result->truncated);
    PutString(&data, "mimeType", response ? response->FindString("mimeType") : nullptr,
              &result->truncated);
    if (response) {
      if (auto status = response->FindInt("status"))
        data.Set("status", *status);
      else if (auto status = response->FindDouble("status"))
        data.Set("status", *status);
    }
    CopyHeaders(&data, "responseHeaders",
                response ? response->FindDict("headers") : nullptr,
                &result->truncated);
  } else if (method == "Network.responseReceivedExtraInfo") {
    result->id = SHAAR_DEVTOOLS_PANEL_RESPONSE_RECEIVED;
    PutString(&data, "requestID", params.FindString("requestId"),
              &result->truncated);
    CopyHeaders(&data, "responseHeaders", params.FindDict("headers"),
                &result->truncated);
  } else if (method == "Network.loadingFinished" ||
             method == "Network.loadingFailed" ||
             method == "Network.dataReceived") {
    result->id = method == "Network.loadingFinished"
                     ? SHAAR_DEVTOOLS_PANEL_LOADING_FINISHED
                     : method == "Network.loadingFailed"
                           ? SHAAR_DEVTOOLS_PANEL_LOADING_FAILED
                           : SHAAR_DEVTOOLS_PANEL_DATA_RECEIVED;
    PutString(&data, "requestID", params.FindString("requestId"),
              &result->truncated);
    if (method == "Network.loadingFailed")
      PutString(&data, "text", params.FindString("errorText"),
                &result->truncated);
    if (auto bytes = params.FindDouble("encodedDataLength"))
      data.Set("encodedBytes", *bytes);
  } else if (method == "Page.lifecycleEvent") {
    result->id = SHAAR_DEVTOOLS_PANEL_PAGE_LIFECYCLE;
    PutString(&data, "name", params.FindString("name"), &result->truncated);
  } else if (method == "Performance.metrics") {
    result->id = SHAAR_DEVTOOLS_PANEL_PERFORMANCE_METRICS;
    base::ListValue metrics;
    const auto* source = params.FindList("metrics");
    if (source) {
      for (const auto& item : *source) {
        if (!item.is_dict() || metrics.size() == 32) {
          result->truncated = true;
          break;
        }
        const auto& metric = item.GetDict();
        const auto* name = metric.FindString("name");
        auto value = metric.FindDouble("value");
        if (!name || !value)
          continue;
        base::DictValue copy;
        PutString(&copy, "name", name, &result->truncated);
        copy.Set("value", *value);
        metrics.Append(std::move(copy));
      }
    }
    data.Set("metrics", std::move(metrics));
  } else {
    return false;
  }
  data.Set("truncated", result->truncated);
  return true;
}

bool EncodeProjectedEvent(Projection projection, int lease_id,
                          std::string* output) {
  size_t limit = kMaxEventBytes;
  if (projection.id == SHAAR_DEVTOOLS_PANEL_SCREENCAST_FRAME)
    limit = kMaxFrameBytes;
  if (projection.id == SHAAR_DEVTOOLS_PANEL_DOM_CHILDREN_SET)
    limit = kMaxDOMChildrenEventBytes;
  base::DictValue envelope;
  envelope.Set("schemaVersion", 1);
  envelope.Set("kind", "panelEvent");
  envelope.Set("eventID", static_cast<int>(projection.id));
  envelope.Set("leaseID", lease_id);
  envelope.Set("data", std::move(projection.data));
  return base::JSONWriter::Write(base::Value(std::move(envelope)), output) &&
         output->size() <= limit;
}

bool SameOriginURL(const std::string& value, const std::string& origin) {
  GURL url(value);
  return url.is_valid() && url.SchemeIsHTTPOrHTTPS() &&
         !url.has_username() && !url.has_password() &&
         url::Origin::Create(url).Serialize() == origin;
}

bool BoundedString(const base::DictValue& args, std::string_view key,
                   size_t maximum = kMaxFieldBytes) {
  const auto* value = args.FindString(key);
  return value && !value->empty() && value->size() <= maximum;
}

bool BoundedStorageText(const base::DictValue& args, std::string_view key,
                        size_t maximum = kMaxFieldBytes) {
  const auto* value = args.FindString(key);
  return value && value->size() <= maximum;
}

bool BoundedPage(const base::DictValue& args) {
  auto skip = args.FindInt("skipCount");
  auto page = args.FindInt("pageSize");
  return skip && *skip >= 0 && *skip <= 10000 && page &&
         *page > 0 && *page <= static_cast<int>(kMaxPhase2Rows);
}

void CopyText(base::DictValue* output, std::string_view target,
              const base::DictValue& source, std::string_view source_key,
              bool* truncated) {
  PutString(output, target, source.FindString(source_key), truncated);
}

bool BuildPhase2Command(int command_id, const base::DictValue& args,
                        const std::string& origin,
                        const std::set<std::string>& cache_ids,
                        const std::map<std::string, std::set<std::string>>& cache_urls,
                        const std::set<std::string>& worker_scopes,
                        const std::set<std::string>& resource_urls,
                        const std::string& frame_id,
                        const std::set<std::string>& script_ids,
                        base::DictValue* command) {
  base::DictValue params;
  const char* method = nullptr;
  switch (command_id) {
    case SHAAR_DEVTOOLS_PHASE2_DOM_STORAGE_ITEMS:
    case SHAAR_DEVTOOLS_PHASE2_DOM_STORAGE_SET:
    case SHAAR_DEVTOOLS_PHASE2_DOM_STORAGE_REMOVE:
    case SHAAR_DEVTOOLS_PHASE2_DOM_STORAGE_CLEAR: {
      if (!args.FindBool("isLocalStorage").has_value())
        return false;
      const bool local = *args.FindBool("isLocalStorage");
      base::DictValue storage;
      storage.Set("securityOrigin", origin);
      storage.Set("isLocalStorage", local);
      params.Set("storageId", std::move(storage));
      if (command_id == SHAAR_DEVTOOLS_PHASE2_DOM_STORAGE_ITEMS) {
        if (!HasKeys(args, {"isLocalStorage", "skipCount", "pageSize"}) ||
            !BoundedPage(args))
          return false;
        method = "DOMStorage.getDOMStorageItems";
      } else if (command_id == SHAAR_DEVTOOLS_PHASE2_DOM_STORAGE_SET) {
        if (!HasKeys(args, {"isLocalStorage", "key", "value"}) ||
            !BoundedStorageText(args, "key") ||
            !BoundedStorageText(args, "value", 16 * 1024))
          return false;
        params.Set("key", *args.FindString("key"));
        params.Set("value", *args.FindString("value"));
        method = "DOMStorage.setDOMStorageItem";
      } else if (command_id == SHAAR_DEVTOOLS_PHASE2_DOM_STORAGE_REMOVE) {
        if (!HasKeys(args, {"isLocalStorage", "key"}) ||
            !BoundedStorageText(args, "key"))
          return false;
        params.Set("key", *args.FindString("key"));
        method = "DOMStorage.removeDOMStorageItem";
      } else {
        if (!HasKeys(args, {"isLocalStorage"}))
          return false;
        method = "DOMStorage.clear";
      }
      break;
    }
    case SHAAR_DEVTOOLS_PHASE2_INDEXED_DB_NAMES:
    case SHAAR_DEVTOOLS_PHASE2_INDEXED_DB_SCHEMA:
    case SHAAR_DEVTOOLS_PHASE2_INDEXED_DB_DATA:
      params.Set("securityOrigin", origin);
      if (command_id == SHAAR_DEVTOOLS_PHASE2_INDEXED_DB_NAMES) {
        if (!args.empty())
          return false;
        method = "IndexedDB.requestDatabaseNames";
      } else if (command_id == SHAAR_DEVTOOLS_PHASE2_INDEXED_DB_SCHEMA) {
        if (!HasKeys(args, {"databaseName"}) ||
            !BoundedString(args, "databaseName"))
          return false;
        params.Set("databaseName", *args.FindString("databaseName"));
        method = "IndexedDB.requestDatabase";
      } else {
        if (!HasKeys(args, {"databaseName", "objectStoreName", "skipCount",
                            "pageSize"}) ||
            !BoundedString(args, "databaseName") ||
            !BoundedString(args, "objectStoreName") || !BoundedPage(args))
          return false;
        params.Set("databaseName", *args.FindString("databaseName"));
        params.Set("objectStoreName", *args.FindString("objectStoreName"));
        params.Set("skipCount", *args.FindInt("skipCount"));
        params.Set("pageSize", *args.FindInt("pageSize"));
        method = "IndexedDB.requestData";
      }
      break;
    case SHAAR_DEVTOOLS_PHASE2_CACHE_NAMES:
      if (!args.empty())
        return false;
      params.Set("securityOrigin", origin);
      method = "CacheStorage.requestCacheNames";
      break;
    case SHAAR_DEVTOOLS_PHASE2_CACHE_ENTRIES:
    case SHAAR_DEVTOOLS_PHASE2_CACHE_RESPONSE:
      if (!BoundedString(args, "cacheID", 256) ||
          !cache_ids.contains(*args.FindString("cacheID")))
        return false;
      params.Set("cacheId", *args.FindString("cacheID"));
      if (command_id == SHAAR_DEVTOOLS_PHASE2_CACHE_ENTRIES) {
        if (!HasKeys(args, {"cacheID", "skipCount", "pageSize"}) ||
            !BoundedPage(args))
          return false;
        params.Set("skipCount", *args.FindInt("skipCount"));
        params.Set("pageSize", *args.FindInt("pageSize"));
        method = "CacheStorage.requestEntries";
      } else {
        auto known_urls = cache_urls.find(*args.FindString("cacheID"));
        if (!HasKeys(args, {"cacheID", "requestURL"}) ||
            !BoundedString(args, "requestURL") ||
            !SameOriginURL(*args.FindString("requestURL"), origin) ||
            known_urls == cache_urls.end() ||
            !known_urls->second.contains(*args.FindString("requestURL")))
          return false;
        params.Set("requestURL", *args.FindString("requestURL"));
        params.Set("requestHeaders", base::ListValue());
        method = "CacheStorage.requestCachedResponse";
      }
      break;
    case SHAAR_DEVTOOLS_PHASE2_SERVICE_WORKER_UPDATE:
    case SHAAR_DEVTOOLS_PHASE2_SERVICE_WORKER_UNREGISTER:
      if (!HasKeys(args, {"scopeURL"}) ||
          !BoundedString(args, "scopeURL") ||
          !SameOriginURL(*args.FindString("scopeURL"), origin) ||
          !worker_scopes.contains(*args.FindString("scopeURL")))
        return false;
      params.Set("scopeURL", *args.FindString("scopeURL"));
      method = command_id == SHAAR_DEVTOOLS_PHASE2_SERVICE_WORKER_UPDATE
                   ? "ServiceWorker.updateRegistration"
                   : "ServiceWorker.unregister";
      break;
    case SHAAR_DEVTOOLS_PHASE2_PERFORMANCE_METRICS:
    case SHAAR_DEVTOOLS_PHASE2_DOM_COUNTERS:
    case SHAAR_DEVTOOLS_PHASE2_RESOURCE_TREE:
    case SHAAR_DEVTOOLS_PHASE2_LONG_TASKS:
    case SHAAR_DEVTOOLS_PHASE2_VITALS_INPUTS:
      if (!args.empty())
        return false;
      if (command_id == SHAAR_DEVTOOLS_PHASE2_PERFORMANCE_METRICS)
        method = "Performance.getMetrics";
      else if (command_id == SHAAR_DEVTOOLS_PHASE2_DOM_COUNTERS)
        method = "Memory.getDOMCounters";
      else if (command_id == SHAAR_DEVTOOLS_PHASE2_RESOURCE_TREE)
        method = "Page.getResourceTree";
      else {
        method = "Runtime.evaluate";
        if (command_id == SHAAR_DEVTOOLS_PHASE2_LONG_TASKS) {
          // Long tasks never enter the timeline buffer, so getEntriesByType stays empty.
          params.Set("expression",
                     "(()=>{const g=globalThis;const push=e=>{g.__shaarLongTasks.push({name:e.name,startTime:e.startTime,duration:e.duration});if(g.__shaarLongTasks.length>50)g.__shaarLongTasks.splice(0,g.__shaarLongTasks.length-50);};if(!g.__shaarLongTasks){g.__shaarLongTasks=[];g.__shaarLongTaskObserver=new PerformanceObserver(list=>{for(const e of list.getEntries())push(e);});g.__shaarLongTaskObserver.observe({type:'longtask',buffered:true});}for(const e of g.__shaarLongTaskObserver.takeRecords())push(e);return JSON.stringify(g.__shaarLongTasks);})()");
        } else {
          params.Set("expression",
                     "JSON.stringify({ttfb:performance.getEntriesByType('navigation')[0]?.responseStart,fcp:performance.getEntriesByName('first-contentful-paint')[0]?.startTime,events:performance.getEntriesByType('event').slice(-50).map(e=>({duration:e.duration,startTime:e.startTime,interactionId:e.interactionId}))})");
        }
        params.Set("returnByValue", true);
        params.Set("silent", true);
      }
      break;
    case SHAAR_DEVTOOLS_PHASE2_CONSOLE_PROPERTIES:
      if (!HasKeys(args, {"objectID"}) || !BoundedString(args, "objectID"))
        return false;
      params.Set("objectId", *args.FindString("objectID"));
      params.Set("ownProperties", true);
      method = "Runtime.getProperties";
      break;
    case SHAAR_DEVTOOLS_PHASE2_RESOURCE_CONTENT:
      if (!HasKeys(args, {"resourceURL"}) ||
          !BoundedString(args, "resourceURL") || frame_id.empty() ||
          !resource_urls.contains(*args.FindString("resourceURL")) ||
          !SameOriginURL(*args.FindString("resourceURL"), origin))
        return false;
      params.Set("frameId", frame_id);
      params.Set("url", *args.FindString("resourceURL"));
      method = "Page.getResourceContent";
      break;
    case SHAAR_DEVTOOLS_PHASE2_SCRIPT_SOURCE:
      if (!HasKeys(args, {"scriptID"}) ||
          !BoundedString(args, "scriptID", 128) ||
          !script_ids.contains(*args.FindString("scriptID")))
        return false;
      params.Set("scriptId", *args.FindString("scriptID"));
      method = "Debugger.getScriptSource";
      break;
    default:
      return false;
  }
  command->Set("method", method);
  command->Set("params", std::move(params));
  return true;
}

bool ProjectPhase2Result(int command_id, const base::DictValue& result,
                         const base::DictValue& args, const std::string& origin,
                         std::set<std::string>* cache_ids,
                         std::map<std::string, std::set<std::string>>* cache_urls,
                         std::set<std::string>* resource_urls,
                         std::string* frame_id, std::string* output) {
  base::DictValue reply;
  reply.Set("schemaVersion", 1);
  reply.Set("commandID", command_id);
  base::ListValue items;
  bool truncated = false;
  const base::ListValue* source = nullptr;
  switch (command_id) {
    case SHAAR_DEVTOOLS_PHASE2_DOM_STORAGE_ITEMS:
      source = result.FindList("entries");
      if (!source)
        return false;
      for (size_t i = static_cast<size_t>(*args.FindInt("skipCount"));
           i < source->size() &&
           items.size() < static_cast<size_t>(*args.FindInt("pageSize")); ++i) {
        const auto& row = (*source)[i];
        if (!row.is_list() || row.GetList().size() != 2 ||
            !row.GetList()[0].is_string() || !row.GetList()[1].is_string())
          continue;
        base::DictValue item;
        PutString(&item, "key", &row.GetList()[0].GetString(), &truncated);
        PutString(&item, "value", &row.GetList()[1].GetString(), &truncated);
        items.Append(std::move(item));
      }
      reply.Set("hasMore", source->size() >
                               static_cast<size_t>(*args.FindInt("skipCount")) +
                                   items.size());
      break;
    case SHAAR_DEVTOOLS_PHASE2_INDEXED_DB_NAMES:
      source = result.FindList("databaseNames");
      if (!source)
        return false;
      for (const auto& row : *source) {
        if (items.size() == kMaxPhase2Rows) {
          truncated = true;
          break;
        }
        if (!row.is_string())
          continue;
        base::DictValue item;
        PutString(&item, "name", &row.GetString(), &truncated);
        items.Append(std::move(item));
      }
      break;
    case SHAAR_DEVTOOLS_PHASE2_INDEXED_DB_SCHEMA: {
      const auto* database = result.FindDict("databaseWithObjectStores");
      source = database ? database->FindList("objectStores") : nullptr;
      if (!source)
        return false;
      for (const auto& row : *source) {
        if (items.size() == kMaxPhase2Rows) {
          truncated = true;
          break;
        }
        if (!row.is_dict())
          continue;
        base::DictValue item;
        CopyText(&item, "name", row.GetDict(), "name", &truncated);
        items.Append(std::move(item));
      }
      break;
    }
    case SHAAR_DEVTOOLS_PHASE2_INDEXED_DB_DATA:
      source = result.FindList("objectStoreDataEntries");
      if (!source || source->size() > kMaxPhase2Rows)
        return false;
      for (const auto& row : *source) {
        if (!row.is_dict())
          continue;
        base::DictValue item;
        const auto& entry = row.GetDict();
        for (const char* field : {"key", "primaryKey", "value"}) {
          const auto* object = entry.FindDict(field);
          if (!object)
            continue;
          const auto* value = object->FindString("description");
          if (!value)
            value = object->FindString("value");
          PutString(&item, field, value, &truncated);
        }
        items.Append(std::move(item));
      }
      reply.Set("hasMore", result.FindBool("hasMore").value_or(false));
      break;
    case SHAAR_DEVTOOLS_PHASE2_CACHE_NAMES:
      source = result.FindList("caches");
      if (!source)
        return false;
      cache_ids->clear();
      cache_urls->clear();
      for (const auto& row : *source) {
        if (items.size() == kMaxPhase2Rows) {
          truncated = true;
          break;
        }
        if (!row.is_dict())
          continue;
        const auto& cache = row.GetDict();
        const auto* id = cache.FindString("cacheId");
        const auto* security_origin = cache.FindString("securityOrigin");
        if (!id || id->size() > 256 || !security_origin ||
            *security_origin != origin)
          continue;
        cache_ids->insert(*id);
        base::DictValue item;
        item.Set("cacheID", *id);
        CopyText(&item, "name", cache, "cacheName", &truncated);
        items.Append(std::move(item));
      }
      break;
    case SHAAR_DEVTOOLS_PHASE2_CACHE_ENTRIES:
      source = result.FindList("cacheDataEntries");
      if (!source || source->size() > kMaxPhase2Rows)
        return false;
      (*cache_urls)[*args.FindString("cacheID")].clear();
      for (const auto& row : *source) {
        if (!row.is_dict())
          continue;
        const auto& entry = row.GetDict();
        const auto* url = entry.FindString("requestURL");
        if (!url || !SameOriginURL(*url, origin))
          continue;
        (*cache_urls)[*args.FindString("cacheID")].insert(*url);
        base::DictValue item;
        CopyText(&item, "url", entry, "requestURL", &truncated);
        CopyText(&item, "method", entry, "requestMethod", &truncated);
        if (auto status = entry.FindInt("responseStatus"))
          item.Set("status", *status);
        items.Append(std::move(item));
      }
      if (auto total = result.FindDouble("returnCount")) {
        reply.Set("hasMore", *total > *args.FindInt("skipCount") + items.size());
      } else {
        reply.Set("hasMore", items.size() == kMaxPhase2Rows);
      }
      break;
    case SHAAR_DEVTOOLS_PHASE2_CACHE_RESPONSE: {
      const auto* response = result.FindDict("response");
      const auto* body = response ? response->FindString("body") : nullptr;
      if (!body || body->size() > kMaxBodyBytes)
        return false;
      reply.Set("body", *body);
      reply.Set("base64Encoded", true);
      break;
    }
    case SHAAR_DEVTOOLS_PHASE2_PERFORMANCE_METRICS:
      source = result.FindList("metrics");
      if (!source)
        return false;
      for (const auto& row : *source) {
        if (items.size() == 32) {
          truncated = true;
          break;
        }
        if (!row.is_dict())
          continue;
        const auto& metric = row.GetDict();
        const auto* name = metric.FindString("name");
        auto value = metric.FindDouble("value");
        if (!name || !value || !std::isfinite(*value))
          continue;
        if (*name != "Timestamp" && *name != "Documents" &&
            *name != "Nodes" && *name != "JSEventListeners" &&
            *name != "TaskDuration" && *name != "JSHeapUsedSize" &&
            *name != "JSHeapTotalSize" && *name != "FirstContentfulPaint" &&
            *name != "DomContentLoaded" && *name != "NavigationStart")
          continue;
        base::DictValue item;
        item.Set("name", *name);
        item.Set("value", *value);
        items.Append(std::move(item));
      }
      break;
    case SHAAR_DEVTOOLS_PHASE2_DOM_COUNTERS:
      for (const char* name : {"documents", "nodes", "jsEventListeners"}) {
        auto value = result.FindInt(name);
        if (!value || *value < 0)
          return false;
        reply.Set(name, *value);
      }
      break;
    case SHAAR_DEVTOOLS_PHASE2_RESOURCE_TREE: {
      const auto* tree = result.FindDict("frameTree");
      const auto* frame = tree ? tree->FindDict("frame") : nullptr;
      source = tree ? tree->FindList("resources") : nullptr;
      const auto* id = frame ? frame->FindString("id") : nullptr;
      if (!id || id->size() > 256 || !source)
        return false;
      *frame_id = *id;
      resource_urls->clear();
      const auto* document_url = frame->FindString("url");
      if (document_url && document_url->size() <= kMaxFieldBytes &&
          SameOriginURL(*document_url, origin)) {
        resource_urls->insert(*document_url);
        base::DictValue document;
        document.Set("url", *document_url);
        document.Set("type", "Document");
        items.Append(std::move(document));
      }
      for (const auto& row : *source) {
        if (items.size() == kMaxPhase2Rows) {
          truncated = true;
          break;
        }
        if (!row.is_dict())
          continue;
        const auto& resource = row.GetDict();
        const auto* url = resource.FindString("url");
        if (!url || url->size() > kMaxFieldBytes ||
            !SameOriginURL(*url, origin))
          continue;
        resource_urls->insert(*url);
        base::DictValue item;
        item.Set("url", *url);
        CopyText(&item, "type", resource, "type", &truncated);
        CopyText(&item, "mimeType", resource, "mimeType", &truncated);
        items.Append(std::move(item));
      }
      break;
    }
    case SHAAR_DEVTOOLS_PHASE2_CONSOLE_PROPERTIES: {
      const auto* properties = result.FindList("result");
      if (!properties)
        return false;
      for (const base::ListValue* group :
           {properties, result.FindList("internalProperties")}) {
        if (!group)
          continue;
        for (const auto& row : *group) {
          if (items.size() == kMaxPhase2Rows) {
            truncated = true;
            break;
          }
          if (!row.is_dict())
            continue;
          const auto& property = row.GetDict();
          const auto* name = property.FindString("name");
          const auto* value = property.FindDict("value");
          if (!name || name->empty() || name->size() > 128 || !value)
            continue;
          base::DictValue item;
          item.Set("name", *name);
          const auto* description = value->FindString("description");
          std::string display = description ? *description : "undefined";
          if (!description) {
            if (const auto* raw = value->Find("value"))
              base::JSONWriter::Write(*raw, &display);
          }
          PutString(&item, "value", &display, &truncated);
          PutString(&item, "objectID", value->FindString("objectId"), &truncated);
          items.Append(std::move(item));
        }
      }
      break;
    }
    case SHAAR_DEVTOOLS_PHASE2_RESOURCE_CONTENT: {
      const auto* content = result.FindString("content");
      if (!content || content->size() > kMaxBodyBytes)
        return false;
      reply.Set("body", *content);
      reply.Set("base64Encoded", result.FindBool("base64Encoded").value_or(false));
      break;
    }
    case SHAAR_DEVTOOLS_PHASE2_SCRIPT_SOURCE: {
      const auto* content = result.FindString("scriptSource");
      if (!content || content->size() > kMaxScriptSourceBytes)
        return false;
      reply.Set("body", *content);
      reply.Set("base64Encoded", false);
      break;
    }
    case SHAAR_DEVTOOLS_PHASE2_LONG_TASKS:
    case SHAAR_DEVTOOLS_PHASE2_VITALS_INPUTS: {
      const auto* remote = result.FindDict("result");
      const auto* json = remote ? remote->FindString("value") : nullptr;
      if (!json || json->size() > kMaxPhase2ReplyBytes)
        return false;
      auto parsed = base::JSONReader::Read(*json, base::JSON_PARSE_RFC);
      if (!parsed)
        return false;
      if (command_id == SHAAR_DEVTOOLS_PHASE2_LONG_TASKS) {
        if (!parsed->is_list() || parsed->GetList().size() > kMaxPhase2Rows)
          return false;
        for (const auto& row : parsed->GetList()) {
          if (!row.is_dict())
            continue;
          const auto& task = row.GetDict();
          auto start = task.FindDouble("startTime");
          auto duration = task.FindDouble("duration");
          if (!start || !duration || !std::isfinite(*start) ||
              !std::isfinite(*duration) || *duration < 0)
            continue;
          base::DictValue item;
          CopyText(&item, "name", task, "name", &truncated);
          item.Set("startTime", *start);
          item.Set("duration", *duration);
          items.Append(std::move(item));
        }
      } else {
        if (!parsed->is_dict())
          return false;
        const auto& vitals = parsed->GetDict();
        for (const char* field : {"ttfb", "fcp"}) {
          auto value = vitals.FindDouble(field);
          if (!value || !std::isfinite(*value) || *value < 0)
            continue;
          base::DictValue item;
          item.Set("name", field);
          item.Set("value", *value);
          items.Append(std::move(item));
        }
        const auto* events = vitals.FindList("events");
        if (events && events->size() > kMaxPhase2Rows)
          return false;
        if (events) {
          for (const auto& row : *events) {
            if (items.size() == kMaxPhase2Rows) {
              truncated = true;
              break;
            }
            if (!row.is_dict())
              continue;
            const auto& event = row.GetDict();
            auto start = event.FindDouble("startTime");
            auto duration = event.FindDouble("duration");
            auto interaction = event.FindInt("interactionId");
            if (!start || !duration || !interaction ||
                !std::isfinite(*start) || !std::isfinite(*duration) ||
                *duration < 0 || *interaction <= 0)
              continue;
            base::DictValue item;
            item.Set("name", "event");
            item.Set("startTime", *start);
            item.Set("duration", *duration);
            item.Set("interactionID", *interaction);
            items.Append(std::move(item));
          }
        }
      }
      break;
    }
    default:
      if (!result.empty())
        return false;
      break;
  }
  reply.Set("items", std::move(items));
  reply.Set("truncated", truncated);
  size_t limit = kMaxPhase2ReplyBytes;
  if (command_id == SHAAR_DEVTOOLS_PHASE2_SCRIPT_SOURCE)
    limit = 32 * 1024 * 1024;
  if (command_id == SHAAR_DEVTOOLS_PHASE2_CACHE_RESPONSE ||
      command_id == SHAAR_DEVTOOLS_PHASE2_RESOURCE_CONTENT)
    limit = kMaxBodyBytes + 1024;
  return base::JSONWriter::Write(base::Value(std::move(reply)), output) &&
         output->size() <= limit;
}

bool ProjectPhase2Event(std::string_view method, const base::DictValue& params,
                        const std::string& origin, Projection* projection,
                        std::set<std::string>* worker_scopes) {
  auto& data = projection->data;
  if (method.starts_with("DOMStorage.")) {
    const auto* storage = params.FindDict("storageId");
    const auto* security_origin = storage ? storage->FindString("securityOrigin") : nullptr;
    auto local = storage ? storage->FindBool("isLocalStorage") : std::nullopt;
    if (!security_origin || *security_origin != origin || !local)
      return false;
    data.Set("isLocalStorage", *local);
    if (method == "DOMStorage.domStorageItemAdded") {
      projection->id = SHAAR_DEVTOOLS_PANEL_DOM_STORAGE_ADDED;
      CopyText(&data, "key", params, "key", &projection->truncated);
      CopyText(&data, "value", params, "newValue", &projection->truncated);
    } else if (method == "DOMStorage.domStorageItemUpdated") {
      projection->id = SHAAR_DEVTOOLS_PANEL_DOM_STORAGE_UPDATED;
      CopyText(&data, "key", params, "key", &projection->truncated);
      CopyText(&data, "value", params, "newValue", &projection->truncated);
    } else if (method == "DOMStorage.domStorageItemRemoved") {
      projection->id = SHAAR_DEVTOOLS_PANEL_DOM_STORAGE_REMOVED;
      CopyText(&data, "key", params, "key", &projection->truncated);
    } else if (method == "DOMStorage.domStorageItemsCleared") {
      projection->id = SHAAR_DEVTOOLS_PANEL_DOM_STORAGE_CLEARED;
    } else {
      return false;
    }
  } else if (method == "ServiceWorker.workerRegistrationUpdated") {
    projection->id = SHAAR_DEVTOOLS_PANEL_SERVICE_WORKER_REGISTRATION;
    const auto* registrations = params.FindList("registrations");
    if (!registrations)
      return false;
    base::ListValue items;
    for (const auto& row : *registrations) {
      if (items.size() == 32) {
        projection->truncated = true;
        break;
      }
      if (!row.is_dict())
        continue;
      const auto& registration = row.GetDict();
      const auto* scope = registration.FindString("scopeURL");
      if (!scope || scope->size() > kMaxFieldBytes ||
          !SameOriginURL(*scope, origin))
        continue;
      if (registration.FindBool("isDeleted").value_or(false))
        worker_scopes->erase(*scope);
      else
        worker_scopes->insert(*scope);
      base::DictValue item;
      item.Set("scopeURL", *scope);
      CopyText(&item, "registrationID", registration, "registrationId",
               &projection->truncated);
      item.Set("deleted", registration.FindBool("isDeleted").value_or(false));
      items.Append(std::move(item));
    }
    data.Set("items", std::move(items));
  } else if (method == "ServiceWorker.workerVersionUpdated") {
    projection->id = SHAAR_DEVTOOLS_PANEL_SERVICE_WORKER_VERSION;
    const auto* versions = params.FindList("versions");
    if (!versions)
      return false;
    base::ListValue items;
    for (const auto& row : *versions) {
      if (items.size() == 32) {
        projection->truncated = true;
        break;
      }
      if (!row.is_dict())
        continue;
      const auto& version = row.GetDict();
      const auto* script = version.FindString("scriptURL");
      if (!script || !SameOriginURL(*script, origin))
        continue;
      base::DictValue item;
      CopyText(&item, "scriptURL", version, "scriptURL", &projection->truncated);
      CopyText(&item, "registrationID", version, "registrationId", &projection->truncated);
      CopyText(&item, "versionID", version, "versionId", &projection->truncated);
      CopyText(&item, "status", version, "status", &projection->truncated);
      CopyText(&item, "runningStatus", version, "runningStatus", &projection->truncated);
      items.Append(std::move(item));
    }
    data.Set("items", std::move(items));
  } else if (method == "ServiceWorker.workerErrorReported") {
    projection->id = SHAAR_DEVTOOLS_PANEL_SERVICE_WORKER_ERROR;
    const auto* error = params.FindDict("errorMessage");
    if (!error)
      return false;
    const auto* script = error->FindString("sourceURL");
    if (!script || !SameOriginURL(*script, origin))
      return false;
    CopyText(&data, "text", *error, "errorMessage", &projection->truncated);
  } else if (method == "Debugger.scriptParsed") {
    projection->id = SHAAR_DEVTOOLS_PANEL_SCRIPT_PARSED;
    const auto* url = params.FindString("url");
    const auto* id = params.FindString("scriptId");
    if (!url || !id || id->empty() || id->size() > 128 ||
        !SameOriginURL(*url, origin))
      return false;
    CopyText(&data, "url", params, "url", &projection->truncated);
    CopyText(&data, "scriptID", params, "scriptId", &projection->truncated);
    CopyText(&data, "sourceMapURL", params, "sourceMapURL",
             &projection->truncated);
  } else if (method == "PerformanceTimeline.timelineEventAdded") {
    projection->id = SHAAR_DEVTOOLS_PANEL_PERFORMANCE_TIMELINE;
    const auto* entry = params.FindDict("event");
    const auto* type = entry ? entry->FindString("type") : nullptr;
    if (!type || (*type != "largest-contentful-paint" &&
                  *type != "layout-shift"))
      return false;
    data.Set("type", *type);
    CopyText(&data, "name", *entry, "name", &projection->truncated);
    if (auto time = entry->FindDouble("time"))
      data.Set("time", *time);
    else
      return false;
    if (auto duration = entry->FindDouble("duration"))
      data.Set("duration", *duration);
    if (*type == "largest-contentful-paint") {
      const auto* lcp = entry->FindDict("lcpDetails");
      if (!lcp)
        return false;
      for (const char* field : {"renderTime", "loadTime", "size"}) {
        if (auto value = lcp->FindDouble(field))
          data.Set(field, *value);
      }
    } else {
      const auto* shift = entry->FindDict("layoutShiftDetails");
      if (!shift)
        return false;
      if (auto value = shift->FindDouble("value"))
        data.Set("value", *value);
      data.Set("hadRecentInput", shift->FindBool("hadRecentInput").value_or(false));
    }
  } else {
    return false;
  }
  data.Set("truncated", projection->truncated);
  return true;
}

class PanelClient;
std::map<content::WebContents*, PanelClient*>& Leases() {
  static base::NoDestructor<std::map<content::WebContents*, PanelClient*>> leases;
  return *leases;
}
int& NextLeaseID() {
  static int next = 1;
  return next;
}

class PanelClient final : public content::DevToolsAgentHostClient,
                          public content::WebContentsObserver {
 public:
  PanelClient(shaar_engine* engine, shaar_scope scope, shaar_window* window,
              shaar_tab* tab, content::WebContents* contents,
              DevToolsTargetIdentity identity,
              scoped_refptr<content::DevToolsAgentHost> host, int lease_id)
      : content::WebContentsObserver(contents), engine_(engine), scope_(scope),
        window_(window), tab_(tab), contents_(contents),
        identity_(std::move(identity)), host_(std::move(host)),
        lease_id_(lease_id),
        origin_(url::Origin::Create(contents->GetLastCommittedURL()).Serialize()) {}

  bool Attach() {
    attached_ = host_->AttachClient(this);
    if (!attached_)
      return false;
    const char* commands[] = {
        R"({"id":-1,"method":"Runtime.enable"})",
        R"({"id":-2,"method":"Log.enable"})",
        R"({"id":-3,"method":"Network.enable"})",
        R"({"id":-4,"method":"Page.enable"})",
        R"({"id":-5,"method":"Page.setLifecycleEventsEnabled","params":{"enabled":true}})",
        R"({"id":-6,"method":"Performance.enable"})",
        R"({"id":-7,"method":"DOMStorage.enable"})",
        R"({"id":-8,"method":"IndexedDB.enable"})",
        R"({"id":-9,"method":"ServiceWorker.enable"})",
        R"({"id":-10,"method":"PerformanceTimeline.enable","params":{"eventTypes":["largest-contentful-paint","layout-shift"]}})",
        // The panel has no way to go on, so no page may stop for it. Comes
        // first, because enabling can stop at once.
        R"({"id":-12,"method":"Debugger.setSkipAllPauses","params":{"skip":true}})",
        R"({"id":-11,"method":"Debugger.enable"})"};
    for (const char* command : commands) {
      host_->DispatchProtocolMessage(this, base::as_byte_span(std::string_view(command)));
    }
    return true;
  }

  ~PanelClient() override {
    if (attached_)
      host_->DetachClient(this);
  }

  int lease_id() const { return lease_id_; }
  content::DevToolsAgentHost* host() const { return host_.get(); }
  shaar_engine* engine() const { return engine_; }
  void Activate() {
    ready_ = true;
    ScheduleFlush();
    EnableProtocolDOMForPanel(host_.get());
  }

  bool ReceiveProtocolEvent(std::string_view method, const base::DictValue& params) {
    if (!StillOwnsTarget()) {
      Close();
      return false;
    }
    Projection projection{};
    return Project(method, params, &projection) && Enqueue(std::move(projection));
  }
  const DevToolsTargetIdentity& identity() const { return identity_; }
  bool Matches(shaar_engine* engine, const DevToolsTargetIdentity& identity) const {
    return engine_ == engine && identity_.profile_id == identity.profile_id &&
           identity_.session_id == identity.session_id &&
           identity_.window_id == identity.window_id &&
           identity_.tab_id == identity.tab_id;
  }

  void Close() {
    if (closing_)
      return;
    closing_ = true;
    if (attached_) {
      ResumePausedRequests();
      if (!rules_.empty() || pending_rules_)
        SendCommand("Fetch.disable", base::DictValue());
    }
    StopScreencast();
    Leases().erase(contents_);
    auto pending = std::move(pending_bodies_);
    auto phase2 = std::move(pending_phase2_);
    queue_.clear();
    queued_bytes_ = 0;
    for (auto& entry : pending)
      Reply(entry.second, SHAAR_CANCELLED, {}, "DevTools panel lease closed");
    for (auto& entry : phase2)
      Reply(entry.second.reply, SHAAR_CANCELLED, {}, "DevTools panel lease closed");
    if (pending_rules_)
      Reply(pending_rules_->reply, SHAAR_CANCELLED, {}, "DevTools panel lease closed");
    delete this;
  }

  shaar_error_code InstallRules(const base::ListValue& input, ReplyTarget reply,
                                shaar_error* error) {
    if (pending_rules_)
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid or pending network rules");
    std::vector<NetworkRule> next;
    if (!ParseNetworkRules(input, &next))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid network rule");
    if (next_command_id_ == INT_MAX)
      return Fail(error, SHAAR_NOT_READY, "panel command IDs exhausted");
    ResumePausedRequests();
    base::DictValue params = next.empty() ? base::DictValue()
                                          : FetchEnableParams(next);
    const int command_id = next_command_id_;
    pending_rules_ = PendingRules{reply, command_id, std::move(rules_)};
    rules_ = std::move(next);
    if (!SendCommand(rules_.empty() ? "Fetch.disable" : "Fetch.enable",
                     std::move(params))) {
      if (pending_rules_) {
        rules_ = std::move(pending_rules_->previous);
        pending_rules_.reset();
      }
      return Fail(error, SHAAR_NOT_READY, "network rules command unavailable");
    }
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE, base::BindOnce(&PanelClient::RulesTimedOut,
                                  weak_factory_.GetWeakPtr(), command_id),
        base::Seconds(15));
    return SHAAR_OK;
  }

  shaar_error_code GetBody(const std::string& request_id, ReplyTarget reply,
                           shaar_error* error) {
    if (!known_requests_.contains(request_id))
      return Fail(error, SHAAR_NOT_FOUND, "unknown panel request ID");
    if (pending_bodies_.size() >= kMaxPendingBodies)
      return Fail(error, SHAAR_NOT_READY, "too many pending response bodies");
    if (next_command_id_ == INT_MAX)
      return Fail(error, SHAAR_NOT_READY, "panel command IDs exhausted");
    const int command_id = next_command_id_++;
    base::DictValue params;
    params.Set("requestId", request_id);
    base::DictValue command;
    command.Set("id", command_id);
    command.Set("method", "Network.getResponseBody");
    command.Set("params", std::move(params));
    std::string json;
    if (!base::JSONWriter::Write(base::Value(std::move(command)), &json))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid body request");
    pending_bodies_.emplace(command_id, reply);
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE, base::BindOnce(&PanelClient::BodyTimedOut,
                                  weak_factory_.GetWeakPtr(), command_id),
        base::Seconds(15));
    host_->DispatchProtocolMessage(this, base::as_byte_span(json));
    return SHAAR_OK;
  }

  shaar_error_code ControlScreencast(int command, int session,
                                    ReplyTarget reply, shaar_error* error) {
    if (command == SHAAR_DEVTOOLS_SCREENCAST_START) {
      if (recording_ || pending_start_)
        return Fail(error, SHAAR_CONFLICT, "screencast already started");
      capture_lease_ = StartHiddenProbeCapture(contents_);
      if (!capture_lease_)
        return Fail(error, SHAAR_NOT_READY, "screencast capture unavailable");
      pending_start_ = std::make_unique<ReplyTarget>(reply);
      recording_ = true;
      base::DictValue params;
      params.Set("expression", MaskExpression(true));
      params.Set("returnByValue", true);
      params.Set("awaitPromise", true);
      const int command_id = next_command_id_;
      mask_setup_id_ = command_id;
      if (SendCommand("Runtime.evaluate", std::move(params)) == command_id) {
        base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
            FROM_HERE, base::BindOnce(&PanelClient::MaskStartTimedOut,
                                      weak_factory_.GetWeakPtr(), command_id),
            base::Seconds(3));
        return SHAAR_OK;
      }
      mask_setup_id_ = 0;
      pending_start_.reset();
      recording_ = false;
      capture_lease_.RunAndReset();
      return Fail(error, SHAAR_NOT_READY, "screencast command unavailable");
    }
    if (command == SHAAR_DEVTOOLS_SCREENCAST_STOP) {
      StopScreencast();
      Reply(reply, SHAAR_OK, R"({"schemaVersion":1})");
      return SHAAR_OK;
    }
    if (command == SHAAR_DEVTOOLS_SCREENCAST_ACK && session > 0 &&
        session == awaiting_ack_) {
      SendAck(session);
      awaiting_ack_ = 0;
      Reply(reply, SHAAR_OK, R"({"schemaVersion":1})");
      return SHAAR_OK;
    }
    return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid screencast command");
  }

  shaar_error_code Phase2Command(int command_id, const base::DictValue& args,
                                  ReplyTarget reply, shaar_error* error) {
    if (origin_ == "null" || !SameOriginURL(contents_->GetLastCommittedURL().spec(), origin_))
      return Fail(error, SHAAR_POLICY_BLOCKED, "phase 2 requires a web origin");
    if (pending_phase2_.size() >= kMaxPendingBodies || next_command_id_ == INT_MAX)
      return Fail(error, SHAAR_NOT_READY, "too many pending phase 2 commands");
    if (command_id == SHAAR_DEVTOOLS_PHASE2_PARSED_SCRIPTS)
      return ListParsedScripts(args, reply, error);
    std::set<std::string> script_ids;
    for (const auto& [url, script] : parsed_scripts_)
      script_ids.insert(script.id);
    base::DictValue command;
    if (!BuildPhase2Command(command_id, args, origin_, cache_ids_, cache_urls_,
                            worker_scopes_, resource_urls_, frame_id_,
                            script_ids, &command))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid phase 2 command");
    const int id = next_command_id_++;
    command.Set("id", id);
    std::string json;
    if (!base::JSONWriter::Write(base::Value(std::move(command)), &json))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid phase 2 request");
    pending_phase2_.emplace(id, PendingPhase2{reply, command_id, args.Clone()});
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE, base::BindOnce(&PanelClient::Phase2TimedOut,
                                  weak_factory_.GetWeakPtr(), id),
        base::Seconds(15));
    host_->DispatchProtocolMessage(this, base::as_byte_span(json));
    return SHAAR_OK;
  }

  shaar_error_code ListParsedScripts(const base::DictValue& args,
                                     ReplyTarget reply, shaar_error* error) {
    if (!HasKeys(args, {"skipCount", "pageSize"}) || !BoundedPage(args))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid parsed script page");
    base::ListValue items;
    const size_t skip = static_cast<size_t>(*args.FindInt("skipCount"));
    const size_t count = static_cast<size_t>(*args.FindInt("pageSize"));
    auto script = parsed_scripts_.begin();
    std::advance(script, std::min(skip, parsed_scripts_.size()));
    const bool truncated = scripts_truncated_;
    for (; script != parsed_scripts_.end() && items.size() < count; ++script) {
      base::DictValue item;
      item.Set("url", script->first);
      item.Set("scriptID", script->second.id);
      if (!script->second.source_map_url.empty())
        item.Set("sourceMapURL", script->second.source_map_url);
      items.Append(std::move(item));
    }
    base::DictValue output;
    output.Set("schemaVersion", 1);
    output.Set("commandID", SHAAR_DEVTOOLS_PHASE2_PARSED_SCRIPTS);
    output.Set("items", std::move(items));
    output.Set("hasMore", script != parsed_scripts_.end());
    output.Set("truncated", truncated);
    std::string json;
    if (!base::JSONWriter::Write(base::Value(std::move(output)), &json) ||
        json.size() > 512 * 1024)
      return Fail(error, SHAAR_CHROMIUM_ERROR, "parsed script page too large");
    Reply(reply, SHAAR_OK, std::move(json));
    return SHAAR_OK;
  }

  void DispatchProtocolMessage(content::DevToolsAgentHost*,
                               base::span<const uint8_t> message) override {
    if (closing_)
      return;
    if (message.size() > kMaxInputBytes) {
      if (!rules_.empty()) {
        Close();
        return;
      }
      Drop();
      return;
    }
    const std::string_view input(reinterpret_cast<const char*>(message.data()),
                                 message.size());
    auto parsed = base::JSONReader::Read(input, base::JSON_PARSE_RFC);
    if (!parsed || !parsed->is_dict()) {
      if (!rules_.empty())
        Close();
      return;
    }
    const auto& root = parsed->GetDict();
    if (auto id = root.FindInt("id")) {
      if (pending_rules_ && pending_rules_->command_id == *id) {
        ReplyTarget target = pending_rules_->reply;
        const bool failed = root.FindDict("error") != nullptr;
        if (failed)
          rules_ = std::move(pending_rules_->previous);
        pending_rules_.reset();
        Reply(target, failed ? SHAAR_CHROMIUM_ERROR : SHAAR_OK,
              failed ? std::string() : R"({"schemaVersion":1})",
              failed ? "Fetch configuration failed" : std::string());
        return;
      }
      auto phase2 = pending_phase2_.find(*id);
      if (phase2 != pending_phase2_.end()) {
        PendingPhase2 pending = std::move(phase2->second);
        pending_phase2_.erase(phase2);
        const auto* result = root.FindDict("result");
        std::string output;
        if (!result || root.FindDict("error") ||
            !ProjectPhase2Result(pending.command_id, *result, pending.args,
                                 origin_, &cache_ids_, &cache_urls_, &resource_urls_,
                                 &frame_id_, &output)) {
          Reply(pending.reply, SHAAR_CHROMIUM_ERROR, {},
                "phase 2 result unavailable or too large");
        } else {
          Reply(pending.reply, SHAAR_OK, std::move(output));
        }
        return;
      }
      if (*id == mask_setup_id_) {
        mask_setup_id_ = 0;
        if (!BooleanResult(root)) {
          FailStart();
          return;
        }
        mask_ready_ = true;
        base::DictValue params;
        params.Set("format", "jpeg");
        params.Set("quality", 40);
        params.Set("maxWidth", 1280);
        params.Set("maxHeight", 720);
        params.Set("everyNthFrame", 1);
        params.Set("maxFramesInFlight", 1);
        const int command_id = next_command_id_;
        start_command_id_ = command_id;
        if (SendCommand("Page.startScreencast", std::move(params)) != command_id) {
          start_command_id_ = 0;
          FailStart();
        }
        return;
      }
      if (*id == start_command_id_) {
        start_command_id_ = 0;
        if (root.FindDict("error")) {
          FailStart();
        } else if (pending_start_) {
          Reply(*pending_start_, SHAAR_OK, R"({"schemaVersion":1})");
          pending_start_.reset();
        }
        return;
      }
      if (*id == frame_mask_id_) {
        frame_mask_id_ = 0;
        ConfirmFrame(BooleanResult(root));
        return;
      }
      auto found = pending_bodies_.find(*id);
      if (found == pending_bodies_.end())
        return;
      const ReplyTarget target = found->second;
      pending_bodies_.erase(found);
      const auto* result = root.FindDict("result");
      const auto* body = result ? result->FindString("body") : nullptr;
      if (!body || body->size() > kMaxBodyBytes || root.FindDict("error")) {
        Reply(target, SHAAR_CHROMIUM_ERROR, {}, "response body unavailable or too large");
        return;
      }
      base::DictValue output;
      output.Set("schemaVersion", 1);
      output.Set("body", *body);
      output.Set("base64Encoded", result->FindBool("base64Encoded").value_or(false));
      std::string json;
      base::JSONWriter::Write(base::Value(std::move(output)), &json);
      Reply(target, SHAAR_OK, std::move(json));
      return;
    }
    const auto* method = root.FindString("method");
    const auto* params = root.FindDict("params");
    if (!method || !params)
      return;
    if (*method == "Debugger.scriptParsed") {
      const auto* url = params->FindString("url");
      const auto* id = params->FindString("scriptId");
      if (url && id && url->size() <= kMaxFieldBytes &&
          !id->empty() && id->size() <= 128 && SameOriginURL(*url, origin_)) {
        if (parsed_scripts_.contains(*url) ||
            parsed_scripts_.size() < kMaxParsedScripts) {
          const auto* map_url = params->FindString("sourceMapURL");
          parsed_scripts_[*url] =
              ParsedScript{*id, map_url && map_url->size() <= kMaxFieldBytes
                                     ? *map_url : std::string()};
        } else {
          scripts_truncated_ = true;
        }
      }
    }
    if (*method == "Fetch.requestPaused") {
      HandlePaused(*params);
      return;
    }
    if (*method == "Page.screencastFrame") {
      HandleFrame(*params);
      return;
    }
    // DOM node IDs belong to the Inspector command session.
    if (method->rfind("DOM.", 0) == 0)
      return;
    if (message.size() > kMaxEventInputBytes &&
        *method != "Debugger.scriptParsed") {
      Drop();
      return;
    }
    Projection projection{};
    if (!Project(*method, *params, &projection) &&
        !ProjectPhase2Event(*method, *params, origin_, &projection,
                            &worker_scopes_))
      return;
    const auto event_id = projection.id;
    const bool enqueued = Enqueue(std::move(projection));
    if (!enqueued)
      return;
    if (event_id == SHAAR_DEVTOOLS_PANEL_REQUEST_WILL_BE_SENT) {
      const auto* type = params->FindString("type");
      if (type && *type == "Document") {
        const auto* request = params->FindDict("request");
        const auto* url = request ? request->FindString("url") : nullptr;
        const auto* request_id = params->FindString("requestId");
        if (url && request_id && !request_id->empty() && request_id->size() <= 128)
          document_request_ids_[*url] = *request_id;
      }
      const auto* request_id = params->FindString("requestId");
      if (request_id && request_id->size() <= 128 &&
          known_requests_.insert(*request_id).second) {
        request_order_.push_back(*request_id);
        if (request_order_.size() > kMaxRequestIDs) {
          known_requests_.erase(request_order_.front());
          request_order_.pop_front();
        }
      }
    }
    const auto* type = params->FindString("type");
    if (event_id == SHAAR_DEVTOOLS_PANEL_RESPONSE_RECEIVED &&
        type && *type == "Document") {
      const auto* response = params->FindDict("response");
      const auto* url = response ? response->FindString("url") : nullptr;
      const auto* request_id = params->FindString("requestId");
      if (url && request_id && !request_id->empty() && request_id->size() <= 128) {
        document_response_ids_[*url] = *request_id;
        const auto found = document_methods_.find(*url);
        if (found != document_methods_.end())
          Enqueue(CommittedDocumentRequest(*request_id, *url, found->second));
      }
    }
  }

  void AgentHostClosed(content::DevToolsAgentHost*) override {
    attached_ = false;
    Close();
  }
  void WebContentsDestroyed() override { Close(); }
  void DidStartNavigation(content::NavigationHandle* navigation) override {
    if (!navigation->IsInPrimaryMainFrame() || navigation->IsSameDocument())
      return;
    parsed_scripts_.clear();
    scripts_truncated_ = false;
    document_request_ids_.clear();
    document_response_ids_.clear();
    document_methods_.clear();
    document_methods_[navigation->GetURL().spec()] =
        CommittedNavigationMethod(navigation);
  }
  void DidRedirectNavigation(content::NavigationHandle* navigation) override {
    if (!navigation->IsInPrimaryMainFrame() || navigation->IsSameDocument())
      return;
    document_methods_[navigation->GetURL().spec()] =
        CommittedNavigationMethod(navigation);
  }
  void DidFinishNavigation(content::NavigationHandle* navigation) override {
    if (!navigation->HasCommitted() || !navigation->IsInPrimaryMainFrame() ||
        navigation->IsSameDocument())
      return;
    if (!StillOwnsTarget()) {
      Close();
      return;
    }
    const std::string url = navigation->GetURL().spec();
    const net::HttpResponseHeaders* headers = navigation->GetResponseHeaders();
    if (navigation->GetURL().SchemeIsHTTPOrHTTPS() &&
        !navigation->IsErrorPage()) {
      const auto sent = document_request_ids_.find(url);
      const auto received = document_response_ids_.find(url);
      std::string request_id =
          "navigation-" + std::to_string(navigation->GetNavigationId());
      if (sent != document_request_ids_.end())
        request_id = sent->second;
      if (received != document_response_ids_.end())
        request_id = received->second;
      Enqueue(CommittedDocumentRequest(
          request_id, url, CommittedNavigationMethod(navigation)));
      if (headers && received == document_response_ids_.end())
        Enqueue(CommittedDocumentResponse(request_id, url,
                                          headers->response_code()));
    }
    // The lease belongs to the tab. A document load changes its origin and
    // invalidates resource IDs, but the DevTools session keeps receiving the
    // new document's early console and network events.
    origin_ = url::Origin::Create(contents_->GetLastCommittedURL()).Serialize();
    known_requests_.clear();
    request_order_.clear();
    cache_ids_.clear();
    cache_urls_.clear();
    worker_scopes_.clear();
    resource_urls_.clear();
    frame_id_.clear();
  }

 private:
  void MaskStartTimedOut(int command_id) {
    if (mask_setup_id_ == command_id)
      FailStart();
  }

  struct PendingFrame {
    std::string jpeg_base64;
    int session_id;
  };

  static bool BooleanResult(const base::DictValue& root) {
    if (root.FindDict("error"))
      return false;
    const auto* result = root.FindDict("result");
    const auto* value = result ? result->FindDict("result") : nullptr;
    return value && value->FindBool("value") == true;
  }

  int SendCommand(std::string_view method, base::DictValue params) {
    if (next_command_id_ == INT_MAX)
      return 0;
    const int id = next_command_id_++;
    base::DictValue command;
    command.Set("id", id);
    command.Set("method", std::string(method));
    command.Set("params", std::move(params));
    std::string json;
    if (!base::JSONWriter::Write(base::Value(std::move(command)), &json))
      return 0;
    host_->DispatchProtocolMessage(this, base::as_byte_span(json));
    return id;
  }

  void SendAck(int session_id) {
    base::DictValue params;
    params.Set("sessionId", session_id);
    SendCommand("Page.screencastFrameAck", std::move(params));
  }

  void StopScreencast() {
    if (!recording_)
      return;
    recording_ = false;
    mask_ready_ = false;
    pending_frame_.reset();
    mask_setup_id_ = 0;
    start_command_id_ = 0;
    frame_mask_id_ = 0;
    awaiting_ack_ = 0;
    if (pending_start_) {
      Reply(*pending_start_, SHAAR_CANCELLED, {}, "screencast stopped");
      pending_start_.reset();
    }
    SendCommand("Page.stopScreencast", base::DictValue());
    base::DictValue params;
    params.Set("expression",
               "document.getElementById('shaar-repro-mask')?.remove()");
    SendCommand("Runtime.evaluate", std::move(params));
    capture_lease_.RunAndReset();
  }

  void FailStart() {
    auto pending = std::move(pending_start_);
    pending_start_.reset();
    StopScreencast();
    if (pending)
      Reply(*pending, SHAAR_NOT_READY, {}, "screencast mask unavailable");
  }

  void HandleFrame(const base::DictValue& params) {
    const auto session = params.FindInt("sessionId");
    if (!session || *session <= 0)
      return;
    if (!recording_ || !mask_ready_ || pending_start_ || pending_frame_ ||
        awaiting_ack_ || frame_mask_id_ ||
        (!last_frame_time_.is_null() &&
         base::TimeTicks::Now() - last_frame_time_ < base::Milliseconds(200))) {
      SendAck(*session);
      return;
    }
    const auto* data = params.FindString("data");
    if (!data || data->empty() || data->size() > kMaxFrameBase64Bytes) {
      SendAck(*session);
      return;
    }
    pending_frame_ = std::make_unique<PendingFrame>(PendingFrame{*data, *session});
    base::DictValue check;
    check.Set("expression", MaskExpression(false));
    check.Set("returnByValue", true);
    const int command_id = next_command_id_;
    frame_mask_id_ = command_id;
    if (SendCommand("Runtime.evaluate", std::move(check)) != command_id) {
      frame_mask_id_ = 0;
      SendAck(*session);
      pending_frame_.reset();
      StopScreencast();
    } else {
      base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
          FROM_HERE, base::BindOnce(&PanelClient::FrameMaskTimedOut,
                                    weak_factory_.GetWeakPtr(), command_id),
          base::Seconds(1));
    }
  }

  void FrameMaskTimedOut(int command_id) {
    if (frame_mask_id_ != command_id)
      return;
    frame_mask_id_ = 0;
    ConfirmFrame(false);
  }

  void ConfirmFrame(bool mask_confirmed) {
    if (!pending_frame_)
      return;
    PendingFrame frame = std::move(*pending_frame_);
    pending_frame_.reset();
    if (!recording_ || !mask_confirmed) {
      SendAck(frame.session_id);
      StopScreencast();
      return;
    }
    Projection projection{};
    projection.id = SHAAR_DEVTOOLS_PANEL_SCREENCAST_FRAME;
    projection.data.Set("jpegBase64", std::move(frame.jpeg_base64));
    projection.data.Set("sessionID", frame.session_id);
    projection.data.Set("masked", true);
    projection.data.Set("truncated", false);
    if (Enqueue(std::move(projection))) {
      awaiting_ack_ = frame.session_id;
      last_frame_time_ = base::TimeTicks::Now();
    } else {
      SendAck(frame.session_id);
    }
  }

  struct PendingRules {
    ReplyTarget reply;
    int command_id;
    std::vector<NetworkRule> previous;
  };

  void SendPaused(const std::string& request_id, std::string_view method,
                  base::DictValue params) {
    params.Set("requestId", request_id);
    if (!SendCommand(method, std::move(params))) {
      Close();
      return;
    }
    paused_.erase(request_id);
  }

  void ContinuePaused(const std::string& request_id) {
    auto found = paused_.find(request_id);
    if (found == paused_.end())
      return;
    SendPaused(request_id, found->second ? "Fetch.continueResponse"
                                           : "Fetch.continueRequest",
               base::DictValue());
  }

  void ResumePausedRequests() {
    auto pending = std::move(paused_);
    paused_.clear();
    for (const auto& [request_id, response_stage] : pending) {
      base::DictValue params;
      params.Set("requestId", request_id);
      SendCommand(response_stage ? "Fetch.continueResponse"
                                 : "Fetch.continueRequest", std::move(params));
    }
  }

  void HandlePaused(const base::DictValue& params) {
    const auto* request_id = params.FindString("requestId");
    const auto* request = params.FindDict("request");
    if (!request_id || request_id->empty() || request_id->size() > 256 || !request) {
      Close();
      return;
    }
    const bool response_stage = params.FindInt("responseStatusCode").has_value() ||
                                params.FindString("responseErrorReason");
    paused_[*request_id] = response_stage;
    const auto* url = request->FindString("url");
    const auto* method = request->FindString("method");
    if (!url || !method || !ValidRuleURL(*url)) {
      ContinuePaused(*request_id);
      return;
    }
    for (const auto& rule : rules_) {
      if (rule.url != *url || rule.method != *method ||
          (rule.kind == "responseHeaders") != response_stage)
        continue;
      base::DictValue action;
      if (rule.kind == "delay") {
        base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
            FROM_HERE, base::BindOnce(&PanelClient::ContinuePaused,
                                      weak_factory_.GetWeakPtr(), *request_id),
            base::Milliseconds(rule.delay_ms));
        return;
      }
      if (rule.kind == "mock") {
        action.Set("responseCode", rule.status);
        action.Set("body", rule.body_base64);
        action.Set("responseHeaders", rule.headers.Clone());
        SendPaused(*request_id, "Fetch.fulfillRequest", std::move(action));
        return;
      }
      if (rule.kind == "redirect") {
        action.Set("url", rule.redirect_url);
        SendPaused(*request_id, "Fetch.continueRequest", std::move(action));
        return;
      }
      if (rule.kind == "requestHeaders") {
        const auto* original = request->FindDict("headers");
        action.Set("headers", MergeHeaders(original ? RequestHeaders(*original)
                                                    : base::ListValue(), rule.headers));
        SendPaused(*request_id, "Fetch.continueRequest", std::move(action));
        return;
      }
      const auto* original = params.FindList("responseHeaders");
      const auto status = params.FindInt("responseStatusCode");
      if (!status || !original) {
        ContinuePaused(*request_id);
        return;
      }
      action.Set("responseCode", *status);
      action.Set("responseHeaders", MergeHeaders(*original, rule.headers));
      SendPaused(*request_id, "Fetch.continueResponse", std::move(action));
      return;
    }
    ContinuePaused(*request_id);
  }

  void RulesTimedOut(int command_id) {
    if (!pending_rules_ || pending_rules_->command_id != command_id)
      return;
    ReplyTarget target = pending_rules_->reply;
    pending_rules_.reset();
    rules_.clear();
    ResumePausedRequests();
    SendCommand("Fetch.disable", base::DictValue());
    Reply(target, SHAAR_NOT_READY, {}, "Fetch configuration timed out");
  }

  struct PendingPhase2 {
    ReplyTarget reply;
    int command_id;
    base::DictValue args;
  };

  void Phase2TimedOut(int command_id) {
    auto found = pending_phase2_.find(command_id);
    if (found == pending_phase2_.end())
      return;
    ReplyTarget target = found->second.reply;
    pending_phase2_.erase(found);
    Reply(target, SHAAR_NOT_READY, {}, "phase 2 command timed out");
  }

  void BodyTimedOut(int command_id) {
    auto found = pending_bodies_.find(command_id);
    if (found == pending_bodies_.end())
      return;
    const ReplyTarget target = found->second;
    pending_bodies_.erase(found);
    Reply(target, SHAAR_NOT_READY, {}, "response body timed out");
  }

  bool StillOwnsTarget() const {
    const auto& context = shaar::EngineContext();
    DevToolsTargetIdentity current;
    return context.devtools_runtime && context.browser_tabs &&
        context.browser_tabs->FindWebContents(engine_, window_, tab_) == contents_ &&
        context.devtools_runtime->ResolveTarget(engine_, scope_, window_, tab_,
                                                contents_, &current) &&
        Matches(engine_, current);
  }

  void Drop() {
    if (dropped_ != INT_MAX)
      ++dropped_;
  }

  bool Enqueue(Projection projection) {
    std::string payload;
    if (!EncodeProjectedEvent(std::move(projection), lease_id_, &payload) ||
        queue_.size() == kMaxQueuedEvents ||
        queued_bytes_ + payload.size() > kMaxQueuedBytes) {
      Drop();
      return false;
    }
    queued_bytes_ += payload.size();
    queue_.push_back(std::move(payload));
    ScheduleFlush();
    return true;
  }

  void ScheduleFlush() {
    if (!ready_ || flush_posted_ || queue_.empty())
      return;
    flush_posted_ = true;
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&PanelClient::Flush,
                                  weak_factory_.GetWeakPtr()));
  }

  void Emit(const std::string& payload) {
    const shaar_bytes profile{identity_.profile_id.data(), identity_.profile_id.size()};
    const shaar_bytes session{identity_.session_id.data(), identity_.session_id.size()};
    const shaar_bytes window{identity_.window_id.data(), identity_.window_id.size()};
    const shaar_bytes tab{identity_.tab_id.data(), identity_.tab_id.size()};
    const shaar_bytes body{payload.data(), payload.size()};
    shaar::EmitEvent(engine_, SHAAR_EVENT_DEVTOOLS, profile, session, window,
                     tab, body);
  }

  void Flush() {
    flush_posted_ = false;
    if (!StillOwnsTarget()) {
      Close();
      return;
    }
    while (!queue_.empty()) {
      std::string payload = std::move(queue_.front());
      queue_.pop_front();
      queued_bytes_ -= payload.size();
      auto weak = weak_factory_.GetWeakPtr();
      Emit(payload);
      if (!weak)
        return;
    }
    if (dropped_) {
      Projection summary{};
      summary.id = SHAAR_DEVTOOLS_PANEL_EVENTS_DROPPED;
      summary.data.Set("count", static_cast<int>(dropped_));
      dropped_ = 0;
      Enqueue(std::move(summary));
    }
  }

  shaar_engine* engine_;
  shaar_scope scope_;
  shaar_window* window_;
  shaar_tab* tab_;
  content::WebContents* contents_;
  DevToolsTargetIdentity identity_;
  scoped_refptr<content::DevToolsAgentHost> host_;
  int lease_id_;
  std::string origin_;
  int next_command_id_ = 1000000;
  bool attached_ = false;
  bool closing_ = false;
  bool ready_ = false;
  bool flush_posted_ = false;
  uint32_t dropped_ = 0;
  size_t queued_bytes_ = 0;
  std::deque<std::string> queue_;
  std::set<std::string> known_requests_;
  std::deque<std::string> request_order_;
  std::map<std::string, std::string> document_request_ids_;
  std::map<std::string, std::string> document_response_ids_;
  std::map<std::string, std::string> document_methods_;
  std::map<int, ReplyTarget> pending_bodies_;
  std::map<int, PendingPhase2> pending_phase2_;
  std::optional<PendingRules> pending_rules_;
  std::vector<NetworkRule> rules_;
  std::map<std::string, bool> paused_;
  std::set<std::string> cache_ids_;
  std::map<std::string, std::set<std::string>> cache_urls_;
  std::set<std::string> worker_scopes_;
  std::set<std::string> resource_urls_;
  std::string frame_id_;
  std::map<std::string, ParsedScript> parsed_scripts_;
  bool scripts_truncated_ = false;
  std::unique_ptr<ReplyTarget> pending_start_;
  std::unique_ptr<PendingFrame> pending_frame_;
  int mask_setup_id_ = 0;
  int start_command_id_ = 0;
  int frame_mask_id_ = 0;
  int awaiting_ack_ = 0;
  bool recording_ = false;
  base::ScopedClosureRunner capture_lease_;
  bool mask_ready_ = false;
  base::TimeTicks last_frame_time_;
  base::WeakPtrFactory<PanelClient> weak_factory_{this};
};

}  // namespace

bool HasDOMPanelLeaseForHost(content::DevToolsAgentHost* host) {
  if (!host)
    return false;
  auto found = Leases().find(host->GetWebContents());
  return found != Leases().end() && found->second->host() == host;
}

bool RouteProtocolPanelEvent(content::DevToolsAgentHost* host,
                             std::string_view method,
                             const base::DictValue& params,
                             size_t message_size) {
  if (!host || message_size > kMaxEventInputBytes ||
      (!method.starts_with("DOM.") && method != "Fetch.requestPaused"))
    return false;
  auto found = Leases().find(host->GetWebContents());
  return found != Leases().end() && found->second->host() == host &&
         found->second->ReceiveProtocolEvent(method, params);
}

bool BuildNetworkRulesCommandForTesting(std::string_view input,
                                        std::string* output) {
  if (!output || input.size() > kMaxRuleInputBytes)
    return false;
  auto parsed = base::JSONReader::Read(input, base::JSON_PARSE_RFC);
  if (!parsed || !parsed->is_list())
    return false;
  std::vector<NetworkRule> rules;
  if (!ParseNetworkRules(parsed->GetList(), &rules))
    return false;
  base::DictValue command;
  command.Set("method", rules.empty() ? "Fetch.disable" : "Fetch.enable");
  command.Set("params", rules.empty() ? base::DictValue()
                                       : FetchEnableParams(rules));
  return base::JSONWriter::Write(base::Value(std::move(command)), output);
}

bool ProjectPanelEventForTesting(std::string_view message, int lease_id,
                                 std::string* output) {
  if (!output || lease_id <= 0 || message.size() > kMaxEventInputBytes)
    return false;
  auto parsed = base::JSONReader::Read(message, base::JSON_PARSE_RFC);
  if (!parsed || !parsed->is_dict())
    return false;
  const auto* method = parsed->GetDict().FindString("method");
  const auto* params = parsed->GetDict().FindDict("params");
  Projection projection{};
  return method && params && Project(*method, *params, &projection) &&
         EncodeProjectedEvent(std::move(projection), lease_id, output);
}

bool ProjectCommittedDocumentForTesting(std::string_view request_id,
                                        const std::string& url,
                                        const std::string& method,
                                        int status, int lease_id,
                                        std::string* request,
                                        std::string* response) {
  if (!request || !response || request_id.empty() || request_id.size() > 128 ||
      lease_id <= 0)
    return false;
  return EncodeProjectedEvent(CommittedDocumentRequest(request_id, url, method),
                              lease_id, request) &&
         EncodeProjectedEvent(CommittedDocumentResponse(request_id, url, status),
                              lease_id, response);
}

bool BuildPhase2CommandForTesting(int command_id, std::string_view params,
                                  std::string_view origin, std::string* output) {
  if (!output || params.size() > 20 * 1024)
    return false;
  auto parsed = base::JSONReader::Read(params, base::JSON_PARSE_RFC);
  if (!parsed || !parsed->is_dict())
    return false;
  base::DictValue command;
  if (!BuildPhase2Command(command_id, parsed->GetDict(), std::string(origin),
                          {}, {}, {}, {}, {}, {}, &command))
    return false;
  return base::JSONWriter::Write(base::Value(std::move(command)), output);
}

bool ProjectPhase2EventForTesting(std::string_view message,
                                  std::string_view origin, int lease_id,
                                  std::string* output) {
  if (!output || lease_id <= 0 || message.size() > kMaxEventInputBytes)
    return false;
  auto parsed = base::JSONReader::Read(message, base::JSON_PARSE_RFC);
  if (!parsed || !parsed->is_dict())
    return false;
  const auto* method = parsed->GetDict().FindString("method");
  const auto* params = parsed->GetDict().FindDict("params");
  std::set<std::string> scopes;
  Projection projection{};
  return method && params &&
         ProjectPhase2Event(*method, *params, std::string(origin),
                             &projection, &scopes) &&
         EncodeProjectedEvent(std::move(projection), lease_id, output);
}

void ClosePanelLeaseForTab(content::WebContents* contents) {
  auto found = Leases().find(contents);
  if (found != Leases().end())
    found->second->Close();
}

void ClosePanelLeasesForEngine(shaar_engine* engine) {
  std::vector<content::WebContents*> keys;
  for (const auto& [contents, lease] : Leases()) {
    if (lease->engine() == engine)
      keys.push_back(contents);
  }
  for (content::WebContents* contents : keys) {
    auto found = Leases().find(contents);
    if (found != Leases().end() && found->second->engine() == engine)
      found->second->Close();
  }
}

shaar_error_code HandlePanelOperation(
    ShaarEngineContext* context, shaar_engine* engine, shaar_scope scope,
    shaar_window* window, shaar_tab* tab, content::WebContents* contents,
    const DevToolsTargetIdentity& identity, shaar_operation operation,
    shaar_bytes args_json, shaar_request_id request_id, shaar_reply_fn reply,
    void* reply_context, shaar_error* error) {
  if (!context || !context->devtools_runtime || !engine || !contents || !reply ||
      !args_json.data || args_json.size == 0 ||
      args_json.size > (operation == SHAAR_OP_DEVTOOLS_PANEL_NETWORK_RULES
                            ? kMaxRuleInputBytes : 20 * 1024))
    return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid panel request");
  auto parsed = base::JSONReader::Read(
      std::string_view(args_json.data, args_json.size), base::JSON_PARSE_RFC);
  if (!parsed || !parsed->is_dict() ||
      parsed->GetDict().FindInt("schemaVersion") != 1)
    return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid panel schema");
  const auto& args = parsed->GetDict();
  ReplyTarget target{request_id, reply, reply_context};
  auto found = Leases().find(contents);
  PanelClient* lease = found == Leases().end() ? nullptr : found->second;
  if (operation == SHAAR_OP_DEVTOOLS_PANEL_OPEN) {
    if (!HasKeys(args, {"schemaVersion"}))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid panel open schema");
    if (lease && !lease->Matches(engine, identity))
      return Fail(error, SHAAR_CONFLICT, "panel target already leased");
    if (!lease) {
      if (NextLeaseID() == INT_MAX)
        return Fail(error, SHAAR_NOT_READY, "panel lease IDs exhausted");
      auto host = ProtocolAgentHostFor(contents);
      if (!host)
        return Fail(error, SHAAR_NOT_READY, "panel protocol target unavailable");
      const int id = NextLeaseID()++;
      auto owned = std::make_unique<PanelClient>(engine, scope, window, tab,
                                                   contents, identity, host, id);
      if (!owned->Attach())
        return Fail(error, SHAAR_NOT_READY, "panel protocol attach denied");
      lease = owned.release();
      Leases()[contents] = lease;
    }
    Reply(target, SHAAR_OK, "{\"schemaVersion\":1,\"leaseID\":" +
                                std::to_string(lease->lease_id()) + "}");
    lease->Activate();
    return SHAAR_OK;
  }
  const auto lease_id = args.FindInt("leaseID");
  if (!lease_id || *lease_id <= 0)
    return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid panel lease ID");
  if (operation == SHAAR_OP_DEVTOOLS_PANEL_CLOSE) {
    if (!HasKeys(args, {"schemaVersion", "leaseID"}))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid panel close schema");
    if (lease && (!lease->Matches(engine, identity) ||
                  lease->lease_id() != *lease_id))
      return Fail(error, SHAAR_NOT_FOUND, "panel lease not found");
    if (lease)
      lease->Close();
    Reply(target, SHAAR_OK, "{\"schemaVersion\":1}");
    return SHAAR_OK;
  }
  if (operation == SHAAR_OP_DEVTOOLS_PANEL_GET_RESPONSE_BODY) {
    if (!HasKeys(args, {"schemaVersion", "leaseID", "requestID"}))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid response body schema");
    const auto* id = args.FindString("requestID");
    if (!id || id->empty() || id->size() > 128)
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid response request ID");
    if (!lease || !lease->Matches(engine, identity) ||
        lease->lease_id() != *lease_id)
      return Fail(error, SHAAR_NOT_FOUND, "panel lease not found");
    return lease->GetBody(*id, target, error);
  }
  if (operation == SHAAR_OP_DEVTOOLS_PANEL_SCREENCAST) {
    const auto command = args.FindInt("commandID");
    if (!command || *command < SHAAR_DEVTOOLS_SCREENCAST_START ||
        *command > SHAAR_DEVTOOLS_SCREENCAST_ACK)
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid screencast command ID");
    const auto session = args.FindInt("sessionID");
    if ((*command == SHAAR_DEVTOOLS_SCREENCAST_ACK &&
         (!session || *session <= 0 ||
          !HasKeys(args, {"schemaVersion", "leaseID", "commandID", "sessionID"}))) ||
        (*command != SHAAR_DEVTOOLS_SCREENCAST_ACK &&
         !HasKeys(args, {"schemaVersion", "leaseID", "commandID"})))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid screencast schema");
    if (!lease || !lease->Matches(engine, identity) ||
        lease->lease_id() != *lease_id)
      return Fail(error, SHAAR_NOT_FOUND, "panel lease not found");
    return lease->ControlScreencast(*command, session.value_or(0), target, error);
  }
  if (operation == SHAAR_OP_DEVTOOLS_PANEL_PHASE2_COMMAND) {
    if (!HasKeys(args, {"schemaVersion", "leaseID", "commandID", "params"}))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid phase 2 schema");
    auto command_id = args.FindInt("commandID");
    const auto* params = args.FindDict("params");
    if (!command_id || !params)
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid phase 2 parameters");
    if (!lease || !lease->Matches(engine, identity) ||
        lease->lease_id() != *lease_id)
      return Fail(error, SHAAR_NOT_FOUND, "panel lease not found");
    return lease->Phase2Command(*command_id, *params, target, error);
  }
  if (operation == SHAAR_OP_DEVTOOLS_PANEL_NETWORK_RULES) {
    if (!HasKeys(args, {"schemaVersion", "leaseID", "rules"}))
      return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid network rules schema");
    const auto* rules = args.FindList("rules");
    if (!rules || !lease || !lease->Matches(engine, identity) ||
        lease->lease_id() != *lease_id)
      return Fail(error, SHAAR_NOT_FOUND, "panel lease not found");
    return lease->InstallRules(*rules, target, error);
  }
  return Fail(error, SHAAR_INVALID_ARGUMENT, "unknown panel operation");
}

}  // namespace shaar::devtools
