# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]


class DismissButtonCancelRoleTests(unittest.TestCase):
    def test_done_controls_keep_native_cancel_semantics(self):
        sources = (
            "Sources/ArcusisBrowser/DownloadsPanel.swift",
            "Sources/ArcusisBrowser/RecentlyClosedPanel.swift",
            "Sources/ArcusisBrowser/LibraryPanel.swift",
        )
        for relative_path in sources:
            with self.subTest(source=relative_path):
                source = (ROOT / relative_path).read_text(encoding="utf-8")
                self.assertIn(
                    'Button(PanelsL10n.string("Done"), role: .cancel)', source
                )
        floating_find = (ROOT / "Sources/ArcusisBrowser/FindFloatingBar.swift").read_text(
            encoding="utf-8"
        )
        self.assertIn('accessibilityLabel: PanelsL10n.string("Done")', floating_find)
        self.assertIn("role: .cancel,", floating_find)


if __name__ == "__main__":
    unittest.main()
