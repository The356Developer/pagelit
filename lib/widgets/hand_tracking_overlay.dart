import 'package:flutter/material.dart';

import '../services/hand_tracking/hand_tracking_models.dart';
import '../services/hand_tracking/hand_tracking_prefs.dart';
import '../services/hand_tracking/hand_tracking_service.dart';

/// High-contrast luminous frame around the presentation screen so the presenter
/// can tell at a glance when the Open-Palm clutch is armed or triggered.
class HandTrackingEdgeGlowOverlay extends StatelessWidget {
  const HandTrackingEdgeGlowOverlay({
    super.key,
    required this.phase,
    this.detectedPose = DetectedHandPose.none,
  });

  final ClutchTrackingPhase phase;
  final DetectedHandPose detectedPose;

  @override
  Widget build(BuildContext context) {
    final (Color? color, double width) = switch (phase) {
      ClutchTrackingPhase.armed => (const Color(0xFF10B981), 6.0),
      ClutchTrackingPhase.swipeNext => (const Color(0xFF34D399), 9.0),
      ClutchTrackingPhase.swipePrev => (const Color(0xFF38BDF8), 9.0),
      ClutchTrackingPhase.arming => (
          (detectedPose == DetectedHandPose.peace
                  ? const Color(0xFF38BDF8)
                  : const Color(0xFF10B981))
              .withValues(alpha: 0.65),
          4.5,
        ),
      ClutchTrackingPhase.personIdle => (
          const Color(0xFF38BDF8).withValues(alpha: 0.35),
          2.5,
        ),
      ClutchTrackingPhase.cooldown => (
          const Color(0xFF10B981).withValues(alpha: 0.25),
          2.0,
        ),
      _ => (null, 0.0),
    };

    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      decoration: BoxDecoration(
        border: color != null ? Border.all(color: color, width: width) : null,
        boxShadow: color != null && width >= 6.0
            ? [
                BoxShadow(
                  color: color.withValues(alpha: 0.35),
                  blurRadius: 24,
                  spreadRadius: 2,
                  blurStyle: BlurStyle.inner,
                ),
              ]
            : null,
      ),
    );
  }
}

/// Renders the active gesture zone band, upper-body skeleton, 21 hand landmarks,
/// and palm arming progress ring over a camera preview texture.
class HandTrackingSkeletonPainter extends CustomPainter {
  const HandTrackingSkeletonPainter({required this.frame});

  final HandTrackingFrame frame;

