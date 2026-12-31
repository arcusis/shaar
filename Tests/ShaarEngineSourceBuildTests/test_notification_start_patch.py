# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The service for notifications starts with the first notification, not with the app."""

import unittest

from test_agent_tab_mark_patch import PATCHES, added, file_change

PATCH = PATCHES / "0221-shaar-notification-service-at-first-use.patch"


class NotificationStartTests(unittest.TestCase):
    def test_shaar_returns_before_the_early_start(self):
        patch = PATCH.read_text()
        self.assertRegex(added(patch), r'HasSwitch\("shaar-embedder"\)\) \{\n    return;\n  \}')
        self.assertLess(patch.index("+    return;"), patch.index(" // Force start the notification service"))
        self.assertNotRegex(patch, r"(?m)^-(?!-- )")

    def test_alert_helper_waits_for_its_own_grant_and_honors_close(self):
        patch = (PATCHES / "0233-shaar-first-notification-alert.patch").read_text()
        folder = "chrome/services/mac_notifications/"
        provider = file_change(patch, folder + "mac_notification_provider_impl.mm")
        self.assertIn("if (binding_.is_bound())", provider)
        self.assertIn("service_un->RequireAlertPermission()", added(provider))
        service = added(file_change(patch, folder + "mac_notification_service_un.mm"))
        self.assertLess(service.index("kPermissionPreviouslyGranted"),
                        service.index("DisplayNotification(std::move(alert.notification),"))
        self.assertIn("pending_alerts_.push_back({std::move(notification), std::move(callback)})", service)
        self.assertIn("owner->incognito != profile->incognito", service)
        self.assertIn("std::exchange(pending_alerts_, {})", service)
        tests = added(file_change(patch, folder + "mac_notification_service_un_unittest.mm"))
        self.assertIn("FirstAlertWaitsForAuthorization", tests)
        self.assertIn("ClosedAlertDoesNotReturnAfterGrant", tests)


if __name__ == "__main__":
    unittest.main()
