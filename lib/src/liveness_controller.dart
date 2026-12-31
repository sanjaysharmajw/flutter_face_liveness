import 'dart:async' show unawaited;
import 'dart:math' show min;
import 'dart:ui' show Rect, Offset;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';

import 'models/face_data.dart';
import 'models/face_mesh_data.dart';
import 'models/liveness_action.dart';
import 'models/liveness_config.dart';
import 'models/liveness_result.dart';
import 'models/detection_status.dart';
import 'models/frame_quality.dart';
import 'camera/camera_service.dart';
import 'ml/face_detector_service.dart';
import 'ml/score_tracker.dart';
import 'ml/tflite_service.dart';
import 'ml/tflite_model_downloader.dart';
import 'ml/video_replay_model_downloader.dart';
import 'ml/frame_encoder.dart';
import 'liveness/liveness_engine.dart';
import 'identity/face_identity_service.dart';
import 'identity/yolo_face_detector_service.dart';
import 'identity/scrfd_face_detector_service.dart';
import 'models/face_detector_backend.dart';
import 'analysis/replay_analyzer.dart';
import 'analysis/screen_artifact_detector.dart';
import 'analysis/optical_flow_analyzer.dart';
import 'analysis/face_geometry_analyzer.dart';

/// Backend-agnostic detection result used internally to feed the identity
/// pipeline — adapts whichever secondary detector is active
/// ([YoloFaceDetection] or [ScrfdFaceDetection]) to a single shape so the
/// frontal-frame tracking / embedding code below doesn't need to branch on
/// [FaceDetectorBackend] beyond choosing which detector to run.
class _IdentityFaceBox {
  const _IdentityFaceBox({required this.boundingBox, this.leftEye, this.rightEye, required this.hasEyes});

  final Rect boundingBox;
  final Offset? leftEye;
  final Offset? rightEye;
  final bool hasEyes;

  factory _IdentityFaceBox.fromYolo(YoloFaceDetection d) => _IdentityFaceBox(
        boundingBox: d.boundingBox, leftEye: d.leftEye, rightEye: d.rightEye, hasEyes: d.hasEyes,
      );

  factory _IdentityFaceBox.fromScrfd(ScrfdFaceDetection d) => _IdentityFaceBox(
        boundingBox: d.boundingBox, leftEye: d.leftEye, rightEye: d.rightEye, hasEyes: d.hasEyes,
      );
}

/// One camera frame to compute a face embedding from. All coordinates are in
/// the upright image.
class _IdentityFrame {
  const _IdentityFrame(this.raw, this.box, this.leftEye, this.rightEye);

  _IdentityFrame.fromFace(RawFrameData raw, FaceData face)
      : this(raw, face.boundingBox,
            _offset(face.leftEyePosition), _offset(face.rightEyePosition));

  final RawFrameData raw;
  final Rect box;
  final Offset? leftEye;
  final Offset? rightEye;

  bool get hasEyes => leftEye != null && rightEye != null;

  static Offset? _offset(LandmarkPoint? p) => p == null ? null : Offset(p.x, p.y);
}

/// ChangeNotifier that drives the full liveness verification session.
///
/// Lifecycle: [initialize] → frames processed automatically → callbacks fired.
class LivenessController extends ChangeNotifier {
  LivenessController({
    required List<LivenessAction> actions,
    required this.onSuccess,
    required this.onFailed,
    LivenessConfig config = const LivenessConfig(),
  })  : _actions = actions,
        _config  = config {
    _faceDetector = FaceDetectorService(
      enableFaceMesh: config.enableFaceMesh,
      performanceMode: config.faceDetectorPerformanceMode,
    );
  }

  final List<LivenessAction> _actions;
  final LivenessConfig _config;
  final void Function(LivenessResult result) onSuccess;
  final void Function(String reason)          onFailed;

  final CameraService _cameraService = CameraService();
  late final FaceDetectorService _faceDetector;
  TFLiteService?          _tflite;
  TFLiteService?          _videoReplay;
  FaceIdentityService?    _faceIdentity;
  YoloFaceDetectorService? _yoloDetector;
  ScrfdFaceDetectorService? _scrfdDetector;
  LivenessEngine?         _engine;

  bool _isInitialized  = false;
  bool _isInitializing = false;
  bool _isDisposed     = false;

  // Increases on every reset. Async work started in an earlier session compares
  // it before touching any state, so a late result cannot leak into a new one.
  int _session = 0;

  // Final verdict: completed or failed. Null while the session is running or
  // the engine is done but model scores / Face ID are still being evaluated.
  DetectionStatus? _outcome;

  FaceData?      _currentFace;
  FrameQuality?  _lastQuality;
  RawFrameData?  _lastRawFrame;
  FaceMeshData?  _lastMeshData;

  // Up to 7 frontal frames collected during the session (|yaw|+|pitch| < 20°).
  // Their embeddings are averaged at session end for a stable identity estimate.
  static const int    _maxFrontalFrames   = 7;
  static const int    _minFrontalFrames   = 3;
  static const double _frontalAngleLimit  = 20.0;
  // Frames with ML Kit's own box and eyes.
  final List<_IdentityFrame> _frontalFrames = [];
  // Frames with the secondary detector's box and eyes (yolov8/scrfd). Preferred;
  // topped up from _frontalFrames when that detector delivered too few.
  final List<_IdentityFrame> _detectorFrames = [];
  // Best single frontal frame — fallback if no frames pass the angle limit.
  RawFrameData?      _bestFrontalFrame;
  FaceData?          _bestFrontalFace;
  double         _bestFrontalScore = double.infinity;
  String?        _error;
  double?        _faceIdModelDownloadProgress;
  double?        _yoloModelDownloadProgress;
  double?        _scrfdModelDownloadProgress;
  double?        _tfliteModelDownloadProgress;
  String?        _tfliteWarning;
  final _tfliteScores = ScoreTracker();
  bool           _isTfliteRunning = false;
  Future<void>?  _tfliteFuture;

  final _videoReplayScores = ScoreTracker();
  bool           _isVideoReplayRunning = false;
  Future<void>?  _videoReplayFuture;

  // Only one non-mlkit backend is ever active per session (single enum
  // value), so one flag covers both YOLOv8 and SCRFD.
  bool           _isSecondaryDetectorRunning = false;
  Future<void>?  _secondaryDetectorFuture;
  // Live confirmation that the selected secondary backend (yolov8/scrfd) is
  // actually running — surfaced via [secondaryDetectorRunCount]/
  // [lastSecondaryDetectionCount] so an app (or the example app) can show
  // visible proof, since these backends only ever run on Face ID-eligible
  // frames and their result never reaches the on-screen face overlay
  // (that always reflects ML Kit, which is what drives liveness actions).
  int            _secondaryDetectorRunCount = 0;
  int?           _lastSecondaryDetectionCount;

