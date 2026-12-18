import 'package:flutter_test/flutter_test.dart';
import 'package:vrlizate_apps/src/viewer/vrlw_scene_adapter.dart';

void main() {
  const world = 'org.openneom.ecosystems.oasis';
  test('the Oasis namespace does not make dry materials ripple', () {
    for (final (prototype, material) in [
      ('ground', 'soil'),
      ('ground', 'path'),
      ('tree', 'bark'),
      ('tree', 'leaf'),
      ('plant', 'shrub'),
      ('plant', 'flower'),
      ('landmark', 'trim'),
      ('landmark', 'ceramic'),
      ('scenery', 'accent'),
      ('water', 'shore'),
    ]) {
      expect(
        isVrlwWaterSurface(
          worldId: world,
          prototypeId: '$world.$prototype',
          nodeName: 'node_0',
          materialName: material,
        ),
        isFalse,
        reason: '$prototype / $material',
      );
    }
  });

  test('water remains discoverable by local prototype, node or material', () {
    for (final id in [world, 'org.example.dock']) {
      expect(isVrlwWaterSurface(worldId: id, prototypeId: '$id.water'), isTrue);
      expect(
        isVrlwWaterSurface(worldId: id, prototypeId: '$id.water.rim'),
        isFalse,
      );
      expect(
        isVrlwWaterSurface(
          worldId: id,
          prototypeId: '$id.scene',
          nodeName: 'CourtyardWater',
        ),
        isTrue,
      );
      expect(
        isVrlwWaterSurface(
          worldId: id,
          prototypeId: '$id.scene',
          materialName: 'OasisPoolMat',
        ),
        isTrue,
      );
    }
  });

  test('only an exact dot-delimited world prefix is removed', () {
    expect(
      isVrlwWaterSurface(worldId: 'lake', prototypeId: 'lake_floor'),
      isTrue,
    );
    expect(
      isVrlwWaterSurface(worldId: world, prototypeId: 'river.surface'),
      isTrue,
    );
    expect(
      isVrlwWaterSurface(worldId: world, prototypeId: 'water_wheel'),
      isFalse,
    );
  });
}
