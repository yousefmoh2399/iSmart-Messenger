import 'package:desktop_app/features/chat/presentation/download_action_snackbar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('download action remains available and the snackbar auto-dismisses', (
    tester,
  ) async {
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: messengerKey,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(accessibleNavigation: true),
          child: child!,
        ),
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );

    messengerKey.currentState!.showSnackBar(
      buildDownloadActionSnackBar(
        content: const Text('Download complete'),
        actionLabel: 'Show in folder',
        onAction: () {},
        duration: const Duration(seconds: 4),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Download complete'), findsOneWidget);
    expect(find.text('Show in folder'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('Download complete'), findsNothing);
  });
}
