// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/history/shaar_history.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <initializer_list>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/ref_counted.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/utf_string_conversions.h"
#include "base/synchronization/atomic_flag.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/uuid.h"
#include "chrome/browser/history/history_service_factory.h"
#include "chrome/browser/history/history_utils.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/history/shaar_history_days.h"
#include "components/history/core/browser/history_backend.h"
#include "components/history/core/browser/history_database.h"
#include "components/history/core/browser/history_db_task.h"
#include "components/history/core/browser/history_service.h"
#include "components/history/core/browser/history_service_observer.h"
#include "components/history/core/browser/history_types.h"
#include "components/history/core/browser/url_row.h"
#include "ui/base/page_transition_types.h"

namespace {

constexpr int kMaximumURLs = 5000;
constexpr int kMaximumVisitsPerURL = 50;
constexpr int kMaximumDeleteURLs = 500;
constexpr int kMaximumImportPages = 5000;
constexpr size_t kMaximumArgumentsBytes = 4 * 1024 * 1024;
constexpr int64_t kDuplicateToleranceMs = 1000;
constexpr int kMaximumDaysKept = 36500;
constexpr double kLatestMilliseconds = 4102444800000.0;

struct HistoryContext {
  using HistoryEvent =
      std::function<void(const std::string&, const std::string&)>;

  shaar::ShaarEngineContext* engine_context;
  shaar_engine* engine;

  Profile* ResolveRegularProfile(shaar_profile* handle) {
    return engine_context && engine_context->profile_services
               ? engine_context->profile_services->ResolveProfile(engine,
                                                                  handle)
               : nullptr;
  }

  std::string ProfileID(shaar_profile* handle) {
    if (!engine_context || !engine_context->profile_services)
      return {};
    return std::string(
        engine_context->profile_services->ProfileID(engine, handle));
  }

  HistoryEvent HistoryEventSink() {
    return [engine = engine](const std::string& profile_id,
                             const std::string& payload) {
      shaar::EmitEvent(engine, SHAAR_EVENT_HISTORY,
                       {profile_id.data(), profile_id.size()}, {}, {}, {},
                       {payload.data(), payload.size()});
    };
  }
};

struct ReplyContext {
  shaar_request_id request_id;
  shaar_reply_fn reply;
  void *context;
};

void DeliverReply(ReplyContext request, shaar_error_code code, std::string json,
                  std::string message) {
  shaar_result result{};
  result.size = sizeof(result);
  result.request_id = request.request_id;
  result.error.size = sizeof(result.error);
  result.error.code = code;
  result.error.message = {message.data(), message.size()};
  result.payload_json = {json.data(), json.size()};
  if (request.reply)
    request.reply(request.context, &result);
}

void Reply(const ReplyContext &request, shaar_error_code code,
           base::DictValue payload = {}) {
  std::string json;
  if (code == SHAAR_OK)
    base::JSONWriter::Write(base::Value(std::move(payload)), &json);
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(&DeliverReply, request, code, std::move(json),
                                std::string()));
}

void ReplyError(const ReplyContext &request, shaar_error_code code,
                const char *message) {
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(&DeliverReply, request, code, std::string(),
                                std::string(message)));
}

shaar_error_code Fail(shaar_error *error, shaar_error_code code,
                      const char *message) {
  if (error) {
    const size_t size = error->size;
    if (size >= offsetof(shaar_error, code) + sizeof(error->code))
      error->code = code;
    if (size >=
        offsetof(shaar_error, platform_code) + sizeof(error->platform_code))
      error->platform_code = 0;
    if (size >= offsetof(shaar_error, message) + sizeof(error->message))
      error->message = {message, std::strlen(message)};
  }
  return code;
}

bool HasOnlyKeys(const base::DictValue &dict,
                 std::initializer_list<std::string_view> allowed) {
  for (const auto item : dict) {
    if (std::find(allowed.begin(), allowed.end(), item.first) == allowed.end())
      return false;
  }
  return true;
}

std::optional<base::DictValue> ParseArguments(shaar_bytes bytes) {
  if (!bytes.data || bytes.size == 0 || bytes.size > kMaximumArgumentsBytes)
    return std::nullopt;
  auto parsed =
      base::JSONReader::Read(std::string_view(bytes.data, bytes.size), base::JSON_PARSE_RFC);
  if (!parsed || !parsed->is_dict())
    return std::nullopt;
  return std::move(parsed->GetDict());
}

bool HasVersionOne(const base::DictValue &dict) {
  return dict.FindInt("schemaVersion") == 1;
}

shaar_error_code ErrorCodeOr(const shaar_error *error,
                             shaar_error_code fallback) {
  if (!error || error->size < offsetof(shaar_error, code) + sizeof(error->code))
    return fallback;
  return error->code;
}

bool IsWebURL(const GURL &url) {
  return url.is_valid() && (url.SchemeIsHTTPOrHTTPS());
}

bool RegularProfileScope(shaar_scope scope) {
  return scope.size >= sizeof(shaar_scope) && scope.profile &&
         !scope.private_session;
}

shaar_error_code ValidateRegularScope(shaar_scope scope, shaar_error *error) {
  if (scope.private_session) {
    return Fail(error, SHAAR_PRIVATE_DISALLOWED,
                "history is unavailable in private sessions");
  }
  if (!RegularProfileScope(scope)) {
    return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid history scope");
  }
  return SHAAR_OK;
}