  // Temporal brightness variance history — secondary AEC-sensitive signal.
  final _faceCropBrightnessHistory = <double>[];
  double? _liveHeuristicScore;

  // Spatial Laplacian variance history — per-frame texture signal.
  final _faceCropLaplacianHistory = <double>[];
  double? _liveLaplacianScore;

  // Motion-heterogeneity tracker — 3×3 = 9 face-crop regions, each with its own
  // brightness history. The spatial CV of per-region temporal variances is
  // AEC-invariant: AEC scales all regions uniformly (low CV), while a real face
  // changes non-uniformly across regions (muscle/lighting asymmetry → high CV).
  static const _hetGridSize = 3;
  static const _hetRegions  = _hetGridSize * _hetGridSize; // 9
  final _hetHistory = List.generate(_hetRegions, (_) => <double>[]);
  double? _liveHetScore;

  // ReplayAnalyzer — perceptual fingerprinting + angular micro-jitter + entropy + blink.
  final _replayAnalyzer = ReplayAnalyzer();
  double? _liveReplayScore;

  // ── New on-device anti-spoof analyzers ─────────────────────────────────────
  // S6 – Screen artifact detector (specular highlights, skin warmth, temporal stability)
  final _screenDetector = ScreenArtifactDetector();
  double? _liveScreenScore;

  // S7 – Optical flow (block-MAD stasis + spatial variance of block energies)
  final _flowAnalyzer = OpticalFlowAnalyzer();
  double? _liveFlowScore;

  // S8 – Face geometry (eye symmetry, eye ratio, 3-D depth consistency, landmark velocity)
  final _geoAnalyzer = FaceGeometryAnalyzer();
  double? _liveGeoScore;

  // ── Public getters ──────────────────────────────────────────────────────
  bool            get isInitialized   => _isInitialized;
  /// True when [LivenessConfig.enableTFLite] is set and the model loaded
  /// successfully. False means [LivenessResult.tfliteScore] will be null.
  bool            get isTFLiteLoaded  => _tflite != null;
  /// Non-null when [enableTFLite] is true but the model could not be loaded
  /// (download failed, model file missing, or corrupted cache).
  String?         get tfliteWarning   => _tfliteWarning;
  /// Non-null (0.0–1.0) while the TFLite anti-spoof model is being downloaded
  /// for the first time. Null when loading from cache or when complete.
  double?         get tfliteModelDownloadProgress => _tfliteModelDownloadProgress;
  /// Non-null (0.0–1.0) while the FaceNet model is being downloaded for the
  /// first time. Null when loading from cache or when download is complete.
  double?         get faceIdModelDownloadProgress => _faceIdModelDownloadProgress;
  /// Non-null (0.0–1.0) while the YOLOv8n-face model is being downloaded for
  /// the first time (only relevant when [LivenessConfig.faceDetectorBackend]
  /// is [FaceDetectorBackend.yolov8]). Null when loading from cache or complete.
  double?         get yoloModelDownloadProgress => _yoloModelDownloadProgress;
  /// Non-null (0.0–1.0) while the SCRFD-2.5G-KPS model is being downloaded
  /// for the first time (only relevant when [LivenessConfig.faceDetectorBackend]
  /// is [FaceDetectorBackend.scrfd]). Null when loading from cache or complete.
  double?         get scrfdModelDownloadProgress => _scrfdModelDownloadProgress;
  /// True when a secondary detector (YOLOv8n-face or SCRFD-2.5G-KPS) is
  /// configured, loaded, and eligible to run this session — i.e.
  /// `enableFaceId: true` and `faceDetectorBackend != mlkit`, and the model
  /// loaded successfully (didn't silently fall back to ML Kit after a failed
  /// download). Use this to show/hide a "backend X is active" indicator.
  bool            get isSecondaryDetectorActive =>
      _config.enableFaceId && (_yoloDetector != null || _scrfdDetector != null);
  /// How many times the secondary detector (YOLOv8n-face/SCRFD-2.5G-KPS) has
  /// actually run and returned a result this session — increments only on a
  /// completed inference, so a non-zero value is live proof the selected
  /// backend is really executing (not just configured).
  int             get secondaryDetectorRunCount => _secondaryDetectorRunCount;
  /// Face count from the most recent secondary-detector run (0 or more).
  /// Null until the first run completes.
  int?            get lastSecondaryDetectionCount => _lastSecondaryDetectionCount;
  FaceData?       get currentFace           => _currentFace;
  FrameQuality?   get lastQuality           => _lastQuality;
  double?         get lastVideoReplayScore   => _videoReplayScores.value;
  double?         get lastTfliteScore        => _tfliteScores.value;
  double?         get liveHeuristicScore     => _liveHeuristicScore;
  double?         get liveLaplacianScore     => _liveLaplacianScore;
  double?         get liveHetScore          => _liveHetScore;
  double?         get liveReplayScore        => _liveReplayScore;
  double?         get liveScreenScore        => _liveScreenScore;
  double?         get liveFlowScore          => _liveFlowScore;
  double?         get liveGeoScore           => _liveGeoScore;
  /// 3-D depth plausibility from Face Mesh (0.0 = flat/spoof, 1.0 = real face).
  /// Non-null only when [LivenessConfig.enableFaceMesh] is true and a face is detected.
  double?         get liveMeshDepthScore     => _lastMeshData?.depth3DScore;
  String?         get error           => _error;
  CameraController? get cameraController => _cameraService.controller;

  /// [DetectionStatus.completed] is reported only once the whole session has
  /// passed; while scores and Face ID are still being evaluated after the last
  /// action it is [DetectionStatus.ready].
  DetectionStatus get status {
    if (!_isInitialized) return DetectionStatus.initializing;
    if (_outcome != null) return _outcome!;
    final s = _engine!.status;
    return s == DetectionStatus.completed ? DetectionStatus.ready : s;
  }
  LivenessAction? get currentAction  =>
      _isInitialized ? _engine!.currentAction : null;
  double  get progress          => _isInitialized ? _engine!.progress             : 0.0;
  int     get completedCount    => _isInitialized ? _engine!.completedActions.length : 0;
  int     get totalActions      => _actions.length;
  bool    get isComplete        => _isInitialized && (_engine?.isComplete ?? false);
  String? get sessionId         => _isInitialized ? _engine!.sessionId           : null;
  LivenessConfig get config     => _config;
  List<LivenessAction> get completedActions =>
      _isInitialized ? _engine!.completedActions : const [];
  List<LivenessAction> get remainingActions =>
      _isInitialized ? _engine!.remainingActions : _actions;

