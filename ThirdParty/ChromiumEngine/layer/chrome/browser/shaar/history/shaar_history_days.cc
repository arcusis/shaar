// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/history/shaar_history_days.h"

#include <algorithm>
#include <map>
#include <memory>
#include <string_view>
#include <utility>

#include "base/i18n/case_conversion.h"
#include "base/i18n/string_search.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "components/history/core/browser/history_database.h"
#include "components/history/core/browser/history_types.h"
#include "components/history/core/browser/url_database.h"
#include "components/history/core/browser/url_row.h"
#include "components/url_formatter/url_formatter.h"

namespace shaar_history {

namespace {

// How many visits are read before the next look at `is_stopped`.
constexpr int kVisitsOfOneRead = 5000;
constexpr int kAddressesOfOneRead = 1000;

struct Page {
  GURL url;
  std::u16string title;
};
using Pages = std::map<history::URLID, Page>;

// Letters without an accent, and the signs that titles have between words.
bool IsPlain(char16_t character) {
  return character < 0x00C0 || (character >= 0x05D0 && character <= 0x05EA) ||
         (character >= 0x2000 && character <= 0x206F);
}

// Finds words also with another case or other accents. Comparing accents is
// slow, so it is left out where neither side can have one.
class WordSearch {
 public:
  explicit WordSearch(const std::u16string& words) {
    for (std::u16string& word :
         base::SplitString(base::i18n::ToLower(words), base::kWhitespaceUTF16,
                           base::TRIM_WHITESPACE, base::SPLIT_WANT_NONEMPTY)) {
      const bool is_plain = std::ranges::all_of(word, IsPlain);
      words_.push_back(
          {word, is_plain,
           std::make_unique<
               base::i18n::FixedPatternStringSearchIgnoringCaseAndAccents>(
               word)});
    }
  }

  bool IsIn(const history::URLRow& row) {
    if (words_.empty())
      return true;
    const std::u16string text = base::i18n::ToLower(
        row.title() + u' ' + base::UTF8ToUTF16(row.url().spec()) + u' ' +
        ReadableAddress(row.url()));
    const bool is_plain = std::ranges::all_of(text, IsPlain);
    return std::ranges::all_of(words_, [&](const Word& word) {
      if (text.find(word.text) != std::u16string::npos)
        return true;
      return !(is_plain && word.is_plain) &&
             word.without_accents->Search(text, nullptr, nullptr);
    });
  }

 private:
  struct Word {
    std::u16string text;
    bool is_plain;
    std::unique_ptr<base::i18n::FixedPatternStringSearchIgnoringCaseAndAccents>
        without_accents;
  };

  // Only for an address that is written in another way than people read it.
  static std::u16string ReadableAddress(const GURL& url) {
    const std::string& address = url.spec();
    if (address.find('%') == std::string::npos &&
        address.find("xn--") == std::string::npos) {
      return {};
    }
    return url_formatter::FormatUrl(
        url, url_formatter::kFormatUrlOmitNothing, base::UnescapeRule::SPACES,
        nullptr, nullptr, nullptr);
  }

