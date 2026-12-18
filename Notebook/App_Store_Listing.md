# Mac App Store listing

Shaar's App Store Connect record is the macOS app for `com.arcusis.browser`, version 1.0. `marketing/appstore/listing.json` holds everything the listing says, and `scripts/appstore_listing.py` writes it to App Store Connect through the App Store Connect API with the same key variables as [[Releasing]] (`SHAAR_ASC_KEY_ID`, `SHAAR_ASC_ISSUER_ID`, `AuthKey_<id>.p8`).

```sh
.venv/bin/python scripts/appstore_listing.py status   # read-only: version state, media counts, availability drift
.venv/bin/python scripts/appstore_listing.py apply    # text, URLs, category, age rating, price, availability
.venv/bin/python scripts/appstore_listing.py media --screenshots <dir> --preview <mp4> [--locale he]
.venv/bin/python scripts/appstore_listing.py preview --preview <mp4> [--locale he]   # replace one app preview
```

English (`en-US`) is the primary locale. `localizations` adds other locales, today Hebrew (`he`), with their own subtitle, promotional text, description and keywords; `apply` creates a missing localization. The Hebrew text follows [[Hebrew_Glossary]] and is written for Hebrew readers, not translated line by line. Until a locale has its own screenshots and app preview, App Store Connect shows the primary locale's media.

`apply` edits the app info record in an editable state (not the read-only live one) and sends `availableInNewTerritories` by creating the app availability record, since a territory entry cannot carry it. `status` is read-only. It ends with a `territories:` line (how many territories are on and off, which are off, and `availableInNewTerritories`) and an `availability:` line that lists every difference between App Store Connect and `listing.json`, including an excluded code App Store Connect does not have, or says they match. On 2026-12-18 it printed `territories: 174 available, 1 unavailable (CHN); availableInNewTerritories True` and `availability: matches listing.json`, so `apply` has nothing to send for availability. The create call itself only runs when `availableInNewTerritories` changes and has not been sent to the live API.

Change the listing by editing `listing.json` and running `apply`; edits made only in App Store Connect are overwritten on the next `apply`. `media` checks both sets first and refuses if either already has assets, before uploading anything. `preview` deletes a locale's app preview and uploads the replacement. Both need an editable version: while a version waits for review, remove it from review first. The script signs its token with `cryptography`, which the repository `.venv` provides; the system `python3` lacks it.

## Decisions

- Category Productivity, price free, copyright Arcusis LTD.
- Age rating: no restricted content, unrestricted web access declared, as for any browser.
- Available in all territories and new ones, except China mainland, which needs a security assessment and an AI-generated content declaration first.
- App privacy: Data Not Collected, matching the website privacy page at `/privacy/` (see [[Legal_Hub]]); the EULA is Apple's Standard EULA because the listing sets no custom one. The API does not cover app privacy; it was published in App Store Connect.
- The listing, screenshots and preview omit extensions. App Store extension distribution policy is tracked in [#3827](https://github.com/arcusis/shaar/issues/3827).

## Media

- Ten screenshots at 2880 x 1800 from `marketing/appstore/build.sh` (display type `APP_DESKTOP`).
- One 30-second app preview at 1920 x 1080 from `marketing/app-preview/` (preview type `DESKTOP`), poster frame at 5 seconds. `marketing/app-preview/poster.py` reads that frame from `media.appPreview.frameTimeCode` in `listing.json` (frame 150 at 30 fps), so `deliver.sh` exports and `verify.py` checks the same poster App Store Connect shows. Apple only accepts real app footage.
- Every shot in the preview is a crop of a frame the hidden probe captured from the app. The edit may move the camera over a capture, blur it behind a real panel, or mark a click, but it never builds UI the app did not show. The probe never orders floating windows, so Picture in Picture is not in the preview ([#3844](https://github.com/arcusis/shaar/issues/3844)): 0:22 to 0:24.5 shows the meeting tab instead, under the Meetings caption.
- The Hebrew narration has no Picture in Picture line. The takes for the version delivered in December 2026 were no longer on disk, so that mix replaced 21.4 to 23.55 seconds of the delivered Hebrew mix with the approved music bed at the same level. `hebrew_mix.py` with new takes produces the same timeline.

## Submission

- Version 1.0 was submitted with build 9 from the App Store package in [[Engine_MAS_Build]] and the "Mac App Store package" section of [[Releasing]].
- iCloud Keychain passkeys need Apple's browser public-key-credential entitlement. The current App Store signing script omits that entitlement, so 1.0 ships without passkeys.
- [[Export_Compliance]] records the declaration used by the App Store package script and the encryption inventory.
