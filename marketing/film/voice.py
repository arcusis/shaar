# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import base64
import json
import os
from pathlib import Path
import urllib.request
import wave

for name, direction in [
    ("Sulafat", "Quiet, intimate and grounded, with a soft landing on web."),
    ("Algieba", "Warm low register. Speak to one listener. No advertising cadence."),
    ("Achird", "Light and conversational. A hint of wonder, then a smile."),
]:
    if name != "Algieba" and not os.getenv("AUDITION_ALL"):
        continue
    path = Path(f"output/cache/{name}-line.wav")
    if path.exists():
        continue
    prompt = f"# DIRECTOR'S NOTES\n{direction}\n## TRANSCRIPT\nYour gateway to the web."
    payload = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {
            "responseModalities": ["AUDIO"],
            "speechConfig": {"voiceConfig": {"prebuiltVoiceConfig": {"voiceName": name}}},
        },
    }
    request = urllib.request.Request(
        "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash-tts:generateContent",
        data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json", "x-goog-api-key": os.environ["GEMINI_API_KEY"]},
    )
    with urllib.request.urlopen(request, timeout=180) as response:
        data = json.load(response)["candidates"][0]["content"]["parts"][0]["inlineData"]
    raw = base64.b64decode(data["data"])
    if raw.startswith(b"RIFF"):
        path.write_bytes(raw)
        continue
    with wave.open(str(path), "wb") as out:
        out.setparams((1, 2, 24000, 0, "NONE", "NONE"))
        out.writeframes(raw)
