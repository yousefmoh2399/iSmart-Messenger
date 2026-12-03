import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:desktop_app/features/chat/models/chat_models.dart';
import 'package:desktop_app/features/chat/presentation/widgets/chat_input.dart';
import 'package:desktop_app/features/chat/presentation/widgets/emoji_picker_panel.dart';
import 'package:desktop_app/features/chat/presentation/widgets/message_bubble.dart';
import 'package:desktop_app/core/localization/app_strings.dart';
import 'package:emoji_picker_flutter/emoji_picker_flutter.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  setUpAll(() => initializeDateFormatting('ar_EG'));

  for (final language in ['ar', 'en']) {
    testWidgets('draft keeps photos and inside emoji accessible in $language', (
      tester,
    ) async {
      final originalLanguage = AppStrings.currentLanguageCode;
      AppStrings.currentLanguageCode = language;
      addTearDown(() => AppStrings.currentLanguageCode = originalLanguage);
      tester.view.physicalSize = const Size(320, 470);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = TextEditingController();
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      final actions = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(language),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: language == 'en'),
            child: child!,
          ),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ChatInput(
                controller: controller,
                focusNode: focus,
                onChanged: (_) {},
                onSend: () {},
                onSendOptions: () {},
                onAttachFile: () => actions.add('file'),
                onPickImage: () => actions.add('photo'),
                onSendScreenshot: () {},
                onOpenReactionPicker: () {},
                onOpenQuickReplies: () => actions.add('quick replies'),
              ),
            ),
          ),
        ),
      );

      final field = find.byType(TextField);
      final initialWidth = tester.getSize(field).width;
      expect(find.byIcon(Icons.bolt_rounded), findsOneWidget);
      await tester.enterText(field, 'Hello world');
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.bolt_rounded), findsNothing);
      expect(tester.getSize(field).width, greaterThan(initialWidth));
      expect(focus.hasFocus, isTrue);

      final photo = find.byTooltip(AppStrings.current('إضافة صورة'));
      final emoji = find.descendant(
        of: field,
        matching: find.byTooltip(AppStrings.current('إيموجي')),
      );
      expect(emoji, findsOneWidget);
      final photoX = tester.getCenter(photo).dx;
      final emojiX = tester.getCenter(emoji).dx;
      expect(language == 'ar' ? emojiX < photoX : emojiX > photoX, isTrue);
      await tester.tap(photo);
      expect(actions, ['photo']);
      await tester.tap(
        photo,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(AppStrings.current('ملفات')));
      await tester.pumpAndSettle();
      expect(actions, ['photo', 'file']);

      controller.selection = const TextSelection.collapsed(offset: 5);
      await tester.tap(emoji);
      await tester.pumpAndSettle();
      final panel = find.byType(EmojiPickerPanel);
      expect(panel, findsOneWidget);
      expect(tester.getCenter(panel).dy, lessThan(tester.getTopLeft(field).dy));
      tester
          .widget<EmojiPickerPanel>(panel)
          .onEmojiSelected(const Emoji('😀', 'Grinning face'));
      await tester.pumpAndSettle();
      expect(controller.text, 'Hello😀 world');
      expect(focus.hasFocus, isTrue);

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      controller.clear();
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.bolt_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Arabic composer fits and dispatches photos, files and send', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final actions = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                child: ChatInput(
                  controller: controller,
                  onChanged: (_) {},
                  onSend: () => actions.add(controller.text),
                  onSendOptions: () {},
                  onAttachFile: () => actions.add('file'),
                  onPickImage: () => actions.add('image'),
                  onSendScreenshot: () {},
                  onOpenReactionPicker: () {},
                  onOpenQuickReplies: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final attach = find.byTooltip('إضافة صور أو ملفات');
    await tester.tap(attach);
    await tester.pumpAndSettle();
    await tester.tap(find.text('صور'));
    await tester.pumpAndSettle();
    await tester.tap(attach);
    await tester.pumpAndSettle();
    await tester.tap(find.text('ملفات'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'رسالة تجريبية');
    await tester.pump();
    await tester.tap(find.byTooltip('إرسال الرسالة'));
    expect(actions, ['image', 'file', 'رسالة تجريبية']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('right-click opens the message menu and reply dispatches', (
    tester,
  ) async {
    var replies = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: Scaffold(
            body: Center(
              child: MessageBubble(
                message: ChatMessage.fromJson({
                  'id': 'message',
                  'conversationId': 'chat',
                  'senderId': 'peer',
                  'content': 'اختبار القائمة',
                  'messageType': 'text',
                  'createdAt': '2026-11-30T12:00:00Z',
                }),
                isMine: false,
                showAvatar: false,
                showSenderName: false,
                senderName: 'Peer',
                currentUserId: 'self',
                onReply: () => replies++,
                onCopy: () {},
                onOpenAttachment: () {},
                onToggleFavorite: () {},
                onReact: (_) async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(
      find.text('اختبار القائمة', findRichText: true),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('رد'));
    await tester.pumpAndSettle();
    expect(replies, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('upload progress does not take over text send controls', (
    tester,
  ) async {
    final controller = TextEditingController(text: 'First');
    addTearDown(controller.dispose);
    final sent = <String>[];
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
          body: ChatInput(
            controller: controller,
            isUploading: true,
            uploadProgress: 0.4,
            onChanged: (_) {},
            onSend: () {
              sent.add(controller.text);
              controller.clear();
            },
            onSendOptions: () {},
            onAttachFile: () {},
            onPickImage: () {},
            onSendScreenshot: () {},
            onOpenReactionPicker: () {},
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('إرسال الرسالة'));
    await tester.enterText(find.byType(TextField), 'Second');
    await tester.pump();
    await tester.tap(find.byTooltip('إرسال الرسالة'));
    expect(sent, ['First', 'Second']);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });
}
