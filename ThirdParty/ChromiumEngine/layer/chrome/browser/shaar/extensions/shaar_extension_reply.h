// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_EXTENSION_REPLY_H_
#define CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_EXTENSION_REPLY_H_

#include <stddef.h>
#include <string.h>

#include <string>
#include <utility>

#include "base/functional/bind.h"
#include "base/location.h"
#include "base/task/single_thread_task_runner.h"
#include "chrome/browser/shaar/public/shaar_engine.h"

namespace shaar::extensions_host {

// Records `code` and a static `message` in the caller's error struct, honoring
// the struct size the caller declared, and returns `code`.
inline shaar_error_code ExtensionFail(shaar_error_code code,
                                      const char* message,
                                      shaar_error* error) {
  if (error) {
    const uint32_t size = error->size;
    if (size >= offsetof(shaar_error, code) + sizeof(error->code))
      error->code = code;
    if (size >=
        offsetof(shaar_error, platform_code) + sizeof(error->platform_code))
      error->platform_code = 0;
    if (size >= offsetof(shaar_error, message) + sizeof(error->message))
      error->message = {message, strlen(message)};
  }
  return code;
}

// Everything needed to complete one accepted request exactly once.
struct ExtensionReply {
  shaar_reply_fn callback = nullptr;
  void* context = nullptr;
  shaar_request_id request_id = 0;
};

// Completes `reply` from a fresh task, never inline with the submit call.
inline void ReplyLater(ExtensionReply reply,
                       shaar_error_code code,
                       std::string payload) {
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE,
      base::BindOnce(
          [](ExtensionReply reply, shaar_error_code code,
             std::string payload) {
            if (!reply.callback)
              return;
            shaar_result result = {};
            result.size = sizeof(result);
            result.request_id = reply.request_id;
            result.error.size = sizeof(result.error);
            result.error.code = code;
            result.payload_json = {payload.data(), payload.size()};
            reply.callback(reply.context, &result);
          },
          reply, code, std::move(payload)));
}

}  // namespace shaar::extensions_host

#endif  // CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_EXTENSION_REPLY_H_
