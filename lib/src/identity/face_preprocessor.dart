import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../ml/frame_sampler.dart';

/// Crops a face region from a raw camera frame and converts it to
/// a 160×160 Float32 RGB tensor (values in [-1, 1]) suitable as
/// MobileFaceNet / FaceNet input.
///
/// When eye positions are supplied, an eye-aligned similarity transform is
/// applied so that both eyes land at fixed target coordinates in every output
/// image. This dramatically reduces intra-person embedding variance and
/// separates same-person and different-person similarity distributions.
///
/// The crop is always upright: the eyes are ordered by their position in the
/// upright image, not by name, so it does not matter which one a detector
/// calls "left".
class FacePreprocessor {
  static const int targetSize = 160;

  // Target eye layout inside the 160×160 output tensor, by position in the
  // image: left eye at (48, 60), right eye at (112, 60).
  static const double _tgtMidX    = 80.0;   // (48 + 112) / 2
  static const double _tgtMidY    = 60.0;
  static const double _tgtEyeDist = 64.0;   // 112 - 48

  /// Returns a [Float32List] of length `160 * 160 * 3`, or `null` on error.
  ///
  /// [imageBytes]       — NV21 bytes (Android) or BGRA8888 bytes (iOS).
  /// [imageWidth]       — original frame width (before any ML Kit rotation).
  /// [imageHeight]      — original frame height.
  /// [bbox]             — face bounding box in ML Kit output space.
  /// [sensorOrientation]— degrees (0, 90, 180, 270) as reported by the camera.
  /// [leftEyeX/Y]       — one eye landmark in ML Kit output space (optional).
  /// [rightEyeX/Y]      — the other eye landmark (optional).
  /// [coordinatesInSensorSpace] — true when the box and eyes are positions in
  /// the raw, unrotated buffer instead of ML Kit's upright space.
  ///
  /// When eye positions are provided, an eye-aligned crop is used (preferred).
  /// Falls back to padded-bbox crop when eye positions are absent.
  static Float32List? prepare({
    required Uint8List imageBytes,
    required int imageWidth,
    required int imageHeight,
    required Rect bbox,
    required int sensorOrientation,
    double? leftEyeX,
    double? leftEyeY,
    double? rightEyeX,
    double? rightEyeY,
    bool coordinatesInSensorSpace = false,
  }) {
    final isIOS = Platform.isIOS;
    return prepareFromSampler(
      // iOS frames are delivered upright; Android's follow the sensor.
      FrameSampler(
        bytes: imageBytes,
        bufferWidth: imageWidth,
        bufferHeight: imageHeight,
        format: isIOS ? FramePixelFormat.bgra8888 : FramePixelFormat.nv21,
        rotation: isIOS ? 0 : sensorOrientation,
      ),
      bbox: bbox,
      leftEyeX: leftEyeX, leftEyeY: leftEyeY,
      rightEyeX: rightEyeX, rightEyeY: rightEyeY,
      coordinatesInSensorSpace: coordinatesInSensorSpace,
    );
  }

  /// Core of [prepare], independent of the platform and pixel format.
  static Float32List? prepareFromSampler(
    FrameSampler frame, {
    required Rect bbox,
    double? leftEyeX,
    double? leftEyeY,
    double? rightEyeX,
    double? rightEyeY,
    bool coordinatesInSensorSpace = false,
  }) {
    try {
      final hasEyes = leftEyeX != null && leftEyeY != null &&
                      rightEyeX != null && rightEyeY != null;
      var a = hasEyes ? (leftEyeX, leftEyeY) : null;
      var b = hasEyes ? (rightEyeX, rightEyeY) : null;
      var box = bbox;
      if (coordinatesInSensorSpace) {
        a = a == null ? null : frame.toUpright(a.$1, a.$2);
        b = b == null ? null : frame.toUpright(b.$1, b.$2);
        final p = frame.toUpright(bbox.left, bbox.top);
        final q = frame.toUpright(bbox.right, bbox.bottom);
        box = Rect.fromLTRB(math.min(p.$1, q.$1), math.min(p.$2, q.$2),
            math.max(p.$1, q.$1), math.max(p.$2, q.$2));
      }

      final out = Float32List(targetSize * targetSize * 3);
      if (a != null && b != null && _alignedCrop(frame, a, b, out)) return out;
      _boxCrop(frame, box, out);
      return out;
    } catch (e) {
      debugPrint('[FacePreprocessor] $e');
      return null;
    }
  }

  /// Applies a similarity transform (rotate + scale + translate) that puts the
  /// eyes at fixed positions. Returns false when the eyes are too close
  /// together to be reliable.
  static bool _alignedCrop(
    FrameSampler frame, (double, double) a, (double, double) b, Float32List out,
  ) {
    final (l, r) = a.$1 <= b.$1 ? (a, b) : (b, a);
    final dx = r.$1 - l.$1, dy = r.$2 - l.$2;
    final dist = math.sqrt(dx * dx + dy * dy);
    if (dist < 8) return false;

    // Output pixel → source position: scale up, rotate by the eye angle.
    final cosA = dx / _tgtEyeDist, sinA = dy / _tgtEyeDist;
    final midX = (l.$1 + r.$1) / 2, midY = (l.$2 + r.$2) / 2;
    int i = 0;
    for (int oy = 0; oy < targetSize; oy++) {
      for (int ox = 0; ox < targetSize; ox++, i += 3) {
        final ddx = ox - _tgtMidX, ddy = oy - _tgtMidY;
        frame.bilinear(
          midX + ddx * cosA - ddy * sinA,
          midY + ddx * sinA + ddy * cosA,
          out, i,
        );
      }
    }
    _normalize(out);
    return true;
  }

  /// Fallback without eye positions: the face box plus 20 % padding.
  static void _boxCrop(FrameSampler frame, Rect box, Float32List out) {
    final px = box.width * 0.20, py = box.height * 0.20;
    final x0 = math.max(0.0, box.left - px);
    final y0 = math.max(0.0, box.top - py);
    final w  = math.min(frame.width.toDouble(), box.right + px) - x0;
    final h  = math.min(frame.height.toDouble(), box.bottom + py) - y0;
    int i = 0;
    for (int oy = 0; oy < targetSize; oy++) {
      for (int ox = 0; ox < targetSize; ox++, i += 3) {
        frame.bilinear(x0 + ox * w / targetSize, y0 + oy * h / targetSize, out, i);
      }
    }
    _normalize(out);
  }

  static void _normalize(Float32List v) {
    for (int i = 0; i < v.length; i++) {
      v[i] = v[i] / 128.0 - 1.0;
    }
  }
}
