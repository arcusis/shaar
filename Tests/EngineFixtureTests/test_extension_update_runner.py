# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The extension update runner's CRX signing, update protocol fixture and verdict."""

import hashlib
import importlib.util
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
SPEC = importlib.util.spec_from_file_location(
    "test_extension_update", ROOT / "scripts/test-extension-update.py")
RUNNER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RUNNER)


def read_field(data: bytes, offset: int) -> tuple[int, bytes, int]:
    """Decode one length-delimited protobuf field: (number, payload, next offset)."""
    def varint(at):
        value = shift = 0
        while True:
            byte = data[at]
            value |= (byte & 0x7F) << shift
            at += 1
            if not byte & 0x80:
                return value, at
            shift += 7
    key, offset = varint(offset)
    length, offset = varint(offset)
    return key >> 3, data[offset:offset + length], offset + length


def fields(data: bytes) -> dict[int, list[bytes]]:
    found: dict[int, list[bytes]] = {}
    offset = 0
    while offset < len(data):
        number, payload, offset = read_field(data, offset)
        found.setdefault(number, []).append(payload)
    return found


class ExtensionUpdateRunnerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.directory = Path(tempfile.mkdtemp(prefix="shaar-crx-key-"))
        cls.key = RUNNER.generate_key(cls.directory / "key.pem")

    @classmethod
    def tearDownClass(cls):
        RUNNER.shutil.rmtree(cls.directory)

    def verify_signature(self, signature: bytes, message: bytes) -> None:
        public = self.directory / "public.pem"
        signature_file = self.directory / "signature.bin"
        RUNNER.openssl("rsa", "-in", str(self.key), "-pubout", "-out", str(public))
        signature_file.write_bytes(signature)
        result = subprocess.run(
            [RUNNER.OPENSSL, "dgst", "-sha256", "-verify", str(public), "-signature", str(signature_file)],
            input=message, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_extension_id_is_the_chromium_id_of_the_public_key(self):
        app_id = RUNNER.extension_id(self.key)
        digest = hashlib.sha256(RUNNER.public_key_der(self.key)).hexdigest()[:32]
        self.assertEqual(app_id, digest.translate(str.maketrans("0123456789abcdef", "abcdefghijklmnop")))

    def test_crx3_header_is_signed_over_the_signed_data_and_archive(self):
        crx = RUNNER.build_crx3(self.key, "2.0")
        self.assertEqual(crx[:4], b"Cr24")
        version, header_size = struct.unpack("<II", crx[4:12])
        self.assertEqual(version, 3)
        header = fields(crx[12:12 + header_size])
        archive = crx[12 + header_size:]
        signed_data = header[10000][0]
        proof = fields(header[2][0])
        spki = RUNNER.public_key_der(self.key)
        self.assertEqual(proof[1][0], spki)
        self.assertEqual(fields(signed_data)[1][0], hashlib.sha256(spki).digest()[:16])
        message = b"CRX3 SignedData\x00" + struct.pack("<I", len(signed_data)) + signed_data + archive
        self.verify_signature(proof[2][0], message)
        self.assertIn(b'"version": "2.0"', RUNNER.zipfile.ZipFile(RUNNER.io.BytesIO(archive)).read("manifest.json"))

    def test_update_response_offers_a_hashed_crx3_pipeline(self):
        crx = b"crx-bytes"
        body = RUNNER.update_response("a" * 32, "ok", "http://127.0.0.1:1/crx/new.crx", crx)
        self.assertTrue(body.startswith(b")]}'\n"))
        app = json.loads(body[5:])["response"]["apps"][0]
        check = app["updatecheck"]
        self.assertEqual(check["nextversion"], RUNNER.NEW_VERSION)
        download, install = check["pipelines"][0]["operations"]
        self.assertEqual(download["out"]["sha256"], hashlib.sha256(crx).hexdigest())
        self.assertEqual(install, {"type": "crx3", "in": {"sha256": hashlib.sha256(crx).hexdigest()}})
        noupdate = json.loads(RUNNER.update_response("a" * 32, "noupdate")[5:])
        self.assertEqual(noupdate["response"]["apps"][0]["updatecheck"], {"status": "noupdate"})

    def test_requested_apps_reads_ids_and_versions_and_ignores_garbage(self):
        body = json.dumps({"request": {"apps": [{"appid": "x", "version": "1.0", "ping": {}}]}})
        self.assertEqual(RUNNER.requested_apps(body.encode()), [{"appid": "x", "version": "1.0"}])
        self.assertEqual(RUNNER.requested_apps(b"not json"), [])

    def test_verdict_requires_the_restarted_engine_to_check_download_and_install(self):
        app_id = "a" * 32
        passed = {"passed": True, "allWindowsHidden": True}
        events = [
            {"kind": "updatecheck", "apps": [{"appid": app_id, "version": "1.0"}], "offered": True},
            {"kind": "download", "path": "/crx/new.crx", "offered": True},
        ]
        self.assertEqual(RUNNER.verdict(passed, passed, events, app_id, []), [])
        before_restart = [event | {"offered": False} for event in events]
        self.assertEqual(len(RUNNER.verdict(passed, passed, before_restart, app_id, [])), 2)
        unexpected = [*events, {"kind": "unexpected", "path": "/service/x", "offered": True}]
        self.assertIn("the engine made an unexpected request to the update server",
                      RUNNER.verdict(passed, passed, unexpected, app_id, []))
        self.assertIn("a window became visible",
                      RUNNER.verdict(passed, {"passed": True}, events, app_id, []))


if __name__ == "__main__":
    unittest.main()
