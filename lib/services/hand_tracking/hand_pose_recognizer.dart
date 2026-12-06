import 'dart:math';
import 'dart:ui';

import 'hand_tracking_models.dart';

/// Static pose recognizer using the 21 MediaPipe hand landmarks:
/// - Open Palm (4–5 fingers extended) held briefly -> Next Slide
/// - Peace / Victory (2 fingers: index + middle extended) held briefly -> Previous Slide
/// - Fist / Neutral / Hand lowered -> Safe neutral state (no trigger)
///
/// Requires releasing the pose after triggering so holding slightly too long
/// never double-skips slides.
class HandPoseRecognizer {
  static const int _baseHoldMs = 260;
  static const int _dropoutGraceMs = 220;
  static const int _cooldownMinMs = 500;
  static const int _releaseNoHandMs = 180;
  static const int _flashHoldMs = 320;

  int? _lastTimestampMs;
  DetectedHandPose _activePose = DetectedHandPose.none;
  double _holdAccumMs = 0.0;
  int _lastPoseSeenMs = 0;
  int _lastLandmarkTsMs = 0;
  int _cooldownUntilMs = 0;
  int _flashUntilMs = 0;
  ClutchTrackingPhase _flashPhase = ClutchTrackingPhase.swipeNext;
  DetectedHandPose _flashPose = DetectedHandPose.openPalm;
  bool _waitingForRelease = false;

  void reset() {
    _lastTimestampMs = null;
    _activePose = DetectedHandPose.none;
    _holdAccumMs = 0.0;
    _lastPoseSeenMs = 0;
    _lastLandmarkTsMs = 0;
    _cooldownUntilMs = 0;
    _flashUntilMs = 0;
    _waitingForRelease = false;
  }

  static Offset? _pt(Object? raw) {
    if (raw is List && raw.length >= 2) {
      final x = (raw[0] as num?)?.toDouble();
      final y = (raw[1] as num?)?.toDouble();
      if (x != null && y != null) return Offset(x, y);
    }
    return null;
  }

  /// Evaluates 21 normalized hand landmarks into [DetectedHandPose].
  static ({int extendedCount, DetectedHandPose pose}) evaluateHandPose(
    List<Offset> lm,
  ) {
    if (lm.length < 21) {
      return (extendedCount: 0, pose: DetectedHandPose.none);
    }
    final wrist = lm[0];
    int extended = 0;

    final thumbSpan = (lm[4] - lm[17]).distance;
    final thumbBaseSpan = (lm[2] - lm[17]).distance;
    if (thumbBaseSpan > 1e-4 && thumbSpan > 1.14 * thumbBaseSpan) {
      extended++;
    }

    const fingerRoots = [5, 9, 13, 17];
    final fingerExtended = List<bool>.filled(4, false);
    for (int i = 0; i < 4; i++) {
      final mcpIdx = fingerRoots[i];
      final mcp = lm[mcpIdx];
      final pip = lm[mcpIdx + 1];
      final tip = lm[mcpIdx + 3];
      final dTip = (tip - wrist).distance;
      final dPip = (pip - wrist).distance;
      final dMcp = (mcp - wrist).distance;
      if (dMcp > 1e-4 && dTip > 1.12 * dPip && dTip > 1.28 * dMcp) {
        fingerExtended[i] = true;
        extended++;
      }
    }

    final palmWidth = (lm[5] - lm[17]).distance;
    final palmLen = max(1e-4, (lm[9] - wrist).distance);
    final palmAspect = palmWidth / palmLen;

    final indexExt = fingerExtended[0];
    final middleExt = fingerExtended[1];
    final ringExt = fingerExtended[2];
    final pinkyExt = fingerExtended[3];

    if (indexExt &&
        middleExt &&
        (ringExt || pinkyExt) &&
        extended >= 3 &&
        palmAspect >= 0.30) {
      return (extendedCount: extended, pose: DetectedHandPose.openPalm);
    }

    if (indexExt && middleExt && !ringExt && !pinkyExt) {
      return (extendedCount: extended, pose: DetectedHandPose.peace);
    }

    return (extendedCount: extended, pose: DetectedHandPose.none);
  }

