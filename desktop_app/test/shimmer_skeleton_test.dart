import 'package:desktop_app/shared/widgets/shimmer_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'loading placeholders stop ticking when hidden or motion is reduced',
    (tester) async {
      Future<void> mount({bool visible = true, bool reduceMotion = false}) {
        return tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduceMotion),
              child: TickerMode(
                enabled: visible,
                child: const ShimmerSkeleton(width: 80, height: 24),
              ),
            ),
          ),
        );
      }

      await mount();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.binding.transientCallbackCount, greaterThan(0));

      await mount(visible: false);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);

      await mount(reduceMotion: true);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
      expect(find.byType(ShimmerSkeleton), findsOneWidget);
    },
  );
}
