import 'package:vrlizate_apps/vrlizate_apps.dart';

/// Minimal example validating a spatial mini-app descriptor.
VrSpatialMiniAppDescriptor buildSampleDescriptor() {
  return const VrSpatialMiniAppDescriptor(
    id: 'org.vrlizate.demo.observatory',
    title: 'Nexus Observatory',
    subtitle: 'Open-sky dimensional entry hub',
    category: VrMiniAppCategory.utilities,
  );
}

void main() {
  final descriptor = buildSampleDescriptor();
  assert(descriptor.isValid);
}
