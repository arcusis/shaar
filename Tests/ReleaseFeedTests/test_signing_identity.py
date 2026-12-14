# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "scripts"))

import signing_identity  # noqa: E402


NAME = "Developer ID Application: Example (TEAM123456)"
OLD = "A" * 40
NEW = "B" * 40
OTHER = "C" * 40


def certificate(sha1: str, body: str) -> str:
    return (
        f"SHA-256 hash: {'0' * 64}\nSHA-1 hash: {sha1}\nkeychain: \"login\"\n"
        f"-----BEGIN CERTIFICATE-----\n{body}\n-----END CERTIFICATE-----\n"
    )


EXPIRY = {
    "old": datetime(2027, 2, 1),
    "new": datetime(2028, 1, 13),
    "other": datetime(2030, 1, 1),
}


def expires(pem: str) -> datetime:
    return next(date for key, date in EXPIRY.items() if f"\n{key}\n" in pem)


class SigningIdentityTests(unittest.TestCase):
    def setUp(self):
        output = certificate(OLD, "old") + certificate(NEW, "new") + certificate(OTHER, "other")
        self.certificates = signing_identity.certificates_by_hash(output)

    def test_certificates_are_keyed_by_their_sha1_hash(self):
        self.assertEqual(set(self.certificates), {OLD, NEW, OTHER})
        self.assertIn("\nnew\n", self.certificates[NEW])

    def test_only_valid_identities_with_the_exact_name_count(self):
        identities = (
            f'  1) {OLD} "{NAME}"\n'
            f'  2) {NEW} "{NAME}"\n'
            f'  3) {OTHER} "Apple Development: Example (TEAM123456)"\n'
            "     3 valid identities found\n"
        )
        self.assertEqual(signing_identity.valid_identity_hashes(identities, NAME), {OLD, NEW})

    def test_renewal_signs_with_the_certificate_that_expires_last(self):
        chosen = signing_identity.latest_identity(self.certificates, {OLD, NEW}, expires)
        self.assertEqual(chosen, NEW)

    def test_a_certificate_without_its_private_key_is_never_chosen(self):
        chosen = signing_identity.latest_identity(self.certificates, {OLD}, expires)
        self.assertEqual(chosen, OLD)

    def test_no_valid_identity_chooses_nothing(self):
        self.assertIsNone(signing_identity.latest_identity(self.certificates, set(), expires))

    def test_expiration_reads_the_certificate_end_date(self):
        with tempfile.TemporaryDirectory() as folder:
            key, pem = Path(folder) / "key.pem", Path(folder) / "cert.pem"
            subprocess.run(
                [
                    "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "30",
                    "-subj", "/CN=Expiration Test", "-keyout", str(key), "-out", str(pem),
                ],
                check=True, capture_output=True,
            )
            expires_at = signing_identity.expiration(pem.read_text())
        remaining = expires_at - datetime.now(timezone.utc).replace(tzinfo=None)
        self.assertTrue(timedelta(days=29) < remaining < timedelta(days=31))


if __name__ == "__main__":
    unittest.main()
