import '../ml/model_file_store.dart';

/// Downloads and caches the FaceNet TFLite model on first use.
///
/// The model is fetched once from the package's GitHub release, then stored
/// permanently in the app's documents directory. Subsequent calls return
/// instantly from the cache with no network activity.
class FaceModelDownloader {
  static const String _modelFileName = 'ffl_mobile_face_net_v1.tflite';

  /// GitHub Releases download URL for the bundled FaceNet model.
  static const String _modelUrl =
      'https://github.com/sanjaysharmajw/flutter_face_liveness/releases/download/v2.0.0-models/mobile_face_net.tflite';

  /// Fallback mirror (in case primary URL is unavailable).
  static const String _fallbackUrl =
      'https://github.com/shubham0204/FaceRecognition_With_FaceNet_Android/raw/master/app/src/main/assets/facenet.tflite';

  /// Minimum valid file size (sanity check against incomplete downloads).
  static const int _minValidBytes = 1024 * 1024; // 1 MB

  // Progress callback — value 0.0 to 1.0, null when complete
  final void Function(double progress)? onProgress;

  FaceModelDownloader({this.onProgress});

  static const _store = ModelFileStore(
    tag: 'FaceModelDownloader',
    fileName: _modelFileName,
    bundledUrl: _modelUrl,
    minValidBytes: _minValidBytes,
    bundledSha256: 'd7c1f7f130376982c7004920ddc41925ac2e5aecf6522f476c8bbb3669db7013',
    bundledBytes: 23705216,
  );

  /// Returns the local path to the cached model, downloading it if needed.
  ///
  /// Throws [FaceModelDownloadException] on failure.
  Future<String> ensureModel() async {
    final path = await _store.ensure(_modelUrl, fallbackUrl: _fallbackUrl, onProgress: onProgress);
    if (path != null) return path;
    throw const FaceModelDownloadException(
      'Failed to download the FaceNet model from both primary and fallback URLs.\n'
      'Check your internet connection and try again.',
    );
  }

  /// Delete the cached model to force a fresh download next time.
  static Future<void> clearCache() => _store.clear();
}

class FaceModelDownloadException implements Exception {
  const FaceModelDownloadException(this.message);
  final String message;

  @override
  String toString() => 'FaceModelDownloadException: $message';
}
