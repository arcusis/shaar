#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Source before running a generator. Keep captures separate across locales.
export SHAAR_MARKETING_LOCALE=en
out=output
if [[ ${1:-} == --locale ]]; then
  case ${2:-} in
    he) export SHAAR_MARKETING_LOCALE=he; out=output-he ;;
    en) ;;
    *) echo "Expected --locale en|he" >&2; exit 2 ;;
  esac
  shift 2
fi
mkdir -p "$out"
if [[ $SHAAR_MARKETING_LOCALE == he ]]; then
  # Heebo variable, SIL Open Font License 1.1 (Google Fonts).
  font="$out/heebo.ttf"
  if [[ ! -s $font ]]; then
    curl -fsSL 'https://raw.githubusercontent.com/google/fonts/main/ofl/heebo/Heebo%5Bwght%5D.ttf' -o "$font"
  fi
  echo "18f930b583fa8fe6b40b2f8263b7ac6afbac07adc91a12467874e7467d3ace30  $font" | shasum -a 256 -c -
fi
