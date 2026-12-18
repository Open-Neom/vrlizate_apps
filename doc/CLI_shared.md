# Compilar y publicar mundos y escenas con recursos compartidos

Al crear un mundo con `pack_vrlw.dart` o una experiencia de mundos con `pack_worlds.dart`, el SDK calcula y verifica las huellas SHA-256 de los recursos. El creador entrega su archivo habitual. Los nombres del archivo y del recurso pueden variar entre autores. Si la codificación o el contenido de un objeto cambia, recibe otra huella.

El índice activa automáticamente la entrega compartida para mundos `.vrlw`, paquetes de mundos `.vrlz` y escenas GLB empaquetadas en `.vrlz` con `pack_vrlz.dart`. Los demás perfiles mantienen su vía de descarga habitual.

Para preparar un catálogo propio, coloca los archivos portátiles en una carpeta plana y ejecuta el siguiente comando desde `vrlizate_apps` con las dependencias resueltas.

```sh
dart --packages=.dart_tool/package_config.json tool/index_vrlz.dart ./experiencias
```

El SDK genera el catálogo v1 y escribe en `shared/` las recetas de reconstrucción y los objetos reutilizables. Antes de incorporar una receta comprueba que reconstruye el archivo original byte por byte. Los paquetes sin objetos elegibles siguen usando la descarga directa. Al actualizar el catálogo, `--force` permite sustituir el índice y conserva los objetos existentes que superan la verificación.

Publica por HTTPS los originales y `shared/` antes que `catalog.json`. Si usaste `--output`, los objetos quedan junto al índice generado. Mantén las URL relativas a los archivos originales y permite que el servidor entregue el mismo original cuando la URL incluya la consulta `vrshare`. El SDK actualizado consulta los objetos por huella y aprovecha su caché. Los clientes anteriores conservan la descarga completa. Servir ambas vías requiere espacio adicional en el servidor. El ahorro de transferencia depende del contenido reutilizado y de la permanencia en caché.

El comando conserva los límites de descubrimiento del SDK y el perfil portátil de los mundos sueltos. Los mundos de perfil extendido pueden distribuirse en un paquete de mundos `.vrlz` que declare sus capacidades. Si el anfitrión ya autoriza ciertos archivos `.vrlw` extendidos mediante huellas locales, puede usar su propio `VrlzPackageDecoder` al llamar a `writeVrlzIndex` y al leer el catálogo. Un índice remoto no puede otorgar esa autorización.
