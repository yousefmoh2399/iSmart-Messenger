import 'dart:async';
import 'package:mobile_app/core/localization/app_strings.dart';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:mobile_app/core/localization/app_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as path;

import '../../../shared/providers/providers.dart';
import '../data/chat_attachment_storage.dart';
import '../models/chat_models.dart';

enum _DownloadStatus { queued, downloading, saved, failed, cancelled }

class _Download {
  const _Download(this.message, this.status, {this.progress, this.destination, this.openPath, this.refresh = false});

  final ChatMessage message;
  final _DownloadStatus status;
  final double? progress;
  final bool refresh;
  final String? destination;
  final String? openPath;
  bool get canRetry => status == _DownloadStatus.failed || status == _DownloadStatus.cancelled;
}

final chatDownloadQueueProvider =
    NotifierProvider<ChatDownloadQueue, List<_Download>>(ChatDownloadQueue.new);

class ChatDownloadQueue extends Notifier<List<_Download>> {
  CancelToken? _cancelToken;
  String? _activeMessageId;
  var _generation = 0;
  var _running = false;

  @override
  List<_Download> build() {
    ref.watch(currentUserProvider.select((user) => user?.id));
    ref.onDispose(() {
      _generation++;
      _running = false;
      _cancelToken?.cancel();
      _cancelToken = null;
      _activeMessageId = null;
    });
    return const [];
  }

  void enqueue(Iterable<ChatMessage> messages, {bool refresh = false}) {
    final downloads = {for (final entry in state) entry.message.id: entry};
    for (final message in messages) {
      if (message.isDeleted || !message.attachmentDownloadAllowed) continue;
      final previous = downloads[message.id]?.status;
      if (previous == _DownloadStatus.queued || previous == _DownloadStatus.downloading ||
          (previous == _DownloadStatus.saved && !refresh)) continue;
      downloads[message.id] = _Download(message, _DownloadStatus.queued, refresh: refresh);
    }
    state = downloads.values.toList();
    unawaited(_drain());
  }

  void retryFailed() => enqueue(
    state.where((entry) => entry.canRetry).map((entry) => entry.message),
  );

  void clearCompleted() {
    state = state.where((entry) => entry.status != _DownloadStatus.saved).toList();
  }

  void cancelFile(String id) {
    if (_activeMessageId == id) {
      _cancelToken?.cancel();
      return;
    }
    state = [
      for (final entry in state)
        if (entry.message.id == id && entry.status == _DownloadStatus.queued)
          _Download(entry.message, _DownloadStatus.cancelled)
        else entry,
    ];
  }

  void stop() {
    _cancelToken?.cancel();
    state = [
      for (final entry in state)
        if (entry.status == _DownloadStatus.queued)
          _Download(entry.message, _DownloadStatus.cancelled)
        else entry,
    ];
  }

  void _replace(_Download entry) {
    state = [
      for (final existing in state)
        existing.message.id == entry.message.id ? entry : existing,
    ];
  }

  Future<void> _drain() async {
    if (_running) return;
    _running = true;
    final generation = _generation;
    try {
      while (generation == _generation) {
        final next = state.where((entry) => entry.status == _DownloadStatus.queued).firstOrNull;
        if (next == null) return;
        final message = next.message;
        final token = CancelToken();
        _cancelToken = token;
        _activeMessageId = message.id;
        _replace(_Download(message, _DownloadStatus.downloading));
        final stopwatch = Stopwatch()..start();
        try {
          final localPath = await ref.read(chatRepositoryProvider).downloadAttachment(
            message, forceRefresh: next.refresh, cancelToken: token, onProgress: (received, total) {
              if (generation != _generation || token.isCancelled || total <= 0 ||
                  stopwatch.elapsedMilliseconds < 180) return;
              stopwatch.reset();
              _replace(_Download(message, _DownloadStatus.downloading,
                progress: (received / total).clamp(0.0, 1.0).toDouble()));
            },
          );
          if (token.isCancelled) throw token.cancelError!;
          final saved = await saveAttachmentForMobile(message: message, localPath: localPath);
          if (generation == _generation) {
            _replace(_Download(message, _DownloadStatus.saved, destination: saved,
                openPath: path.isAbsolute(saved) ? saved : localPath));
          }
        } catch (_) {
          if (generation == _generation) {
            _replace(_Download(message, token.isCancelled
                ? _DownloadStatus.cancelled : _DownloadStatus.failed));
          }
        }
      }
    } finally {
      if (generation == _generation) {
        _cancelToken = null;
        _activeMessageId = null;
        _running = false;
      }
    }
  }
}

final chatPendingDownloadCountProvider = Provider<int>(
  (ref) => ref.watch(
    chatDownloadQueueProvider.select(
      (entries) => entries
          .where((entry) => entry.status != _DownloadStatus.saved)
          .length,
    ),
  ),
);

class ChatDownloadQueueButton extends ConsumerWidget {
  const ChatDownloadQueueButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(chatPendingDownloadCountProvider);
    return IconButton(
      tooltip: AppStrings.current('تنزيلات الشات'),
      icon: Badge(
        isLabelVisible: active > 0,
        label: AppText('$active'),
        child: const Icon(Icons.download_outlined),
      ),
      onPressed: () => showChatDownloadQueue(context),
    );
  }
}

