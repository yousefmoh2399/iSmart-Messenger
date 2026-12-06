import 'package:desktop_app/features/admin/data/update_management_repository.dart';
import 'package:desktop_app/features/admin/models/update_management_models.dart';
import 'package:desktop_app/features/admin/presentation/version_policy_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

class _Repository extends Fake implements UpdateManagementRepository {
  ManagedVersionPolicy? saved;
  int saves = 0;

  @override
  Future<List<ManagedVersionPolicy>> listVersionPolicies() async => [
    if (saved != null) saved!,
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
    saves++;
    return saved = ManagedVersionPolicy(
      platform: platform,
      minimumVersion: minimumVersion,
      downloadUrl: downloadUrl,
      blockUnknown: blockUnknown,
      releaseId: releaseId,
      floorEnabled: floorEnabled!,
    );
  }
}

void main() {
  testWidgets(
    'replacement accepts a private URL and keeps the two policy choices',
    (tester) async {
      final repository = _Repository();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => VersionPolicyDialog(
                    repository: repository,
                    releases: const [],
                    sharedPlatform: 'windows',
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final save = find.widgetWithText(FilledButton, 'حفظ');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(repository.saves, 0);
      expect(
        find.text('اختر مُثبّت Windows أو رابط تحديث مباشر.'),
        findsOneWidget,
      );

      await tester.tap(find.text('مصدر تحديث Windows'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('رابط تحديث مباشر').last);
      await tester.pumpAndSettle();
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.first, '1.1.25');
      await tester.enterText(fields.last, 'http://example.test/');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(repository.saves, 0);
      expect(
        find.text('أدخل رابط HTTPS أو رابط HTTP بعنوان IP داخلي.'),
        findsOneWidget,
      );

      const internal = 'http://172.17.100.218:9999/';
      await tester.enterText(fields.last, internal);
      final older = find.widgetWithText(
        SwitchListTile,
        'إيقاف كل إصدار أقدم من النسخة البديلة',
      );
      final unknown = find.widgetWithText(
        SwitchListTile,
        'إيقاف النسخ التي لا ترسل رقم إصدار',
      );
      await tester.ensureVisible(older);
      await tester.tap(older);
      await tester.ensureVisible(unknown);
      await tester.tap(unknown);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(repository.saves, 1);
      expect(repository.saved?.downloadUrl, internal);
      expect(repository.saved?.floorEnabled, true);
      expect(repository.saved?.blockUnknown, true);

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(older).value, true);
      expect(tester.widget<SwitchListTile>(unknown).value, true);
    },
  );
}
