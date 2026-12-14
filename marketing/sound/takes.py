# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Record isolated source reels with Lyria."""

import base64
import json
import os
import sys
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ORIGINAL = (
    "Original instrumental solo stem for a film about passing through a gate into "
    "morning sunlight. D major, D pedal, 120 BPM 4/4 straight, 32 seconds, "
    "downbeat at zero. No voice, no backing track. "
)
FAST = (
    "128 BPM, D minor, exact 4/4 grid, first transient at zero. Original isolated instrumental "
    "stem for a bright kinetic launch film. No vocals. No accompaniment. "
)
FAST_PARTS = {
    "motor": "Close, dry analog arpeggiator, rapidly interlocked sixteenth notes. D3 A3 E4 D4. "
    "Glassy rounded plucks with a trace of saturation. Open filter over sixteen bars. No drums.",
    "kit": "Only tight forward-driving acoustic and electronic percussion, short punchy kick, "
    "crisp rim backbeats, brushed shakers, syncopated cut-paper sounds, escalating tom fill. No bass.",
    "lift": "Spiccato string section only. Strongly accented sixteenth-note ostinato on D and A, "
    "violas and cellos handing off to violins, blossoming into a soaring sustained D add9 ending.",
}
PARTS = {
    "bed": "Divisi muted cellos and bowed glass only. D2 A2 open fifth gradually opens into "
    "luminous Dadd9 harmonics, high sul tasto strings bloom then recede. Legato, no attacks.",
    "pulse": "Percussion only. Dry low felt kick every quarter, syncopated brushed paper, "
    "precise sixteenth ticks on walnut. Start skeletal, build interlocking shifting accents. No fills.",
    "lead": "Solo intimate felt piano, close dry hammers. Single notes D4 A4 E5 F#5, "
    "quarter quarter eighth dotted quarter. Repeat with two bars of silence between phrases. No chords.",
    "hit": "Isolated cinematic impacts spaced four seconds apart, silence between. "
    "A deep tuned D1 drum, struck bronze halo and air moving in a vast wood hall, decay to silence.",
    "drive": "Solo analog bass sequencer. Rounded plucked D2 and D3 octaves on offbeat eighths, "
    "growing from dark muted lowpass to bright and urgent, no drums.",
}


def record(job):
    part, index = job
    path = Path(sys.argv[1]) / f"{part}{index}.mp3"
    if path.exists():
        return
    model = ["lyria-3.5", "lyria-3-pro-preview"][index]
    path.parent.mkdir(parents=True, exist_ok=True)
    prompt = FAST + FAST_PARTS[part] if part in FAST_PARTS else ORIGINAL + PARTS[part]
    req = urllib.request.Request(
        f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent",
        data=json.dumps({"contents": [{"parts": [{"text": prompt}]}]}).encode(),
        headers={
            "Content-Type": "application/json",
            "x-goog-api-key": os.environ["GEMINI_API_KEY"],
        },
    )
    for _ in range(3):
        with urllib.request.urlopen(req, timeout=600) as response:
            candidate = json.load(response)["candidates"][0]
        for item in candidate.get("content", {}).get("parts", []):
            audio = item.get("inlineData", {})
            if audio.get("mimeType") == "audio/mpeg":
                path.write_bytes(base64.b64decode(audio["data"]))
                return
    raise RuntimeError(f"No audio for {path.name}")


if __name__ == "__main__":
    with ThreadPoolExecutor(2) as pool:
        list(
            pool.map(record, [(p, i) for i in range(2) for p in [*FAST_PARTS, *PARTS]])
        )
