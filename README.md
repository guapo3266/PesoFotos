# PesoFotos (iOS 27.0+)

App nativa SwiftUI (Liquid Glass, Swift 6) pensada para editarse desde Windows y compilarse en **GitHub Actions (`xcode-27`)** y **Codemagic (`mac_mini_m2`)**. Identifica, ordena por peso físico local y permite eliminar en lote los videos y fotos más pesados almacenados en el iPhone, ignorando los que solo viven en iCloud.

## Arquitectura

- `Packages/PesoFotosCore`: paquete SwiftPM puro (`Foundation` únicamente, sin `UniformTypeIdentifiers` ni PhotoKit) con modelos `Sendable`, clasificación no excluyente, motor de escaneo en dos fases (`MediaScannerActor`), consultas y pruebas unitarias ejecutables en `ubuntu-latest`.
- `App/`: target SwiftUI iOS 27.0+ con servicios `nonisolated`/actores para PhotoKit (`PhotoKitLibraryAdapter`, `PhotoKitSizeMeasurer`), caché SQLite en modo WAL (`libsqlite3.tbd`), miniaturas (`PHCachingImageManager`) y vistas Liquid Glass.
- `project.yml`: especificación XcodeGen (`projectFormat: xcode27_0`). El `.xcodeproj` **no** se versiona; siempre se genera en CI.
- `Config/Info.plist`: gestionado fuera de `App/` (`GENERATE_INFOPLIST_FILE: NO`) con `UIApplicationSceneManifest` explícito (obligatorio en iOS 27 para evitar `SIGTRAP` en el arranque).

El nombre de la app es `PesoFotos` y el Bundle ID por defecto es `com.ejemplo.pesofotos` (puedes sobrescribirlo desde `workflow_dispatch` en GitHub Actions o en `codemagic.yaml`).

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

- **Sin KVC privado:** no se usan `value(forKey: "fileSize")` ni `"locallyAvailable"`. El escaneo de videos es rápido (`AVURLAsset` + `totalFileAllocatedSizeKey`); el primer escaneo completo de fotos locales lee bytes por XPC (`PHAssetResourceManager.requestData`) sin cargar archivos en RAM, así que con miles de fotos locales tarda minutos y consume batería. Usa el modo **Solo videos (rápido)** cuando quieras resultados inmediatos.
- **Eliminados hace poco:** borrar desde PhotoKit mueve los archivos a **Eliminados hace poco** durante 30 días. No libera espacio real al instante; vacíalo manualmente en la app Fotos.
- **Caché vs iCloud:** "Optimizar almacenamiento" puede evictar archivos a iCloud sin cambiar `modificationDate`. PesoFotos marca datos cacheados, permite reescanear y vuelve a exigir `isNetworkAccessAllowed = false` en vista previa.
- **Discrepancias con Ajustes:** videos miden bloques APFS asignados y fotos miden bytes lógicos; clones APFS y espacio purgable impiden coincidir byte a byte con Ajustes > Almacenamiento.
- **Pruebas finales en hardware real:** el simulador no reproduce evicción de iCloud, tamaños APFS reales ni el comportamiento térmico de un iPhone con miles de elementos.
