# Webgame .vrlz — v1 beta

`vrlizate.webgame.v1` agrega un perfil explícito de código web compilado:
HTML, JavaScript y WASM. No ejecuta Dart AOT, plugins ni bibliotecas nativas
extraídos del paquete. Requiere un navegador sandbox del host y capacidades
`["web.sandbox"]`; declarar esa capacidad no crea por sí solo el sandbox.
Los perfiles estáticos anteriores conservan sus restricciones.

## Índice y entrega incremental

El `.vrlz` es un ZIP STORE con **solo manifest.json**, máximo 512 KiB. El mismo
`VrlzPackageLoader`, `VrlzWebCatalogLoader`, `VrlzDirectoryStore` y biblioteca lo
reconocen como `VrlzPackageKind.webgame`. No hay otro mecanismo de descubrimiento.
El índice contiene ID/título, revisión inmutable, entrada HTML, una URL base de
contenido, perfil de mando, procedencia/licencias y unidades. Cada archivo tiene
ruta canónica, longitud exacta, SHA-256 y MIME permitido. Ningún nombre representa
una ruta que se extraiga al sistema de archivos.

```dart
final package = await packageLoader.load(indexUrl);
final manifest = package.webGameManifest!;
final resources = VrlzWebGameLoader(
  manifest,
  cache: VrlzWebGameFileCache(appPrivateCachePath), // vrlizate_apps_io.dart
);
await resources.prefetchStartup();
final html = await resources.readFile(manifest.entrypoint);
// El servidor aislado del host entrega estos bytes y el MIME manifest.file(path).
final map = await resources.readFile('assets/maps/first_area.json');
resources.close();
```

`prefetchUnit(id)` es opcional. `readFile(path)` descarga un recurso únicamente
cuando se solicita, verifica su longitud/hash **antes de entregarlo** y permite
que las peticiones originales del juego pidan sus mapas y recursos. Una unidad
puede corresponder a un nivel si el desarrollador lo ha declarado: no se deduce
una historia ni un cambio de nivel por nombres de archivos. Si el juego original
precarga todo, este contenedor no cambia automáticamente ese comportamiento.

Límites: 128 unidades, 4.096 archivos, 64 MiB por archivo y 1 GiB total. Las peticiones simultáneas de una misma ruta comparten una descarga verificada. La concurrencia
HTTP es dos por defecto (máximo cuatro) y la cola admite 128 archivos (máximo
1.024). Cada respuesta tiene límite de bytes y plazo total; no sigue redirects.
Los bytes se leen con el transporte compartido de paquetes/catálogos.

`contentBaseUrl` es un directorio HTTPS terminado en `/`. El modo de desarrollo
admite HTTP **solo** para `127.0.0.1` o `::1` y requiere
`VrlzWebGameLoader(..., allowLocalHttp: true)`. Un índice no puede activar esa
opción. Credenciales y fragmentos se rechazan. Archivos fuera del índice, rutas
absolutas, segmentos `..`, percent-encoding, barras invertidas y alias de nombres
por mayúsculas/minúsculas se rechazan antes de pedir contenido.

## Caché y modo offline

`VrlzWebGameMemoryCache` y `VrlzWebGameFileCache` tienen cuota de bytes y reemplazo
LRU. La persistente usa nombres `<sha256>.chunk`, escritura temporal con rename,
cuota adicional de cantidad y revalidación del hash/longitud al leer. No sigue
symlinks de entradas ni elimina archivos ajenos al caché. El directorio debe ser
privado de la app, con la misma limitación de carreras de filesystem que tiene
`VrlzDirectoryStore`. `prune()` en la implementación IO aplica la cuota también
al abrir un caché previo. Los contadores se actualizan cuando se realizan sus
operaciones; construir un objeto no escanea disco.

`isUnitCached(id)` comprueba la integridad sin usar la red. Se puede reabrir sin
conexión cuando todos los archivos necesarios siguen en el caché: tener solo la
unidad startup no garantiza que fuentes, CanvasKit u otros recursos solicitados
después estén disponibles. `prefetchUnit` o las visitas reales pueden preparar
más contenido. Si el tamaño supera la cuota, LRU puede desalojar recursos y el
host debe mostrar ese estado honestamente. El guardado del juego es un contrato
del host separado del caché descartable.

## Mando, viewport y red

`controllerProfile` admite `dpad`, `platformer`, `pointer`, `chess`, `pinball`,
`rpg` y `driving`. `controls` es un mapa opcional desde claves de protocolo
`UP/DOWN/LEFT/RIGHT/A/X/Y/L/R/GRIP/START/SELECT` hacia valores acotados de
`KeyboardEvent.code`, como `ArrowUp`, `Enter`, `Space` o `KeyZ`. No contiene código
JS ni expresiones. **B permanece reservado para Home**; el host traduce y libera
los botones al pausar, salir o perder la conexión.

