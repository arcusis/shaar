# Shaar sound

Use a Python virtual environment with requirements.txt and FFmpeg on PATH.
Set SESSION to the sound directory. Its parent contains film-cues.json and
preview-cues.json. The film sheet points to the read-only narration script.

For a remix, keep the selected takes in SESSION/takes and the continuous
voice reel in SESSION/continuous.wav. Run from this directory.

```sh
python mix.py "$SESSION"
python verify.py "$SESSION/render"
```

Check the WAVs in render before replacing any shared masters. Each stem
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
