#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep Shaar's Mac App Store listing in App Store Connect in sync with the repository.

marketing/appstore/listing.json is the source of truth for the listing text, age rating,
price and availability. The App Store Connect API key comes from the environment, as for
release-appstore.sh: SHAAR_ASC_KEY_ID, SHAAR_ASC_ISSUER_ID and AuthKey_<id>.p8 in
SHAAR_ASC_PRIVATE_KEYS_DIR or ~/.appstoreconnect/private_keys.

  .venv/bin/python scripts/appstore_listing.py status    # read-only, includes availability drift
  .venv/bin/python scripts/appstore_listing.py apply
  .venv/bin/python scripts/appstore_listing.py media --screenshots <dir> --preview <mp4> [--locale he]
  .venv/bin/python scripts/appstore_listing.py preview --preview <mp4> [--locale he]

`apply` overwrites the listing fields with the file. `media` uploads 2880 x 1800 screenshots
and one app preview and refuses to add to a set that already has assets. `preview` replaces
the app preview of one locale. Both need a version App Store Connect still lets you edit.
The token needs `cryptography`, which the repository .venv provides.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LISTING = ROOT / "marketing" / "appstore" / "listing.json"
API = "https://api.appstoreconnect.apple.com"
FREQUENCY_FIELDS = (
    "alcoholTobaccoOrDrugUseOrReferences", "contests", "gamblingSimulated", "gunsOrOtherWeapons",
    "horrorOrFearThemes", "matureOrSuggestiveThemes", "medicalOrTreatmentInformation",
    "profanityOrCrudeHumor", "sexualContentGraphicAndNudity", "sexualContentOrNudity",
    "violenceCartoonOrFantasy", "violenceRealistic", "violenceRealisticProlongedGraphicOrSadistic",
)
BOOLEAN_FIELDS = (
    "advertising", "ageAssurance", "datingAndRelationships", "gambling", "healthOrWellnessTopics",
    "lootBox", "messagingAndChat", "parentalControls", "sharedLocation", "socialMedia",
    "socialMediaAgeRestricted", "userGeneratedContent",
)
EDITABLE_STATES = ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED")
TEXT_LIMITS = {"promotionalText": 170, "description": 4000, "keywords": 100}


def check_limits(version_text: dict, info_text: dict, locale: str) -> None:
    for field, limit in TEXT_LIMITS.items():
        if len(version_text[field]) > limit:
            raise ValueError(f"{locale} {field} is longer than {limit} characters")
    if len(info_text["subtitle"]) > 30:
        raise ValueError(f"{locale} subtitle is longer than 30 characters")


