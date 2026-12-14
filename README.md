# Wavez

**English** · [Español](README.es.md)

Audio recorder and editor for macOS with a dark interface and vivid colors. You choose what to record.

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
- Export formats: AAC (.m4a), Apple Lossless (.m4a), WAV, AIFF and FLAC. MP3 is not available because macOS ships no MP3 encoder.
- Open any audio file with "Open…".

**Languages**: English and Spanish. Wavez follows your macOS language.

## Build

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
