#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Proves, on a shipping-shaped bundle, that pages cannot navigate to file:, chrome:, devtools: or
# javascript: URLs and that a closed private window leaves no browsing data on disk.
#
# Builds the hidden verification harness in the release configuration, signs a copy with the
# signing steps release.sh uses for Shaar.app (inside out, hardened runtime, release entitlements),
# then checks the embedded engine against the pin and runs the probes and a post-exit disk audit
# with scripts/shipping_isolation.py. The receipt it writes is what
# `release.sh --upload --isolation-receipt` requires. Run it on the probe host from a clean checkout
# of the commit being released:
#   bash scripts/prove-shipping-isolation.sh [--receipt <path>]
# SIGN_IDENTITY defaults to "-" (ad hoc) for hosts without the Developer ID certificate. An ad hoc
# signature has no Team ID, so that bundle also turns off library validation; see release-signing.sh.
# Process: Notebook/Verification/Shipping_Isolation_Proof.md.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo 'Usage: prove-shipping-isolation.sh [--receipt <path>]' >&2
  exit 2
}
receipt=build/isolation-proof/receipt.json
while (($#)); do
  case "$1" in
    --receipt)
      if (($# < 2)) || [[ "$2" == --* ]]; then usage; fi
      receipt="$2"
      shift 2
      ;;
    *) usage ;;
  esac
done
python="${PYTHON:-.venv/bin/python}"
if [[ ! -x "$python" ]]; then
  echo "error: $python not found; create .venv as described in Notebook/Architecture/Build_And_Run.md." >&2
  exit 1
fi
# The receipt names one commit, so the bundle must be built from exactly that source.
if [[ -n "$(git status --porcelain)" ]]; then
  echo 'error: the checkout has local changes; prove a clean checkout of the release commit.' >&2
  exit 1
fi
# These switch bundle-app.sh to another engine and bundle path, while the receipt names the pinned
# engine and the Developer ID bundle.
for variable in SHAAR_TEST_SHAAR_ENGINE SHAAR_DISTRIBUTION; do
  if [[ -n ${!variable:-} ]]; then
    echo "error: unset $variable; the proof builds the Developer ID bundle with the pinned engine." >&2
    exit 1
  fi
done
commit=$(git rev-parse HEAD)
source scripts/engine-signing.sh
source scripts/release-signing.sh
sign_identity=${SIGN_IDENTITY:--}
team_id=-
[[ $sign_identity == - ]] || team_id=${TEAM_ID:-F9Z784RA6D}
widevine=false
out=build/isolation-proof
app="$out/Shaar Verification.app"
entitlements_dir="$out/entitlements"

echo '==> Building the verification harness in the release configuration'
# Always the mock keychain: an ad hoc app reading the login keychain shows a permission prompt, and
# the proof must stay hidden. The receipt records it.
bash scripts/bundle-app.sh --configuration release --with-engine --verification --mock-keychain
rm -rf "$app" "$entitlements_dir"
mkdir -p "$entitlements_dir"
ditto "build/Shaar Verification.app" "$app"

echo '==> Signing it like the release: inside out, hardened runtime, release entitlements'
upstream_engine=$(bash scripts/fetch-engine.sh)
sign_release_nested_code "$app"
app_entitlements="$entitlements_dir/Shaar.plist"
cp Resources/Signing/Shaar.entitlements "$app_entitlements"
allow_adhoc_libraries "$app_entitlements"
sign --entitlements "$app_entitlements" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
assert_release_signed "$app" "$team_id" || {
  echo 'error: not all bundled code carries the release signature shape.' >&2
  exit 1
}

echo '==> Running the hidden probes and the post-exit disk audit'
"$python" scripts/shipping_isolation.py run --app "$app" --receipt "$receipt" \
  --commit "$commit" --pinned-engine "$upstream_engine"