def load_listing(path: Path = LISTING) -> dict:
    listing = json.loads(path.read_text(encoding="utf-8"))
    check_limits(listing["version"], listing["appInfo"], listing["app"]["locale"])
    for locale, texts in listing.get("localizations", {}).items():
        check_limits(texts["version"], texts["appInfo"], locale)
    return listing


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def make_token(key_id: str, issuer: str, private_key_pem: bytes, now: int | None = None) -> str:
    """Build the ES256 JSON Web Token that App Store Connect accepts for 20 minutes."""
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec, utils

    now = int(time.time()) if now is None else now
    header = b64url(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"}).encode())
    claims = b64url(json.dumps({"iss": issuer, "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"}).encode())
    signing_input = f"{header}.{claims}".encode()
    key = serialization.load_pem_private_key(private_key_pem, password=None)
    r, s = utils.decode_dss_signature(key.sign(signing_input, ec.ECDSA(hashes.SHA256())))
    return f"{header}.{claims}.{b64url(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))}"


class Client:
    def __init__(self) -> None:
        key_id = os.environ.get("SHAAR_ASC_KEY_ID", "")
        self.issuer = os.environ.get("SHAAR_ASC_ISSUER_ID", "")
        if not key_id or not self.issuer:
            sys.exit("error: set SHAAR_ASC_KEY_ID and SHAAR_ASC_ISSUER_ID (App Store Connect API key).")
        folder = Path(os.environ.get("SHAAR_ASC_PRIVATE_KEYS_DIR", Path.home() / ".appstoreconnect" / "private_keys"))
        key_file = folder / f"AuthKey_{key_id}.p8"
        if not key_file.is_file():
            sys.exit(f"error: AuthKey_{key_id}.p8 not found in the private keys folder.")
        self.key_id, self.key = key_id, key_file.read_bytes()

    def call(self, method: str, path: str, body: dict | None = None) -> dict:
        url = path if path.startswith("http") else API + path
        request = urllib.request.Request(url, method=method, data=json.dumps(body).encode() if body else None)
        request.add_header("Authorization", f"Bearer {make_token(self.key_id, self.issuer, self.key)}")
        request.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(request, timeout=120) as response:
                raw = response.read()
        except urllib.error.HTTPError as error:
            sys.exit(f"error: {method} {path} returned {error.code}: {error.read().decode()[:600]}")
        return json.loads(raw) if raw else {}

    def patch(self, kind: str, ident: str, attributes: dict) -> None:
        self.call("PATCH", f"/v1/{kind}/{ident}", {"data": {"type": kind, "id": ident, "attributes": attributes}})


def editable_version(client: Client, app_id: str) -> dict:
    for version in client.call("GET", f"/v1/apps/{app_id}/appStoreVersions")["data"]:
        if version["attributes"]["platform"] == "MAC_OS" and version["attributes"]["appStoreState"] in EDITABLE_STATES:
            return version
    sys.exit("error: no editable macOS App Store version.")


def editable_app_info(client: Client, app_id: str) -> dict:
    """The app info record being edited. Once a version is live, the app also has a read-only live record."""
    for info in client.call("GET", f"/v1/apps/{app_id}/appInfos")["data"]:
        attributes = info["attributes"]
        if (attributes.get("state") or attributes.get("appStoreState")) in EDITABLE_STATES:
            return info
    sys.exit("error: no editable App Store app info record.")


def localization(client: Client, path: str, locale: str) -> dict:
    for item in client.call("GET", path)["data"]:
        if item["attributes"]["locale"] == locale:
            return item
    sys.exit(f"error: no {locale} localization at {path}.")


def upsert_localization(client: Client, kind: str, parent_rel: str, parent_type: str, parent_id: str,
                        locale: str, attributes: dict) -> None:
    """Update the parent's localization for a locale, or create it with the given attributes."""
    for item in client.call("GET", f"/v1/{parent_type}/{parent_id}/{kind}")["data"]:
        if item["attributes"]["locale"] == locale:
            client.patch(kind, item["id"], attributes)
            return
    client.call("POST", f"/v1/{kind}", {"data": {"type": kind, "attributes": {"locale": locale, **attributes},
        "relationships": {parent_rel: {"data": {"type": parent_type, "id": parent_id}}}}})


def all_pages(client: Client, path: str) -> list[dict]:
    items: list[dict] = []
    while path:
        page = client.call("GET", path)
        items += page["data"]
        path = page.get("links", {}).get("next")
    return items


def apply_listing(client: Client, listing: dict) -> None:
    app, version_text, info_text = listing["app"], listing["version"], listing["appInfo"]
    version = editable_version(client, app["appleId"])
    client.patch("appStoreVersions", version["id"], {"copyright": version_text["copyright"]})
    loc = localization(client, f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations", app["locale"])
    client.patch("appStoreVersionLocalizations", loc["id"], {k: v for k, v in version_text.items() if k != "copyright"})

    info = editable_app_info(client, app["appleId"])
    info_loc = localization(client, f"/v1/appInfos/{info['id']}/appInfoLocalizations", app["locale"])
    client.patch("appInfoLocalizations", info_loc["id"],
                 {"subtitle": info_text["subtitle"], "privacyPolicyUrl": info_text["privacyPolicyUrl"]})
    for locale, texts in listing.get("localizations", {}).items():
        upsert_localization(client, "appStoreVersionLocalizations", "appStoreVersion", "appStoreVersions",
                            version["id"], locale, texts["version"])
        upsert_localization(client, "appInfoLocalizations", "appInfo", "appInfos", info["id"], locale,
                            {"name": listing["app"].get("name", "Shaar"), **texts["appInfo"]})
    client.call("PATCH", f"/v1/appInfos/{info['id']}", {"data": {"type": "appInfos", "id": info["id"], "relationships": {
        "primaryCategory": {"data": {"type": "appCategories", "id": info_text["primaryCategory"]}}}}})

    rating = listing["ageRating"]
    declaration = client.call("GET", f"/v1/appInfos/{info['id']}/ageRatingDeclaration")["data"]
    client.patch("ageRatingDeclarations", declaration["id"], {
        **{field: rating["otherContent"] for field in FREQUENCY_FIELDS},
        **{field: False for field in BOOLEAN_FIELDS},
        "unrestrictedWebAccess": rating["unrestrictedWebAccess"],
    })
    apply_price(client, app["appleId"], listing["pricing"])
    apply_availability(client, app["appleId"], listing["availability"])
    print("listing applied")


def apply_price(client: Client, app_id: str, pricing: dict) -> None:
    if pricing["price"] != "free":
        sys.exit("error: only a free price is supported.")
    points = client.call("GET", f"/v1/apps/{app_id}/appPricePoints?filter[territory]={pricing['baseTerritory']}&limit=5")["data"]
    free = next(p for p in points if float(p["attributes"]["customerPrice"]) == 0)
    client.call("POST", "/v1/appPriceSchedules", {
        "data": {"type": "appPriceSchedules", "relationships": {
            "app": {"data": {"type": "apps", "id": app_id}},
            "baseTerritory": {"data": {"type": "territories", "id": pricing["baseTerritory"]}},
            "manualPrices": {"data": [{"type": "appPrices", "id": "${free}"}]}}},
        "included": [{"type": "appPrices", "id": "${free}", "attributes": {"startDate": None},
                      "relationships": {"appPricePoint": {"data": {"type": "appPricePoints", "id": free["id"]}}}}],
    })


def read_availability(client: Client, app_id: str) -> tuple[dict, list[dict]]:
    """The app's availability record and its territory entries."""
    current = client.call("GET", f"/v1/apps/{app_id}/appAvailabilityV2")["data"]
    entries = all_pages(client, f"/v2/appAvailabilities/{current['id']}/territoryAvailabilities?include=territory&limit=200")
    return current, entries


def entry_territory(entry: dict) -> str:
    return entry["relationships"]["territory"]["data"]["id"]


def wanted_territories(entries: list[dict], availability: dict) -> dict[str, bool]:
    excluded = set(availability["excludedTerritories"])
    return {entry_territory(entry): entry_territory(entry) not in excluded for entry in entries}


def availability_drift(current: dict, entries: list[dict], availability: dict) -> list[str]:
    """Each way App Store Connect's availability differs from listing.json, one line per difference."""
    drift = []
    live_for_new = current.get("attributes", {}).get("availableInNewTerritories")
    if live_for_new != availability["availableInNewTerritories"]:
        drift.append(f"availableInNewTerritories is {live_for_new}, listing.json says "
                     f"{availability['availableInNewTerritories']}")
    wanted = wanted_territories(entries, availability)
    for entry in entries:
        territory = entry_territory(entry)
        if entry["attributes"]["available"] != wanted[territory]:
            drift.append(f"{territory} available is {entry['attributes']['available']}, "
                         f"listing.json says {wanted[territory]}")
    for territory in sorted(set(availability["excludedTerritories"]) - wanted.keys()):
        drift.append(f"{territory} is excluded in listing.json but App Store Connect has no such territory")
    return drift


def availability_summary(current: dict, entries: list[dict]) -> str:
    """How many territories App Store Connect has on and off, so a status run shows the live numbers."""
    off = sorted(entry_territory(entry) for entry in entries if not entry["attributes"]["available"])
    live_for_new = current.get("attributes", {}).get("availableInNewTerritories")
    return (f"territories: {len(entries) - len(off)} available, {len(off)} unavailable ({', '.join(off) or 'none'}); "
            f"availableInNewTerritories {live_for_new}")


def apply_availability(client: Client, app_id: str, availability: dict) -> None:
    current, entries = read_availability(client, app_id)
    wanted = wanted_territories(entries, availability)
    if current.get("attributes", {}).get("availableInNewTerritories") != availability["availableInNewTerritories"]:
        # A territory availability cannot change this setting; only a new availability record carries it.
        replace_availability(client, app_id, availability["availableInNewTerritories"], wanted)
        return
    for entry in entries:
        territory = entry_territory(entry)
        if entry["attributes"]["available"] != wanted[territory]:
            client.patch("territoryAvailabilities", entry["id"], {"available": wanted[territory]})


def replace_availability(client: Client, app_id: str, available_in_new_territories: bool, wanted: dict[str, bool]) -> None:
    """Create the app's availability with `availableInNewTerritories` and one entry per territory."""
    client.call("POST", "/v2/appAvailabilities", {
        "data": {"type": "appAvailabilities", "attributes": {"availableInNewTerritories": available_in_new_territories},
                 "relationships": {
                     "app": {"data": {"type": "apps", "id": app_id}},
                     "territoryAvailabilities": {"data": [{"type": "territoryAvailabilities", "id": f"${{{territory}}}"}
                                                          for territory in wanted]}}},
        "included": [{"type": "territoryAvailabilities", "id": f"${{{territory}}}", "attributes": {"available": available},
                      "relationships": {"territory": {"data": {"type": "territories", "id": territory}}}}
                     for territory, available in wanted.items()],
    })


def upload_asset(client: Client, kind: str, set_kind: str, set_id: str, path: Path, extra: dict | None = None) -> str:
    data = path.read_bytes()
    created = client.call("POST", f"/v1/{kind}", {"data": {"type": kind,
        "attributes": {"fileName": path.name, "fileSize": len(data), **(extra or {})},
        "relationships": {set_kind: {"data": {"type": set_kind + "s", "id": set_id}}}}})["data"]
    for operation in created["attributes"]["uploadOperations"]:
        chunk = data[operation["offset"]: operation["offset"] + operation["length"]]
        request = urllib.request.Request(operation["url"], data=chunk, method=operation["method"])
        for header in operation.get("requestHeaders", []):
            request.add_header(header["name"], header["value"])
        urllib.request.urlopen(request, timeout=300).close()
    client.patch(kind, created["id"], {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()})
    return created["id"]


def asset_set(client: Client, loc_id: str, kind: str, attribute: str, value: str) -> str:
    for item in client.call("GET", f"/v1/appStoreVersionLocalizations/{loc_id}/{kind}")["data"]:
        if item["attributes"][attribute] == value:
            return item["id"]
    return client.call("POST", f"/v1/{kind}", {"data": {"type": kind, "attributes": {attribute: value},
        "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": loc_id}}}}})["data"]["id"]


