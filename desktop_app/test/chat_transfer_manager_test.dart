import 'dart:async';

import 'package:desktop_app/features/chat/data/chat_repository.dart';
import 'package:desktop_app/features/chat/models/chat_models.dart';
import 'package:desktop_app/features/chat/presentation/chat_transfer_manager.dart';
import 'package:desktop_app/shared/providers/providers.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _TransferRepository extends Fake implements ChatRepository {
  final attempts = <String>[];
  final pending = <Completer<String>>[];

  @override
  Future<String> saveAttachmentToLocalStorage(ChatMessage message, {
    String? customSaveDirectory,
    String? targetFilePath,
    CancelToken? cancelToken,
    String? transferId,
    void Function(int received, int total)? onProgress,
  }) {
    attempts.add(message.id);
    final result = Completer<String>();
    pending.add(result);
    if (cancelToken != null) {
      unawaited(cancelToken.whenCancel.then((error) {
        if (!result.isCompleted) result.completeError(error);
      }));
    }
    return result.future;
  }
}

void main() {
  test('stopping one download releases the next and keeps its actual saved path', () async {
    final repo = _TransferRepository();
    final container = ProviderContainer(overrides: [
      chatRepositoryProvider.overrideWithValue(repo),
      currentUserProvider.overrideWithValue(null),
      activeConversationIdProvider.overrideWith((_) => 'chat'),
      chatSectionVisibleProvider.overrideWith((_) => true),
    ]);
    addTearDown(container.dispose);
    final manager = container.read(chatTransferManagerProvider.notifier);
    ChatMessage file(String id) => ChatMessage.fromJson({
      'id': id, 'conversationId': 'chat', 'senderId': 'peer',
      'messageType': 'file', 'fileName': '$id.pdf', 'fileUrl': '/file/$id',
    });
    manager.enqueueDownloads([file('first'), file('next')]);
    manager.cancelTask(container.read(chatTransferManagerProvider).tasks.first.id);
    await Future<void>.delayed(Duration.zero);
    expect(repo.attempts, ['first', 'next']);
    const actualPath = 'C:/Chat Downloads/next (1).pdf';
    repo.pending[1].complete(actualPath);
    await Future<void>.delayed(Duration.zero);

    final tasks = container.read(chatTransferManagerProvider).tasks;
    expect(tasks.first.status, ChatTransferStatus.failed);
    expect(tasks.last.status, ChatTransferStatus.completed);
    expect(tasks.last.savedPath, actualPath);
  });
}
