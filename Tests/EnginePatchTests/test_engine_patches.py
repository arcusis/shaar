# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import hashlib
import importlib.util
import json
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[2] / "scripts/engine_patches.py"


class EnginePatchTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.src = self.root / "src"
        self.src.mkdir()
        self.git("init", "-q")
        self.git("config", "user.email", "test@example.test")
        self.git("config", "user.name", "Test")
        (self.src / "a.txt").write_text("one\n")
        (self.src / "b.txt").write_text("first\n")
        self.git("add", ".")
        self.git("-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
                 "commit", "-qm", "base")
        self.revision = self.git("rev-parse", "HEAD").stdout.strip()
        patches = self.root / "ThirdParty/ChromiumEngine/patches"
        patches.mkdir(parents=True)
        self.manifest = patches.parent / "source-build.json"
        entries = []
        for number, filename, old, new in ((1, "a.txt", "one", "two"),
                                            (2, "b.txt", "first", "second")):
            (self.src / filename).write_text(new + "\n")
            diff = self.git("diff", "--", filename).stdout.encode()
            (self.src / filename).write_text(old + "\n")
            path = patches / f"{number:04d}-test.patch"
            path.write_bytes(diff)
            entries.append({"file": str(path.relative_to(self.root)),
                            "sha256": hashlib.sha256(diff).hexdigest()})
        self.entries = entries
        self.manifest.write_text(json.dumps({"chromium": {"commit": self.revision}, "patches": entries}))
        self.output = self.root / "build/applied-patches.json"

    def git(self, *args):
        return subprocess.run(["git", "-C", str(self.src), *args], capture_output=True,
                              text=True, check=True)

    def run_script(self, *args):
        return subprocess.run([sys.executable, str(SCRIPT), "--manifest", str(self.manifest),
                               *map(str, args)], capture_output=True, text=True)

    def test_applies_full_series_and_writes_receipt(self):
        result = self.run_script("--apply", self.src, "--output", self.output)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.src / "a.txt").read_text(), "two\n")
        self.assertEqual((self.src / "b.txt").read_text(), "second\n")
        self.assertEqual(json.loads(self.output.read_text()), {"schemaVersion": 1,
                         "chromiumRevision": self.revision, "patches": self.entries})

    def write_extra_series(self, entries):
        (self.src / "c.txt").write_text("extra\n")
        self.git("add", "c.txt")
        diff = self.git("diff", "--cached", "--", "c.txt").stdout.encode()
        self.git("rm", "-q", "--cached", "c.txt")
        (self.src / "c.txt").unlink()
        path = self.root / "ThirdParty/ChromiumEngine/patches/0003-test-extra.patch"
        path.write_bytes(diff)
        entry = {"file": str(path.relative_to(self.root)), "sha256": hashlib.sha256(diff).hexdigest()}
        series = self.root / "ThirdParty/ChromiumEngine/extra.json"
        series.write_text(json.dumps({"schemaVersion": 1, "patches": [entry, *entries]}))
        return series, entry

    def test_extra_series_applies_after_manifest_and_joins_receipt(self):
        series, entry = self.write_extra_series([])
        result = self.run_script("--apply", self.src, "--output", self.output, "--extra-series", series)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.src / "c.txt").read_text(), "extra\n")
        self.assertEqual(json.loads(self.output.read_text())["patches"], [*self.entries, entry])
        self.assertEqual(self.run_script("--verify-receipt", self.output, "--extra-series", series).returncode, 0)
        self.assertNotEqual(self.run_script("--verify-receipt", self.output).returncode, 0)

    def test_extra_series_cannot_repeat_a_manifest_patch(self):
        series, _ = self.write_extra_series([self.entries[0]])
        result = self.run_script("--apply", self.src, "--output", self.output, "--extra-series", series)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("duplicate patch", result.stderr)
        self.assertFalse(self.output.exists())

    def test_verify_tree_checks_a_tree_with_the_extra_series(self):
        series, entry = self.write_extra_series([])
        self.assertEqual(self.run_script("--apply", self.src, "--output", self.output,
                                         "--extra-series", series).returncode, 0)
        self.output.unlink()
        result = self.run_script("--verify-tree", self.src, "--output", self.output,
                                 "--extra-series", series)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(self.output.read_text())["patches"], [*self.entries, entry])
        self.assertEqual((self.src / "c.txt").read_text(), "extra\n")
        self.output.unlink()
        (self.src / "c.txt").unlink()
        result = self.run_script("--verify-tree", self.src, "--output", self.output,
                                 "--extra-series", series)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.output.exists())

    def test_dirty_or_wrong_revision_refused(self):
        (self.src / "untracked").write_text("dirty")
        self.assertNotEqual(self.run_script("--apply", self.src, "--output", self.output).returncode, 0)
        self.assertFalse(self.output.exists())
        (self.src / "untracked").unlink()
        data = json.loads(self.manifest.read_text())
        data["chromium"]["commit"] = "f" * 40
        self.manifest.write_text(json.dumps(data))
        self.assertNotEqual(self.run_script("--apply", self.src, "--output", self.output).returncode, 0)

    def test_failed_patch_leaves_no_receipt(self):
        path = self.root / self.entries[1]["file"]
        data = path.read_bytes().replace(b"-first", b"-absent")
        path.write_bytes(data)
        self.entries[1]["sha256"] = hashlib.sha256(data).hexdigest()
        self.manifest.write_text(json.dumps({"chromium": {"commit": self.revision}, "patches": self.entries}))
        self.output.parent.mkdir()
        self.output.write_text("stale")
        result = self.run_script("--apply", self.src, "--output", self.output)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.output.exists())
        self.assertEqual((self.src / "a.txt").read_text(), "two\n")

    def test_rejects_patches_that_modify_the_checked_in_shaar_layer(self):
        path = self.root / "ThirdParty/ChromiumEngine/patches/0003-layer.patch"
        data = (b"--- a/chrome/browser/shaar/example.cc\n"
                b"+++ b/chrome/browser/shaar/example.cc\n"
                b"@@ -1 +1 @@\n-old\n+new\n")
        path.write_bytes(data)
        entries = [*self.entries, {
            "file": str(path.relative_to(self.root)),
            "sha256": hashlib.sha256(data).hexdigest(),
        }]
        self.manifest.write_text(json.dumps({"chromium": {"commit": self.revision},
                                             "patches": entries}))

        result = self.run_script("--apply", self.src, "--output", self.output)

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("patch touches the checked-in Shaar layer: chrome/browser/shaar/example.cc", result.stderr)
        self.assertEqual((self.src / "a.txt").read_text(), "one\n")
        self.assertFalse(self.output.exists())

    def test_verify_tree_writes_receipt_without_changing_recovered_tree(self):
        self.assertEqual(self.run_script("--apply", self.src, "--output", self.output).returncode, 0)
        before = self.git("diff").stdout
        self.output.unlink()
        result = self.run_script("--verify-tree", self.src, "--output", self.output)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.git("diff").stdout, before)
        self.assertEqual(json.loads(self.output.read_text()), {"schemaVersion": 1,
                         "chromiumRevision": self.revision, "patches": self.entries})

    def test_verify_tree_rejects_missing_patch_and_removes_stale_receipt(self):
        self.assertEqual(self.run_script("--apply", self.src, "--output", self.output).returncode, 0)
        (self.src / "b.txt").write_text("first\n")
        result = self.run_script("--verify-tree", self.src, "--output", self.output)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--check --reverse", result.stderr)
        self.assertFalse(self.output.exists())
        self.assertEqual((self.src / "a.txt").read_text(), "two\n")

    def test_verify_tree_rejects_wrong_chromium_revision(self):
        self.assertEqual(self.run_script("--apply", self.src, "--output", self.output).returncode, 0)
        data = json.loads(self.manifest.read_text())
        data["chromium"]["commit"] = "f" * 40
        self.manifest.write_text(json.dumps(data))
        result = self.run_script("--verify-tree", self.src, "--output", self.output)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not at the pinned revision", result.stderr)
        self.assertFalse(self.output.exists())

    def test_verify_tree_unwinds_overlapping_hunks_in_reverse_order(self):
        patch = self.root / "ThirdParty/ChromiumEngine/patches/0003-overlap.patch"
        data = (b"diff --git a/a.txt b/a.txt\n"
                b"--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-two\n+three\n")
        patch.write_bytes(data)
        self.entries.append({"file": str(patch.relative_to(self.root)),
                             "sha256": hashlib.sha256(data).hexdigest()})
        self.manifest.write_text(json.dumps({"chromium": {"commit": self.revision},
                                             "patches": self.entries}))
        applied = self.run_script("--apply", self.src, "--output", self.output)
        self.assertEqual(applied.returncode, 0, applied.stderr)
        self.assertNotEqual(subprocess.run(
            ["git", "-C", str(self.src), "apply", "--check", "--reverse",
             str(self.root / self.entries[0]["file"])], capture_output=True).returncode, 0)
        before = self.git("diff").stdout
        self.output.unlink()
        verified = self.run_script("--verify-tree", self.src, "--output", self.output)
        self.assertEqual(verified.returncode, 0, verified.stderr)
        self.assertEqual(self.git("diff").stdout, before)
        self.assertEqual(len(json.loads(self.output.read_text())["patches"]), 3)

    def test_verify_tree_rejects_upstream_mode_mismatch_after_unwind(self):
        self.assertEqual(self.run_script("--apply", self.src, "--output", self.output).returncode, 0)
        (self.src / "a.txt").chmod(0o755)
        result = self.run_script("--verify-tree", self.src, "--output", self.output)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("differs from upstream", result.stderr)
        self.assertFalse(self.output.exists())

    def test_verify_tree_accepts_recorded_builder_baseline(self):
        manifest = json.loads(self.manifest.read_text())
        manifest["layer"] = {"sha256": "a" * 64}
        self.manifest.write_text(json.dumps(manifest))
        builder = self.root / "builder.json"
        builder.write_text(json.dumps({
            "schemaVersion": 1,
            "chromium": {"commit": self.revision},
            "sourceBuildManifestSha256": hashlib.sha256(self.manifest.read_bytes()).hexdigest(),
            "layerSha256": manifest["layer"]["sha256"],
            "shaarPatches": self.entries,
            "upstreamPatchSeries": [{"file": "upstream.patch"}],
            "preShaarFiles": {
                name: {"kind": "file", "sha256": hashlib.sha256(old.encode()).hexdigest(),
                       "executable": False}
                for name, old in (("a.txt", "one\n"), ("b.txt", "first\n"))
            },
        }))
        self.assertEqual(self.run_script("--apply", self.src, "--output", self.output).returncode, 0)
        result = self.run_script("--verify-tree", self.src, "--builder-receipt", builder,
                                 "--output", self.output)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(self.output.read_text())["patches"], self.entries)

        tampered = json.loads(builder.read_text())
        tampered["preShaarFiles"]["a.txt"]["sha256"] = "0" * 64
        builder.write_text(json.dumps(tampered))
        result = self.run_script("--verify-tree", self.src, "--builder-receipt", builder,
                                 "--output", self.output)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("differs from builder baseline", result.stderr)
        self.assertFalse(self.output.exists())

    def test_builder_receipt_must_match_literal_manifest(self):
        manifest = json.loads(self.manifest.read_text())
        manifest["layer"] = {"sha256": "a" * 64}
        self.manifest.write_text(json.dumps(manifest))
        self.assertEqual(self.run_script("--apply", self.src, "--output", self.output).returncode, 0)
        builder = self.root / "builder.json"
        builder.write_text(json.dumps({
            "schemaVersion": 1, "chromium": {"commit": self.revision},
            "sourceBuildManifestSha256": hashlib.sha256(self.manifest.read_bytes()).hexdigest(),
            "layerSha256": manifest["layer"]["sha256"],
            "shaarPatches": self.entries[:1],
            "upstreamPatchSeries": [{"file": "upstream.patch"}],
            "preShaarFiles": {},
        }))
        result = self.run_script("--verify-tree", self.src, "--builder-receipt", builder,
                                 "--output", self.output)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("builder receipt does not match", result.stderr)
        self.assertFalse(self.output.exists())

    def test_pre_fold_receipt_is_limited_to_the_exact_manifest_archive_and_extra_series(self):
        spec = importlib.util.spec_from_file_location("engine_patches", SCRIPT)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        manifest = self.manifest.read_bytes()
        module.FOLDED_MANIFEST_SHA256 = hashlib.sha256(manifest).hexdigest()
        old = list(reversed(self.entries))
        module.PRE_FOLD_PATCHES_SHA256 = hashlib.sha256(json.dumps(old, sort_keys=True).encode()).hexdigest()
        series, extra = self.write_extra_series([])
        archive = self.root / "engine.tar.xz"
        receipt = {"schemaVersion": 1, "chromiumRevision": self.revision, "patches": [*old, extra]}
        self.output.parent.mkdir()
        self.output.write_text(json.dumps(receipt))
        with tarfile.open(archive, "w:xz") as tar:
            tar.add(self.output, arcname=module.RECEIPT)
        pin = self.manifest.with_name("appstore-pin.json")
        pin.write_text(json.dumps({"sha256": hashlib.sha256(archive.read_bytes()).hexdigest()}))
        module.verify_archive(self.manifest, archive, series)

        with self.assertRaises(module.PatchError):
            module.validate_receipt(self.output.read_bytes(), self.manifest, series)
        with self.assertRaises(module.PatchError):
            module.verify_archive(self.manifest, archive)
        self.manifest.write_bytes(manifest + b"\n")
        with self.assertRaises(module.PatchError):
            module.verify_archive(self.manifest, archive, series)
        self.manifest.write_bytes(manifest)
        pin.write_text(json.dumps({"sha256": "0" * 64}))
        with self.assertRaises(module.PatchError):
            module.verify_archive(self.manifest, archive, series)

    def test_archive_receipt_requires_complete_ordered_series(self):
        self.assertEqual(self.run_script("--apply", self.src, "--output", self.output).returncode, 0)
        archive = self.root / "engine.tar.xz"
        for entries, passes in ((self.entries, True), (self.entries[:1], False),
                                (list(reversed(self.entries)), False)):
            receipt = {"schemaVersion": 1, "chromiumRevision": self.revision, "patches": entries}
            self.output.write_text(json.dumps(receipt))
            with tarfile.open(archive, "w:xz") as tar:
                tar.add(self.output, arcname="applied-patches.json")
            result = self.run_script("--verify-archive", archive)
            self.assertEqual(result.returncode == 0, passes, result.stderr)


if __name__ == "__main__":
    unittest.main()
