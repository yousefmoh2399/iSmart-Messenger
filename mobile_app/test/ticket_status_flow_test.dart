import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/core/network/api_client.dart';
import 'package:mobile_app/features/tickets/data/ticket_repository.dart';
import 'package:mobile_app/features/tickets/models/ticket_models.dart';
import 'package:mobile_app/features/tickets/presentation/tickets_controller.dart';
import 'package:mobile_app/features/tickets/presentation/tickets_screen.dart';
import 'package:mobile_app/features/tickets/presentation/tickets_ui_kit.dart';
import 'package:mobile_app/shared/providers/providers.dart';

TicketDetailsData _details(
  String status, {
  bool includeUpdate = false,
  bool withDepartment = false,
}) {
  return TicketDetailsData(
    ticket: TicketItem.fromJson({
      'id': 'ticket-1',
      'ticketNumber': '1001',
      'ticketType': 'complaint',
      if (withDepartment) 'targetDepartmentId': 'destination-department',
      if (withDepartment) 'targetDepartmentName': 'Destination department',
      'title': 'Printer unavailable',
      'status': status,
    }),
    updates: [
      if (includeUpdate)
        TicketUpdateItem.fromJson({
          'id': 'status-update-1',
          'kind': 'status',
          'fromStatus': 'open',
          'toStatus': status,
          'createdBy': {'username': 'support'},
        }),
    ],
    settings: TicketSettingsData.fromJson(null),
    canManage: true,
  );
}

class _DetailsController extends TicketDetailsController {
  _DetailsController({this.withDepartment = false});

  final bool withDepartment;
  final requests = <Completer<void>>[];

  @override
  Future<TicketDetailsData> build(String arg) async =>
      _details('open', withDepartment: withDepartment);

  @override
  Future<TicketItem> updateStatus(String status) async {
    final request = Completer<void>();
    requests.add(request);
    await request.future;
    final updated = _details(status, includeUpdate: true);
    state = AsyncData(updated);
    return updated.ticket;
  }
}

class _OverviewController extends TicketsController {
  TicketItem? updated;

  @override
  Future<TicketOverviewData> build() async => TicketOverviewData(
    tickets: [_details('open').ticket],
    settings: TicketSettingsData.fromJson(null),
  );

  @override
  void applyStatusUpdate(TicketItem ticket) {
    updated = ticket;
    super.applyStatusUpdate(ticket);
  }

  @override
  Future<void> refresh({bool showLoader = false}) async {}
}

class _AssignmentRepository extends Fake implements TicketRepository {
  String? requestedTicketId;

  @override
  Future<List<TicketActor>> fetchAssignableUsers(String ticketId) async {
    requestedTicketId = ticketId;
    return const [
      TicketActor(
        id: 'destination-handler',
        username: 'destination-handler',
        fullName: 'Destination handler',
        role: 'user',
      ),
    ];
  }
}

void main() {
  setUpAll(() => initializeDateFormatting('ar', null));

  testWidgets('the assignment picker uses the current ticket candidates', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1050);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = _AssignmentRepository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ticketDetailsControllerProvider.overrideWith(
            () => _DetailsController(withDepartment: true),
          ),
          ticketRepositoryProvider.overrideWithValue(repo),
        ],
        child: const MaterialApp(
          locale: Locale('ar'),
          supportedLocales: [Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: TicketDetailsScreen(ticketId: 'ticket-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final assign = find.text('بدون مسؤول');
    await tester.scrollUntilVisible(
      assign,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(assign.hitTestable());
    await tester.pumpAndSettle();
    expect(repo.requestedTicketId, 'ticket-1');
    expect(find.text('Destination handler'), findsOneWidget);
    expect(find.text('مسؤولو القسم لهذا النوع'), findsOneWidget);
  });

  test('the status response updates the details without a reload', () async {
    final api = ApiClient(baseUrl: 'https://test.invalid');
    addTearDown(() => api.dio.close(force: true));
    final requests = <String>[];
    api.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add('${options.method} ${options.path}');
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: options,
              data: {
                'data': {
                  'ticket': {'id': 'ticket-1', 'status': 'resolved'},
                  'update': {
                    'id': 'status-update-1',
                    'kind': 'status',
                    'fromStatus': 'open',
                    'toStatus': 'resolved',
                  },
                },
              },
            ),
          );
        },
      ),
    );
    final result = await TicketRepository(
      api,
    ).updateStatus(current: _details('open'), status: 'resolved');
    expect(requests, ['PATCH /api/tickets/ticket-1/status']);
    expect(result.ticket.status, 'resolved');
    expect(result.canManage, isTrue);
    expect(result.updates.single.hasStatusTransition, isTrue);
  });

  testWidgets(
    'status requires confirmation, preserves the old state on error, and retries',
    (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final details = _DetailsController();
      final overview = _OverviewController();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ticketDetailsControllerProvider.overrideWith(() => details),
            ticketsControllerProvider.overrideWith(() => overview),
          ],
          child: const MaterialApp(
            locale: Locale('ar'),
            supportedLocales: [Locale('ar')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: TicketDetailsScreen(ticketId: 'ticket-1'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('تغيير الحالة'));
      await tester.pumpAndSettle();
      final confirm = find.byKey(const ValueKey('confirm-ticket-status'));
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      await tester.tap(
        find.byKey(const ValueKey('ticket-status-option-resolved')),
      );
      await tester.pumpAndSettle();
      expect(details.requests, isEmpty);
      await tester.tap(confirm);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('جارٍ حفظ الحالة'), findsOneWidget);
      expect(find.widgetWithText(TicketStatusBadge, 'مفتوحة'), findsOneWidget);
      expect(details.requests, hasLength(1));

      details.requests[0].completeError(StateError('offline'));
      await tester.pumpAndSettle();
      expect(find.text('تعذّر حفظ الحالة.'), findsOneWidget);
      expect(overview.updated, isNull);
      expect(find.widgetWithText(TicketStatusBadge, 'مفتوحة'), findsOneWidget);

      await tester.tap(find.text('إعادة المحاولة'));
      await tester.pump();
      expect(details.requests, hasLength(2));
      details.requests[1].complete();
      await tester.pumpAndSettle();
      final panel = tester.widget<TicketStatusPanel>(
        find.byType(TicketStatusPanel),
      );
      expect(panel.status, 'resolved');
      expect(panel.pendingStatus, isNull);
      expect(overview.updated?.status, 'resolved');
      expect(find.byType(TicketStatusHistoryTile), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
