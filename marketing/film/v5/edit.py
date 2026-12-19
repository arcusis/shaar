# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Generate the sound handoff and Gate A reading copies from one timeline."""

import os
import json
from pathlib import Path

root = Path(__file__).resolve().parents[1]
out = root / "output/v5"
out.mkdir(parents=True, exist_ok=True)
script = root / "narration.json"
lines = json.loads(script.read_text())
shots = [
    (
        0,
        "Before opening",
        "Dolly across a sunlit studio desk. The Alder preview is due today. Three generic Mac browser windows crowd the display with Studio mail, a personal calendar and the client portal.",
    ),
    (
        4,
        "Three identities",
        "Rack past stacked profile pickers to a terminal link for the garden preview. Browser shapes stay unbranded.",
    ),
    (
        8,
        "Wrong door",
        "Click the preview URL. The handshake lands on Personal. Hold “You’re signed in as the wrong account.” Push into the reflected green light.",
    ),
    (
        16,
        "Launch",
        "Dim desktop. Rebuild LaunchExperience’s breathing twelve-point emerald orb, swell and edge-to-edge silk flood in dimensional glass. Compress the native opening proportionally.",
    ),
    (
        21,
        "The name",
        "App icon and שער spring in. Stagger the native line “A gateway to your web.” across luminous silk.",
    ),
    (
        25,
        "Through",
        "Silk parts at the arch. Glide between layered jade and pearl ribs into morning light over the garden.",
    ),
    (
        28,
        "Accounts",
        "Real onboarding. Reveal Google, Microsoft and Apple inside the chooser. Open Microsoft personal and work or school (Entra) choices. Cut on confirmation, never show credentials.",
    ),
    (
        33,
        "Spaces",
        "Set a briefcase and ocean tint for Studio. Match the picker to forest leaf for Alder and rose house for Home. Show distinct accounts.",
    ),
    (
        38,
        "Library",
        "Open Library → Spaces. A sideways truck across the cards resolves into a click on Alder.",
    ),
    (
        43,
        "One click",
        "Match sidebar positions. Home becomes Alder. Its Favorites row replaces the personal row above the Space title.",
    ),
    (
        47,
        "Order",
        "Pin Brief, put it in Opening day. Tidy groups the loose research tabs.",
    ),
    (
        52,
        "Two views",
        "Split the brief and the client preview. Move the seam so the launch headline has room.",
    ),
    (
        57,
        "Move",
        "Drag an ordinary tab from Studio into Proofs, a second Space on the same Studio profile. Follow it there.",
    ),
    (
        60,
        "Find",
        "Command-T. Type “garden”. Nativ finds the open Alder page across Spaces. Return focuses its owner.",
    ),
    (66, "Recover", "Close the preview and reopen it in Alder with Shift-Command-T."),
    (
        70,
        "Same link",
        "Return to the opening terminal. Follow the identical link with a unique connected account hint. Smart Mini selects Alder and opens the preview signed in.",
    ),
    (
        78,
        "One sign-in",
        "Settings → Extensions. Promote a compatible example via Make Global. Open the right-hand extension drawer. Carry its chrome.storage session into Studio.",
    ),
    (
        84,
        "Management",
        "Hold the dock while switching apps. Return to Settings → Extensions and change the enabled state for one profile.",
    ),
    (
        87,
        "Call",
        "At the fictional Huddle site choose Allow for camera and microphone. Match to rejoining the same origin and profile without the repeat prompt.",
    ),
    (
        93,
        "Keep the room",
        "Truck between displays. While call remains visible, changing key window alone does nothing. Switch away from its tab and the active call enters Picture in Picture over the brief.",
    ),
    (
        99,
        "Video",
        "Back to Tab. Cut to the audible garden film. Switch tabs for automatic PiP, return and take the player into native fullscreen.",
    ),
    (
        102,
        "Keep awake",
        "Pull out from the garden film to General settings. Reveal sleeping timeout and the garden site in the stay-awake list.",
    ),
    (
        108,
        "Inspect",
        "Return to the Alder build. Crosshair picks the headline. Lock the h1 and see native layout dimensions in the dock.",
    ),
    (
        113,
        "Prompt",
        "Copy for AI. A deliberate paste places a heading image and Markdown excerpt in a neutral composer. Type “Keep the title on one line.” No automatic send.",
    ),
    (
        120,
        "Page",
        "Select Page. Travel across Tech stack and Vitals into Network. Pick the delayed garden image request.",
    ),
    (
        124,
        "Diagnose",
        "Console and Storage details remain with the same page. Show Bug report export locally.",
    ),
    (
        128,
        "Components",
        "Match-cut the bundled React, Vue and Angular DevTools on three corresponding builds. Return to the selected headline in the corrected preview.",
    ),
    (
        136,
        "Control",
        "Open native site controls. Review microphone and camera permissions. Cut to the HTTPS-first warning on an insecure destination. Go back.",
    ),
    (
        140,
        "Private",
        "Open a private window. Hold the native protection rows. Close to return to regular work.",
    ),
    (
        143,
        "Two directions",
        "Match into the Hebrew launch of the same workspace, sidebar mirrored. With Hebrew input active, Command-T still opens Nativ.",
    ),
    (
        150,
        "Homeward",
        "Close through the garden arch. The final sun resolves into the Shaar mark.",
    ),
    (
        153,
        "Lockup",
        "Shaar. Your gateway to the web. Free for Mac. shaar.arcusis.com. Let morning air and the last note decay.",
    ),
]


