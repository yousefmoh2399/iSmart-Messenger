import 'package:desktop_app/features/admin/data/update_management_repository.dart';
import 'package:desktop_app/features/admin/models/update_management_models.dart';
import 'package:desktop_app/features/admin/presentation/version_rules_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

class _Repository extends Fake implements UpdateManagementRepository {
  final rules = <String, ManagedVersionRule>{};

  @override
  Future<ManagedVersionRules> listVersionRules() async =>
      ManagedVersionRules(rules.values.toList(), const [
        ManagedVersionRule(platform: 'windows', version: '1.1.20'),
        ManagedVersionRule(platform: 'android', version: '1.1.20'),
      ], const []);

  @override
  Future<void> saveVersionRule({
    required String platform,
    required String version,
    bool? blocked,
    String? minimumVersion,
    String? downloadUrl,
    String? releaseId,
  }) async {
    final key = '$platform:$version';
    final previous = rules[key];
    rules[key] = ManagedVersionRule(
      platform: platform,
      version: version,
      blocked: blocked ?? previous?.blocked ?? false,
      minimumVersion: minimumVersion ?? previous?.minimumVersion,
      downloadUrl: downloadUrl ?? previous?.downloadUrl,
      releaseId: releaseId ?? previous?.releaseId,
    );
  }
}

void main() {
  testWidgets('register, block and restore one Windows version from the page', (
    tester,
  ) async {
    final repository = _Repository();
    final installer = ManagedUpdateRelease.fromJson({
      'id': '507f1f77bcf86cd799439011',
      'version': '1.1.25',
      'installerKind': 'exe',
      'fileName': 'Setup.exe',
    });
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: VersionRulesScreen(repository: repository, releases: [installer]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(OutlinedButton, 'إضافة'));
    await tester.pumpAndSettle();
    expect(repository.rules['windows:1.1.20']?.blocked, false);

    await tester.tap(find.text('إضافة إصدار'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '1.1.22');
    await tester.tap(find.widgetWithText(FilledButton, 'إضافة'));
    await tester.pumpAndSettle();
    expect(repository.rules['windows:1.1.22']?.blocked, false);

    final row = find.widgetWithText(ListTile, '1.1.20');
    final menu = find.descendant(
      of: row,
      matching: find.byType(PopupMenuButton<String>),
    );
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('إيقاف الإصدار'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('مصدر تحديث Windows'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1.1.25 · Setup.exe').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'إيقاف الإصدار'));
    await tester.pumpAndSettle();

    expect(repository.rules['windows:1.1.20']?.blocked, true);
    expect(repository.rules['windows:1.1.20']?.minimumVersion, '1.1.25');
    expect(repository.rules['windows:1.1.22']?.blocked, false);
    expect(find.textContaining('موقوف'), findsOneWidget);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('إلغاء إيقاف الإصدار'));
    await tester.pumpAndSettle();
    expect(repository.rules['windows:1.1.20']?.blocked, false);

    await tester.tap(find.text('Android'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, 'إضافة'), findsOneWidget);
    expect(find.text('1.1.22'), findsNothing);
  });
}
