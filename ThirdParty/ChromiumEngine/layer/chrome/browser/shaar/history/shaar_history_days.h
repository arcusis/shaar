// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_HISTORY_SHAAR_HISTORY_DAYS_H_
#define CHROME_BROWSER_SHAAR_HISTORY_SHAAR_HISTORY_DAYS_H_

#include <cstddef>
#include <optional>
#include <string>
#include <vector>

#include "base/functional/callback.h"
#include "base/time/time.h"
#include "url/gurl.h"

namespace history {
class HistoryDatabase;
}

namespace shaar_history {

struct DaysQuery {
  // From `after` until just before `before`. A null time is no limit.
  base::Time after;
  base::Time before;
  // Every word has to be in the title or the address.
  std::u16string search;
  // A host in lower case and without "www.", or empty for all websites.
  std::string website;
  // The answer ends with the day in which it reaches this number.
  size_t enough_visits = 500;
};

struct VisitOfDay {
  GURL url;
  std::u16string title;
  base::Time time;
};

struct Days {
  // Each address once for each day, with its last visit on it. Newest first.
  std::vector<VisitOfDay> visits;
  // Where the next question goes on, if there can be older visits.
  std::optional<base::Time> next_before;
  // The first visit of the whole history. Null if there is none.
  base::Time oldest;
};

struct DayWithPages {
  base::Time midnight;
  // Each address once, so as many as `ReadDays` lists for the day.
  int pages = 0;
};

// Both run on the sequence of the database, and are null if `is_stopped` says
// so meanwhile.
std::optional<Days> ReadDays(history::HistoryDatabase& database,
                             const DaysQuery& query,
                             const base::RepeatingCallback<bool()>& is_stopped);

// The days with visits, newest first. Counts all that were asked for, whatever
// `enough_visits` says.
std::optional<std::vector<DayWithPages>> CountDays(
    history::HistoryDatabase& database,
    const DaysQuery& query,
    const base::RepeatingCallback<bool()>& is_stopped);

// Every address of the website, for deleting it.
std::vector<GURL> AddressesOfWebsite(history::HistoryDatabase& database,
                                     const std::string& website);

// The host in lower case and without "www.". Empty for an address without one.
std::string WebsiteOf(const GURL& url);

}  // namespace shaar_history

#endif  // CHROME_BROWSER_SHAAR_HISTORY_SHAAR_HISTORY_DAYS_H_
