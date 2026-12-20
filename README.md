# PesoFotos (iOS 27.0+)

App nativa SwiftUI (Liquid Glass, Swift 6) pensada para editarse desde Windows y compilarse en **GitHub Actions (`xcode-27`)** y **Codemagic (`mac_mini_m2`)**. Identifica, ordena por peso físico local y permite eliminar en lote los videos y fotos más pesados almacenados en el iPhone, ignorando los que solo viven en iCloud.

## Arquitectura

- `Packages/PesoFotosCore`: paquete SwiftPM puro (`Foundation` únicamente, sin `UniformTypeIdentifiers` ni PhotoKit) con modelos `Sendable`, clasificación no excluyente, motor de escaneo en dos fases (`MediaScannerActor`), consultas y pruebas unitarias ejecutables en `ubuntu-latest`.
- `App/`: target SwiftUI iOS 27.0+ con servicios `nonisolated`/actores para PhotoKit (`PhotoKitLibraryAdapter`, `PhotoKitSizeMeasurer`), caché SQLite en modo WAL (`libsqlite3.tbd`), miniaturas (`PHCachingImageManager`) y vistas Liquid Glass.
- `project.yml`: especificación XcodeGen (`projectFormat: xcode27_0`). El `.xcodeproj` **no** se versiona; siempre se genera en CI.
- `Config/Info.plist`: gestionado fuera de `App/` (`GENERATE_INFOPLIST_FILE: NO`) con `UIApplicationSceneManifest` explícito (obligatorio en iOS 27 para evitar `SIGTRAP` en el arranque).

El nombre de la app es `PesoFotos` y el Bundle ID por defecto es `com.ejemplo.pesofotos` (puedes sobrescribirlo desde `workflow_dispatch` en GitHub Actions o en `codemagic.yaml`).

## Uso

- **Lista instantánea al abrir:** los resultados del último escaneo se guardan en SQLite (`Application Support/PesoFotos/scan_cache.sqlite`, fuera de la copia de iCloud) y se muestran antes de enumerar la fototeca. Tras un escaneo completo se guarda el token del historial de cambios de Fotos (`PHPhotoLibrary.fetchPersistentChanges`, solo con acceso total): al reabrir ya no se recorre la fototeca, solo se piden y miden los elementos añadidos, modificados o borrados desde entonces. Si el historial caducó, hay acceso limitado o hubo elementos no verificables, se hace la enumeración completa. **Reescanear** siempre mide todo de nuevo. El modo (todo/solo videos), el orden y la vista también se recuerdan. Si sales de la app a mitad de escaneo, continúa al volver.
- **Tiempo de escaneo:** la cabecera muestra el tiempo transcurrido y, al terminar, «Escaneo completado en X s · N elementos». Durante el escaneo se miden primero los elementos que probablemente pesan más (resolución × duración, RAW, Live Photo), así la parte de arriba de la lista es correcta casi de inmediato.
- **Ruta rápida:** para la mayoría de los elementos el tamaño y la disponibilidad salen de la ficha interna del elemento en Fotos (`hasLargerThanThumbResourceLocal` y `originalMetadataProperties.originalFilesize`, precargados al recorrer la fototeca), sin pedir su lista de archivos. Los editados, Live Photos, RAW, posibles ProRes y elementos pequeños usan la medición completa. Si iOS no tiene esas propiedades, todo vuelve a la ruta documentada.
- **Prueba de velocidad (⏱ junto a Reescanear):** «Borrar caché y medir desde cero» repite el primer escaneo y muestra «Desde cero en X s · N elementos · N por segundo». «Diagnóstico» no borra nada: cronometra cada paso con una muestra de 600 elementos (lista de archivos, metadatos, tipos, método lento, AVFoundation, caché), el coste de cada propiedad al recorrer la fototeca, el orden de consulta y 1/4/8/16 peticiones a la vez; también prueba propiedades internas de Fotos que podrían evitar la consulta lenta, y genera un informe para copiar o compartir.
- **Seleccionar deslizando el dedo:** en modo **Seleccionar**, arrastra en horizontal sobre un elemento y luego hacia arriba o abajo para marcar todo el rango (si empiezas sobre uno ya marcado, desmarca). Cerca del borde de la pantalla la lista se desplaza sola. En vertical se sigue desplazando con normalidad.
- **Borrar los que pesan más de X:** el botón de la báscula abre un selector de umbral (atajos de 10 MB a 2 GB o deslizador); respeta el filtro actual, muestra cuántos elementos y cuánto espacio son, y los manda a la cola de borrado para confirmarlos (o solo los selecciona).