Profile *ResolveProfile(HistoryContext *registry, shaar_scope scope,
                        shaar_error *error) {
  if (const auto scope_result = ValidateRegularScope(scope, error);
      scope_result != SHAAR_OK) {
    return nullptr;
  }
  Profile *profile = registry->ResolveRegularProfile(scope.profile);
  if (!profile) {
    Fail(error, SHAAR_NOT_FOUND, "profile is not available");
    return nullptr;
  }
  if (profile->IsOffTheRecord()) {
    Fail(error, SHAAR_PRIVATE_DISALLOWED,
         "history is unavailable in private profiles");
    return nullptr;
  }
  return profile;
}

KeyedService* LookupHistoryService(Profile* profile) {
  return HistoryServiceFactory::GetForProfile(
      profile, ServiceAccessType::EXPLICIT_ACCESS);
}

history::HistoryService* ResolveHistory(HistoryContext* context,
                                        shaar_profile* handle,
                                        shaar_error* error) {
  auto* services = context->engine_context
                       ? context->engine_context->profile_services
                       : nullptr;
  auto* service = services ? services->GetKeyedService(
                                 context->engine, handle,
                                 &LookupHistoryService)
                           : nullptr;
  if (!service) {
    Fail(error, SHAAR_NOT_READY, "history service is not ready");
    return nullptr;
  }
  return static_cast<history::HistoryService*>(service);
}

int64_t EpochMilliseconds(base::Time time) {
  return (time - base::Time::UnixEpoch()).InMilliseconds();
}

// Whole milliseconds since 1970, as the app writes them.
std::optional<base::Time> ParseTime(const base::Value &value) {
  if (!value.is_int() && !value.is_double())
    return std::nullopt;
  const double millis = value.GetDouble();
  if (!std::isfinite(millis) || std::floor(millis) != millis || millis < 0 ||
      millis > kLatestMilliseconds) {
    return std::nullopt;
  }
  return base::Time::UnixEpoch() +
         base::Milliseconds(static_cast<int64_t>(millis));
}

// Leaves `time` null if there is no such key. False if its value is no time.
bool ReadTime(const base::DictValue &args, std::string_view key,
              base::Time &time) {
  const base::Value *value = args.Find(key);
  if (!value)
    return true;
  const std::optional<base::Time> parsed = ParseTime(*value);
  if (parsed)
    time = *parsed;
  return parsed.has_value();
}

bool IsWebsite(const std::string &website) {
  return !website.empty() && website.size() <= 253 &&
         shaar_history::WebsiteOf(GURL("https://" + website + "/")) == website;
}

// Work that needs the history database itself, and what follows on the UI
// thread. The database has no other work between the steps of `work`.
template <typename Result>
class DatabaseTask final : public history::HistoryDBTask {
public:
  using Work = base::OnceCallback<Result(history::HistoryBackend &,
                                         history::HistoryDatabase &)>;
  using Done = base::OnceCallback<void(Result)>;

  static void Run(history::HistoryService &service, Work work, Done done) {
    auto tracker = std::make_shared<base::CancelableTaskTracker>();
    auto *const tracks = tracker.get();
    service.ScheduleDBTask(
        FROM_HERE,
        std::make_unique<DatabaseTask>(std::move(work), std::move(done),
                                       std::move(tracker)),
        tracks);
  }

  DatabaseTask(Work work, Done done,
               std::shared_ptr<base::CancelableTaskTracker> tracker)
      : work_(std::move(work)), done_(std::move(done)),
        tracker_(std::move(tracker)) {}

  bool RunOnDBThread(history::HistoryBackend *backend,
                     history::HistoryDatabase *database) override {
    result_.emplace(std::move(work_).Run(*backend, *database));
    return true;
  }
  void DoneRunOnMainThread() override {
    std::move(done_).Run(std::move(*result_));
  }

private:
  Work work_;
  Done done_;
  std::optional<Result> result_;
  std::shared_ptr<base::CancelableTaskTracker> tracker_;
};

struct QueryRow {
  std::string url;
  std::string title;
  int visit_count = 0;
  std::vector<int64_t> visits;
};

