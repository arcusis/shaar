# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import base64
import importlib.util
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


class FakeClient:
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
        client = FakeClient(screenshots=[], previews=[{"id": "old"}])
        with mock.patch.object(listing_module, "upload_asset") as upload, self.assertRaises(SystemExit):
            listing_module.upload_media(client, self.listing, self.folder, self.video)
        upload.assert_not_called()

    def test_preview_deletes_the_old_preview_then_uploads_the_new_one(self):
        client = FakeClient(screenshots=[], previews=[{"id": "old"}])
        with mock.patch.object(listing_module, "upload_asset") as upload:
            listing_module.replace_preview(client, self.listing, self.video)
        self.assertEqual(client.writes, [("DELETE", "/v1/appPreviews/old")])
        upload.assert_called_once()
        self.assertEqual(upload.call_args.args[1:5], ("appPreviews", "appPreviewSet", "previews", self.video))