def frame(beat):
    return int(beat * 14.0625 + 0.5)


# Each sequence starts on a beat. Cut to a closer view or a response
# after two beats, with single beats for the last accent of an odd phrase.
boundaries = [b for b, n, a in shots] + [160]
angles = [
    ["Studio desk", "Three overlapping browsers"],
    ["Profile pickers", "Terminal preview link"],
    ["Click link", "Personal account", "Wrong-account message", "Green reflection"],
    ["Dim desktop", "Breathing orb", "Silk flood"],
    ["Icon and Hebrew name", "Headline cascade"],
    ["Arch opens", "Flight over the path"],
    ["Account chooser", "Microsoft sign-in", "Personal and Entra choices"],
    ["Studio briefcase", "Alder leaf", "Home house"],
    ["Library drawer", "Three Space cards", "Alder selection"],
    ["Sidebar switch", "Favorites change"],
    ["Pin brief", "Opening day folder", "Tidy groups tabs"],
    ["Split command", "Brief and preview", "Divider release"],
    ["Drag tab", "Drop into Proofs"],
    ["Command-T", "Garden results", "Focus Alder"],
    ["Close preview", "Reopen last tab"],
    ["Same terminal URL", "Smart Mini", "Alder account", "Signed-in preview"],
    ["Make Global", "Right-hand drawer", "Session in Studio"],
    ["Dock stays open", "Per-profile toggle"],
    ["Huddle permissions", "Rejoin review", "Camera and mic active"],
    ["Two displays", "Switch tab", "Call over brief"],
    ["Return and video PiP", "Native fullscreen"],
    ["General settings", "Sleeping timeout", "Stay-awake list"],
    ["Element picker", "Lock heading", "Layout dimensions"],
    ["Copy for AI", "Paste details", "Type request", "Prompt ready"],
    ["Tech stack and Vitals", "Slow image request"],
    ["Console and Storage", "Bug report export"],
    ["React", "Vue", "Angular", "One-line headline"],
    ["Site controls", "HTTPS-first warning"],
    ["Private window", "Protection rows"],
    ["Hebrew workspace", "Mirrored sidebar", "Command-T", "Nativ in Hebrew"],
    ["Garden return", "Sun through arch"],
    ["Shaar mark", "Gateway line", "Free for Mac", "Address holds"],
]
cuts = []
for (start, name, _), end, views in zip(shots, boundaries[1:], angles, strict=True):
    for beat, view in zip(range(start, end, 2), views, strict=True):
        cuts.append([frame(beat), name + " / " + view])
