import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;

import '../../../shared/providers/providers.dart';
import '../../../shared/services/web_platform_bridge.dart' as web_bridge;
import '../models/chat_models.dart';
import '../utils/chat_attachment_policy.dart';

enum ChatTransferType { upload, download }

enum ChatTransferStatus { queued, running, completed, failed }

class ChatTransferTask {
  const ChatTransferTask({
    required this.id,
    required this.conversationId,
    required this.fileName,
    required this.type,
    required this.progress,
    required this.status,
    required this.createdAt,
    this.messageId,
    this.savedPath,
    this.errorMessage,
  });

  final String id;
  final String conversationId;
  final String? messageId;
  final String fileName;
  final ChatTransferType type;
  final double progress;
  final ChatTransferStatus status;
  final DateTime createdAt;
  final String? savedPath;
  final String? errorMessage;

  bool get isRunning => status == ChatTransferStatus.running;
  bool get isCompleted => status == ChatTransferStatus.completed;
  bool get isFailed => status == ChatTransferStatus.failed;
  bool get isUpload => type == ChatTransferType.upload;
  bool get isDownload => type == ChatTransferType.download;

  ChatTransferTask copyWith({
    double? progress,
    ChatTransferStatus? status,
    String? savedPath,
    String? errorMessage,
  }) {
    return ChatTransferTask(
      id: id,
      conversationId: conversationId,
      messageId: messageId,
      fileName: fileName,
      type: type,
      progress: progress ?? this.progress,
      status: status ?? this.status,
      createdAt: createdAt,
      savedPath: savedPath ?? this.savedPath,
      errorMessage: errorMessage ?? this.errorMessage,
    );
  }
}

class ChatTransferManagerState {
  const ChatTransferManagerState({
    this.tasks = const <ChatTransferTask>[],
  });

  final List<ChatTransferTask> tasks;

  List<ChatTransferTask> get activeTasks =>
      tasks.where((t) => t.isRunning).toList(growable: false);

  List<ChatTransferTask> activeForConversation(String conversationId) =>
      tasks
          .where((t) => t.conversationId == conversationId && t.isRunning)
          .toList(growable: false);

  List<ChatTransferTask> recentOrActiveForConversation(String conversationId) =>
      tasks
          .where((t) => t.conversationId == conversationId)
          .toList(growable: false);

  List<ChatTransferTask> activeInOtherConversations(String conversationId) =>
      tasks
          .where((t) => t.conversationId != conversationId && t.isRunning)
          .toList(growable: false);

  bool isDownloadingMessage(String messageId) => tasks.any(
        (t) =>
            t.isDownload &&
            t.isRunning &&
            t.messageId != null &&
            t.messageId == messageId,
      );

  ChatTransferManagerState copyWith({
    List<ChatTransferTask>? tasks,
  }) {
    return ChatTransferManagerState(
      tasks: tasks ?? this.tasks,
    );
  }
}

class ChatTransferManager extends Notifier<ChatTransferManagerState> {
  int _taskCounter = 0;
  int _lastProgressUpdateTimestamp = 0;
  final Map<String, Timer> _cleanupTimers = <String, Timer>{};
  final Map<String, CancelToken> _activeCancelTokens = <String, CancelToken>{};
  final _downloadSources = <String, ChatMessage>{};
  bool _drainingDownloads = false;
  int _generation = 0;

  void enqueueDownloads(Iterable<ChatMessage> files) {
    for (final file in files) {
      if (file.isDeleted || !file.attachmentDownloadAllowed || state.tasks.any((task) =>
          task.messageId == file.id && (task.isRunning || task.status == ChatTransferStatus.queued))) continue;
      final id = _nextTaskId('download');
      _downloadSources[id] = file;
      _upsertTask(ChatTransferTask(id: id, conversationId: file.conversationId,
        messageId: file.id, fileName: file.fileName ?? 'مرفق', type: ChatTransferType.download,
        status: ChatTransferStatus.queued, progress: 0, createdAt: DateTime.now()));
    }
    unawaited(_drainDownloads());
  }

