// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#pragma once

#include <atomic>
#include <mutex>
#include <unordered_map>
#include <vector>

namespace ARCShaarRepliesInternal {
using ShaarReplyHandler = void (^)(const shaar_result *);

class ShaarReplyRegistry {
 public:
  uintptr_t Insert(ShaarReplyHandler handler) {
    const uintptr_t token = next_.fetch_add(1, std::memory_order_relaxed);
    std::lock_guard<std::mutex> lock(mutex_);
    handlers_.emplace(token, [handler copy]);
    return token;
  }

  ShaarReplyHandler Take(uintptr_t token) {
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = handlers_.find(token);
    if (it == handlers_.end()) return nil;
    ShaarReplyHandler handler = it->second;
    handlers_.erase(it);
    return handler;
  }

  void Drain() {
    std::vector<ShaarReplyHandler> pending;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      for (auto &entry : handlers_) pending.push_back(entry.second);
      handlers_.clear();
    }
    for (ShaarReplyHandler handler : pending) {
      if (NSThread.isMainThread) handler(nullptr);
      else dispatch_async(dispatch_get_main_queue(), ^{ handler(nullptr); });
    }
  }

 private:
  std::atomic<uintptr_t> next_{1};
  std::mutex mutex_;
  std::unordered_map<uintptr_t, ShaarReplyHandler> handlers_;
};

// Whether a reply is large enough to read its error and payload.
inline bool ShaarResultReadable(const shaar_result *result) {
  return result && result->size >= sizeof(*result) && result->error.size >= sizeof(result->error);
}

// The engine's code for a reply: its own code for a readable result, SHAAR_CHROMIUM_ERROR
// when the result is missing or too small to read.
inline shaar_error_code ShaarResultCode(const shaar_result *result) {
  return ShaarResultReadable(result) ? result->error.code : SHAAR_CHROMIUM_ERROR;
}

// The reply payload as a JSON object, or nil when it is empty, malformed or not an object. A
// caller reports nil as a failure; the ABI never treats an unreadable reply as success.
inline NSDictionary *ShaarPayloadObject(const shaar_result *result) {
  if (!result || result->size < sizeof(*result)) return nil;
  NSData *data = [NSData dataWithBytes:result->payload_json.data ?: "" length:result->payload_json.size];
  id value = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
  return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

inline ShaarReplyRegistry &ShaarReplies() {
  // Never destroyed: the process can end while a runtime still goes away on the main thread.
  static ShaarReplyRegistry &registry = *new ShaarReplyRegistry;
  return registry;
}

inline void ShaarReplyCallback(void *context, const shaar_result *result) {
  uintptr_t token = reinterpret_cast<uintptr_t>(context);
  ShaarReplyHandler handler = ShaarReplies().Take(token);
  if (!handler) return;
  if (NSThread.isMainThread) { handler(result); return; }
  if (!result) { dispatch_async(dispatch_get_main_queue(), ^{ handler(nullptr); }); return; }
  __block shaar_result snapshot = {};
  if (result->size >= sizeof(*result)) snapshot = *result;
  NSData *payload = result->size >= sizeof(*result) && result->payload_json.data && result->payload_json.size
      ? [NSData dataWithBytes:result->payload_json.data length:result->payload_json.size] : [NSData data];
  NSData *message = result->size >= sizeof(*result) && result->error.size >= sizeof(result->error) &&
      result->error.message.data && result->error.message.size
      ? [NSData dataWithBytes:result->error.message.data length:result->error.message.size] : [NSData data];
  dispatch_async(dispatch_get_main_queue(), ^{
    snapshot.payload_json = {static_cast<const char *>(payload.bytes), payload.length};
    snapshot.error.message = {static_cast<const char *>(message.bytes), message.length};
    handler(&snapshot);
  });
}
}  // namespace ARCShaarRepliesInternal
