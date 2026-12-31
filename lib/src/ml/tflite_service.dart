import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:tflite_flutter/tflite_flutter.dart';

import 'frame_sampler.dart';

/// Result from TFLite model inference.
class TFLiteResult {
  const TFLiteResult({
    required this.isReal,
    required this.realScore,
    required this.spoofScore,
  });

  /// True when the model classifies this as a real/live face.
  final bool isReal;

  /// Confidence that input is a real face (0.0–1.0).
  final double realScore;

  /// Confidence that input is a spoofed face (0.0–1.0).
  final double spoofScore;

  @override
  String toString() =>
      'TFLiteResult(real: $isReal, realScore: ${realScore.toStringAsFixed(3)})';
}

// ══════════════════════════════════════════════════════════════════════════════
// Isolate message types — plain Dart data only (no native handles, no dart:ui)
// ══════════════════════════════════════════════════════════════════════════════

class _InitMsg {
  const _InitMsg(this.modelBytes, this.inputSize, this.replyPort, {
    this.realClassIndex = 0,
    this.cropScale = 1.4,
    this.useImageNetBgr = false,
  });
  final Uint8List modelBytes;
  final int inputSize;
  final SendPort replyPort;
  // Index in the output tensor that holds the "real" class score.
  // 1 = MiniFASNet (class 1 is real, the others are attacks).
  final int realClassIndex;
  // Scale factor for the square crop around the face centre.
  // 1.4 = default (20% padding each side). 2.7 = MiniFASNet required scale.
  final double cropScale;
  // When true: MiniFASNet input (BGR, 0–255, aspect-preserving crop).
  // When false: output RGB channels with [-1, 1] normalization (default).
  final bool useImageNetBgr;
}

class _RunMsg {
  const _RunMsg({
    required this.id,
    required this.imageData,
    required this.imageWidth,
    required this.imageHeight,
    required this.bboxLeft,
    required this.bboxTop,
    required this.bboxRight,
    required this.bboxBottom,
    required this.sensorOrientation,
    required this.isIOS,
  });
  final int id;
  final TransferableTypedData imageData; // zero-copy transfer
  final int imageWidth, imageHeight;
  final double bboxLeft, bboxTop, bboxRight, bboxBottom;
  final int sensorOrientation;
  final bool isIOS;
}

class _ResultMsg {
  const _ResultMsg(this.id, {this.realScore, this.spoofScore, this.error});
  final int id;
  final double? realScore;
  final double? spoofScore;
  final String? error;
}

// Error marker for requests still pending when the service is disposed.
const String _kDisposed = 'disposed';

class _DisposeMsg {
  const _DisposeMsg();
}

// ══════════════════════════════════════════════════════════════════════════════
// Background isolate worker — owns the Interpreter, never blocks main thread
// ══════════════════════════════════════════════════════════════════════════════

void _tfliteWorker(_InitMsg init) {
  final receivePort = ReceivePort();
  init.replyPort.send(receivePort.sendPort); // handshake step 1: give main our port

  Interpreter? interp;
  int outCount = 1;

  try {
    interp = Interpreter.fromBuffer(init.modelBytes);
    try {
      interp.getOutputTensor(1);
      outCount = 2;
    } catch (_) {}
    interp.resizeInputTensor(0, [1, init.inputSize, init.inputSize, 3]);
    interp.allocateTensors();
    init.replyPort.send(true); // handshake step 2: ready
  } catch (e) {
    init.replyPort.send('ERROR:$e');
    return;
  }

  receivePort.listen((msg) {
    if (msg is _DisposeMsg) {
      interp?.close();
      receivePort.close();
      return;
    }
    if (msg is! _RunMsg) return;
    try {
      final bytes = msg.imageData.materialize().asUint8List();
      final input = prepareAntiSpoofInput(
        FrameSampler(
          bytes: bytes,
          bufferWidth: msg.imageWidth, bufferHeight: msg.imageHeight,
          format: msg.isIOS ? FramePixelFormat.bgra8888 : FramePixelFormat.nv21,
          rotation: msg.isIOS ? 0 : msg.sensorOrientation,
        ),
        msg.bboxLeft, msg.bboxTop, msg.bboxRight, msg.bboxBottom,
        size: init.inputSize,
        cropScale: init.cropScale,
        miniFasNet: init.useImageNetBgr,
      );

      interp!.getInputTensor(0).data = input.buffer.asUint8List();
      interp.invoke();

      final out0 = interp.getOutputTensor(0).data.buffer.asFloat32List();
      _ResultMsg result;
      if (outCount >= 2) {
        final out1 = interp.getOutputTensor(1).data.buffer.asFloat32List();
        result = _dualScore(msg.id, out0, out1);
      } else {
        result = _singleScore(msg.id, out0, init.realClassIndex);
      }
      init.replyPort.send(result);
    } catch (e) {
      init.replyPort.send(_ResultMsg(msg.id, error: e.toString()));
    }
  });
}

// ── Preprocessing (top-level, isolate-safe — no dart:ui) ─────────────────────

