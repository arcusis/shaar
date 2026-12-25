# Shaar sound

Maintainer tools for the sound of the Shaar film and App Store preview. Their
inputs (recorded takes, cue sheets and the narration script) are not in this
repository, so they cannot be run from a clone.

Use a Python virtual environment with requirements.txt and FFmpeg on PATH.
Set SESSION to the sound directory. Its parent contains film-cues.json and
preview-cues.json. The film sheet points to the narration script.

The fast cut runs 160 beats in 75 seconds. The preview runs 64 beats in
30 seconds. Both scores use 128 BPM. The preview picture sheet retains its
120 BPM edit grid. Its frame numbers govern UI and logo sync.

For a remix, keep selected takes in SESSION/takes and the voice reel in
SESSION/fast-full.wav. Run from this directory.

```sh
python mix.py "$SESSION"
python verify.py "$SESSION/render"
```

Check the WAVs in render before replacing earlier masters. Each stem
starts at frame zero. Stems are pre-master and precede dialogue EQ on music.
The stereo masters include bus processing and independent loudness matching.

Only for a new recording session, set GEMINI_API_KEY and run the following
in a fresh session directory with cue sheets in its parent. These commands
call paid generation services.

```sh
python takes.py "$SESSION/takes"
python voice.py "$SESSION"
```

Generation varies each time. Audition fresh sources and update reel offsets,
pitches and EDITS in mix.py before mixing. Check each spoken line and both
name reads. Changes to picture require reviewing the score map, scene-specific
foley and pauses alongside the frame lists.