  // ── Initialisation ──────────────────────────────────────────────────────

  /// Loads the models and opens the camera. Safe to call again after a failure
  /// (see [error]); ignored while running or once initialised.
  Future<void> initialize() async {
    if (_isDisposed || _isInitializing || _isInitialized) return;
    _isInitializing = true;
    _error = null;
    _tfliteWarning = null;
    _releaseModels(); // left over from a failed attempt
    notifyListeners();
    try {
      await _initialize();
    } finally {
      _isInitializing = false;
      if (_isDisposed) {
        // Disposed while loading: dispose() ran before these existed.
        _releaseModels();
        await _cameraService.dispose();
      }
    }
  }

  void _releaseModels() {
    _tflite?.dispose();
    _videoReplay?.dispose();
    _faceIdentity?.dispose();
    _yoloDetector?.dispose();
    _scrfdDetector?.dispose();
    _engine?.dispose();
    _tflite        = null;
    _videoReplay   = null;
    _faceIdentity  = null;
    _yoloDetector  = null;
    _scrfdDetector = null;
    _engine        = null;
  }

  /// Loads the bundled MiniFASNet model, or null when unavailable.
  Future<TFLiteService?> _loadBundledSpoofModel() => _loadSpoofModel(
        ensureModel: (onProgress) =>
            VideoReplayModelDownloader(
              modelUrl: VideoReplayModelDownloader.bundledModelUrl,
              onProgress: onProgress,
            ).ensureModel(),
        clearCache: VideoReplayModelDownloader.clearCache,
        create: (path) => TFLiteService(
          modelPath:      path,
          inputSize:      VideoReplayModelDownloader.bundledInputSize,
          realClassIndex: VideoReplayModelDownloader.bundledRealClassIndex,
          cropScale:      VideoReplayModelDownloader.bundledCropScale,
          useImageNetBgr: VideoReplayModelDownloader.bundledUseImageNetBgr,
        ),
      );

  Future<TFLiteService?> _loadSpoofModel({
    String? path,
    required Future<String> Function(void Function(double) onProgress) ensureModel,
    required Future<void> Function() clearCache,
    required TFLiteService Function(String path) create,
  }) async {
    try {
      final modelPath = path ?? await ensureModel((p) {
        _tfliteModelDownloadProgress = p;
        notifyListeners();
      });
      if (_isDisposed) return null;
      final service = create(modelPath);
      if (await service.load()) return service;
      service.dispose();
      // Corrupted download — wipe it so the next launch fetches it again.
      if (path == null) await clearCache();
      debugPrint('[LivenessController] Anti-spoof model failed to load: $modelPath');
    } catch (e) {
      debugPrint('[LivenessController] Anti-spoof model unavailable: $e');
    } finally {
      _tfliteModelDownloadProgress = null;
      notifyListeners();
    }
    return null;
  }

  Future<void> _initialize() async {
    try {
      // Anti-spoof models (optional). enableTFLite and
      // enableVideoReplayDetection use the same bundled model unless given
      // their own, so it is loaded and run only once for both.
      final customTflite = _config.tfliteModelPath != null || _config.tfliteModelUrl != null;
      final customReplay = _config.videoReplayModelPath != null || _config.videoReplayModelUrl != null;
      final bundled = (_config.enableTFLite && !customTflite) ||
              (_config.enableVideoReplayDetection && !customReplay)
          ? await _loadBundledSpoofModel()
          : null;
      if (_isDisposed) { bundled?.dispose(); return; }

      if (_config.enableTFLite) {
        _tflite = !customTflite ? bundled : await _loadSpoofModel(
          path: _config.tfliteModelPath,
          ensureModel: (onProgress) => TFLiteModelDownloader(
            modelUrl: _config.tfliteModelUrl!, onProgress: onProgress,
          ).ensureModel(),
          clearCache: () => TFLiteModelDownloader.clearCache(_config.tfliteModelUrl),
          create: (path) => TFLiteService(
              modelPath: path, inputSize: _config.tfliteInputSize ?? 128),
        );
        if (_tflite == null) {
          _tfliteWarning = 'Anti-spoof model could not be loaded — '
              'check the internet connection and restart';
        }
      }
      if (_config.enableVideoReplayDetection) {
        _videoReplay = !customReplay ? bundled : await _loadSpoofModel(
          path: _config.videoReplayModelPath,
          ensureModel: (onProgress) => VideoReplayModelDownloader(
            modelUrl: _config.videoReplayModelUrl!, onProgress: onProgress,
          ).ensureModel(),
          clearCache: () => VideoReplayModelDownloader.clearCache(_config.videoReplayModelUrl),
          create: (path) => TFLiteService(
            modelPath:      path,
            inputSize:      _config.videoReplayInputSize ?? 80,
            realClassIndex: VideoReplayModelDownloader.bundledRealClassIndex,
            cropScale:      1.4,
          ),
        );
      }
      if (_isDisposed) return;

      // FaceNet face identity — auto-downloads model on first run (optional).
      // Failure is isolated: a bad download or corrupted cache disables Face ID
      // for this session but does not block camera or liveness from starting.
      if (_config.enableFaceId) {
        try {
          _faceIdentity = FaceIdentityService(
            similarityThreshold:             _config.faceIdSimilarityThreshold,
            registrationDuplicateThreshold:  _config.registrationDuplicateThreshold,
            minEmbeddingQuality:             _config.minEmbeddingQuality,
            mode:                            _config.faceIdMode,
          );
          await _faceIdentity!.initialize(
            onModelDownloadProgress: (p) {
              _faceIdModelDownloadProgress = p;
              notifyListeners();
            },
          );
          if (_isDisposed) return;
          _faceIdModelDownloadProgress = null;
          notifyListeners();
        } catch (e) {
          debugPrint('[LivenessController] FaceId unavailable this session: $e');
          _faceIdentity?.dispose();
          _faceIdentity = null;
          _faceIdModelDownloadProgress = null;
        }
      }

      // YOLOv8n-face — opt-in alternative detector for the identity pipeline
      // only (see FaceDetectorBackend doc comment). Same isolation pattern as
      // FaceNet above: a failed download/load disables the yolov8 backend for
      // this session and identity silently falls back to ML Kit's own
      // landmarks rather than blocking the session.
      if (_config.enableFaceId && _config.faceDetectorBackend == FaceDetectorBackend.yolov8) {
        try {
          _yoloDetector = YoloFaceDetectorService();
          await _yoloDetector!.load(
            modelUrl: _config.yoloModelUrl,
            onProgress: (p) {
              _yoloModelDownloadProgress = p;
              notifyListeners();
            },
          );
          if (_isDisposed) return;
          _yoloModelDownloadProgress = null;
          notifyListeners();
        } catch (e) {
          debugPrint('[LivenessController] YOLOv8 face detector unavailable this session: $e');
          _yoloDetector?.dispose();
          _yoloDetector = null;
          _yoloModelDownloadProgress = null;
        }
      }

      // SCRFD-2.5G-KPS — same opt-in alternative detector role as YOLOv8
      // above (identity pipeline only), same isolation guarantee.
      if (_config.enableFaceId && _config.faceDetectorBackend == FaceDetectorBackend.scrfd) {
        try {
          _scrfdDetector = ScrfdFaceDetectorService();
          await _scrfdDetector!.load(
            modelUrl: _config.scrfdModelUrl,
            onProgress: (p) {
              _scrfdModelDownloadProgress = p;
              notifyListeners();
            },
          );
          if (_isDisposed) return;
          _scrfdModelDownloadProgress = null;
          notifyListeners();
        } catch (e) {
          debugPrint('[LivenessController] SCRFD face detector unavailable this session: $e');
          _scrfdDetector?.dispose();
          _scrfdDetector = null;
          _scrfdModelDownloadProgress = null;
        }
      }

      if (_isDisposed) return;

      _engine = LivenessEngine(
        requiredActions: _actions,
        config: _config,
        onActionCompleted: (_) => notifyListeners(),
        onStatusChanged:   (_) => notifyListeners(),
        onAllActionsCompleted: (r) => unawaited(_onEngineComplete(r)),
      );

      final camera = await _cameraService.getFrontCamera();
      if (camera == null) {
        _error = 'No front camera available';
        notifyListeners();
        return;
      }

      await _cameraService.initialize(
        camera: camera,
        config: _config,
        onFrame: (image) => _processFrame(image, camera),
      );

      if (_isDisposed) return;
      _isInitialized = true;
      notifyListeners();
    } catch (e) {
      debugPrint('[LivenessController] Camera initialization failed: $e');
      _error = 'Camera initialization failed: $e';
      notifyListeners();
    }
  }

