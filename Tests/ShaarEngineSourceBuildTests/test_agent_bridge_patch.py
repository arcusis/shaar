# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep the agent bridge bound to the pinned Chromium DevTools APIs."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0016-shaar-agent-bridge.patch"


class AgentBridgePatchTests(unittest.TestCase):
    def test_remote_bridge_rejects_ungranted_http_and_websocket_traffic(self):
        patch = PATCH.read_text()
        self.assertNotIn("ardia", patch.lower())
        for guard in (
            'request.path != browser_guid_',
            'request.headers.count("origin")',
            'g_shaar_agent_bridge_accepts(',
            'shaar_agent_mode_ ? 65536 : kReceiveBufferSizeForDevTools',
            'if (shaar_agent_mode_ && data.size() > 65536)',
            'if (shaar_agent_mode_ ||',
            'shaar_agent_client_->FilterCommand(command, &reply)',
            'shaar_agent_client_->FilterEvent(text)',
            'g_shaar_agent_bridge_may_attach(',
            'g_shaar_agent_bridge_may_input(',
        ):
            self.assertIn(guard, patch)

    def test_patch_starts_by_creating_the_agent_bridge_header(self):
        first_file = PATCH.read_text().split("\n@@", 1)[0]
        self.assertTrue(first_file.endswith(
            "--- /dev/null\n+++ b/content/public/browser/shaar_agent_bridge.h"
        ))


if __name__ == "__main__":
    unittest.main()