def preview_set(client: Client, listing: dict, locale: str | None) -> str:
    app, media = listing["app"], listing["media"]
    version = editable_version(client, app["appleId"])
    loc = localization(client, f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations", locale or app["locale"])
    return asset_set(client, loc["id"], "appPreviewSets", "previewType", media["appPreview"]["previewType"])


def upload_preview(client: Client, listing: dict, set_id: str, preview: Path) -> None:
    upload_asset(client, "appPreviews", "appPreviewSet", set_id, preview,
                 {"mimeType": "video/mp4", "previewFrameTimeCode": listing["media"]["appPreview"]["frameTimeCode"]})


def upload_media(client: Client, listing: dict, screenshots: Path, preview: Path, locale: str | None = None) -> None:
    app, media = listing["app"], listing["media"]
    version = editable_version(client, app["appleId"])
    loc = localization(client, f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations", locale or app["locale"])
    shots = sorted(screenshots.glob(f"*-{media['screenshots']['size']}.png"))
    if not 1 <= len(shots) <= 10:
        sys.exit(f"error: expected 1 to 10 screenshots named *-{media['screenshots']['size']}.png, found {len(shots)}.")
    shot_set = asset_set(client, loc["id"], "appScreenshotSets", "screenshotDisplayType", media["screenshots"]["displayType"])
    preview_set_id = asset_set(client, loc["id"], "appPreviewSets", "previewType", media["appPreview"]["previewType"])
    # Check both sets before uploading anything, so a refusal never leaves a half-filled locale.
    if client.call("GET", f"/v1/appScreenshotSets/{shot_set}/appScreenshots")["data"]:
        sys.exit("error: the screenshot set already has screenshots; remove them in App Store Connect first.")
    if client.call("GET", f"/v1/appPreviewSets/{preview_set_id}/appPreviews")["data"]:
        sys.exit("error: the app preview set already has a preview; use `preview` to replace it.")
    for shot in shots:
        upload_asset(client, "appScreenshots", "appScreenshotSet", shot_set, shot)
    upload_preview(client, listing, preview_set_id, preview)
    print(f"uploaded {len(shots)} screenshots and 1 app preview; App Store Connect processes them asynchronously")


def replace_preview(client: Client, listing: dict, preview: Path, locale: str | None = None) -> None:
    if not preview.is_file():
        sys.exit(f"error: {preview} is not a file.")
    set_id = preview_set(client, listing, locale)
    for old in client.call("GET", f"/v1/appPreviewSets/{set_id}/appPreviews")["data"]:
        client.call("DELETE", f"/v1/appPreviews/{old['id']}")
    upload_preview(client, listing, set_id, preview)
    print(f"replaced the {locale or listing['app']['locale']} app preview; App Store Connect processes it asynchronously")


def print_status(client: Client, listing: dict) -> None:
    app_id = listing["app"]["appleId"]
    for version in client.call("GET", f"/v1/apps/{app_id}/appStoreVersions")["data"]:
        attributes = version["attributes"]
        print(attributes["platform"], attributes["versionString"], attributes["appStoreState"])
        for loc in client.call("GET", f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations")["data"]:
            sets = client.call("GET", f"/v1/appStoreVersionLocalizations/{loc['id']}/appScreenshotSets")["data"]
            previews = client.call("GET", f"/v1/appStoreVersionLocalizations/{loc['id']}/appPreviewSets")["data"]
            counts = [len(client.call("GET", f"/v1/appScreenshotSets/{s['id']}/appScreenshots")["data"]) for s in sets]
            preview_counts = [len(client.call("GET", f"/v1/appPreviewSets/{p['id']}/appPreviews")["data"]) for p in previews]
            print(f"  {loc['attributes']['locale']}: {sum(counts)} screenshots, {sum(preview_counts)} app previews")
    current, entries = read_availability(client, app_id)
    print(availability_summary(current, entries))
    drift = availability_drift(current, entries, listing["availability"])
    print("availability:", "; ".join(drift) if drift else "matches listing.json")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("status")
    commands.add_parser("apply")
    media = commands.add_parser("media")
    media.add_argument("--screenshots", type=Path, required=True)
    media.add_argument("--preview", type=Path, required=True)
    media.add_argument("--locale", help="App Store locale such as he; defaults to the primary locale")
    preview = commands.add_parser("preview", help="Replace one locale's app preview")
    preview.add_argument("--preview", type=Path, required=True)
    preview.add_argument("--locale", help="App Store locale such as he; defaults to the primary locale")
    args = parser.parse_args(argv)

    listing = load_listing()
    client = Client()
    if args.command == "status":
        print_status(client, listing)
    elif args.command == "apply":
        apply_listing(client, listing)
    elif args.command == "preview":
        replace_preview(client, listing, args.preview, args.locale)
    else:
        upload_media(client, listing, args.screenshots, args.preview, args.locale)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
