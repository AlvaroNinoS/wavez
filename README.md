# Wavez

Grabadora de audio para macOS con interfaz oscura y colores vivos. Elige qué grabar:

- **Audio interno**: todo el sistema o solo una app concreta (ScreenCaptureKit).
- **Audio externo**: cualquier micrófono o entrada conectada.
- Ambos a la vez se mezclan en un único `.m4a` en `~/Music/Wavez`.

## Compilar

Requiere macOS 14+ y las Command Line Tools / Xcode.

```bash
./build.sh
open build/Wavez.app
```

## Permisos

- **Grabación de pantalla y audio del sistema**: necesaria para el audio interno.
- **Micrófono**: necesaria para el audio externo.

La app se firma ad hoc, así que macOS puede volver a pedir el permiso tras recompilar.
