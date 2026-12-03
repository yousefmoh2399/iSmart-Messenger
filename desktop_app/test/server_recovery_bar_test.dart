import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:desktop_app/shared/widgets/server_recovery_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final width in [360.0, 1024.0]) {
    testWidgets(
      'offline recovery leaves the composer available at width $width',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 470));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final disconnected = ValueNotifier(false);
        addTearDown(disconnected.dispose);
        var retries = 0;
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('ar'),
            supportedLocales: const [Locale('ar'), Locale('en')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
            ],
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: disconnected,
                builder: (context, offline, _) => ServerConnectionWorkspace(
                  recoveryBar: offline
                      ? ServerRecoveryBar(
                          message:
                              'تعذّر الاتصال بالسيرفر. تحقق من الشبكة وحاول مرة أخرى.',
                          isCollapsed: false,
                          onRetry: () => retries++,
                          onChangeServer: () {},
                          onToggleCollapsed: () {},
                        )
                      : null,
                  child: const Align(
                    alignment: Alignment.bottomCenter,
                    child: TextField(),
                  ),
                ),
              ),
            ),
          ),
        );
        final composer = find.byType(TextField);
        await tester.enterText(composer, 'draft');
        disconnected.value = true;
        await tester.pump();
        final retry = find.text('إعادة الاتصال');
        expect(
          tester.getRect(retry).bottom,
          lessThan(tester.getRect(composer).top),
        );
        expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .controller
              .text,
          'draft',
        );
        await tester.tap(retry);
        expect(retries, 1);
        await tester.tap(composer);
        await tester.enterText(composer, 'draft while offline');
        disconnected.value = false;
        await tester.pump();
        expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .controller
              .text,
          'draft while offline',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
