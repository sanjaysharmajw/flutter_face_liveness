import 'model_file_store.dart';

/// Downloads and caches a custom TFLite anti-spoof model on first use.
///
/// Mirrors the [FaceModelDownloader] pattern: the model is fetched once from
/// [modelUrl], stored permanently in the app documents directory, and returned
/// instantly from cache on all subsequent calls.
class TFLiteModelDownloader {
  static const String _modelFileName = 'ffl_anti_spoof_v1.tflite';

  /// Minimum valid file size — guards against incomplete downloads.
  static const int _minValidBytes = 512 * 1024; // 512 KB

  /// The FaceAntiSpoofing model used by default before v3.8.0. It does not
  /// separate real faces from fake ones, so `enableTFLite` now uses
  /// MiniFASNet-V2 unless a custom model is set.
  static const String bundledModelUrl =
      'https://github.com/sanjaysharmajw/flutter_face_liveness/releases/download/v2.0.0-models/FaceAntiSpoofing.tflite';

  /// Input size required by the bundled model.
  static const int bundledInputSize = 256;

  /// Remote URL to download the model from.
  final String modelUrl;

  /// Optional fallback URL tried if [modelUrl] returns a bad response.
  final String? fallbackUrl;

  /// Called with 0.0–1.0 during download; not called when served from cache.
  final void Function(double progress)? onProgress;

  TFLiteModelDownloader({
    required this.modelUrl,
    this.fallbackUrl,
    this.onProgress,
  });

  static const _store = ModelFileStore(
    tag: 'TFLiteModelDownloader',
    fileName: _modelFileName,
    bundledUrl: bundledModelUrl,
    minValidBytes: _minValidBytes,
    bundledSha256: 'a980757d55e2835aff69f2fa9b04914e21d426dd8a43588c2982d50e8038ec02',
    bundledBytes: 4113768,
  );

  /// Returns the absolute filesystem path to the cached model, downloading it
  /// first if it is missing or corrupted.
  ///
  /// Throws [TFLiteModelDownloadException] when both primary and fallback fail.
  Future<String> ensureModel() async {
    final path = await _store.ensure(modelUrl, fallbackUrl: fallbackUrl, onProgress: onProgress);
    if (path != null) return path;
    throw TFLiteModelDownloadException(
      'Failed to download TFLite anti-spoof model.\n'
      'Primary URL: $modelUrl\n'
      'Check your internet connection or set a valid tfliteModelUrl.',
    );
  }

  /// Delete the cached model to force a fresh download next time. Pass the
  /// [modelUrl] that was used, or nothing for the bundled model.
  static Future<void> clearCache([String? modelUrl]) => _store.clear(modelUrl);
}

class TFLiteModelDownloadException implements Exception {
  const TFLiteModelDownloadException(this.message);
  final String message;

  @override
  String toString() => 'TFLiteModelDownloadException: $message';
}