/// Builds the model input from the upright face crop.
///
/// Default format: square crop, RGB, [-1, 1].
///
/// With [miniFasNet], the format the bundled MiniFASNet was trained on: the
/// face box enlarged by [cropScale] with its aspect ratio kept and shifted to
/// stay inside the frame, BGR, 0–255. The bundled file starts by computing
/// `(x + 1) / 2`, so pixels are sent as `2 * p - 1` to reach the network as
/// 0–255. Sent as [-1, 1] instead, every face, real or fake, scores the same.
@visibleForTesting
Float32List prepareAntiSpoofInput(
  FrameSampler frame,
  double left, double top, double right, double bottom, {
  required int size,
  required double cropScale,
  required bool miniFasNet,
}) {
  final w = frame.width, h = frame.height;
  final cx = (left + right) / 2, cy = (top + bottom) / 2;
  final boxW = math.max(right - left, 1.0), boxH = math.max(bottom - top, 1.0);
  final double x0, y0, cropW, cropH;
  if (miniFasNet) {
    final s = math.min(cropScale, math.min((w - 1) / boxW, (h - 1) / boxH));
    cropW = boxW * s;
    cropH = boxH * s;
    // max(0, …): rounding can make the free space slightly negative.
    x0 = (cx - cropW / 2).clamp(0.0, math.max(0.0, w - 1 - cropW));
    y0 = (cy - cropH / 2).clamp(0.0, math.max(0.0, h - 1 - cropH));
  } else {
    final half = math.max(boxW, boxH) * cropScale / 2;
    x0 = math.max(0.0, cx - half);
    y0 = math.max(0.0, cy - half);
    cropW = math.max(1.0, math.min(w.toDouble(), cx + half) - x0);
    cropH = math.max(1.0, math.min(h.toDouble(), cy + half) - y0);
  }

  final out = Float32List(size * size * 3);
  int i = 0;
  for (int y = 0; y < size; y++) {
    for (int x = 0; x < size; x++, i += 3) {
      frame.bilinear(x0 + (x + 0.5) * cropW / size - 0.5,
          y0 + (y + 0.5) * cropH / size - 0.5, out, i);
      if (miniFasNet) {
        final r = out[i];
        out[i]     = out[i + 2] * 2 - 1;
        out[i + 1] = out[i + 1] * 2 - 1;
        out[i + 2] = r * 2 - 1;
      } else {
        out[i]     = out[i]     / 127.5 - 1.0;
        out[i + 1] = out[i + 1] / 127.5 - 1.0;
        out[i + 2] = out[i + 2] / 127.5 - 1.0;
      }
    }
  }
  return out;
}

/// Class probabilities from a model output: used as is when they already are
/// probabilities, otherwise put through softmax.
@visibleForTesting
List<double> classProbabilities(List<double> out) {
  final sum = out.reduce((a, b) => a + b);
  if ((sum - 1.0).abs() < 1e-3 && out.every((v) => v >= 0.0)) return out;
  final maxV = out.reduce(math.max);
  final e = out.map((v) => math.exp(v - maxV)).toList();
  final total = e.reduce((a, b) => a + b);
  return e.map((v) => v / total).toList();
}

_ResultMsg _singleScore(int id, Float32List out, int realIdx) {
  if (realIdx >= out.length || out.length < 2) {
    return _ResultMsg(id, error: 'unexpected output size ${out.length}');
  }
  // Every other class counts as an attack (MiniFASNet has two of them).
  final real = classProbabilities(out)[realIdx];
  return _ResultMsg(id, realScore: real, spoofScore: 1.0 - real);
}

_ResultMsg _dualScore(int id, Float32List clss, Float32List leaf) {
  final p = classProbabilities(clss);
  double spoofFraction = 0.0;
  for (int i = 0; i < clss.length; i++) {
    spoofFraction += p[i] * leaf[i];
  }
  spoofFraction = spoofFraction.clamp(0.0, 1.0);
  // leaf[i]=1 means spoof vote, so spoofFraction = spoof score
  return _ResultMsg(id, realScore: 1.0 - spoofFraction, spoofScore: spoofFraction);
}

// ══════════════════════════════════════════════════════════════════════════════
// Public service
// ══════════════════════════════════════════════════════════════════════════════

/// Loads and runs a TensorFlow Lite anti-spoof model in a background isolate.
///
/// All inference and preprocessing happens off the main thread — the camera
/// preview and blink/head-movement detection are never blocked.
class TFLiteService {
  TFLiteService({
    required this.modelPath,
    required this.inputSize,
    this.realClassIndex = 0,
    this.cropScale = 1.4,
    this.useImageNetBgr = false,
  });

  final String modelPath;
  final int inputSize;
  /// Index in the single-tensor output that holds the "real" class score.
  /// 0 = bundled FaceAntiSpoofing model (out[0]=real).
  /// 1 = MiniFASNet format (out[1]=real, every other class is an attack).
  final int realClassIndex;
  /// Scale factor for the square crop around the face centre.
  /// 1.4 = default. 2.7 = MiniFASNet required scale for screen-artifact detection.
  final double cropScale;
  /// When true: the bundled MiniFASNet's input format — BGR, 0–255, and a crop
  /// that keeps the face box's aspect ratio. The name is historical.
  /// When false: RGB channels + [-1, 1] normalization (default).
  final bool useImageNetBgr;

