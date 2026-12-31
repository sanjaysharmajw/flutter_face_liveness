import 'dart:math' as math;
import 'dart:typed_data';

/// Pixel layout of the buffer behind a [FrameSampler].
enum FramePixelFormat { nv21, bgra8888, rgb888 }

/// Reads a raw camera buffer as if it were stored upright.
///
/// Android delivers sensor-oriented NV21 frames (a portrait face lies on its
/// side), while ML Kit reports coordinates in the upright image. Sampling
/// through this class lets every consumer work in that one upright space.
///
/// [rotation] is the clockwise rotation, in degrees, that makes the buffer
/// upright — the same value handed to ML Kit. Isolate-safe (no `dart:ui`).
class FrameSampler {
  FrameSampler({
    required this.bytes,
    required this.bufferWidth,
    required this.bufferHeight,
    required this.format,
    this.rotation = 0,
  });

  final Uint8List bytes;
  final int bufferWidth;
  final int bufferHeight;
  final FramePixelFormat format;
  final int rotation;

  bool get _swapped => rotation == 90 || rotation == 270;

  /// Size of the upright image.
  int get width  => _swapped ? bufferHeight : bufferWidth;
  int get height => _swapped ? bufferWidth : bufferHeight;

  /// Upright coordinates → buffer coordinates.
  (double, double) toBuffer(double x, double y) => switch (rotation) {
        90  => (y, bufferHeight - 1 - x),
        270 => (bufferWidth - 1 - y, x),
        180 => (bufferWidth - 1 - x, bufferHeight - 1 - y),
        _   => (x, y),
      };

  /// Buffer coordinates → upright coordinates.
  (double, double) toUpright(double x, double y) => switch (rotation) {
        90  => (bufferHeight - 1 - y, x),
        270 => (y, bufferWidth - 1 - x),
        180 => (bufferWidth - 1 - x, bufferHeight - 1 - y),
        _   => (x, y),
      };

  /// The pixels covered by an upright box, as buffer bounds clamped to the
  /// buffer ([right] and [bottom] are exclusive).
  ({int left, int top, int right, int bottom}) bufferBox(
    double left, double top, double right, double bottom,
  ) {
    final a = toBuffer(left, top), b = toBuffer(right, bottom);
    final l = math.min(a.$1, b.$1).toInt().clamp(0, bufferWidth - 1);
    final t = math.min(a.$2, b.$2).toInt().clamp(0, bufferHeight - 1);
    return (
      left: l, top: t,
      right:  math.max(a.$1, b.$1).toInt().clamp(l + 1, bufferWidth),
      bottom: math.max(a.$2, b.$2).toInt().clamp(t + 1, bufferHeight),
    );
  }

  /// Luma (0–255) at buffer position ([bx], [by]), which must be in range.
  int lumaAt(int bx, int by) {
    final i = by * bufferWidth + bx;
    switch (format) {
      case FramePixelFormat.nv21:
        return bytes[i];
      case FramePixelFormat.bgra8888:
        final p = i * 4;
        return (77 * bytes[p + 2] + 150 * bytes[p + 1] + 29 * bytes[p]) >> 8;
      case FramePixelFormat.rgb888:
        final p = i * 3;
        return (77 * bytes[p] + 150 * bytes[p + 1] + 29 * bytes[p + 2]) >> 8;
    }
  }

  /// Pixel at upright ([x], [y]) packed as `0xRRGGBB`. Out-of-range
  /// coordinates are clamped to the nearest edge pixel.
  int rgbAt(int x, int y) {
    x = x < 0 ? 0 : (x >= width ? width - 1 : x);
    y = y < 0 ? 0 : (y >= height ? height - 1 : y);
    final int bx, by;
    switch (rotation) {
      case 90:  bx = y;                   by = bufferHeight - 1 - x;
      case 270: bx = bufferWidth - 1 - y; by = x;
      case 180: bx = bufferWidth - 1 - x; by = bufferHeight - 1 - y;
      default:  bx = x;                   by = y;
    }
    switch (format) {
      case FramePixelFormat.bgra8888:
        final p = (by * bufferWidth + bx) * 4;
        return (bytes[p + 2] << 16) | (bytes[p + 1] << 8) | bytes[p];
      case FramePixelFormat.rgb888:
        final p = (by * bufferWidth + bx) * 3;
        return (bytes[p] << 16) | (bytes[p + 1] << 8) | bytes[p + 2];
      case FramePixelFormat.nv21:
        // BT.601, 16-bit fixed point.
        final yv = bytes[by * bufferWidth + bx];
        final uv = bufferWidth * bufferHeight + (by >> 1) * bufferWidth + (bx & ~1);
        final v = bytes[uv] - 128;
        final u = bytes[uv + 1] - 128;
        final r = yv + ((91881 * v + 32768) >> 16);
        final g = yv - ((22554 * u + 46802 * v + 32768) >> 16);
        final b = yv + ((116130 * u + 32768) >> 16);
        return (_clamp8(r) << 16) | (_clamp8(g) << 8) | _clamp8(b);
    }
  }

  /// Bilinear sample at a fractional upright position, written as three
  /// 0–255 values (R, G, B) to [out] starting at [offset].
  void bilinear(double x, double y, Float32List out, int offset) {
    x = math.min(math.max(x, 0), width - 1);
    y = math.min(math.max(y, 0), height - 1);
    final x0 = x.floor(), y0 = y.floor();
    final fx = x - x0, fy = y - y0;
    final p00 = rgbAt(x0, y0),     p10 = rgbAt(x0 + 1, y0);
    final p01 = rgbAt(x0, y0 + 1), p11 = rgbAt(x0 + 1, y0 + 1);
    final w00 = (1 - fx) * (1 - fy), w10 = fx * (1 - fy);
    final w01 = (1 - fx) * fy,       w11 = fx * fy;
    for (int c = 0, s = 16; c < 3; c++, s -= 8) {
      out[offset + c] = w00 * ((p00 >> s) & 0xFF) + w10 * ((p10 >> s) & 0xFF) +
          w01 * ((p01 >> s) & 0xFF) + w11 * ((p11 >> s) & 0xFF);
    }
  }

  static int _clamp8(int v) => v < 0 ? 0 : (v > 255 ? 255 : v);
}
