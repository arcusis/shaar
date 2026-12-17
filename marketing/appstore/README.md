# Shaar for Mac — App Store stills

Run `bash marketing/appstore/build.sh` at the repository root on Apple silicon. Requires Xcode with Swift 6.2+, Python 3 with venv, OpenSSL 3, librsvg, ImageMagick 7, Tesseract with English data, and access to the pinned engine.

Edit the ten ordered rows in `copy.json`. Each contains the feature name, headline and supporting copy. Favorites also includes three profile captions. The opening headline supplies the banner and social card. The Inspector excerpt comes directly from Copy for AI.

The build creates a local venv, builds the website locally, and uses its committed Arcusis Sans file and locked Geist Mono package for typography. It renders the website horizon and logo from source. On first run it extracts committed sources into an isolated directory, substitutes the marketing verification fixture there and builds the App Store variant. It checks the verification identity, then runs disposable English and Hebrew profiles with hidden presentation.

`orbit.py` supplies original Field Notes pages on the Orbit fixture origin. A temporary certificate and HTTPS endpoint apply only to the test engine. The endpoint refuses other destinations and forwards no requests. No machine DNS, proxy or trust settings change. Split capture selects each pane in turn, then uses the unmodified viewport images at their native frames. Inspector uses a separate pasteboard. The renderer excerpts the exported Markdown without the temporary screenshot path. Private browsing uses the repository’s native capture.

AppKit and Core Image on Metal produce opaque RGB PNGs in ignored `output/`. Choose one resolution and upload only 01–10 in order. See [Apple’s screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/).

Subsequent runs reuse captures. Use `RECAPTURE=1 bash marketing/appstore/build.sh` to refresh. Review the contact sheet and 1280×800 files after recapture. Check split panes, selected heading, profile labels, toolbar edges, site permissions and the bottom of the private window. OCR cannot detect unwanted icons.

For the Hebrew listing, run `bash marketing/appstore/build.sh --locale he`.
Edit `copy.he.json` for captions. The Hebrew run uses its own `output-he/`,
including a hidden private window, and checks the downloaded Heebo font
([SIL Open Font License](https://github.com/google/fonts/blob/main/ofl/heebo/OFL.txt)).
Omitting the flag retains the English workflow.