Future<void> showChatDownloadQueue(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (context) => FractionallySizedBox(
      heightFactor: .78,
      child: Consumer(
        builder: (context, ref, _) {
          final entries = ref.watch(chatDownloadQueueProvider);
          final queue = ref.read(chatDownloadQueueProvider.notifier);
          final theme = Theme.of(context);
          final colors = theme.colorScheme;
          final busy = entries.any(
            (file) =>
                file.status == _DownloadStatus.queued ||
                file.status == _DownloadStatus.downloading,
          );
          return Column(
            children: [
              ListTile(
                leading: Icon(Icons.download_outlined, color: colors.primary),
                title: AppText('تنزيلات الشات', style: theme.textTheme.titleLarge),
                trailing: busy
                    ? TextButton(
                        onPressed: queue.stop,
                        child: const AppText('إيقاف الدفعة'),
                      )
                    : null,
              ),
              if (entries.isEmpty)
                Expanded(
                  child: Center(
                    child: AppText(
                      'لم تبدأ أي تنزيلات بعد.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              else
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                    itemCount: entries.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      final destination = entry.destination;
                      final (icon, status, foreground) = switch (entry.status) {
                        _DownloadStatus.queued => (
                          Icons.schedule_rounded,
                          'في انتظار التنزيل',
                          colors.onSurfaceVariant,
                        ),
                        _DownloadStatus.downloading => (
                          Icons.download_rounded,
                          'جارٍ التنزيل',
                          colors.primary,
                        ),
                        _DownloadStatus.saved => (
                          Icons.check_circle_outline_rounded,
                          'تم الحفظ',
                          colors.primary,
                        ),
                        _DownloadStatus.failed => (
                          Icons.error_outline_rounded,
                          'تعذّر حفظ الملف',
                          colors.error,
                        ),
                        _DownloadStatus.cancelled => (
                          Icons.pause_circle_outline_rounded,
                          'تم إيقاف التنزيل',
                          colors.onSurfaceVariant,
                        ),
                      };
                      final percent = entry.progress == null
                          ? null
                          : (entry.progress! * 100).round();
                      return ListTile(
                        contentPadding: const EdgeInsetsDirectional.fromSTEB(
                          12,
                          4,
                          6,
                          4,
                        ),
                        tileColor: colors.surfaceContainerLow,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(color: colors.outlineVariant),
                        ),
                        leading: Icon(icon, color: foreground, size: 22),
                        title: AppText(
                          entry.message.fileName ?? 'مرفق',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall,
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AppText(
                              entry.status == _DownloadStatus.downloading &&
                                      percent != null
                                  ? '$status · $percent%'
                                  : status,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: foreground,
                              ),
                            ),
                            if (entry.status == _DownloadStatus.saved &&
                                destination != null)
                              AppText(
                                'مكان الحفظ: $destination',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            if (entry.status ==
                                _DownloadStatus.downloading) ...[
                              const SizedBox(height: 6),
                              LinearProgressIndicator(
                                value: entry.progress,
                                minHeight: 4,
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ],
                          ],
                        ),
                        trailing: entry.canRetry
                            ? IconButton(
                                tooltip: AppStrings.current('إعادة المحاولة'),
                                icon: const Icon(Icons.refresh),
                                onPressed: () => queue.enqueue([entry.message]),
                              )
                            : switch (entry.status) {
                                _DownloadStatus.queued ||
                                _DownloadStatus.downloading => IconButton(
                                  tooltip: AppStrings.current('إيقاف هذا الملف'),
                                  icon: const Icon(Icons.close),
                                  onPressed: () =>
                                      queue.cancelFile(entry.message.id),
                                ),
                                _DownloadStatus.saved
                                    when entry.openPath != null =>
                                  IconButton(
                                    tooltip: AppStrings.current('فتح الملف'),
                                    icon: const Icon(Icons.open_in_new),
                                    onPressed: () => _openSavedFile(
                                      context,
                                      entry.openPath!,
                                    ),
                                  ),
                                _ => null,
                              },
                      );
                    },
                  ),
                ),
              SafeArea(
                top: false,
                child: Wrap(
                  children: [
                    if (entries.any((file) => file.canRetry))
                      TextButton(
                        onPressed: queue.retryFailed,
                        child: const AppText('إعادة محاولة الملفات المتعثرة'),
                      ),
                    if (entries.any(
                      (file) => file.status == _DownloadStatus.saved,
                    ))
                      TextButton(
                        onPressed: queue.clearCompleted,
                        child: const AppText('مسح المكتملة'),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

Future<void> _openSavedFile(BuildContext context, String path) async {
  try {
    if ((await OpenFilex.open(path)).type == ResultType.done) return;
  } catch (_) {}
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: AppText('تعذّر فتح الملف. تأكّد إنه موجود وفيه تطبيق يدعم نوعه.'),
      ),
    );
  }
}
