# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A download's record names the tab it came from and whether a click started it."""

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SHAAR = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar"
SOURCE = (SHAAR / "downloads/shaar_downloads.cc").read_text()
REGISTRY = (SHAAR / "windows_tabs/shaar_windows_tabs.cc").read_text()


def body(source, start):
    return source[(at := source.index(start)):source.index("\n}\n", at)]


class DownloadTabTests(unittest.TestCase):
    def test_the_record_has_both_fields(self):
        record = body(SOURCE, "base::DictValue Downloads::Record(")
        self.assertIn('record.Set("tabId", RememberedTab(item));', record)
        self.assertIn('record.Set("userGesture", item.HasUserGesture());', record)

    def test_the_first_message_and_the_list_already_name_the_tab(self):
        emit = body(SOURCE, "void Downloads::EmitUpsert(")
        self.assertLess(emit.index("RememberTab(item);"), emit.index("Record(*item"))
        self.assertIn("EmitUpsert(item);", body(SOURCE, "void Downloads::OnDownloadCreated("))
        listed = body(SOURCE, "base::DictValue Downloads::List()")
        self.assertLess(listed.index("RememberTab(item);"), listed.index("Record(*item"))

    def test_only_the_first_look_counts(self):
        """The page can show something else, or be gone, when the download ends."""
        remember = body(SOURCE, "void Downloads::RememberTab(")
        self.assertIn("if (item->GetUserData(&kTabOfDownloadKey))\n    return;", remember)
        self.assertIn("GetOriginalWebContents(item)", remember)

    def test_every_tab_is_found_not_only_the_one_in_front(self):
        lookup = body(REGISTRY, "BrowserTabRegistryImpl::TabIDForContents(")
        self.assertIn("if (entry.contents == contents)\n      return entry.id;", lookup)
        self.assertNotIn("active", lookup)


if __name__ == "__main__":
    unittest.main()