  Future<void> _drainDownloads() async {
    if (_drainingDownloads) return;
    _drainingDownloads = true;
    final generation = _generation;
    try {
      while (generation == _generation) {
        final next = state.tasks.where((task) => task.status == ChatTransferStatus.queued).firstOrNull;
        if (next == null) return;
        final source = _downloadSources[next.id];
        if (source == null) {
          dismissTask(next.id);
          continue;
        }
        await startDownload(message: source, queuedTaskId: next.id);
        if (generation != _generation) return;
        if (state.tasks.any((task) => task.id == next.id && task.status == ChatTransferStatus.queued)) {
          _upsertTask(next.copyWith(status: ChatTransferStatus.failed, errorMessage: 'تعذّر حفظ الملف'));
        }
      }
    } finally {
      if (generation == _generation) _drainingDownloads = false;
    }
  }

  void retryDownload(String id) {
    final source = _downloadSources[id];
    if (source == null) return;
    dismissTask(id);
    enqueueDownloads([source]);
  }

  void stopDownloads() {
    for (final task in [...state.tasks]) {
      if (task.isDownload && (task.isRunning || task.status == ChatTransferStatus.queued)) cancelTask(task.id);
    }
  }

  void cancelTask(String taskId) {
    _cleanupTimers.remove(taskId)?.cancel();
    final cancelToken = _activeCancelTokens.remove(taskId);
    cancelToken?.cancel('تم إلغاء النقل من قبل المستخدم.');
    if (cancelToken != null && kIsWeb && web_bridge.isElectron()) {
      unawaited(web_bridge.cancelElectronDownload(taskId));
      unawaited(web_bridge.cancelElectronUpload(taskId));
    }
    final idx = state.tasks.indexWhere((t) => t.id == taskId);
    if (idx != -1) {
      final task = state.tasks[idx];
      _upsertTask(
        task.copyWith(
          status: ChatTransferStatus.failed,
          errorMessage: task.isUpload ? 'تم إلغاء الرفع' : 'تم إلغاء التحميل',
        ),
      );
      if (task.isUpload) _scheduleTaskCleanup(taskId, delay: const Duration(seconds: 2));
    }
  }

  @override
  ChatTransferManagerState build() {
    ref.watch(currentUserProvider.select((user) => user?.id));
    ref.onDispose(() {
      _generation++;
      _drainingDownloads = false;
      for (final token in _activeCancelTokens.values) {
        token.cancel();
      }
      _activeCancelTokens.clear();
      _downloadSources.clear();
      for (final timer in _cleanupTimers.values) {
        timer.cancel();
      }
      _cleanupTimers.clear();
    });
    return const ChatTransferManagerState();
  }

  String _nextTaskId(String prefix) {
    _taskCounter++;
    return '${prefix}_${DateTime.now().microsecondsSinceEpoch}_$_taskCounter';
  }

  void _upsertTask(ChatTransferTask task) {
    final current = state.tasks;
    final idx = current.indexWhere((t) => t.id == task.id);
    if (idx == -1) {
      state = state.copyWith(tasks: <ChatTransferTask>[...current, task]);
    } else {
      final next = List<ChatTransferTask>.from(current);
      next[idx] = task;
      state = state.copyWith(tasks: next);
    }
  }

  void _updateTaskProgress(String taskId, double progress) {
    final current = state.tasks;
    final idx = current.indexWhere((t) => t.id == taskId);
    if (idx == -1) return;
    final existing = current[idx];
    final clamped = progress.clamp(0.0, 1.0).toDouble();
    final now = DateTime.now().millisecondsSinceEpoch;
    // Throttle progress updates to at most ~8 FPS (120ms) or at least 2% change, unless complete (1.0).
    // Prevents hundreds of Riverpod rebuilds per second during fast background transfers.
    if (clamped < 1.0) {
      if ((existing.progress - clamped).abs() < 0.02 || (now - _lastProgressUpdateTimestamp < 120)) {
        return;
      }
    }
    _lastProgressUpdateTimestamp = now;
    final next = List<ChatTransferTask>.from(current);
    next[idx] = existing.copyWith(progress: clamped);
    state = state.copyWith(tasks: next);
  }

