# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A certificate names addresses that Chromium fetches by itself. They must not lead to this Mac."""

import hashlib
import json
import unittest
from pathlib import Path

from test_agent_tab_mark_patch import added, body, file_change

ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = ENGINE / "patches/0208-shaar-certificate-fetches-stay-off-this-device.patch"
CHECKER = "services/network/local_network_access_checker.cc"


class CertificateFetchTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.patch = PATCH.read_text()

    def test_the_patch_is_listed_with_its_digest_after_the_mark(self):
        patches = json.loads((ENGINE / "source-build.json").read_text())["patches"]
        listed = {Path(entry["file"]).name: entry["sha256"] for entry in patches}
        self.assertEqual(listed[PATCH.name], hashlib.sha256(PATCH.read_bytes()).hexdigest())
        names = list(listed)
        self.assertLess(names.index("0205-shaar-tabs-without-local-network.patch"), names.index(PATCH.name))

    def test_missing_issuers_revocation_lists_and_ocsp_share_the_option(self):
        """All three are started in one place, so none is left out."""
        fetcher = file_change(self.patch, "services/cert_verifier/cert_net_url_loader/cert_net_fetcher_url_loader.cc")
        self.assertIn("Job::StartURLLoader(", fetcher)
        self.assertIn("url_loader_->SetURLLoaderFactoryOptions(\n"
                      "      network::mojom::kURLLoadOptionBlockThisDevice);", added(fetcher))
        self.assertIn("const uint32 kURLLoadOptionBlockThisDevice = 1024;", self.patch)

    def test_the_address_that_was_reached_decides(self):
        checker = added(file_change(self.patch, CHECKER))
        for endpoint in ("transport_info.endpoint", "server_address"):
            self.assertIn(f"IsForbiddenOnThisDevice({endpoint}, resource_address_space)\n"
                          "          ? Result::kBlockedByLoadOption", checker)

    def test_only_this_device_is_refused_and_nothing_waits_for_the_addresses(self):
        forbidden = body(added(file_change(self.patch, CHECKER)), "bool LocalNetworkAccessChecker::IsForbiddenOnThisDevice")
        self.assertIn("if (!should_block_this_device_ ||\n"
                      "      address_space == mojom::IPAddressSpace::kUnknown) {\n    return false;", forbidden)
        self.assertIn("address_space == mojom::IPAddressSpace::kLoopback ||\n"
                      "         (own_networks && own_networks->IsThisDevice(endpoint.address()));", forbidden)
        self.assertNotIn("kLocal", forbidden)
        own = body(added(file_change(self.patch, "services/network/own_networks.cc")), "bool OwnNetworks::IsThisDevice")
        self.assertIn("return addresses_ &&", own)


if __name__ == "__main__":
    unittest.main()
