/// Turns noisy per-frame model scores into one stable score.
///
/// A single frame can score badly (motion blur) or luckily well, so the median
/// of the recent ones is used. The anti-spoof models were trained on faces
/// looking at the camera, so frontal frames are preferred once there are
/// [minFrontal] of them.
class ScoreTracker {
  ScoreTracker({this.windowSize = 15, this.minFrontal = 3});

  final int windowSize;
  final int minFrontal;

  final List<double> _all     = [];
  final List<double> _frontal = [];

  void add(double score, {required bool isFrontal}) {
    _push(_all, score);
    if (isFrontal) _push(_frontal, score);
  }

  /// Median of the recent scores, or null before the first one.
  double? get value {
    final source = _frontal.length >= minFrontal ? _frontal : _all;
    if (source.isEmpty) return null;
    final sorted = List.of(source)..sort();
    final mid = sorted.length ~/ 2;
    return sorted.length.isOdd
        ? sorted[mid]
        : (sorted[mid - 1] + sorted[mid]) / 2;
  }

  void reset() {
    _all.clear();
    _frontal.clear();
  }

  void _push(List<double> list, double score) {
    list.add(score);
    if (list.length > windowSize) list.removeAt(0);
  }
}