shaar_error_code Query(HistoryContext *registry, shaar_scope scope,
                       shaar_bytes bytes, shaar_request_id request_id,
                       shaar_reply_fn reply, void *context,
                       shaar_error *immediate_error) {
  const ReplyContext request{request_id, reply, context};
  if (const auto status = ValidateRegularScope(scope, immediate_error);
      status != SHAAR_OK)
    return status;
  auto args = ParseArguments(bytes);
  if (!args || !HasVersionOne(*args) ||
      !HasOnlyKeys(*args,
                   {"schemaVersion", "maxUrls", "maxVisitsPerUrl", "search"})) {
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "invalid history query schema");
  }
  const int max_urls = args->FindInt("maxUrls").value_or(5000);
  const int max_visits = args->FindInt("maxVisitsPerUrl").value_or(50);
  const std::string *search = args->FindString("search");
  if ((args->Find("maxUrls") && !args->Find("maxUrls")->is_int()) ||
      (args->Find("maxVisitsPerUrl") &&
       !args->Find("maxVisitsPerUrl")->is_int()) ||
      (args->Find("search") && !search) || max_urls < 1 ||
      max_urls > kMaximumURLs || max_visits < 1 ||
      max_visits > kMaximumVisitsPerURL || (search && search->size() > 4096)) {
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "history query is out of range");
  }
  Profile *profile = ResolveProfile(registry, scope, immediate_error);
  if (!profile)
    return ErrorCodeOr(immediate_error, SHAAR_NOT_FOUND);
  history::HistoryService *service =
      ResolveHistory(registry, scope.profile, immediate_error);
  if (!service)
    return ErrorCodeOr(immediate_error, SHAAR_NOT_READY);

  history::QueryOptions options;
  options.max_count = max_urls * max_visits;
  options.duplicate_policy = history::QueryOptions::KEEP_ALL_DUPLICATES;
  options.visit_order = history::QueryOptions::RECENT_FIRST;
  options.policy_for_404_visits = history::VisitQuery404sPolicy::kExclude404s;
  auto tracker = std::make_shared<base::CancelableTaskTracker>();
  const std::u16string text =
      search ? base::UTF8ToUTF16(*search) : std::u16string();
  service->QueryHistory(
      text, options,
      base::BindOnce(
          [](ReplyContext request,
             std::shared_ptr<base::CancelableTaskTracker> tracker,
             int max_urls, int max_visits, history::QueryResults results) {
        (void)tracker;
        // QueryHistory's max_count is the caller's requested result bound.
        // Reaching that bound is a valid full page, not a query failure.
        std::vector<QueryRow> rows;
        std::map<std::string, size_t> by_url;
        for (const history::URLResult &result : results) {
          const std::string url = result.url().spec();
          auto [found, inserted] = by_url.emplace(url, rows.size());
          if (inserted) {
            QueryRow row;
            row.url = url;
            row.title = base::UTF16ToUTF8(result.title());
            row.visit_count = result.visit_count();
            rows.push_back(std::move(row));
          }
          QueryRow &row = rows[found->second];
          if (row.visits.size() < static_cast<size_t>(max_visits))
            row.visits.push_back(EpochMilliseconds(result.visit_time()));
        }
        base::ListValue entries;
        for (const QueryRow &row : rows) {
          base::ListValue visits;
          for (int64_t visit : row.visits)
            visits.Append(static_cast<double>(visit));
          entries.Append(base::DictValue()
                             .Set("url", row.url)
                             .Set("title", row.title)
                             .Set("visitCount", row.visit_count)
                             .Set("visits", std::move(visits)));
        }
        Reply(request, SHAAR_OK,
              base::DictValue()
                  .Set("schemaVersion", 1)
                  .Set("entries", std::move(entries)));
      }, request, tracker, max_urls, max_visits),
      tracker.get());
  return SHAAR_OK;
}

// Deletes every visit from `begin` until just before `end`, also the ones that
// Query does not list, such as pages that answered with a 404. Downloads have a
// table of their own and stay.
void DeleteBetween(history::HistoryService &service, ReplyContext request,
                   base::Time begin, base::Time end, base::DictValue answer) {
  auto tracker = std::make_shared<base::CancelableTaskTracker>();
  service.ExpireHistoryBetween(
      /*restrict_urls=*/{}, /*restrict_app_id=*/std::nullopt, begin, end,
      /*user_initiated=*/true, base::DoNothing(), tracker.get());
  // Queued directly behind the deletion, so no new visit can come between.
  service.GetHistoryCount(
      begin, end, history::VisitQuery404sPolicy::kInclude404s,
      base::BindOnce(
          [](ReplyContext request,
             std::shared_ptr<base::CancelableTaskTracker> tracker,
             base::DictValue answer, history::HistoryCountResult left) {
        (void)tracker;
        if (!left.success || left.count != 0) {
          ReplyError(request, SHAAR_IO_ERROR,
                     "history deletion could not be confirmed");
          return;
        }
        Reply(request, SHAAR_OK, std::move(answer));
      }, request, tracker, std::move(answer)),
      tracker.get());
}

// Deletes every page of one website, and only of that one: neither the ones of
// its subdomains nor of the domain above it. Only a leading "www." is ignored.
void DeleteWebsite(history::HistoryService &service, ReplyContext request,
                   const std::string &website) {
  DatabaseTask<bool>::Run(
      service,
      base::BindOnce(
          [](const std::string &website, history::HistoryBackend &backend,
             history::HistoryDatabase &database) {
        backend.DeleteURLs(shaar_history::AddressesOfWebsite(database, website));
        return shaar_history::AddressesOfWebsite(database, website).empty();
      }, website),
      base::BindOnce(
          [](ReplyContext request, const std::string &website, bool is_gone) {
        if (!is_gone) {
          ReplyError(request, SHAAR_IO_ERROR,
                     "history deletion could not be confirmed");
          return;
        }
        Reply(request, SHAAR_OK,
              base::DictValue().Set("schemaVersion", 1).Set("website", website));
      }, request, website));
}

// The service for a request with valid arguments, or null with the reason.
history::HistoryService *ServiceFor(HistoryContext *registry, shaar_scope scope,
                                    shaar_error_code &code,
                                    shaar_error *immediate_error) {
  code = SHAAR_NOT_FOUND;
  if (ResolveProfile(registry, scope, immediate_error)) {
    code = SHAAR_NOT_READY;
    if (auto *service = ResolveHistory(registry, scope.profile, immediate_error))
      return service;
  }
  code = ErrorCodeOr(immediate_error, code);
  return nullptr;
}

// What is to be deleted, if it is not a list of addresses.
struct Deletion {
  base::Time begin;
  base::Time end = base::Time::Max();
  std::string website;
  base::DictValue answer = base::DictValue().Set("schemaVersion", 1);
};

