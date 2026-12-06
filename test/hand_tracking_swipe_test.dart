import 'package:flutter_test/flutter_test.dart';
import 'package:pagelit/services/hand_tracking/clutch_swipe_recognizer.dart';
import 'package:pagelit/services/hand_tracking/hand_pose_recognizer.dart';
import 'package:pagelit/services/hand_tracking/hand_tracking_models.dart';
import 'package:pagelit/services/hand_tracking/hand_tracking_prefs.dart';
import 'package:pagelit/services/hand_tracking/hand_tracking_service.dart';
import 'package:pagelit/services/presentation_parser.dart';
import 'package:pagelit/services/session/document_session_controller.dart';

/// Builds a synthetic 21-point open palm centered at (cx, cy) in normalized
/// mirrored camera coordinates (`0..1`).
List<double> _openPalmLandmarks(double cx, double cy, {double scale = 0.08}) {
  // 0: wrist, 1..4: thumb, 5..8: index, 9..12: middle, 13..16: ring, 17..20: pinky
  final pts = <List<double>>[
    [cx, cy + scale * 0.6], // 0 wrist
    [cx - scale * 0.35, cy + scale * 0.4], // 1 thumb cmc
    [cx - scale * 0.55, cy + scale * 0.2], // 2 thumb mcp
    [cx - scale * 0.75, cy + scale * 0.0], // 3 thumb ip
    [cx - scale * 0.92, cy - scale * 0.15], // 4 thumb tip
    [cx - scale * 0.35, cy - scale * 0.05], // 5 index mcp
    [cx - scale * 0.38, cy - scale * 0.40], // 6 index pip
    [cx - scale * 0.40, cy - scale * 0.65], // 7 index dip
    [cx - scale * 0.42, cy - scale * 0.90], // 8 index tip
    [cx - scale * 0.05, cy - scale * 0.10], // 9 middle mcp
    [cx - scale * 0.05, cy - scale * 0.48], // 10 middle pip
    [cx - scale * 0.05, cy - scale * 0.75], // 11 middle dip
    [cx - scale * 0.05, cy - scale * 1.00], // 12 middle tip
    [cx + scale * 0.22, cy - scale * 0.05], // 13 ring mcp
    [cx + scale * 0.24, cy - scale * 0.42], // 14 ring pip
    [cx + scale * 0.26, cy - scale * 0.68], // 15 ring dip
    [cx + scale * 0.28, cy - scale * 0.90], // 16 ring tip
    [cx + scale * 0.45, cy + scale * 0.05], // 17 pinky mcp
    [cx + scale * 0.50, cy - scale * 0.28], // 18 pinky pip
    [cx + scale * 0.54, cy - scale * 0.50], // 19 pinky dip
    [cx + scale * 0.58, cy - scale * 0.72], // 20 pinky tip
  ];
  return [for (final p in pts) ...p];
}

Map<Object?, Object?> _rawSample({
  required int tsMs,
  required double palmX,
  required double palmY,
  bool openPalm = true,
}) {
  return <Object?, Object?>{
    'timestampMs': tsMs,
    'personDetected': true,
    'usingGpu': true,
    'fps': 30.0,
    'torsoScale': 0.24,
    'lShoulder': [0.40, 0.35],
    'rShoulder': [0.60, 0.35],
    'lElbow': [0.35, 0.52],
    'rElbow': [0.65, 0.52],
    'lWrist': [palmX, palmY],
    'rWrist': [0.65, 0.75],
    'palm': [palmX, palmY],
    if (openPalm) 'handLandmarks': _openPalmLandmarks(palmX, palmY),
  };
}

