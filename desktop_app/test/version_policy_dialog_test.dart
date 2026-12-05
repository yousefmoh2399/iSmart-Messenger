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
    );
  }
}

void main() {
  testWidgets('admin can validate, enable and roll back the Windows rule', (
    tester,
  ) async {
    final repository = _Repository();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(body: VersionPolicyDialog(repository: repository)),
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

    final inputs = find.byType(TextFormField);
    await tester.enterText(inputs.at(0), '1.1.25');
    await tester.enterText(
      inputs.at(1),
      'https://updates.example.test/windows',
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    final windows = repository.policies['windows'];
    expect(windows?.minimumVersion, '1.1.25');
    expect(windows?.downloadUrl, 'https://updates.example.test/windows');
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
  });
}
