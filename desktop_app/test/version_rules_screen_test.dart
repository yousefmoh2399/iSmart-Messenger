import 'package:desktop_app/features/admin/data/update_management_repository.dart';
import 'package:desktop_app/features/admin/models/update_management_models.dart';
import 'package:desktop_app/features/admin/presentation/version_rules_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

class _Repository extends Fake implements UpdateManagementRepository {
  final rules = <String, ManagedVersionRule>{};
  ManagedVersionPolicy? replacement;
  int settingsSaves = 0;

  @override
  Future<List<ManagedVersionPolicy>> listVersionPolicies() async => [
    if (replacement != null) replacement!,
  ];

  @override
  Future<ManagedVersionPolicy?> saveVersionPolicy({
    required String platform,
    required bool enabled,
    required String minimumVersion,
    required String downloadUrl,
    required bool blockUnknown,
    String? releaseId,
    bool? floorEnabled,
  }) async {
    settingsSaves++;
    return replacement = ManagedVersionPolicy(
      platform: platform,
      minimumVersion: minimumVersion,
      downloadUrl: downloadUrl,
      blockUnknown: blockUnknown,
      releaseId: releaseId,
      floorEnabled: floorEnabled!,
    );
  }

  @override
  Future<ManagedVersionRules> listVersionRules() async => ManagedVersionRules(
    rules.values.toList(),
    const [
      ManagedVersionRule(platform: 'windows', version: '1.1.20'),
      ManagedVersionRule(platform: 'android', version: '1.1.20'),
    ],
    [if (replacement != null) replacement!],
    replacements: [if (replacement != null) replacement!],
  );

  @override
  Future<void> saveVersionRule({
    required String platform,
    required String version,
    bool? blocked,
    String? minimumVersion,
    String? downloadUrl,
    String? releaseId,
  }) async {
    expect(minimumVersion, isNull);
    expect(downloadUrl, isNull);
    expect(releaseId, isNull);
    final key = '$platform:$version';
    rules[key] = ManagedVersionRule(
      platform: platform,
      version: version,
      blocked: blocked ?? false,
    );
  }
}

void main() {
  testWidgets(
    'one destination controls two independent rows without extra dialogs',
    (tester) async {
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
          home: VersionRulesScreen(
            repository: repository,
            releases: [installer],
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('إعداد النسخة البديلة'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('مصدر تحديث Windows'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1.1.25 · Setup.exe').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'حفظ'));
      await tester.pumpAndSettle();
      expect(repository.settingsSaves, 1);
      expect(repository.replacement?.minimumVersion, '1.1.25');
      expect(repository.replacement?.floorEnabled, isFalse);

      await tester.tap(find.text('إضافة إصدار'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '1.1.22');
      await tester.tap(find.widgetWithText(FilledButton, 'إضافة'));
      await tester.pumpAndSettle();

      Finder rowButton(String version, String label) => find.descendant(
        of: find.widgetWithText(ListTile, version),
        matching: find.widgetWithText(OutlinedButton, label),
      );
      for (final version in ['1.1.20', '1.1.22']) {
        await tester.ensureVisible(rowButton(version, 'إيقاف'));
        await tester.tap(rowButton(version, 'إيقاف'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(repository.rules['windows:$version']?.blocked, true);
      }

      await tester.tap(rowButton('1.1.20', 'سماح'));
      await tester.pumpAndSettle();
      expect(repository.rules['windows:1.1.20']?.blocked, false);
      expect(repository.rules['windows:1.1.22']?.blocked, true);
      expect(repository.settingsSaves, 1);

      await tester.tap(find.text('Android'));
      await tester.pumpAndSettle();
      expect(find.text('1.1.22'), findsNothing);
      expect(
        tester.widget<OutlinedButton>(rowButton('1.1.20', 'إيقاف')).onPressed,
        isNull,
      );
    },
  );
}