`viewportWidth`/`viewportHeight` son opcionales, por defecto 1280 × 720. Cada eje
está entre 240 y 1920 y el máximo conjunto es 1920 × 1080 píxeles. Permite, por
ejemplo, 720 × 960 para una interfaz vertical sin presentarla estirada.

`networkOrigins` es una lista opcional de hasta ocho orígenes HTTPS exactos para
`connect-src`. Por defecto está vacía. No acepta comodines, rutas, consultas,
credenciales ni esquemas de socket; declarar un origen no otorga permisos
nativos. El host decide qué catálogo/confianza autoriza esa red y debe aplicar
la política del navegador, bloquear navegación externa, puente nativo genérico,
permisos de cámara/micrófono/ubicación y service workers, y evitar cualquier
fetch que salte el lector verificado. Este SDK entrega recursos verificados;
la implementación del sandbox pertenece al host.

## Autoría y referencias

Son obligatorios `license`, `assetNotice`, `sourceUrl`, `licenseUrl` y
`sourceArchiveUrl`. Las URLs de procedencia usan HTTPS. En pruebas locales,
el archivo de fuentes puede usar el mismo origen HTTP de loopback que el
contenido; el transporte sigue requiriendo habilitación explícita de desarrollo.
El archivo de fuentes
publicado debe corresponder a la revisión y modificaciones distribuidas, con
scripts de compilación y avisos pertinentes. No basta con enlazar únicamente el
upstream sin las modificaciones de la adaptación. Estos campos son declaraciones
del editor: ni los hashes ni el esquema confirman derechos de arte/audio, marcas
o cumplimiento de licencias. El catálogo existente verifica el hash del índice,
que fija los hashes de sus recursos; no es una firma de autor.

## Empaquetador local

```sh
dart --packages=.dart_tool/package_config.json tool/pack_webgame.dart \
  /ruta/build/web /ruta/staging/game.vrlz \
  --content-output /ruta/staging/game-content \
  --content-base-url https://hosting.example/games/game/commit-123/ \
  --id org.example.game --title "Mi juego" --revision commit-123 \
  --controller-profile dpad --license MIT \
  --asset-notice-file /ruta/AVISOS.txt \
  --source-url https://github.com/autor/game \
  --license-url https://hosting.example/sources/game/LICENSE \
  --source-archive-url https://hosting.example/sources/game-commit-123.zip
```

Se requiere un build release con recursos del renderer locales
(`flutter build web --no-web-resources-cdn`). El comando copia a un staging nuevo,
normaliza `<base href="/">` a `./` en esa copia **antes** del hash, conserva el
build original y publica localmente el índice solo después de validar. Rechaza
symlinks y destinos existentes. No sube nada a hosting.

El empaquetador guarda por defecto **una copia de cada contenido idéntico**
en `--content-output/<sha256>.chunk`. El índice incluye
`"contentLayout":"sha256"`. Publica el contenido de esa carpeta en la dirección
de `--content-base-url`. Si una textura se llama `playa/arena.png` y también
`dunas/suelo.png`, ambas rutas permanecen disponibles en la aplicación, aunque
apunten al mismo objeto. Sólo se comparten bytes idénticos. Cada archivo lógico
retiene su MIME, permisos de acceso del juego y unidad de carga.
Los límites de archivos y bytes se siguen calculando sobre las entradas lógicas.

El SDK resuelve las solicitudes del navegador con `manifest.urlFor(file)`.
Para verificar una entrega en disco, usa `manifest.contentPathFor(file)`.
Un servidor de archivos que abre directamente `index.html`, una herramienta
que busca recursos por ruta original o un visor anterior requieren generar
la entrega con `--legacy-layout`. Esta opción mantiene archivos por ruta y omite
el campo `contentLayout`. Las entregas clásicas existentes siguen funcionando.

Por defecto agrupa entrada y JS/WASM/CSS raíz en `startup`, y el resto en
`resources` solicitado bajo demanda. Para niveles reales, `--units-json FILE`
acepta una lista de `{id, startup, paths}` que debe cubrir todos los archivos
exactamente una vez. `--controls-json`, `--network-origins-json`,
`--viewport-width` y `--viewport-height` completan opciones del host. Nada de
esto convierte un demo pequeño en la campaña original ni sustituye una prueba
completa de juego, guardado, controles, sandbox y rendimiento en teléfono.

### Requisitos opcionales del navegador

