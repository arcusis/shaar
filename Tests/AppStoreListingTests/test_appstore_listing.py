# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import base64
import importlib.util
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("appstore_listing", ROOT / "scripts" / "appstore_listing.py")
listing_module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = listing_module
spec.loader.exec_module(listing_module)
poster_spec = importlib.util.spec_from_file_location(
    "app_preview_poster", ROOT / "marketing" / "app-preview" / "poster.py")
poster_module = importlib.util.module_from_spec(poster_spec)
poster_spec.loader.exec_module(poster_module)


def decode(part: str) -> dict:
    return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))


class ListingFileTests(unittest.TestCase):
    def test_committed_listing_fits_app_store_limits(self):
        listing = listing_module.load_listing()
        self.assertEqual(listing["app"]["bundleId"], "com.arcusis.browser")
        self.assertIn("CHN", listing["availability"]["excludedTerritories"])
        self.assertTrue(listing["ageRating"]["unrestrictedWebAccess"])
        self.assertIn("he", listing["localizations"])

    def test_overlong_localized_text_is_rejected(self):
        listing = json.loads(listing_module.LISTING.read_text(encoding="utf-8"))
        listing["localizations"]["he"]["appInfo"]["subtitle"] = "א" * 31
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "listing.json"
            path.write_text(json.dumps(listing), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "he subtitle"):
                listing_module.load_listing(path)

    def test_overlong_text_is_rejected(self):
        listing = json.loads(listing_module.LISTING.read_text(encoding="utf-8"))
        listing["version"]["keywords"] = "x" * 101
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "listing.json"
            path.write_text(json.dumps(listing), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "keywords"):
                listing_module.load_listing(path)


class PosterFrameTests(unittest.TestCase):
    def frame(self, code):
        listing = {"media": {"appPreview": {"frameTimeCode": code}}}
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "listing.json"
            path.write_text(json.dumps(listing), encoding="utf-8")
            return poster_module.poster_frame(path)

    def test_local_poster_matches_the_committed_app_store_frame(self):
        self.assertEqual(poster_module.LISTING, listing_module.LISTING)
        self.assertEqual(poster_module.poster_frame(), 150)

    def test_time_code_frames_count_at_thirty_per_second(self):
        self.assertEqual(self.frame("00:00:05:12"), 162)
        self.assertEqual(self.frame("00:01:00:00"), 1800)

    def test_invalid_time_code_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "frame time code"):
            self.frame("00:00:05:30")


class FakeClient:
    """Answers GETs from a table and records every write."""

    def __init__(self, responses):
        self.responses = responses
        self.writes = []

    def call(self, method, path, body=None):
        if method == "GET":
            return self.responses[path]
        self.writes.append((method, path, body))
        return {}

    def patch(self, kind, ident, attributes):
        self.writes.append(("PATCH", f"/v1/{kind}/{ident}", attributes))


def app_info(ident, state):
    return {"id": ident, "attributes": {"state": state}}


class AppInfoTests(unittest.TestCase):
    def test_picks_the_editable_record_when_a_live_one_exists(self):
        client = FakeClient({"/v1/apps/1/appInfos": {"data": [
            app_info("live", "READY_FOR_DISTRIBUTION"), app_info("draft", "PREPARE_FOR_SUBMISSION")]}})
        self.assertEqual(listing_module.editable_app_info(client, "1")["id"], "draft")

    def test_exits_when_no_record_is_editable(self):
        client = FakeClient({"/v1/apps/1/appInfos": {"data": [app_info("live", "READY_FOR_DISTRIBUTION")]}})
        with self.assertRaises(SystemExit):
            listing_module.editable_app_info(client, "1")


def territory_entry(ident, territory, available):
    return {"id": ident, "attributes": {"available": available},
            "relationships": {"territory": {"data": {"id": territory}}}}


