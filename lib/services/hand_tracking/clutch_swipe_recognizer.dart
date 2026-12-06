import 'dart:math';
import 'dart:ui';

import 'hand_tracking_models.dart';

/// 1-Euro adaptive low-pass filter (Casiez et al., CHI 2012) for jitter-free
/// 2–3m landmark smoothing with near-zero lag during rapid swipes.
class OneEuroFilter1D {
  OneEuroFilter1D({
    this.minCutoff = 1.4,
    this.beta = 0.045,
    this.dCutoff = 1.0,
  });

  final double minCutoff;
  final double beta;
  final double dCutoff;

  double? _prevX;
  double _prevDx = 0.0;

  void reset() {
    _prevX = null;
    _prevDx = 0.0;
  }

  double _alpha(double cutoff, double dt) {
    final tau = 1.0 / (2.0 * pi * cutoff);
    return 1.0 / (1.0 + tau / max(1e-4, dt));
  }

  double filter(double x, double dt) {
    if (_prevX == null || dt <= 0.0) {
      _prevX = x;
      _prevDx = 0.0;
      return x;
    }
    final rawDx = (x - _prevX!) / dt;
    final aD = _alpha(dCutoff, dt);
    final edx = aD * rawDx + (1.0 - aD) * _prevDx;
    _prevDx = edx;

    final cutoff = minCutoff + beta * edx.abs();
    final aX = _alpha(cutoff, dt);
    final hatX = aX * x + (1.0 - aX) * _prevX!;
    _prevX = hatX;
    return hatX;
  }
}

/// Deterministic, torso-normalized far-field (2–3m) gesture recognizer:
/// - Gates on Upper-Body Active Zone so resting/talking hands don't arm
/// - Requires steady Open-Palm facing camera (~180ms) to engage clutch
/// - Latches clutch against motion blur during fast horizontal air swipes
/// - Rejects return strokes during post-swipe cooldown
class ClutchSwipeRecognizer {
  static const int _armDurationMs = 100;
  static const int _armedTimeoutMs = 2800;
  static const int _motionBlurGraceMs = 550;
  static const int _cooldownMs = 820;
  static const int _flashHoldMs = 260;

  final OneEuroFilter1D _filterX = OneEuroFilter1D();
  final OneEuroFilter1D _filterY = OneEuroFilter1D();

  ClutchTrackingPhase _state = ClutchTrackingPhase.noPerson;
  int? _lastTimestampMs;
  double _armAccumMs = 0.0;
  int _armedSinceMs = 0;
  int _lastOpenPalmSeenMs = 0;
  int _cooldownUntilMs = 0;
  int _flashUntilMs = 0;
  ClutchTrackingPhase _flashPhase = ClutchTrackingPhase.swipeNext;

  double _anchorX = 0.5;
  double? _prevFilteredX;
  double? _prevFilteredY;
  double? _prevRawX;
  double _prevVxNorm = 0.0;
  double _fastSlideStartX = 0.5;
  int _fastSlideFrames = 0;
  int _lastSwipeSign = 0;

  void reset() {
    _filterX.reset();
    _filterY.reset();
    _state = ClutchTrackingPhase.noPerson;
    _lastTimestampMs = null;
    _armAccumMs = 0.0;
    _armedSinceMs = 0;
    _lastOpenPalmSeenMs = 0;
    _cooldownUntilMs = 0;
    _flashUntilMs = 0;
    _prevFilteredX = null;
    _prevFilteredY = null;
    _prevRawX = null;
    _prevVxNorm = 0.0;
    _fastSlideStartX = 0.5;
    _fastSlideFrames = 0;
    _lastSwipeSign = 0;
  }

  static Offset? _pt(Object? raw) {
    if (raw is List && raw.length >= 2) {
      final x = (raw[0] as num?)?.toDouble();
      final y = (raw[1] as num?)?.toDouble();
      if (x != null && y != null) return Offset(x, y);
    }
    return null;
  }

