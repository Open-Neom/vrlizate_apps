import 'package:sint/sint.dart';
import 'package:vrlizate_commons/vrlizate_commons.dart' show VrSintController;

import 'vrlw_scene_adapter.dart';

/// Reactive SINT controller for [VrlzWorldViewer] UI and lifecycle overlays.
///
/// Isolates HUD banners, loading spinners, error states, passport lock flags,
/// and pop guards into surgical [Obx] subtrees so autosave notices or overlay
/// changes never force a full [StereoSceneView] widget rebuild.
class VrlzWorldViewerController extends VrSintController {
  /// Whether a world archive or portal transition is currently loading.
  final RxBool loading = true.obs;

  /// Fatal world load or runtime rendering error, if any.
  final Rx<Object?> error = Rx<Object?>(null);

  /// Non-fatal persistence or expedition UI notice displayed at the bottom.
  final Rx<String?> saveError = Rx<String?>(null);

  /// Whether the in-world 3D expedition passport overlay is currently open.
  final RxBool passportOpen = false.obs;

  /// Whether [PopScope] currently allows popping the route after save flush.
  final RxBool canPop = false.obs;

  /// Active loaded scene adapter rendered by [StereoSceneView].
  final Rx<VrlwSceneAdapter?> adapter = Rx<VrlwSceneAdapter?>(null);

  /// Monotonic world generation key used to recreate [StereoSceneView] on travel.
  final RxInt generation = 0.obs;

  /// Marks a world transition as loaded atomically in a single SINT batch.
  void setWorldLoaded({
    required VrlwSceneAdapter loadedAdapter,
    required int worldGeneration,
  }) {
    if (isClosed) return;
    Sint.batch(() {
      adapter.value = loadedAdapter;
      generation.value = worldGeneration;
      loading.value = false;
      error.value = null;
    });
  }

  /// Marks loading as failed atomically in a single SINT batch.
  void setLoadFailed(Object loadError) {
    if (isClosed) return;
    Sint.batch(() {
      loading.value = false;
      error.value = loadError;
    });
  }

  /// Aborts a travel transition with an optional save/status error message.
  void cancelTravel({String? message}) {
    if (isClosed) return;
    Sint.batch(() {
      loading.value = false;
      if (message != null) {
        saveError.value = message;
      }
    });
  }

  /// Sets or clears the non-fatal save error banner.
  void setSaveError(String? message) {
    if (isClosed) return;
    saveError.value = message;
  }

  /// Updates the loading flag.
  void setLoading(bool value) {
    if (isClosed) return;
    loading.value = value;
  }

  /// Updates the passport open state.
  void setPassportOpen(bool value) {
    if (isClosed) return;
    passportOpen.value = value;
  }

  /// Updates the fatal error state.
  void setError(Object? value) {
    if (isClosed) return;
    error.value = value;
  }

  /// Updates the [PopScope] `canPop` gate.
  void setCanPop(bool value) {
    if (isClosed) return;
    canPop.value = value;
  }

  /// Clears the active adapter reference prior to world teardown or reload.
  void clearAdapter() {
    if (isClosed) return;
    adapter.value = null;
  }
}
