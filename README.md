# vrlizate_apps

![Arquitectura de vrlizate_apps](doc/overview.png)

Empaquetado, validación criptográfica **SHA-256**, caché compartida, descubrimiento local/HTTPS y transporte por rangos **HTTP 206** para paquetes `.vrlz` y lugares `.vrlw` dentro del **VRlizate SDK** (`v1.0.0`). Permite distribuir escenas 3D, mundos conectados y juegos a los usuarios **sin recompilar ni actualizar el APK/IPA** de la app host.

> Versión actual: **1.0.0**. Consulta [CHANGELOG.md](CHANGELOG.md), la [especificación `.vrlz`](doc/vrlz_format.md), el [contrato webgame v1 beta](doc/vrlz_webgame_v1_beta.md) y la [guía unificada de formatos y CLI](../docs/FORMATS_AND_TOOLING.md).

---

## ¿Qué resuelve y cuándo usarlo?

- **Distribuir nuevas experiencias VR al instante:** empaqueta escenas GLB, mundos `.vrlw`, cartuchos retro o juegos HTML5/WASM en un contenedor `.vrlz` validado y publícalo en un servidor HTTPS estático con `catalog.json`.
- **Seguridad y verificación fail-closed:** `VrPackageIntegrityVerifier.verifyBundle()` valida firmas mágicas, manifiesto, SHA-256 e inflación acotada antes de subir cualquier geometría o textura a GPU.
- **Descarga eficiente con caché compartida y HTTP Range:** `VrlwHttpSource` exige `206 Partial Content` + `ETag` para descargar solo la cabecera (`16 B`), índice y regiones activas; `VrlzSharedDownload` ahorra ancho de banda y disco reutilizando recursos compartidos por hash.
- **Expediciones locales con historias ramificadas (`vrlizate_apps_expedition.dart`):** misiones, pasaporte persistente (≤ 32 KiB), diálogos condicionales y consecuencias visuales en el mundo sin ejecutar scripts descargados.

---

## Puntos de entrada del paquete

| Librería | Responsabilidad |
| --- | --- |
| `vrlizate_apps.dart` | Modelos `.vrlz`, manifiestos, cargadores HTTPS, `catalog.json`, `VrSpatialMiniAppRegistry`, `VrPackageIntegrityVerifier` y definiciones de expedición (usable en Pure Dart). |
| `vrlizate_apps_io.dart` | Escaneo e importación en directorio local (`VrlzDirectoryStore`); stub seguro en web. |
| `vrlizate_apps_library.dart` | Controlador observable multi-fuente (`VrlzLibraryController`), sin widgets. |
| `vrlizate_apps_viewer.dart` | Visores opcionales `VrlzSceneViewer` y `VrlzWorldViewer` + salida inyectable `VrlwAudioOutput`. |
| `vrlizate_apps_expedition.dart` | `VrlzExpeditionController` opcional para pasaporte, misiones y consecuencias locales. |

*(Los contratos específicos de videojuegos, gabinetes arcade 3D y sandbox web viven en el paquete hermano [`vrlizate_games`](../vrlizate_games/README.md)).*

---

## Los 6 perfiles oficiales de paquetes `.vrlz`

| Perfil | Identificador | Contenido y uso |
| --- | --- | --- |
| **Escena estática** | `vrlizate.scene.v1` | `ZIP STORE` con `manifest.json` + `scene.glb` (base `scene.gltf2`, opt-in `scene.pbr`, `scene.ktx2`, `scene.meshopt`, `scene.animation`, `scene.lightmap`). |
| **Descriptor integrado** | `vrlizate.builtin.v1` | Apunta a un `demoId` ya compilado dentro de la app host. |
| **Cartucho NES** | `vrlizate.nes.v1` | `manifest.json` + `game.nes` (iNES 1.0 / NES 2.0 hasta 4 MiB, SHA-256 y licencia verificada). |
| **Nivel Retro 2.5D** | `vrlizate.retro2d.v1` | `manifest.json` + `level.json` (importable desde mapas Tiled JSON vía `VrlzTiledImporter`). |
| **Mundos conectados** | `vrlizate.worlds.v1` | Hasta 32 mundos `.vrlw` y 64 portales (≤ 32 MiB en memoria o 256 MiB vía `VrlzStreamArchive`), PNG baseColor/UV0 o `worlds.ktx2`, movimiento acotado y audio opcional. |
| **Juego web (v1 beta)** | `vrlizate.webgame.v1` | Índice ligero de archivos HTML/JS/WASM verificados por SHA-256 con caché LRU y perfiles de mando en sandbox del host. |

