import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/providers/providers.dart';
import '../models/system_monitor_models.dart';

class SystemMonitorState {
  const SystemMonitorState({
    this.stats,
    this.isLoadingStats = false,
    this.deploymentData,
    this.isLoadingDeployment = false,
    this.requestTelemetry,
    this.isLoadingTelemetry = false,
    this.isExportingReport = false,
    this.pollsData,
    this.isLoadingPolls = false,
    this.exportingPollId,
    this.pollSearchQuery = '',
    this.pollStatusFilter = 'all',
    this.sessions = const [],
    this.errors = const [],
    this.isLoadingSessions = false,
    this.isLoadingErrors = false,
    this.sessionsPage = 1,
    this.sessionsHasMore = false,
    this.errorsPage = 1,
    this.errorsHasMore = false,
    this.sessionsTotal = 0,
    this.errorsTotal = 0,
    this.statusFilter = 'all',
    this.clientTypeFilter = 'all',
    this.searchQuery = '',
    this.selectedUserId,
    this.selectedSessionId,
    this.resolvedFilter,
    this.failedSections = const {},
  });

  final SystemTelemetryStats? stats;
  final bool isLoadingStats;
  final BranchesDeploymentData? deploymentData;
  final bool isLoadingDeployment;
  final RequestTelemetryData? requestTelemetry;
  final bool isLoadingTelemetry;
  final bool isExportingReport;
  final AdminPollsData? pollsData;
  final bool isLoadingPolls;
  final String? exportingPollId;
  final String pollSearchQuery;
  final String pollStatusFilter;

  final List<DeviceSession> sessions;
  final List<ClientErrorLog> errors;
  final bool isLoadingSessions;
  final bool isLoadingErrors;
  final int sessionsPage;
  final bool sessionsHasMore;
  final int errorsPage;
  final bool errorsHasMore;
  final int sessionsTotal;
  final int errorsTotal;

  final String statusFilter;
  final String clientTypeFilter;
  final String searchQuery;

  final String? selectedUserId;
  final String? selectedSessionId;
  final bool? resolvedFilter;
  final Set<String> failedSections;

  SystemMonitorState copyWith({
    SystemTelemetryStats? stats,
    bool? isLoadingStats,
    BranchesDeploymentData? deploymentData,
    bool? isLoadingDeployment,
    RequestTelemetryData? requestTelemetry,
    bool? isLoadingTelemetry,
    bool? isExportingReport,
    AdminPollsData? pollsData,
    bool? isLoadingPolls,
    String? exportingPollId,
    String? pollSearchQuery,
    String? pollStatusFilter,
    List<DeviceSession>? sessions,
    List<ClientErrorLog>? errors,
    bool? isLoadingSessions,
    bool? isLoadingErrors,
    int? sessionsPage,
    bool? sessionsHasMore,
    int? errorsPage,
    bool? errorsHasMore,
    int? sessionsTotal,
    int? errorsTotal,
    String? statusFilter,
    String? clientTypeFilter,
    String? searchQuery,
    String? selectedUserId,
    String? selectedSessionId,
    bool? resolvedFilter,
    bool clearResolvedFilter = false,
    Set<String>? failedSections,
  }) {
    return SystemMonitorState(
      stats: stats ?? this.stats,
      isLoadingStats: isLoadingStats ?? this.isLoadingStats,
      deploymentData: deploymentData ?? this.deploymentData,
      isLoadingDeployment: isLoadingDeployment ?? this.isLoadingDeployment,
      requestTelemetry: requestTelemetry ?? this.requestTelemetry,
      isLoadingTelemetry: isLoadingTelemetry ?? this.isLoadingTelemetry,
      isExportingReport: isExportingReport ?? this.isExportingReport,
      pollsData: pollsData ?? this.pollsData,
      isLoadingPolls: isLoadingPolls ?? this.isLoadingPolls,
      exportingPollId: exportingPollId != null
          ? (exportingPollId == '' ? null : exportingPollId)
          : this.exportingPollId,
      pollSearchQuery: pollSearchQuery ?? this.pollSearchQuery,
      pollStatusFilter: pollStatusFilter ?? this.pollStatusFilter,
      sessions: sessions ?? this.sessions,
      errors: errors ?? this.errors,
      isLoadingSessions: isLoadingSessions ?? this.isLoadingSessions,
      isLoadingErrors: isLoadingErrors ?? this.isLoadingErrors,
      sessionsPage: sessionsPage ?? this.sessionsPage,
      sessionsHasMore: sessionsHasMore ?? this.sessionsHasMore,
      errorsPage: errorsPage ?? this.errorsPage,
      errorsHasMore: errorsHasMore ?? this.errorsHasMore,
      sessionsTotal: sessionsTotal ?? this.sessionsTotal,
      errorsTotal: errorsTotal ?? this.errorsTotal,
      statusFilter: statusFilter ?? this.statusFilter,
      clientTypeFilter: clientTypeFilter ?? this.clientTypeFilter,
      searchQuery: searchQuery ?? this.searchQuery,
      selectedUserId: selectedUserId != null
          ? (selectedUserId == '' ? null : selectedUserId)
          : this.selectedUserId,
      selectedSessionId: selectedSessionId != null
          ? (selectedSessionId == '' ? null : selectedSessionId)
          : this.selectedSessionId,
      resolvedFilter: clearResolvedFilter ? null : resolvedFilter ?? this.resolvedFilter,
      failedSections: failedSections ?? this.failedSections,
    );
  }
}

