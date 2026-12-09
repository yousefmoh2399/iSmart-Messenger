import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../shared/providers/providers.dart';
import '../../chat/data/chat_socket_service.dart';
import '../data/ticket_repository.dart';
import '../models/ticket_models.dart';

class TicketsController extends AsyncNotifier<TicketOverviewData> {
  void resetState() {
    state = const AsyncLoading();
  }

  StreamSubscription<ChatSocketEvent>? _eventsSubscription;
  TicketRepository? _repositoryInstance;
  Timer? _socketRefreshTimer;
  int _refreshRevision = 0;

  TicketRepository _repository() =>
      _repositoryInstance ?? ref.read(ticketRepositoryProvider);

  @override
  Future<TicketOverviewData> build() async {
    ref.watch(serverRecoveryRevisionProvider);
    unawaited(ref.read(chatSocketConnectionProvider.future).catchError((_) {}));
    _repositoryInstance = ref.read(ticketRepositoryProvider);
    _listenToSocket();
    ref.onDispose(() {
      _eventsSubscription?.cancel();
      _socketRefreshTimer?.cancel();
      _refreshRevision++;
    });
    return _repository().fetchOverview();
  }

  void _listenToSocket() {
    _eventsSubscription?.cancel();
    final socket = ref.read(chatSocketServiceProvider);
    _eventsSubscription = socket.events.listen((event) {
      if (event.type == 'tickets_updated' &&
          const {
            'access_revoked',
            'deleted',
          }.contains(event.payload['action'])) {
        final current = state.valueOrNull;
        final ticketId = event.payload['ticketId']?.toString();
        if (current != null && ticketId != null) {
          _refreshRevision++;
          state = AsyncData(
            TicketOverviewData(
              tickets: current.tickets
                  .where((ticket) => ticket.id != ticketId)
                  .toList(),
              settings: current.settings,
            ),
          );
        }
      }
      if (event.type == 'ticket_updated' ||
          event.type == 'tickets_updated' ||
          event.type == 'ticket_settings_updated' ||
          event.type == 'socket_connected') {
        _socketRefreshTimer?.cancel();
        _socketRefreshTimer = Timer(const Duration(milliseconds: 300), () {
          unawaited(refresh());
        });
      }
    });
  }

  Future<void> refresh({bool showLoader = false}) async {
    final revision = ++_refreshRevision;
    final previous = state.valueOrNull;
    if (showLoader || previous == null) {
      state = const AsyncLoading();
    }
    final next = await AsyncValue.guard(() => _repository().fetchOverview());
    if (revision != _refreshRevision) return;
    if (next.hasError && previous != null) {
      state = AsyncData(previous);
      return;
    }
    state = next;
  }

  void applyStatusUpdate(TicketItem updated) {
    final current = state.valueOrNull;
    if (current == null) return;
    _refreshRevision++;
    state = AsyncData(
      TicketOverviewData(
        tickets: [
          for (final ticket in current.tickets)
            if (ticket.id == updated.id) updated else ticket,
        ],
        settings: current.settings,
      ),
    );
  }

  Future<TicketItem> createTicket({
    required String title,
    required String description,
    String priority = 'normal',
    String ticketType = 'ticket',
    String? targetDepartmentId,
  }) async {
    final ticket = await _repository().createTicket(
      title: title,
      description: description,
      priority: priority,
      ticketType: ticketType,
      targetDepartmentId: targetDepartmentId,
    );
    await refresh();
    return ticket;
  }

  Future<TicketSupportUsersData> fetchSupportUsers() {
    return _repository().fetchSupportUsers();
  }

  Future<void> updateSupportAgents(
    List<String> supportAgentIds, {
    Map<String, List<String>>? exportPermissionsByUserId,
  }) async {
    await _repository().updateSupportAgents(
      supportAgentIds,
      exportPermissionsByUserId: exportPermissionsByUserId,
    );
    await refresh();
  }

  Future<List<TicketActor>> fetchDepartmentHandlers(
    String departmentId, {
    String handlerType = 'complaint',
  }) {
    return _repository().fetchDepartmentHandlers(
      departmentId,
      handlerType: handlerType,
    );
  }

  Future<void> updateDepartmentHandlers(
    String departmentId,
    List<String> handlerIds, {
    String handlerType = 'complaint',
  }) async {
    await _repository().updateDepartmentHandlers(
      departmentId,
      handlerIds,
      handlerType: handlerType,
    );
  }
}

