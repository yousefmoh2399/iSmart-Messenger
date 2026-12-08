import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:desktop_app/core/localization/app_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax/iconsax.dart';
import 'package:open_filex/open_filex.dart';

import '../../../core/utils/formatters.dart';
import '../../../shared/providers/providers.dart';
import '../../../shared/widgets/button_loading_indicator.dart';
import '../../../shared/widgets/shimmer_skeleton.dart';
import '../../chat/data/chat_socket_service.dart';
import '../models/backup_archive.dart';
import 'ops_notifications_screen.dart';

class BackupScreen extends ConsumerStatefulWidget {
  const BackupScreen({super.key});

  @override
  ConsumerState<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends ConsumerState<BackupScreen> {
  late Future<List<BackupArchive>> _backupsFuture;
  bool _creating = false;
  bool _loadingJob = false;
  bool _jobRefreshRequested = false;
  bool _jobStatusUnavailable = false;
  BackupJob? _job;
  StreamSubscription<ChatSocketEvent>? _jobEvents;
  int _jobRevision = 0;
  String? _busyBackupName;
  int _downloadedBytes = 0;
  int _downloadTotalBytes = 0;
  bool _restoringUpload = false;
  int _restoreUploadedBytes = 0;
  int _restoreTotalBytes = 0;
  String? _restoreFileName;

  @override
  void initState() {
    super.initState();
    _backupsFuture = _loadBackups();
    _jobEvents = ref.read(chatSocketServiceProvider).events.listen((event) {
      if (event.type == 'backup_job_updated' || event.type == 'socket_connected') {
        unawaited(_refreshJob());
      }
    });
    unawaited(_refreshJob());
  }

  @override
  void dispose() {
    _jobEvents?.cancel();
    super.dispose();
  }

  void _setJob(BackupJob? job) {
    final reloadArchives =
        _job?.pending == true && job?.status == 'completed';
    setState(() {
      _job = job;
      _jobStatusUnavailable = false;
      if (reloadArchives) _backupsFuture = _loadBackups();
    });
  }

  Future<void> _refreshJob() async {
    if (_loadingJob) {
      _jobRefreshRequested = true;
      return;
    }
    _loadingJob = true;
    final revision = _jobRevision;
    try {
      final job = await ref.read(backupRepositoryProvider).latestBackupJob();
      if (mounted && revision == _jobRevision) _setJob(job);
    } catch (_) {
      if (mounted && revision == _jobRevision) {
        setState(() => _jobStatusUnavailable = true);
      }
    } finally {
      _loadingJob = false;
      if (mounted && _jobRefreshRequested) {
        _jobRefreshRequested = false;
        unawaited(_refreshJob());
      }
    }
  }

  Future<List<BackupArchive>> _loadBackups() {
    return ref.read(backupRepositoryProvider).listBackups();
  }

  Future<void> _refresh() async {
    setState(() {
      _backupsFuture = _loadBackups();
    });
    await Future.wait([_backupsFuture, _refreshJob()]);
  }

  Future<void> _createBackup() async {
    if (_creating) {
      return;
    }
    setState(() => _creating = true);
    try {
      final job = await ref.read(backupRepositoryProvider).scheduleBackup();
      if (!mounted) {
        return;
      }
      _jobRevision++;
      _setJob(job);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: AppText(job.status == 'scheduled'
              ? 'تم تسجيل مهمة النسخ الاحتياطي. تبدأ الساعة ٥ مساءً بتوقيت القاهرة.'
              : 'مهمة النسخ الاحتياطي مسجّلة بالفعل.'),
        ),
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(error.toString())));
    } finally {
      if (mounted) {
        setState(() => _creating = false);
      }
    }
  }

  Future<void> _restoreBackupFromFile() async {
    if (_restoringUpload || _busyBackupName != null) {
      return;
    }
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['zip'],
      allowMultiple: false,
      withData: kIsWeb,
    );
    final pickedFile = picked?.files.single;
    final filePath = pickedFile?.path;
    if (pickedFile == null) {
      return;
    }
    if (!kIsWeb && (filePath == null || filePath.trim().isEmpty)) {
      return;
    }
    if (kIsWeb && pickedFile.bytes == null) {
      return;
    }
    if (!mounted) {
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const AppText('استعادة نسخة احتياطية'),
        content: AppText('سيتم الاستعادة من الملف:\n${pickedFile.name}\nهل تريد المتابعة؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const AppText('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const AppText('استعادة'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) {
      return;
    }

    setState(() {
      _restoringUpload = true;
      _restoreUploadedBytes = 0;
      _restoreTotalBytes = 0;
      _restoreFileName = pickedFile.name;
    });
    try {
      await ref
          .read(backupRepositoryProvider)
          .restoreBackupFromFile(
            filePath ?? pickedFile.name,
            fileBytes: pickedFile.bytes,
            fileName: pickedFile.name,
            onProgress: (sent, total) {
              if (!mounted) return;
              setState(() {
                _restoreUploadedBytes = sent;
                _restoreTotalBytes = total;
              });
            },
          );
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: AppText('تمت استعادة النسخة الاحتياطية بنجاح.')),
      );
      await _refresh();
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(error.toString())));
    } finally {
      if (mounted) {
        setState(() {
          _restoringUpload = false;
          _restoreUploadedBytes = 0;
          _restoreTotalBytes = 0;
          _restoreFileName = null;
        });
      }
    }
  }

  Future<void> _downloadBackup(BackupArchive backup) async {
    if (_busyBackupName != null) {
      return;
    }
    setState(() {
      _busyBackupName = backup.name;
      _downloadedBytes = 0;
      _downloadTotalBytes = 0;
    });
    try {
      final filePath = await ref
          .read(backupRepositoryProvider)
          .downloadBackup(
            backup.name,
            onProgress: (received, total) {
              if (!mounted) {
                return;
              }
              setState(() {
                _downloadedBytes = received;
                _downloadTotalBytes = total;
              });
            },
          );
      if (filePath.isEmpty) {
        return;
      }
      if (!kIsWeb) {
        await OpenFilex.open(filePath);
      }
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText('تم حفظ النسخة: ${backup.name}')));
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(error.toString())));
    } finally {
      if (mounted) {
        setState(() {
          _busyBackupName = null;
          _downloadedBytes = 0;
          _downloadTotalBytes = 0;
        });
      }
    }
  }

  Future<void> _restoreBackup(BackupArchive backup) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const AppText('استعادة نسخة احتياطية'),
        content: AppText(
          'سيتم استبدال قاعدة البيانات والملفات المخزنة بمحتوى "${backup.name}". هل تريد المتابعة؟',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const AppText('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const AppText('استعادة'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }

    setState(() => _busyBackupName = backup.name);
    try {
      await ref
          .read(backupRepositoryProvider)
          .restoreBackup(backupFileName: backup.name, confirmRestore: true);
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: AppText('تمت استعادة النسخة الاحتياطية بنجاح.')),
      );
      await _refresh();
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(error.toString())));
    } finally {
      if (mounted) {
        setState(() => _busyBackupName = null);
      }
    }
  }

  Future<void> _deleteBackup(BackupArchive backup) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const AppText('حذف النسخة الاحتياطية'),
        content: AppText('حذف "${backup.name}"؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const AppText('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const AppText('حذف'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }

    setState(() => _busyBackupName = backup.name);
    try {
      await ref.read(backupRepositoryProvider).deleteBackup(backup.name);
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText('تم حذف النسخة: ${backup.name}')));
      await _refresh();
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(error.toString())));
    } finally {
      if (mounted) {
        setState(() => _busyBackupName = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final job = _job;
    final isAdmin = ref.watch(currentUserProvider)?.role == 'admin';
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: _creating ? null : _createBackup,
                icon: _creating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: ButtonLoadingIndicator(),
                      )
                    : const Icon(Iconsax.document_upload5),
                label: AppText(_creating ? 'جارٍ تسجيل المهمة…' : 'جدولة نسخة احتياطية'),
              ),
              if (isAdmin)
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const OpsNotificationsScreen(channel: 'backup'),
                    ),
                  ),
                  icon: const Icon(Icons.notifications_outlined),
                  label: const AppText('مستلمو إشعارات النسخ'),
                ),
              OutlinedButton.icon(
                onPressed: _restoringUpload ? null : _restoreBackupFromFile,
                icon: _restoringUpload
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: ButtonLoadingIndicator(),
                      )
                    : const Icon(Iconsax.import_1),
                label: AppText(
                  _restoringUpload ? 'جارٍ الاستعادة...' : 'استعادة من ملف',
                ),
              ),
              OutlinedButton.icon(
                onPressed: _refresh,
                icon: const Icon(Iconsax.refresh),
                label: const AppText('تحديث'),
              ),
            ],
          ),
          if (_restoringUpload)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppText(
                        _restoreFileName == null
                            ? 'جارٍ رفع النسخة الاحتياطية...'
                            : 'جارٍ رفع ${_restoreFileName!}',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        value: _restoreTotalBytes > 0
                            ? _restoreUploadedBytes / _restoreTotalBytes
                            : null,
                      ),
                      const SizedBox(height: 6),
                      AppText(
                        _restoreTotalBytes > 0
                            ? '${formatFileSize(_restoreUploadedBytes)} / ${formatFileSize(_restoreTotalBytes)} (${((_restoreUploadedBytes / _restoreTotalBytes) * 100).clamp(0, 100).toStringAsFixed(1)}%)'
                            : 'جارٍ الرفع...',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (job != null)
            Card(
              elevation: 0,
              child: ListTile(
                leading: Icon(switch (job.status) {
                  'completed' => Icons.check_circle_outline,
                  'failed' => Icons.error_outline,
                  'running' => Icons.sync,
                  _ => Icons.schedule,
                }),
                title: AppText(switch (job.status) {
                  'completed' => 'اكتمل النسخ الاحتياطي',
                  'failed' => 'فشلت مهمة النسخ الاحتياطي',
                  'running' => 'النسخ الاحتياطي قيد التنفيذ',
                  _ => 'النسخ الاحتياطي مجدول',
                }),
                subtitle: AppText(
                  job.failure ?? job.archiveName ?? '${job.localSchedule} بتوقيت القاهرة',
                ),
              ),
            ),
          if (_jobStatusUnavailable)
            TextButton.icon(
              onPressed: _refreshJob,
              icon: const Icon(Icons.refresh),
              label: const AppText('تعذّر تحميل حالة مهمة النسخ. أعد المحاولة.'),
            ),
          const SizedBox(height: 16),
          Expanded(
            child: FutureBuilder<List<BackupArchive>>(
              future: _backupsFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return ListView(
                    children: const [
                      ShimmerSkeleton(height: 74, borderRadius: 12),
                      SizedBox(height: 10),
                      ShimmerSkeleton(height: 74, borderRadius: 12),
                      SizedBox(height: 10),
                      ShimmerSkeleton(height: 74, borderRadius: 12),
                    ],
                  );
                }
                if (snapshot.hasError) {
                  return Center(child: AppText(snapshot.error.toString()));
                }

                final backups = snapshot.data ?? const <BackupArchive>[];
                if (backups.isEmpty) {
                  return const Center(child: AppText('لا توجد نسخ احتياطية حتى الآن.'));
                }

                return ListView.separated(
                  itemCount: backups.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final backup = backups[index];
                    final busy = _busyBackupName == backup.name;
                    return Card(
                      child: Column(
                        children: [
                          ListTile(
                            title: AppText(
                              backup.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: AppText(
                              '${formatDate(backup.createdAt)} • ${formatFileSize(backup.size)}',
                            ),
                            trailing: Wrap(
                              spacing: 8,
                              children: [
                                TextButton.icon(
                                  onPressed: busy
                                      ? null
                                      : () => _downloadBackup(backup),
                                  icon: const Icon(Iconsax.document_download5),
                                  label: const AppText('تنزيل'),
                                ),
                                TextButton.icon(
                                  onPressed: busy
                                      ? null
                                      : () => _restoreBackup(backup),
                                  icon: const Icon(Iconsax.refresh5),
                                  label: const AppText('استعادة'),
                                ),
                                TextButton.icon(
                                  onPressed: busy
                                      ? null
                                      : () => _deleteBackup(backup),
                                  icon: const Icon(Iconsax.save_remove),
                                  label: const AppText('حذف'),
                                ),
                              ],
                            ),
                          ),
                          if (busy)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  LinearProgressIndicator(
                                    value: _downloadTotalBytes > 0
                                        ? _downloadedBytes / _downloadTotalBytes
                                        : null,
                                  ),
                                  const SizedBox(height: 6),
                                  AppText(
                                    _downloadTotalBytes > 0
                                        ? '${formatFileSize(_downloadedBytes)} / ${formatFileSize(_downloadTotalBytes)} (${((_downloadedBytes / _downloadTotalBytes) * 100).clamp(0, 100).toStringAsFixed(1)}%)'
                                        : 'جارٍ التنزيل...',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.bodySmall,
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
