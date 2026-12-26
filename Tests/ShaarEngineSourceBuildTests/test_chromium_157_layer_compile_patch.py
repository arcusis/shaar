# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep pinned Chromium 157 layer API fixes in the source build."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar"
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0007-shaar-framework-build-and-branding.patch"


class Chromium157LayerCompilePatchTests(unittest.TestCase):

    def test_helper_uses_the_product_framework_name(self):
        self.assertIn(
            '+        ldflags += [ "-Wcrl,installnametool,-change,@executable_path/../Frameworks/'
            '$chrome_product_full_name Framework.framework',
            PATCH.read_text())

    def test_layer_uses_chromium_157_apis(self):
        for path, correction in (
            ("devtools/shaar_devtools.cc", "base::MakeRefCounted<ProbeTrustedInput>("),
            ("devtools/shaar_devtools_panel.cc", "struct PendingRules {"),
            ("find/shaar_page_zoom.cc", "base::DictValue payload;"),
            ("javascript_dialogs/shaar_javascript_dialogs.cc",
             "url::Origin::Create(contents->GetLastCommittedURL()).Serialize());"),
            ("login/shaar_login.cc", "content::LoginDelegate::LoginAuthRequiredCallback callback) {"),
            ("printing/shaar_print.cc", '#include "content/public/browser/render_process_host.h"'),
            ("webshare/shaar_webshare.cc", '#include "content/public/browser/render_process_host.h"'),
            ("webshare/shaar_webshare.cc",
             "void Expire(std::string id) { Finish(id, blink::mojom::ShareError::CANCELED); }"),
        ):
            with self.subTest(path=path, correction=correction):
                self.assertIn(correction, (LAYER / path).read_text())


if __name__ == "__main__":
    unittest.main()
