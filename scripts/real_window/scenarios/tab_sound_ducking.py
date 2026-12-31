# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Tab sound ducking observations on hosted GitHub runners (#4632).

Runs only on hosted GitHub Actions runners (never on a developer Mac with paired audio devices).
Exercises two playing tabs, a third tab starting/pausing/ending, navigation in a playing tab,
and an AudioContext-only page observation.

Direct `setMediaDuckingMultiplier(0.10 -> 1.0)` round-trips are verified in
`Sources/ShaarVerification/MediaSessionProbe.swift` (using `ChromiumBridgeVerification`), and
multi-session `MediaSessionImpl` + `AudioFocusManager` + `ShaarDuckingController` multiplier math
is verified in `ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/media/shaar_media_ducking_unittest.cc`.
Shipping `Shaar.app` intentionally has no test-only ducking hook (`scripts/check-shipping-harness.py`),
and hosted macOS runners do not pre-grant TCC audio capture (`kTCCServiceAudioCapture`) needed by
`AudioHardwareCreateProcessTap` / `ScreenCaptureKit` to sample raw PCM output levels.
"""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import require_hosted_runner, wait_until
from evidence import Evidence
from scenarios.muted_tabs import heard, start, video
from steps import Case, run_cases, with_new_profile


TAB_A, TAB_B, TAB_C, WEBAUDIO = "duck-a", "duck-b", "duck-c", "duck-webaudio"


def two_tabs_and_third_tab_lifecycle(case: Case) -> None:
    case.browser.open(f"/tune.html?name={TAB_A}", TAB_A, "l")
    start(case, TAB_A)
    case.browser.open(f"/tune.html?name={TAB_B}", TAB_B)
    start(case, TAB_B)
    case.check("control: both playing tabs are audible", heard(case), case.desktop.sounding())
    vol_a = video(case, TAB_A).get("volume")
    vol_b = video(case, TAB_B).get("volume")
    case.check("page volumes remain at 1.0 before ducking", vol_a == 1 and vol_b == 1,
               {"tabA": vol_a, "tabB": vol_b})

    # Tab C starts, pauses, and closes while A and B continue playing.
    case.browser.open(f"/tune.html?name={TAB_C}", TAB_C)
    start(case, TAB_C)
    case.browser.click_page(TAB_C, "clip")
    wait_until(lambda: video(case, TAB_C)["paused"], 5)
    case.browser.close_tab()
    case.check("tabs A and B keep playing after tab C pauses and closes",
               not video(case, TAB_A)["paused"] and not video(case, TAB_B)["paused"])

    # Navigation inside tab A keeps page volume untouched.
    case.browser.open(f"/tune.html?name={TAB_A}-nav", f"{TAB_A}-nav", "l")
    start(case, f"{TAB_A}-nav")
    case.check("navigated tab A plays with page volume 1.0",
               video(case, f"{TAB_A}-nav").get("volume") == 1)

    case.not_tested(
        "shipping app live ducking trigger and PCM output level drop (1.0 -> 0.10 -> 1.0)",
        "Shipping Shaar.app has no user-facing/CLI ducking trigger yet (check-shipping-harness.py "
        "forbids test hooks in shipping bundles), and hosted macOS runners lack pre-granted "
        "kTCCServiceAudioCapture for AudioHardwareCreateProcessTap/ScreenCaptureKit PCM sampling; "
        "bridge round-trip is proven in ShaarVerification MediaSessionProbe.checkDucking and "
        "MediaSessionImpl/AudioFocusManager multiplier math in ShaarMediaDuckingTest.",
    )


def webaudio_observation(case: Case) -> None:
    case.browser.open(f"/webaudio-tone.html?name={WEBAUDIO}", WEBAUDIO, "l")
    clicked = case.browser.click_page(WEBAUDIO, "start")
    started = case.site.wait(WEBAUDIO, "webaudio", since=clicked, timeout=5)
    if not started:
        raise BrowserError("AudioContext page did not start")
    time.sleep(0.5)
    audible = heard(case)
    case.save("webaudio-observation.json", {
        "audioContextState": started["data"],
        "audible": audible,
        "sounding": case.desktop.sounding(),
    })
    case.check("AudioContext-only page starts and is observed", started["data"].get("state") == "running",
               {"audible": audible})


CASES = {
    "two playing tabs and third tab lifecycle": two_tabs_and_third_tab_lifecycle,
    "AudioContext page observation": webaudio_observation,
}


def run(browser: Browser, evidence: Evidence) -> None:
    require_hosted_runner()
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in CASES.items()})
