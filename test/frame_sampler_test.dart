import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter_face_liveness/src/identity/face_preprocessor.dart';
import 'package:flutter_face_liveness/src/ml/face_detector_service.dart' show packedBgra;
import 'package:flutter_face_liveness/src/ml/frame_sampler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

const _w = 120, _h = 160;

/// Upright test picture: every pixel different, smooth enough to interpolate.
img.Image _upright() {
  final image = img.Image(width: _w, height: _h);
  for (int y = 0; y < _h; y++) {
    for (int x = 0; x < _w; x++) {
      image.setPixelRgb(x, y, 2 * x, y, (x + y) ~/ 2);
    }
  }
  return image;
}

/// [upright] as a sensor would store it, so that turning the buffer clockwise
/// by [rotation] degrees makes it upright again. This is the direction ML Kit
/// uses, checked on an Android phone.
FrameSampler _sensorFrame(img.Image upright, int rotation) {
  final buffer = rotation == 0
      ? upright
      : img.copyRotate(upright, angle: 360 - rotation);
  return FrameSampler(
    bytes: buffer.getBytes(order: img.ChannelOrder.rgb),
    bufferWidth: buffer.width,
    bufferHeight: buffer.height,
    format: FramePixelFormat.rgb888,
    rotation: rotation,
  );
}

double _maxDifference(Float32List a, Float32List b) {
  double m = 0;
  for (int i = 0; i < a.length; i++) {
    m = math.max(m, (a[i] - b[i]).abs());
  }
  return m;
}

void main() {
  final upright = _upright();

  for (final rotation in [0, 90, 180, 270]) {
    test('reads a $rotation° sensor frame upright', () {
      final frame = _sensorFrame(upright, rotation);
      expect((frame.width, frame.height), (_w, _h));
      for (final (x, y) in [(0, 0), (_w - 1, 0), (0, _h - 1), (37, 91)]) {
        final p = upright.getPixel(x, y);
        expect(frame.rgbAt(x, y),
            (p.r.toInt() << 16) | (p.g.toInt() << 8) | p.b.toInt());
        final (bx, by) = frame.toBuffer(x.toDouble(), y.toDouble());
        expect(frame.toUpright(bx, by), (x.toDouble(), y.toDouble()));
      }
    });

    test('bufferBox covers the same pixels at $rotation°', () {
      final frame = _sensorFrame(upright, rotation);
      final box = frame.bufferBox(10, 20, 50, 80);
      final (cx, cy) = frame.toUpright(
          (box.left + box.right - 1) / 2, (box.top + box.bottom - 1) / 2);
      expect(cx, closeTo(30, 1));
      expect(cy, closeTo(50, 1));
    });

    test('face crop at $rotation° equals the upright crop', () {
      Float32List crop(FrameSampler f, {bool swapEyes = false}) =>
          FacePreprocessor.prepareFromSampler(
            f,
            bbox: const Rect.fromLTRB(20, 20, 100, 120),
            leftEyeX:  swapEyes ? 80 : 40, leftEyeY:  swapEyes ? 64 : 60,
            rightEyeX: swapEyes ? 40 : 80, rightEyeY: swapEyes ? 60 : 64,
          )!;
      final expected = crop(_sensorFrame(upright, 0));
      final frame = _sensorFrame(upright, rotation);
      expect(_maxDifference(crop(frame), expected), lessThan(1e-5));
      expect(_maxDifference(crop(frame, swapEyes: true), expected), lessThan(1e-5),
          reason: 'the eye names must not matter');
    });

    test('sensor-space coordinates give the same crop at $rotation°', () {
      final frame = _sensorFrame(upright, rotation);
      final a = frame.toBuffer(40, 60), b = frame.toBuffer(80, 64);
      final crop = FacePreprocessor.prepareFromSampler(
        frame, bbox: Rect.zero,
        leftEyeX: a.$1, leftEyeY: a.$2, rightEyeX: b.$1, rightEyeY: b.$2,
        coordinatesInSensorSpace: true,
      )!;
      final expected = FacePreprocessor.prepareFromSampler(
        _sensorFrame(upright, 0), bbox: Rect.zero,
        leftEyeX: 40, leftEyeY: 60, rightEyeX: 80, rightEyeY: 64,
      )!;
      expect(_maxDifference(crop, expected), lessThan(1e-5));
    });
  }

  test('the eyes land on their target positions', () {
    final crop = FacePreprocessor.prepareFromSampler(
      _sensorFrame(upright, 270), bbox: Rect.zero,
      leftEyeX: 40, leftEyeY: 60, rightEyeX: 80, rightEyeY: 60,
    )!;
    double red(int x, int y) => (crop[(y * 160 + x) * 3] + 1) * 128;
    double green(int x, int y) => (crop[(y * 160 + x) * 3 + 1] + 1) * 128;
    expect(red(48, 60), closeTo(80, 0.1)); // 2 * x of the left eye
    expect(red(112, 60), closeTo(160, 0.1));
    expect(green(48, 60), closeTo(60, 0.1));
    expect(green(48, 100), greaterThan(green(48, 60)), reason: 'not upside down');
  });

  test('packedBgra removes the row padding', () {
    const width = 2, height = 2, stride = 12;
    final padded = Uint8List.fromList(List.generate(stride * height, (i) => i));
    expect(packedBgra(padded, width, height, stride),
        [0, 1, 2, 3, 4, 5, 6, 7, 12, 13, 14, 15, 16, 17, 18, 19]);
    expect(identical(packedBgra(padded, 3, height, stride), padded), isTrue);
  });
}
