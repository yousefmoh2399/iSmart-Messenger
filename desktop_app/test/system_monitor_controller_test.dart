import 'dart:async';

import 'package:desktop_app/core/network/api_client.dart';
import 'package:desktop_app/features/admin/data/system_monitor_repository.dart';
import 'package:desktop_app/features/admin/models/system_monitor_models.dart';
import 'package:desktop_app/features/admin/presentation/system_monitor_controller.dart';
import 'package:desktop_app/shared/providers/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Repository extends SystemMonitorRepository {
  _Repository() : super(ApiClient(baseUrl: 'http://unused.invalid'));

  final calls = <(bool?, Completer<PaginatedResponse<ClientErrorLog>>)>[];

  @override
  Future<PaginatedResponse<ClientErrorLog>> getErrors({
    int page = 1, int limit = 50, String? userId, String? sessionId, bool? resolved,
  }) {
    final result = Completer<PaginatedResponse<ClientErrorLog>>();
    calls.add((resolved, result));
    return result.future;
  }

  @override
  Future<SystemTelemetryStats> getSystemStats() async => SystemTelemetryStats.fromJson({});

  @override
  Future<BranchesDeploymentData> getBranchesDeployment({String? targetVersion}) async =>
      BranchesDeploymentData.fromJson({});

  @override
  Future<RequestTelemetryData> getRequestTelemetry() async =>
      RequestTelemetryData.fromJson({});
}

void main() {
  test('monitor lazily loads logs and ignores results for the previous filter', () async {
    final repository = _Repository();
    final container = ProviderContainer(overrides: [
      systemMonitorRepositoryProvider.overrideWithValue(repository),
    ]);
    addTearDown(container.dispose);
    final monitor = container.read(systemMonitorControllerProvider.notifier);
    await Future<void>.delayed(Duration.zero);
    expect(repository.calls, isEmpty);

    final unresolved = monitor.loadErrors(resolved: false);
    final all = monitor.loadErrors();
    expect(repository.calls.map((call) => call.$1), [false, null]);

    const empty = PaginatedResponse<ClientErrorLog>(
      items: [], page: 1, limit: 50, total: 2, hasMore: false,
    );
    repository.calls[1].$2.complete(empty);
    await all;
    repository.calls[0].$2.completeError(StateError('Previous filter failed'));
    await unresolved;

    final state = container.read(systemMonitorControllerProvider);
    expect(state.errorsTotal, 2);
    expect(state.resolvedFilter, isNull);
    expect(state.failedSections, isNot(contains('errors')));
  });
}
