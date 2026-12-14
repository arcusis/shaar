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
