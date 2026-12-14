# Mac App Store listing

Shaar's App Store Connect record is the macOS app for `com.arcusis.browser`, version 1.0. `marketing/appstore/listing.json` holds everything the listing says, and `scripts/appstore_listing.py` writes it to App Store Connect through the App Store Connect API with the same key variables as [[Releasing]] (`SHAAR_ASC_KEY_ID`, `SHAAR_ASC_ISSUER_ID`, `AuthKey_<id>.p8`).

```sh
python3 scripts/appstore_listing.py status   # version state and media counts
python3 scripts/appstore_listing.py apply    # text, URLs, category, age rating, price, availability
python3 scripts/appstore_listing.py media --screenshots <dir> --preview <mp4> [--locale he]
```

English (`en-US`) is the primary locale. `localizations` adds other locales, today Hebrew (`he`), with their own subtitle, promotional text, description and keywords; `apply` creates a missing localization. The Hebrew text follows [[Hebrew_Glossary]] and is written for Hebrew readers, not translated line by line. Until a locale has its own screenshots and app preview, App Store Connect shows the primary locale's media.

Change the listing by editing `listing.json` and running `apply`; edits made only in App Store Connect are overwritten on the next `apply`. `media` refuses to add to a screenshot or preview set that already has assets: remove them in App Store Connect first.

## Decisions

- Category Productivity, price free, copyright Arcusis LTD.
- Age rating: no restricted content, unrestricted web access declared, as for any browser.
- Available in all territories and new ones, except China mainland, which needs a security assessment and an AI-generated content declaration first.
- App privacy: Data Not Collected, matching the website privacy page. The API does not cover app privacy; it was published in App Store Connect.
- No extensions in the listing, screenshots or preview: the App Store build has no extension installs ([[Shared_Extension_Home]]).

## Media

- Ten screenshots at 2880 x 1800 from `marketing/appstore/build.sh` (display type `APP_DESKTOP`).
- One 30-second app preview at 1920 x 1080 from `marketing/app-preview/` (preview type `DESKTOP`), poster frame at 5 seconds. Apple only accepts real app footage.

## Open before submission

- A build: the App Store engine and package work in [[Engine_MAS_Build]] and the "Mac App Store package" section of [[Releasing]].
- Passkeys need Apple's browser passkey entitlement; until Apple grants it, the build ships without passkey support.
- Export compliance is answered per build when it is uploaded.