## Validación local en Windows (antes de subir)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\validate-windows.ps1
```

Comprueba existencia de archivos, secretos prohibidos, `.gitignore`, finales de línea LF, YAML (`project.yml`, `codemagic.yaml`, workflows), JSON (`Assets.xcassets`, `Localizable.xcstrings`), `Config/Info.plist`, `ExportOptions.plist`, dimensiones y ausencia de canal alfa del icono `1024x1024`, y corre `swift test` si tienes Swift instalado en Windows.

No reemplaza un build de macOS: el type-checking contra SDKs de Apple (`SwiftUI`, `Photos`, `AVFoundation`, `UIKit`), la compilación de catálogos de assets/strings y los tests en simulador requieren GitHub Actions o Codemagic.

## Compilación en GitHub Actions (repo público)

1. `.github/workflows/core-swiftpm.yml`: corre `swift test` de `Packages/PesoFotosCore` en `ubuntu-latest` con `swift-actions/setup-swift@v3` (`swift-version: "6.2"`).
2. `.github/workflows/ios.yml`:
   - `ci-test` (cada `push`, `pull_request` y disparo manual): usa `xcode-27`, instala `xcodegen`, genera `PesoFotos.xcodeproj`, verifica `UIApplicationSceneManifest`, selecciona dinámicamente un simulador iOS 27 con `scripts/ci-pick-sim.sh`, ejecuta `build-for-testing` + `test-without-building` y sube `TestResults.xcresult`.
   - `build-unsigned-ipa` (en `push` a `main`, tags `v*` y `workflow_dispatch`): compila en `Release` para `iphoneos` con `CODE_SIGNING_ALLOWED=NO`, comprueba `UIApplicationSceneManifest` dentro del `.app` compilado y publica `PesoFotos-unsigned.ipa` directo (`archive: false`, sin `.zip` envolvente).
   - `release-testflight` (manual): solo corre si marcas `publish_testflight = true` en `workflow_dispatch` y tienes configurados los secretos `ASC_KEY_ID`, `ASC_ISSUER_ID` y `ASC_PRIVATE_KEY_P8` en el entorno `production`.

## Compilación en Codemagic

El plan gratuito personal ofrece **250 min/mes** en `mac_mini_m2`.

- `ios-debug-ci`: usa `xcode: "27.2"`, instala `xcodegen` y `xcresultparser`, corre tests en simulador iOS 27 publicando JUnit XML en la pestaña de tests y genera `build/ios/ipa/PesoFotos-unsigned.ipa`.
- `ios-release-testflight`: se dispara con tags `v*`; requiere configurar la integración `app_store_connect`, el grupo de variables `app_store_credentials` y reemplazar `APP_STORE_APPLE_ID` en `codemagic.yaml` por el ID numérico real de tu app.

## Instalar el `.ipa` sin firmar con Sideloadly

1. Descarga `PesoFotos-unsigned.ipa` desde los artifacts de GitHub Actions (`Actions` -> corrida -> `PesoFotos-unsigned.ipa`) o desde Codemagic.
2. Abre **Sideloadly** en Windows con tu iPhone conectado por cable USB (o Wi-Fi si ya está emparejado) e iTunes/Apple Devices instalado.
3. Arrastra `PesoFotos-unsigned.ipa` a Sideloadly, introduce tu Apple ID y pulsa **Start**. Sideloadly firmará el binario con tu certificado personal (gratis o de pago).
4. En el iPhone, ve a **Ajustes > General > Gestión de VPN y dispositivos** y confía en tu desarrollador. En iOS 16+ activa **Modo de desarrollador** en **Ajustes > Privacidad y seguridad** si el sistema lo pide.
5. Con una cuenta Apple ID gratuita, la firma expira cada 7 días y hay que volver a firmar/renovar desde Sideloadly.

## Limitaciones reales de iOS e iCloud

- **Tamaños por metadatos (ruta rápida):** fotos y recursos secundarios de video (render editado, datos de ajuste) se miden leyendo `fileSize` y `locallyAvailable` de cada `PHAssetResource` (claves KVC no documentadas, comprobadas con `instancesRespond(to:)` antes de usarlas para no lanzar `NSUnknownKeyException`). Esto evita transferir bytes por XPC y deja el escaneo de una biblioteca grande en segundos en lugar de minutos. Si una versión de iOS retira esas claves, o un recurso no reporta tamaño, la app vuelve automáticamente al conteo real de bytes (`PHAssetResourceManager.requestData`), que es correcto pero lento. Los videos también se miden así; AVFoundation solo abre los que superan ~40 Mbps (posible ProRes) para leer el códec, por eso el nombre del códec (HEVC, H.264) solo aparece en esos. Un ProRes Proxy de muy baja resolución importado podría no marcarse como ProRes. Al ser API no documentada, Apple podría objetarla en una revisión de App Store/TestFlight; con Sideloadly no aplica.
- **Eliminados hace poco:** borrar desde PhotoKit mueve los archivos a **Eliminados hace poco** durante 30 días. No libera espacio real al instante; vacíalo manualmente en la app Fotos.
- **Caché vs iCloud:** "Optimizar almacenamiento" puede evictar archivos a iCloud sin cambiar `modificationDate`. PesoFotos marca datos cacheados, permite reescanear y vuelve a exigir `isNetworkAccessAllowed = false` en vista previa.
- **Discrepancias con Ajustes:** videos miden bloques APFS asignados y fotos miden el tamaño lógico del archivo; clones APFS y espacio purgable impiden coincidir byte a byte con Ajustes > Almacenamiento.
- **Pruebas finales en hardware real:** el simulador no reproduce evicción de iCloud, tamaños APFS reales ni el comportamiento térmico de un iPhone con miles de elementos.
