import '../ml/model_file_store.dart';

/// Downloads and caches the YOLOv8n-face TFLite model on first use.
///
/// Mirrors [FaceModelDownloader]/[TFLiteModelDownloader]: fetched once from
/// [modelUrl], stored in the app documents directory, served from cache on
/// every subsequent call.
class YoloModelDownloader {
  static const String _modelFileName = 'ffl_yolov8n_face.tflite';

  /// Minimum valid file size — guards against incomplete downloads.
  static const int _minValidBytes = 512 * 1024; // 512 KB

  /// Default bundled YOLOv8n-face model — hosted on this package's own
  /// GitHub Release. Works out of the box; override [modelUrl] only to swap
  /// in a custom-trained/exported model.
  static const String bundledModelUrl =
      'https://github.com/sanjaysharmajw/flutter_face_liveness/releases/download/v3.2.0-models/yolov8n-face.tflite';

  /// Remote URL to download the model from.
  final String modelUrl;

  /// Optional fallback URL tried if [modelUrl] returns a bad response.
  final String? fallbackUrl;

  /// Called with 0.0–1.0 during download; not called when served from cache.
  final void Function(double progress)? onProgress;

  YoloModelDownloader({
    String? modelUrl,
    this.fallbackUrl,
    this.onProgress,
  }) : modelUrl = modelUrl ?? bundledModelUrl;

  static const _store = ModelFileStore(
    tag: 'YoloModelDownloader',
    fileName: _modelFileName,
    bundledUrl: bundledModelUrl,
    minValidBytes: _minValidBytes,
    bundledSha256: '85a19457127249bb7f2a0875ff344b9dc6021a2a371e14c77d4c0e5f22f7ed54',
    bundledBytes: 12662889,
  );

  /// Returns the absolute filesystem path to the cached model, downloading it
  /// first if it is missing or corrupted.
  ///
  /// Throws [YoloModelDownloadException] when both primary and fallback fail.
  Future<String> ensureModel() async {
    final path = await _store.ensure(modelUrl, fallbackUrl: fallbackUrl, onProgress: onProgress);
    if (path != null) return path;
    throw YoloModelDownloadException(
      'Failed to download the YOLOv8n-face model.\n'
      'Primary URL: $modelUrl\n'
      'Check your internet connection, or that the release asset exists.',
    );
  }

  /// Delete the cached model to force a fresh download next time. Pass the
  /// [modelUrl] that was used, or nothing for the bundled model.
  static Future<void> clearCache([String? modelUrl]) => _store.clear(modelUrl);
}

class YoloModelDownloadException implements Exception {
  const YoloModelDownloadException(this.message);
  final String message;

  @override
  String toString() => 'YoloModelDownloadException: $message';
}
