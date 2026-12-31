# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Shared helper to parse SHAAR_ENGINE_ABI_MINOR from shaar_engine.h."""

from __future__ import annotations

import re


def parse_abi_minor(header: str) -> int:
    match = re.search(r"#define\s+SHAAR_ENGINE_ABI_MINOR\s+(\d+)u\b", header)
    if not match:
        raise AssertionError("SHAAR_ENGINE_ABI_MINOR macro not found in shaar_engine.h")
    return int(match.group(1))