---

## Instalación

```yaml
dependencies:
  vrlizate_apps: ^1.0.0
```

---

## Ejemplos de implementación

Consulta los escenarios verificables en [example/vrlizate_apps_example.dart](example/vrlizate_apps_example.dart) y los flujos de biblioteca y empaquetado CLI a continuación.

### 1. Registrar mini-apps espaciales y abrir biblioteca local (`VrlzLibraryController`)

```dart
import 'package:vrlizate_apps/vrlizate_apps.dart';
import 'package:vrlizate_apps/vrlizate_apps_io.dart';
import 'package:vrlizate_apps/vrlizate_apps_library.dart';

final registry = VrSpatialMiniAppRegistry.withBuiltIns()
  ..register(
    const VrSpatialMiniAppDescriptor(
      id: 'org.miapp.museo',
      title: 'Museo 3D',
      subtitle: 'Recorrido arquitectónico interactivo',
      category: VrMiniAppCategory.media,
    ),
  );

final library = VrlzLibraryController(
  openDirectory: () async => VrlzDirectoryStore('/ruta/VRlizate/experiencias'),
  addExamples: installBundledExamples,
);
await library.refresh();
```

### 2. Abrir un mundo específico de un paquete `.vrlz` con audio inyectable

```dart
// VrlzWorldViewer conserva el paquete conectado y todos sus portales.
// Si omites initialWorld reanuda automáticamente el último mundo visitado.
VrlzWorldViewer(
  bundle: worldBundle,
  initialWorld: 'oasis',
  audioOutputFactory: () => mySoLoudAudioAdapter(),
);
```

### 3. Empaquetar experiencias `.vrlz` y publicar índice `catalog.json` vía CLI

```sh
# 1) Escena 3D GLB -> .vrlz
dart run tool/pack_vrlz.dart scene.glb gallery.vrlz \
  --id org.example.gallery --title "Galería"

# 2) Mundos conectados .vrlw -> vrlizate.worlds.v1
dart run tool/pack_worlds.dart experiencia.worlds.json mundos.vrlz

# 3) Juego web HTML5/JS/WASM -> vrlizate.webgame.v1
dart run tool/pack_webgame.dart --help

# 4) Generar índice HTTPS catalog.json con hashes SHA-256
dart run tool/index_vrlz.dart /ruta/experiencias --force
```

---

## Contratos móviles y límites técnicos (`v1.0.0`)

- **Texturas en mundos (`worlds.local` / `worlds.ktx2`):** el perfil base admite hasta 4 PNG baseColor por GLB (≤ 256×256 px, 1 MiB RGBA8 base por modelo). Declarar `worlds.ktx2` habilita `texture.ktx2` (`UASTC`/`ETC1S`, hasta 2048×2048).
- **Movimiento y audio en mundos (`v1 beta`):** hasta 8 `motions` (`spin`/`bob`/`path`) y 8 `interactions` (`toggleMotion`/`toggleAudio`), 16 primitivas móviles residentes actualizadas hasta 30 Hz, 128 entidades / 256 primitivas / 80 000 triángulos residentes por ojo, y 8 recursos no sonoros + 1 WAV PCM mono 16-bit (16 000 o 22 050 Hz, ≤ 256 KiB / 8 s) con hasta 2 voces simultáneas a 10 Hz.
- **Verificación estricta:** usa `VrPackageIntegrityVerifier.verifyBundle` / `validateBundleOrThrow` para validación estructural + SHA-256 completa; reserva `verifySignatureAndChecksum` únicamente para detección rápida de cabeceras mágicas antes de decodificar.
- **Expediciones locales (`v1 beta`):** definiciones acotadas a 256 KiB (32 mundos, 128 misiones principales, 40 historias secundarias, 80 cambios visuales de mundo) y progreso persistente ≤ 32 KiB validado antes de jugar (`estimatedSnapshotUpperBoundBytes`). Las consecuencias son narrativas locales del pasaporte; no modifican servidores ni física compartida.

---

## Verificación

```sh
flutter test
dart analyze lib test tool example
```

## Licencia

Apache License 2.0 — consulta [LICENSE](LICENSE).
