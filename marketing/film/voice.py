# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import base64
import json
import os
import sys
import urllib.request
import wave
from pathlib import Path

lines = json.loads(Path("narration.json").read_text())
auditions = {
    "Algieba": "gemini-3.8-flash-tts",
    "Sulafat": "gemini-2.5-pro-preview-tts",
    "Achird": "gemini-3.8-flash-tts",
    "Gacrux": "gemini-2.5-pro-preview-tts",
}


def speak(name, index):
    model = auditions[name]
    path = Path(f"output/cache/take-{name}-{index:02d}.wav")
    if path.exists():
        return
    prompt = (
        "# DIRECTOR'S NOTES\nWarm, assured, conversational. Crisp and forward, "
        "as if showing a friend your favorite shortcut.\n## TRANSCRIPT\n"
        + lines[index][1]
    )
    payload = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {
            "responseModalities": ["AUDIO"],
            "speechConfig": {
                "voiceConfig": {"prebuiltVoiceConfig": {"voiceName": name}}
            },
        },
    }
    request = urllib.request.Request(
        f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent",
        data=json.dumps(payload).encode(),
        headers={
            "Content-Type": "application/json",
            "x-goog-api-key": os.environ["GEMINI_API_KEY"],
        },
    )
    with urllib.request.urlopen(request, timeout=180) as response:
        data = json.load(response)["candidates"][0]["content"]["parts"][0]["inlineData"]
    raw = base64.b64decode(data["data"])
    if raw.startswith(b"RIFF"):
        path.write_bytes(raw)
        return
    with wave.open(str(path), "wb") as out:
        out.setparams((1, 2, 24000, 0, "NONE", "NONE"))
        out.writeframes(raw)


if "--audition" in sys.argv:
    for voice in auditions:
        speak(voice, 1)
else:
    for i in range(len(lines)):
        speak("Sulafat", i)
