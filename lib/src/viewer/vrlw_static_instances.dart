import 'package:flutter_scene/scene.dart' as fs;
import 'package:vector_math/vector_math.dart' as vm;
import 'package:vrlizate_world/vrlizate_world.dart';

/// Reconciles one static primitive in the adapter's resident order. A shared
/// LOD primitive has one fixed local transform, so the same immutable pose in
/// the same slot produces the exact same matrix, even after a region refresh.
final class VrlwStaticInstances {
  VrlwStaticInstances(this._mesh, this._tracked);

  final fs.InstancedMesh _mesh;
  final List<vm.Matrix4> _tracked;
  final _poses = <VrWorldTransform>[];
  int _next = 0;

  void begin() => _next = 0;

  /// Advance only on a match. On a miss the caller must supply [write].
  bool retain(VrWorldTransform pose) {
    if (_next >= _poses.length || !identical(_poses[_next], pose)) return false;
    _next++;
    return true;
  }

  /// Takes ownership of the composed matrix. Flutter Scene copies it into
  /// the mesh, leaving this one available for the adapter's occlusion view.
  void write(VrWorldTransform pose, vm.Matrix4 matrix) {
    if (_next == _poses.length) {
      _mesh.addInstance(matrix);
      _poses.add(pose);
      _tracked.add(matrix);
    } else {
      _mesh.setInstanceTransform(_next, matrix);
      _poses[_next] = pose;
      _tracked[_next] = matrix;
    }
    _next++;
  }

  void finish() {
    if (_next == _poses.length) return;
    if (_next == 0) {
      _mesh.clearInstances();
    } else {
      // Remove only from the tail so all retained indices stay valid.
      while (_mesh.instanceCount > _next) {
        _mesh.removeInstanceAt(_mesh.instanceCount - 1);
      }
    }
    _poses.length = _next;
    _tracked.length = _next;
  }
}
