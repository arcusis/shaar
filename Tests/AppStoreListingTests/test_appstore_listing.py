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
