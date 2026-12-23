# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A desktop for tests that run without a window."""

from functools import partial
from unittest import mock

from desktop import Desktop


KEY_METHODS = ("key", "keys", "press_and_type", "hold_control", "hold_command", "click_and_key", "drag_then_key")


def fake_desktop(kind: type[mock.Mock] = mock.Mock, **attributes: object) -> mock.Mock:
    """Does nothing, but refuses a key that the real desktop does not know: the real methods look it up."""
    desktop = kind(spec=Desktop)
    for name in KEY_METHODS:
        getattr(desktop, name).side_effect = partial(getattr(Desktop, name), desktop)
    desktop.configure_mock(**attributes)
    return desktop
