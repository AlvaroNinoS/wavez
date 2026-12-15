# Wavez

[English](README.md) · **Español**

Grabadora y editor de audio para macOS con interfaz oscura y colores vivos. Tú eliges qué grabar.

**[⬇ Descargar Wavez para macOS](https://github.com/AlvaroNinoS/wavez/releases/latest)** · macOS 13+ · Apple Silicon e Intel

<p align="center">
  <img src="docs/screenshots/recorder.es.png" alt="Pestaña Grabadora de Wavez" width="48%">
  <img src="docs/screenshots/editor.es.png" alt="Pestaña Editor de Wavez" width="48%">
</p>

## Funciones

**Grabadora**
- **Audio interno**: todo el sistema o solo una app (ScreenCaptureKit).
- **Audio externo**: cualquier micrófono o dispositivo de entrada.
- Si grabas ambos a la vez, se mezclan en un único `.m4a` en `~/Music/Wavez`.

**Editor**
- Recorta arrastrando los tiradores sobre la onda y escucha la selección antes de exportar.
- **Zoom**: botones +/−, pellizco en el trackpad, «zoom a la selección» y «ver la canción entera». Desplázate en horizontal con el trackpad o arrastra la barra de posición bajo la onda. Acerca para ver la rejilla de pulsos y colocar los tiradores con precisión.
- Haz clic o arrastra sobre la onda para mover la barra de reproducción y reproducir desde ese punto (dentro de la selección al conservar).
- **Conservar selección** o **Quitar selección**: elimina un fragmento del medio de una canción y une el resto (con un fundido de 5 ms en la unión para evitar chasquidos).
- **Varios cortes de una vez**: pulsa «Añadir otro corte» (o «Añadir otro fragmento» al conservar) para fijar la selección actual y elegir otra. Los cortes fijados aparecen como etiquetas: haz clic en una para ajustarla o en ✕ para borrarla. Los cortes que se solapan se unen y todas las uniones llevan el mismo fundido de 5 ms.
- **Uniones inteligentes** (todo se puede retocar a mano):
  - **Fundido cruzado** entre las partes que quedan: no, un pulso, un compás o una duración manual en milisegundos. El solape usa solo audio que conservas, nunca el que quitaste, y se redondea a pulsos enteros para que el ritmo no se descuadre.
  - **Alinear uniones** propone, para cada corte, el punto donde la música continúa (en pulsos enteros, como máximo ±8) que más se parece al audio previo al corte, comparando armonía y nivel. Solo mueve un corte si la nueva unión es claramente mejor, y se puede deshacer.
  - Los botones de **punto de reanudación** mueven el final del corte actual de pulso en pulso; los tiradores y las etiquetas siguen funcionando igual.
  - **Oír uniones** reproduce unos segundos alrededor de cada unión con el fundido aplicado, y un punto indica si cada corte mantiene el ritmo.
- **Detección de tempo**: muestra los BPM de la canción y dibuja la rejilla de pulsos. Los tiradores pueden ajustarse al pulso o al compás más cercano. Si detecta el tempo a la mitad o al doble, corrígelo con los botones ½ y ×2. Es una estimación: funciona mejor con música de pulso estable.
- Formatos de exportación: AAC (.m4a), Apple Lossless (.m4a), WAV, AIFF y FLAC. MP3 no está disponible porque macOS no incluye codificador MP3.
- Abre cualquier archivo de audio con «Abrir…».

**Idiomas**: inglés y español. Wavez sigue el idioma de tu macOS.

## Compilar

O descarga la app ya compilada desde la [última release](https://github.com/AlvaroNinoS/wavez/releases/latest). No está notarizada: la primera vez, clic derecho → Abrir.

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