class AvailabilityTests(unittest.TestCase):
    def client(self, available_in_new_territories):
        entries_path = "/v2/appAvailabilities/av/territoryAvailabilities?include=territory&limit=200"
        return FakeClient({
            "/v1/apps/1/appAvailabilityV2": {"data": {
                "id": "av", "attributes": {"availableInNewTerritories": available_in_new_territories}}},
            entries_path: {"data": [territory_entry("t1", "USA", True), territory_entry("t2", "CHN", True)]},
        })

    def test_patches_only_changed_territories_when_the_new_territory_setting_matches(self):
        client = self.client(True)
        listing_module.apply_availability(
            client, "1", {"availableInNewTerritories": True, "excludedTerritories": ["CHN"]})
        self.assertEqual(client.writes, [("PATCH", "/v1/territoryAvailabilities/t2", {"available": False})])

    def test_sends_the_new_territory_setting_when_it_differs(self):
        client = self.client(False)
        listing_module.apply_availability(
            client, "1", {"availableInNewTerritories": True, "excludedTerritories": ["CHN"]})
        (method, path, body), = client.writes
        self.assertEqual((method, path), ("POST", "/v2/appAvailabilities"))
        self.assertIs(body["data"]["attributes"]["availableInNewTerritories"], True)
        availability = {item["relationships"]["territory"]["data"]["id"]: item["attributes"]["available"]
                        for item in body["included"]}
        self.assertEqual(availability, {"USA": True, "CHN": False})
        linked = [ref["id"] for ref in body["data"]["relationships"]["territoryAvailabilities"]["data"]]
        self.assertEqual(linked, [item["id"] for item in body["included"]])

    def test_drift_lists_each_difference_without_writing(self):
        client = self.client(False)
        current, entries = listing_module.read_availability(client, "1")
        drift = listing_module.availability_drift(
            current, entries, {"availableInNewTerritories": True, "excludedTerritories": ["CHN"]})
        self.assertEqual(drift, ["availableInNewTerritories is False, listing.json says True",
                                 "CHN available is True, listing.json says False"])
        self.assertEqual(client.writes, [])

    def test_drift_is_empty_when_app_store_connect_matches(self):
        client = self.client(True)
        current, entries = listing_module.read_availability(client, "1")
        drift = listing_module.availability_drift(
            current, entries, {"availableInNewTerritories": True, "excludedTerritories": []})
        self.assertEqual(drift, [])

    def test_drift_reports_an_excluded_code_app_store_connect_does_not_have(self):
        client = self.client(True)
        current, entries = listing_module.read_availability(client, "1")
        drift = listing_module.availability_drift(
            current, entries, {"availableInNewTerritories": True, "excludedTerritories": ["CN"]})
        self.assertEqual(drift, ["CN is excluded in listing.json but App Store Connect has no such territory"])


class StatusTests(unittest.TestCase):
    def client(self, china_available):
        entries_path = "/v2/appAvailabilities/av/territoryAvailabilities?include=territory&limit=200"
        return FakeClient({
            "/v1/apps/1/appStoreVersions": {"data": [{"id": "v1", "attributes": {
                "platform": "MAC_OS", "versionString": "1.0", "appStoreState": "WAITING_FOR_REVIEW"}}]},
            "/v1/appStoreVersions/v1/appStoreVersionLocalizations": {"data": []},
            "/v1/apps/1/appAvailabilityV2": {"data": {"id": "av", "attributes": {"availableInNewTerritories": True}}},
            entries_path: {"data": [territory_entry("t1", "USA", True), territory_entry("t2", "CHN", china_available)]},
        })

    def status(self, client):
        listing = {"app": {"appleId": "1"},
                   "availability": {"availableInNewTerritories": True, "excludedTerritories": ["CHN"]}}
        with mock.patch("sys.stdout", new_callable=io.StringIO) as output:
            listing_module.print_status(client, listing)
        return output.getvalue().splitlines()

    def test_status_reports_a_match_and_writes_nothing(self):
        client = self.client(china_available=False)
        lines = self.status(client)
        self.assertEqual(client.writes, [])
        self.assertEqual(lines[-2:], [
            "territories: 1 available, 1 unavailable (CHN); availableInNewTerritories True",
            "availability: matches listing.json"])

    def test_status_reports_drift_and_writes_nothing(self):
        client = self.client(china_available=True)
        lines = self.status(client)
        self.assertEqual(client.writes, [])
        self.assertEqual(lines[-1], "availability: CHN available is True, listing.json says False")