  /// Evaluates 21 normalized hand landmarks to count extended fingers and
  /// verify palm faces toward/away from camera rather than edge-on.
  static ({int extendedCount, bool isOpenPalm}) evaluateHandOpenPalm(
    List<Offset> lm,
  ) {
    if (lm.length < 21) {
      return (extendedCount: 0, isOpenPalm: false);
    }
    final wrist = lm[0];
    int extended = 0;

    // Thumb: tip (4) vs IP (3) and pinky MCP (17)
    final thumbSpan = (lm[4] - lm[17]).distance;
    final thumbBaseSpan = (lm[2] - lm[17]).distance;
    if (thumbBaseSpan > 1e-4 && thumbSpan > 1.14 * thumbBaseSpan) {
      extended++;
    }

    // Index (5..8), Middle (9..12), Ring (13..16), Pinky (17..20)
    const fingerRoots = [5, 9, 13, 17];
    for (final mcpIdx in fingerRoots) {
      final mcp = lm[mcpIdx];
      final pip = lm[mcpIdx + 1];
      final tip = lm[mcpIdx + 3];
      final dTip = (tip - wrist).distance;
      final dPip = (pip - wrist).distance;
      final dMcp = (mcp - wrist).distance;
      if (dMcp > 1e-4 && dTip > 1.12 * dPip && dTip > 1.28 * dMcp) {
        extended++;
      }
    }

    final palmWidth = (lm[5] - lm[17]).distance;
    final palmLen = max(1e-4, (lm[9] - wrist).distance);
    final palmAspect = palmWidth / palmLen;

    final isOpen = extended >= 3 && palmAspect >= 0.34;
    return (extendedCount: extended, isOpenPalm: isOpen);
  }

