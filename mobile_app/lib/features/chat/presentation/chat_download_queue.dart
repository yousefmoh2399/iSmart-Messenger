import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as path;

import '../../../shared/providers/providers.dart';
import '../data/chat_attachment_storage.dart';
import '../models/chat_models.dart';

enum _DownloadStatus { queued, downloading, saved, failed }

class _Download {
  const _Download(this.message, this.status, {this.progress, this.destination, this.refresh = false});

  final ChatMessage message;
  final _DownloadStatus status;
  final double? progress;
  final bool refresh;
  final String? destination;
}

final chatDownloadQueueProvider =
    NotifierProvider<ChatDownloadQueue, List<_Download>>(ChatDownloadQueue.new);

class ChatDownloadQueue extends Notifier<List<_Download>> {
  CancelToken? _cancelToken;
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
    state.where((entry) => entry.status == _DownloadStatus.failed).map((entry) => entry.message),
  );

  void clearCompleted() {
    state = state.where((entry) => entry.status != _DownloadStatus.saved).toList();
  }

  void stop() {
    _cancelToken?.cancel();
    state = [
      for (final entry in state)
        if (entry.status == _DownloadStatus.queued)
          _Download(entry.message, _DownloadStatus.failed)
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
            _replace(_Download(message, _DownloadStatus.saved, destination: saved));
          }
        } catch (_) {
          if (generation == _generation) _replace(_Download(message, _DownloadStatus.failed));
        }
      }
    } finally {
      if (generation == _generation) {
        _cancelToken = null;
        _running = false;
      }
    }
  }
}

class ChatDownloadQueueButton extends ConsumerWidget {
  const ChatDownloadQueueButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(chatDownloadQueueProvider.select((entries) => entries
        .where((entry) => entry.status != _DownloadStatus.saved).length));
    return IconButton(
      tooltip: 'تنزيلات الشات',
      icon: Badge(isLabelVisible: active > 0, label: Text('$active'),
        child: const Icon(Icons.download_outlined)),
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
      heightFactor: .72,
      child: Consumer(builder: (context, ref, _) {
        final entries = ref.watch(chatDownloadQueueProvider);
        final queue = ref.read(chatDownloadQueueProvider.notifier);
        final busy = entries.any((file) =>
            file.status == _DownloadStatus.queued || file.status == _DownloadStatus.downloading);
        return Column(
          children: [
            ListTile(
              title: Text('تنزيلات الشات', style: Theme.of(context).textTheme.titleLarge),
              trailing: busy ? TextButton(onPressed: queue.stop, child: const Text('إيقاف الدفعة')) : null,
            ),
            if (entries.isEmpty)
              const Expanded(child: Center(child: Text('لم تبدأ أي تنزيلات بعد.')))
            else
              Expanded(child: ListView.separated(
                itemCount: entries.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  final destination = entry.destination;
                  final status = switch (entry.status) {
                    _DownloadStatus.queued => 'في انتظار التنزيل',
                    _DownloadStatus.downloading => 'جارٍ التنزيل',
                    _DownloadStatus.saved => destination ?? 'تم الحفظ',
                    _DownloadStatus.failed => 'تعذّر حفظ الملف',
                  };
                  return ListTile(
                    leading: Icon(entry.status == _DownloadStatus.failed
                        ? Icons.error_outline : Icons.insert_drive_file_outlined),
                    title: Text(entry.message.fileName ?? 'مرفق', maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: entry.status == _DownloadStatus.downloading
                        ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(status), LinearProgressIndicator(value: entry.progress),
                          ])
                        : Text(status, maxLines: 2, overflow: TextOverflow.ellipsis),
                    trailing: entry.status == _DownloadStatus.failed
                        ? IconButton(tooltip: 'إعادة المحاولة', icon: const Icon(Icons.refresh),
                            onPressed: () => queue.enqueue([entry.message]))
                        : destination != null && path.isAbsolute(destination)
                            ? IconButton(tooltip: 'فتح الملف', icon: const Icon(Icons.open_in_new),
                                onPressed: () async {
                                  final result = await OpenFilex.open(destination);
                                  if (result.type != ResultType.done && context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(content: Text('تعذّر فتح الملف.')));
                                  }
                                })
                            : null,
                  );
                },
              )),
            SafeArea(top: false, child: Wrap(children: [
              if (entries.any((file) => file.status == _DownloadStatus.failed))
                TextButton(onPressed: queue.retryFailed, child: const Text('إعادة محاولة الملفات المتعثرة')),
              if (entries.any((file) => file.status == _DownloadStatus.saved))
                TextButton(onPressed: queue.clearCompleted, child: const Text('مسح المكتملة')),
            ])),
          ],
        );
      }),
    ),
  );
}
