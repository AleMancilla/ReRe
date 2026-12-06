# Grabadora

App de escritorio en Swift y SwiftUI para macOS 15 o posterior. Graba un monitor completo junto con el audio del sistema y el micrófono de entrada predeterminado.

## Uso

1. Abre `Grabadora.app` y pulsa **Grabar**. Elige un monitor completo en el selector de macOS y confirma la selección.
2. Si macOS te pide permiso para el micrófono, concédelo para incluir tu voz.
3. En **Notas y transcripción**, elige la pestaña **Notas**, escribe y pulsa **Enter**. La nota se guarda en ese momento con su posición en el video. Durante la grabación puedes volver a abrir esa ventana con **Notas y transcripción**.
4. Pulsa **Detener**. **Notas y transcripción** se cierra mientras se guarda el video. En **Historial**, elige un video y pulsa una nota para saltar a su posición. Puedes ver allí también los videos grabados con versiones anteriores.

El video se guarda localmente como MP4/H.264, con hasta 1920 × 1080 píxeles y 30 fps. Se conserva la proporción de la pantalla. Los indicadores de audio se activan al recibir datos de cada fuente.

**Abrir carpeta** lleva a `~/Movies/Grabadora`. Para cada sesión con notas, la carpeta contiene un `.mp4` y un `.notes.json` con el mismo nombre base. El JSON contiene el texto y la posición en segundos desde el inicio del video. Si los mueves o renombras, conserva ambos archivos juntos y con el mismo nombre base.

## Transcripción en vivo

En un Mac compatible con macOS 26 o posterior, Grabadora prepara **Español** al abrirse. Puedes elegir **Inglés** o desactivar la transcripción antes de pulsar **Grabar**. La primera vez, macOS puede necesitar descargar el modelo del idioma. El reconocimiento se ejecuta en el Mac cuando el modelo está disponible.

La pestaña **Transcripción** muestra el texto del audio del sistema y del micrófono en frases breves. Las frases preliminares se corrigen a medida que llega más audio. Cada frase confirmada se guarda con su posición en un archivo `.transcript.json` del mismo nombre base que el MP4. En **Historial**, elige **Transcripción** y pulsa una frase para ir a ese momento del video.

## Informes de reuniones

1. Abre [Ollama](https://ollama.com/download/mac). Grabadora se comunica con Ollama en `127.0.0.1:11434` y usa los modelos descargados en el Mac.
2. En **Historial**, abre una grabación con notas o transcripción y elige **Informe**.
3. En la pestaña **Qwen3.5 4B** o **Qwen3.5 9B**, elige **Daily** o **Coordinación** y pulsa **Generar informe**. Si falta el modelo, usa **Descargar modelo** en su pestaña.
4. Lee el objetivo, los temas, los acuerdos y las tareas en el informe. Marca las tareas completadas en la lista. Abre **Fuentes** para leer las citas y pulsa su marca de tiempo para saltar al video. **Copiar informe** lleva el borrador en Markdown al portapapeles, con sus casillas.

Cada combinación de modelo y tipo de reunión guarda un archivo separado junto al MP4, como `.report.4b.daily.json` y `.report.9b.daily.json`. Los archivos guardan también el tiempo de generación y la versión de la plantilla para comparar resultados. La generación se inicia desde el historial una vez guardada la grabación.

## Compilar

Abre `Grabadora.xcodeproj` en Xcode 26 o posterior, selecciona el esquema **Grabadora** y pulsa **⌘R**. También puedes compilar desde la terminal:

```sh
xcodebuild -project Grabadora.xcodeproj -scheme Grabadora \
  -configuration Release -derivedDataPath .build \
  -destination 'generic/platform=macOS' ARCHS='arm64 x86_64' build
```

El paquete queda en `.build/Build/Products/Release/Grabadora.app`.
