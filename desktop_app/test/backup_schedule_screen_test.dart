import 'dart:async';

import 'package:desktop_app/features/admin/data/backup_repository.dart';
import 'package:desktop_app/features/admin/models/backup_archive.dart';
import 'package:desktop_app/features/admin/presentation/backup_screen.dart';
import 'package:desktop_app/features/chat/data/chat_socket_service.dart';
import 'package:desktop_app/shared/providers/providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Repository extends Fake implements BackupRepository {
  int scheduled = 0;
  int archiveReads = 0;
  BackupJob? job;

  @override
  Future<List<BackupArchive>> listBackups() async {
    archiveReads++;
    return [];
  }

  @override
  Future<BackupJob?> latestBackupJob() async => job;

  @override
  Future<BackupJob> scheduleBackup() async {
    scheduled++;
    return job = const BackupJob(
      id: 'requested:fixture',
      status: 'scheduled',
      localSchedule: '٦ ديسمبر، ٥:٠٠ م',
    );
  }
}

class _Socket extends Fake implements ChatSocketService {
  @override
  final Stream<ChatSocketEvent> events;

  _Socket(this.events);
}

void main() {
  testWidgets(
    'accepts scheduling and refreshes the archive list after completion',
    (tester) async {
      final repository = _Repository();
      final jobEvents = StreamController<ChatSocketEvent>.broadcast();
      addTearDown(jobEvents.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            backupRepositoryProvider.overrideWithValue(repository),
            chatSocketServiceProvider.overrideWithValue(
              _Socket(jobEvents.stream),
            ),
            currentUserProvider.overrideWithValue(null),
          ],
          child: const MaterialApp(
            locale: Locale('ar'),
            supportedLocales: [Locale('ar'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Scaffold(body: BackupScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('جدولة نسخة احتياطية'));
      await tester.pumpAndSettle();
      expect(repository.scheduled, 1);
      expect(find.text('النسخ الاحتياطي مجدول'), findsOneWidget);
      expect(find.textContaining('الساعة ٥ مساءً'), findsOneWidget);
      expect(repository.archiveReads, 1);

      repository.job = const BackupJob(
        id: 'requested:fixture',
        status: 'completed',
        localSchedule: '٦ ديسمبر، ٥:٠٠ م',
        archiveName: 'backup_requested.zip',
      );
      jobEvents.add(
        const ChatSocketEvent(type: 'backup_job_updated', payload: {}),
      );
      await tester.pumpAndSettle();
      expect(find.text('اكتمل النسخ الاحتياطي'), findsOneWidget);
      expect(repository.archiveReads, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
