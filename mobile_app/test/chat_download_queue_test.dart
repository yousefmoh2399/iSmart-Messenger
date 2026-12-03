import 'package:flutter_localizations/flutter_localizations.dart';
import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/core/network/api_client.dart';
import 'package:mobile_app/core/settings/user_preferences.dart';
import 'package:mobile_app/features/chat/data/chat_repository.dart';
import 'package:mobile_app/features/chat/models/chat_models.dart';
import 'package:mobile_app/features/chat/presentation/chat_download_queue.dart';
import 'package:mobile_app/shared/providers/providers.dart';
import 'package:mobile_app/shared/services/local_media_storage_service.dart';

class _TransferRepository extends ChatRepository {
  _TransferRepository() : super(
    ApiClient(baseUrl: 'http://unused.invalid'),
    LocalMediaStorageService(),
    UserPreferences.defaults(),
  );

  final attempts = <String>[];
  final downloads = <Completer<String>>[];

  @override
  Future<String> downloadAttachment(ChatMessage message, {
    bool forceRefresh = false,
    CancelToken? cancelToken,
    void Function(int received, int total)? onProgress,
  }) {
    attempts.add(message.id);
    final result = Completer<String>();
    downloads.add(result);
    if (cancelToken != null) {
      unawaited(cancelToken.whenCancel.then((error) {
        if (!result.isCompleted) result.completeError(error);
      }));
    }
    return result.future;
  }
}

void main() {
  testWidgets('download sheet fits a narrow screen and shows the saved destination', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const gallery = MethodChannel('gal');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(gallery, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(gallery, null));
    final temp = Directory.systemTemp.createTempSync('chat-download-test-');
    final source = File(temp.uri.resolve('attachment.jpg').toFilePath());
    source.writeAsBytesSync([1]);
    addTearDown(() {
      source.deleteSync();
      temp.deleteSync();
    });
    final repo = _TransferRepository();
    final container = ProviderContainer(overrides: [
      chatRepositoryProvider.overrideWithValue(repo),
      currentUserProvider.overrideWithValue(null),
    ]);
    addTearDown(container.dispose);
    final queue = container.read(chatDownloadQueueProvider.notifier);
    queue.enqueue([ChatMessage.fromJson({
      'id': 'file',
      'conversationId': 'chat',
      'senderId': 'peer',
      'messageType': 'image',
      'fileName': '2026-11-long-workplace-attachment-name.jpg',
      'fileUrl': '/file/file',
    })]);
    repo.downloads.single.complete(source.path);

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: Center(child: ChatDownloadQueueButton())),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('تنزيلات الشات'));
    await tester.pumpAndSettle();

    expect(find.text('تم الحفظ'), findsOneWidget);
    expect(find.text('مكان الحفظ: معرض الصور (iSmart Messenger)'), findsOneWidget);
    expect(find.byTooltip('فتح الملف'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('queued downloads and failed rows survive closing the chat view', () async {
    final repo = _TransferRepository();
    final container = ProviderContainer(overrides: [
      chatRepositoryProvider.overrideWithValue(repo),
      currentUserProvider.overrideWithValue(null),
    ]);
    addTearDown(container.dispose);
    final listener = container.listen(chatDownloadQueueProvider, (_, _) {});
    final queue = container.read(chatDownloadQueueProvider.notifier);
    ChatMessage file(String id) => ChatMessage.fromJson({
      'id': id, 'conversationId': 'chat', 'senderId': 'peer',
      'messageType': 'file', 'fileName': '$id.pdf', 'fileUrl': '/file/$id',
    });
    queue.enqueue([file('first'), file('second')]);
    expect(repo.attempts, ['first']);
    listener.close();

    repo.downloads.first.completeError(StateError('connection lost'));
    await Future<void>.delayed(Duration.zero);
    expect(repo.attempts, ['first', 'second']);
    repo.downloads[1].completeError(StateError('connection lost'));
    await Future<void>.delayed(Duration.zero);

    expect(container.read(chatDownloadQueueProvider).map((entry) => entry.status.name),
      ['failed', 'failed']);
    queue.retryFailed();
    expect(repo.attempts, ['first', 'second', 'first']);
    queue.stop();
    await Future<void>.delayed(Duration.zero);
  });

  test('cancelling the active row leaves the next file queued and starts it', () async {
    final repo = _TransferRepository();
    final container = ProviderContainer(overrides: [
      chatRepositoryProvider.overrideWithValue(repo),
      currentUserProvider.overrideWithValue(null),
    ]);
    addTearDown(container.dispose);
    final queue = container.read(chatDownloadQueueProvider.notifier);
    ChatMessage file(String id) => ChatMessage.fromJson({
      'id': id, 'conversationId': 'chat', 'senderId': 'peer',
      'messageType': 'file', 'fileName': '$id.pdf', 'fileUrl': '/file/$id',
    });
    queue.enqueue([file('one'), file('skip'), file('next')]);
    queue.cancelFile('skip');
    queue.cancelFile('one');
    await Future<void>.delayed(Duration.zero);
    expect(repo.attempts, ['one', 'next']);
    expect(container.read(chatDownloadQueueProvider).map((entry) => entry.status.name),
      ['cancelled', 'cancelled', 'downloading']);
    queue.stop();
    await Future<void>.delayed(Duration.zero);
  });
}