// Takes exactly one of: everything, a website, or a time with a beginning, an
// end or both.
std::optional<Deletion> ParseDeletion(const base::DictValue &args) {
  Deletion deletion;
  const bool has_time = args.Find("from") || args.Find("to");
  const std::string *website = args.FindString("website");
  const int kinds = !!args.Find("all") + !!args.Find("website") + has_time;
  if (kinds != 1 || (args.Find("all") && args.FindBool("all") != true) ||
      (args.Find("website") && (!website || !IsWebsite(*website))) ||
      !ReadTime(args, "from", deletion.begin) ||
      !ReadTime(args, "to", deletion.end) || deletion.begin >= deletion.end) {
    return std::nullopt;
  }
  if (website)
    deletion.website = *website;
  else
    deletion.answer.Set(has_time ? "between" : "all", true);
  return deletion;
}

shaar_error_code Delete(HistoryContext *registry, shaar_scope scope,
                        shaar_bytes bytes, shaar_request_id request_id,
                        shaar_reply_fn reply, void *context,
                        shaar_error *immediate_error) {
  const ReplyContext request{request_id, reply, context};
  if (const auto status = ValidateRegularScope(scope, immediate_error);
      status != SHAAR_OK)
    return status;
  auto args = ParseArguments(bytes);
  if (!args || !HasVersionOne(*args) ||
      !HasOnlyKeys(*args, {"schemaVersion", "urls", "all", "website", "from",
                           "to"})) {
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "invalid history delete schema");
  }
  if (!args->Find("urls")) {
    std::optional<Deletion> deletion = ParseDeletion(*args);
    if (!deletion) {
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "invalid history delete schema");
    }
    shaar_error_code code = SHAAR_OK;
    auto *service = ServiceFor(registry, scope, code, immediate_error);
    if (!service)
      return code;
    if (deletion->website.empty()) {
      DeleteBetween(*service, request, deletion->begin, deletion->end,
                    std::move(deletion->answer));
    } else {
      DeleteWebsite(*service, request, deletion->website);
    }
    return SHAAR_OK;
  }
  if (args->size() != 2) {
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "invalid history delete schema");
  }
  const base::ListValue *values = args->FindList("urls");
  if (!values || values->empty() || values->size() > kMaximumDeleteURLs) {
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "invalid history URL list");
  }
  std::vector<GURL> urls;
  std::map<std::string, bool> seen;
  for (const base::Value &value : *values) {
    if (!value.is_string()) {
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "history URL must be a string");
    }
    GURL url(value.GetString());
    // Query returns every scheme, so everything it returns can be deleted.
    if (!url.is_valid() || !seen.emplace(url.spec(), true).second) {
      return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                  "invalid or duplicate history URL");
    }
    urls.push_back(std::move(url));
  }
  Profile *profile = ResolveProfile(registry, scope, immediate_error);
  if (!profile)
    return ErrorCodeOr(immediate_error, SHAAR_NOT_FOUND);
  history::HistoryService *service =
      ResolveHistory(registry, scope.profile, immediate_error);
  if (!service)
    return ErrorCodeOr(immediate_error, SHAAR_NOT_READY);
  auto tracker = std::make_shared<base::CancelableTaskTracker>();
  service->DeleteURLs(urls);
  service->QueryUrlIds(
      urls,
      base::BindOnce(
          [](ReplyContext request,
             std::shared_ptr<base::CancelableTaskTracker> tracker,
             size_t count,
             std::optional<std::vector<history::URLID>> ids) {
        (void)tracker;
        if (!ids || ids->size() != count) {
          ReplyError(request, SHAAR_IO_ERROR,
                     "history deletion could not be confirmed");
          return;
        }
        const int deleted =
            static_cast<int>(std::count(ids->begin(), ids->end(), 0));
        if (deleted != static_cast<int>(count)) {
          ReplyError(request, SHAAR_IO_ERROR,
                     "history deletion is still pending");
          return;
        }
        Reply(request, SHAAR_OK,
              base::DictValue()
                  .Set("schemaVersion", 1)
                  .Set("deleted", deleted));
      }, request, tracker, urls.size()),
      tracker.get());
  return SHAAR_OK;
}

} // namespace

namespace shaar_history {

history::VisitSource VisitSourceForImport(const std::string &source) {
  if (source == "safari")
    return history::SOURCE_SAFARI_IMPORTED;
  if (source == "firefox")
    return history::SOURCE_FIREFOX_IMPORTED;
  return history::SOURCE_OS_MIGRATION_IMPORTED;
}

} // namespace shaar_history

namespace {

// Each row is first read through HistoryService, then new timestamps are sent
// through AddPage. The follow-up query is queued after those writes and
// provides the acknowledgement rather than treating AddPage's scheduling as
// success.
struct ImportState : public std::enable_shared_from_this<ImportState> {
  ReplyContext request;
  base::WeakPtr<history::HistoryService> service;
  std::shared_ptr<base::CancelableTaskTracker> tracker =
      std::make_shared<base::CancelableTaskTracker>();
  std::vector<GURL> urls;
  std::vector<std::u16string> titles;
  std::vector<std::vector<base::Time>> times;
  std::vector<std::string> rejection_codes;
  history::VisitSource source = history::SOURCE_OS_MIGRATION_IMPORTED;
  int accepted = 0;
  int inserted = 0;
  int duplicates = 0;
  size_t index = 0;