class TicketDetailsController
    extends AutoDisposeFamilyAsyncNotifier<TicketDetailsData, String> {
  StreamSubscription<ChatSocketEvent>? _eventsSubscription;
  TicketRepository? _repositoryInstance;
  bool _isRefreshing = false;
  int _detailsRevision = 0;
  int _scopeRevision = 0;

  TicketRepository _repository() =>
      _repositoryInstance ?? ref.read(ticketRepositoryProvider);

  @override
  Future<TicketDetailsData> build(String arg) async {
    ref.watch(serverRecoveryRevisionProvider);
    unawaited(ref.read(chatSocketConnectionProvider.future).catchError((_) {}));
    _repositoryInstance = ref.read(ticketRepositoryProvider);
    _listenToSocket(arg);
    ref.onDispose(() {
      _scopeRevision++;
      _detailsRevision++;
      _isRefreshing = false;
      _eventsSubscription?.cancel();
    });
    return _repository().fetchTicketDetails(arg);
  }

  void _listenToSocket(String ticketId) {
    _eventsSubscription?.cancel();
    final socket = ref.read(chatSocketServiceProvider);
    _eventsSubscription = socket.events.listen((event) {
      if (event.type == 'tickets_updated' &&
          event.payload['ticketId']?.toString() == ticketId &&
          const {
            'access_revoked',
            'deleted',
          }.contains(event.payload['action'])) {
        _detailsRevision++;
        state = AsyncError(
          const ApiException('هذا الطلب لم يعد متاحًا لك.'),
          StackTrace.current,
        );
        return;
      }
      final matchesTicket =
          (event.type == 'ticket_updated' || event.type == 'tickets_updated') &&
          event.payload['ticketId']?.toString() == ticketId;
      if (matchesTicket || event.type == 'socket_connected') {
        Future<void>.microtask(refresh);
      }
    });
  }

  Future<void> refresh() async {
    if (_isRefreshing) {
      return;
    }
    _isRefreshing = true;
    final revision = _detailsRevision;
    final scope = _scopeRevision;
    try {
      final data = await _repository().fetchTicketDetails(arg);
      if (revision == _detailsRevision) state = AsyncData(data);
    } catch (error, stackTrace) {
      final status = error is DioException ? error.response?.statusCode : null;
      if (revision == _detailsRevision &&
          (state.valueOrNull == null || status == 403 || status == 404)) {
        state = AsyncError(error, stackTrace);
      }
    } finally {
      if (scope == _scopeRevision) _isRefreshing = false;
    }
  }

  Future<void> addComment(String message, {bool internalNote = false}) async {
    final current = state.valueOrNull;
    if (current == null) {
      await refresh();
      return;
    }
    final updated = await _repository().addComment(
      ticketId: current.ticket.id,
      message: message,
      internalNote: internalNote,
    );
    state = AsyncData(updated);
  }

  Future<TicketItem> updateStatus(String status) async {
    final current = state.valueOrNull;
    if (current == null) throw StateError('Ticket details are unavailable.');
    final scope = _scopeRevision;
    final updated = await _repository().updateStatus(
      current: current,
      status: status,
    );
    if (scope == _scopeRevision) {
      final latest = state.valueOrNull ?? current;
      final updatedAt = updated.ticket.lastUpdateAt ?? updated.ticket.updatedAt;
      final latestAt = latest.ticket.lastUpdateAt ?? latest.ticket.updatedAt;
      final latestIsNewer =
          updatedAt != null && latestAt != null && latestAt.isAfter(updatedAt);
      final updates =
          {
            for (final entry in updated.updates) entry.id: entry,
            for (final entry in latest.updates) entry.id: entry,
          }.values.toList()..sort(
            (a, b) => (a.createdAt?.millisecondsSinceEpoch ?? 0).compareTo(
              b.createdAt?.millisecondsSinceEpoch ?? 0,
            ),
          );
      final ticket = latestIsNewer ? latest.ticket : updated.ticket;
      _detailsRevision++;
      state = AsyncData(
        TicketDetailsData(
          ticket: ticket,
          updates: updates,
          settings: latest.settings,
          canManage: latest.canManage,
          canChangeDepartment: latest.canChangeDepartment,
          isSystemAdmin: latest.isSystemAdmin,
        ),
      );
      return ticket;
    }
    return updated.ticket;
  }

  Future<void> assignTo(String? assignedToId) async {
    final current = state.valueOrNull;
    if (current == null) {
      await refresh();
      return;
    }
    final scope = _scopeRevision;
    final revision = _detailsRevision;
    final updated = await _repository().assignTicket(
      ticketId: current.ticket.id,
      assignedToId: assignedToId,
    );
    if (scope == _scopeRevision && revision == _detailsRevision) {
      _detailsRevision++;
      state = AsyncData(updated);
    }
  }

  Future<void> changeDepartment(String departmentId) async {
    final scope = _scopeRevision;
    final revision = _detailsRevision;
    final updated = await _repository().changeTicketDepartment(
      ticketId: arg,
      departmentId: departmentId,
    );
    if (scope == _scopeRevision && revision == _detailsRevision) {
      _detailsRevision++;
      state = AsyncData(updated);
    }
  }

  Future<void> deleteTicket() => _repository().deleteTicket(arg);
}