  HandTrackingFrame processRawSample(
    Map<Object?, Object?> raw, {
    double sensitivity = 1.0,
    bool invertSwipe = false,
  }) {
    final nowMs = (raw['timestampMs'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch;
    final dtMs = _lastTimestampMs == null
        ? 33
        : (nowMs - _lastTimestampMs!).clamp(5, 220);
    _lastTimestampMs = nowMs;

    final personDetected = (raw['personDetected'] as bool?) ?? false;
    final fps = (raw['fps'] as num?)?.toDouble() ?? 0.0;
    final usingGpu = (raw['usingGpu'] as bool?) ?? false;
    final frameAspectRatio =
        (raw['frameAspectRatio'] as num?)?.toDouble() ?? (16.0 / 9.0);

    final lSh = _pt(raw['lShoulder']);
    final rSh = _pt(raw['rShoulder']);
    final lEl = _pt(raw['lElbow']);
    final rEl = _pt(raw['rElbow']);
    final lWr = _pt(raw['lWrist']);
    final rWr = _pt(raw['rWrist']);
    final rawPalm = _pt(raw['palm']);

    final landmarks = <Offset>[];
    final lmRaw = raw['handLandmarks'] as List?;
    if (lmRaw != null) {
      for (int i = 0; i + 1 < lmRaw.length; i += 2) {
        final x = (lmRaw[i] as num?)?.toDouble();
        final y = (lmRaw[i + 1] as num?)?.toDouble();
        if (x != null && y != null) landmarks.add(Offset(x, y));
      }
    }

    final hasHandData = landmarks.length >= 21;
    final eval = evaluateHandPose(landmarks);
    final nativeOpenScore = (raw['openPalmScore'] as num?)?.toDouble() ?? 0.0;
    DetectedHandPose rawPose = eval.pose;
    if (rawPose == DetectedHandPose.none && nativeOpenScore >= 0.65) {
      rawPose = DetectedHandPose.openPalm;
    }
    final extendedFingers = eval.extendedCount > 0
        ? eval.extendedCount
        : (rawPose == DetectedHandPose.openPalm ? 5 : 0);

    if (hasHandData) {
      _lastLandmarkTsMs = nowMs;
    }

    final hasAnyBody = personDetected &&
        (lSh != null ||
            rSh != null ||
            lWr != null ||
            rWr != null ||
            rawPalm != null ||
            hasHandData);

    if (!hasAnyBody) {
      if ((nowMs - _lastPoseSeenMs) >= _releaseNoHandMs) {
        _waitingForRelease = false;
      }
      if ((nowMs - _lastPoseSeenMs) >= _dropoutGraceMs) {
        _activePose = DetectedHandPose.none;
        _holdAccumMs = 0.0;
      }
      if (nowMs < _flashUntilMs) {
        return HandTrackingFrame(
          phase: _flashPhase,
          armProgress: 1.0,
          fps: fps,
          usingGpu: usingGpu,
          frameAspectRatio: frameAspectRatio,
          detectedPose: _flashPose,
        );
      }
      return HandTrackingFrame(
        phase: ClutchTrackingPhase.noPerson,
        fps: fps,
        usingGpu: usingGpu,
        frameAspectRatio: frameAspectRatio,
      );
    }

    // Distance estimate
    double estMeters = 1.5;
    if (lSh != null && rSh != null) {
      final span = (lSh - rSh).distance;
      if (span > 0.03) {
        estMeters = (0.31 / span).clamp(0.6, 5.0);
      }
    }

    final palmPos = rawPalm ?? lWr ?? rWr;

    if (nowMs < _flashUntilMs) {
      return HandTrackingFrame(
        phase: _flashPhase,
        armProgress: 1.0,
        estimatedDistanceMeters: estMeters,
        fps: fps,
        usingGpu: usingGpu,
        frameAspectRatio: frameAspectRatio,
        palmPositionNorm: palmPos,
        leftShoulderNorm: lSh,
        rightShoulderNorm: rSh,
        leftElbowNorm: lEl,
        rightElbowNorm: rEl,
        leftWristNorm: lWr,
        rightWristNorm: rWr,
        handLandmarksNorm: landmarks,
        extendedFingers: extendedFingers,
        detectedPose: _flashPose,
      );
    }

    // Post-trigger cooldown: wait for cooldown AND for user to release the pose
    if (_waitingForRelease) {
      final releasedByNeutral =
          hasHandData && rawPose == DetectedHandPose.none;
      final releasedByNoHand =
          !hasHandData && (nowMs - _lastLandmarkTsMs) >= _releaseNoHandMs;
      if (releasedByNeutral || releasedByNoHand) {
        _waitingForRelease = false;
      }
    }

    if (nowMs < _cooldownUntilMs || _waitingForRelease) {
      return HandTrackingFrame(
        phase: ClutchTrackingPhase.cooldown,
        estimatedDistanceMeters: estMeters,
        fps: fps,
        usingGpu: usingGpu,
        frameAspectRatio: frameAspectRatio,
        palmPositionNorm: palmPos,
        leftShoulderNorm: lSh,
        rightShoulderNorm: rSh,
        leftElbowNorm: lEl,
        rightElbowNorm: rEl,
        leftWristNorm: lWr,
        rightWristNorm: rWr,
        handLandmarksNorm: landmarks,
        extendedFingers: extendedFingers,
        detectedPose: rawPose,
        statusMessage: _waitingForRelease ? 'Lower hand to reset' : null,
      );
    }

    // Accumulate static pose hold with dropout grace for alternating frames
    if (rawPose != DetectedHandPose.none) {
      _lastPoseSeenMs = nowMs;
      if (_activePose == rawPose) {
        _holdAccumMs += dtMs;
      } else {
        _activePose = rawPose;
        _holdAccumMs = dtMs.toDouble();
      }
    } else if (hasHandData) {
      // Landmarks present and clearly NOT openPalm or peace -> decay quickly
      _holdAccumMs = max(0.0, _holdAccumMs - dtMs * 2.2);
      if (_holdAccumMs <= 10.0) {
        _activePose = DetectedHandPose.none;
      }
    } else if ((nowMs - _lastPoseSeenMs) > _dropoutGraceMs) {
      _holdAccumMs = 0.0;
      _activePose = DetectedHandPose.none;
    }

    final holdRequiredMs =
        (_baseHoldMs / sensitivity.clamp(0.7, 1.4)).clamp(150.0, 420.0);
    final progress = (_holdAccumMs / holdRequiredMs).clamp(0.0, 1.0);

    if (_activePose != DetectedHandPose.none && _holdAccumMs >= holdRequiredMs) {
      final isOpenPalm = _activePose == DetectedHandPose.openPalm;
      final isNext = invertSwipe ? !isOpenPalm : isOpenPalm;
      final triggered = isNext ? 'next' : 'prev';

      _flashPose = _activePose;
      _flashPhase = isNext
          ? ClutchTrackingPhase.swipeNext
          : ClutchTrackingPhase.swipePrev;
      _flashUntilMs = nowMs + _flashHoldMs;
      _cooldownUntilMs = nowMs + _cooldownMinMs;
      _waitingForRelease = true;
      _holdAccumMs = 0.0;
      _activePose = DetectedHandPose.none;

      return HandTrackingFrame(
        phase: _flashPhase,
        armProgress: 1.0,
        estimatedDistanceMeters: estMeters,
        fps: fps,
        usingGpu: usingGpu,
        frameAspectRatio: frameAspectRatio,
        palmPositionNorm: palmPos,
        leftShoulderNorm: lSh,
        rightShoulderNorm: rSh,
        leftElbowNorm: lEl,
        rightElbowNorm: rEl,
        leftWristNorm: lWr,
        rightWristNorm: rWr,
        handLandmarksNorm: landmarks,
        extendedFingers: extendedFingers,
        detectedPose: _flashPose,
        triggeredGesture: triggered,
      );
    }

    final phase = _activePose != DetectedHandPose.none && _holdAccumMs > 0
        ? ClutchTrackingPhase.arming
        : ClutchTrackingPhase.personIdle;

    return HandTrackingFrame(
      phase: phase,
      armProgress: progress,
      estimatedDistanceMeters: estMeters,
      fps: fps,
      usingGpu: usingGpu,
      frameAspectRatio: frameAspectRatio,
      palmPositionNorm: palmPos,
      leftShoulderNorm: lSh,
      rightShoulderNorm: rSh,
      leftElbowNorm: lEl,
      rightElbowNorm: rEl,
      leftWristNorm: lWr,
      rightWristNorm: rWr,
      handLandmarksNorm: landmarks,
      extendedFingers: extendedFingers,
      detectedPose: _activePose,
    );
  }
}
