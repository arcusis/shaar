# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Two arrangements of an original 120 BPM score. No sampled instruments."""

import wave

import numpy as np
from scipy import signal
from scipy.io import wavfile

rate = 48000
tau = np.pi * 2


def hz(midi):
    return 440 * 2 ** ((midi - 69) / 12)


def seconds(length):
    return np.arange(round(length * rate)) / rate


def envelope(t, attack, decay):
    return (1 - np.exp(-t / attack)) * np.exp(-t / decay) * np.clip((t[-1]-t)*24, 0, 1)


def arrange(social):
    rng = np.random.default_rng(234)
    length = 30 if social else 60
    start, lift, stop = (5, 19, 26) if social else (12, 39, 53)
    cuts = [5, 9, 13, 16, 19, 22, 26] if social else [9, 12, 18, 24, 30, 32, 35, 39, 45, 53]
    mix = np.zeros((length * rate, 2))

    def add(at, mono, pan=0):
        pos = round(at*rate)
        end = min(len(mix), pos+len(mono))
        if pos < end:
            mix[pos:end] += mono[:end-pos, None] * np.sqrt([1-pan, 1+pan])

    def air(at, duration, low, high, level, pan=0):
        t = seconds(duration)
        band = signal.butter(3, [low, high], fs=rate, btype="bandpass", output="sos")
        x = signal.sosfilt(band, rng.standard_normal(len(t)))
        add(at, level*x/x.std()*np.sin(np.pi*t/duration)**2, pan)

    def glass(at, note, level, pan, decay):
        t = seconds(decay*5)
        for ratio, amp in [(1, 1), (2.003, .37), (3.01, .16), (5.19, .055)]:
            phase = tau*hz(note)*ratio*t
            wave = np.sin(phase + .85*np.exp(-t*33)*np.sin(2*phase))
            add(at, level*amp*wave*envelope(t, .006, decay/ratio**.7), pan)

    # Wide bowed harmonics, slight drift between channels.
    chords = [(38, 45, 52, 57, 65), (34, 41, 50, 57, 60),
              (41, 48, 55, 60, 69), (36, 43, 50, 55, 64)]
    for bar, at in enumerate(range(0, stop, 4)):
        t = seconds(min(6, stop-at+.08))
        for j, note in enumerate(chords[bar % 4]):
            for side in (-1, 1):
                phase = tau*hz(note)*(1+side*.0018)*t + .27*np.sin(2.7*t+j)
                pad = np.sin(phase)+.26*np.sin(2*phase)+.11*np.sin(3*phase)
                shape = np.clip(t/1.7, 0, 1)*np.clip((t[-1]-t)/1.8, 0, 1)
                add(at, (.038 if j < 2 else .021)*shape*pad, side*.72)
    air(0, start, 310, 2100, .013)
    for at, note in [(1, 74), (2.5, 81), (3, 76), (stop, 74), (stop+.5, 81), (stop+1, 76)]:
        glass(at, note, .083, -.22 if note==74 else .25, 1.2)

    # Accelerate the ostinato into the return through the gateway.
    for i, at in enumerate(np.arange(start, stop, .25)):
        root, fifth, third, high, top = chords[int(at//4) % 4]
        if not social and 30 <= at < 35:
            continue
        if i%4 == 0 or (at >= lift and i%2 == 0):
            t = seconds(.43)
            add(at, .31*np.sin(tau*(48*t+2.8*(1-np.exp(-t*43))))*envelope(t, .002, .095))
        if i%2 == 1:
            t = seconds(.24)
            phase = tau*hz(root-12)*t
            add(at, .158*(np.sin(phase)+.48*np.sin(2*phase)+.24*np.sin(3*phase))*envelope(t,.012,.125))
        if i%8 in (0,3,6) or at >= lift:
            note = [high, third, fifth, top, third, high, top, fifth][i%8]
            glass(at, note+(12 if i%8 in (3,6) else 0), .071, .47*np.sin(i), .31)
        if at >= lift:
            air(at+.09, .068, 6800, 12000, .016 if i%2 else .008, .38*(-1)**i)

    for n, at in enumerate(cuts):
        if at in (cuts[0], lift, stop):
            air(at-1.36, 1.93, 155, 980, .032)
            air(at-.44, .78, 1800, 6000, .008, .37)
        elif n % 2:
            air(at-.35, .56, 410, 2250, .016, -.45)
        else:
            glass(at-.25, 76, .046, .36, .12)
        t = seconds(1.6)
        add(at, .29*np.sin(tau*(36.7*t+1.8*(1-np.exp(-t*21))))*envelope(t,.004,.42))
        glass(at, [86, 69, 76, 81, 74, 76, 69][n % 7], .039, -.25, .48)
    for at in ([9,9.09] if social else [18,18.09,32,35]):
        air(at, .048, 1200, 4800, .054)

    for ch in range(2):
        t = seconds(2.8)
        impulse = rng.standard_normal(len(t))*envelope(t,.025,.43)
        impulse = signal.sosfilt(signal.butter(2,[270,7300],fs=rate,btype="bandpass",output="sos"),impulse)
        wet = signal.fftconvolve(mix[:,ch], impulse / np.linalg.norm(impulse))
        mix[:,ch] += wet[:len(mix)]*.19
    mix *= np.clip((length-seconds(length))[:,None]/1.25, 0, 1)
    master = .905*np.tanh(1.88*mix)
    wavfile.write(f"output/cache/{length}.wav", rate, master.astype("float32"))
    if not social:
        with wave.open("output/cache/Algieba-line.wav") as source:
            assert source.getsampwidth() == 2 and source.getnchannels() == 1
            sr = source.getframerate()
            line = np.frombuffer(source.readframes(source.getnframes()), dtype="<i2")
        line = signal.resample_poly(line.astype(float), rate, sr)
        assert 1 < len(line)/rate < 3, "Review generated narration before mixing"
        line *= np.clip(seconds(len(line)/rate)/.007, 0, 1)
        line *= np.clip(seconds(len(line)/rate)[::-1]/.038, 0, 1)
        line *= .53/np.max(np.abs(line))
        pos = 55*rate
        master[pos:pos+len(line)] += line[:,None]
        wavfile.write("output/cache/voice.wav",rate,master.astype("float32"))


arrange(False)
arrange(True)