  void dismissTask(String taskId) {
    _cleanupTimers.remove(taskId)?.cancel();
    _downloadSources.remove(taskId);
    state = state.copyWith(
      tasks: state.tasks.where((t) => t.id != taskId).toList(growable: false),
    );
  }

  void _scheduleTaskCleanup(
    String taskId, {
    Duration delay = const Duration(seconds: 4),
  }) {
    _cleanupTimers.remove(taskId)?.cancel();
    _cleanupTimers[taskId] = Timer(delay, () {
      _cleanupTimers.remove(taskId);
      dismissTask(taskId);
    });
  }

  /// Starts a persistent background file upload that continues even if the user
  /// switches conversations, navigates to another tab, or minimizes to tray.
  /// Multiple calls run concurrently without blocking one another.
  Future<bool> startUpload({
    required String conversationId,
    required String sendPath,
    required String displayName,
    required Map<String, dynamic> metadata,
    String? caption,
    Uint8List? fileBytes,
    String? sourceFileName,
    String? replyToMessageId,
    void Function(String errorMessage)? onError,
    VoidCallback? onCompleted,
  }) async {
    if (isChatAttachmentExtensionBlocked(sendPath)) {
      onError?.call(kChatBlockedAttachmentUserMessage);
      return false;
    }

    final taskId = _nextTaskId('upload');
    final cancelToken = CancelToken();
    _activeCancelTokens[taskId] = cancelToken;
    final task = ChatTransferTask(
      id: taskId,
      conversationId: conversationId,
      fileName: displayName,
      type: ChatTransferType.upload,
      progress: 0.0,
      status: ChatTransferStatus.running,
      createdAt: DateTime.now(),
    );
    _upsertTask(task);

    try {
      await ref
          .read(conversationMessagesControllerProvider(conversationId).notifier)
          .sendFile(
            sendPath,
            fileBytes: fileBytes,
            sourceFileName: sourceFileName ?? displayName,
            content: caption,
            replyToMessageId: replyToMessageId,
            customFileName: displayName,
            metadata: metadata,
            transferId: taskId,
            cancelToken: cancelToken,
            onProgress: (sent, total) {
              final fraction =
                  total <= 0 ? 0.0 : (sent / total).clamp(0.0, 1.0).toDouble();
              _updateTaskProgress(taskId, fraction);
            },
          );

      _upsertTask(
        task.copyWith(
          progress: 1.0,
          status: ChatTransferStatus.completed,
        ),
      );
      _scheduleTaskCleanup(taskId, delay: const Duration(seconds: 2));
      onCompleted?.call();

      final activeConvId = ref.read(activeConversationIdProvider);
      final isSectionVisible = ref.read(chatSectionVisibleProvider);
      if (activeConvId != conversationId || !isSectionVisible) {
        unawaited(
          ref
              .read(localNotificationServiceProvider)
              .showIncomingMessage(
                title: 'اكتمل رفع الملف',
                body: 'تم إرسال "$displayName" بنجاح في الشات.',
                requestAttention: false,
              )
              .catchError((_) {}),
        );
      }

      return true;
    } catch (error) {
      _activeCancelTokens.remove(taskId);
      if (cancelToken.isCancelled) {
        _upsertTask(
          task.copyWith(
            status: ChatTransferStatus.failed,
            errorMessage: 'تم إلغاء الرفع',
          ),
        );
        _scheduleTaskCleanup(taskId, delay: const Duration(seconds: 2));
        return false;
      }
      final errMsg = messageFromChatDioError(error);
      _upsertTask(
        task.copyWith(
          status: ChatTransferStatus.failed,
          errorMessage: errMsg,
        ),
      );
      _scheduleTaskCleanup(taskId, delay: const Duration(seconds: 6));
      onError?.call(errMsg);
      return false;
    } finally {
      _activeCancelTokens.remove(taskId);
    }
  }

