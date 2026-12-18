import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:vrlizate_apps/vrlizate_apps.dart';

/// Escenario 1: Registro y consulta de mini-apps espaciales integradas y propias
/// (`VrSpatialMiniAppRegistry`).
void scenarioMiniAppRegistry() {
  final registry = VrSpatialMiniAppRegistry.withBuiltIns();

  const customApp = VrSpatialMiniAppDescriptor(
    id: 'org.vrlizate.demo.observatory',
    title: 'Nexus Observatory',
    subtitle: 'Observatorio espacial interactivo',
    category: VrMiniAppCategory.utilities,
  );
  registry.register(customApp);

  assert(customApp.isValid);
  final removed = registry.unregister('org.vrlizate.demo.observatory');
  assert(removed);
  debugPrint(
    '[1] Mini-app "${customApp.title}" registrada y desregistrada correctamente '
    '(built-ins incluidos: ${VrSpatialMiniAppRegistry.defaultBuiltInDescriptors.length})',
  );
}

/// Escenario 2: Cálculo determinista de firmas criptográficas / checksums para
/// verificar paquetes `.vrlz` y `.vrlw` antes de montarlos en el visor.
void scenarioIntegrityHashing() {
  final payload = Uint8List.fromList(utf8.encode('vrlizate-manifest-sample'));
  final fnvHex = VrPackageIntegrityVerifier.computeFnv1a32Hex(payload);
  final crc32 = VrPackageIntegrityVerifier.computeCrc32(payload);

  assert(fnvHex.length == 8 && crc32 != 0);
  debugPrint(
    '[2] Integridad calculada -> FNV-1a: $fnvHex | CRC32: 0x${crc32.toRadixString(16)}',
  );
}

/// Escenario 3: Revisión de categorías oficiales para filtros del catálogo VR.
void scenarioMiniAppCategories() {
  final categories = VrMiniAppCategory.values.map((c) => c.name).toList();
  assert(categories.contains('productivity') && categories.contains('media'));
  debugPrint('[3] Categorías de mini-apps espaciales: ${categories.join(', ')}');
}

void main() {
  scenarioMiniAppRegistry();
  scenarioIntegrityHashing();
  scenarioMiniAppCategories();
}
