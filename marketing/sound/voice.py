# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Record voice reels from the film script."""

import base64
import json
import os
import sys
import urllib.request
from pathlib import Path

import numpy as np
import soundfile as sf

STYLE = (
    "Close and understated. Speak directly to one person with an brisk, energetic conversational "
    "rhythm. Light, connected phrasing, grounded lower register. No announcer inflection."
)


def record(path, text, direction, voice="Orus"):
    if path.exists():
        return
    prompt = (
        f"# AUDIO PROFILE: Launch film narrator\n## DIRECTOR'S NOTES\nStyle: {direction}\n"
        "Pronunciation: the name Sha-ar is Hebrew, two syllables, sha-AR; never like the English word share.\n"
        f"## TRANSCRIPT\n{text}\n"
    )
    body = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {
            "responseModalities": ["AUDIO"],
            "speechConfig": {
                "voiceConfig": {"prebuiltVoiceConfig": {"voiceName": voice}}
            },
        },
    }
    req = urllib.request.Request(
        "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash-tts:generateContent",
        data=json.dumps(body).encode(),
        headers={
            "Content-Type": "application/json",
            "x-goog-api-key": os.environ["GEMINI_API_KEY"],
        },
    )
    with urllib.request.urlopen(req, timeout=300) as response:
        part = json.load(response)["candidates"][0]["content"]["parts"][0]["inlineData"]
    data = base64.b64decode(part["data"])
    if data.startswith(b"RIFF"):
        path.write_bytes(data)
    else:
        sf.write(path, np.frombuffer(data, dtype="<i2"), 24000)


if __name__ == "__main__":
    root = Path(sys.argv[1])
    cue = json.loads((root.parent / "film-cues.json").read_text())
    script = json.loads(Path(cue["narration_file"]).read_text())
    assert script == cue["narration"]
    record(
        root / "fast-full.wav",
        "\n\n".join(line for _, line in script),
        STYLE
        + " Same warm male speaker throughout. Read at 170 words per minute. Crisp diction, forward momentum. Leave 0.8 seconds of silence between paragraphs for editing. "
        "Pronounce Sha-ar as shah-AR. Articulate profiles and A I clearly.",
    )