  // ── Per-frame pipeline ──────────────────────────────────────────────────

  Future<void> _processFrame(
    CameraImage image,
    CameraDescription camera,
  ) async {
    if (_isDisposed || !_isInitialized) return;
    // Once the engine has completed, _onEngineComplete() may still be
    // asynchronously iterating _frontalFrames (computing embeddings per
    // frame). Frames arriving during that window must not mutate the same
    // list it's iterating, or Dart throws ConcurrentModificationError —
    // stop processing new frames as soon as the session is done.
    if (_engine?.isComplete ?? false) return;
    final session = _session;

    final result = await _faceDetector.processCameraImage(
      image,
      camera.sensorOrientation,
      camera.lensDirection,
      captureRawFrame: _config.enableFaceId || _config.enableTFLite ||
          _config.enableVideoReplayDetection || _config.enableBestFrontalCapture,
    );

    if (_isDisposed || session != _session) return;

    _currentFace  = result.faces.isNotEmpty ? result.faces.first : null;
    _lastQuality  = result.quality;
    if (result.rawFrame  != null) _lastRawFrame = result.rawFrame;
    if (result.meshData  != null) _lastMeshData = result.meshData;

    // Track the best (most-frontal) frame for LivenessResult.bestFrontalImageBytes,
    // and — when Face ID is on — collect frontal frames for identity, averaged
    // at session end for a stable embedding (single-frame embeddings are noisy).
    //
    // Runs BEFORE _engine.processFrame() below: when this frame completes the
    // last action, that call starts _onEngineComplete() synchronously, which
    // must already see this frame. Nothing in here awaits.
    if ((_config.enableFaceId || _config.enableBestFrontalCapture) &&
        _currentFace != null && result.rawFrame != null) {
      _collectFrontalFrame(result.rawFrame!, _currentFace!);
    }

    // Liveness action detection (blink/turn/smile/etc.) — must never be
    // delayed by an `await` (see CameraService._isProcessingFrame: it drops
    // new frames until this whole async function returns, so any await
    // above this line would throttle camera-frame delivery, and therefore
    // delay this call, to that await's round-trip rate — e.g. a missed fast
    // eye-closed→open blink transition). Nothing above this line awaits.
    _engine?.processFrame(result.faces, quality: result.quality, meshData: result.meshData);

    // Anti-spoof models run async; one at a time each, so frames don't queue up
    // when inference is slower than the camera.
    final rawForTflite  = result.rawFrame ?? _lastRawFrame;
    final faceForTflite = _currentFace;
    if (rawForTflite != null && faceForTflite != null) {
      _runSpoofModels(rawForTflite, faceForTflite);
    }

    // Anti-replay heuristics — computed every frame with a detected face.
    if (_config.enableVideoReplayDetection &&
        rawForTflite != null &&
        faceForTflite != null) {
      // Signal 1: temporal brightness variance (secondary — AEC can neutralise this)
      final b = _faceCropBrightness(rawForTflite, faceForTflite.boundingBox);
      _faceCropBrightnessHistory.add(b);
      if (_faceCropBrightnessHistory.length > 60) _faceCropBrightnessHistory.removeAt(0);
      if (_faceCropBrightnessHistory.length >= 10) {
        final v = _faceCropBrightnessVariance();
        _liveHeuristicScore = (v / 0.0005).clamp(0.0, 1.0);
        debugPrint('[VR-BRIGHT] brightVar=${v.toStringAsFixed(7)} score=${_liveHeuristicScore!.toStringAsFixed(3)}');
      }

      // Signal 2: spatial Laplacian variance (per-frame texture)
      // Real face: natural skin pores/wrinkles → high Laplacian variance.
      // Screen video: H.264 compression smooths micro-texture → low Laplacian variance.
      final lap = _faceCropLaplacianVariance(rawForTflite, faceForTflite.boundingBox);
      _faceCropLaplacianHistory.add(lap);
      if (_faceCropLaplacianHistory.length > 60) _faceCropLaplacianHistory.removeAt(0);
      if (_faceCropLaplacianHistory.isNotEmpty) {
        _liveLaplacianScore = _faceCropLaplacianHistory.reduce((a, b) => a + b) /
            _faceCropLaplacianHistory.length;
        debugPrint('[VR-LAP] lapVar=${_liveLaplacianScore!.toStringAsFixed(1)} '
            'score=${(_liveLaplacianScore! / 400.0).clamp(0.0, 1.0).toStringAsFixed(3)}');
      }

      // Signal 3: motion heterogeneity (AEC-invariant)
      // Tracks 9 face regions; CV of per-region temporal variances is high for
      // real faces (non-uniform motion) and low when AEC dominates (screen replay).
      _updateRegionBrightness(rawForTflite, faceForTflite.boundingBox);
      final het = _motionHeterogeneityScore();
      if (het != null) {
        _liveHetScore = het;
        debugPrint('[VR-HET] het=${het.toStringAsFixed(5)} '
            'score=${(het / 0.05).clamp(0.0, 1.0).toStringAsFixed(3)}');
      }

      // Signal 4: ReplayAnalyzer — perceptual fingerprint + angular micro-jitter
      //           + motion direction entropy + blink consistency.
      final fingerprint = computeFaceFingerprint(
        rawForTflite,
        faceForTflite.boundingBox.left,
        faceForTflite.boundingBox.top,
        faceForTflite.boundingBox.right,
        faceForTflite.boundingBox.bottom,
      );
      _replayAnalyzer.addSnapshot(FrameSnapshot(
        fingerprint:   fingerprint,
        eulerYaw:      faceForTflite.headEulerAngleY,
        eulerPitch:    faceForTflite.headEulerAngleX,
        faceAreaRatio: faceForTflite.faceAreaRatio,
        leftEyeOpen:   faceForTflite.leftEyeOpenProbability,
        rightEyeOpen:  faceForTflite.rightEyeOpenProbability,
      ));
      _liveReplayScore = _replayAnalyzer.liveScore;

      // Signal 5: screen artifact detection (specular highlights, skin warmth, stability)
      final bbox = faceForTflite.boundingBox;
      final bboxRecord = (
        left:   bbox.left,
        top:    bbox.top,
        right:  bbox.right,
        bottom: bbox.bottom,
      );
      _screenDetector.processFrame(rawForTflite, bboxRecord);
      _liveScreenScore = _screenDetector.liveScore;

      // Signal 6: optical flow (block-MAD stasis + spatial variance)
      _flowAnalyzer.processFrame(rawForTflite, bboxRecord);
      _liveFlowScore = _flowAnalyzer.liveScore;
    }

    // Signal 7: face geometry — runs on every face-detected frame,
    // not just when enableVideoReplayDetection is set (geometry is always cheap).
    if (_currentFace != null) {
      _geoAnalyzer.processFrame(_currentFace!);
      _liveGeoScore = _geoAnalyzer.liveScore;
    }

    notifyListeners();
  }

