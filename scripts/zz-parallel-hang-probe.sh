#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Temporary: run the CI unit stage with a parallel main pass on a hosted runner and sample a hang.
set -u
out=build/hang-probe
mkdir -p "$out"
sed 's/SwiftPass("tests", "suite-", \[SERIAL_RUN, /SwiftPass("tests", "suite-", [/' scripts/ci-stage.py > scripts/ci-stage-probe.py
grep -n 'SwiftPass("tests"' scripts/ci-stage-probe.py
status=0
for iteration in 1 2 3; do
  rm -rf build/ci/unit
  .venv/bin/python scripts/ci-stage-probe.py unit > "$out/stage-$iteration.log" 2>&1 &
  runner=$!
  last=-1; idle=0
  while kill -0 "$runner" 2>/dev/null; do
    sleep 10
    log=build/ci/unit/tests.log
    [[ -f "$log" ]] || continue
    done_count=$(grep -cE "passed after|failed after|skipped" "$log" || true)
    if [[ "$done_count" == "$last" ]]; then idle=$((idle + 10)); else idle=0; last=$done_count; fi
    if (( idle >= 120 )); then
      echo "Iteration $iteration: no progress for ${idle}s at $done_count finished tests"
      cp "$log" "$out/tests-$iteration.log"
      pgrep -fl "xctest|swiftpm-testing-helper|swift-test" | tee "$out/ps-$iteration.txt"
      for pid in $(pgrep -f "ArcusisBrowserPackageTests"); do
        echo "Sampling $pid"
        sample "$pid" 5 -file "$out/sample-$iteration-$pid.txt" || true
      done
      for pid in $(pgrep -f "ArcusisBrowserPackageTests"); do
        echo "Killing exact PID $pid"
        kill -9 "$pid" || true
      done
      status=1
      break
    fi
  done
  wait "$runner"; code=$?
  cp build/ci/unit/tests.log "$out/tests-$iteration.log" 2>/dev/null || true
  grep -E "Test run with|Executed [0-9]+ tests" "$out/tests-$iteration.log" | tail -3
  echo "Iteration $iteration exit $code"
  if (( status )); then break; fi
done
for file in "$out"/sample-*.txt; do
  [[ -f "$file" ]] || continue
  echo "===== $file"; cat "$file"
done
exit "$status"