void main() {
  test('ClutchSwipeRecognizer arms on open palm and triggers next/prev swipes', () {
    final rec = ClutchSwipeRecognizer();
    int ts = 1000;

    // Hold open palm steady at x=0.55 for 240ms (8 frames @ 30fps) to arm
    HandTrackingFrame last = const HandTrackingFrame(phase: ClutchTrackingPhase.off);
    for (int i = 0; i < 8; i++) {
      ts += 33;
      last = rec.processRawSample(_rawSample(tsMs: ts, palmX: 0.55, palmY: 0.40));
    }
    expect(last.phase, ClutchTrackingPhase.armed);

    // Swipe left in mirrored camera view -> next slide
    String? triggered;
    for (final x in [0.50, 0.44, 0.37, 0.30]) {
      ts += 33;
      last = rec.processRawSample(_rawSample(tsMs: ts, palmX: x, palmY: 0.40));
      if (last.triggeredGesture != null) {
        triggered = last.triggeredGesture;
        break;
      }
    }
    expect(triggered, 'next');
    expect(last.phase, ClutchTrackingPhase.swipeNext);

    // Return stroke during cooldown must NOT trigger prev
    for (int i = 0; i < 10; i++) {
      ts += 33;
      final f = rec.processRawSample(
        _rawSample(tsMs: ts, palmX: 0.30 + i * 0.025, palmY: 0.40),
      );
      expect(f.triggeredGesture, isNull);
    }

    // Settle & re-arm at x=0.40, then swipe right -> prev slide
    for (int i = 0; i < 20; i++) {
      ts += 33;
      last = rec.processRawSample(_rawSample(tsMs: ts, palmX: 0.40, palmY: 0.40));
    }
    expect(last.phase, ClutchTrackingPhase.armed);

    triggered = null;
    for (final x in [0.46, 0.53, 0.60, 0.67]) {
      ts += 33;
      last = rec.processRawSample(_rawSample(tsMs: ts, palmX: x, palmY: 0.40));
      if (last.triggeredGesture != null) {
        triggered = last.triggeredGesture;
        break;
      }
    }
    expect(triggered, 'prev');
    expect(last.phase, ClutchTrackingPhase.swipePrev);
  });

  test('WindowsHandTrackingService advances and rewinds DocumentSessionController slides', () {
    const deck = PresentationDeck(
      slides: [
        PresentationSlide(
          slideNumber: 1,
          title: 'Slide 1',
          bulletPoints: [],
          images: [],
        ),
        PresentationSlide(
          slideNumber: 2,
          title: 'Slide 2',
          bulletPoints: [],
          images: [],
        ),
        PresentationSlide(
          slideNumber: 3,
          title: 'Slide 3',
          bulletPoints: [],
          images: [],
        ),
      ],
    );
    final session = DocumentSessionController.forPresentation(
      deck: deck,
      filePath: 'test.pptx',
      title: 'Test Deck',
      startTimerImmediately: false,
    );
    final service = WindowsHandTrackingService();
    HandTrackingPrefs.trackingMode.value = HandTrackingMode.swipe;
    addTearDown(() => HandTrackingPrefs.trackingMode.value = HandTrackingMode.pose);
    session.registerInputSource(service);

    expect(session.value.currentIndex, 0);

    int ts = 2000;
    for (int i = 0; i < 8; i++) {
      ts += 33;
      service.debugProcessRawSample(_rawSample(tsMs: ts, palmX: 0.55, palmY: 0.40));
    }
    for (final x in [0.49, 0.42, 0.34, 0.26]) {
      ts += 33;
      service.debugProcessRawSample(_rawSample(tsMs: ts, palmX: x, palmY: 0.40));
    }
    expect(session.value.currentIndex, 1);

    // Wait out cooldown + re-arm, then swipe right to go back to slide 0
    for (int i = 0; i < 28; i++) {
      ts += 33;
      service.debugProcessRawSample(_rawSample(tsMs: ts, palmX: 0.40, palmY: 0.40));
    }
    for (final x in [0.47, 0.55, 0.63, 0.71]) {
      ts += 33;
      service.debugProcessRawSample(_rawSample(tsMs: ts, palmX: x, palmY: 0.40));
    }
    expect(session.value.currentIndex, 0);

    session.unregisterInputSource(service);
    session.dispose();
  });

  test('ClutchSwipeRecognizer triggers on direct hand slide without pre-hold and at desk distance', () {
    final rec = ClutchSwipeRecognizer();
    int ts = 5000;

    // Simulate desk distance (shoulders out of frame) and immediate horizontal slide without holding still
    String? triggered;
    for (final x in [0.65, 0.56, 0.47, 0.38, 0.29]) {
      ts += 33;
      final frame = rec.processRawSample(<Object?, Object?>{
        'timestampMs': ts,
        'personDetected': true,
        'fps': 30.0,
        'torsoScale': 0.35,
        'lWrist': [x, 0.48],
        'palm': [x, 0.48],
      });
      if (frame.triggeredGesture != null) {
        triggered = frame.triggeredGesture;
        break;
      }
    }
    expect(triggered, 'next');
  });

  test('selectDefaultCameraIndex skips IR/virtual cameras and respects preferredId', () {
    const cams = [
      CameraDeviceInfo(index: 0, id: 'ir_0', name: 'Integrated IR Camera'),
      CameraDeviceInfo(index: 1, id: 'obs_1', name: 'OBS Virtual Camera'),
      CameraDeviceInfo(index: 2, id: 'rgb_2', name: 'HD User Facing Webcam'),
    ];

    expect(WindowsHandTrackingService.selectDefaultCameraIndex(cams), 2);
    expect(
      WindowsHandTrackingService.selectDefaultCameraIndex(
        cams,
        preferredId: 'obs_1',
      ),
      1,
    );
    expect(
      WindowsHandTrackingService.selectDefaultCameraIndex(
        cams,
        preferredId: 'missing_cam',
      ),
      2,
    );
    expect(
      WindowsHandTrackingService.selectDefaultCameraIndex(const [
      CameraDeviceInfo(index: 0, id: 'ir_only', name: 'Windows Hello IR'),
      ]),
      0,
    );
  });

  test('ClutchSwipeRecognizer does not misfire on wind-up or vertical movement', () {
    final rec = ClutchSwipeRecognizer();
    int ts = 8000;

    // 1-frame quick move left to wind up, then steady, then slide right -> must only fire 'prev'
    final triggered = <String>[];
    for (final pt in [
      const [0.55, 0.45],
      const [0.40, 0.45], // 1-frame wind-up left
      const [0.40, 0.45], // pause
      const [0.40, 0.45],
      const [0.40, 0.45],
      const [0.48, 0.45], // real swipe right
      const [0.56, 0.45],
      const [0.64, 0.45],
      const [0.72, 0.45],
    ]) {
      ts += 33;
      final frame = rec.processRawSample(<Object?, Object?>{
        'timestampMs': ts,
        'personDetected': true,
        'torsoScale': 0.25,
        'lWrist': pt,
        'palm': pt,
      });
      if (frame.triggeredGesture != null) {
        triggered.add(frame.triggeredGesture!);
      }
    }
    expect(triggered, ['prev']);
  });

  test('HandPoseRecognizer triggers next on open palm, prev on peace, and requires release', () {
    List<double> peaceLandmarks(double cx, double cy, {double scale = 0.08}) {
      final pts = <List<double>>[
        [cx, cy + scale * 0.6], // 0 wrist
        [cx - scale * 0.25, cy + scale * 0.4], // 1 thumb
        [cx - scale * 0.30, cy + scale * 0.2], // 2
        [cx - scale * 0.20, cy + scale * 0.1], // 3
        [cx - scale * 0.10, cy + scale * 0.15], // 4 thumb tucked
        [cx - scale * 0.35, cy - scale * 0.05], // 5 index mcp
        [cx - scale * 0.38, cy - scale * 0.40], // 6
        [cx - scale * 0.40, cy - scale * 0.65], // 7
        [cx - scale * 0.42, cy - scale * 0.90], // 8 index tip extended
        [cx - scale * 0.05, cy - scale * 0.10], // 9 middle mcp
        [cx - scale * 0.05, cy - scale * 0.48], // 10
        [cx - scale * 0.05, cy - scale * 0.75], // 11
        [cx - scale * 0.05, cy - scale * 1.00], // 12 middle tip extended
        [cx + scale * 0.22, cy - scale * 0.05], // 13 ring mcp
        [cx + scale * 0.22, cy + scale * 0.02], // 14
        [cx + scale * 0.22, cy + scale * 0.10], // 15
        [cx + scale * 0.22, cy + scale * 0.20], // 16 ring curled
        [cx + scale * 0.45, cy + scale * 0.05], // 17 pinky mcp
        [cx + scale * 0.45, cy + scale * 0.12], // 18
        [cx + scale * 0.45, cy + scale * 0.18], // 19
        [cx + scale * 0.45, cy + scale * 0.25], // 20 pinky curled
      ];
      return [for (final p in pts) ...p];
    }

    List<double> fistLandmarks(double cx, double cy, {double scale = 0.08}) {
      final pts = <List<double>>[
        [cx, cy + scale * 0.6],
        [cx - scale * 0.2, cy + scale * 0.4],
        [cx - scale * 0.25, cy + scale * 0.2],
        [cx - scale * 0.15, cy + scale * 0.15],
        [cx - scale * 0.10, cy + scale * 0.20],
      ];
      for (final xo in [-0.35, -0.05, 0.22, 0.45]) {
        pts.add([cx + scale * xo, cy - scale * 0.05]);
        pts.add([cx + scale * xo, cy + scale * 0.05]);
        pts.add([cx + scale * xo, cy + scale * 0.15]);
        pts.add([cx + scale * xo, cy + scale * 0.25]);
      }
      return [for (final p in pts) ...p];
    }

    final poseRec = HandPoseRecognizer();
    int ts = 1000;

    // 1. Hold Open Palm for ~300ms -> fires 'next' once
    final openTriggers = <String>[];
    for (int i = 0; i < 20; i++) {
      ts += 40;
      final f = poseRec.processRawSample(_rawSample(tsMs: ts, palmX: 0.5, palmY: 0.45));
      if (f.triggeredGesture != null) openTriggers.add(f.triggeredGesture!);
    }
    expect(openTriggers, ['next']); // Must NOT double-trigger while still holding

    // 2. Release with a closed fist (neutral) for a couple frames -> resets cleanly
    for (int i = 0; i < 4; i++) {
      ts += 40;
      final f = poseRec.processRawSample(<Object?, Object?>{
        'timestampMs': ts,
        'personDetected': true,
        'palm': [0.5, 0.45],
        'handLandmarks': fistLandmarks(0.5, 0.45),
      });
      expect(f.triggeredGesture, isNull);
    }

    // 3. Hold Peace (2 fingers) for ~300ms -> fires 'prev' once
    final peaceTriggers = <String>[];
    for (int i = 0; i < 12; i++) {
      ts += 40;
      final f = poseRec.processRawSample(<Object?, Object?>{
        'timestampMs': ts,
        'personDetected': true,
        'palm': [0.5, 0.45],
        'handLandmarks': peaceLandmarks(0.5, 0.45),
      });
      if (f.triggeredGesture != null) peaceTriggers.add(f.triggeredGesture!);
    }
    expect(peaceTriggers, ['prev']);
  });
}
