import 'dart:async';

import 'package:desktop_app/core/network/api_client.dart';
import 'package:desktop_app/features/admin/data/system_monitor_repository.dart';
import 'package:desktop_app/features/admin/models/system_monitor_models.dart';
import 'package:desktop_app/features/admin/presentation/system_monitor_controller.dart';
import 'package:desktop_app/features/admin/presentation/system_monitor_screen.dart';
import 'package:desktop_app/shared/providers/providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Repository extends SystemMonitorRepository {
  _Repository() : super(ApiClient(baseUrl: 'http://unused.invalid'));

  final calls = <(bool?, Completer<PaginatedResponse<ClientErrorLog>>)>[];
  final pollCalls = <(String?, Completer<AdminPollsData>)>[];

  @override
  Future<AdminPollsData> getAdminPolls({
    String search = '',
    String status = 'all',
    int page = 1,
    int limit = 50,
  }) {
    final result = Completer<AdminPollsData>();
    pollCalls.add((search, result));
    return result.future;
  }

  @override
  Future<PaginatedResponse<ClientErrorLog>> getErrors({
    int page = 1,
    int limit = 50,
    String? userId,
    String? sessionId,
    bool? resolved,
  }) {
    final result = Completer<PaginatedResponse<ClientErrorLog>>();
    calls.add((resolved, result));
    return result.future;
  }

  @override
  Future<SystemTelemetryStats> getSystemStats() async =>
      SystemTelemetryStats.fromJson({});

  @override
  Future<BranchesDeploymentData> getBranchesDeployment({
    String? targetVersion,
  }) async => BranchesDeploymentData.fromJson({});

  @override
  Future<RequestTelemetryData> getRequestTelemetry() async =>
      RequestTelemetryData.fromJson({});
}

void main() {
  for (final language in ['ar', 'en']) {
    testWidgets('shows the system monitor in $language at a compact width', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(720, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            systemMonitorRepositoryProvider.overrideWithValue(_Repository()),
          ],
          child: MaterialApp(
            locale: Locale(language),
            supportedLocales: const [Locale('ar'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: const SystemMonitorScreen(isWrapped: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(language == 'ar' ? 'مراقبة وتشخيص النظام' : 'System monitor'),
        findsOneWidget,
      );
      final refresh = find.text(language == 'ar' ? 'تحديث القسم' : 'Refresh section');
      expect(refresh, findsOneWidget);
      expect(
        Directionality.of(tester.element(refresh)),
        language == 'ar' ? TextDirection.rtl : TextDirection.ltr,
      );
      expect(tester.takeException(), isNull);
    });
  }

  test(
    'monitor ignores an outdated poll response after the search changes',
    () async {
      final repository = _Repository();
      final container = ProviderContainer(
        overrides: [
          systemMonitorRepositoryProvider.overrideWithValue(repository),
        ],
      );
      addTearDown(container.dispose);
      final monitor = container.read(systemMonitorControllerProvider.notifier);
      final first = monitor.refreshPolls(search: 'first');
      final latest = monitor.refreshPolls(search: 'latest');
      expect(repository.pollCalls.map((call) => call.$1), ['first', 'latest']);

      final expected = AdminPollsData.fromJson({});
      repository.pollCalls.last.$2.complete(expected);
      await latest;
      repository.pollCalls.first.$2.completeError(
        StateError('Old request failed'),
      );
      await first;

      final state = container.read(systemMonitorControllerProvider);
      expect(state.pollsData, same(expected));
      expect(state.pollSearchQuery, 'latest');
      expect(state.failedSections, isNot(contains('polls')));
    },
  );

  test(
    'monitor lazily loads logs and ignores results for the previous filter',
    () async {
      final repository = _Repository();
      final container = ProviderContainer(
        overrides: [
          systemMonitorRepositoryProvider.overrideWithValue(repository),
        ],
      );
      addTearDown(container.dispose);
      final monitor = container.read(systemMonitorControllerProvider.notifier);
      await Future<void>.delayed(Duration.zero);
      expect(repository.calls, isEmpty);

      final unresolved = monitor.loadErrors(resolved: false);
      final all = monitor.loadErrors();
      expect(repository.calls.map((call) => call.$1), [false, null]);

      const empty = PaginatedResponse<ClientErrorLog>(
        items: [],
        page: 1,
        limit: 50,
        total: 2,
        hasMore: false,
      );
      repository.calls[1].$2.complete(empty);
      await all;
      repository.calls[0].$2.completeError(
        StateError('Previous filter failed'),
      );
      await unresolved;

      final state = container.read(systemMonitorControllerProvider);
      expect(state.errorsTotal, 2);
      expect(state.resolvedFilter, isNull);
      expect(state.failedSections, isNot(contains('errors')));
    },
  );
}