  void Next() {
    if (!service) {
      ReplyError(request, SHAAR_CANCELLED,
                 "profile closed during history import");
      return;
    }
    if (index == urls.size()) {
      base::ListValue rejected;
      for (size_t row = 0; row < rejection_codes.size(); ++row) {
        if (!rejection_codes[row].empty())
          rejected.Append(base::DictValue()
                              .Set("index", static_cast<int>(row))
                              .Set("code", rejection_codes[row]));
      }
      if (accepted == 0 && rejected.size() == urls.size()) {
        ReplyError(request, SHAAR_INVALID_ARGUMENT,
                   "history import has no valid rows");
        return;
      }
      Reply(request, SHAAR_OK,
            base::DictValue()
                .Set("schemaVersion", 1)
                .Set("accepted", accepted)
                .Set("insertedVisits", inserted)
                .Set("duplicateVisits", duplicates)
                .Set("rejected", std::move(rejected)));
      return;
    }
    const size_t row = index++;
    if (!rejection_codes[row].empty()) {
      Next();
      return;
    }
    auto self = shared_from_this();
    service->QueryURLAndVisits(
        urls[row], history::VisitQuery404sPolicy::kExclude404s,
        base::BindOnce(
            [](std::shared_ptr<ImportState> self, size_t row,
               history::QueryURLAndVisitsResult found) {
          std::vector<base::Time> additions;
          std::vector<base::Time> known;
          if (found.success) {
            for (const auto &visit : found.visits)
              known.push_back(visit.visit_time);
          }
          for (base::Time requested : self->times[row]) {
            const bool duplicate = std::any_of(
                known.begin(), known.end(), [requested](base::Time time) {
                  return std::abs((time - requested).InMilliseconds()) <=
                         kDuplicateToleranceMs;
                });
            if (duplicate) {
              ++self->duplicates;
            } else {
              additions.push_back(requested);
              known.push_back(requested);
            }
          }
          if (additions.empty()) {
            ++self->accepted;
            self->Next();
            return;
          }
          for (base::Time time : additions) {
            history::HistoryAddPageArgs add;
            add.url = self->urls[row];
            add.time = time;
            add.transition = ui::PAGE_TRANSITION_LINK;
            add.visit_source = self->source;
            add.response_code_category =
                history::VisitResponseCodeCategory::kNot404;
            add.title = self->titles[row];
            add.consider_for_ntp_most_visited = false;
            self->service->AddPage(std::move(add));
          }
          self->service->QueryURLAndVisits(
              self->urls[row], history::VisitQuery404sPolicy::kExclude404s,
              base::BindOnce(
                  [](std::shared_ptr<ImportState> self, size_t row,
                     size_t count,
                     history::QueryURLAndVisitsResult verified) {
                if (!verified.success) {
                  ReplyError(self->request, SHAAR_IO_ERROR,
                             "history import write could not be confirmed");
                  return;
                }
                size_t observed = 0;
                for (base::Time time : self->times[row]) {
                  const size_t matches = std::count_if(
                      verified.visits.begin(), verified.visits.end(),
                      [time](const auto &visit) {
                        return std::abs((visit.visit_time - time)
                                            .InMilliseconds()) <=
                               kDuplicateToleranceMs;
                      });
                  if (matches)
                    ++observed;
                }
                if (observed < self->times[row].size()) {
                  ReplyError(self->request, SHAAR_IO_ERROR,
                             "history import write could not be confirmed");
                  return;
                }
                ++self->accepted;
                self->inserted += static_cast<int>(count);
                self->Next();
              }, self, row, additions.size()),
              self->tracker.get());
            }, self, row),
        tracker.get());
  }
};

shaar_error_code Insert(HistoryContext *registry, shaar_scope scope,
                        shaar_bytes bytes, shaar_request_id request_id,
                        shaar_reply_fn reply, void *context,
                        shaar_error *immediate_error) {
  const ReplyContext request{request_id, reply, context};
  if (const auto status = ValidateRegularScope(scope, immediate_error);
      status != SHAAR_OK)
    return status;
  auto args = ParseArguments(bytes);
  if (!args || !HasVersionOne(*args) ||
      !HasOnlyKeys(*args, {"schemaVersion", "source", "pages"})) {
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "invalid history import schema");
  }
  const std::string *source = args->FindString("source");
  const base::ListValue *pages = args->FindList("pages");
  if (!source ||
      (*source != "safari" && *source != "chrome" && *source != "arc" &&
       *source != "firefox") ||
      !pages || pages->empty() || pages->size() > kMaximumImportPages) {
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "invalid history import batch");
  }
  Profile *profile = ResolveProfile(registry, scope, immediate_error);
  if (!profile)
    return ErrorCodeOr(immediate_error, SHAAR_NOT_FOUND);
  history::HistoryService *service =
      ResolveHistory(registry, scope.profile, immediate_error);
  if (!service)
    return ErrorCodeOr(immediate_error, SHAAR_NOT_READY);

  auto state = std::make_shared<ImportState>();
  state->request = request;
  state->service = service->AsWeakPtr();
  state->source = shaar_history::VisitSourceForImport(*source);
  state->rejection_codes.resize(pages->size());
  size_t valid_rows = 0;
  for (size_t page_index = 0; page_index < pages->size(); ++page_index) {
    const base::Value &page = (*pages)[page_index];
    auto reject_row = [&](const char *code) {
      state->rejection_codes[page_index] = code;
      state->urls.emplace_back();
      state->titles.emplace_back();
      state->times.emplace_back();
    };
    if (!page.is_dict() ||
        !HasOnlyKeys(page.GetDict(), {"url", "title", "visits"})) {
      reject_row("invalid_page");
      continue;
    }
    const std::string *raw_url = page.GetDict().FindString("url");
    const std::string *raw_title = page.GetDict().FindString("title");
    const base::ListValue *raw_visits = page.GetDict().FindList("visits");
    GURL url(raw_url ? *raw_url : std::string());
    if (!raw_url || raw_url->size() > 16 * 1024 || !IsWebURL(url) ||
        !CanAddURLToHistory(url)) {
      reject_row("invalid_url");
      continue;
    }
    const base::Value *title_value = page.GetDict().Find("title");
    if ((title_value && !title_value->is_string()) ||
        (raw_title && raw_title->size() > 8192) || !raw_visits ||
        raw_visits->empty() || raw_visits->size() > 1000) {
      reject_row("invalid_visits");
      continue;
    }
    std::vector<base::Time> visits;
    bool invalid_timestamp = false;
    for (const base::Value &raw_time : *raw_visits) {
      const std::optional<base::Time> visit = ParseTime(raw_time);
      if (!visit) {
        invalid_timestamp = true;
        break;
      }
      visits.push_back(*visit);
    }
    if (invalid_timestamp) {
      reject_row("invalid_timestamp");
      continue;
    }
    state->urls.push_back(std::move(url));
    state->titles.push_back(
        base::UTF8ToUTF16(raw_title ? *raw_title : std::string()));
    state->times.push_back(std::move(visits));
    ++valid_rows;
  }
  if (valid_rows == 0)
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "history import has no valid rows");
  state->Next();
  return SHAAR_OK;
}

