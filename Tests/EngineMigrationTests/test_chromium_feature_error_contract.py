# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]


class ChromiumFeatureErrorContractTests(unittest.TestCase):
    def test_reply_validates_result_and_error_sizes_before_decoding(self):
        source = (ROOT / "Sources/ChromiumBridge/ChromiumShaarFeatureTransport.inc").read_text()
        start = source.index("reply = ^(const shaar_result *result) {")
        end = source.index("};", start)
        callback = source[start:end]
        readable = "ARCShaarRepliesInternal::ShaarResultReadable(result)"
        self.assertIn(readable, callback)
        for decode in ("ShaarResultError(result", "ShaarPayloadObject(result)"):
            self.assertLess(callback.index(readable), callback.index(decode))

        registry = (ROOT / "Sources/ChromiumBridge/ChromiumShaarReplyRegistry.h").read_text()
        start = registry.index("inline bool ShaarResultReadable(const shaar_result *result) {")
        check = registry[start:registry.index("}", start)]
        self.assertIn("result->size >= sizeof(*result)", check)
        self.assertIn("result->error.size >= sizeof(result->error)", check)


if __name__ == "__main__":
    unittest.main()
