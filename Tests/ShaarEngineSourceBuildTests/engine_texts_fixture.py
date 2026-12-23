# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Small files with engine texts, written in the format of Chromium."""

import struct
from pathlib import Path


OTHER_TEXT = "Chrome settings"


def pak(texts) -> bytes:
    """Version 5, UTF-8: header, index with one more entry for the end, aliases, texts."""
    resources = [data.encode() for data in (OTHER_TEXT, *texts, OTHER_TEXT)]
    aliases = struct.pack("<HH", 900, 1)
    offset = 12 + 6 * (len(resources) + 1) + len(aliases)
    index = b""
    for name, data in enumerate([*resources, b""], start=100):
        index += struct.pack("<HI", name if name < 100 + len(resources) else 0, offset)
        offset += len(data)
    return struct.pack("<IBxxxHH", 5, 1, len(resources), 1) + index + aliases + b"".join(resources)


def write_engine_texts(engine_texts: dict, resources: Path) -> None:
    for name, texts in engine_texts.items():
        path = resources / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(pak(texts))