struct WatchState;

class HistoryObserver final : public history::HistoryServiceObserver {
public:
  HistoryObserver(history::HistoryService *service, std::string profile_id,
                  HistoryContext::HistoryEvent sink,
                  base::OnceClosure on_deleted)
      : service_(service), profile_id_(std::move(profile_id)),
        sink_(std::move(sink)), on_deleted_(std::move(on_deleted)) {
    service_->AddObserver(this);
  }
  ~HistoryObserver() override {
    timer_.Stop();
    if (service_)
      service_->RemoveObserver(this);
  }
  void OnURLVisited(history::HistoryService *,
                    const history::VisitedURLInfo &) override {
    Changed();
  }
  void OnURLsModified(history::HistoryService *,
                      const history::URLRows &) override {
    Changed();
  }
  void OnHistoryDeletions(history::HistoryService *,
                          const history::DeletionInfo &) override {
    Changed();
  }
  void HistoryServiceBeingDeleted(history::HistoryService *service) override {
    timer_.Stop();
    service->RemoveObserver(this);
    service_ = nullptr;
    if (on_deleted_)
      std::move(on_deleted_).Run();
  }

private:
  void Changed() {
    if (timer_.IsRunning())
      return;
    timer_.Start(FROM_HERE, base::Milliseconds(20), this,
                 &HistoryObserver::EmitChange);
  }
  void EmitChange() {
    if (sink_)
      sink_(profile_id_, "{\"kind\":\"changed\",\"schemaVersion\":1}");
  }
  raw_ptr<history::HistoryService> service_;
  std::string profile_id_;
  HistoryContext::HistoryEvent sink_;
  base::OnceClosure on_deleted_;
  base::OneShotTimer timer_;
};

// Set when a newer request makes the answer of an older one useless.
using StopFlag = base::RefCountedData<base::AtomicFlag>;

struct WatchState {
  // The last request of each searcher of a profile.
  std::map<std::pair<std::string, std::string>, scoped_refptr<StopFlag>>
      searches;
  struct ObserverEntry {
    uint64_t id;
    std::unique_ptr<HistoryObserver> observer;
  };
  std::map<history::HistoryService *, ObserverEntry> observers;
  std::map<std::string, uint64_t> subscriptions;
  uint64_t next_observer_id = 1;
};

std::map<shaar_engine*, std::shared_ptr<WatchState>> g_watch_states;

void RemoveDeletedObserver(std::weak_ptr<WatchState> weak_state,
                           uint64_t observer_id) {
  auto state = weak_state.lock();
  if (!state)
    return;
  auto observer = std::find_if(state->observers.begin(), state->observers.end(),
                               [observer_id](const auto &item) {
                                 return item.second.id == observer_id;
                               });
  if (observer != state->observers.end())
    state->observers.erase(observer);
  for (auto subscription = state->subscriptions.begin();
       subscription != state->subscriptions.end();) {
    if (subscription->second == observer_id)
      subscription = state->subscriptions.erase(subscription);
    else
      ++subscription;
  }
}

shaar_error_code Watch(HistoryContext *registry,
                       const std::shared_ptr<WatchState> &state,
                       shaar_scope scope, shaar_bytes bytes,
                       shaar_request_id request_id, shaar_reply_fn reply,
                       void *context, shaar_error *immediate_error) {
  const ReplyContext request{request_id, reply, context};
  if (const auto status = ValidateRegularScope(scope, immediate_error);
      status != SHAAR_OK)
    return status;
  auto args = ParseArguments(bytes);
  if (!args || !HasVersionOne(*args) ||
      !HasOnlyKeys(*args, {"schemaVersion"})) {
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "invalid history watch schema");
  }
  Profile *profile = ResolveProfile(registry, scope, immediate_error);
  if (!profile)
    return ErrorCodeOr(immediate_error, SHAAR_NOT_FOUND);
  history::HistoryService *service =
      ResolveHistory(registry, scope.profile, immediate_error);
  if (!service)
    return ErrorCodeOr(immediate_error, SHAAR_NOT_READY);
  if (!state->observers.contains(service)) {
    std::weak_ptr<WatchState> weak_state = state;
    const uint64_t observer_id = state->next_observer_id++;
    state->observers.emplace(
        service,
        WatchState::ObserverEntry{
            observer_id,
            std::make_unique<HistoryObserver>(
                service, registry->ProfileID(scope.profile),
                registry->HistoryEventSink(),
                base::BindOnce(
                    [](std::weak_ptr<WatchState> weak, uint64_t id) {
                      base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
                          FROM_HERE,
                          base::BindOnce(&RemoveDeletedObserver, weak, id));
                    },
                    weak_state, observer_id))});
  }
  const std::string token =
      "history-" + base::Uuid::GenerateRandomV4().AsLowercaseString();
  state->subscriptions.emplace(token, state->observers.at(service).id);
  Reply(
      request, SHAAR_OK,
      base::DictValue().Set("schemaVersion", 1).Set("subscriptionId", token));
  return SHAAR_OK;
}

