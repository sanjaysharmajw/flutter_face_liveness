import 'dart:typed_data';

import 'package:flutter_face_liveness/src/identity/yolo_face_detector_service.dart';
import 'package:flutter_face_liveness/src/ml/frame_sampler.dart';
import 'package:flutter_face_liveness/src/ml/score_tracker.dart';
import 'package:flutter_face_liveness/src/ml/tflite_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// One confident face among [anchors] boxes in a `[1, 20, N]` output.
Float32List _yoloOutput(double unit, {int anchors = 10}) {
  final out = Float32List(20 * anchors);
  void set(int channel, double v) => out[channel * anchors + 3] = v;
  set(0, 320 / unit); // centre x
  set(1, 320 / unit); // centre y
  set(2, 200 / unit); // width
  set(3, 240 / unit); // height
  set(4, 0.9);
  for (int k = 0; k < 5; k++) {
    set(5 + k * 3, (280 + 20 * k) / unit);
    set(6 + k * 3, 300 / unit);
    set(7 + k * 3, 0.99);
  }
  return out;
}

void main() {
  group('decodeYoloOutput', () {
    List<YoloFaceDetection> decode(double unit) => decodeYoloOutput(
          _yoloOutput(unit), [1, 20, 10],
          inputSize: 640, scale: 0.5, padX: 140, padY: 0,
          srcW: 720, srcH: 1280, confidenceThreshold: 0.4,
        );

    test('the bundled model reports fractions of the input size', () {
      final face = decode(640).single;
      expect(face.boundingBox.left, closeTo(160, 0.01));
      expect(face.boundingBox.width, closeTo(400, 0.01));
      expect(face.boundingBox.height, closeTo(480, 0.01));
      expect(face.hasEyes, isTrue);
      expect(face.leftEye!.dx, closeTo(280, 0.01));
      expect(face.leftEye!.dy, closeTo(600, 0.01));
    });

    test('pixel coordinates give the same result', () {
      expect(decode(1).single.boundingBox.width, closeTo(400, 0.01));
    });
  });

  group('anti-spoof model input', () {
    FrameSampler solid(int r, int g, int b) => FrameSampler(
          bytes: Uint8List.fromList(
              [for (int i = 0; i < 100 * 100; i++) ...[r, g, b]]),
          bufferWidth: 100, bufferHeight: 100, format: FramePixelFormat.rgb888,
        );

    test('MiniFASNet gets BGR sent as 2p - 1', () {
      final input = prepareAntiSpoofInput(solid(200, 100, 50), 30, 30, 60, 70,
          size: 80, cropScale: 2.7, miniFasNet: true);
      expect(input.length, 80 * 80 * 3);
      expect(input.sublist(0, 3), [99, 199, 399]);
    });

    test('accepts every box that fills the frame', () {
      final frame = solid(1, 2, 3);
      for (double size = 30; size < 130; size += 0.37) {
        prepareAntiSpoofInput(frame, 50 - size / 2, 50 - size / 3, 50 + size / 2,
            50 + size / 1.7, size: 4, cropScale: 2.7, miniFasNet: true);
      }
    });

    test('other models get RGB in [-1, 1]', () {
      final input = prepareAntiSpoofInput(solid(255, 0, 255), 30, 30, 60, 70,
          size: 8, cropScale: 1.4, miniFasNet: false);
      expect(input.sublist(0, 3), [1, -1, 1]);
    });
  });

  test('classProbabilities keeps probabilities and converts logits', () {
    expect(classProbabilities([0.2, 0.7, 0.1]), [0.2, 0.7, 0.1]);
    final p = classProbabilities([1000, 1001, 999]);
    expect(p.reduce((a, b) => a + b), closeTo(1, 1e-9));
    expect(p[1], closeTo(0.665, 0.001));
  });

  test('ScoreTracker uses the median and prefers frontal frames', () {
    final t = ScoreTracker();
    expect(t.value, isNull);
    for (final s in [0.1, 0.2, 0.3]) {
      t.add(s, isFrontal: false);
    }
    expect(t.value, 0.2);
    for (final s in [0.9, 0.0, 0.95]) {
      t.add(s, isFrontal: true);
    }
    expect(t.value, 0.9);
    t.reset();
    expect(t.value, isNull);
  });
}
