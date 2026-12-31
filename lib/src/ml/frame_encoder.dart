import 'dart:isolate' show Isolate;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:image/image.dart' as img;

import 'face_detector_service.dart' show RawFrameData;

/// Runs [encodeFrameToJpeg] on a background isolate.
///
/// Must stay a top-level function: a closure passed to [Isolate.run] from
/// inside an instance method can capture `this` through the method's shared
/// closure context, and sending the controller (camera, ML Kit, TFLite
/// handles) to another isolate throws — which silently aborted session
/// completion before onSuccess/onFailed could fire.
Future<Uint8List?> encodeFrameToJpegInBackground(RawFrameData frame, {int quality = 85}) {
  return Isolate.run(() => encodeFrameToJpeg(frame, quality: quality));
}

/// Converts a raw camera frame (NV21 on Android, BGRA8888 on iOS) into an
/// upright JPEG — used to expose a human-viewable capture (e.g.
/// [LivenessResult.bestFrontalImageBytes]) from the same raw bytes the
/// identity pipeline already processes internally, without a second camera
/// capture.
///
/// Returns `null` on decode/encode failure rather than throwing — this is a
/// best-effort convenience feature, never critical-path.
Uint8List? encodeFrameToJpeg(RawFrameData frame, {int quality = 85}) {
  try {
    final sampler = frame.sampler;
    final w = sampler.width, h = sampler.height;
    final image = img.Image(width: w, height: h);
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final rgb = sampler.rgbAt(x, y);
        image.setPixelRgb(x, y, rgb >> 16, (rgb >> 8) & 0xFF, rgb & 0xFF);
      }
    }
    return img.encodeJpg(image, quality: quality);
  } catch (e) {
    debugPrint('[encodeFrameToJpeg] $e');
    return null;
  }
}