shaar_error_code Unwatch(HistoryContext *registry,
                         const std::shared_ptr<WatchState> &state,
                         shaar_scope scope, shaar_bytes bytes,
                         shaar_request_id request_id, shaar_reply_fn reply,
                         void *context, shaar_error *immediate_error) {
  const ReplyContext request{request_id, reply, context};
  if (const auto status = ValidateRegularScope(scope, immediate_error);
      status != SHAAR_OK)
    return status;
  auto args = ParseArguments(bytes);
  if (!args || !HasVersionOne(*args) ||
      !HasOnlyKeys(*args, {"schemaVersion", "subscriptionId"})) {
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "invalid history unwatch schema");
  }
  const std::string *token = args->FindString("subscriptionId");
  if (!token || token->empty()) {
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "missing history subscription ID");
  }
  Profile *profile = ResolveProfile(registry, scope, immediate_error);
  if (!profile)
    return ErrorCodeOr(immediate_error, SHAAR_NOT_FOUND);
  auto subscription = state->subscriptions.find(*token);
  if (subscription == state->subscriptions.end()) {
    Reply(request, SHAAR_OK, base::DictValue().Set("schemaVersion", 1));
    return SHAAR_OK;
  }
  auto *service = ResolveHistory(registry, scope.profile, immediate_error);
  if (!service)
    return Fail(immediate_error, SHAAR_NOT_READY,
                "history service is not ready");
  auto observer = state->observers.find(service);
  if (observer == state->observers.end() ||
      subscription->second != observer->second.id) {
    return Fail(immediate_error, SHAAR_WRONG_PROFILE,
                "history subscription belongs to another profile");
  }
  state->subscriptions.erase(subscription);
  const bool still_used =
      std::any_of(state->subscriptions.begin(), state->subscriptions.end(),
                  [id = observer->second.id](const auto &item) {
                    return item.second == id;
                  });
  if (!still_used)
    state->observers.erase(observer);
  Reply(request, SHAAR_OK, base::DictValue().Set("schemaVersion", 1));
  return SHAAR_OK;
}

shaar_error_code Keep(HistoryContext *registry, shaar_scope scope,
                      shaar_bytes bytes, ReplyContext request,
                      shaar_error *immediate_error) {
  if (const auto status = ValidateRegularScope(scope, immediate_error);
      status != SHAAR_OK)
    return status;
  auto args = ParseArguments(bytes);
  const int days = args ? args->FindInt("days").value_or(0) : 0;
  if (!args || !HasVersionOne(*args) ||
      !HasOnlyKeys(*args, {"schemaVersion", "days"}) || days < 1 ||
      days > kMaximumDaysKept) {
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "invalid time to keep history");
  }
  shaar_error_code code = SHAAR_OK;
  auto *service = ServiceFor(registry, scope, code, immediate_error);
  if (!service)
    return code;
  DatabaseTask<int>::Run(
      *service,
      base::BindOnce(
          [](int days, history::HistoryBackend &backend,
             history::HistoryDatabase &) {
        backend.KeepHistoryFor(base::Days(days));
        return days;
      }, days),
      base::BindOnce([](ReplyContext request, int days) {
        Reply(request, SHAAR_OK,
              base::DictValue().Set("schemaVersion", 1).Set("days", days));
      }, request));
  return SHAAR_OK;
}

std::optional<shaar_history::DaysQuery>
ParseDaysQuery(const base::DictValue &args) {
  if (!HasVersionOne(args))
    return std::nullopt;
  shaar_history::DaysQuery query;
  const std::string *search = args.FindString("search");
  const std::string *website = args.FindString("website");
  const std::string *searcher = args.FindString("searcher");
  const int enough = args.FindInt("enoughVisits").value_or(500);
  if ((args.Find("search") && (!search || search->size() > 4096)) ||
      (args.Find("website") && (!website || !IsWebsite(*website))) ||
      (args.Find("searcher") && (!searcher || searcher->size() > 64)) ||
      (args.Find("enoughVisits") && !args.Find("enoughVisits")->is_int()) ||
      enough < 1 || enough > kMaximumURLs ||
      !ReadTime(args, "after", query.after) ||
      !ReadTime(args, "before", query.before)) {
    return std::nullopt;
  }
  if (search)
    query.search = base::UTF8ToUTF16(*search);
  if (website)
    query.website = *website;
  query.enough_visits = static_cast<size_t>(enough);
  return query;
}

base::DictValue DaysPayload(const shaar_history::Days &days) {
  base::ListValue visits;
  for (const shaar_history::VisitOfDay &visit : days.visits) {
    visits.Append(
        base::DictValue()
            .Set("url", visit.url.spec())
            .Set("title", base::UTF16ToUTF8(visit.title))
            .Set("time",
                 static_cast<double>(EpochMilliseconds(visit.time))));
  }
  auto payload = base::DictValue()
                     .Set("schemaVersion", 1)
                     .Set("visits", std::move(visits));
  if (days.next_before) {
    payload.Set("nextBefore",
                static_cast<double>(EpochMilliseconds(*days.next_before)));
  }
  if (!days.oldest.is_null()) {
    payload.Set("oldest", static_cast<double>(EpochMilliseconds(days.oldest)));
  }
  return payload;
}

