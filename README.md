# Wavez

Grabadora de audio para macOS con interfaz oscura y colores vivos. Elige qué grabar:

- **Audio interno**: todo el sistema o solo una app concreta (ScreenCaptureKit).
- **Audio externo**: cualquier micrófono o entrada conectada.
- Ambos a la vez se mezclan en un único `.m4a` en `~/Music/Wavez`.

Dos pestañas: **Recorder** (grabar) y **Editor** (recortar y exportar).

- **Recorte**: arrastra los tiradores sobre la onda y escucha la selección antes de exportar.
- **Formatos de exportación**: AAC (.m4a), Apple Lossless (.m4a), WAV, AIFF y FLAC. MP3 no está disponible porque macOS no incluye codificador MP3.
- Puedes abrir cualquier archivo de audio con «Abrir…».

## Capturas

<p align="center">
  <img src="docs/screenshots/recorder.png" alt="Pestaña Recorder de Wavez" width="48%">
  <img src="docs/screenshots/editor.png" alt="Pestaña Editor de Wavez" width="48%">
</p>

## Compilar

Requiere macOS 13 (Ventura) o superior y las Command Line Tools / Xcode.

```bash
./build.sh
open build/Wavez.app
```

## Permisos

- **Grabación de pantalla y audio del sistema**: necesaria para el audio interno.
- **Micrófono**: necesaria para el audio externo.

La app se firma ad hoc, así que macOS puede volver a pedir el permiso tras recompilar.

## Licencia

El código se distribuye bajo licencia [MIT](LICENSE). El nombre «Wavez» y los archivos de logo
(`Resources/Wavez-logo.svg`, `Resources/icono-wavez.svg`) no están cubiertos por la licencia MIT.
