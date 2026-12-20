// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "ChromiumShaarPrivateSupport.h"
#import "ChromiumShaarReplyRegistry.h"
#import "ChromiumShaarRuntimeInternal.h"

#import <objc/runtime.h>

#include <atomic>
#include <dlfcn.h>
#include <cstring>

namespace {
char kPrivateStateKey;
std::atomic<uint64_t> kPrivateRequestID{1ULL << 62};

}  // namespace

NSMutableDictionary *ARCPrivateShaarState(ARCShaarRuntime *runtime) {
  NSMutableDictionary *state = objc_getAssociatedObject(runtime, &kPrivateStateKey);
  if (state) return state;
  state = [@{@"contexts": [NSMutableDictionary dictionary],
             @"windows": [NSMutableDictionary dictionary],
             @"tabs": [NSMutableDictionary dictionary],
             @"findRequests": [NSMutableDictionary dictionary],
             @"findTokens": [NSMutableDictionary dictionary],
             @"retired": [NSMutableSet set]} mutableCopy];
  objc_setAssociatedObject(runtime, &kPrivateStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  return state;
}

void ARCClearPrivateShaarState(ARCShaarRuntime *runtime) {
  NSDictionary *state = objc_getAssociatedObject(runtime, &kPrivateStateKey);
  for (NSDictionary *window in [state[@"windows"] allValues]) {
    id observer = window[@"resizeObserver"];
    if (observer) [NSNotificationCenter.defaultCenter removeObserver:observer];
    id closeObserver = window[@"closeObserver"];
    if (closeObserver) [NSNotificationCenter.defaultCenter removeObserver:closeObserver];
  }
  objc_setAssociatedObject(runtime, &kPrivateStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

shaar_bytes ARCPrivateShaarBytes(NSString *value) {
  const char *text = value.UTF8String;
  return {text, text ? std::strlen(text) : 0};
}

shaar_error ARCPrivateShaarEmptyError(void) {
  shaar_error error = {};
  error.size = sizeof(error);
  return error;
}

BOOL ARCPrivateShaarSubmit(ARCShaarRuntime *runtime, shaar_scope scope,
                           shaar_window *window, shaar_tab *tab,
                           shaar_operation operation, NSDictionary *payload,
                           void (^completion)(NSDictionary *reply),
                           uint64_t *requestIDOut) {
  auto engine = [runtime privateEngineHandle];
  static auto submit = reinterpret_cast<decltype(&shaar_submit)>(dlsym(RTLD_DEFAULT, "shaar_submit"));
  if (!engine || !submit) return NO;
  NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
  if (!json) return NO;
  // A request without a completion still reports an engine failure (#3849).
  const uintptr_t token = completion
      ? ARCShaarRepliesInternal::ShaarReplies().Insert(^(const shaar_result *result) {
          if (ARCShaarRepliesInternal::ShaarResultCode(result) != SHAAR_OK) {
            completion(@{@"error": @"Shaar private operation failed."}); return;
          }
          NSDictionary *reply = ARCShaarRepliesInternal::ShaarPayloadObject(result);
          completion(reply ?: @{@"error": @"Shaar private operation returned an invalid reply."});
        })
      : [runtime unansweredReplyTokenForOperation:operation];
  shaar_error error = ARCPrivateShaarEmptyError();
  const uint64_t requestID = operation == SHAAR_OP_DEVTOOLS_CALL
      ? [runtime nextPrivateDevToolsRequestID] : kPrivateRequestID.fetch_add(1);
  if (requestIDOut) *requestIDOut = requestID;
  shaar_error_code code = submit(engine, scope, window, tab, operation,
                                 {(const char *)json.bytes, json.length}, requestID,
                                 ARCShaarRepliesInternal::ShaarReplyCallback,
                                 reinterpret_cast<void *>(token), &error);
  if (code == SHAAR_OK) return YES;
  ARCShaarRepliesInternal::ShaarReplies().Take(token);
  if (!completion) [runtime reportUnansweredOperation:operation code:code message:error.message];
  return NO;
}
