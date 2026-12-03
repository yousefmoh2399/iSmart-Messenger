import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:desktop_app/features/chat/presentation/widgets/attachment_send_dialogs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final rename in [false, true]) {
    testWidgets('Windows attachment shows a filename (rename=$rename)', (
      tester,
    ) async {
      const path = r'C:\Users\sender\Documents\تقرير المبيعات.pdf';
      AttachmentSendDraft? draft;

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
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  draft = await showAttachmentSendDialog(
                    context,
                    path,
                    knownFileSize: 128,
                  );
                },
                child: const Text('اختيار ملف'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('اختيار ملف'));
      await tester.pumpAndSettle();

      final name = find.byType(EditableText).first;
      expect(
        tester.widget<EditableText>(name).controller.text,
        'تقرير المبيعات.pdf',
      );
      if (rename) {
        await tester.enterText(name, 'تقرير المراجعة.pdf');
      }
      await tester.tap(find.text(rename ? 'إرسال' : 'إرسال سريع'));
      await tester.pumpAndSettle();

      expect(
        draft?.displayName,
        rename ? 'تقرير المراجعة.pdf' : 'تقرير المبيعات.pdf',
      );
      expect(draft?.filePath, path);
      expect(draft?.fileSize, 128);
    });
  }
}
