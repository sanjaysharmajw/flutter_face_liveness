import '../ml/model_file_store.dart';

/// Downloads and caches the SCRFD-2.5G-KPS TFLite model on first use.
///
/// Mirrors [YoloModelDownloader]/[FaceModelDownloader]: fetched once from
/// [modelUrl], stored in the app documents directory, served from cache on
/// every subsequent call.
class ScrfdModelDownloader {
  static const String _modelFileName = 'ffl_scrfd_2.5g_face.tflite';

  /// Minimum valid file size — guards against incomplete downloads.
  static const int _minValidBytes = 512 * 1024; // 512 KB

  /// Default bundled SCRFD-2.5G-KPS model.
  ///
  /// Converted from the verified official InsightFace ONNX export
  /// (`scrfd_2.5g_bnkps.onnx`, hosted at the `.onnx` sibling asset in this
  /// same release) via `onnx2tf` — see CHANGELOG for the conversion steps.
  static const String bundledModelUrl =
      'https://github.com/sanjaysharmajw/flutter_face_liveness/releases/download/v3.2.0-models/scrfd_2.5g_bnkps_float32.tflite';

  /// Remote URL to download the model from.
  final String modelUrl;

  /// Optional fallback URL tried if [modelUrl] returns a bad response.
  final String? fallbackUrl;

  /// Called with 0.0–1.0 during download; not called when served from cache.
  final void Function(double progress)? onProgress;

  ScrfdModelDownloader({
    String? modelUrl,
    this.fallbackUrl,
    this.onProgress,
  }) : modelUrl = modelUrl ?? bundledModelUrl;

  static const _store = ModelFileStore(
    tag: 'ScrfdModelDownloader',
    fileName: _modelFileName,
    bundledUrl: bundledModelUrl,
    minValidBytes: _minValidBytes,
    bundledSha256: '894527f0b6836b999c5af90457b71eca230dd73145e65de0f54d5f69046e987b',
    bundledBytes: 3299444,
  );

  /// Returns the absolute filesystem path to the cached model, downloading it
  /// first if it is missing or corrupted.
  ///
  /// Throws [ScrfdModelDownloadException] when both primary and fallback fail.
  Future<String> ensureModel() async {
    final path = await _store.ensure(modelUrl, fallbackUrl: fallbackUrl, onProgress: onProgress);
    if (path != null) return path;
    throw ScrfdModelDownloadException(
      'Failed to download the SCRFD-2.5G-KPS model.\n'
      'Primary URL: $modelUrl\n'
      'Check your internet connection, or that the release asset exists.',
    );
  }

  /// Delete the cached model to force a fresh download next time. Pass the
  /// [modelUrl] that was used, or nothing for the bundled model.
  static Future<void> clearCache([String? modelUrl]) => _store.clear(modelUrl);
}

class ScrfdModelDownloadException implements Exception {
  const ScrfdModelDownloadException(this.message);
  final String message;

  @override
  String toString() => 'ScrfdModelDownloadException: $message';
}