  @override
  void paint(Canvas canvas, Size size) {
    final topY = frame.activeZoneTopNorm * size.height;
    final botY = frame.activeZoneBottomNorm * size.height;
    final zonePaint = Paint()
      ..color = const Color(0xFF10B981).withValues(alpha: 0.10)
      ..style = PaintingStyle.fill;
    canvas.drawRect(Rect.fromLTRB(0, topY, size.width, botY), zonePaint);

    final zoneLine = Paint()
      ..color = const Color(0xFF10B981).withValues(alpha: 0.40)
      ..strokeWidth = 1.0;
    canvas.drawLine(Offset(0, botY), Offset(size.width, botY), zoneLine);

    Offset scalePt(Offset norm) =>
        Offset(norm.dx * size.width, norm.dy * size.height);

    final bonePaint = Paint()
      ..color = const Color(0xFF38BDF8).withValues(alpha: 0.85)
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;

    void drawBone(Offset? a, Offset? b) {
      if (a != null && b != null) {
        canvas.drawLine(scalePt(a), scalePt(b), bonePaint);
      }
    }

    drawBone(frame.leftShoulderNorm, frame.rightShoulderNorm);
    drawBone(frame.leftShoulderNorm, frame.leftElbowNorm);
    drawBone(frame.leftElbowNorm, frame.leftWristNorm);
    drawBone(frame.rightShoulderNorm, frame.rightElbowNorm);
    drawBone(frame.rightElbowNorm, frame.rightWristNorm);

    if (frame.handLandmarksNorm.length >= 21) {
      final handPaint = Paint()
        ..color = frame.phase == ClutchTrackingPhase.armed
            ? const Color(0xFF10B981)
            : const Color(0xFFFBBF24)
        ..strokeWidth = 1.6;
      const chains = [
        [0, 1, 2, 3, 4],
        [0, 5, 6, 7, 8],
        [0, 9, 10, 11, 12],
        [0, 13, 14, 15, 16],
        [0, 17, 18, 19, 20],
        [5, 9, 13, 17],
      ];
      for (final c in chains) {
        for (int i = 0; i + 1 < c.length; i++) {
          canvas.drawLine(
            scalePt(frame.handLandmarksNorm[c[i]]),
            scalePt(frame.handLandmarksNorm[c[i + 1]]),
            handPaint,
          );
        }
      }
    }

    if (frame.palmPositionNorm != null) {
      final p = scalePt(frame.palmPositionNorm!);
      final ringColor = frame.phase == ClutchTrackingPhase.armed
          ? const Color(0xFF10B981)
          : const Color(0xFFF59E0B);
      canvas.drawCircle(p, 5, Paint()..color = ringColor);
      if (frame.armProgress > 0.05) {
        final arcPaint = Paint()
          ..color = ringColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5;
        canvas.drawArc(
          Rect.fromCircle(center: p, radius: 12),
          -1.57,
          6.283 * frame.armProgress,
          false,
          arcPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant HandTrackingSkeletonPainter oldDelegate) =>
      oldDelegate.frame != frame;
}

/// Shared modal dialog for configuring camera, swipe direction, and sensitivity.
Future<void> showHandTrackingSettingsDialog(
  BuildContext context, {
  required List<CameraDeviceInfo> cameras,
  bool showProjectorDotOption = false,
}) async {
  await HandTrackingPrefs.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      return Dialog(
        backgroundColor: const Color(0xFF1E2128),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.front_hand_rounded,
                      color: Color(0xFF10B981),
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Hand Tracking Settings',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white70,
                      ),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ValueListenableBuilder<HandTrackingMode>(
                  valueListenable: HandTrackingPrefs.trackingMode,
                  builder: (_, mode, _) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: ChoiceChip(
                                label: const Text('Hand Poses (✋ / ✌️)'),
                                selected: mode == HandTrackingMode.pose,
                                selectedColor: const Color(0xFF10B981)
                                    .withValues(alpha: 0.25),
                                labelStyle: TextStyle(
                                  color: mode == HandTrackingMode.pose
                                      ? const Color(0xFF34D399)
                                      : Colors.white70,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                                backgroundColor: const Color(0xFF282C35),
                                side: BorderSide(
                                  color: mode == HandTrackingMode.pose
                                      ? const Color(0xFF10B981)
                                      : Colors.white12,
                                ),
                                onSelected: (_) =>
                                    HandTrackingPrefs.setTrackingMode(
                                  HandTrackingMode.pose,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: ChoiceChip(
                                label: const Text('Air Swipe'),
                                selected: mode == HandTrackingMode.swipe,
                                selectedColor: const Color(0xFF38BDF8)
                                    .withValues(alpha: 0.25),
                                labelStyle: TextStyle(
                                  color: mode == HandTrackingMode.swipe
                                      ? const Color(0xFF38BDF8)
                                      : Colors.white70,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                                backgroundColor: const Color(0xFF282C35),
                                side: BorderSide(
                                  color: mode == HandTrackingMode.swipe
                                      ? const Color(0xFF38BDF8)
                                      : Colors.white12,
                                ),
                                onSelected: (_) =>
                                    HandTrackingPrefs.setTrackingMode(
                                  HandTrackingMode.swipe,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (mode == HandTrackingMode.pose)
                          ValueListenableBuilder<bool>(
                            valueListenable:
                                HandTrackingPrefs.invertSwipeDirection,
                            builder: (_, swapped, _) => Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0xFF282C35),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    swapped
                                        ? '⬅ Slide Left (Previous): Hold ✋ Open Palm (~0.3s)'
                                        : '⬅ Slide Left (Previous): Hold ✌️ 2 Fingers (~0.3s)',
                                    style: const TextStyle(
                                      color: Color(0xFF38BDF8),
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    swapped
                                        ? '➡ Slide Right (Next): Hold ✌️ 2 Fingers (~0.3s)'
                                        : '➡ Slide Right (Next): Hold ✋ Open Palm (~0.3s)',
                                    style: const TextStyle(
                                      color: Color(0xFF34D399),
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  const Text(
                                    'Lower hand or close fist briefly between slides.',
                                    style: TextStyle(
                                      color: Colors.white60,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        else
                          const Text(
                            'Raise an open palm facing the camera at chest/shoulder height (~0.2s) until the screen border glows emerald, then swipe horizontally.',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 12.5,
                            ),
                          ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 16),
                if (cameras.isNotEmpty) ...[
                  Row(
                    children: [
                      const Text(
                        'Camera:',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: ValueListenableBuilder<String?>(
                          valueListenable: HandTrackingPrefs.preferredCameraId,
                          builder: (_, preferredId, _) {
                            final selected = cameras
                                    .where((c) => c.id == preferredId)
                                    .firstOrNull ??
                                cameras.first;
                            return DropdownButtonHideUnderline(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF282C35),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: DropdownButton<CameraDeviceInfo>(
                                  value: selected,
                                  dropdownColor: const Color(0xFF282C35),
                                  isExpanded: true,
                                  style: const TextStyle(color: Colors.white),
                                  items: cameras
                                      .map(
                                        (cam) => DropdownMenuItem(
                                          value: cam,
                                          child: Text(
                                            cam.name,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: (cam) async {
                                    if (cam == null) return;
                                    await HandTrackingPrefs
                                        .setPreferredCameraId(cam.id);
                                    final ht = HandTrackingService.instance;
                                    if (ht.isRunning.value ||
                                        ht.errorMessage.value != null) {
                                      await ht.start(cameraIndex: cam.index);
                                    }
                                  },
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                ValueListenableBuilder<HandTrackingMode>(
                  valueListenable: HandTrackingPrefs.trackingMode,
                  builder: (_, mode, _) => ValueListenableBuilder<bool>(
                    valueListenable: HandTrackingPrefs.invertSwipeDirection,
                    builder: (_, inverted, _) => SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      activeThumbColor: const Color(0xFF10B981),
                      title: Text(
                        mode == HandTrackingMode.pose
                            ? 'Swap Left / Right Poses'
                            : 'Invert Swipe Direction',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                        ),
                      ),
                      subtitle: Text(
                        mode == HandTrackingMode.pose
                            ? (inverted
                                ? '✋ = Prev (Left)  •  ✌️ = Next (Right)'
                                : '✌️ = Prev (Left)  •  ✋ = Next (Right)')
                            : (inverted
                                ? 'Swipe Left-to-Right = Next Slide'
                                : 'Swipe Right-to-Left (turn page) = Next Slide'),
                        style: const TextStyle(
                          color: Colors.white60,
                          fontSize: 12,
                        ),
                      ),
                      value: inverted,
                      onChanged: HandTrackingPrefs.setInvertSwipe,
                    ),
                  ),
                ),
                if (showProjectorDotOption)
                  ValueListenableBuilder<bool>(
                    valueListenable: HandTrackingPrefs.showProjectorDot,
                    builder: (_, showDot, _) => SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      activeThumbColor: const Color(0xFF10B981),
                      title: const Text(
                        'Show Subtle Status Dot on Projector',
                        style: TextStyle(color: Colors.white, fontSize: 14),
                      ),
                      subtitle: const Text(
                        'Off by default so the audience projection stays 100% clean',
                        style: TextStyle(color: Colors.white60, fontSize: 12),
                      ),
                      value: showDot,
                      onChanged: HandTrackingPrefs.setShowProjectorDot,
                    ),
                  ),
                ValueListenableBuilder<double>(
                  valueListenable: HandTrackingPrefs.sensitivity,
                  builder: (_, sens, _) => Row(
                    children: [
                      const Text(
                        'Swipe Sensitivity',
                        style: TextStyle(color: Colors.white, fontSize: 14),
                      ),
                      Expanded(
                        child: Slider(
                          value: sens,
                          min: 0.75,
                          max: 1.35,
                          divisions: 6,
                          activeColor: const Color(0xFF10B981),
                          label: '${(sens * 100).round()}%',
                          onChanged: HandTrackingPrefs.setSensitivity,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
