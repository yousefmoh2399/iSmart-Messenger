import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Telegram's round progress control drawn over a photo while it uploads or
/// downloads: a dark disc, a white arc that fills smoothly (and keeps turning
/// slowly so it never looks stuck) and an icon in the middle, usually ✕.
class MediaProgressRing extends StatefulWidget {
  const MediaProgressRing({
    super.key,
    this.progress,
    this.icon = Icons.close_rounded,
    this.onTap,
    this.size = 48,
    this.tooltip,
  });

  /// 0..1, or null while the size is not known yet.
  final double? progress;
  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final String? tooltip;

  @override
  State<MediaProgressRing> createState() => _MediaProgressRingState();
}

class _MediaProgressRingState extends State<MediaProgressRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  )..repeat();

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final target = widget.progress?.clamp(0.0, 1.0);
    Widget ring = TweenAnimationBuilder<double>(
      tween: Tween(end: target ?? 0.25),
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
      builder: (context, value, _) => AnimatedBuilder(
        animation: _spin,
        builder: (context, _) => CustomPaint(
          painter: _RingPainter(
            // A known value floors at 4% so the arc is always visible.
            sweep: target == null ? 0.25 : math.max(0.04, value),
            rotation: _spin.value * 2 * math.pi,
          ),
          child: SizedBox.square(
            dimension: widget.size,
            child: Icon(
              widget.icon,
              color: Colors.white,
              size: widget.size * 0.46,
            ),
          ),
        ),
      ),
    );
    if (widget.onTap != null) {
      ring = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: ring,
      );
    }
    if (widget.tooltip != null) {
      ring = Tooltip(message: widget.tooltip!, child: ring);
    }
    return ring;
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({required this.sweep, required this.rotation});

  final double sweep;
  final double rotation;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    canvas.drawCircle(
      center,
      radius,
      Paint()..color = Colors.black.withValues(alpha: 0.5),
    );
    final stroke = math.max(2.0, radius * 0.09);
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius - stroke * 1.6),
      -math.pi / 2 + rotation,
      sweep * 2 * math.pi,
      false,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = stroke,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.sweep != sweep || old.rotation != rotation;
}
