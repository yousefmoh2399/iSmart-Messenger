import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mobile_app/features/scanner/presentation/widgets/document_scanning_overlay.dart';

void main() {
  testWidgets('scanning overlay draws the page outline and beam', (
    tester,
  ) async {
    // Real file I/O has to run outside the test's fake clock.
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('scan_overlay'),
    ))!;
    final photo = File('${dir.path}/page.png');
    final page = img.Image(width: 300, height: 400);
    img.fill(page, color: img.ColorRgb8(120, 110, 100));
    img.fillRect(
      page,
      x1: 40,
      y1: 50,
      x2: 260,
      y2: 360,
      color: img.ColorRgb8(250, 250, 245),
    );
    await tester.runAsync(() => photo.writeAsBytes(img.encodePng(page)));

    await tester.binding.setSurfaceSize(const Size(400, 600));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          backgroundColor: const Color(0xFF0F1115),
          body: DocumentScanningOverlay(
            imagePath: photo.path,
            corners: const [0.13, 0.12, 0.87, 0.13, 0.86, 0.9, 0.14, 0.89],
            imageWidth: 300,
            imageHeight: 400,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 900));

    expect(find.byType(CustomPaint), findsWidgets);
    // The test app runs in English, so the label shows translated.
    expect(find.text('Scanning...'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => dir.delete(recursive: true));
  });
}