  static double _frontality(FaceData face) =>
      face.headEulerAngleY.abs() + face.headEulerAngleX.abs();

  /// Remembers [raw] when it is the most frontal frame so far and, for Face ID,
  /// collects it (and runs the secondary detector on it) when frontal enough.
  void _collectFrontalFrame(RawFrameData raw, FaceData face) {
    final frontality = _frontality(face);
    if (frontality < _bestFrontalScore) {
      _bestFrontalScore = frontality;
      _bestFrontalFrame = raw;
      _bestFrontalFace  = face;
    }
    if (!_config.enableFaceId || frontality >= _frontalAngleLimit) return;

    // Only frames with both eyes: they give eye-aligned crops. Embeddings of
    // box-only crops are too noisy to average.
    final frame = _IdentityFrame.fromFace(raw, face);
    if (frame.hasEyes && _frontalFrames.length < _maxFrontalFrames) {
      _frontalFrames.add(frame);
    }
    if (_detectorFrames.length < _maxFrontalFrames && !_isSecondaryDetectorRunning) {
      _runSecondaryDetector(raw);
    }
  }

  /// Runs the selected secondary backend (yolov8/scrfd) on [raw]. Not awaited by
  /// the frame pipeline: CameraService drops frames until _processFrame returns,
  /// so waiting here would slow down liveness-action detection.
  void _runSecondaryDetector(RawFrameData raw) {
    final Future<List<_IdentityFaceBox>> call;
    if (_yoloDetector != null) {
      call = _yoloDetector!.detectFromRawFrame(
        imageBytes: raw.imageBytes,
        imageWidth: raw.imageWidth,
        imageHeight: raw.imageHeight,
        rotation: raw.sensorOrientation,
        confidenceThreshold: _config.yoloConfidenceThreshold,
        iouThreshold: _config.yoloIouThreshold,
      ).then((d) => d.map(_IdentityFaceBox.fromYolo).toList());
    } else if (_scrfdDetector != null) {
      call = _scrfdDetector!.detectFromRawFrame(
        imageBytes: raw.imageBytes,
        imageWidth: raw.imageWidth,
        imageHeight: raw.imageHeight,
        rotation: raw.sensorOrientation,
        confidenceThreshold: _config.scrfdConfidenceThreshold,
        iouThreshold: _config.scrfdIouThreshold,
      ).then((d) => d.map(_IdentityFaceBox.fromScrfd).toList());
    } else {
      return;
    }

    final session = _session;
    _isSecondaryDetectorRunning = true;
    _secondaryDetectorFuture = call.then((detections) {
      if (_isDisposed || session != _session) return;
      _isSecondaryDetectorRunning = false;
      _secondaryDetectorRunCount++;
      _lastSecondaryDetectionCount = detections.length;
      if (detections.isNotEmpty) {
        final best = detections.reduce((a, b) =>
            a.boundingBox.width * a.boundingBox.height >
            b.boundingBox.width * b.boundingBox.height ? a : b);
        if (best.hasEyes) {
          _detectorFrames.add(_IdentityFrame(
              raw, best.boundingBox, best.leftEye, best.rightEye));
        }
      }
      notifyListeners(); // the backend badge updates immediately
    });
    unawaited(_secondaryDetectorFuture!);
  }