  std::vector<Word> words_;
};

// The pages with the words of this website. Null if stopped meanwhile.
std::optional<Pages> FindPages(
    history::HistoryDatabase& database,
    const DaysQuery& query,
    base::Time& last_visit,
    const base::RepeatingCallback<bool()>& is_stopped) {
  WordSearch words(query.search);
  Pages pages;
  history::URLDatabase::URLEnumerator addresses;
  if (!database.InitURLEnumeratorForEverything(&addresses))
    return pages;
  history::URLRow row;
  for (int read = 1; addresses.GetNextURL(&row); ++read) {
    if (read % kAddressesOfOneRead == 0 && is_stopped.Run())
      return std::nullopt;
    if ((!query.website.empty() && WebsiteOf(row.url()) != query.website) ||
        !words.IsIn(row)) {
      continue;
    }
    last_visit = std::max(last_visit, row.last_visit());
    pages.emplace(row.id(), Page{row.url(), row.title()});
  }
  return pages;
}

struct WholeDays {
  history::VisitVector visits;
  bool has_older = false;
};

// Reads up to the end of a day, so that the next read can start with another
// day. Then no visit is left out and no address comes twice for one day.
WholeDays ReadWholeDays(history::HistoryDatabase& database,
                        base::Time after,
                        base::Time before) {
  history::QueryOptions options;
  options.begin_time = after;
  options.end_time = before;
  options.max_count = kVisitsOfOneRead;
  options.duplicate_policy = history::QueryOptions::REMOVE_DUPLICATES_PER_DAY;
  options.policy_for_404_visits = history::VisitQuery404sPolicy::kExclude404s;
  WholeDays days;
  days.has_older = database.GetVisibleVisitsInRange(options, &days.visits);
  if (!days.has_older)
    return days;

  const base::Time midnight = days.visits.back().visit_time.LocalMidnight();
  const auto last_day =
      std::ranges::find_if(days.visits, [midnight](const auto& visit) {
        return visit.visit_time.LocalMidnight() == midnight;
      });
  options.begin_time = std::max(after, midnight);
  options.end_time = last_day->visit_time + base::Microseconds(1);
  options.max_count = 0;
  history::VisitVector whole_day;
  database.GetVisibleVisitsInRange(options, &whole_day);
  days.visits.erase(last_day, days.visits.end());
  days.visits.insert(days.visits.end(), whole_day.begin(), whole_day.end());
  return days;
}

// What to read for a question.
struct Selection {
  // Every page that was asked for, or the ones that are already known.
  Pages pages;
  bool is_filtered = false;
  base::Time before;
};

// Null if stopped meanwhile.
std::optional<Selection> Select(
    history::HistoryDatabase& database,
    const DaysQuery& query,
    const base::RepeatingCallback<bool()>& is_stopped) {
  Selection selection;
  selection.before = query.before.is_null() ? base::Time::Max() : query.before;
  selection.is_filtered = !query.search.empty() || !query.website.empty();
  if (!selection.is_filtered)
    return selection;
  base::Time last_visit;
  std::optional<Pages> found =
      FindPages(database, query, last_visit, is_stopped);
  if (!found)
    return std::nullopt;
  selection.pages = std::move(*found);
  selection.before =
      std::min(selection.before, last_visit + base::Microseconds(1));
  return selection;
}

// The page of a visit, or null if it is not one that was asked for.
const Page* PageOf(const history::VisitRow& visit,
                   history::HistoryDatabase& database,
                   bool is_filtered,
                   Pages& pages) {
  const auto known = pages.find(visit.url_id);
  if (known != pages.end())
    return &known->second;
  history::URLRow row;
  if (is_filtered || !database.GetURLRow(visit.url_id, &row))
    return nullptr;
  return &pages.emplace(visit.url_id, Page{row.url(), row.title()})
              .first->second;
}

}  // namespace

std::string WebsiteOf(const GURL& url) {
  const std::string host = base::ToLowerASCII(url.GetHost());
  return std::string(base::RemovePrefix(host, "www.").value_or(host));
}

std::vector<GURL> AddressesOfWebsite(history::HistoryDatabase& database,
                                     const std::string& website) {
  std::vector<GURL> found;
  history::URLDatabase::URLEnumerator addresses;
  if (!database.InitURLEnumeratorForEverything(&addresses))
    return found;
  history::URLRow row;
  while (addresses.GetNextURL(&row)) {
    if (WebsiteOf(row.url()) == website)
      found.push_back(row.url());
  }
  return found;
}

std::optional<Days> ReadDays(
    history::HistoryDatabase& database,
    const DaysQuery& query,
    const base::RepeatingCallback<bool()>& is_stopped) {
  Days days;
  if (!database.GetStartDate(&days.oldest)) {
    days.oldest = base::Time();
    return days;
  }

  std::optional<Selection> selection = Select(database, query, is_stopped);
  if (!selection)
    return std::nullopt;
  if (selection->is_filtered && selection->pages.empty())
    return days;

  base::Time before = selection->before;
  while (true) {
    if (is_stopped.Run())
      return std::nullopt;
    const WholeDays read = ReadWholeDays(database, query.after, before);
    for (const history::VisitRow& visit : read.visits) {
      if (const Page* page = PageOf(visit, database, selection->is_filtered,
                                    selection->pages))
        days.visits.push_back({page->url, page->title, visit.visit_time});
    }
    if (!read.has_older)
      return days;
    before = read.visits.back().visit_time.LocalMidnight();
    if (days.visits.size() >= query.enough_visits) {
      days.next_before = before;
      return days;
    }
  }
}

std::optional<std::vector<DayWithPages>> CountDays(
    history::HistoryDatabase& database,
    const DaysQuery& query,
    const base::RepeatingCallback<bool()>& is_stopped) {
  const std::optional<Selection> selection =
      Select(database, query, is_stopped);
  if (!selection)
    return std::nullopt;
  std::vector<DayWithPages> days;
  if (selection->is_filtered && selection->pages.empty())
    return days;

  base::Time before = selection->before;
  while (true) {
    if (is_stopped.Run())
      return std::nullopt;
    const WholeDays read = ReadWholeDays(database, query.after, before);
    for (const history::VisitRow& visit : read.visits) {
      if (selection->is_filtered && !selection->pages.contains(visit.url_id))
        continue;
      if (days.empty() || visit.visit_time < days.back().midnight)
        days.push_back({visit.visit_time.LocalMidnight()});
      ++days.back().pages;
    }
    if (!read.has_older)
      return days;
    before = read.visits.back().visit_time.LocalMidnight();
  }
}

}  // namespace shaar_history
