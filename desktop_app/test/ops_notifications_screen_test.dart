import 'package:desktop_app/core/network/api_client.dart';
import 'package:desktop_app/features/admin/presentation/ops_notifications_screen.dart';
import 'package:desktop_app/shared/providers/providers.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('health and backup recipients are saved independently', (
    tester,
  ) async {
    final api = ApiClient(baseUrl: 'http://localhost:5000');
    addTearDown(() => api.dio.close(force: true));
    final recipients = <String, List<String>>{};
    Map<String, dynamic>? occasionRequest;
    api.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final path = options.path;
          if (path == '/api/admin/ops/greetings/occasions/new_year') {
            occasionRequest = Map<String, dynamic>.from(options.data as Map);
            handler.resolve(
              Response<void>(requestOptions: options, statusCode: 204),
            );
          } else if (path == '/api/admin/ops/greetings') {
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'data': {
                    'firstSendDate': '2026-12-07',
                    'occasions': [
                      {
                        'code': 'new_year',
                        'title': 'رأس السنة الميلادية',
                        'annual': true,
                        'leadDays': 1,
                        'suggestedDate': '2027-01-01',
                        'text': 'تحية من المهندس يوسف',
                      },
                    ],
                  },
                },
              ),
            );
          } else if (options.method == 'PUT') {
            recipients[path] = List<String>.from(
              (options.data as Map)['recipients'] as List,
            );
            handler.resolve(
              Response<void>(requestOptions: options, statusCode: 204),
            );
          } else {
            final health = path.endsWith('/health');
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'data': health
                      ? {
                          'metrics': {'memory': 84, 'cpu': 91},
                          'alerts': [],
                          'limits': {'memory': 80},
                        }
                      : {
                          'users': [
                            {
                              'id': 'it-a',
                              'fullName': 'موظف الدعم الأول',
                              'username': 'staff',
                            },
                            {
                              'id': 'it-b',
                              'fullName': 'موظف الدعم الثاني',
                              'username': 'manager',
                            },
                          ],
                          'recipients': recipients[path] ?? <String>[],
                        },
                },
              ),
            );
          }
        },
      ),
    );

    Widget page(String channel) => ProviderScope(
      key: ValueKey(channel),
      overrides: [authenticatedApiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: OpsNotificationsScreen(channel: channel),
      ),
    );

    await tester.pumpWidget(page('health'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('التحيات الصباحية'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('موظف الدعم الثاني'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('حفظ المستلمين'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    await tester.tap(find.text('تهاني المناسبات'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('معاينة وجدولة'));
    await tester.pumpAndSettle();
    expect(find.text('تحية من المهندس يوسف'), findsOneWidget);
    expect(find.textContaining('2026-12-31'), findsOneWidget);
    await tester.tap(find.text('تأكيد الجدولة للجميع'));
    await tester.pumpAndSettle();
    expect(occasionRequest, {
      'active': true,
      'occasionDate': '2027-01-01',
      'leadDays': 1,
    });
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(find.textContaining('84%'), findsOneWidget);
    final first = find.text('موظف الدعم الأول');
    await tester.scrollUntilVisible(
      first,
      140,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ).first,
    );
    await tester.tap(first);
    await tester.pumpAndSettle();
    final save = find.text('حفظ المستلمين');
    await tester.tap(save);
    await tester.pumpAndSettle();

    await tester.pumpWidget(page('backup'));
    await tester.pumpAndSettle();
    final second = find.text('موظف الدعم الثاني');
    await tester.ensureVisible(second);
    await tester.tap(second);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(recipients['/api/admin/ops/health/recipients'], ['it-a']);
    expect(recipients['/api/admin/ops/backup/recipients'], ['it-b']);
    expect(recipients['/api/admin/ops/morning/recipients'], ['it-b']);
  });
}
