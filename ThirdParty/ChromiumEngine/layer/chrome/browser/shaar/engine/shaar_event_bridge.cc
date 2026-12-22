// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/engine/shaar_event_bridge.h"

#include <cstddef>
#include <limits>
#include <pthread.h>
#include <utility>

namespace {

constexpr size_t kMaxPendingEvents = 256;

bool ValidBytes(shaar_bytes bytes) {
  return bytes.size == 0 || bytes.data != nullptr;
}

std::string CopyBytes(shaar_bytes bytes) {
  return bytes.size ? std::string(bytes.data, bytes.size) : std::string();
}

shaar_bytes Slice(const std::string& value) {
  return {value.empty() ? nullptr : value.data(), value.size()};
}

shaar_error_code CallWindowRequest(
    shaar_engine* engine,
    std::string_view profile_id,
    std::string_view request_type,
    const std::optional<shaar::RequestedWindowBounds>& bounds,
    char* buffer,
    size_t capacity,
    size_t* written) {
  const shaar_bytes profile = {profile_id.data(), profile_id.size()};
  const shaar_bytes type = {request_type.data(), request_type.size()};
  if (!engine->on_bounded_window_request) {
    return engine->on_window_request(engine->window_request_context, profile,
                                     type, 1, buffer, capacity, written);
  }
  shaar_window_request request = {};
  request.size = sizeof(request);
  request.profile_id = profile;
  request.request_type = type;
  request.user_gesture = 1;
  if (bounds) {
    request.has_bounds = 1;
    request.has_origin = bounds->has_origin;
    request.x = bounds->x;
    request.y = bounds->y;
    request.width = bounds->width;
    request.height = bounds->height;
  }
  return engine->on_bounded_window_request(
      engine->window_request_context, &request, buffer, capacity, written);
}

}  // namespace

namespace shaar {

bool RequestAppWindow(shaar_engine* engine,
                      std::string_view profile_id,
                      std::string_view request_type,
                      bool user_gesture,
                      const std::optional<RequestedWindowBounds>& bounds,
                      std::string* window_id) {
  if (!engine ||
      (!engine->on_window_request && !engine->on_bounded_window_request) ||
      !window_id ||
      profile_id.empty() || request_type.empty() || !user_gesture ||
      !pthread_main_np())
    return false;
  char requested_id[128] = {};
  size_t requested_size = 0;
  const shaar_error_code result =
      CallWindowRequest(engine, profile_id, request_type, bounds, requested_id,
                        sizeof(requested_id), &requested_size);
  if (result != SHAAR_OK || requested_size == 0 ||
      requested_size > sizeof(requested_id) ||
      std::string_view(requested_id, requested_size).find('\0') !=
          std::string_view::npos)
    return false;
  window_id->assign(requested_id, requested_size);
  return true;
}

shaar_error_code EmitEvent(shaar_engine* engine,
                           shaar_event_kind kind,
                           shaar_bytes profile_id,
                           shaar_bytes session_id,
                           shaar_bytes window_id,
                           shaar_bytes tab_id,
                           shaar_bytes payload_json) {
  return EmitEventWithAfterDelivery(engine, kind, profile_id, session_id,
                                    window_id, tab_id, payload_json, {});
}

shaar_error_code EmitEventWithAfterDelivery(
    shaar_engine* engine,
    shaar_event_kind kind,
    shaar_bytes profile_id,
    shaar_bytes session_id,
    shaar_bytes window_id,
    shaar_bytes tab_id,
    shaar_bytes payload_json,
    std::function<void()> after_delivery) {
  if (!engine || !engine->on_event || !pthread_main_np())
    return SHAAR_NOT_READY;
  if (kind < SHAAR_EVENT_ENGINE || kind > SHAAR_EVENT_ZOOM ||
      (kind != SHAAR_EVENT_ENGINE && profile_id.size == 0) ||
      (kind == SHAAR_EVENT_PRIVATE_SESSION && session_id.size == 0) ||
      !ValidBytes(profile_id) || !ValidBytes(session_id) ||
      !ValidBytes(window_id) || !ValidBytes(tab_id) ||
      !ValidBytes(payload_json))
    return SHAAR_INVALID_ARGUMENT;
  if (engine->next_sequence == std::numeric_limits<uint64_t>::max())
    return SHAAR_CONFLICT;
  if (engine->emitting) {
    if (engine->release_requested ||
        engine->pending_events.size() >= kMaxPendingEvents)
      return SHAAR_CONFLICT;
    engine->pending_events.push_back(shaar_engine::QueuedEvent{
        kind, CopyBytes(profile_id), CopyBytes(session_id),
        CopyBytes(window_id), CopyBytes(tab_id), CopyBytes(payload_json),
        std::move(after_delivery)});
    return SHAAR_OK;
  }

  shaar_event event = {};
  event.size = sizeof(event);
  event.sequence = ++engine->next_sequence;
  event.kind = kind;
  event.profile_id = profile_id;
  event.session_id = session_id;
  event.window_id = window_id;
  event.tab_id = tab_id;
  event.payload_json = payload_json;
  engine->emitting = true;
  engine->on_event(engine->event_context, &event);
  if (after_delivery && !engine->release_requested) {
    auto done = std::move(after_delivery);
    done();
  }

  size_t drained = 0;
  while (!engine->pending_events.empty() && !engine->release_requested &&
         engine->on_event &&
         engine->next_sequence < std::numeric_limits<uint64_t>::max() &&
         drained < kMaxPendingEvents) {
    shaar_engine::QueuedEvent next = std::move(engine->pending_events.front());
    engine->pending_events.pop_front();
    ++drained;

    shaar_event queued = {};
    queued.size = sizeof(queued);
    queued.sequence = ++engine->next_sequence;
    queued.kind = next.kind;
    queued.profile_id = Slice(next.profile_id);
    queued.session_id = Slice(next.session_id);
    queued.window_id = Slice(next.window_id);
    queued.tab_id = Slice(next.tab_id);
    queued.payload_json = Slice(next.payload_json);
    engine->on_event(engine->event_context, &queued);
    if (next.after_delivery && !engine->release_requested) {
      auto done = std::move(next.after_delivery);
      done();
    }
  }
  if (engine->release_requested)
    engine->pending_events.clear();
  const bool release_requested = engine->release_requested;
  engine->emitting = false;
  if (release_requested)
    RetireEngine(engine);
  return SHAAR_OK;
}

}  // namespace shaar