shots = [(frame(b), n, a) for b, n, a in shots]
events = {
    "clicks": [
        (76, "profile picker"),
        (116, "terminal link"),
        (430, "Microsoft"),
        (458, "work or school"),
        (484, "icon"),
        (512, "color"),
        (537, "Library"),
        (553, "Spaces"),
        (600, "Alder"),
        (622, "sidebar switch"),
        (665, "pin"),
        (692, "folder drop"),
        (707, "Tidy"),
        (739, "split"),
        (783, "divider release"),
        (833, "Space drop"),
        (846, "Command-T"),
        (910, "Return"),
        (932, "close"),
        (953, "Shift-Command-T"),
        (1000, "same link"),
        (1107, "Make Global"),
        (1138, "drawer"),
        (1172, "Studio"),
        (1195, "Extensions"),
        (1211, "profile toggle"),
        (1246, "allow devices"),
        (1282, "rejoin"),
        (1350, "switch tab"),
        (1393, "back to tab"),
        (1405, "video PiP"),
        (1416, "return"),
        (1426, "fullscreen"),
        (1449, "General"),
        (1487, "stay awake"),
        (1527, "picker"),
        (1553, "lock heading"),
        (1594, "copy"),
        (1619, "paste"),
        (1690, "Page"),
        (1706, "Vitals"),
        (1724, "Network"),
        (1745, "Console"),
        (1760, "Storage"),
        (1778, "Bug report"),
        (1805, "React"),
        (1834, "Vue"),
        (1862, "Angular"),
        (1914, "site controls"),
        (1962, "back"),
        (1971, "private"),
        (2005, "close"),
        (2062, "Command-T"),
    ],
    "logos": [
        (295, "launch icon and Hebrew name"),
        (306, "native headline cascade"),
        (2152, "final Shaar lockup"),
        (2198, "Free for Mac"),
        (2206, "URL"),
    ],
    "typing": [(88, 110, "CLI"), (857, 885, "garden"), (1634, 1678, "design request")],
    "hits": [
        0,
        116,
        225,
        295,
        352,
        394,
        605,
        731,
        1009,
        1109,
        1350,
        1426,
        1553,
        1619,
        1884,
        2109,
        2152,
    ],
    "whooshes_land_on": [
        56,
        113,
        225,
        287,
        352,
        394,
        534,
        605,
        731,
        833,
        984,
        1009,
        1172,
        1308,
        1350,
        1426,
        1519,
        1619,
        1688,
        1800,
        1913,
        2011,
        2109,
        2152,
    ],
}
frames = [
    (181, "Wrong door"),
    (323, "Launch silk"),
    (371, "Threshold"),
    (577, "Library"),
    (774, "Side by side"),
    (1378, "Review call"),
    (1573, "Inspector"),
    (2217, "Finale"),
]
data = dict(
    project="Shaar film v5 • Opening day",
    gate="LOCKED • 75 s final picture • approved fast cut 3 timings unchanged",
    fps=30,
    frame_origin=0,
    frames=2250,
    duration_seconds=75,
    vertical_source_frames=[[0, 366], [577, 956], [2095, 2250]],
    bpm=128,
    beat_frames=14.0625,
    notes="Zero-based, inclusive in, exclusive out. Hits and clicks are frames. Fast cut. 160 beats at 128 BPM. Stop before Meet Shaar. Brisk, clear male Orus, sha-AR. Carry lines over cuts. Narration times in seconds. 48 kHz stereo.",
    narration_file=str(script),
    narration=lines,
    cuts=cuts,
    shots=[
        {"start_frame": i, "end_frame": j, "name": n, "action": a}
        for (i, n, a), j in zip(shots, [x[0] for x in shots[1:]] + [2250])
    ],
    style_frames=frames,
    **events,
)
assert all(s["start_frame"] < s["end_frame"] for s in data["shots"])
cue = Path(os.environ["SHAAR_SOUND_SESSION"]).parent / "film-cues.json"
cue.parent.mkdir(parents=True, exist_ok=True)
cue.with_suffix(".tmp").write_text(json.dumps(data, indent=2, ensure_ascii=False))
cue.with_suffix(".tmp").replace(cue)
(out / cue.name).write_bytes(cue.read_bytes())


def tc(frame):
    return f"{frame // 1800:02}:{frame // 30 % 60:02}:{frame % 30:02}"


(out / "Script.md").write_text(
    "# Shaar  /  Opening day\n\nGate A · 75 seconds · 30 fps · 128 BPM · Orus · sha-AR\n\nBrisk, clear delivery. Carry each thought over the next cut. Leave a breath before “Meet Shaar.”\n\nA designer has one morning to get a garden homepage ready for client review. A preview link fails in the wrong account. The same link returns halfway through the film and opens the right door.\n\n"
    + "".join(
        f"**{tc(round(t * 30))}**  {line.replace('Sha-ar', 'Shaar')}\n\n"
        for t, line in lines
    )
)
(out / "Shots.md").write_text(
    "# Opening day  /  Camera and action\n\n75 seconds at 128 BPM. 32 sequences, 88 shots. Times in minutes, seconds and frames at 30 fps. Out points exclusive. One camera follows the light from desk to garden and back.\n\n"
    + "".join(
        f"### {tc(s['start_frame'])} – {tc(s['end_frame'])}   {s['name']}\n\n{s['action']}\n\n"
        for s in data["shots"]
    )
    + "## Cut list\n\n"
    + "".join(f"{tc(t)} · {name}  \n" for t, name in cuts)
    + "\n## Style frames\n\n"
    + "".join(f"{i:02} · {tc(t)} · {name}\n\n" for i, (t, name) in enumerate(frames, 1))
)
