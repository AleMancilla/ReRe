# Grabadora

App de escritorio en Swift y SwiftUI para macOS 15 o posterior. Graba un monitor completo junto con el audio del sistema y el micrófono de entrada predeterminado.

## Uso

1. Abre `Grabadora.app` y pulsa **Grabar**. Elige un monitor completo en el selector de macOS y confirma la selección.
2. Si macOS te pide permiso para el micrófono, concédelo para incluir tu voz.
3. Al iniciar la captura, Grabadora minimiza sus ventanas de grabación y muestra un control flotante. Arrástralo por el agarre de la izquierda para colocarlo donde quieras. Los iconos abren **Notas** o **Transcripción** en la misma ventana.
4. Pulsa **Pausar** y **Reanudar** en el control flotante cuando lo necesites. Lo ocurrido durante la pausa queda fuera del MP4 y de la transcripción. Las marcas de tiempo siguen la línea de tiempo del video guardado.
5. Pulsa **Detener**. El control flotante desaparece, **Notas y transcripción** se cierra y Grabadora vuelve a mostrarse mientras guarda el video. En **Historial**, elige un video y pulsa una nota para saltar a su posición.

En la pestaña **Notas**, escribe y pulsa **Enter** para guardar la nota con su posición. Si el control flotante o la ventana de notas están sobre el monitor capturado, pueden verse en el video.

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

## Buscar en el historial

En **Historial**, escribe una palabra o frase en **Buscar texto**. Puedes buscar en todo el historial o limitarte a notas, transcripciones o informes guardados. Pulsa un resultado para abrir el contenido y saltar a su marca de tiempo cuando esté disponible. La búsqueda se ejecuta en el Mac y admite consultas con o sin tildes.

## Nombres de reuniones

En **Historial**, las grabaciones muestran la fecha, la hora en formato de 24 horas y su código corto, por ejemplo `06-12-26 09:53 · 60259D9B`. Para cambiar el nombre, selecciona la reunión y pulsa el lápiz o usa **Renombrar…** en su menú contextual. En el mismo diálogo puedes restaurar el nombre predeterminado.

El nombre personalizado se guarda en un archivo `.meeting.json` junto al MP4. Si trasladas una reunión, lleva también ese archivo junto con sus notas, transcripción e informes.

## Compilar

Abre `Grabadora.xcodeproj` en Xcode 26 o posterior, selecciona el esquema **Grabadora** y pulsa **⌘R**. También puedes compilar desde la terminal:

```sh
xcodebuild -project Grabadora.xcodeproj -scheme Grabadora \
  -configuration Release -derivedDataPath .build \
  -destination 'generic/platform=macOS' ARCHS='arm64 x86_64' build
```

El paquete queda en `.build/Build/Products/Release/Grabadora.app`.
