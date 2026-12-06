# ReRe

ReRe (RecResume) es una app de escritorio para grabar, transcribir y resumir reuniones de trabajo en el Mac. Vincula las notas, la transcripción y las fuentes del informe a la línea de tiempo del video, para que puedas volver al momento en que se discutió una decisión o se acordó una tarea.

## Para quién sirve

| Rol | Cómo puede usar ReRe |
| --- | --- |
| Personas que participan en una reunión | Escribir una nota rápida durante la conversación y recuperar después el contexto en el video. |
| Equipos de desarrollo y facilitadores de Scrum | Revisar avances, bloqueos y tareas pendientes después de una daily. |
| Responsables de producto y de proyecto | Recuperar decisiones, responsables y plazos mencionados durante una reunión de coordinación. |
| Personas que se perdieron una reunión | Leer el informe para ponerse al día y saltar a las fuentes para comprobar los puntos que les afectan. |

## Requisitos

- **Grabación, notas e historial** en macOS 15 o posterior. La captura usa el selector de pantalla de macOS y requiere acceso al micrófono.
- **Transcripción en vivo** en un Mac compatible con macOS 26 o posterior. El reconocimiento usa el modelo de idioma de macOS.
- **Informes con IA** con Ollama en ejecución y al menos uno de los modelos Qwen3.5 4B o 9B descargado. Los modelos pueden requerir conexión para la descarga inicial. [Descargar Ollama para macOS](https://ollama.com/download/mac)

## Uso

1. Abre `ReRe.app` y pulsa **Grabar**. Elige un monitor completo en el selector de macOS y confirma la selección.
2. Si macOS te pide permiso para el micrófono, concédelo para incluir tu voz.
3. Al iniciar la captura, ReRe minimiza sus ventanas de grabación y muestra un control flotante. Arrástralo por el agarre de la izquierda para colocarlo donde quieras. Los iconos abren **Notas** o **Transcripción** en la misma ventana.
4. Pulsa **Pausar** y **Reanudar** en el control flotante cuando lo necesites. Lo ocurrido durante la pausa queda fuera del MP4 y de la transcripción. Las marcas de tiempo siguen la línea de tiempo del video guardado.
5. Pulsa **Detener**. El control flotante desaparece, **Notas y transcripción** se cierra y ReRe vuelve a mostrarse mientras guarda el video. En **Historial**, elige una reunión y pulsa una nota o una frase de la transcripción para saltar a su posición.

En la pestaña **Notas**, escribe y pulsa **Enter** para guardar la nota con su posición. Si el control flotante o la ventana de notas están sobre el monitor capturado, pueden verse en el video.

El video se guarda localmente como MP4/H.264, con hasta 1920 × 1080 píxeles y 30 fps. Se conserva la proporción de la pantalla. Los indicadores de audio se activan al recibir datos de cada fuente.

## Transcripción en vivo

ReRe prepara **Español** al abrirse en un Mac compatible. Puedes elegir **Inglés** o desactivar la transcripción antes de pulsar **Grabar**. La primera vez, macOS puede necesitar descargar el modelo del idioma.

La pestaña **Transcripción** muestra el texto del audio del sistema y del micrófono en frases breves. Las frases preliminares se corrigen a medida que llega más audio. Cada frase confirmada se guarda con su posición en un archivo `.transcript.json` del mismo nombre base que el MP4. En **Historial**, elige **Transcripción** y pulsa una frase para ir a ese momento del video.

## Informes de reuniones

1. Abre Ollama. ReRe se comunica con su servicio local en `127.0.0.1:11434`.
2. En **Historial**, abre una grabación con notas o transcripción y elige **Informe**.
3. En la pestaña **Qwen3.5 4B** o **Qwen3.5 9B**, elige **Daily** o **Coordinación** y pulsa **Generar informe**. Si falta el modelo, usa **Descargar modelo** en su pestaña.
4. Lee el borrador y marca las tareas completadas. Abre **Fuentes** para cotejar decisiones, responsables y plazos con las notas y la transcripción. Pulsa una marca de tiempo para saltar al video. **Copiar informe** lleva el borrador en Markdown al portapapeles, con sus casillas.

**Daily** se centra en avances, bloqueos y próximas tareas. **Coordinación** recoge el objetivo, los temas, las decisiones y las acciones. Los informes pueden incluir puntos por investigar o confirmar cuando aparecen en las fuentes. Puedes comparar los borradores de los dos modelos en sus pestañas.

## Historial

En **Historial**, escribe una palabra o frase en **Buscar texto**. Puedes buscar en todo el historial o limitarte a notas, transcripciones o informes guardados. Pulsa un resultado para abrir el contenido y saltar a su marca de tiempo cuando esté disponible. La búsqueda se ejecuta en el Mac y admite consultas con o sin tildes.

En **Historial**, las grabaciones muestran la fecha, la hora en formato de 24 horas y su código corto, por ejemplo `06-12-26 09:53 · 60259D9B`. Para cambiar el nombre, selecciona la reunión y pulsa el lápiz o usa **Renombrar…** en su menú contextual. En el mismo diálogo puedes restaurar el nombre predeterminado.

Arrastra el separador para ajustar el ancho del reproductor. En **Informe**, usa **Ver video** para consultar el borrador y el video lado a lado, u **Ocultar video** para usar la vista amplia.

## Archivos y procesamiento local

**Abrir carpeta** lleva a `~/Movies/Grabadora`. ReRe conserva esa ruta para que las grabaciones hechas con las versiones anteriores aparezcan en el historial. Cada reunión tiene un MP4 y puede tener archivos auxiliares con el mismo nombre base.

| Archivo | Contenido |
| --- | --- |
| `.mp4` | Video, audio del sistema y micrófono. |
| `.notes.json` | Notas escritas y sus posiciones en el video. |
| `.transcript.json` | Frases confirmadas y sus posiciones en el video. |
| `.meeting.json` | Nombre personalizado de la reunión. |
| `.report.<modelo>.<tipo>.json` | Borrador, fuentes, tareas marcadas y metadatos de cada combinación de modelo y tipo de reunión. |

Si trasladas una reunión, conserva juntos sus archivos y sus nombres base. ReRe almacena todo en tu Mac. La transcripción se procesa con Speech y los informes se generan con Ollama local a partir de las notas y la transcripción.

## Organización del código

- `ReReApp.swift` y `RecordingControls.swift` coordinan las ventanas de SwiftUI y el control flotante de AppKit.
- `Recorder.swift` gestiona la captura con ScreenCaptureKit. `RecordingFragment.swift` reúne con AVFoundation los tramos grabados al pausar y reanudar.
- `LiveTranscript.swift` y `TranscriptAudio.swift` preparan el audio para el reconocimiento y vinculan cada frase con la línea de tiempo del video.
- `RecordingFiles.swift`, `RecordingSearch.swift` y `HistoryView.swift` gestionan los archivos de cada reunión, la búsqueda y la reproducción.
- `MeetingReport.swift` construye el borrador con citas a las fuentes. `OllamaClient.swift` comunica la app con Ollama y `ReportView.swift` presenta los informes y sus tareas.
- `Assets.xcassets/AppIcon.appiconset` contiene el icono y sus tamaños para macOS.

## Compilar

Abre `Grabadora.xcodeproj` en Xcode 26 o posterior, selecciona el esquema **ReRe** y pulsa **⌘R**. También puedes compilar desde la terminal.

```sh
xcodebuild -project Grabadora.xcodeproj -scheme ReRe \
  -configuration Release -derivedDataPath .build \
  -destination 'generic/platform=macOS' ARCHS='arm64 x86_64' build
```

El paquete universal para Apple Silicon e Intel queda en `.build/Build/Products/Release/ReRe.app`.
