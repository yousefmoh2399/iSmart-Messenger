import 'dart:async';

import 'package:dio/dio.dart';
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
    return result.future;
  }
}

void main() {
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
    repo.downloads[2].completeError(StateError('stopped'));
    await Future<void>.delayed(Duration.zero);
  });
}
