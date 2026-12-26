# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from pathlib import Path
import unittest


APP = Path(__file__).resolve().parents[2] / "Sources/ArcusisBrowser"


def source(name):
    return (APP / name).read_text(encoding="utf-8")


class OnboardingHeadingBindingTests(unittest.TestCase):
    def test_the_title_of_a_step_uses_the_voiceover_heading_trait(self):
        heading = source("OnboardingChrome.swift").split("struct OnboardingHeading: View {", 1)[1]
        title = heading.split("Text(title)", 1)[1].split("if !message.isEmpty", 1)[0]
        self.assertIn(".accessibilityAddTraits(Self.traits)", title)
        self.assertIn(".accessibilityFocused($isRead)", title)

    def test_setup_import_and_new_profile_share_it(self):
        for name in ("FirstRunSetupView.swift", "FirstRunProfile.swift", "FirstRunPower.swift",
                     "BrowserImportFlowView.swift", "ProfileOnboardingView.swift"):
            with self.subTest(name=name):
                self.assertIn("OnboardingHeading(", source(name))


if __name__ == "__main__":
    unittest.main()
