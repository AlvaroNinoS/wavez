# Wavez

**English** · [Español](README.es.md)

Audio recorder and editor for macOS with a dark interface and vivid colors. You choose what to record.

**[⬇ Download Wavez for macOS](https://github.com/AlvaroNinoS/wavez/releases/latest)** · macOS 13+ · Apple Silicon & Intel

<p align="center">
  <img src="docs/screenshots/recorder.png" alt="Wavez Recorder tab" width="48%">
  <img src="docs/screenshots/editor.png" alt="Wavez Editor tab" width="48%">
</p>

## Features

**Recorder**
- **Internal audio**: the whole system or just one app (ScreenCaptureKit).
- **External audio**: any microphone or input device.
- Both at once are mixed into a single `.m4a` in `~/Music/Wavez`.

**Editor**
- Crop by dragging the handles over the waveform, and preview the selection before exporting.
- **Zoom**: +/− buttons, trackpad pinch, "zoom to selection" and "show entire song". Scroll sideways with the trackpad or drag the position bar under the waveform to move around. Zoom in to see the beat grid and place the handles precisely.
- Click or drag anywhere on the waveform to move the playhead and play from that point (inside the selection when keeping).
- **Keep selection** or **Remove selection**: cut a fragment out of the middle of a song and join the rest (with a 5 ms fade at the join to avoid clicks).
- **Several cuts in one go**: press "Add another cut" (or "Add another piece" when keeping) to lock the current selection and pick another one. Locked cuts appear as chips: click one to adjust it, ✕ to delete it. Overlapping cuts are merged, and every join gets the same 5 ms fade.
- **Smart joins** (everything stays editable by hand):
  - **Crossfade** between the parts that remain: Off, one beat, one bar or a manual length in milliseconds. The overlap uses only audio you kept, never the part you removed, and is rounded to whole beats so the rhythm doesn't drift.
  - **Align joins** suggests, for each cut, the point where the music resumes (in whole beats, at most ±8) that sounds most like the audio before the cut, comparing harmony and level. It only moves a cut when the new join is clearly better, and it can be undone.
  - **Resume point** buttons move the end of the current cut one beat at a time; handles and chips still work as before.
  - **Hear joins** plays a few seconds around every join with the crossfade applied, and a dot shows whether each cut keeps the beat.
- **Tempo detection**: shows the song's BPM and draws the beat grid. The handles can snap to the nearest beat or bar. If the tempo is detected at half or double speed, fix it with the ½ and ×2 buttons. It is an estimate: it works best on music with a steady beat.
- Export formats: AAC (.m4a), Apple Lossless (.m4a), WAV, AIFF and FLAC. MP3 is not available because macOS ships no MP3 encoder.
- Open any audio file with "Open…".

**Languages**: English and Spanish. Wavez follows your macOS language.

## Build

Or just grab the ready-made app from the [latest release](https://github.com/AlvaroNinoS/wavez/releases/latest). It is not notarized: on first launch right-click → Open.

Requires macOS 13 (Ventura) or later and the Command Line Tools / Xcode.

```bash
./build.sh
open build/Wavez.app
```

## Permissions

- **Screen & System Audio Recording**: needed for internal audio.
- **Microphone**: needed for external audio.

The app is ad-hoc signed, so macOS may ask for the permission again after you rebuild.

## License

The code is released under the [MIT license](LICENSE). The "Wavez" name and the logo files
(`Resources/Wavez-logo.svg`, `Resources/icono-wavez.svg`) are not covered by the MIT license.
