# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import base64
import json
import os
import urllib.request
from pathlib import Path

req = urllib.request.Request(
    "https://generativelanguage.googleapis.com/v1beta/models/lyria-3-pro-preview:generateContent",
    data=json.dumps(
        {"contents": [{"parts": [{"text": Path("music.txt").read_text()}]}]}
    ).encode(),
    headers={
        "Content-Type": "application/json",
        "x-goog-api-key": os.environ["GEMINI_API_KEY"],
    },
)
with urllib.request.urlopen(req, timeout=600) as response:
    parts = json.load(response)["candidates"][0]["content"]["parts"]
data = next(part["inlineData"] for part in parts if "inlineData" in part)
Path("output/cache/dawn.mp3").write_bytes(base64.b64decode(data["data"]))
