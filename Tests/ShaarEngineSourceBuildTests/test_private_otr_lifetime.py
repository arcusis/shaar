# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Check the private ABI path used by delayed start-page requests."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
SESSIONS = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/private_sessions"


class PrivateOTRLifetimeTests(unittest.TestCase):
    def test_privacy_status_requires_current_context_before_service_lookup(self):
        source = (SESSIONS / "shaar_private_sessions.cc").read_text(encoding="utf-8")
        status = source.split("shaar_private_session_privacy_status(", 1)[1].split("\n}", 1)[0]
        self.assertLess(
            status.index("if (!Services().Resolve("),
            status.index("shaar::PrivateProfilePrivacyStatus(otr)"),
        )
        service = source.split("class PrivateSessionServicesImpl", 1)[1].split(
            "bool RetainChild", 1
        )[0]
        self.assertLess(service.index("EngineIsReady(engine)"), service.index("registry->Resolve"))
        resolve = source.split("bool PrivateSessionRegistry::Resolve(", 1)[1].split("\n}", 1)[0]
        self.assertLess(resolve.index("CurrentOTR(*session)"), resolve.index("*otr = current"))
        current = source.split("Profile* CurrentOTR(", 1)[1].split("\n}", 1)[0]
        self.assertIn("session.parent->ShutdownStarted()", current)
        self.assertIn("GetPrimaryOTRProfile(/*create_if_needed=*/false)", current)
        self.assertLess(
            current.index("current != session.otr.get()"), current.index("current->ShutdownStarted()")
        )

    def test_expired_context_blocks_new_leases_but_allows_cleanup(self):
        source = (SESSIONS / "shaar_private_sessions.cc").read_text(encoding="utf-8")
        self.assertIn(".otr = otr->GetWeakPtr()", source)
        self.assertIn("otr->AddObserver(this)", source)
        self.assertIn("DetachOTR(profile)", source)
        for method in ("Open", "Find", "RetainChild", "Close", "ReleaseChild"):
            with self.subTest(method=method):
                body = source.split(f"PrivateSessionRegistry::{method}(", 1)[1].split("\n}", 1)[0]
                if method in ("Close", "ReleaseChild"):
                    self.assertNotIn("CurrentOTR(", body)
                    self.assertIn("MaybeRetire(session)", body)
                else:
                    self.assertIn("!CurrentOTR(", body)
        retire = source.split("void PrivateSessionRegistry::MaybeRetire(", 1)[1].split("\n}", 1)[0]
        self.assertLess(retire.index("CurrentOTR(*session)"), retire.index("DestroyOffTheRecordProfile"))
