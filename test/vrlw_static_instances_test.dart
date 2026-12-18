import 'dart:math' as math;

import 'package:flutter_scene/scene.dart' as fs;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' as vm;
import 'package:vrlizate_apps/src/viewer/vrlw_static_instances.dart';
import 'package:vrlizate_world/vrlizate_world.dart';

// Exercise the real instance store without uploading geometry on headless CI.
class _Geometry extends Fake implements fs.Geometry {}

void main() {
  final poses = List.generate(
    8,
    (i) => VrWorldTransform(
      position: VrWorldPosition(i.toDouble(), 1, -3),
      yawRadians: i * .3,
      scale: 1 + .1 * i,
    ),
  );

  vm.Matrix4 matrix(VrWorldTransform pose) =>
      vm.Matrix4.translationValues(
          pose.position.x,
          pose.position.y,
          pose.position.z,
        )
        ..rotateY(pose.yawRadians)
        ..scaleByDouble(pose.scale, pose.scale, pose.scale, 1);

  late fs.InstancedMesh mesh;
  late List<vm.Matrix4> tracked;
  late VrlwStaticInstances slots;

  setUp(() {
    mesh = fs.InstancedMesh(
      geometry: _Geometry(),
      material: fs.UnlitMaterial(),
    );
    tracked = [];
    slots = VrlwStaticInstances(mesh, tracked);
  });

  int sync(List<VrWorldTransform> ordered) {
    var writes = 0;
    slots.begin();
    for (final pose in ordered) {
      if (slots.retain(pose)) continue;
      slots.write(pose, matrix(pose));
      writes++;
    }
    slots.finish();
    final expected = ordered.map(matrix).toList();
    expect(mesh.instanceCount, expected.length);
    expect(tracked, orderedEquals(expected));
    mesh.updateInstanceTransforms((items) {
      expect(items, orderedEquals(expected));
      for (var i = 0; i < items.length; i++) {
        expect(identical(items[i], tracked[i]), isFalse);
      }
    });
    return writes;
  }

  test('an unchanged shared LOD batch keeps its occlusion matrices', () {
    expect(sync(poses), poses.length);
    final before = tracked.toList();
    expect(sync(poses), 0);
    for (var i = 0; i < before.length; i++) {
      expect(tracked[i], same(before[i]));
    }
  });

  test('replacement, removal, empty and return keep resident order', () {
    final a = poses.first, b = poses[1], c = poses.last;
    sync([a, b, c]);
    expect(sync([a, c]), 1);
    expect(sync([c, a, b]), 3);
    expect(sync([c, a]), 0);
    expect(sync([]), 0);
    expect(sync([]), 0);
    expect(sync([c, a]), 2);
  });

  test('an updated placement in the same slot refreshes both copies', () {
    final first = poses.first;
    sync([first, poses.last]);
    final changed = first.copyWith(yawRadians: 1.1, scale: 2);
    expect(sync([changed, poses.last]), 1);
    expect(sync([changed, poses.last]), 0);
    expect(sync([first, poses.last]), 1);
  });

  test('randomized region and LOD changes agree with full rebuilds', () {
    final rng = math.Random(104);
    for (var step = 0; step < 150; step++) {
      final list = List.generate(
        rng.nextInt(22),
        (_) => poses[rng.nextInt(poses.length)],
      );
      sync(list);
      expect(sync(list), 0);
    }
  });
}