  /// Starts a persistent background file download to the user's configured
  /// local storage directory. Continues even if the user leaves the chat or
  /// minimizes the window, and supports downloading multiple files simultaneously.
  Future<String?> startDownload({
    required ChatMessage message,
    String? targetFilePath,
    bool openAfterDownload = false,
    void Function(String savedPath)? onCompleted,
    void Function(String errorMessage)? onError,
    void Function(String taskId)? onStarted,
    String? queuedTaskId,
  }) async {
    final existingRunning = state.tasks
        .where(
          (t) =>
              t.isDownload &&
              t.isRunning &&
              t.messageId != null &&
              t.messageId == message.id,
        )
        .firstOrNull;
    if (existingRunning != null) {
      // Already downloading this exact message in parallel; avoid duplicate file write collision
      return null;
    }

    final fileName = targetFilePath != null
        ? p.basename(targetFilePath)
        : (message.fileName ?? 'مرفق');
    final taskId = queuedTaskId ?? _nextTaskId('download');
    final generation = _generation;
    _downloadSources[taskId] = message;
    final task = ChatTransferTask(
      id: taskId,
      conversationId: message.conversationId,
      messageId: message.id,
      fileName: fileName,
      type: ChatTransferType.download,
      progress: 0.0,
      status: ChatTransferStatus.running,
      createdAt: DateTime.now(),
    );
    _upsertTask(task);

    final cancelToken = CancelToken();
    _activeCancelTokens[taskId] = cancelToken;
    onStarted?.call(taskId);

    try {
      final repo = ref.read(chatRepositoryProvider);
      final savedPath = await repo.saveAttachmentToLocalStorage(
        message,
        customSaveDirectory: targetFilePath != null ? p.dirname(targetFilePath) : null,
        targetFilePath: targetFilePath,
        cancelToken: cancelToken,
        transferId: taskId,
        onProgress: (received, total) {
          final fraction =
              total <= 0 ? 0.0 : (received / total).clamp(0.0, 1.0).toDouble();
          if (generation == _generation && !cancelToken.isCancelled) _updateTaskProgress(taskId, fraction);
        },
      );

      if (generation != _generation) return null;
      _activeCancelTokens.remove(taskId);

      _upsertTask(
        task.copyWith(
          progress: 1.0,
          status: ChatTransferStatus.completed,
          savedPath: savedPath,
        ),
      );

      if (openAfterDownload && savedPath.isNotEmpty) {
        await openDownloadedFilePath(savedPath);
      }

      onCompleted?.call(savedPath);

      final activeConvId = ref.read(activeConversationIdProvider);
      final isSectionVisible = ref.read(chatSectionVisibleProvider);
      if (activeConvId != message.conversationId || !isSectionVisible) {
        final savedBaseName =
            savedPath.isNotEmpty ? p.basename(savedPath) : fileName;
        unawaited(
          ref
              .read(localNotificationServiceProvider)
              .showIncomingMessage(
                title: 'اكتمل تحميل الملف',
                body: openAfterDownload
                    ? 'تم حفظ وفتح "$savedBaseName" بنجاح.'
                    : 'تم حفظ "$savedBaseName" في مجلد الملفات بنجاح.',
                requestAttention: false,
              )
              .catchError((_) {}),
        );
      }

      return savedPath;
    } catch (error) {
      if (generation != _generation) return null;
      _activeCancelTokens.remove(taskId);
      if (cancelToken.isCancelled) {
        return null;
      }
      final errMsg = 'تعذّر حفظ الملف. تحقق من الاتصال أو مجلد الحفظ.';
      _upsertTask(
        task.copyWith(
          status: ChatTransferStatus.failed,
          errorMessage: errMsg,
        ),
      );
      onError?.call(errMsg);
      return null;
    }
  }

  static Future<bool> openDownloadedFilePath(String localPath) async {
    if (localPath.trim().isEmpty) return false;
    if (kIsWeb) {
      if (web_bridge.isElectron()) {
        return web_bridge.openElectronLocalFile(localPath);
      }
      return true;
    }

    final openResult = await OpenFilex.open(localPath);
    if (openResult.type == ResultType.done) {
      return true;
    }
    if (Platform.isWindows) {
      try {
        final result = await Process.run(
          'cmd',
          ['/c', 'start', '', localPath],
          runInShell: true,
        );
        return result.exitCode == 0;
      } catch (_) {}
    }
    return false;
  }