`requirements` es una lista opcional con hasta tres valores distintos:
`wasm-gc`, `webgl2` y `cross-origin-isolation`. Describen capacidades del
navegador, no permisos nativos adicionales. El host los verifica en su origen
aislado antes de navegar al punto de entrada del juego y reporta requisitos no
soportados sin indicar que el juego ha cargado. Por ejemplo, un motor Dartchess
int64 requiere Dart WasmGC en lugar de un port impreciso a JavaScript.

Si se omite `requirements`, el valor predeterminado es una lista vacía. La
serialización omite la lista vacía, por lo que los índices webgame v1 existentes
conservan sus bytes. Nombres desconocidos, duplicados, valores no lista o más de
tres entradas son inválidos. El empaquetador acepta una lista JSON mediante
`--requirements-json FILE`; ningún nombre de archivo ni heurística de motor
añade requisitos implícitamente. Este perfil permanece en formato v1 beta.

## Publicar recursos compartidos entre creadores

Cada creador entrega el índice y la carpeta que generó `pack_webgame.dart`.
La optimización predeterminada de cada juego evita copias dentro de su carpeta.
Para compartir el almacenamiento entre juegos de distintos autores, el editor
reúne entre 1 y 128 pares de entradas en el paso de distribución. Se admiten
tanto índices clásicos como las nuevas entregas con objetos SHA-256 en el
mismo lote. Los creadores pueden usar nombres y estructuras distintas.
La herramienta siguiente comprueba los bytes de **cada** copia antes de
agruparlas. Tampoco necesita ejecutar los juegos ni acceder a Internet.

```sh
dart --packages=.dart_tool/package_config.json tool/share_webgames.dart \
  --base-url https://cdn.example.org/webgames/ --dry-run \
  /juegos/a.vrlz /juegos/a-content /juegos/b.vrlz /juegos/b-content

dart --packages=.dart_tool/package_config.json tool/share_webgames.dart \
  --base-url https://cdn.example.org/webgames/ --out /staging/nueva-entrega \
  /juegos/a.vrlz /juegos/a-content /juegos/b.vrlz /juegos/b-content
```

El primer comando comprueba el lote y devuelve tamaños de contenido, cantidad
de referencias y objetos únicos, bytes evitados y huella del catálogo. Excluye
índices, archivos fuente y compresión HTTP. Para una auditoría local de un lote
de desarrollo con fuentes en loopback se puede usar la misma base de loopback
solo con `--dry-run`. El segundo comando requiere HTTPS, URL terminada en `/`,
destino nuevo y árboles locales estables bajo control del editor. No publica
en la red. Rechaza IDs repetidos, enlaces simbólicos dentro del contenido,
referencias incompletas y archivos alterados, incluidos los duplicados.

| Ruta de salida bajo la base | Contenido |
|---|---|
| `objects/<sha256>.chunk` | Una copia por secuencia de bytes, aunque cambien la ruta de origen o el tipo MIME |
| `packages/<sha256-del-índice>.vrlz` | Un índice por juego con sus rutas de navegador, unidades, controles, requisitos y avisos originales |
| `catalog.json` | Catálogo v1 con las huellas de los nuevos índices, ordenado por ID |

El índice de entrega declara `"contentLayout":"sha256"` y dirige
`contentBaseUrl` a `objects/`. En este modo `manifest.urlFor(file)` usa la
huella validada y el sufijo `.chunk`. En los índices clásicos se omite el
campo y se mantiene el esquema por ruta. Los visores antiguos con validación
estricta necesitan el catálogo clásico hasta recibir el SDK actualizado.

El CDN puede servir cada objeto como `application/octet-stream`. El host
devuelve al navegador el MIME y la ruta lógica del archivo declarado en cada
índice, después de validar su tamaño y huella. Para aprovechar la caché entre
juegos, proporcionar a los cargadores la misma carpeta privada de contenido.
El host debe seguir aislando partidas y permisos por origen del catálogo e
identidad del juego. La coincidencia de una huella solo permite reutilizar
bytes. El editor debe comprobar la titularidad de cada ID entre revisiones,
los permisos de distribución y la disponibilidad de cada `sourceArchiveUrl`.
El proceso conserva esos enlaces y no copia ni publica fuentes.

Si un juego cambia un archivo, se genera un objeto nuevo solo para los bytes
diferentes. Para ampliar el catálogo, procesar de nuevo todos los juegos
activos. También se admiten índices ya agrupados con su directorio `objects/`
como entrada. Conservar la misma base HTTPS, subir primero los objetos e
índices nuevos y publicar el catálogo al final. Mantener los objetos que
sigan referenciados por ediciones aún en uso.
