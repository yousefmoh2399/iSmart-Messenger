import 'package:desktop_app/features/admin/data/update_management_repository.dart';
import 'package:desktop_app/features/admin/models/update_management_models.dart';
import 'package:desktop_app/features/admin/presentation/version_policy_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

class _Repository extends Fake implements UpdateManagementRepository {
  final policies = <String, ManagedVersionPolicy>{};
  int saves = 0;

  @override
  Future<List<ManagedVersionPolicy>> listVersionPolicies() async =>
      policies.values.toList();

  @override
  Future<ManagedVersionPolicy?> saveVersionPolicy({
    required String platform,
    required bool enabled,
    required String minimumVersion,
    required String downloadUrl,
    required bool blockUnknown,
    String? releaseId,
  }) async {
    saves++;
    if (!enabled) {
      policies.remove(platform);
      return null;
    }
    return policies[platform] = ManagedVersionPolicy(
      platform: platform,
      minimumVersion: minimumVersion,
      downloadUrl: downloadUrl,
      blockUnknown: blockUnknown,
      releaseId: releaseId,
    );
  }
}

void main() {
  testWidgets('admin can validate, enable and roll back the Windows rule', (
    tester,
  ) async {
    final repository = _Repository();
    final release = ManagedUpdateRelease.fromJson({
      'id': '507f1f77bcf86cd799439011',
      'version': '1.1.25',
      'installerKind': 'exe',
      'fileName': 'iSmart Setup.exe',
    });
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: VersionPolicyDialog(
            repository: repository,
            releases: [release],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final enforcement = find.text('إيقاف الإصدارات القديمة');
    final save = find.widgetWithText(FilledButton, 'حفظ');
    await tester.tap(enforcement);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(repository.saves, 0);
    expect(find.text('أدخل رقم إصدار ثابت مثل 1.2.3.'), findsOneWidget);

    expect(
      find.text('اختر مُثبّت Windows أو رابط تحديث مباشر.'),
      findsOneWidget,
    );
    await tester.tap(find.text('مصدر تحديث Windows'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1.1.25 · iSmart Setup.exe').last);
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsOneWidget);
    await tester.tap(save);
    await tester.pumpAndSettle();
    final windows = repository.policies['windows'];
    expect(windows?.minimumVersion, '1.1.25');
    expect(windows?.releaseId, release.id);
    expect(windows?.blockUnknown, isFalse);

    await tester.tap(find.text('Windows'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Android').last);
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsNothing);
    expect(repository.policies.keys, ['windows']);

    await tester.tap(find.text('Android'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Windows').last);
    await tester.pumpAndSettle();
    expect(find.text('1.1.25'), findsOneWidget);
    await tester.tap(enforcement);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(repository.policies, isEmpty);
    expect(repository.saves, 2);

    await tester.tap(enforcement);
    await tester.pumpAndSettle();
    await tester.tap(find.text('مصدر تحديث Windows'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('رابط تحديث مباشر').last);
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.first, '1.1.25');
    await tester.enterText(fields.last, 'http://example.test/');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(repository.saves, 2);
    expect(
      find.text('أدخل رابط HTTPS أو رابط HTTP بعنوان IP داخلي.'),
      findsOneWidget,
    );

    const internalUrl = 'http://172.17.100.218:9999/';
    await tester.enterText(fields.last, internalUrl);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(repository.policies['windows']?.downloadUrl, internalUrl);
    expect(repository.policies['windows']?.releaseId, isNull);
  });
}
