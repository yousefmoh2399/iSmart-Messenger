import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/features/chat/presentation/widgets/chat_link_text.dart';

void main() {
  testWidgets('link preview keeps its height when metadata fails to load', (
    tester,
  ) async {
    const messageKey = Key('linked-message');
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topRight,
            child: ChatLinkText(
              key: messageKey,
              text: 'https://example.test/message',
              style: TextStyle(fontSize: 14),
            ),
          ),
        ),
      ),
    );

    final message = find.byKey(messageKey);
    final initialSize = tester.getSize(message);

    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();

    expect(tester.getSize(message), initialSize);
    expect(find.text('example.test'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
