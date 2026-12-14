# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Assemble two-syllable reads from the reviewed Charon pickups only."""

from pathlib import Path

import numpy as np
from scipy.io import wavfile

cache = Path("output/cache")
rate, intro = wavfile.read(cache / "pickup-intro.wav")
sr, outro = wavfile.read(cache / "pickup-end.wav")
assert rate == sr == 24000 and len(intro) == 44423 and len(outro) == 115463

# Repeat the same intact pronunciation at both hits. Cuts fall in silence
# after “Meet” and before “Your gateway” in these two performances.
wavfile.write(cache / "brand-02.wav", rate, intro)
wavfile.write(cache / "brand-11.wav", rate, np.r_[intro[15400:40800], outro[28680:]])
