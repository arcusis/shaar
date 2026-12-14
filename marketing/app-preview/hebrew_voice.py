# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Record Hebrew lines separately and audit each take against blind transcription."""

import base64
import json
import os
import re
import sys
import urllib.request
from pathlib import Path

root = Path("output-he/voice")
cues = [
    (0.12, "כל הפרופילים שלך. דפדפן אחד."),
    (2.85, "עוברים ביניהם בלחיצה אחת."),
    (5.35, "חיפוש אחד בכל המרחבים."),
    (8.15, "פותחים דפים זה לצד זה."),
    (11.05, "המסמך תמיד בהישג יד."),
    (13.04, "המועדפים באים איתך."),
    (15.65, "קישורים נפתחים במרחב המתאים."),
    (19.1, "מצטרפים לפגישה."),
    (21.85, "השיחה נשארת מול העיניים."),
    (24.55, "בוחרים אלמנט ומקבלים הנחיה מוכנה."),
    (28.32, "שער."),
]


def transcribe(path):
    prompt = (
        "Transcribe all speech verbatim, including mistakes and directions, in the "
        "original language. Use Hebrew script for Hebrew. Return JSON with text, "
        "phonetic (Latin syllables, stress capitalized), and issues (voice, "
        "pronunciation, clipping or extraneous sounds)."
    )
    audio = base64.b64encode(path.read_bytes()).decode()
    body = {
        "contents": [
            {
                "parts": [
                    {"text": prompt},
                    {"inlineData": {"mimeType": "audio/wav", "data": audio}},
                ]
            }
        ],
        "generationConfig": {
            "responseMimeType": "application/json",
            "temperature": 0,
            "responseSchema": {
                "type": "OBJECT",
                "properties": {
                    "text": {"type": "STRING"},
                    "phonetic": {"type": "STRING"},
                    "issues": {"type": "ARRAY", "items": {"type": "STRING"}},
                },
                "required": ["text", "phonetic", "issues"],
            },
        },
    }
    request = urllib.request.Request(
        "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash:generateContent",
        data=json.dumps(body).encode(),
        headers={
            "Content-Type": "application/json",
            "x-goog-api-key": os.environ["GEMINI_API_KEY"],
        },
    )
    with urllib.request.urlopen(request, timeout=120) as response:
        return json.loads(
            json.load(response)["candidates"][0]["content"]["parts"][0]["text"]
        )


def words(text):
    return re.sub(r"[^א-תA-Za-z0-9]", "", text)


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sound"))
    from voice import STYLE, record

    root.mkdir(parents=True, exist_ok=True)
    for i, (_, line) in enumerate(cues):
        if sys.argv[1:] and str(i) not in sys.argv[1:]:
            continue
        path = root / f"{i:02}.wav"
        record(
            path,
            "שָׁא… אָר!" if i == 10 else line,
            "Male Israeli brand signature. Exactly two syllables. First syllable very short, quiet sha. Second syllable long, louder, rising AAR with Israeli r. Final stress, milra. Say nothing else."
            if i == 10
            else STYLE
            + " Native male Israeli Hebrew, modern Tel Aviv pronunciation, 165 words per minute. Address a man. Stress the SECOND syllable of the brand name, sha-AR, with a clear final Israeli R. Speak only the transcript.",
        )
        receipt = path.with_suffix(".json")
        if not receipt.exists():
            receipt.write_text(json.dumps(transcribe(path), ensure_ascii=False))
        check = json.loads(receipt.read_text())
        print(i, words(check["text"]) == words(line), check, flush=True)