  void _runSpoofModels(RawFrameData raw, FaceData face) {
    final session   = _session;
    final isFrontal = _frontality(face) < _frontalAngleLimit;

    Future<TFLiteResult?> run(TFLiteService model) => model.run(
          imageBytes:        raw.imageBytes,
          imageWidth:        raw.imageWidth,
          imageHeight:       raw.imageHeight,
          faceBoundingBox:   face.boundingBox,
          sensorOrientation: raw.sensorOrientation,
        );

    final shared = identical(_tflite, _videoReplay);
    if (_tflite != null && !_isTfliteRunning) {
      _isTfliteRunning = true;
      _tfliteFuture = run(_tflite!).then((r) {
        if (_isDisposed || session != _session) return;
        _isTfliteRunning = false;
        if (r != null) {
          _tfliteScores.add(r.realScore, isFrontal: isFrontal);
          if (shared) _videoReplayScores.add(r.realScore, isFrontal: isFrontal);
        }
        final warning = r != null
            ? null
            : 'TFLite inference failed — see console for [TFLiteService] error';
        if (warning != _tfliteWarning) {
          _tfliteWarning = warning;
          notifyListeners();
        }
      });
      unawaited(_tfliteFuture!);
    }
    if (_videoReplay != null && !shared && !_isVideoReplayRunning) {
      _isVideoReplayRunning = true;
      _videoReplayFuture = run(_videoReplay!).then((r) {
        if (_isDisposed || session != _session) return;
        _isVideoReplayRunning = false;
        if (r != null) _videoReplayScores.add(r.realScore, isFrontal: isFrontal);
      });
      unawaited(_videoReplayFuture!);
    }
  }

  // ── Session end ─────────────────────────────────────────────────────────

  Future<void> _onEngineComplete(LivenessResult result) async {
    final session = _session;
    bool isStale() => _isDisposed || session != _session;

    var finalResult = result;
    String? failure;
    try {
      (finalResult, failure) = await _evaluate(result, isStale);
    } catch (e) {
      debugPrint('[LivenessController] Could not complete the session: $e');
      failure = 'Verification could not be completed — please try again';
    }
    if (isStale()) return;

    _outcome = failure == null ? DetectionStatus.completed : DetectionStatus.failed;
    notifyListeners();
    if (failure == null) {
      onSuccess(finalResult);
    } else {
      onFailed(failure);
    }
  }

  /// Applies the model scores, Face ID and capture to the engine's [result].
  /// Returns the reason when the session must fail.
  Future<(LivenessResult, String?)> _evaluate(
    LivenessResult result, bool Function() isStale,
  ) async {
    var finalResult = result;

    // Wait for work still running on the last frames; without this a short
    // session could end without any score or detector result.
    await Future.wait([
      if (_isTfliteRunning && _tfliteFuture != null) _tfliteFuture!,
      if (_isVideoReplayRunning && _videoReplayFuture != null) _videoReplayFuture!,
      if (_isSecondaryDetectorRunning && _secondaryDetectorFuture != null)
        _secondaryDetectorFuture!,
    ]);
    if (isStale()) return (finalResult, null);

    // ── Multi-signal video-replay / presentation-attack detection ──────────
    // SOFT signals are averaged; HARD ones can each fail the session alone.
    //
    //  S1 – Spatial Laplacian variance (PRIMARY, AEC-immune)
    //       Measures per-frame skin micro-texture richness.
    //       Real face  → high (natural pores/wrinkles/highlights).
    //       Screen/print → low (H.264 compression smooths fine detail).
    //
    //  S2 – Temporal brightness variance (SECONDARY)
    //       Screen backlight is very stable; natural room light fluctuates.
    //       Camera AEC can partially neutralise this, so it is not the sole signal.
    //
    //  S4 – MiniFASNet model (HARD): median score of the recent frames.
    if (_config.enableVideoReplayDetection) {
      // S1 — Spatial Laplacian variance (texture richness per frame)
      final meanLap = _faceCropLaplacianHistory.isNotEmpty
          ? _faceCropLaplacianHistory.reduce((a, b) => a + b) / _faceCropLaplacianHistory.length
          : null;
      final lapScore = (meanLap != null && meanLap > 0)
          ? (meanLap / 400.0).clamp(0.0, 1.0)
          : null;

      // S2 — Temporal brightness variance
      final brightVar = _faceCropBrightnessVariance();
      final brightScore = (brightVar / 0.0005).clamp(0.0, 1.0);

      // S3 — Motion heterogeneity (AEC-invariant CV² of per-region variances)
      // Scale: CV² ≥ 0.05 → score 1.0 (real face); CV² < 0.01 → score < 0.2
      final hetCV2   = _motionHeterogeneityScore();
      final hetScore = hetCV2 != null ? (hetCV2 / 0.05).clamp(0.0, 1.0) : null;

      // S4 — anti-spoof model
      final modelScore = _videoReplayScores.value;

      // S5 — ReplayAnalyzer (perceptual fingerprint + micro-jitter + entropy + blink)
      final raResult = _replayAnalyzer.buildResult(threshold: _config.videoReplayThreshold);
      debugPrint('[VR-RA] ${raResult.details}');

      // S6 — Screen artifact (specular highlights + skin warmth + temporal stability)
      final screenScore = _screenDetector.liveScore;
      debugPrint('[VR-SCR] screen=${screenScore?.toStringAsFixed(3) ?? "n/a"}');

      // S7 — Optical flow (block-MAD stasis + spatial variance)
      final flowScore = _flowAnalyzer.liveScore;
      debugPrint('[VR-FLOW] flow=${flowScore?.toStringAsFixed(3) ?? "n/a"}');

      // S8 — Face geometry (eye symmetry, eye ratio, depth consistency, landmark velocity)
      final geoScore = _geoAnalyzer.liveScore;
      debugPrint('[VR-GEO] geo=${geoScore?.toStringAsFixed(3) ?? "n/a"}');

      // Combine — two-tier strategy to eliminate false positives on real humans:
      //
      //  SOFT signals (averaged): individually unreliable — stable LED room
      //   lighting keeps brightScore low for real humans; hetScore is low when
      //   the user holds still between actions.  Averaging prevents any single
      //   soft signal from vetoing the whole detection.
      //
      //  HARD signals (min): high-confidence discriminators that are almost
      //   never low for a real human — screenScore (skin warmth + no specular
      //   highlight matches a screen), flowScore (natural motion), geoScore
      //   (face geometry) and the model, which was trained for exactly this.
      //   A single hard-signal failure still vetoes.
      final softSignals = <double>[brightScore, raResult.overallScore];
      if (lapScore   != null) softSignals.add(lapScore);
      if (hetScore   != null) softSignals.add(hetScore);
      final softScore = softSignals.reduce((a, b) => a + b) / softSignals.length;

      double finalScore = softScore;
      if (screenScore != null) finalScore = min(finalScore, screenScore);
      if (flowScore   != null) finalScore = min(finalScore, flowScore);
      if (geoScore    != null) finalScore = min(finalScore, geoScore);
      if (modelScore  != null) finalScore = min(finalScore, modelScore);

      final isReplay = finalScore < _config.videoReplayThreshold;
      debugPrint('[LivenessController] VideoReplay — '
          'lap=${meanLap?.toStringAsFixed(1) ?? "n/a"}(${lapScore?.toStringAsFixed(2) ?? "n/a"}) '
          'bright=${brightVar.toStringAsFixed(6)}(${brightScore.toStringAsFixed(2)}) '
          'het=${hetCV2?.toStringAsFixed(5) ?? "n/a"}(${hetScore?.toStringAsFixed(2) ?? "n/a"}) '
          'model=${modelScore?.toStringAsFixed(3) ?? "n/a"} '
          'final=${finalScore.toStringAsFixed(3)} isReplay=$isReplay');

      finalResult = finalResult.withVideoReplayResult(finalScore, videoReplayDetected: isReplay);
    }

    // Attach TFLite score + deepfake flag to the result
    final tfliteScore = _tfliteScores.value;
    if (tfliteScore != null) {
      final isDeepfake = tfliteScore < _config.tfliteDeepfakeThreshold;
      finalResult = finalResult.withTfliteResult(
        tfliteScore,
        deepfakeDetected: isDeepfake,
      );
      if (isDeepfake) {
        debugPrint('[LivenessController] Deepfake flagged — tfliteScore=${tfliteScore.toStringAsFixed(3)} < threshold=${_config.tfliteDeepfakeThreshold}');
      }
    }

    // Attacks are rejected before Face ID, so a fake can neither be matched
    // nor registered.
    if (finalResult.videoReplayDetected) {
      final pct = (finalResult.videoReplayScore! * 100).toStringAsFixed(1);
      return (finalResult, 'Video replay attack detected ($pct% real)');
    }
    if (finalResult.deepfakeDetected) {
      final pct = (tfliteScore! * 100).toStringAsFixed(1);
      return (finalResult, 'Deepfake detected ($pct% real)');
    }
    if (!result.isSuccess) {
      return (finalResult, result.failureReason ?? 'Liveness check failed');
    }

    if (_config.enableFaceId) {
      final (withId, failure) = await _resolveFaceId(finalResult, isStale);
      if (failure != null || isStale()) return (withId, failure);
      finalResult = withId;
    }

    // Encode the best-frontal frame to JPEG for LivenessResult.bestFrontalImageBytes.
    // On a background isolate: converting and encoding a full-resolution frame
    // would otherwise block the UI just as the session ends.
    if (_config.enableBestFrontalCapture && _bestFrontalFrame != null) {
      // Best-effort: a capture failure must never prevent onSuccess firing.
      try {
        final jpeg = await encodeFrameToJpegInBackground(
          _bestFrontalFrame!,
          quality: _config.bestFrontalJpegQuality,
        );
        if (jpeg != null) finalResult = finalResult.withBestFrontalImage(jpeg);
      } catch (e) {
        debugPrint('[LivenessController] Best-frontal capture failed: $e');
      }
    }
    return (finalResult, null);
  }