class TokenTests(unittest.TestCase):
    def test_token_is_an_es256_jwt_for_app_store_connect(self):
        try:
            from cryptography.hazmat.primitives import serialization
            from cryptography.hazmat.primitives.asymmetric import ec
        except ImportError:
            self.skipTest("cryptography is not installed")
        key = ec.generate_private_key(ec.SECP256R1())
        pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption())
        header, claims, signature = listing_module.make_token("ABCDEFGHIJ", "issuer", pem, now=1000).split(".")
        self.assertEqual(decode(header), {"alg": "ES256", "kid": "ABCDEFGHIJ", "typ": "JWT"})
        self.assertEqual(decode(claims), {"iss": "issuer", "iat": 1000, "exp": 2100, "aud": "appstoreconnect-v1"})
        self.assertEqual(len(base64.urlsafe_b64decode(signature + "==")), 64)


if __name__ == "__main__":
    unittest.main()


class FakeMediaClient:
    """Answers the App Store Connect reads the media commands make and records writes."""

    def __init__(self, screenshots: list, previews: list) -> None:
        self.assets = {"/v1/appScreenshotSets/shots/appScreenshots": screenshots,
                       "/v1/appPreviewSets/previews/appPreviews": previews}
        self.writes: list[tuple[str, str]] = []

    def call(self, method: str, path: str, body: dict | None = None) -> dict:
        if method != "GET":
            self.writes.append((method, path))
            return {}
        if path.endswith("/appStoreVersions"):
            return {"data": [{"id": "v1", "attributes": {"platform": "MAC_OS", "appStoreState": "PREPARE_FOR_SUBMISSION"}}]}
        if path.endswith("/appStoreVersionLocalizations"):
            return {"data": [{"id": "loc", "attributes": {"locale": "en-US"}}]}
        if path.endswith("/appScreenshotSets"):
            return {"data": [{"id": "shots", "attributes": {"screenshotDisplayType": "APP_DESKTOP"}}]}
        if path.endswith("/appPreviewSets"):
            return {"data": [{"id": "previews", "attributes": {"previewType": "DESKTOP"}}]}
        return {"data": self.assets[path]}


class MediaTests(unittest.TestCase):
    def setUp(self):
        self.listing = listing_module.load_listing()
        self.folder = Path(tempfile.mkdtemp())
        size = self.listing["media"]["screenshots"]["size"]
        (self.folder / f"01-{size}.png").write_bytes(b"png")
        self.video = self.folder / "preview.mp4"
        self.video.write_bytes(b"mp4")

    def test_media_refuses_a_filled_preview_set_before_uploading_screenshots(self):
        client = FakeMediaClient(screenshots=[], previews=[{"id": "old"}])
        with mock.patch.object(listing_module, "upload_asset") as upload, self.assertRaises(SystemExit):
            listing_module.upload_media(client, self.listing, self.folder, self.video)
        upload.assert_not_called()

    def test_preview_deletes_the_old_preview_then_uploads_the_new_one(self):
        client = FakeMediaClient(screenshots=[], previews=[{"id": "old"}])
        with mock.patch.object(listing_module, "upload_asset") as upload:
            listing_module.replace_preview(client, self.listing, self.video)
        self.assertEqual(client.writes, [("DELETE", "/v1/appPreviews/old")])
        upload.assert_called_once()
        self.assertEqual(upload.call_args.args[1:5], ("appPreviews", "appPreviewSet", "previews", self.video))

