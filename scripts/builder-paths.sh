# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# shellcheck shell=bash
# Sourced by bundle-app.sh, release.sh and release-appstore.sh.
# A path under the builder's home folder reveals their user name to everyone who installs Shaar.

# strip_debug_symbols <program>: they name the folder of every object file that was linked.
strip_debug_symbols() {
  strip -S "$1"
}

# files_naming <grep arguments>: no match is fine, an error of grep is not.
files_naming() {
  /usr/bin/grep -rla "$@" || (($? == 1))
}

# assert_no_builder_paths <app> reads whole files. The tool strings skips the symbol table of a program.
# It refuses the home folder of the builder and every folder below /Users. The published files of the
# Vue DevTools name folders of their own maintainer.
assert_no_builder_paths() {
  local app="$1" files
  if files=$(files_naming -F "$HOME/" "$app" \
    && files_naming -E --exclude-dir=vue '/Users/[[:alnum:]._-]+/' "$app") && [[ -z "$files" ]]; then
    return 0
  fi
  echo "error: a file in $app names a folder of the builder, or could not be read:" >&2
  sort -u <<< "$files" >&2
  return 1
}