class SystemMonitorController extends Notifier<SystemMonitorState> {
  int _sessionsRequest = 0;
  int _errorsRequest = 0;
  int _deploymentRequest = 0;
  int _pollsRequest = 0;
  String? _targetVersion;
  Timer? _sessionSearch;

  void _setFailed(String section, bool failed) {
    if (state.failedSections.contains(section) == failed) return;
    final sections = {...state.failedSections};
    if (failed) {
      sections.add(section);
    } else {
      sections.remove(section);
    }
    state = state.copyWith(failedSections: sections);
  }

  Future<void> refreshSection(int tab) async {
    final section = switch (tab) {
      0 => refreshDeployment(),
      1 => refreshPolls(),
      2 => refreshSessions(),
      _ => loadErrors(userId: state.selectedUserId, sessionId: state.selectedSessionId,
          resolved: state.resolvedFilter),
    };
    await Future.wait([section, refreshStats(), if (tab == 0) refreshTelemetry()]);
  }

  @override
  SystemMonitorState build() {
    ref.onDispose(() => _sessionSearch?.cancel());
    Future.microtask(() => refreshSection(0));
    return const SystemMonitorState();
  }

  Future<void> refreshAll() async {
    await Future.wait([
      refreshStats(),
      refreshDeployment(),
      refreshTelemetry(),
      refreshPolls(),
      refreshSessions(),
      loadErrors(userId: state.selectedUserId, sessionId: state.selectedSessionId,
        resolved: state.resolvedFilter),
    ]);
  }

