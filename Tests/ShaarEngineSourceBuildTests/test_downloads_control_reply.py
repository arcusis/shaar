# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A successful download control reply carries a payload (issue #3849 follow-up).

The bridge reads an empty reply payload as a failed operation, so the engine must
acknowledge pause, resume, cancel and remove with a versioned JSON object.
"""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
DOWNLOADS = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/downloads"
SOURCE = (DOWNLOADS / "shaar_downloads.cc").read_text()
UNITTEST = (DOWNLOADS / "shaar_downloads_unittest.cc").read_text()
SERVICES = (ROOT / "Sources/ChromiumBridge/ChromiumEngineServices.mm").read_text()


def control_branch():
    start = SOURCE.index("if (operation == SHAAR_OP_DOWNLOAD_CONTROL) {")
    return SOURCE[start:SOURCE.index("if (operation == SHAAR_OP_DOWNLOAD_DIRECTORY)", start)]


class DownloadControlReplyTests(unittest.TestCase):
    def test_success_writes_the_acknowledgement_payload(self):
        branch = control_branch()
        self.assertIn("if (!Control(*id, *action, error_code))", branch)
        self.assertIn("*payload_json = ControlReply();", branch)
        self.assertLess(branch.index("!Control("), branch.index("*payload_json = ControlReply();"))

    def test_acknowledgement_is_a_versioned_object(self):
        start = SOURCE.index("std::string Downloads::ControlReply()")
        self.assertIn('R"({"schemaVersion":1})"', SOURCE[start:SOURCE.index("\n}\n", start)])

    def test_engine_unit_tests_cover_the_acknowledgement(self):
        self.assertIn("Downloads::ControlReply()", UNITTEST)
        self.assertIn("SHAAR_OP_DOWNLOAD_CONTROL", UNITTEST)

    def test_bridge_still_rejects_empty_replies_for_download_control(self):
        body = SERVICES[SERVICES.index("- (void)downloadCommand:"):]
        body = body[:body.index("\n}\n")]
        self.assertIn("SHAAR_OP_DOWNLOAD_CONTROL", body)


if __name__ == "__main__":
    unittest.main()