  HandTrackingFrame processRawSample(
    Map<Object?, Object?> raw, {
    double sensitivity = 1.0,
    bool invertSwipe = false,
  }) {
    final nowMs = (raw['timestampMs'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch;
    final dtSec = _lastTimestampMs == null
        ? (1.0 / 30.0)
        : ((nowMs - _lastTimestampMs!).clamp(5, 200) / 1000.0);
    _lastTimestampMs = nowMs;

    final personDetected = (raw['personDetected'] as bool?) ?? false;
    final fps = (raw['fps'] as num?)?.toDouble() ?? 0.0;
    final usingGpu = (raw['usingGpu'] as bool?) ?? false;
    final frameAspectRatio =
        (raw['frameAspectRatio'] as num?)?.toDouble() ?? (16.0 / 9.0);
    final statusMsg = raw['statusMessage'] as String?;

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

    if (!personDetected || (lSh == null && rSh == null && lWr == null && rWr == null && rawPalm == null)) {
      _armAccumMs = 0.0;
      _prevFilteredX = null;
      _prevFilteredY = null;
      _prevRawX = null;
      _prevVxNorm = 0.0;
      _fastSlideFrames = 0;
      _state = ClutchTrackingPhase.noPerson;
      return HandTrackingFrame(
        phase: ClutchTrackingPhase.noPerson,
        fps: fps,
        usingGpu: usingGpu,
        frameAspectRatio: frameAspectRatio,
        statusMessage: statusMsg ?? 'Show hand in view',
      );
    }

    // Compute torso scale & estimated distance in meters (with close-range phone fallback if shoulders are out of frame)
    final bool hasShoulders = lSh != null || rSh != null;
    final double shoulderSpan;
    final double shoulderMidY;
    if (hasShoulders) {
      final shLeft = lSh ?? rSh!;
      final shRight = rSh ?? lSh!;
      shoulderSpan = (shLeft - shRight).distance;
      shoulderMidY = 0.5 * (shLeft.dy + shRight.dy);
    } else {
      shoulderSpan = 0.28;
      shoulderMidY = 0.48;
    }
    final rawTorsoScale = (raw['torsoScale'] as num?)?.toDouble() ??
        max(0.12, shoulderSpan * 1.65);
    final torsoScale = rawTorsoScale.clamp(0.08, 0.65);
    final estMeters = shoulderSpan > 0.03
        ? (0.31 / shoulderSpan).clamp(0.6, 5.0)
        : (0.48 / torsoScale).clamp(0.6, 5.0);

    final activeTop = hasShoulders
        ? (shoulderMidY - 0.85 * torsoScale).clamp(0.02, 0.55)
        : 0.05;
    final activeBottom = hasShoulders
        ? (shoulderMidY + 0.88 * torsoScale).clamp(0.35, 0.92)
        : 0.92;

    // Choose active raised hand (prefer palm from Stage 2, else highest raised wrist)
    Offset? candidateHand = rawPalm;
    if (candidateHand == null) {
      if (lWr != null && rWr != null) {
        candidateHand = lWr.dy <= rWr.dy ? lWr : rWr;
      } else {
        candidateHand = lWr ?? rWr;
      }
    }

    final handEval = evaluateHandOpenPalm(landmarks);
    final nativeOpenScore =
        (raw['openPalmScore'] as num?)?.toDouble() ?? 0.0;
    final isOpenPalm = handEval.isOpenPalm || nativeOpenScore >= 0.65;
    final extendedFingers = handEval.extendedCount > 0
        ? handEval.extendedCount
        : (isOpenPalm ? 5 : 0);

    if (isOpenPalm) {
      _lastOpenPalmSeenMs = nowMs;
    }

    Offset? filteredPalm;
    double vxNorm = 0.0;
    double rawVxNorm = 0.0;
    double vyNorm = 0.0;
    final double? prevFx = _prevFilteredX;
    if (candidateHand != null) {
      final fx = _filterX.filter(candidateHand.dx, dtSec);
      final fy = _filterY.filter(candidateHand.dy, dtSec);
      filteredPalm = Offset(fx, fy);
      if (_prevFilteredX != null && _prevFilteredY != null) {
        vxNorm = (fx - _prevFilteredX!) / (torsoScale * dtSec);
        vyNorm = (fy - _prevFilteredY!) / (torsoScale * dtSec);
      }
      if (_prevRawX != null) {
        rawVxNorm = (candidateHand.dx - _prevRawX!) / (torsoScale * dtSec);
      }
      _prevFilteredX = fx;
      _prevFilteredY = fy;
      _prevRawX = candidateHand.dx;
    } else {
      _filterX.reset();
      _filterY.reset();
      _prevFilteredX = null;
      _prevFilteredY = null;
      _prevRawX = null;
      _prevVxNorm = 0.0;
      _fastSlideFrames = 0;
    }

    final inActiveZone = filteredPalm != null &&
        filteredPalm.dy >= activeTop &&
        filteredPalm.dy <= activeBottom;

    // Preserve brief directional flash on Presenter View border after swipe
    if (nowMs < _flashUntilMs) {
      return HandTrackingFrame(
        phase: _flashPhase,
        armProgress: 1.0,
        estimatedDistanceMeters: estMeters,
        fps: fps,
        usingGpu: usingGpu,
        frameAspectRatio: frameAspectRatio,
        activeZoneTopNorm: activeTop,
        activeZoneBottomNorm: activeBottom,
        palmPositionNorm: filteredPalm,
        leftShoulderNorm: lSh,
        rightShoulderNorm: rSh,
        leftElbowNorm: lEl,
        rightElbowNorm: rEl,
        leftWristNorm: lWr,
        rightWristNorm: rWr,
        handLandmarksNorm: landmarks,
        extendedFingers: extendedFingers,
      );
    }

    // Cooldown state: ignore return stroke in opposite direction
    if (_state == ClutchTrackingPhase.cooldown) {
      final cooldownExpired = nowMs >= _cooldownUntilMs;
      final returnStrokeSettled = vxNorm.abs() < 0.38 ||
          (_lastSwipeSign != 0 && vxNorm.sign == _lastSwipeSign.toDouble());
      if (cooldownExpired && returnStrokeSettled) {
        _state = ClutchTrackingPhase.personIdle;
        _armAccumMs = 0.0;
        _fastSlideFrames = 0;
        _prevVxNorm = vxNorm;
      } else {
        _prevVxNorm = vxNorm;
        return HandTrackingFrame(
          phase: ClutchTrackingPhase.cooldown,
          estimatedDistanceMeters: estMeters,
          fps: fps,
          usingGpu: usingGpu,
          frameAspectRatio: frameAspectRatio,
          activeZoneTopNorm: activeTop,
          activeZoneBottomNorm: activeBottom,
          palmPositionNorm: filteredPalm,
          leftShoulderNorm: lSh,
          rightShoulderNorm: rSh,
          leftElbowNorm: lEl,
          rightElbowNorm: rEl,
          leftWristNorm: lWr,
          rightWristNorm: rWr,
          handLandmarksNorm: landmarks,
          extendedFingers: extendedFingers,
        );
      }
    }

    HandTrackingFrame triggerSwipe(double swipeDispNorm) {
      final movedLeftInMirror = swipeDispNorm < 0;
      final isNext = invertSwipe ? !movedLeftInMirror : movedLeftInMirror;
      final trig = isNext ? 'next' : 'prev';
      _lastSwipeSign = swipeDispNorm < 0 ? -1 : 1;
      _flashPhase = isNext
          ? ClutchTrackingPhase.swipeNext
          : ClutchTrackingPhase.swipePrev;
      _flashUntilMs = nowMs + _flashHoldMs;
      _cooldownUntilMs = nowMs + _cooldownMs;
      _state = ClutchTrackingPhase.cooldown;
      _armAccumMs = 0.0;
      _fastSlideFrames = 0;
      _prevVxNorm = vxNorm;
      return HandTrackingFrame(
        phase: _flashPhase,
        armProgress: 1.0,
        swipeDisplacementNorm: swipeDispNorm.clamp(-1.0, 1.0),
        estimatedDistanceMeters: estMeters,
        fps: fps,
        usingGpu: usingGpu,
        frameAspectRatio: frameAspectRatio,
        activeZoneTopNorm: activeTop,
        activeZoneBottomNorm: activeBottom,
        palmPositionNorm: filteredPalm,
        leftShoulderNorm: lSh,
        rightShoulderNorm: rSh,
        leftElbowNorm: lEl,
        rightElbowNorm: rEl,
        leftWristNorm: lWr,
        rightWristNorm: rWr,
        handLandmarksNorm: landmarks,
        extendedFingers: extendedFingers,
        triggeredGesture: trig,
      );
    }

    double dispNorm = 0.0;

    if (_state == ClutchTrackingPhase.armed && filteredPalm != null) {
      // Allow slight vertical excursion & brief motion-blur fingertip loss during fast swipe
      final inArmedBand = filteredPalm.dy >= (activeTop - 0.12 * torsoScale) &&
          filteredPalm.dy <= (activeBottom + 0.18 * torsoScale);
      final withinTimeLimit = (nowMs - _armedSinceMs) <= _armedTimeoutMs;
      final palmRecentlyOpen =
          isOpenPalm || (nowMs - _lastOpenPalmSeenMs) <= _motionBlurGraceMs;

      if (!inArmedBand || !withinTimeLimit || (!palmRecentlyOpen && vxNorm.abs() < 0.35)) {
        _state = ClutchTrackingPhase.personIdle;
        _armAccumMs = 0.0;
      } else {
        dispNorm = (filteredPalm.dx - _anchorX) / torsoScale;
        final safeSens = sensitivity.clamp(0.7, 1.4);
        final dispThresh = 0.28 / safeSens;
        final velThresh = 0.72 / safeSens;

        // Re-center anchor slowly if presenter holds open palm nearly still
        if (vxNorm.abs() < 0.25 && dispNorm.abs() < 0.18) {
          _anchorX = _anchorX * 0.88 + filteredPalm.dx * 0.12;
          dispNorm = (filteredPalm.dx - _anchorX) / torsoScale;
        }

        if (dispNorm.abs() >= dispThresh &&
            vxNorm.abs() >= velThresh &&
            rawVxNorm.abs() >= 0.40 &&
            rawVxNorm.sign == dispNorm.sign &&
            vxNorm.abs() >= vyNorm.abs() * 1.15 &&
            dispNorm.sign == vxNorm.sign) {
          return triggerSwipe(dispNorm);
        }
      }
    } else {
      // Idle / Arming transitions
      final safeSens = sensitivity.clamp(0.7, 1.4);
      final isHorizontalFast = inActiveZone &&
          vxNorm.abs() >= 1.35 / safeSens &&
          rawVxNorm.abs() >= 0.65 / safeSens &&
          rawVxNorm.sign == vxNorm.sign &&
          vxNorm.abs() >= vyNorm.abs() * 1.15;

      if (isHorizontalFast) {
        if (_fastSlideFrames > 0 && _prevVxNorm.sign == vxNorm.sign) {
          _fastSlideFrames++;
        } else {
          _fastSlideFrames = 1;
          _fastSlideStartX = prevFx ?? filteredPalm.dx;
        }
      } else {
        _fastSlideFrames = 0;
      }

      if (inActiveZone && isOpenPalm && vxNorm.abs() < 1.80) {
        _armAccumMs += dtSec * 1000.0;
        if (_armAccumMs >= _armDurationMs) {
          _state = ClutchTrackingPhase.armed;
          _armedSinceMs = nowMs;
          _anchorX = filteredPalm.dx;
        } else {
          _state = ClutchTrackingPhase.arming;
        }
      } else if (_fastSlideFrames >= 2 && filteredPalm != null) {
        // Require 2+ monotonic horizontal frames before fast-arming so a 1-frame
        // wind-up or hand placement does not fire in the wrong direction.
        _anchorX = _fastSlideStartX;
        _armAccumMs = _armDurationMs.toDouble();
        _state = ClutchTrackingPhase.armed;
        _armedSinceMs = nowMs;
        dispNorm = (filteredPalm.dx - _anchorX) / torsoScale;
        final dispThresh = 0.28 / safeSens;
        if (dispNorm.abs() >= dispThresh &&
            dispNorm.sign == vxNorm.sign &&
            rawVxNorm.abs() >= 0.40 &&
            rawVxNorm.sign == dispNorm.sign) {
          return triggerSwipe(dispNorm);
        }
      } else {
        _armAccumMs = max(0.0, _armAccumMs - dtSec * 1600.0);
        _state = _armAccumMs > 20.0
            ? ClutchTrackingPhase.arming
            : ClutchTrackingPhase.personIdle;
      }
    }
    _prevVxNorm = vxNorm;

    final armProgress = _state == ClutchTrackingPhase.armed
        ? 1.0
        : (_armAccumMs / _armDurationMs).clamp(0.0, 1.0);

    return HandTrackingFrame(
      phase: _state,
      armProgress: armProgress,
      swipeDisplacementNorm: dispNorm.clamp(-1.0, 1.0),
      estimatedDistanceMeters: estMeters,
      fps: fps,
      usingGpu: usingGpu,
      frameAspectRatio: frameAspectRatio,
      activeZoneTopNorm: activeTop,
      activeZoneBottomNorm: activeBottom,
      palmPositionNorm: filteredPalm,
      leftShoulderNorm: lSh,
      rightShoulderNorm: rSh,
      leftElbowNorm: lEl,
      rightElbowNorm: rEl,
      leftWristNorm: lWr,
      rightWristNorm: rWr,
      handLandmarksNorm: landmarks,
      extendedFingers: extendedFingers,
      statusMessage: statusMsg,
    );
  }
}
