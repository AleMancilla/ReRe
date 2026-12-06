# Grabadora

App de escritorio en Swift y SwiftUI para macOS 15 o posterior. Graba un monitor completo junto con el audio del sistema y el micrófono de entrada predeterminado.

## Uso

1. Abre `Grabadora.app` y pulsa **Grabar**. Elige un monitor completo en el selector de macOS y confirma la selección.
2. Si macOS te pide permiso para el micrófono, concédelo para incluir tu voz.
3. En la ventana **Notas de la grabación**, escribe y pulsa **Enter**. La nota se guarda en ese momento con su posición en el video. Si cierras esa ventana, puedes volver a abrirla con **Notas**.
4. Pulsa **Detener** y espera a que termine de guardar. Abre **Historial**, elige un video y pulsa una nota para saltar a su posición. Puedes ver allí también los videos grabados con versiones anteriores.

El video se guarda localmente como MP4/H.264, con hasta 1920 × 1080 píxeles y 30 fps. Se conserva la proporción de la pantalla. Los indicadores de audio se activan al recibir datos de cada fuente.

**Abrir carpeta** lleva a `~/Movies/Grabadora`. Para cada sesión con notas, la carpeta contiene un `.mp4` y un `.notes.json` con el mismo nombre base. El JSON contiene el texto y la posición en segundos desde el inicio del video. Si los mueves o renombras, conserva ambos archivos juntos y con el mismo nombre base.

## Compilar

Abre `Grabadora.xcodeproj` en Xcode 16 o posterior, selecciona el esquema **Grabadora** y pulsa **⌘R**. También puedes compilar desde la terminal:

```sh
xcodebuild -project Grabadora.xcodeproj -scheme Grabadora \
  -configuration Release -derivedDataPath .build \
  -destination 'generic/platform=macOS' ARCHS='arm64 x86_64' build
```

El paquete queda en `.build/Build/Products/Release/Grabadora.app`.