  bool         _isLoaded   = false;
  Isolate?     _isolate;
  SendPort?    _workerPort;
  ReceivePort? _mainPort;
  int          _nextId     = 0;
  final Map<int, Completer<_ResultMsg>> _pending = {};

  /// Load the model and spin up the background worker isolate.
  /// Accepts a Flutter asset key or an absolute filesystem path.
  Future<bool> load() async {
    if (_isLoaded) return true;
    try {
      // Load model bytes on main isolate (asset bundle / filesystem)
      final Uint8List modelBytes;
      if (modelPath.startsWith('/')) {
        modelBytes = await File(modelPath).readAsBytes();
      } else {
        final bd = await rootBundle.load(modelPath);
        modelBytes = bd.buffer.asUint8List();
      }

      _mainPort = ReceivePort();
      bool handshakeDone = false;
      final readyCompleter = Completer<bool>();

      // Single listener handles both the handshake and ongoing inference results
      _mainPort!.listen((msg) {
        if (!handshakeDone) {
          if (msg is SendPort) {
            _workerPort = msg;
          } else if (msg == true) {
            handshakeDone = true;
            if (!readyCompleter.isCompleted) readyCompleter.complete(true);
          } else if (msg is String && msg.startsWith('ERROR:')) {
            debugPrint('[TFLiteService] Worker init error: $msg');
            if (!readyCompleter.isCompleted) readyCompleter.complete(false);
          }
        } else {
          if (msg is _ResultMsg) {
            _pending.remove(msg.id)?.complete(msg);
          }
        }
      });

      _isolate = await Isolate.spawn(
        _tfliteWorker,
        _InitMsg(modelBytes, inputSize, _mainPort!.sendPort,
            realClassIndex: realClassIndex,
            cropScale: cropScale,
            useImageNetBgr: useImageNetBgr),
      );

      final ready = await readyCompleter.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () => false,
      );

      if (!ready) {
        debugPrint('[TFLiteService] Worker failed to become ready');
        _disposeWorker();
        return false;
      }

      _isLoaded = true;
      debugPrint('[TFLiteService] Worker isolate ready — $modelPath');
      return true;
    } catch (e) {
      debugPrint('[TFLiteService] Failed to load: $e');
      _disposeWorker();
      return false;
    }
  }

  /// Run inference on a camera frame. Returns null when not loaded or on error.
  ///
  /// Execution is fully off the main thread — calling this never blocks
  /// the camera preview or face-detection pipeline.
  Future<TFLiteResult?> run({
    required Uint8List imageBytes,
    required int imageWidth,
    required int imageHeight,
    required Rect faceBoundingBox,
    required int sensorOrientation,
  }) async {
    if (!_isLoaded || _workerPort == null) {
      debugPrint('[TFLiteService] run() skipped — not loaded');
      return null;
    }
    try {
      final id = _nextId++;
      final completer = Completer<_ResultMsg>();
      _pending[id] = completer;

      _workerPort!.send(_RunMsg(
        id:                id,
        imageData:         TransferableTypedData.fromList([imageBytes]),
        imageWidth:        imageWidth,
        imageHeight:       imageHeight,
        bboxLeft:          faceBoundingBox.left,
        bboxTop:           faceBoundingBox.top,
        bboxRight:         faceBoundingBox.right,
        bboxBottom:        faceBoundingBox.bottom,
        sensorOrientation: sensorOrientation,
        isIOS:             Platform.isIOS,
      ));

      final result = await completer.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          _pending.remove(id);
          return _ResultMsg(id, error: 'timeout');
        },
      );

      if (result.error == _kDisposed) return null;
      if (result.error != null) {
        debugPrint('[TFLiteService] Inference error: ${result.error}');
        return null;
      }
      if (result.realScore == null) return null;

      final r = result.realScore!;
      debugPrint('[TFLiteService] Inference OK — realScore: ${r.toStringAsFixed(3)}');
      return TFLiteResult(
        isReal:     r > 0.5,
        realScore:  r,
        spoofScore: result.spoofScore ?? (1.0 - r),
      );
    } catch (e, st) {
      debugPrint('[TFLiteService] run() error: $e\n$st');
      return null;
    }
  }

  void dispose() => _disposeWorker();

  void _disposeWorker() {
    _workerPort?.send(const _DisposeMsg()); // graceful shutdown
    _isolate?.kill(priority: Isolate.immediate);
    _mainPort?.close();
    _isolate    = null;
    _workerPort = null;
    _mainPort   = null;
    _isLoaded   = false;
    for (final e in _pending.entries) {
      if (!e.value.isCompleted) e.value.complete(_ResultMsg(e.key, error: _kDisposed));
    }
    _pending.clear();
  }
}
