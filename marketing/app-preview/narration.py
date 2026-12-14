# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Generate a dry audition with GEMINI_API_KEY, then time the reviewed take."""

import base64
import json
import os
import urllib.request
import wave
from pathlib import Path

import numpy as np
from scipy.io import wavfile
from scipy.signal import resample_poly

script = """Connect all of your profiles, and give each one its own Space.
Split tabs, any way you want.
Pins. Bookmarks, reimagined.
Favorites, kept for every profile.
Inspect any element, and copy it as a prompt for your AI.
Choose what each site can access."""
take = Path("output/voice/Charon-full.wav")


def generate():
    prompt = """# AUDIO PROFILE: Launch film narrator
## DIRECTOR'S NOTES
Style: calm, warm, confident, unhurried; premium product launch film.
## TRANSCRIPT
"""
    body = {
        "contents": [{"parts": [{"text": prompt + script + "\n"}]}],
        "generationConfig": {
            "responseModalities": ["AUDIO"],
            "speechConfig": {
                "voiceConfig": {"prebuiltVoiceConfig": {"voiceName": "Charon"}}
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
        audio = json.load(response)["candidates"][0]["content"]["parts"][0][
            "inlineData"
        ]["data"]
    take.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(take), "wb") as wav:
        wav.setparams((1, 2, 24000, 0, "NONE", "NONE"))
        wav.writeframes(base64.b64decode(audio))


def dialogue(rate, length):
    source_rate, samples = wavfile.read(take)
    assert source_rate == 24000 and rate == 48000
    samples = resample_poly(samples.astype(float) / 32768, 2, 1)
    track = np.zeros(length)
    for start, end, cue in [
        (0, 4.65, 2),
        (5, 7.45, 7),
        (7.95, 10.9, 10),
        (11.45, 13.95, 13),
        (14.25, 18.25, 16.25),
        (18.5, 20.638, 22),
    ]:
        clip = samples[round(start * rate) : round(end * rate)]
        clip[-480:] *= np.linspace(1, 0, 480)
        offset = round(cue * rate)
        track[offset : offset + len(clip)] = clip * (0.129 / np.sqrt(np.mean(clip**2)))
    return track


if __name__ == "__main__":
    if take.exists():
        raise SystemExit("Archive existing take before generating another.")
    generate()
    print(
        "Listen and check against script. Adjust dialogue cue boundaries before rendering."
    )
