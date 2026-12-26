# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("private_tracker_rules", ROOT / "scripts/update-private-trackers.py")
RULES = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RULES)


class PrivateTrackerRulesTests(unittest.TestCase):
    def test_output_writer_replaces_the_file_after_serialization(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            output = root / "rules.json"
            output.write_text("previous", encoding="utf-8")
            rules = {"domains": ["tracker.example"]}
            with patch.object(RULES.os, "replace", side_effect=OSError("replace failed")) as replace:
                with self.assertRaisesRegex(OSError, "replace failed"):
                    RULES.write_rules(output, rules)
            source, destination = replace.call_args.args
            self.assertEqual(source.parent, root)
            self.assertNotEqual(source, output)
            self.assertEqual(destination, output)
            self.assertEqual(output.read_text(encoding="utf-8"), "previous")
            self.assertEqual(list(root.iterdir()), [output])
            RULES.write_rules(output, rules)
            self.assertEqual(output.read_text(encoding="utf-8"), json.dumps(rules, indent=2) + "\n")
            self.assertEqual(list(root.iterdir()), [output])

    def test_output_writer_rejects_symlink_without_overwriting_target(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            target = root / "outside.json"
            target.write_text("preserve this", encoding="utf-8")
            output = root / "rules.json"
            output.symlink_to(target)

            with self.assertRaisesRegex(ValueError, "tracker rules output must not be a symlink"):
                RULES.write_rules(output, {"domains": ["example.test"]})

            self.assertEqual(target.read_text(encoding="utf-8"), "preserve this")

    def test_output_writer_rejects_symlinked_parent_directory(self):
        with tempfile.TemporaryDirectory() as temporary, tempfile.TemporaryDirectory() as outside:
            root = Path(temporary)
            external = Path(outside)
            sentinel = external / "preserve.txt"
            sentinel.write_text("preserve this", encoding="utf-8")
            output_directory = root / "linked"
            output_directory.symlink_to(external, target_is_directory=True)

            with self.assertRaisesRegex(ValueError, "output directory must not be a symlink"):
                RULES.write_rules(output_directory / "rules.json", {"domains": ["example.test"]})

            self.assertEqual(sentinel.read_text(encoding="utf-8"), "preserve this")
            self.assertFalse((external / "rules.json").exists())

    def test_only_complete_domain_rules_are_used(self):
        text = "\n".join((
            "! comment", "||analytics.example^", "||tracker.example^$third-party",
            "@@||allowed.example^", "||conditional.example^$domain=site.example",
            "||path.example/collect", "||wild-*.example^", "||wrong.example^$script",
            "||.empty.example^", "||bad-.example^", "||127.0.0.1^", "||com^"))
        self.assertEqual(RULES.domains_from(text), {"analytics.example", "tracker.example"})

    def test_supported_options_and_domains_are_case_insensitive(self):
        options = ["3p", "IMPORTANT", "Third-Party,Important", "ALL", "Third-Party"]
        text = "\n".join(f" ||Ad{i}.EXAMPLE^${option} " for i, option in enumerate(options))
        self.assertEqual(RULES.domains_from(text), {f"ad{i}.example" for i in range(len(options))})
        for option in ("3p,script", "important,domain=site.example", "~third-party", "all,redirect=x"):
            with self.subTest(option=option):
                self.assertEqual(RULES.domains_from(f"||blocked.example^${option}"), set())

    def test_reserved_names_are_excluded_at_label_boundaries(self):
        text = "\n".join(("||a.b.LOCALHOST^", "||a.test^$3p", "||a.local^", "||b.INVALID^",
                          "||test.example^", "||a.contest^"))
        self.assertEqual(RULES.domains_from(text), {"test.example", "a.contest"})

    def test_pruning_spans_sources_and_respects_label_boundaries(self):
        sources = {name: b"||a.b.track.example^\n" for name in RULES.SOURCE_FILES}
        sources[RULES.SOURCE_FILES[-1]] = (
            b"||TRACK.example^$3p\n||othertrack.example^\n||sub.analytics.google.com^\n")
        result = RULES.build_rules("a" * 40, sources)
        self.assertIn("track.example", result["domains"])
        self.assertIn("othertrack.example", result["domains"])
        self.assertNotIn("a.b.track.example", result["domains"])
        self.assertNotIn("sub.analytics.google.com", result["domains"])
        self.assertIn("analytics.google.com", result["domains"])

    def test_output_is_sorted_deduplicated_and_records_exact_sources(self):
        sources = {name: b"||z.example^\n||a.example^$third-party\n" for name in RULES.SOURCE_FILES}
        result = RULES.build_rules("a" * 40, sources)
        expected = {"a.example", "z.example", *RULES.SUPPLEMENTAL_DOMAINS}
        expected.remove("rum.browser-intake-datadoghq.com")
        self.assertEqual(result["domains"], sorted(expected))
        self.assertEqual(result["license"], "CC-BY-SA-3.0")
        digest = hashlib.sha256(("\n".join(sorted(expected)) + "\n").encode()).hexdigest()
        self.assertEqual(result["revision"], "domain-rules-v1-" + digest)
        self.assertEqual(result["upstreamRevision"], "a" * 40)
        self.assertEqual(result["sources"], [{"path": name,
                         "sha256": hashlib.sha256(sources[name]).hexdigest()}
                        for name in RULES.SOURCE_FILES])

    def test_mutable_refs_and_incomplete_inventory_are_rejected(self):
        sources = {name: b"||tracker.example^\n" for name in RULES.SOURCE_FILES}
        for revision in ("master", "a" * 39, "A" * 40, "a" * 41):
            with self.subTest(revision=revision), self.assertRaises(ValueError):
                RULES.build_rules(revision, sources)
        sources.pop(next(iter(sources)))
        with self.assertRaises(ValueError):
            RULES.build_rules("a" * 40, sources)

    def test_empty_and_oversized_sources_fail(self):
        sources = {name: b"! no complete domain rules\n" for name in RULES.SOURCE_FILES}
        with self.assertRaises(ValueError):
            RULES.build_rules("a" * 40, sources)
        sources[next(iter(sources))] = b"x" * (RULES.MAX_SOURCE_BYTES + 1)
        with self.assertRaises(ValueError):
            RULES.build_rules("a" * 40, sources)

    def test_changed_content_changes_the_runtime_revision(self):
        sources = {name: b"||tracker.example^\n" for name in RULES.SOURCE_FILES}
        before = RULES.build_rules("a" * 40, sources)
        sources[next(iter(sources))] += b"||new.example^\n"
        after = RULES.build_rules("a" * 40, sources)
        self.assertNotEqual(before["revision"], after["revision"])

    def test_bundled_data_matches_its_revision_and_keeps_attribution(self):
        bundled = json.loads((ROOT / "Resources/Privacy/tracker-domains.json").read_text())
        domains = bundled["domains"]
        self.assertEqual(domains, sorted(set(domains)))
        self.assertGreater(len(domains), 1000)
        self.assertLessEqual(len(domains), 100000)
        self.assertEqual(bundled["supplementalDomains"], list(RULES.SUPPLEMENTAL_DOMAINS))
        effective = set(domains)
        for domain in domains:
            self.assertFalse(domain.endswith((".localhost", ".test", ".local", ".invalid")), domain)
            self.assertFalse(RULES.has_parent_rule(domain, effective), domain)
        for domain in RULES.SUPPLEMENTAL_DOMAINS:
            self.assertTrue(domain in effective or RULES.has_parent_rule(domain, effective), domain)
        self.assertNotIn("connect.facebook.net", effective)
        self.assertFalse(RULES.has_parent_rule("connect.facebook.net", effective))
        digest = hashlib.sha256(("\n".join(domains) + "\n").encode()).hexdigest()
        self.assertEqual(bundled["revision"], "domain-rules-v1-" + digest)
        self.assertEqual(bundled["license"], "CC-BY-SA-3.0")
        self.assertEqual(bundled["attribution"], "The EasyList authors (https://easylist.to/)")
        self.assertEqual({source["path"] for source in bundled["sources"]}, set(RULES.SOURCE_FILES))
        self.assertTrue(all(len(source["sha256"]) == 64 for source in bundled["sources"]))


if __name__ == "__main__":
    unittest.main()