  /// Frames for the identity embedding, best source first.
  List<_IdentityFrame> _identityFrames() {
    final frames = _detectorFrames.isEmpty
        ? List.of(_frontalFrames)
        : List.of(_detectorFrames);
    // A slow detector may deliver only one or two frames in a short session;
    // averaging needs a few more, so add frames located by ML Kit.
    for (final f in _frontalFrames) {
      if (frames.length >= _minFrontalFrames) break;
      if (!frames.any((x) => identical(x.raw, f.raw))) frames.add(f);
    }
    if (frames.isEmpty) {
      final raw  = _bestFrontalFrame ?? _lastRawFrame;
      final face = _bestFrontalFace  ?? _currentFace;
      if (raw != null && face != null) frames.add(_IdentityFrame.fromFace(raw, face));
    }
    return frames;
  }

  /// Matches or registers the face according to [LivenessConfig.faceIdMode].
  ///
  /// Login and enrolment sessions fail when the face could not be checked.
  /// Only [FaceIdMode.auto] succeeds without a face ID in that case.
  Future<(LivenessResult, String?)> _resolveFaceId(
    LivenessResult result, bool Function() isStale,
  ) async {
    final required = _config.faceIdMode != FaceIdMode.auto;
    final identity = _faceIdentity;
    if (identity == null || !identity.isReady) {
      return (result, required
          ? 'Face ID is not available — check the internet connection and try again'
          : null);
    }

    final frames = _identityFrames();
    debugPrint('[FaceId] frames=${frames.length} '
        '(detector=${_detectorFrames.length} mlkit=${_frontalFrames.length})  '
        'bestScore=${_bestFrontalScore.toStringAsFixed(1)}°');

    final embeddings = <List<double>>[];
    for (final f in frames) {
      final emb = await identity.computeEmbedding(
        imageBytes:        f.raw.imageBytes,
        imageWidth:        f.raw.imageWidth,
        imageHeight:       f.raw.imageHeight,
        faceBoundingBox:   f.box,
        sensorOrientation: f.raw.sensorOrientation,
        leftEyeX:          f.leftEye?.dx,
        leftEyeY:          f.leftEye?.dy,
        rightEyeX:         f.rightEye?.dx,
        rightEyeY:         f.rightEye?.dy,
      );
      if (isStale()) return (result, null);
      if (emb != null) embeddings.add(emb);
    }

    final match = await identity.identifyFromEmbeddings(embeddings);
    if (match == null) {
      return (result, required
          ? 'Your face could not be read clearly — face the camera in good light and try again'
          : null);
    }
    if (match.isNotFound) {
      debugPrint('[FaceId] Verification failed — face not found  '
          'bestSim=${match.similarity.toStringAsFixed(3)}');
      return (result, 'Face not matched — face the camera in good light and '
          'try again, or register first');
    }
    final withId = result.withFaceId(
      match.faceId ?? '',
      isNew: match.isNew,
      alreadyRegistered: match.isDuplicate,
      matchScore: match.similarity,
    );
    if (match.isDuplicate) {
      debugPrint('[FaceId] Registration blocked — duplicate face ${match.faceId}  '
          'sim=${match.similarity.toStringAsFixed(3)}');
      return (withId, 'Face already registered');
    }
    return (withId, null);
  }

  // ── Face-crop brightness heuristic ─────────────────────────────────────

  /// Computes the mean luminance of the face bounding box in the raw frame.
  /// Sparse sampling (every 8th pixel) keeps this fast on the main thread.
  double _faceCropBrightness(RawFrameData frame, Rect bbox) {
    final sampler = frame.sampler;
    final box = sampler.bufferBox(bbox.left, bbox.top, bbox.right, bbox.bottom);
    int sum = 0, count = 0;
    for (int y = box.top; y < box.bottom; y += 8) {
      for (int x = box.left; x < box.right; x += 8) {
        sum += sampler.lumaAt(x, y);
        count++;
      }
    }
    return (sum / count) / 255.0;
  }

