import 'dart:ui' show Rect, Size;

import 'package:flutter/material.dart';
import 'package:flutter_face_liveness/flutter_face_liveness.dart';
import 'package:flutter_face_liveness/src/liveness/blink_detector.dart';
import 'package:flutter_face_liveness/src/liveness/liveness_engine.dart';
import 'package:flutter_face_liveness/src/ui/liveness_instructions_widget.dart';
import 'package:flutter_test/flutter_test.dart';

FaceData _face({double eyes = 0.95, double yaw = 0, double pitch = 0}) => FaceData(
      boundingBox: const Rect.fromLTWH(210, 440, 300, 400),
      headEulerAngleX: pitch,
      headEulerAngleY: yaw,
      headEulerAngleZ: 0,
      leftEyeOpenProbability: eyes,
      rightEyeOpenProbability: eyes,
      smilingProbability: 0,
      trackingId: 1,
      imageSize: const Size(720, 1280),
    );

/// A live face: pose and eyes never quite the same.
FaceData _live(int i, {double? eyes}) => _face(
      eyes: eyes ?? 0.92 + 0.01 * (i % 5), yaw: (i % 3) * 1.5, pitch: (i % 4) * 1.0);

void main() {
  group('BlinkDetector', () {
    bool run(List<double> eyes) {
      final d = BlinkDetector();
      bool fired = false;
      for (int i = 0; i < eyes.length; i++) {
        fired |= d.process(_face(eyes: eyes[i]), nowMs: 100000 + i * 50);
      }
      return fired;
    }

    test('ignores a value wobbling around the threshold', () {
      expect(run([0.72, 0.71, 0.67, 0.72, 0.66, 0.71]), isFalse);
    });
    test('detects a real blink', () {
      expect(run([0.95, 0.96, 0.94, 0.30, 0.05, 0.90]), isTrue);
    });
  });

  group('AntiSpoofEngine', () {
    test('rejects completely static input', () {
      final e = AntiSpoofEngine(threshold: 0);
      late AntiSpoofResult r;
      for (int i = 0; i < 12; i++) {
        r = e.validate(_face());
      }
      expect(r.isReal, isFalse);
    });

    test('applies the configured threshold', () {
      AntiSpoofResult last(double threshold) {
        final e = AntiSpoofEngine(threshold: threshold);
        late AntiSpoofResult r;
        for (int i = 0; i < 12; i++) {
          r = e.validate(_live(i));
        }
        return r;
      }
      expect(last(0.50).isReal, isTrue);
      expect(last(0.99).isReal, isFalse);
    });
  });

  group('passive mode', () {
    LivenessResult? result;
    LivenessEngine engine({bool model = false}) {
      result = null;
      return LivenessEngine(
        requiredActions: const [],
        config: LivenessConfig(enableTFLite: model),
        onAllActionsCompleted: (r) => result = r,
      );
    }

    test('waits for a blink when no anti-spoof model is enabled', () {
      final e = engine();
      for (int i = 0; i < 40; i++) {
        e.processFrame([_live(i)]);
      }
      expect(result, isNull);
      e.processFrame([_live(1, eyes: 0.05)]);
      expect(result?.isSuccess, isTrue);
    });

    test('needs 10 good frames in a row', () {
      final e = engine(model: true);
      for (int i = 0; i < 40; i++) {
        e.processFrame(i % 8 == 7 ? const [] : [_live(i)]);
      }
      expect(result, isNull);
      for (int i = 0; i < 10; i++) {
        e.processFrame([_live(i)]);
      }
      expect(result?.isSuccess, isTrue);
    });
  });

  testWidgets('shows the step being worked on', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: LivenessInstructionsWidget(
          status: DetectionStatus.actionInProgress,
          currentAction: LivenessAction.blink,
          isDark: true, progress: 0.5, totalActions: 2, completedCount: 1,
        ),
      ),
    ));
    expect(find.text('Step 2 of 2'), findsOneWidget);
  });
}
