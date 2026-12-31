# flutter_face_liveness

[![pub version](https://img.shields.io/badge/pub-3.8.0-blue)](https://pub.dev/packages/flutter_face_liveness)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-Android%20%7C%20iOS-green.svg)]()
[![Buy Me A Coffee](https://img.shields.io/badge/Buy%20Me%20A%20Coffee-☕-yellow)](https://buymeacoffee.com/sanjaysharmajw)

![flutter_face_liveness banner](https://raw.githubusercontent.com/sanjaysharmajw/flutter_face_liveness/main/screenshots/banner.png)

Production-ready AI-powered Flutter SDK for **real-time face liveness detection, replay attack prevention, and persistent face identity** — powered by Google ML Kit, TensorFlow Lite, and optional YOLOv8n-face / SCRFD-2.5G-KPS detector backends. All processing runs **entirely on-device** with zero server calls (except one-time model downloads).

> ### 🆕 New in v3.7.0 — Passive Face ID (no challenge actions)
> `actions: const []` now works — a Face ID session completes as soon as a stable, quality-passed, anti-spoof-passed frontal face is held for a short moment, no blink/turn/look/smile/mouth challenge required. Still gated by every existing check (brightness, blur, geometry, the anti-spoof heuristic) — just no active gesture. Example app gets two new presets: **"Register Face — No Actions"** / **"Verify Face — No Actions"**. Also widens a few defaults to reduce occasional missed detections: `yoloConfidenceThreshold`/`scrfdConfidenceThreshold` `0.5→0.4`, `brightnessMin`/`brightnessMax` `0.12/0.92→0.08/0.95`, `sessionTimeoutMs` `60000→90000`.
>
> **v3.6.0** added `FaceDetectorBackend.scrfd` (InsightFace SCRFD-2.5G-KPS) as a third identity-pipeline detector option, a live on-screen badge confirming a secondary backend is actually detecting, and fixed several bugs (see [Changelog](#changelog)). **v3.5.0** fixed blink/turn/smile detection becoming slow or unresponsive with `faceDetectorBackend: yolov8`. **v3.4.0** added `LivenessConfig.faceDetectorPerformanceMode` and `enableBestFrontalCapture`. **v3.3.0** added `FaceDetectorBackend.yolov8` and [`FaceCaptureService`](#face-capture--photo-enrollment--verification).
>
> → [Face Detector Backends (ML Kit / YOLOv8 / SCRFD)](#face-detector-backends-ml-kit--yolov8--scrfd) · [Liveness Actions](#liveness-actions)

---

## Table of Contents

- [Features](#features)
- [Replay Attack Detection](#replay-attack-detection)
- [Use Cases](#use-cases)
- [Getting Started](#getting-started)
- [Quick Start](#quick-start)
- [Face Identity (Face ID)](#face-identity-face-id)
- [Face Detector Backends (ML Kit / YOLOv8 / SCRFD)](#face-detector-backends-ml-kit--yolov8--scrfd)
- [Face Capture — Photo Enrollment & Verification](#face-capture--photo-enrollment--verification)
- [Best-Frontal Capture](#best-frontal-capture)
- [LivenessConfig Reference](#livenessconfig-reference)
- [Liveness Actions](#liveness-actions)
- [LivenessResult Fields](#livenessresult-fields)
- [LivenessController API](#livenesscontroller-api)
- [TFLite Integration](#tflite-integration-optional)
- [Architecture](#architecture)
- [Performance](#performance)
- [Lighting & Brightness](#lighting--brightness)
- [Security](#security)
- [Example App](#example-app)
- [Changelog](#changelog)

---

## Features

| Category | Feature |
|----------|---------|
| **Liveness** | 7 challenge actions — blink, turn left/right, look up/down, smile, open mouth |
| **Face Landmarks** | 10 ML Kit landmark positions per frame (`leftEyePosition`, `rightEyePosition`, `noseBasePosition`, cheeks, mouth corners, ears) |
| **Face ID** | Same face → always same ID, across sessions and restarts. Powered by FaceNet TFLite (auto-downloaded, ~23 MB) |
| **Face Detector Backends** | `FaceDetectorBackend.mlkit` *(default)*, `.yolov8`, or `.scrfd` — select which model supplies the face box/keypoints feeding the identity pipeline. Liveness actions always use ML Kit either way |
| **Photo-Based Enrollment** | `FaceCaptureService` — enroll/verify from a single captured photo (no liveness challenge) using the same gallery and models as the live session flow |
| **Best-Frontal Capture** | `enableBestFrontalCapture: true` — auto-captures the most-frontal frame of the session as an upright JPEG (`LivenessResult.bestFrontalImageBytes`), e.g. for a KYC review screen |
| **New/Returning** | `isFaceIdNew` flag — first-time or returning face |
| **Anti-Spoof** | 9-signal composite engine — eye variance, geometry, pose, micro-motion, quality, tracking, brightness variance, motion jitter |
| **8-Signal Replay Detection** | Five new pure-Dart signals (S5–S8) run alongside MiniFASNet. The anti-spoof model, screen, motion and geometry signals can each reject the session alone; the noisier signals are averaged |
| **Screen Detection** | Specular highlight density + skin chromatic warmth (iOS) + temporal backlight stability |
| **Optical Flow** | 32×32 face thumbnail block-MAD: stasis detection + spatial variance for static/rigid replay |
| **Face Geometry** | Eye symmetry · eye-ratio consistency · landmark velocity naturalness |
| **TFLite Model** | MiniFASNet-V2 (1.7 MB) — auto-downloads, checked by SHA-256, runs once per frame in a background isolate for both `enableTFLite` and `enableVideoReplayDetection` |
| **Frame Quality** | BT.601 platform-correct brightness (NV21 + BGRA8888), blur, overexposure — 6-frame debounce |
| **Face Mesh** | MediaPipe Face Mesh (468 3-D landmarks) via `enableFaceMesh: true` — depth score exposed via `liveMeshDepthScore`. Android only |
| **Replay Guard** | FNV-1a frame hashing detects looped / static-image attacks |
| **Session Security** | Cryptographically unique session IDs via `Random.secure()` |
| **Action Randomisation** | Fisher-Yates shuffle prevents predictable replay attacks |
| **Isolate ML** | YUV→NV21 conversion, quality analysis, TFLite inference — all in background isolates |
| **Theming** | Dark / light / system mode via `LivenessConfig.themeMode` |
| **Debug Overlay** | 8 real-time signal scores + Euler angles + eye/smile probabilities |

---

## Replay Attack Detection

> **v3.1.0** introduces a full 8-signal on-device replay detection pipeline. All signals run locally — no server, no network calls during verification.

### How it works

Every frame is analysed by up to 8 independent signals. At session end S1, S2, S3 and S5 are **averaged**, because each of them alone is sometimes low for a real person. The final score is the **minimum** of that average, S4, S6, S7 and S8, so any one of those four can reject the session.

| # | Signal | Type | What it catches |
|---|--------|------|----------------|
| S1 | Spatial Laplacian variance | Pixel analysis | H.264 compression smooths skin micro-texture (pores, wrinkles) |
| S2 | Temporal brightness variance | History | Screen backlight is perfectly stable; real rooms fluctuate |
| S3 | Motion heterogeneity CV² | 9-region AEC-invariant | Uniform AEC gain = screen; non-uniform regional motion = real face |
| S4 | MiniFASNet-V2 TFLite | Deep learning | Learned anti-spoof features across face texture + geometry; median of the recent frames |
| S5 | ReplayAnalyzer | Multi-signal | Perceptual fingerprint (loop detection) + angular micro-jitter (stabilised video) + motion direction entropy + blink consistency |
| S6 | ScreenArtifactDetector | Pixel analysis | Specular highlights (screen glare) + skin chromatic warmth (LCD blue boost) + backlight stability |
| S7 | OpticalFlowAnalyzer | Frame differencing | Stasis (static photo) + rigid-body motion (replay on tripod) |
| S8 | FaceGeometryAnalyzer | Landmark-based | No micro-tremor (landmark velocity) + eye asymmetry + implausible eye distance |

### Enable it

```dart
FlutterFaceLiveness(
  actions: [LivenessAction.blink, LivenessAction.turnLeft],
  config: LivenessConfig(
    enableVideoReplayDetection: true,   // activates all 8 signals
    videoReplayThreshold: 0.50,         // score below this = rejected
  ),
  onSuccess:  (result) => print('Live: ${result.videoReplayScore}'),
  onFailed:   (reason) => print('Rejected: $reason'),
)
```

### Debug overlay (8 signals)

Enable `showDebugOverlay: true` to see all signals live during development:

```
VR-B:  45.2% ⚠       ← S2 temporal brightness variance
LAP:   312   ok       ← S1 Laplacian texture variance
HET:   0.0312 ok      ← S3 motion heterogeneity CV²
TF:    78.4% real     ← S4 MiniFASNet TFLite
RA:    82.1% ok       ← S5 ReplayAnalyzer
SCR:   91.3% ok       ← S6 ScreenArtifactDetector
FLOW:  67.8% ok       ← S7 OpticalFlowAnalyzer
GEO:   73.5% ok       ← S8 FaceGeometryAnalyzer
```

### Tuning for your target devices

Replay detection performance depends on camera sensor quality. For best results:

- **Good lighting** — low-light scenes reduce texture variance (S1) and may lower the score on genuine faces. Move to a well-lit area or lower `videoReplayThreshold` slightly.
- **Low-end devices** — older camera sensors produce noisier frames. If you see occasional false rejections, adjust `videoReplayThreshold` from `0.50` down to `0.40`–`0.45`.
- **High-security apps** — raise `videoReplayThreshold` to `0.60`+ after testing with your own users, and add a server-side check.
- **Test with real people, photos and videos on your devices** before relying on any threshold. No on-device check stops every attack.

```dart
// Standard (balanced)
config: LivenessConfig(
  enableVideoReplayDetection: true,
  videoReplayThreshold: 0.50,
)

// More lenient — older / low-end devices
config: LivenessConfig(
  enableVideoReplayDetection: true,
  videoReplayThreshold: 0.42,
)

// High-security
config: LivenessConfig(
  enableVideoReplayDetection: true,
  videoReplayThreshold: 0.60,
  enableTFLite: true,
)
```

---

## Use Cases

### KYC (Know Your Customer)

```dart
FlutterFaceLiveness(
  actions: [LivenessAction.blink, LivenessAction.turnLeft, LivenessAction.turnRight],
  config: LivenessConfig(
    enableAntiSpoof: true,
    enableFaceId: true,
    enableVideoReplayDetection: true,
    randomizeActions: true,
  ),
  onSuccess: (result) {
    final faceId    = result.faceId;        // "FID-3A9F2B1C4E8D…"
    final isNew     = result.isFaceIdNew;   // true = first time, false = returning
    final sessionId = result.sessionId;     // "LV-018F3A2B9C4E-D7E31F08"
    final score     = result.confidenceScore;
  },
  onFailed: (reason) => showError(reason),
)
```

### Banking / Fintech

```dart
FlutterFaceLiveness(
  actions: [LivenessAction.blink, LivenessAction.turnLeft, LivenessAction.smile],
  config: LivenessConfig(
    enableFaceId: true,
    faceIdSimilarityThreshold: 0.72,
    enableAntiSpoof: true,
    enableVideoReplayDetection: true,
    sessionTimeoutMs: 30000,
  ),
  onSuccess: (result) {
    if (result.isFaceIdNew == false && result.faceId == storedFaceId) {
      authoriseTransaction();
    } else {
      flagForReview();
    }
  },
  onFailed: (reason) => showError(reason),
)
```

### Attendance / Access Control

```dart
FlutterFaceLiveness(
  actions: [LivenessAction.blink],
  config: LivenessConfig(
    enableFaceId: true,
    faceIdMode: FaceIdMode.auto,
    enableAntiSpoof: true,
    enableVideoReplayDetection: true,
  ),
  onSuccess: (result) {
    if (result.isFaceIdNew == true) {
      db.enrolEmployee(result.faceId!);
    } else {
      db.markAttendance(result.faceId!, DateTime.now());
    }
  },
  onFailed: (reason) => showError(reason),
)
```

---

## Getting Started

### 1. Add the dependency

```yaml
dependencies:
  flutter_face_liveness: ^3.8.0
```

### 2. Platform permissions

**Android** — `android/app/src/main/AndroidManifest.xml`

```xml
<uses-permission android:name="android.permission.CAMERA" />
<!-- Required only when enableFaceId: true or enableVideoReplayDetection: true -->
<uses-permission android:name="android.permission.INTERNET" />
```

**iOS** — `ios/Runner/Info.plist`

```xml
<key>NSCameraUsageDescription</key>
<string>Camera is required for face liveness verification.</string>
```

### 3. Minimum SDK versions

| Platform | Minimum | Notes |
|----------|---------|-------|
| Android  | API 26 (Android 8.0) | Required by TFLite Flutter 0.12+ |
| iOS      | iOS 15.0 | iOS 15.5 if you stay on `google_mlkit_face_detection` 0.15.x (CocoaPods) |
| Dart     | 3.12.0 | |
| Flutter  | 3.44.0 | Required by the ML Kit plugins |

**Android** — `android/app/build.gradle`:

```groovy
defaultConfig {
    minSdk 26
}
```

### 4. Fix tflite_flutter for Dart 3.4+

```yaml
# pubspec.yaml
dependency_overrides:
  tflite_flutter:
    git:
      url: https://github.com/tensorflow/flutter-tflite.git
      ref: main
```

### 5. Android Gradle Plugin 9: align the JVM targets

With AGP 9 the build can stop in `tflite_flutter` with this error:

```
Execution failed for task ':tflite_flutter:compileDebugKotlin'.
> Inconsistent JVM Target Compatibility Between Java and Kotlin Tasks
```

`tflite_flutter` sets a Java target but no Kotlin target. Until it does, add this to the end of your app's **root** Gradle file.

`android/build.gradle.kts`:

```kotlin
subprojects {
    tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
        val javaTask = project.tasks.withType<JavaCompile>()
            .findByName(name.replace("Kotlin", "JavaWithJavac"))
        if (javaTask != null) {
            compilerOptions.jvmTarget.set(
                org.jetbrains.kotlin.gradle.dsl.JvmTarget.fromTarget(javaTask.targetCompatibility))
        }
    }
}
```

`android/build.gradle`:

```groovy
subprojects {
    tasks.withType(org.jetbrains.kotlin.gradle.tasks.KotlinCompile).configureEach {
        def javaTask = project.tasks.withType(JavaCompile)
            .findByName(name.replace("Kotlin", "JavaWithJavac"))
        if (javaTask != null) {
            compilerOptions.jvmTarget.set(
                org.jetbrains.kotlin.gradle.dsl.JvmTarget.fromTarget(javaTask.targetCompatibility))
        }
    }
}
```

You no longer need to override `compileSdk` for this plugin.

### 6. iOS Swift Package Manager (optional)

If your app has `flutter config --enable-swift-package-manager` enabled, this plugin's `Package.swift` product name follows Flutter's required hyphenated naming convention (`flutter-face-liveness`) — no extra setup needed, just make sure you're on `v3.4.0`+ (earlier versions used an underscored product name that fails SPM resolution with `product 'flutter-face-liveness' ... not found`).

---

## Quick Start

```dart
import 'package:flutter_face_liveness/flutter_face_liveness.dart';

FlutterFaceLiveness(
  actions: [
    LivenessAction.blink,
    LivenessAction.turnLeft,
    LivenessAction.turnRight,
  ],
  config: LivenessConfig(
    randomizeActions: true,
    enableAntiSpoof: true,
    enableVideoReplayDetection: true,  // full 8-signal protection
  ),
  onSuccess: (LivenessResult result) {
    print('Session   : ${result.sessionId}');
    print('Confidence: ${(result.confidenceScore * 100).toStringAsFixed(1)}%');
    print('Replay    : ${result.videoReplayDetected ? "BLOCKED" : "PASSED"}');
  },
  onFailed: (String reason) => print('Failed: $reason'),
)
```

---

## Face Identity (Face ID)

> **Key guarantee:** A Face ID (`FID-XXXX`) is permanently tied to one physical person's face — across sessions, restarts, days, and lighting changes. Embeddings stay **on the device**, obfuscated with a per-installation XOR key. That key is stored next to the data, so this does not protect against someone who can read the app's private storage.
>
> **Upgrading to 3.8.0:** faces saved by earlier versions are deleted and people must register again. See the [changelog](CHANGELOG.md).
>
> ```
> Day 1  →  FID-3A9F2B1C4E8D7F62   isFaceIdNew: true
> Day 7  →  FID-3A9F2B1C4E8D7F62   isFaceIdNew: false  ← same ID
> Day 30 →  FID-3A9F2B1C4E8D7F62   isFaceIdNew: false  ← same ID
> Different person → FID-A817C3F0B24E9D51  isFaceIdNew: true
> ```

### Operation modes (`FaceIdMode`)

| Mode | Behaviour | Use case |
|------|-----------|----------|
| `FaceIdMode.auto` *(default)* | Match existing face → return its ID. Unknown face → register and return new ID | Combined login + registration flows |
| `FaceIdMode.registrationOnly` | Register only. Rejects if face already exists (`faceAlreadyRegistered: true`) | One-time enrolment — guarantees one ID per person |
| `FaceIdMode.verificationOnly` | Match only. Unknown faces fail with `"Face not recognized"` — never registers | Pure login flows where enrolment is separate |

### Enable it

```dart
// Auto — match or register (default)
FlutterFaceLiveness(
  actions: [LivenessAction.blink, LivenessAction.turnLeft],
  config: LivenessConfig(
    enableFaceId: true,
    faceIdMode: FaceIdMode.auto,
  ),
  onSuccess: (result) {
    print(result.isFaceIdNew! ? 'Registered: ${result.faceId}' : 'Welcome back: ${result.faceId}');
    print('Match score: ${result.faceMatchScore}');
  },
  onFailed: (reason) => print('Failed: $reason'),
)

// Registration only — duplicate prevention
FlutterFaceLiveness(
  actions: [LivenessAction.blink, LivenessAction.turnLeft],
  config: LivenessConfig(
    enableFaceId: true,
    faceIdMode: FaceIdMode.registrationOnly,
  ),
  onSuccess: (result) => print('Enrolled: ${result.faceId}'),
  onFailed: (reason) => print(reason), // "Face already registered"
)

// Verification only — login flow
FlutterFaceLiveness(
  actions: [LivenessAction.blink, LivenessAction.turnLeft],
  config: LivenessConfig(
    enableFaceId: true,
    faceIdMode: FaceIdMode.verificationOnly,
  ),
  onSuccess: (result) => print('Login OK: ${result.faceId}'),
  onFailed: (reason) => print(reason), // "Face not recognized — please register first"
)
```

### Managing stored faces

```dart
await controller.clearFaceIdentities();  // delete all on logout

final service = FaceIdentityService();
await service.initialize();
List<String> ids = service.registeredFaceIds;  // all enrolled face IDs
int total = service.totalEmbeddingCount;        // total embeddings stored
await service.removeFace('FID-3A9F2B…');
await service.clearAllFaces();
service.dispose();
```

### Cosine similarity thresholds

| Threshold | Behaviour |
|-----------|-----------|
| `0.60` | Lenient |
| `0.70` | **Default** — gallery-based best-of-5 matching |
| `0.80` | Stricter — more registered people will need a second try |

> **`registrationDuplicateThreshold`** (default `0.60`) — used only in `registrationOnly` mode. Intentionally lower than `faceIdSimilarityThreshold` so borderline cases are rejected rather than double-registered.

> In `registrationOnly` and `verificationOnly` the session **fails** when the face could not be checked (model unavailable, no usable frame). Only `auto` succeeds with a null `faceId` in that case.

> **`minEmbeddingQuality`** (default `0.50`) — embeddings below this quality score (L2 norm + variance check) are discarded before averaging. Prevents degenerate low-light or motion-blur crops from polluting the gallery.

---

## Face Detector Backends (ML Kit / YOLOv8 / SCRFD)

> **Scope:** this setting only affects which detector supplies the face box + eye keypoints fed into the **identity/embedding pipeline** (`enableFaceId: true`). Liveness actions (blink, smile, head turns) always run on ML Kit, regardless of this setting — only ML Kit exposes the eye-open/smiling classification they need. Embedding and matching (FaceNet + gallery search) are identical either way; the backend choice never affects `FaceIdMode` behaviour or thresholds.
>
> **⚠️ Keep the backend consistent for a given person.** Each detector computes eye-alignment keypoints slightly differently, so the resulting embedding shifts a bit depending on which backend produced it — registering with one backend and verifying with a different one can push the cosine similarity below `faceIdSimilarityThreshold` and report `notFound`/"Face not matched" even for the correct person, despite embedding/matching logic itself being identical. Pick one backend for your app (or per-deployment) and keep it fixed for the lifetime of a person's registration — don't let end users toggle it. The example app's 3-way selector is a **developer comparison tool**; if you test Register/Verify Face across multiple backends, re-register between switches.

```dart
enum FaceDetectorBackend { mlkit, yolov8, scrfd }
```

| Backend | Behaviour | Extra setup |
|---------|-----------|-------------|
| `FaceDetectorBackend.mlkit` *(default)* | Reuses ML Kit's own landmarks — zero extra cost, since ML Kit already runs every frame for liveness | None |
| `FaceDetectorBackend.yolov8` | Runs a second model (YOLOv8n-face, TFLite) on identity-eligible frames only (roughly the first 7–15 frames of a session, not continuously) — may improve box/keypoint accuracy on some angles/conditions | See below |
| `FaceDetectorBackend.scrfd` | Runs a second model (SCRFD-2.5G-KPS, InsightFace, TFLite) on identity-eligible frames only — an anchor-based detector, generally more accurate than YOLOv8n-face at small/angled faces, at a similar extra cost | See below |

### Execution model — how the backends actually run

Selecting `yolov8` or `scrfd` does not replace ML Kit — it **adds** a second model that runs *alongside* it:

| | `mlkit` | `yolov8` / `scrfd` |
|---|---|---|
| ML Kit | Runs every frame, `await`ed inline — drives liveness actions (blink/smile/turns) | Same — always runs, unconditionally |
| YOLOv8n-face / SCRFD-2.5G-KPS | Not loaded, never runs | Runs **fire-and-forget** on its own background isolate for identity-eligible frames |

The secondary-detector call is never `await`ed inline in the camera-frame path — it's dispatched with `unawaited()` (guarded so only one run is in flight at a time) and its result is merged back in later via a callback, whenever the background isolate finishes. This means:

- Camera-frame delivery and liveness-action detection are **never** throttled by the secondary detector's inference time, however long it takes.
- ML Kit's own frame-by-frame timing is identical no matter which backend is selected.
- The trade-off is that the "best" frame picked for the identity embedding may occasionally lack the secondary detector's keypoints if it's still mid-inference on an earlier frame when a later, more-frontal frame arrives — a bbox-only fallback is used in that case, which has no effect on liveness itself.

> **Try it**: the example app has a 3-way **backend selector** (ML Kit / YOLOv8 / SCRFD) on the home screen — applied to every Face ID preset — so you can compare all three live without editing code. It only affects Register/Verify Face presets (the ones with `enableFaceId: true`) — Standard/Extended/TFLite presets never use it. When a secondary backend is active, `FlutterFaceLiveness` shows a small badge on the camera screen confirming it's actually detecting (e.g. "SCRFD-2.5G-KPS · face detected (4x)") — its result never reaches the face-tracking oval, which always reflects ML Kit.

### Enable it

```dart
FlutterFaceLiveness(
  actions: [LivenessAction.blink, LivenessAction.turnLeft],
  config: LivenessConfig(
    enableFaceId: true,
    faceDetectorBackend: FaceDetectorBackend.scrfd, // or .yolov8
    scrfdConfidenceThreshold: 0.4,   // min detection confidence
    scrfdIouThreshold: 0.45,         // NMS overlap threshold
  ),
  onSuccess: (result) => print('Face ID: ${result.faceId}'),
  onFailed:  (reason) => print('Failed: $reason'),
)
```

### Setup — works out of the box

`YoloModelDownloader.bundledModelUrl` / `ScrfdModelDownloader.bundledModelUrl` already point to models hosted on this package's own GitHub Release (`v3.2.0-models`). **No setup is required** — just set `faceDetectorBackend` and the model downloads automatically on first use, exactly like the FaceNet/anti-spoof models.

If the model fails to download or load (no internet, blocked host, etc.), the secondary backend is silently disabled for that session and identity **falls back to ML Kit's own landmarks** — a failed download never blocks camera or liveness from starting.

### Using your own custom model (optional)

**YOLOv8n-face** — only needed if you want to swap in a different/fine-tuned model instead of the bundled one:

1. Get or train a face-trained YOLOv8n model — e.g. [`akanametov/yolo-face`](https://github.com/akanametov/yolo-face/releases) (`yolov8n-face.pt`).
2. Export to TFLite:
   ```sh
   pip install ultralytics
   yolo export model=yolov8n-face.pt format=tflite imgsz=640
   ```
   (If your local Python/PyTorch/TensorFlow versions are incompatible with this export chain, run the same two lines in a free [Google Colab](https://colab.research.google.com) notebook instead — upload the `.pt`, run the export, download the resulting `.tflite`.)
3. Host the resulting `.tflite` file somewhere reachable by HTTPS and point `LivenessConfig.yoloModelUrl` at it:
   ```dart
   config: LivenessConfig(
     enableFaceId: true,
     faceDetectorBackend: FaceDetectorBackend.yolov8,
     yoloModelUrl: 'https://your-host.com/your-custom-yolov8-face.tflite',
   )
   ```

**SCRFD-2.5G-KPS** — only needed if you want a different SCRFD variant (e.g. `scrfd_10g_bnkps` for higher accuracy at more compute cost):

1. Get a SCRFD ONNX export with the 5-point keypoint head (`*_bnkps.onnx`) — e.g. from InsightFace's own releases or a verified community mirror. Verify the source before using it (ONNX is a plain computation graph, safe to inspect via `onnx.load()`; never load an unverified `.pth`/pickle checkpoint).
2. Convert to TFLite with `onnx2tf` (run in [Google Colab](https://colab.research.google.com) if your local Python/TensorFlow install can't run it):
   ```sh
   pip install onnx2tf onnx onnxsim onnx_graphsurgeon sng4onnx tensorflow ai-edge-litert
   onnx2tf -i your_model.onnx -o out_tflite -osd
   ```
3. Host the resulting `_float32.tflite` file somewhere reachable by HTTPS and point `LivenessConfig.scrfdModelUrl` at it:
   ```dart
   config: LivenessConfig(
     enableFaceId: true,
     faceDetectorBackend: FaceDetectorBackend.scrfd,
     scrfdModelUrl: 'https://your-host.com/your-custom-scrfd.tflite',
   )
   ```

### Architecture

- `YoloFaceDetectorService` / `ScrfdFaceDetectorService` — each runs its TFLite model in its **own background isolate** (same pattern as the anti-spoof/video-replay models) so inference never blocks camera-frame delivery.
- `YoloFaceDetection` — box + up to 5 keypoints (left eye, right eye, nose, mouth-left, mouth-right), decoded from the standard Ultralytics raw pose-export output layout (`[1, 4+1+15, N]`) with NMS applied.
- `ScrfdFaceDetection` — box + 5 keypoints (always present, no visibility gating), decoded from SCRFD's native 3-stride FPN layout (strides 8/16/32, 2 anchors/cell, 9 raw tensors: score/bbox-distance/keypoint-offset × 3 strides) using FCOS-style `distance2bbox`/`distance2kps` math, matching InsightFace's own reference decode, with NMS applied. Output tensors are classified by shape (channel count + anchor count) at load time, never hardcoded by index, so it's robust to whichever tensor ordering the ONNX→TFLite conversion produced.
- Both detect NCHW (`[1,3,H,W]`) and NHWC (`[1,H,W,3]`) model input layouts automatically at load time — the layout depends on which export path produced your `.tflite` file.
- Preprocessing differs between the two: YOLO uses centered letterbox resize + `pixel / 255` normalization; SCRFD uses top-left-aligned zero-padded resize + `(pixel - 127.5) / 128.0` normalization — each matches its own model's native preprocessing convention exactly.

---

## Face Capture — Photo Enrollment & Verification

`FaceCaptureService` runs the same detect → align → embed → match pipeline as a live liveness session, but against a **single captured photo** instead of a camera stream — no liveness challenge, no session. Useful for "upload a photo to register" flows, or verifying against an ID-document photo.

It shares the same `FaceIdentityService` gallery as `LivenessController` — a person registered through a live session is matched by a photo capture, and vice versa.

```dart
import 'dart:io';
import 'package:flutter_face_liveness/flutter_face_liveness.dart';

final identity = FaceIdentityService(mode: FaceIdMode.auto);
await identity.initialize();

final capture = FaceCaptureService(
  faceIdentity: identity,
  backend: FaceDetectorBackend.mlkit, // or .yolov8 / .scrfd
);
await capture.initialize();

final result = await capture.captureAndIdentify(File(photoPath));

if (result.isRejected) {
  print('Rejected: ${result.rejectionReason}');
  // e.g. "No face detected", "Image too blurry", "Face too small — move closer"
} else {
  final match = result.match!;
  print('Outcome: ${match.outcome}');   // matched / registered / notFound / alreadyExists
  print('Face ID: ${match.faceId}');
  print('Similarity: ${match.similarity}');
}

await capture.dispose();
```

### Pre-capture quality gate

Before an embedding is even computed, the photo is checked against the same brightness/blur/size thresholds used for live frames (`LivenessConfig.brightnessMin/Max`, `blurThreshold`, `faceTooFarRatio/faceTooCloseRatio` — pass matching values to `FaceCaptureService`'s constructor if you've customised them elsewhere). This is a separate, earlier check than `FaceIdentityService`'s post-hoc `embeddingQuality()` filter — a bad photo is rejected before any inference runs on it.

### EXIF orientation

Captured photos carry an EXIF orientation tag rather than storing pixels upright; `FaceCaptureService` normalises this automatically before detection/cropping, so portrait photos (the common case) are handled correctly regardless of backend.

---

## Best-Frontal Capture

For a live liveness session, `enableBestFrontalCapture` automatically tracks the most-frontal frame seen (by `|yaw|+|pitch|`) and returns it as an upright JPEG on success — useful when you want a human-viewable photo of the user (e.g. for a KYC agent review screen) without asking them to pose for a separate picture.

```dart
FlutterFaceLiveness(
  actions: [LivenessAction.blink, LivenessAction.turnLeft],
  config: LivenessConfig(
    enableBestFrontalCapture: true,
    bestFrontalJpegQuality: 85,
  ),
  onSuccess: (result) {
    final jpegBytes = result.bestFrontalImageBytes; // Uint8List?
    if (jpegBytes != null) {
      File('${dir.path}/capture.jpg').writeAsBytesSync(jpegBytes);
    }
  },
  onFailed: (reason) => print('Failed: $reason'),
)
```

- Independent of `enableFaceId` — works standalone, or shares the same frame-tracking at no extra cost when both are enabled together.
- Only populated on a **successful** session — a failed/timed-out session has no capture attached.
- Rotation-corrected to upright orientation regardless of device/camera sensor orientation.
- JPEG encoding runs on a background isolate (`Isolate.run`) — never blocks the UI thread, even for a full-resolution frame.

See the example app's **"Best-Frontal Capture"** preset for a working demo (result screen shows the captured photo).

---

## LivenessConfig Reference

```dart
LivenessConfig({
  // Session
  int    sessionTimeoutMs  = 90000,
  bool   randomizeActions  = true,

  // Camera
  ResolutionPreset cameraResolution = ResolutionPreset.high,
  int    targetFps         = 20,
  FaceDetectorMode faceDetectorPerformanceMode = FaceDetectorMode.accurate,

  // Anti-spoof (heuristic, 9 signals)
  bool   enableAntiSpoof      = true,
  double antiSpoofThreshold   = 0.50,

  // Frame quality
  bool   enableBrightnessCheck = true,
  double brightnessMin         = 0.08,
  double brightnessMax         = 0.95,
  bool   enableBlurDetection   = true,
  double blurThreshold         = 80.0,
  bool   enableDuplicateFrameDetection = true,
  int    duplicateFrameWindowSize      = 8,

  // Face geometry
  double faceTooFarRatio   = 0.015,
  double faceTooCloseRatio = 0.70,

  // Face Mesh (MediaPipe 468 landmarks, Android only)
  bool   enableFaceMesh  = false,

  // Face Identity
  bool       enableFaceId                      = false,
  FaceIdMode faceIdMode                        = FaceIdMode.auto,
  double     faceIdSimilarityThreshold         = 0.70,
  double     registrationDuplicateThreshold    = 0.60,
  double     minEmbeddingQuality               = 0.50,
  FaceDetectorBackend faceDetectorBackend      = FaceDetectorBackend.mlkit,
  String?    yoloModelUrl                      = null,
  double     yoloConfidenceThreshold           = 0.4,
  double     yoloIouThreshold                  = 0.45,
  String?    scrfdModelUrl                     = null,
  double     scrfdConfidenceThreshold          = 0.4,
  double     scrfdIouThreshold                 = 0.45,
  bool       enableBestFrontalCapture          = false,
  int        bestFrontalJpegQuality            = 85,

  // TFLite anti-spoof (MiniFASNet-V2, 1.7 MB — auto-download)
  bool    enableTFLite            = false,
  String? tfliteModelPath         = null,
  String? tfliteModelUrl          = null,
  int?    tfliteInputSize         = null,
  double  tfliteDeepfakeThreshold = 0.40,

  // Video replay detection — activates all 8 signals (MiniFASNet-V2, 1.7 MB — auto-download)
  bool    enableVideoReplayDetection = false,
  String? videoReplayModelPath       = null,
  String? videoReplayModelUrl        = null,
  int?    videoReplayInputSize       = null,
  double  videoReplayThreshold       = 0.50,

  // UI
  ThemeMode themeMode       = ThemeMode.dark,
  bool      showDebugOverlay = false,
})
```

### Full parameter table

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `sessionTimeoutMs` | `int` | `90000` | Auto-fail after this many ms |
| `randomizeActions` | `bool` | `true` | Fisher-Yates shuffle per session |
| `cameraResolution` | `ResolutionPreset` | `high` | `medium` reduces CPU on low-end devices |
| `targetFps` | `int` | `20` | Frame processing rate (1–30 fps) |
| `faceDetectorPerformanceMode` | `FaceDetectorMode` | `accurate` | ML Kit precision/speed trade-off — `.accurate` tracks moderate off-angle turns better, `.fast` is lower-latency. See [Liveness Actions](#liveness-actions) |
| `enableAntiSpoof` | `bool` | `true` | 9-signal composite heuristic |
| `antiSpoofThreshold` | `double` | `0.50` | Minimum composite score to pass |
| `enableBrightnessCheck` | `bool` | `true` | Block too-dark or overexposed frames |
| `brightnessMin` | `double` | `0.08` | BT.601 luminance below this = dark. 6-frame debounce |
| `brightnessMax` | `double` | `0.95` | Luminance above this = overexposed. Same debounce |
| `enableBlurDetection` | `bool` | `true` | Block blurry frames |
| `blurThreshold` | `double` | `80.0` | Y-plane variance below this = blurry |
| `enableDuplicateFrameDetection` | `bool` | `true` | FNV-1a sliding-window exact-duplicate detection |
| `duplicateFrameWindowSize` | `int` | `8` | Sliding window size |
| `faceTooFarRatio` | `double` | `0.015` | Bbox area ratio below which = too far |
| `faceTooCloseRatio` | `double` | `0.70` | Bbox area ratio above which = too close |
| `enableFaceMesh` | `bool` | `false` | MediaPipe Face Mesh (468 3-D landmarks); exposes `liveMeshDepthScore`. Android only |
| `enableFaceId` | `bool` | `false` | Persistent face identity via FaceNet TFLite |
| `faceIdMode` | `FaceIdMode` | `auto` | `auto` · `registrationOnly` · `verificationOnly` |
| `faceIdSimilarityThreshold` | `double` | `0.70` | Cosine similarity cutoff for matching (gallery best-of-5) |
| `registrationDuplicateThreshold` | `double` | `0.60` | Duplicate block threshold for `registrationOnly` mode |
| `minEmbeddingQuality` | `double` | `0.50` | Discard embeddings below this quality score before averaging |
| `faceDetectorBackend` | `FaceDetectorBackend` | `mlkit` | `mlkit` (reuse ML Kit landmarks, no extra cost), `yolov8`, or `scrfd` (second model, identity-eligible frames only) |
| `yoloModelUrl` | `String?` | `null` | Override download URL for the YOLOv8n-face model. `null` = `YoloModelDownloader.bundledModelUrl` |
| `yoloConfidenceThreshold` | `double` | `0.4` | Minimum detection confidence for a YOLOv8n-face box to be kept |
| `yoloIouThreshold` | `double` | `0.45` | IoU threshold for YOLOv8n-face non-max suppression |
| `scrfdModelUrl` | `String?` | `null` | Override download URL for the SCRFD-2.5G-KPS model. `null` = `ScrfdModelDownloader.bundledModelUrl` |
| `scrfdConfidenceThreshold` | `double` | `0.4` | Minimum detection confidence for a SCRFD-2.5G-KPS box to be kept |
| `scrfdIouThreshold` | `double` | `0.45` | IoU threshold for SCRFD-2.5G-KPS non-max suppression |
| `enableBestFrontalCapture` | `bool` | `false` | Auto-capture the most-frontal frame as an upright JPEG on success — see `LivenessResult.bestFrontalImageBytes` |
| `bestFrontalJpegQuality` | `int` | `85` | JPEG quality (0–100) for the best-frontal capture |
| `enableTFLite` | `bool` | `false` | MiniFASNet-V2 anti-spoof model (auto-downloads 1.7 MB, cached) |
| `tfliteModelPath` | `String?` | `null` | Override: asset key or absolute path |
| `tfliteModelUrl` | `String?` | `null` | Override: custom download URL |
| `tfliteInputSize` | `int?` | `null` | Override: null = auto (256 for bundled model) |
| `tfliteDeepfakeThreshold` | `double` | `0.40` | TFLite score below this → `deepfakeDetected: true` |
| `enableVideoReplayDetection` | `bool` | `false` | Activates all 8 signals + MiniFASNet-V2 (auto-downloads 1.7 MB) |
| `videoReplayModelPath` | `String?` | `null` | Override: local path for MiniFASNet model |
| `videoReplayModelUrl` | `String?` | `null` | Override: download URL |
| `videoReplayInputSize` | `int?` | `null` | Override: input size (default 80) |
| `videoReplayThreshold` | `double` | `0.50` | Min score below this → `videoReplayDetected: true` |
| `themeMode` | `ThemeMode` | `dark` | `ThemeMode.system` follows device |
| `showDebugOverlay` | `bool` | `false` | 8 signal scores + face metrics |

---

## Liveness Actions

| Action | Enum | How it triggers |
|--------|------|----------------|
| Blink | `LivenessAction.blink` | Both eye probabilities drop below **0.60** — fires on close, no re-open wait |
| Turn Left | `LivenessAction.turnLeft` | Yaw > +12° held for ≥ 50 ms |
| Turn Right | `LivenessAction.turnRight` | Yaw < −12° held for ≥ 50 ms |
| Look Up | `LivenessAction.lookUp` | Pitch > +12° held for ≥ 50 ms |
| Look Down | `LivenessAction.lookDown` | Pitch < −12° held for ≥ 50 ms |
| Smile | `LivenessAction.smile` | Smile probability > 0.72 |
| Open Mouth | `LivenessAction.openMouth` | Bbox height > 5% above 6-frame baseline **OR** smile probability > 0.65 (teeth visible), held 2 frames |

> **Off-angle detection**: `LivenessConfig.faceDetectorPerformanceMode` defaults to `FaceDetectorMode.accurate`, which trades some per-frame latency for better tracking through moderate turn-left/turn-right/look-up/down angles (see [Performance](#performance) for the trade-off) — set it to `FaceDetectorMode.fast` for lower latency if your target devices need it. Neither mode removes ML Kit's fundamental angle ceiling — very steep/near-profile angles can still lose tracking entirely either way.

### Recommended combinations

```dart
// Quick (low friction)
actions: [LivenessAction.blink]

// Standard
actions: [LivenessAction.blink, LivenessAction.turnLeft, LivenessAction.turnRight]

// High-security KYC
actions: [LivenessAction.blink, LivenessAction.turnLeft,
          LivenessAction.turnRight, LivenessAction.smile]

// Full challenge
actions: [LivenessAction.blink, LivenessAction.turnLeft, LivenessAction.turnRight,
          LivenessAction.lookUp, LivenessAction.openMouth]

// Passive — no challenge action, just hold still (v3.7.0+)
actions: []
```

### Passive mode — `actions: []`

An empty action list is valid: the session completes once 10 frames in a row pass every check (~0.5s), instead of waiting for blink/turn/look/smile/mouth. Every other check still runs — brightness, blur, face geometry, the 9-signal anti-spoof heuristic — this removes the active gesture requirement only, not the liveness/spoof checks. 

Without a gesture, a photo is much harder to tell from a person. Turn on `enableTFLite` or `enableVideoReplayDetection` for passive sessions; if neither is on (and `enableAntiSpoof` is), the session also waits for one natural blink.

Useful for lower-friction Face ID enrolment/login where an active challenge isn't needed. The step progress bar is automatically hidden for a 0-action session.

---

## LivenessResult Fields

```dart
class LivenessResult {
  final bool   isSuccess;
  final List<LivenessAction> completedActions;
  final double confidenceScore;         // 0.0–1.0 composite anti-spoof score
  final bool   isRealHuman;
  final bool   spoofDetected;
  final bool   deepfakeDetected;        // true if TFLite score < tfliteDeepfakeThreshold
  final double? tfliteScore;            // anti-spoof model's real-face probability (median)
  final double? videoReplayScore;       // combined score of the 8 replay signals
  final bool   videoReplayDetected;     // true when videoReplayScore < videoReplayThreshold
  final String? failureReason;
  final int?   sessionDurationMs;
  final String? sessionId;              // "LV-{12-char-hex}-{8-char-hex}"

  // Face Identity — non-null when enableFaceId: true
  final String? faceId;                 // "FID-{24-char-hex}"
  final bool?   isFaceIdNew;            // true = first-time, false = recognised
  final bool?   faceAlreadyRegistered;  // true when registrationOnly + face already exists
  final double? faceMatchScore;         // cosine similarity from gallery search (0.0–1.0)

  // Best-Frontal Capture — non-null when enableBestFrontalCapture: true and isSuccess
  final Uint8List? bestFrontalImageBytes; // upright JPEG of the most-frontal frame
}
```

---

## LivenessController API

```dart
final controller = LivenessController(
  actions:   [LivenessAction.blink, LivenessAction.turnLeft],
  config:    LivenessConfig(enableFaceId: true, enableVideoReplayDetection: true),
  onSuccess: (result) { ... },
  onFailed:  (reason) { ... },
);
await controller.initialize();
```

### Public getters

| Getter | Type | Description |
|--------|------|-------------|
| `isInitialized` | `bool` | True after camera + models ready |
| `isComplete` | `bool` | True when all liveness actions finished |
| `status` | `DetectionStatus` | Current detection state |
| `currentAction` | `LivenessAction?` | Action user must perform now |
| `completedActions` | `List<LivenessAction>` | Completed this session |
| `remainingActions` | `List<LivenessAction>` | Still to complete |
| `completedCount` | `int` | Number of completed actions |
| `progress` | `double` | 0.0–1.0 completion fraction |
| `sessionId` | `String?` | Current session ID (`LV-…`) |
| `currentFace` | `FaceData?` | Latest detected face (includes landmark positions) |
| `lastQuality` | `FrameQuality?` | Latest frame quality |
| `tfliteWarning` | `String?` | Non-null if TFLite model failed to load or inference errored |
| `tfliteModelDownloadProgress` | `double?` | 0.0–1.0 while TFLite model is downloading |
| `faceIdModelDownloadProgress` | `double?` | 0.0–1.0 while FaceNet model is downloading |
| `yoloModelDownloadProgress` | `double?` | 0.0–1.0 while YOLOv8n-face model is downloading (only relevant when `faceDetectorBackend: .yolov8`) |
| `scrfdModelDownloadProgress` | `double?` | 0.0–1.0 while SCRFD-2.5G-KPS model is downloading (only relevant when `faceDetectorBackend: .scrfd`) |
| `isSecondaryDetectorActive` | `bool` | True when a `yolov8`/`scrfd` backend is configured, loaded, and eligible to run this session |
| `secondaryDetectorRunCount` | `int` | How many times the secondary backend has actually run and returned a result — live proof it's executing |
| `lastSecondaryDetectionCount` | `int?` | Face count from the most recent secondary-detector run; `null` until the first run completes |
| `lastTfliteScore` | `double?` | Median real-face probability of the anti-spoof model so far |
| `lastVideoReplayScore` | `double?` | Median real-face score of the replay model so far |
| `liveHeuristicScore` | `double?` | S2 rolling brightness-variance score |
| `liveLaplacianScore` | `double?` | S1 rolling Laplacian texture variance |
| `liveHetScore` | `double?` | S3 motion heterogeneity CV² |
| `liveReplayScore` | `double?` | S5 ReplayAnalyzer rolling score |
| `liveScreenScore` | `double?` | S6 ScreenArtifactDetector rolling score |
| `liveFlowScore` | `double?` | S7 OpticalFlowAnalyzer rolling score |
| `liveGeoScore` | `double?` | S8 FaceGeometryAnalyzer rolling score |
| `liveMeshDepthScore` | `double?` | Face Mesh 3-D depth score (non-null when `enableFaceMesh: true`) |
| `error` | `String?` | Non-null if initialization failed |
| `cameraController` | `CameraController?` | Underlying camera controller |

### DetectionStatus values

| Status | Meaning |
|--------|---------|
| `initializing` | Camera / models loading |
| `noFace` | No face detected |
| `multipleFaces` | More than one face visible |
| `faceTooFar` | Move closer |
| `faceTooClose` | Move back |
| `faceNotCentered` | Centre face in oval |
| `lowLight` | Too dark (6-frame debounce) |
| `overExposed` | Too bright (6-frame debounce) |
| `blurry` | Out of focus |
| `fakeDetected` | Spoof / duplicate-frame triggered |
| `ready` | Face detected and centred — waiting for action to begin |
| `actionInProgress` | Performing challenge |
| `completed` | All actions done |
| `failed` | Timed out or manually failed |

### Methods

```dart
await controller.initialize();
await controller.reset();
await controller.clearFaceIdentities();
await controller.dispose();
```

---

## TFLite Integration (Optional)

The model auto-downloads on first use, runs in a **background isolate**, and is cached permanently. With both options on it is still loaded and run only once.

### Anti-spoof score — MiniFASNet-V2 (1.7 MB)

Rejects the session when the model's median score is below the threshold.

```dart
config: LivenessConfig(
  enableTFLite: true,
  tfliteDeepfakeThreshold: 0.40,
)
```

### Video replay — MiniFASNet-V2 plus 7 other signals

Enables the full 8-signal replay detection pipeline.

```dart
config: LivenessConfig(
  enableVideoReplayDetection: true,
  videoReplayThreshold: 0.50,
)
```

```dart
onSuccess: (result) {
  print('Replay score : ${result.videoReplayScore}');    // combined score of the 8 signals
  print('Replay attack: ${result.videoReplayDetected}'); // true = rejected
},
onFailed: (reason) => print('Rejected: $reason'),
// e.g. "Video replay attack detected (23.4% real)"
```

### Custom model

```dart
config: LivenessConfig(
  enableTFLite: true,
  tfliteModelUrl:  'https://your-cdn.com/custom_model.tflite',
  tfliteInputSize: 128,
),
```

---

## Architecture

```
Camera stream (20 fps)
    │
    ├─ FrameProcessor (background isolate)
    │     YUV→NV21  ·  brightness  ·  blur  ·  FNV-1a hash
    │
    ├─ ML Kit FaceDetector (main isolate, platform channel)
    │     Euler angles  ·  eye probabilities  ·  10 landmarks
    │
    ├─ Per-frame signals (main isolate, pure Dart)
    │     S1  Laplacian variance       (face crop texture)
    │     S2  Brightness variance      (AEC-sensitive)
    │     S3  Motion heterogeneity     (9-region CV², AEC-invariant)
    │     S5  ReplayAnalyzer           (fingerprint + jitter + entropy + blink)
    │     S6  ScreenArtifactDetector   (specular + warmth + stability)
    │     S7  OpticalFlowAnalyzer      (32×32 block-MAD)
    │     S8  FaceGeometryAnalyzer     (eyes + landmark velocity)
    │
    ├─ TFLite inference (persistent background isolates)
    │     S4  MiniFASNet-V2            (anti-spoof + video replay)
    │         YoloFaceDetectorService  (identity-eligible frames only, faceDetectorBackend: yolov8)
    │         ScrfdFaceDetectorService (identity-eligible frames only, faceDetectorBackend: scrfd)
    │
    ├─ LivenessEngine
    │     Active challenge tracking  ·  action detection  ·  timeout
    │
    ├─ Face Identity (enableFaceId: true)
    │     FacePreprocessor  →  FaceEmbeddingModel  →  FaceIdentityService (gallery match)
    │     Box/eyes from ML Kit, or from YoloFaceDetectorService/ScrfdFaceDetectorService if selected
    │
    └─ LivenessController (ChangeNotifier)
          Combine all signals  ·  build LivenessResult  ·  fire callbacks

FaceCaptureService (standalone — photo, not a live session)
    Decode photo → detect (ML Kit, YoloFaceDetectorService, or ScrfdFaceDetectorService) → quality gate
      → FacePreprocessor → FaceEmbeddingModel → same FaceIdentityService gallery
```

**Threading model:**

| Work | Thread |
|------|--------|
| ML Kit face detection | Main isolate (platform channel) |
| YUV → NV21 + quality | Background isolate (`compute()`) |
| S1–S3, S5–S8 pixel analysis | Main isolate (pure Dart, < 2 ms/frame) |
| S4 TFLite inference | Persistent background isolate (zero-copy transfer) |
| YOLOv8n-face / SCRFD-2.5G-KPS inference | Persistent background isolate (zero-copy transfer) — same pattern as S4 |
| FaceNet embedding | Background isolate (`compute()`) |
| UI rendering | Main thread — never blocked |

---

## Performance

| Metric | Value |
|--------|-------|
| Per-frame latency — mid-range Android | 40–65 ms (measured under ML Kit `FaceDetectorMode.fast` — the current default is `.accurate` for better off-angle detection, see [Liveness Actions](#liveness-actions); not yet re-benchmarked, expect somewhat higher) |
| Per-frame latency — iPhone 12+ | 20–40 ms (same caveat) |
| S5–S8 signal computation (pure Dart) | < 2 ms/frame |
| OpticalFlow 32×32 block-MAD | ~0.5 ms/frame |
| FaceNet inference (warm) | 30–50 ms |
| YOLOv8n-face / SCRFD-2.5G-KPS inference (warm) | Not yet benchmarked on-device — each runs on its own background isolate, so it adds isolate-worker overhead rather than blocking frame delivery; only invoked on identity-eligible frames (~7–15 per session), not continuously |
| Memory — base | ~45 MB |
| Memory — with Face ID | ~90 MB |
| Memory — with `faceDetectorBackend: yolov8` or `.scrfd` | + a second TFLite interpreter (~12 MB model) in its own isolate — not yet measured in aggregate |

**Tuning tips:**
- Lower `targetFps` to `15` on low-end devices
- Use `ResolutionPreset.medium` for 60 fps UI on older phones
- Set `enableFaceId: false` if you don't need identity — saves ~45 MB RAM
- `faceDetectorBackend: mlkit` (default) has zero extra cost over the base Face ID path — only switch to `yolov8`/`scrfd` if you've measured a real accuracy benefit for your use case

---

## Lighting & Brightness

The SDK checks frame brightness on every camera frame using BT.601 platform-correct luminance (NV21 Y-plane on Android, weighted RGB on iOS). Poor lighting is one of the most common causes of slow or failed detection.

### How it works

| Condition | Status triggered | Threshold |
|-----------|-----------------|-----------|
| Too dark | `DetectionStatus.lowLight` | Luminance < `brightnessMin` (default `0.08`) |
| Too bright / overexposed | `DetectionStatus.overExposed` | Luminance > `brightnessMax` (default `0.95`) |

Both statuses use a **6-frame debounce** — the camera must report bad brightness for 6 consecutive frames before the status changes. This absorbs auto-exposure settling time when the user first points the camera.

### What gets affected

**ML Kit face detection**
- Blink, turn, and smile detection all rely on accurate landmark positions. In very low light, ML Kit's keypoints become noisy or disappear entirely — actions may not register.

**Face ID embeddings**
- Low-light or overexposed crops produce face embeddings with degenerate L2 norm or near-zero variance. These are automatically discarded by the `minEmbeddingQuality` filter (`0.50` default). If all collected frames are rejected, face matching cannot complete.

**Anti-spoof score**
- The `AntiSpoofEngine` includes brightness variance as one of its 9 heuristic signals. Extremely low or high brightness reduces the composite `confidenceScore`, which may push it below `antiSpoofThreshold` and fail the session.

**Video replay detection (S1, S2)**
- S1 (Laplacian texture variance) drops in low light — skin micro-texture is lost in noise. This can lower the replay score on genuine faces.
- S2 (temporal brightness variance) expects subtle room-light fluctuation. Pitch-black or blown-out environments produce flat variance scores.

### Best lighting conditions

- Soft indoor ceiling light or natural daylight **facing the user** (not behind them)
- Avoid strong backlighting (window behind the user) — causes face underexposure
- Avoid direct sunlight into the camera — causes overexposure
- Minimum ~100 lux equivalent; standard office lighting is ideal

### Tuning

```dart
config: LivenessConfig(
  enableBrightnessCheck: true,   // default — always keep enabled
  brightnessMin: 0.10,           // lower if users are in dimmer environments
  brightnessMax: 0.95,           // raise if outdoor users hit false overexposure
)

// Disable entirely only for controlled kiosk setups with fixed lighting:
config: LivenessConfig(
  enableBrightnessCheck: false,
)
```

---

## Security

| Threat | Mitigation |
|--------|-----------|
| Printed photo | Eye variance + geometry (AntiSpoofEngine) · Laplacian variance (S1) · Stasis detection (S7) · MiniFASNet-V2 (S4) |
| Static image held to camera | FNV-1a duplicate-frame detection · Stasis (S7) · Landmark velocity (S8) |
| Pre-recorded video replay | MiniFASNet-V2 (S4) · Perceptual fingerprint (S5) · Temporal stability (S6) · Rigid-motion flow (S7) |
| Mobile/tablet screen replay | Specular highlights (S6) · Skin warmth (S6, iOS) · Screen backlight stability (S2, S6) · Angular micro-jitter (S5) |
| Stabilised/compressed video | Laplacian variance (S1) · Motion jitter (S5) · Optical flow variance (S7) |
| Deepfake / synthetic face | MiniFASNet-V2 (`enableTFLite: true`) — trained on photos and screens, not on generated faces |
| Looped video | FNV-1a frame hash · Perceptual fingerprint (S5) |
| Predictable action sequence | Fisher-Yates shuffle per session |
| Session replay | `sessionId` via `Random.secure()` |
| Identity spoofing | FaceNet cosine similarity + `isFaceIdNew` flag |

> For high-assurance KYC (banking, government), pair `sessionId` and `faceId` with a server-side signature step.

---

## Example App

> **iOS from a clone of this repository:** keep the folder name `flutter_face_liveness`. Swift Package Manager identifies a local package by its folder name and fails with "identity doesn't match override's identity" otherwise. Apps that use the package from pub.dev are not affected.

```sh
cd example
flutter run
```

Eleven challenge presets: Standard · Extended · Full · Face ID Auto · Register Face · Verify Face · Verify Face — Head Turn Only · Register Face — No Actions · Verify Face — No Actions · With TFLite Anti-Spoof · Best-Frontal Capture.

Two home-screen toggles apply to every preset:
- **Accurate / Fast Detection** — `LivenessConfig.faceDetectorPerformanceMode`
- **ML Kit / YOLOv8 / SCRFD Backend** — `LivenessConfig.faceDetectorBackend`, a 3-way selector (identity pipeline only; downloads the selected model on first use when switched away from ML Kit)

**Testing replay detection:**
1. Enable `showDebugOverlay: true` in the example config
2. Run the check normally — all 8 signal bars should be green (`ok`)
3. Play a recording of yourself on another device and point the camera at it — signals S1, S5, S6, S7 should drop below threshold and flag the session

---

## Changelog

See [CHANGELOG.md](CHANGELOG.md) for full release history.

Latest: **v3.8.0** — Fixes Face ID, YOLOv8 and the anti-spoof models, which worked on the wrong part of the image on Android (**people must register again**); stricter login, enrolment and passive sessions; Android built-in Kotlin support, `compileSdk 36`, and support for the Swift Package Manager based ML Kit releases.

Previous: **v3.7.1** — Fixed `onSuccess`/`onFailed` never firing when `enableBestFrontalCapture: true`.

Previous: **v3.7.0** — `actions: []` now works for a passive, no-challenge Face ID session (hold-still completion, still gated by every quality/anti-spoof check); two new example-app presets (Register/Verify Face — No Actions); widened `yoloConfidenceThreshold`/`scrfdConfidenceThreshold`, `brightnessMin`/`brightnessMax`, and `sessionTimeoutMs` defaults to reduce occasional missed detections.

Previous: **v3.6.0** — Added `FaceDetectorBackend.scrfd` (InsightFace SCRFD-2.5G-KPS) as a third identity-pipeline detector option alongside `mlkit`/`yolov8`, a live on-screen badge confirming the selected backend is actually detecting, and fixed several bugs (coordinate-space, best-frontal JPEG rotation, download-progress display, an over-eager inference-dispatch regression).

---

## License

MIT — see [LICENSE](LICENSE)

---

## Author

Developed by Sanjay Sharma  
GitHub: [sanjaysharmajw/flutter_face_liveness](https://github.com/sanjaysharmajw/flutter_face_liveness)  
Issues: [github.com/sanjaysharmajw/flutter_face_liveness/issues](https://github.com/sanjaysharmajw/flutter_face_liveness/issues)

---

## Support

If this package saved you time, consider buying me a coffee ☕

[![Buy Me A Coffee](https://img.shields.io/badge/Buy%20Me%20A%20Coffee-Support-yellow?style=for-the-badge&logo=buy-me-a-coffee&logoColor=white)](https://buymeacoffee.com/sanjaysharmajw)