base::DictValue
DaysPayload(const std::vector<shaar_history::DayWithPages> &counted) {
  base::ListValue days;
  for (const shaar_history::DayWithPages &day : counted) {
    days.Append(
        base::DictValue()
            .Set("start",
                 static_cast<double>(EpochMilliseconds(day.midnight)))
            .Set("pages", day.pages));
  }
  return base::DictValue().Set("schemaVersion", 1).Set("days", std::move(days));
}

// Answers a question about days with what `read` finds in the database. A new
// request stops the last one of the same searcher, so that typing does not wait
// for the search of every letter. The stopped one is answered too.
template <typename Answer>
shaar_error_code
AskForDays(HistoryContext *registry, const std::shared_ptr<WatchState> &state,
           shaar_scope scope, shaar_bytes bytes,
           std::initializer_list<std::string_view> keys,
           std::optional<Answer> (*read)(
               history::HistoryDatabase &, const shaar_history::DaysQuery &,
               const base::RepeatingCallback<bool()> &),
           ReplyContext request, shaar_error *immediate_error) {
  if (const auto status = ValidateRegularScope(scope, immediate_error);
      status != SHAAR_OK)
    return status;
  auto args = ParseArguments(bytes);
  auto query =
      args && HasOnlyKeys(*args, keys) ? ParseDaysQuery(*args) : std::nullopt;
  if (!query) {
    return Fail(immediate_error, SHAAR_INVALID_ARGUMENT,
                "invalid question about days");
  }
  shaar_error_code code = SHAAR_OK;
  auto *service = ServiceFor(registry, scope, code, immediate_error);
  if (!service)
    return code;

  auto stop = base::MakeRefCounted<StopFlag>();
  if (const std::string *searcher = args->FindString("searcher")) {
    scoped_refptr<StopFlag> &last =
        state->searches[{registry->ProfileID(scope.profile), *searcher}];
    if (last)
      last->data.Set();
    last = stop;
  }
  DatabaseTask<std::optional<Answer>>::Run(
      *service,
      base::BindOnce(
          [](decltype(read) read, const shaar_history::DaysQuery &query,
             scoped_refptr<StopFlag> stop, history::HistoryBackend &,
             history::HistoryDatabase &database) {
        return read(
            database, query,
            base::BindRepeating(
                [](const scoped_refptr<StopFlag> &stop) {
              return stop->data.IsSet();
            }, stop));
      }, read, std::move(*query), stop),
      base::BindOnce(
          [](ReplyContext request, std::optional<Answer> days) {
        if (days)
          Reply(request, SHAAR_OK, DaysPayload(*days));
        else
          ReplyError(request, SHAAR_CANCELLED, "a newer search has started");
      }, request));
  return SHAAR_OK;
}

} // namespace

namespace shaar_history {

void StopObservingLifecycle(shaar_engine *engine) {
  g_watch_states.erase(engine);
}

bool HasWatchStateForTesting(shaar_engine *engine) {
  return g_watch_states.contains(engine);
}

} // namespace shaar_history

shaar_error_code HandleHistoryOperation(
    shaar::ShaarEngineContext* engine_context,
    shaar_engine* engine,
    shaar_scope scope,
    shaar_window*,
    shaar_tab*,
    shaar_operation operation,
    shaar_bytes args,
    shaar_request_id request_id,
    shaar_reply_fn reply,
    void* reply_context,
    shaar_error* error) {
  if (!engine)
    return Fail(error, SHAAR_INVALID_ARGUMENT, "invalid history engine");
  HistoryContext context{engine_context, engine};
  auto& state = g_watch_states[engine];
  if (!state)
    state = std::make_shared<WatchState>();
  switch (operation) {
    case SHAAR_OP_HISTORY_QUERY:
      return Query(&context, scope, args, request_id, reply, reply_context,
                   error);
    case SHAAR_OP_HISTORY_INSERT:
      return Insert(&context, scope, args, request_id, reply, reply_context,
                    error);
    case SHAAR_OP_HISTORY_DELETE:
      return Delete(&context, scope, args, request_id, reply, reply_context,
                    error);
    case SHAAR_OP_HISTORY_WATCH:
      return Watch(&context, state, scope, args, request_id, reply,
                   reply_context, error);
    case SHAAR_OP_HISTORY_UNWATCH:
      return Unwatch(&context, state, scope, args, request_id, reply,
                     reply_context, error);
    case SHAAR_OP_HISTORY_KEEP:
      return Keep(&context, scope, args, {request_id, reply, reply_context},
                  error);
    case SHAAR_OP_HISTORY_DAYS:
      return AskForDays(&context, state, scope, args,
                        {"schemaVersion", "after", "before", "search",
                         "website", "enoughVisits", "searcher"},
                        &shaar_history::ReadDays,
                        {request_id, reply, reply_context}, error);
    case SHAAR_OP_HISTORY_COUNT_DAYS:
      return AskForDays(&context, state, scope, args,
                        {"schemaVersion", "after", "before", "search",
                         "website", "searcher"},
                        &shaar_history::CountDays,
                        {request_id, reply, reply_context}, error);
  }
  return Fail(error, SHAAR_UNSUPPORTED_CAPABILITY,
              "unsupported history operation");
}