  Future<void> refreshStats() async {
    if (state.isLoadingStats) return;
    state = state.copyWith(isLoadingStats: true);
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      final stats = await repo.getSystemStats();
      state = state.copyWith(
        stats: stats,
        isLoadingStats: false,
      );
      _setFailed('stats', false);
    } catch (_) {
      state = state.copyWith(isLoadingStats: false);
      _setFailed('stats', true);
    }
  }

  Future<void> refreshDeployment({String? targetVersion}) async {
    final request = ++_deploymentRequest;
    _targetVersion = targetVersion ?? _targetVersion;
    state = state.copyWith(isLoadingDeployment: true);
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      final data = await repo.getBranchesDeployment(targetVersion: _targetVersion);
      if (request != _deploymentRequest) return;
      state = state.copyWith(
        deploymentData: data,
        isLoadingDeployment: false,
      );
      _setFailed('deployment', false);
    } catch (_) {
      if (request != _deploymentRequest) return;
      state = state.copyWith(isLoadingDeployment: false);
      _setFailed('deployment', true);
    }
  }

  Future<void> refreshTelemetry() async {
    if (state.isLoadingTelemetry) return;
    state = state.copyWith(isLoadingTelemetry: true);
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      final data = await repo.getRequestTelemetry();
      state = state.copyWith(
        requestTelemetry: data,
        isLoadingTelemetry: false,
      );
      _setFailed('telemetry', false);
    } catch (_) {
      state = state.copyWith(isLoadingTelemetry: false);
      _setFailed('telemetry', true);
    }
  }

  Future<void> refreshPolls({String? search, String? status}) async {
    final request = ++_pollsRequest;
    final s = search ?? state.pollSearchQuery;
    final st = status ?? state.pollStatusFilter;
    state = state.copyWith(
      isLoadingPolls: true,
      pollSearchQuery: s,
      pollStatusFilter: st,
    );
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      final data = await repo.getAdminPolls(search: s, status: st);
      if (request != _pollsRequest) return;
      state = state.copyWith(
        pollsData: data,
        isLoadingPolls: false,
      );
      _setFailed('polls', false);
    } catch (_) {
      if (request != _pollsRequest) return;
      state = state.copyWith(isLoadingPolls: false);
      _setFailed('polls', true);
    }
  }

  Future<void> exportPoll(
    String pollId, {
    required String format,
    required String title,
  }) async {
    state = state.copyWith(exportingPollId: pollId);
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      await repo.exportAdminPoll(pollId, format: format, title: title);
    } finally {
      state = state.copyWith(exportingPollId: '');
    }
  }

  Future<void> seedDefaultPolls() async {
    state = state.copyWith(isLoadingPolls: true);
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      await repo.seedDefaultPolls();
      await refreshPolls();
    } finally {
      state = state.copyWith(isLoadingPolls: false);
    }
  }

  Future<void> togglePollStatus(String pollId) async {
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      await repo.togglePollStatus(pollId);
      await refreshPolls();
    } catch (_) {}
  }

  Future<void> createAdminPoll({
    required String question,
    required List<String> options,
    bool isAnonymous = false,
    bool isMultipleChoice = false,
    String? conversationId,
  }) async {
    state = state.copyWith(isLoadingPolls: true);
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      await repo.createPoll(
        question: question,
        options: options,
        isAnonymous: isAnonymous,
        isMultipleChoice: isMultipleChoice,
        conversationId: conversationId,
      );
      await refreshPolls();
    } finally {
      state = state.copyWith(isLoadingPolls: false);
    }
  }

  Future<void> exportReport(
    String format, {
    String? targetVersion,
    String? scope,
    List<String>? branchCodes,
  }) async {
    state = state.copyWith(isExportingReport: true);
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      await repo.exportDeploymentReport(
        format: format,
        targetVersion: targetVersion,
        scope: scope,
        branchCodes: branchCodes,
      );
    } finally {
      state = state.copyWith(isExportingReport: false);
    }
  }

  Future<void> refreshSessions() async {
    _sessionSearch?.cancel();
    final request = ++_sessionsRequest;
    state = state.copyWith(isLoadingSessions: true, sessionsPage: 1);
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      final res = await repo.getConnections(
        page: 1,
        status: state.statusFilter,
        clientType: state.clientTypeFilter,
        search: state.searchQuery,
      );
      if (request != _sessionsRequest) return;
      state = state.copyWith(
        sessions: res.items,
        sessionsPage: res.page,
        sessionsHasMore: res.hasMore,
        sessionsTotal: res.total,
        isLoadingSessions: false,
      );
      _setFailed('sessions', false);
    } catch (_) {
      if (request != _sessionsRequest) return;
      state = state.copyWith(isLoadingSessions: false);
      _setFailed('sessions', true);
    }
  }

  Future<void> loadMoreSessions() async {
    if (state.isLoadingSessions || !state.sessionsHasMore) return;
    final request = ++_sessionsRequest;
    state = state.copyWith(isLoadingSessions: true);
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      final res = await repo.getConnections(
        page: state.sessionsPage + 1,
        status: state.statusFilter,
        clientType: state.clientTypeFilter,
        search: state.searchQuery,
      );
      if (request != _sessionsRequest) return;
      state = state.copyWith(
        sessions: [...state.sessions, ...res.items],
        sessionsPage: res.page,
        sessionsHasMore: res.hasMore,
        sessionsTotal: res.total,
        isLoadingSessions: false,
      );
      _setFailed('sessions', false);
    } catch (_) {
      if (request != _sessionsRequest) return;
      state = state.copyWith(isLoadingSessions: false);
      _setFailed('sessions', true);
    }
  }

  void setFilters({String? status, String? clientType, String? search}) {
    state = state.copyWith(
      statusFilter: status,
      clientTypeFilter: clientType,
      searchQuery: search,
    );
    if (search != null && search.isNotEmpty) {
      ++_sessionsRequest;
      state = state.copyWith(isLoadingSessions: true);
      _sessionSearch?.cancel();
      _sessionSearch = Timer(const Duration(milliseconds: 350), refreshSessions);
    } else {
      unawaited(refreshSessions());
    }
  }

  Future<void> loadErrors({
    String? userId,
    String? sessionId,
    bool? resolved,
  }) async {
    final request = ++_errorsRequest;
    state = state.copyWith(
      isLoadingErrors: true,
      errorsPage: 1,
      selectedUserId: userId ?? '',
      selectedSessionId: sessionId ?? '',
      resolvedFilter: resolved,
      clearResolvedFilter: resolved == null,
    );
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      final res = await repo.getErrors(
        page: 1,
        userId: userId,
        sessionId: sessionId,
        resolved: resolved,
      );
      if (request != _errorsRequest) return;
      state = state.copyWith(
        errors: res.items,
        errorsPage: res.page,
        errorsHasMore: res.hasMore,
        errorsTotal: res.total,
        isLoadingErrors: false,
      );
      _setFailed('errors', false);
    } catch (_) {
      if (request != _errorsRequest) return;
      state = state.copyWith(isLoadingErrors: false);
      _setFailed('errors', true);
    }
  }

  Future<void> loadMoreErrors() async {
    if (state.isLoadingErrors || !state.errorsHasMore) return;
    final request = ++_errorsRequest;
    state = state.copyWith(isLoadingErrors: true);
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      final res = await repo.getErrors(
        page: state.errorsPage + 1,
        userId: state.selectedUserId,
        sessionId: state.selectedSessionId,
        resolved: state.resolvedFilter,
      );
      if (request != _errorsRequest) return;
      state = state.copyWith(
        errors: [...state.errors, ...res.items],
        errorsPage: res.page,
        errorsHasMore: res.hasMore,
        errorsTotal: res.total,
        isLoadingErrors: false,
      );
      _setFailed('errors', false);
    } catch (_) {
      if (request != _errorsRequest) return;
      state = state.copyWith(isLoadingErrors: false);
      _setFailed('errors', true);
    }
  }

  Future<void> resolveError(String id) async {
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      await repo.resolveError(id);
      await _refreshErrorsAndStats();
    } catch (_) {
      _setFailed('errors', true);
    }
  }

  Future<void> deleteAllErrors() async {
    try {
      final repo = ref.read(systemMonitorRepositoryProvider);
      await repo.deleteAllErrors();
      state = state.copyWith(errors: [], errorsTotal: 0, errorsHasMore: false);
      await _refreshErrorsAndStats();
    } catch (_) {
      _setFailed('errors', true);
    }
  }

  Future<void> _refreshErrorsAndStats() => Future.wait([
    loadErrors(userId: state.selectedUserId, sessionId: state.selectedSessionId,
      resolved: state.resolvedFilter),
    refreshStats(),
  ]);
}

final systemMonitorControllerProvider =
    NotifierProvider<SystemMonitorController, SystemMonitorState>(
  SystemMonitorController.new,
);
