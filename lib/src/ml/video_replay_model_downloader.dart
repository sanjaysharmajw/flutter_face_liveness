import 'model_file_store.dart';

/// Downloads and caches the MiniFASNet-V2 model, used by default for both
/// `enableTFLite` and `enableVideoReplayDetection`.
///
/// Auto-downloads on first use; subsequent sessions load from cache instantly.
class VideoReplayModelDownloader {
  static const String _modelFileName = 'ffl_video_replay_v1.tflite';
  static const int _minValidBytes = 256 * 1024; // 256 KB

  /// Default bundled model — MiniFASNet-V2, input 80×80, 3 output classes.
  static const String bundledModelUrl =
      'https://github.com/sanjaysharmajw/flutter_face_liveness/releases/download/v2.0.0-models/MiniFASNetV2.tflite';

  /// Input size expected by the bundled model (square).
  static const int bundledInputSize = 80;

  /// Output index of the "real" class. The other two classes are attacks.
  static const int bundledRealClassIndex = 1;

  /// Crop scale for MiniFASNet: 2.7× the face bounding-box size.
  /// A larger crop is required so the model can see screen-reflection and
  /// moiré artefacts that indicate a replay attack.
  static const double bundledCropScale = 2.7;

  /// Selects MiniFASNet's input format (BGR, 0–255) in [TFLiteService].
  static const bool bundledUseImageNetBgr = true;

  final String modelUrl;
  final String? fallbackUrl;
  final void Function(double progress)? onProgress;

  VideoReplayModelDownloader({
    required this.modelUrl,
    this.fallbackUrl,
    this.onProgress,
  });

  static const _store = ModelFileStore(
    tag: 'VideoReplayModelDownloader',
    fileName: _modelFileName,
    bundledUrl: bundledModelUrl,
    minValidBytes: _minValidBytes,
    bundledSha256: '28f5519ae9f9afedf3ad674a2f89e0b1b4db95642cc039ce0db509f9a7bdc66c',
    bundledBytes: 1747828,
  );

  Future<String> ensureModel() async {
    final path = await _store.ensure(modelUrl, fallbackUrl: fallbackUrl, onProgress: onProgress);
    if (path != null) return path;
    throw VideoReplayModelDownloadException(
      'Failed to download video-replay model.\n'
      'URL: $modelUrl\n'
      'Upload MiniFASNetV2.tflite to your GitHub releases or set videoReplayModelUrl.',
    );
  }

  /// Delete the cached model to force a fresh download next time. Pass the
  /// [modelUrl] that was used, or nothing for the bundled model.
  static Future<void> clearCache([String? modelUrl]) => _store.clear(modelUrl);
}

class VideoReplayModelDownloadException implements Exception {
  const VideoReplayModelDownloadException(this.message);
  final String message;

  @override
  String toString() => 'VideoReplayModelDownloadException: $message';
}
