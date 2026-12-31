#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

set -euo pipefail
probe="$RUNNER_TEMP/StoreCheck"
id=$(uuidgen)
"$probe" seed "$id" | tee control.txt
grep -Eq '^control files [1-9][0-9]* markers [1-9]' control.txt
"$probe" remove "$id" | tee -a control.txt
"$probe" check "$id" | tee -a control.txt
grep -E '^(control|immediate|after30|restart|reopen|attempts|listed) ' control.txt > counts.txt
for round in {1..30}; do
  id=$(uuidgen)
  echo "round $round" | tee -a counts.txt
  "$probe" round "$id" | tee round.txt
  if ! grep -qx 'reopen 0' round.txt || ! grep -qx 'immediate files 0 markers 0' round.txt; then
    "$probe" check "$id" | tee -a round.txt
  fi
  grep -E '^(immediate|attempts|listed|reopen|failure|failure30|restart) ' round.txt >> counts.txt
done
awk 'BEGIN { print "round,event,value,markers" }
  $1 == "round" { round = $2; next }
  NF == 2 { print (round+0) "," $1 "," $2 ","; next }
  NF == 5 { print (round+0) "," $1 "," $3 "," $5 }' counts.txt > counts.csv
