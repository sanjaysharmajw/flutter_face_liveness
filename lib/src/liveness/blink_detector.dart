import '../models/face_data.dart';
import '../models/face_mesh_data.dart';

/// Detects genuine eye blinks — fires as soon as both eyes close (not on re-open).
///
/// Firing on close instead of on re-open eliminates the 150–300 ms wait for the
/// full close→open cycle, making detection feel instant.
///
/// A "was recently open" guard prevents false positives from people with
/// naturally droopy eyelids: both eyes must have been seen clearly open
/// (probability > [_openThreshold]) within the last [_wasOpenWindowMs] before
/// a close event is accepted as a blink.
///
/// The eyes must also close clearly compared with how open they just were.
/// Without that, a value wobbling around the threshold (0.71 → 0.67, as happens
/// with a photo) counted as a blink.
class BlinkDetector {
  // ML Kit probability thresholds (used when Face Mesh is unavailable)
  static const double _closedThreshold = 0.68; // raised 0.65→0.68: catches mid-blink earlier
  static const double _openThreshold   = 0.70; // hysteresis gap = 0.02
  // Face Mesh geometric eyelid-gap thresholds (eyelid gap / face height)
  // More reliable than ML Kit probability: device-independent, scale-invariant.
  // Open eye ≈ 0.03–0.06; closing ≈ 0.015–0.025; fully closed ≈ 0.00–0.015.
  static const double _meshClosedThreshold = 0.022; // raised 0.018→0.022: fires earlier in blink
  static const double _meshOpenThreshold   = 0.028; // hysteresis gap = 0.006
  // Required drop from the widest opening within [_wasOpenWindowMs].
  static const double _minDrop      = 0.35; // ML Kit probability
  static const double _meshMaxRatio = 0.60; // mesh gap relative to its peak
  // Shared timing constants
  static const int    _wasOpenWindowMs = 1500;
  static const int    _debounceMs      = 300;  // lowered 400→300ms: faster re-arm after blink
  static const int    _eyeSyncWindowMs = 250;  // raised 200→250ms: more forgiving L/R sync

  int _leftClosedAtMs  = 0;
  int _rightClosedAtMs = 0;
  int _leftOpenAtMs    = 0;
  int _rightOpenAtMs   = 0;
  int _lastBlinkMs     = 0;

  final _leftPeak      = _RecentPeak(_wasOpenWindowMs);
  final _rightPeak     = _RecentPeak(_wasOpenWindowMs);
  final _leftMeshPeak  = _RecentPeak(_wasOpenWindowMs);
  final _rightMeshPeak = _RecentPeak(_wasOpenWindowMs);

  /// Call on every frame. Returns true exactly once per detected blink.
  ///
  /// When [meshData] is supplied, uses geometric eyelid-gap values instead of
  /// ML Kit IR-based probabilities. The mesh signal is device-independent and
  /// catches fast blinks reliably even on low-fps cameras.
  ///
  /// [nowMs] is the frame time; defaults to the current time.
  bool process(FaceData face, {FaceMeshData? meshData, int? nowMs}) {
    nowMs ??= DateTime.now().millisecondsSinceEpoch;

    bool closed(double p, _RecentPeak peak) =>
        p < _closedThreshold && peak.value - p >= _minDrop;
    bool meshClosed(double gap, _RecentPeak peak) =>
        gap < _meshClosedThreshold && gap <= peak.value * _meshMaxRatio;

    // Always update from ML Kit — runs every frame, never misses a fast blink.
    // ML Kit is the primary source; mesh supplements it on devices where the
    // IR-based probability is unreliable.
    final left = face.leftEyeOpenProbability, right = face.rightEyeOpenProbability;
    if (left  > _openThreshold) _leftOpenAtMs  = nowMs;
    if (right > _openThreshold) _rightOpenAtMs = nowMs;
    _leftPeak.add(left, nowMs);
    _rightPeak.add(right, nowMs);
    if (closed(left, _leftPeak))   _leftClosedAtMs  = nowMs;
    if (closed(right, _rightPeak)) _rightClosedAtMs = nowMs;

    // Face Mesh eyelid gap supplements ML Kit (OR logic: either source can
    // trigger). Mesh is throttled to every 3rd frame — without the ML Kit
    // pass above, fast blinks between mesh frames would be silently missed.
    if (meshData != null) {
      final l = meshData.leftEyeOpenness, r = meshData.rightEyeOpenness;
      if (l > _meshOpenThreshold) _leftOpenAtMs  = nowMs;
      if (r > _meshOpenThreshold) _rightOpenAtMs = nowMs;
      _leftMeshPeak.add(l, nowMs);
      _rightMeshPeak.add(r, nowMs);
      if (meshClosed(l, _leftMeshPeak))  _leftClosedAtMs  = nowMs;
      if (meshClosed(r, _rightMeshPeak)) _rightClosedAtMs = nowMs;
    }

    // Both eyes closed within the sync window (handles 1–2 frame L/R offset)
    final bothClosed = (nowMs - _leftClosedAtMs  < _eyeSyncWindowMs) &&
                       (nowMs - _rightClosedAtMs < _eyeSyncWindowMs);

    // Both eyes were clearly open recently (guards against droopy eyelids)
    final wasOpen = (nowMs - _leftOpenAtMs  < _wasOpenWindowMs) &&
                    (nowMs - _rightOpenAtMs < _wasOpenWindowMs);

    // Fire immediately on close — no waiting for re-open
    if (bothClosed && wasOpen && nowMs - _lastBlinkMs > _debounceMs) {
      _lastBlinkMs = nowMs;
      return true;
    }

    return false;
  }

  void reset() {
    _leftClosedAtMs  = 0;
    _rightClosedAtMs = 0;
    _leftOpenAtMs    = 0;
    _rightOpenAtMs   = 0;
    _lastBlinkMs     = 0;
    _leftPeak.reset();
    _rightPeak.reset();
    _leftMeshPeak.reset();
    _rightMeshPeak.reset();
  }
}

/// Largest value seen within the last [windowMs].
class _RecentPeak {
  _RecentPeak(this.windowMs);

  final int windowMs;
  final List<(int, double)> _samples = [];

  double get value =>
      _samples.fold(0.0, (m, s) => s.$2 > m ? s.$2 : m);

  void add(double v, int nowMs) {
    _samples.add((nowMs, v));
    _samples.removeWhere((s) => nowMs - s.$1 > windowMs);
  }

  void reset() => _samples.clear();
}
