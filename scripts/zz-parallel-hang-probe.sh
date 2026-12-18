#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Temporary: reproduce the parallel Swift Testing hang on a hosted runner and sample it.
set -u
out=build/hang-probe
mkdir -p "$out"
skips=(--skip BrowserWindowSidebarTests.openingPaneCommandMakesSearchFieldFirstResponderOffscreen
  --skip 'selectedFavoriteValidationScalesWithFavoritePages|favoritePageValidationScalesWithFavoritePagesAndSpaces|dropSlotLookupAvoidsPerTargetSiblingMaterialization'
  --skip Benchmark)
status=0
for iteration in 1 2 3; do
  log="$out/run-$iteration.log"
  swift test --skip-build --scratch-path .build --jobs 3 --force-resolved-versions --enable-code-coverage \
    "${skips[@]}" > "$log" 2>&1 &
  runner=$!
  last=-1; idle=0
  while kill -0 "$runner" 2>/dev/null; do
    sleep 10
    done_count=$(grep -cE "passed after|failed after|skipped" "$log" || true)
    if [[ "$done_count" == "$last" ]]; then idle=$((idle + 10)); else idle=0; last=$done_count; fi
    if (( idle >= 120 )); then
      echo "Iteration $iteration: no progress for ${idle}s at $done_count finished tests"
      pgrep -fl "xctest|swiftpm-testing-helper|swift-test" | tee "$out/ps-$iteration.txt"
      for pid in $(pgrep -f "ArcusisBrowserPackageTests.xctest"); do
        echo "Sampling $pid"
        sample "$pid" 5 -file "$out/sample-$iteration-$pid.txt" || true
        echo "Killing exact PID $pid"
        kill -9 "$pid" || true
      done
      status=1
      break
    fi
  done
  wait "$runner"; code=$?
  tail -5 "$log"
  echo "Iteration $iteration exit $code"
  if (( status )); then break; fi
done
for file in "$out"/sample-*.txt; do
  [[ -f "$file" ]] || continue
  echo "===== $file"; cat "$file"
done
exit "$status"
