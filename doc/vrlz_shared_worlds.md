# Recursos idénticos en varias experiencias

El empaquetador de mundos acepta un archivo de autoría VRLW o una colección VRLZ de tipo worlds con entradas STORE. Para compartir texturas entre varios mundos, se empaqueta la colección completa. Cada imagen incrustada en un GLB se identifica por SHA-256 de sus bytes. Dos creadores pueden emplear nombres de archivo distintos. Una variación de codificación crea otra identidad. El proceso conserva las licencias, rutas lógicas, misiones y guardados de cada experiencia.

Desde el paquete vrlizate_apps con dependencias resueltas se ejecuta el siguiente comando.

```sh
dart --packages=.dart_tool/package_config.json tool/pack_shared_worlds.dart mundos.vrlz mundos.vrsp
```

El resultado VRSHARE1 es privado de la aplicación. Se fijan las dos huellas impresas por la herramienta al compilar el host. El SDK conserva literalmente todo bloque que no pueda reconstruir byte por byte. Se valida el paquete de salida completo en el build. Para reproducirlo se importa vrlizate_apps.dart y se usa el lector por rangos.

```dart
final source = VrlzSharedWorldSource.open(bytes,
  expectedSha256: packHash, originalSha256: originalHash);
final bundle = await VrlzWorldBundle.openStream(source);
try {
  final prepared = await bundle.openWorld(bundle.manifest.entrypoint);
  try {
    // Entregar prepared.reader y prepared.resources al adaptador de escena.
  } finally {
    await prepared.reader.close();
  }
} finally {
  await bundle.close();
}
```

Las lecturas reconstruyen sólo los intervalos solicitados. Hay una caché de modelos de 2 MiB por fuente. En Dart nativo se reparten los lotes grandes entre dos tareas. Para exportar se abre otra fuente, se llama a materialize() y se cierra en finally. Se distribuye el original VRLZ o VRLW. Los lectores públicos y los límites de importación siguen vigentes.

Cada archivo portátil mantiene su autonomía. En [catálogos del SDK](CLI_shared.md) el cliente puede reutilizar objetos por SHA-256 entre descargas de mundos y escenas, incluso entre formatos. Los enlaces directos y los clientes anteriores conservan la descarga completa. Para juegos web consulta el [empaquetador web](vrlz_webgame_v1_beta.md).