  static Future<void> revealDownloadedFileInFolder(String filePath) async {
    if (filePath.trim().isEmpty) return;
    if (kIsWeb) {
      if (web_bridge.isElectron()) {
        try {
          await web_bridge.openElectronInboxFileLocation(filePath);
        } catch (_) {
          await web_bridge.openElectronLocalFile(p.dirname(filePath));
        }
      }
      return;
    }
    if (Platform.isWindows) {
      try {
        await Process.run('explorer.exe', ['/select,', filePath]);
        return;
      } catch (_) {}
    }
    try {
      await OpenFilex.open(p.dirname(filePath));
    } catch (_) {}
  }
}

final chatTransferManagerProvider =
    NotifierProvider<ChatTransferManager, ChatTransferManagerState>(
      ChatTransferManager.new,
    );

class ChatTransferQueueButton extends ConsumerWidget {
  const ChatTransferQueueButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(chatTransferManagerProvider.select((state) =>
        state.tasks.where((task) => task.isDownload && !task.isCompleted).length));
    return IconButton(
      tooltip: 'تنزيلات الشات',
      icon: Badge(isLabelVisible: count > 0, label: Text('$count'),
        child: const Icon(Icons.download_outlined)),
      onPressed: () => showChatTransfers(context),
    );
  }
}

Future<void> showChatTransfers(BuildContext context) async {
  await showDialog<void>(
    context: context,
    builder: (context) => Consumer(builder: (context, ref, _) {
      final tasks = ref.watch(chatTransferManagerProvider).tasks.reversed.toList();
      final manager = ref.read(chatTransferManagerProvider.notifier);
      return AlertDialog(
        title: const Text('نقل ملفات الشات'),
        content: SizedBox(
          width: 560,
          height: 360,
          child: tasks.isEmpty
              ? const Center(child: Text('لم تبدأ أي عمليات نقل بعد.'))
              : ListView.separated(
                  itemCount: tasks.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final task = tasks[index];
                    final status = switch (task.status) {
                      ChatTransferStatus.queued => 'في انتظار التنزيل',
                      ChatTransferStatus.running => task.isUpload ? 'جارٍ الرفع' : 'جارٍ التنزيل',
                      ChatTransferStatus.completed => task.savedPath ?? 'اكتمل النقل',
                      ChatTransferStatus.failed => task.errorMessage ?? 'تعذّر نقل الملف',
                    };
                    return ListTile(
                      leading: Icon(task.isFailed ? Icons.error_outline : Icons.insert_drive_file_outlined),
                      title: Text(task.fileName, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: task.isRunning
                          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(status),
                              LinearProgressIndicator(value: task.progress > 0 ? task.progress : null),
                            ])
                          : Text(status, maxLines: 2, overflow: TextOverflow.ellipsis),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        if (task.isFailed && task.isDownload)
                          IconButton(tooltip: 'إعادة المحاولة', icon: const Icon(Icons.refresh),
                            onPressed: () => manager.retryDownload(task.id)),
                        if (task.isCompleted && task.savedPath != null)
                          IconButton(tooltip: 'عرض في المجلد', icon: const Icon(Icons.folder_open),
                            onPressed: () => ChatTransferManager.revealDownloadedFileInFolder(task.savedPath!)),
                        IconButton(
                          tooltip: task.isRunning || task.status == ChatTransferStatus.queued ? 'إيقاف' : 'إزالة من القائمة',
                          icon: const Icon(Icons.close),
                          onPressed: () => task.isRunning || task.status == ChatTransferStatus.queued
                              ? manager.cancelTask(task.id) : manager.dismissTask(task.id),
                        ),
                      ]),
                    );
                  },
                ),
        ),
        actions: [
          if (tasks.any((task) => task.isDownload &&
              (task.isRunning || task.status == ChatTransferStatus.queued)))
            TextButton(onPressed: manager.stopDownloads, child: const Text('إيقاف التنزيلات')),
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('إغلاق')),
        ],
      );
    }),
  );
}