  /// Temporal variance of face-crop brightness over the last N frames.
  double _faceCropBrightnessVariance() {
    final hist = _faceCropBrightnessHistory;
    if (hist.length < 10) return 1.0; // not enough samples — assume live
    final mean = hist.reduce((a, b) => a + b) / hist.length;
    final variance = hist.map((v) => (v - mean) * (v - mean)).reduce((a, b) => a + b) / hist.length;
    return variance;
  }

  /// Spatial Laplacian variance of the face crop — single-frame texture measure.
  ///
  /// Computes variance of 4-connected Laplacian responses, sampled every 4th pixel.
  /// This is immune to camera AEC because it measures relative pixel differences
  /// within one captured frame, not across frames.
  ///
  /// High value = texture-rich (real face skin pores / wrinkles / highlights).
  /// Low value  = smooth (H.264-compressed video on a screen, printed photo).
  double _faceCropLaplacianVariance(RawFrameData frame, Rect bbox) {
    final sampler = frame.sampler;
    final box = sampler.bufferBox(bbox.left, bbox.top, bbox.right, bbox.bottom);
    final right = box.right - 1, bottom = box.bottom - 1;

    double sumSq = 0.0, sum = 0.0;
    int count = 0;
    for (int y = box.top + 1; y < bottom; y += 4) {
      for (int x = box.left + 1; x < right; x += 4) {
        final lap = (sampler.lumaAt(x, y) * 4
            - sampler.lumaAt(x - 1, y) - sampler.lumaAt(x + 1, y)
            - sampler.lumaAt(x, y - 1) - sampler.lumaAt(x, y + 1)).toDouble();
        sum   += lap;
        sumSq += lap * lap;
        count++;
      }
    }
    if (count < 5) return 0.0;
    final mean = sum / count;
    return sumSq / count - mean * mean; // Var = E[x²] − E[x]²
  }

  // ── Motion-heterogeneity tracker ────────────────────────────────────────

  /// Samples mean luma for each of the 9 face-crop grid regions this frame.
  void _updateRegionBrightness(RawFrameData frame, Rect bbox) {
    final sampler = frame.sampler;
    final box = sampler.bufferBox(bbox.left, bbox.top, bbox.right, bbox.bottom);
    final bw = box.right - box.left, bh = box.bottom - box.top;

    for (int gy = 0; gy < _hetGridSize; gy++) {
      for (int gx = 0; gx < _hetGridSize; gx++) {
        final y1 = box.top  + bh * (gy + 1) ~/ _hetGridSize;
        final x1 = box.left + bw * (gx + 1) ~/ _hetGridSize;
        int sum = 0, count = 0;
        for (int y = box.top + bh * gy ~/ _hetGridSize; y < y1; y += 6) {
          for (int x = box.left + bw * gx ~/ _hetGridSize; x < x1; x += 6) {
            sum += sampler.lumaAt(x, y);
            count++;
          }
        }
        final hist = _hetHistory[gy * _hetGridSize + gx];
        hist.add(count > 0 ? (sum / count) / 255.0 : 0.5);
        if (hist.length > 60) hist.removeAt(0);
      }
    }
  }

  /// Spatial CV² of per-region temporal variances — AEC-invariant.
  ///
  /// Returns null when any region has fewer than 10 samples.
  /// High value = heterogeneous motion = likely real face.
  /// Low value  = uniform motion (AEC dominance) = likely screen replay.
  double? _motionHeterogeneityScore() {
    if (_hetHistory.any((h) => h.length < 10)) return null;

    // Per-region temporal variance
    final vars = <double>[];
    for (final hist in _hetHistory) {
      final mean = hist.reduce((a, b) => a + b) / hist.length;
      final v    = hist.map((x) => (x - mean) * (x - mean))
                       .reduce((a, b) => a + b) / hist.length;
      vars.add(v);
    }

    final meanV = vars.reduce((a, b) => a + b) / vars.length;
    if (meanV < 1e-9) return 0.0; // all regions perfectly still

    // Spatial variance of temporal variances
    final spatialVar = vars.map((v) => (v - meanV) * (v - meanV))
                           .reduce((a, b) => a + b) / vars.length;

    // CV² = spatial_var / meanV² — invariant to AEC gain changes
    return spatialVar / (meanV * meanV);
  }

  // ── Reset / Dispose ─────────────────────────────────────────────────────

  Future<void> reset() async {
    if (!_isInitialized) return;
    _session++;
    _outcome = null;
    _engine?.reset(_actions);
    _currentFace                 = null;
    _lastQuality                 = null;
    _lastRawFrame                = null;
    _lastMeshData                = null;
    _frontalFrames.clear();
    _detectorFrames.clear();
    _bestFrontalFrame            = null;
    _bestFrontalFace             = null;
    _bestFrontalScore            = double.infinity;
    _yoloModelDownloadProgress   = null;
    _scrfdModelDownloadProgress  = null;
    _isSecondaryDetectorRunning  = false;
    _secondaryDetectorFuture     = null;
    _secondaryDetectorRunCount   = 0;
    _lastSecondaryDetectionCount = null;
    _tfliteScores.reset();
    _isTfliteRunning             = false;
    _tfliteFuture                = null;
    _tfliteModelDownloadProgress = null;
    _videoReplayScores.reset();
    _isVideoReplayRunning        = false;
    _videoReplayFuture           = null;
    _faceCropBrightnessHistory.clear();
    _faceCropLaplacianHistory.clear();
    for (final h in _hetHistory) { h.clear(); }
    _replayAnalyzer.reset();
    _screenDetector.reset();
    _flowAnalyzer.reset();
    _geoAnalyzer.reset();
    _liveHeuristicScore = null;
    _liveLaplacianScore = null;
    _liveHetScore       = null;
    _liveReplayScore    = null;
    _liveScreenScore    = null;
    _liveFlowScore      = null;
    _liveGeoScore       = null;
    notifyListeners();
  }

  /// Clear all stored face embeddings on this device (e.g. on user logout).
  Future<void> clearFaceIdentities() async {
    await _faceIdentity?.clearAllFaces();
  }

  /// Ignored after [dispose], so work finishing late cannot throw.
  @override
  void notifyListeners() {
    if (!_isDisposed) super.notifyListeners();
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    super.dispose();
    await _cameraService.dispose();
    await _faceDetector.dispose();
    _releaseModels();
  }
}
