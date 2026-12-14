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

lines = json.loads(Path("narration-v4.json").read_text())
auditions = {
    "Orus": "gemini-3.8-flash-tts",
    "Charon": "gemini-2.5-pro-preview-tts",
    "Alnilam": "gemini-2.5-pro-preview-tts",
    "Iapetus": "gemini-3.8-flash-tts",
}


def speak(name, index):
    model = auditions[name]
    path = Path(f"output/cache/journey-{name}-{index:02d}.wav")
    if name == "Charon" and (path.parent / f"brand-{index:02d}.wav").exists():
        return
    if path.exists():
        return
    prompt = (
        "# DIRECTOR'S NOTES\nWarm resonant male voice. Quiet cinematic confidence. Natural American English, "
        "a single story at 148 words a minute. Sha-ar has two syllables, sha-AR.\n## TRANSCRIPT\n"
        + lines[index][1]
    )
    if name == "Charon" and index in (2, 11):
        prompt = (
            "Read aloud in a warm, resonant American male voice. "
            "Pronounce the brand as two clear, distinct syllables, with a tiny pause between them. Emphasize the second syllable.\n"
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
    with urllib.request.urlopen(request, timeout=360) as response:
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
        speak(voice, 2)
        speak(voice, 0)
elif "--lines" in sys.argv:
    for i in sys.argv[2:]:
        speak("Charon", int(i))
else:
    for i in range(len(lines)):
        speak("Charon", i)
