# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# shellcheck shell=bash
# Sourced by bundle-app.sh, release.sh and release-appstore.sh so all sign the Chromium framework in one order.
# sign_engine_framework <framework> <command> runs `<command> <path>` for each library, then
# each helper app or executable, then the framework itself: inside out.
sign_engine_framework() {
  local framework="$1" sign="$2" item
  for item in "$framework"/Versions/Current/Libraries/*.dylib; do
    "$sign" "$item"
  done
  for item in "$framework"/Versions/Current/Helpers/*; do
    if [[ -d "$item" && "$item" == *.app ]] || [[ -f "$item" && -x "$item" ]]; then
      "$sign" "$item"
    fi
  done
  "$sign" "$framework"
}

# Chromium's GPU and renderer helpers need com.apple.security.cs.allow-jit under the hardened
# runtime. Grant each helper exactly what the pinned upstream signature grants it.
needs_jit() {
  case "$(basename "$1")" in
    *"Renderer).app"|*"GPU).app") return 0 ;;
    *) return 1 ;;
  esac
}
