import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/localization/app_text.dart';

/// The size a photo is shown at once decoded (EXIF rotation applied), read
/// through the same downscaled provider the scanner screens paint with.
Future<Size?> readDisplayImageSize(String path) {
  final completer = Completer<Size?>();
  final stream = scannerPhotoProvider(path).resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      stream.removeListener(listener);
      final size = Size(
        info.image.width.toDouble(),
        info.image.height.toDouble(),
      );
      info.dispose();
      if (!completer.isCompleted) completer.complete(size);
    },
    onError: (_, _) {
      stream.removeListener(listener);
      if (!completer.isCompleted) completer.complete(null);
    },
  );
  stream.addListener(listener);
  return completer.future;
}

/// A photo downscaled to 1200 px wide: plenty for an on-screen preview.
ImageProvider scannerPhotoProvider(String path) =>
    ResizeImage.resizeIfNeeded(1200, null, FileImage(File(path)));

/// The "scanning" moment shown right after a capture: the photo with the
/// detected page outlined, everything around it dimmed, and a light beam
/// sweeping over the page while the clean copy is being prepared.
class DocumentScanningOverlay extends StatefulWidget {
  const DocumentScanningOverlay({
    super.key,
    required this.imagePath,
    required this.corners,
    this.imageWidth = 0,
    this.imageHeight = 0,
    this.label = 'جارٍ المسح الضوئي...',
    this.accent = const Color(0xFF00E676),
  });

  final String imagePath;

  /// Eight normalized values: top-left, top-right, bottom-right, bottom-left.
  final List<double> corners;
  final int imageWidth;
  final int imageHeight;
  final String label;
  final Color accent;

  @override
  State<DocumentScanningOverlay> createState() =>
      _DocumentScanningOverlayState();
}

class _DocumentScanningOverlayState extends State<DocumentScanningOverlay>
    with TickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  )..repeat(reverse: true);
  late final AnimationController _intro = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
  )..forward();
  Size? _imageSize;

  @override
  void initState() {
    super.initState();
    if (widget.imageWidth > 0 && widget.imageHeight > 0) {
      _imageSize = Size(
        widget.imageWidth.toDouble(),
        widget.imageHeight.toDouble(),
      );
    } else {
      _readImageSize();
    }
  }

  late final ImageProvider _provider = scannerPhotoProvider(widget.imagePath);

  Future<void> _readImageSize() async {
    final size = await readDisplayImageSize(widget.imagePath);
    if (mounted) setState(() => _imageSize = size ?? const Size(3, 4));
  }

  @override
  void dispose() {
    _sweep.dispose();
    _intro.dispose();
    super.dispose();
  }

  List<double> get _quad => widget.corners.length == 8
      ? widget.corners
      : const [0.04, 0.04, 0.96, 0.04, 0.96, 0.96, 0.04, 0.96];

  @override
  Widget build(BuildContext context) {
    final imageSize = _imageSize;
    return Column(
      children: [
        Expanded(
          child: imageSize == null
              ? const SizedBox.shrink()
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final fitted = applyBoxFit(
                      BoxFit.contain,
                      imageSize,
                      constraints.biggest,
                    ).destination;
                    return Center(
                      child: SizedBox(
                        width: fitted.width,
                        height: fitted.height,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Image(
                                image: _provider,
                                fit: BoxFit.fill,
                                gaplessPlayback: true,
                              ),
                              AnimatedBuilder(
                                animation: Listenable.merge([_sweep, _intro]),
                                builder: (context, _) => CustomPaint(
                                  painter: _ScanPainter(
                                    quad: _quad,
                                    sweep: Curves.easeInOut.transform(
                                      _sweep.value,
                                    ),
                                    intro: Curves.easeOutCubic.transform(
                                      _intro.value,
                                    ),
                                    movingDown:
                                        _sweep.status !=
                                        AnimationStatus.reverse,
                                    accent: widget.accent,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
        const SizedBox(height: 18),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor: AlwaysStoppedAnimation(widget.accent),
              ),
            ),
            const SizedBox(width: 10),
            AppText(
              widget.label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

class _ScanPainter extends CustomPainter {
  _ScanPainter({
    required this.quad,
    required this.sweep,
    required this.intro,
    required this.movingDown,
    required this.accent,
  });

  final List<double> quad;
  final double sweep;
  final double intro;
  final bool movingDown;
  final Color accent;

  Offset _p(int i, Size size) =>
      Offset(quad[i * 2] * size.width, quad[i * 2 + 1] * size.height);

  @override
  void paint(Canvas canvas, Size size) {
    final tl = _p(0, size), tr = _p(1, size), br = _p(2, size), bl = _p(3, size);

    // The outline grows in from the full frame to the detected page.
    Offset lerp(Offset corner, Offset frame) =>
        Offset.lerp(frame, corner, intro)!;
    final a = lerp(tl, Offset.zero);
    final b = lerp(tr, Offset(size.width, 0));
    final c = lerp(br, Offset(size.width, size.height));
    final d = lerp(bl, Offset(0, size.height));

    final page = Path()
      ..moveTo(a.dx, a.dy)
      ..lineTo(b.dx, b.dy)
      ..lineTo(c.dx, c.dy)
      ..lineTo(d.dx, d.dy)
      ..close();

    // Dim everything that is not the page.
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addPath(page, Offset.zero);
    canvas.drawPath(
      outside,
      Paint()..color = Colors.black.withValues(alpha: 0.55 * intro),
    );

    // A faint tint on the page itself.
    canvas.drawPath(page, Paint()..color = accent.withValues(alpha: 0.07));

    // Glowing outline.
    canvas.drawPath(
      page,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..color = accent.withValues(alpha: 0.28)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.drawPath(
      page,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeJoin = StrokeJoin.round
        ..color = accent,
    );

    // Corner handles.
    final dot = Paint()..color = Colors.white;
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..color = accent;
    for (final corner in [a, b, c, d]) {
      canvas.drawCircle(corner, 6.5, dot);
      canvas.drawCircle(corner, 6.5, ring);
    }

    // Sweeping beam, clipped to the page.
    canvas.save();
    canvas.clipPath(page);
    final left = Offset.lerp(a, d, sweep)!;
    final right = Offset.lerp(b, c, sweep)!;
    final pageHeight = math.max((d - a).distance, (c - b).distance);
    final trail = pageHeight * 0.22;
    // The trail sits behind the beam, on the side it came from.
    final goingDown = movingDown ? -1.0 : 1.0;
    final trailRect = Rect.fromPoints(
      Offset(math.min(left.dx, right.dx) - 20, math.min(left.dy, right.dy)),
      Offset(
        math.max(left.dx, right.dx) + 20,
        math.max(left.dy, right.dy) + goingDown * trail,
      ),
    );
    canvas.drawRect(
      trailRect,
      Paint()
        ..shader = LinearGradient(
          begin: goingDown < 0 ? Alignment.bottomCenter : Alignment.topCenter,
          end: goingDown < 0 ? Alignment.topCenter : Alignment.bottomCenter,
          colors: [accent.withValues(alpha: 0.0), accent.withValues(alpha: 0.30)],
        ).createShader(trailRect),
    );
    canvas.drawLine(
      left,
      right,
      Paint()
        ..strokeWidth = 7
        ..color = accent.withValues(alpha: 0.45)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );
    canvas.drawLine(
      left,
      right,
      Paint()
        ..strokeWidth = 2
        ..color = Colors.white,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ScanPainter old) =>
      old.sweep != sweep ||
      old.intro != intro ||
      old.movingDown != movingDown ||
      old.quad != quad;
}
