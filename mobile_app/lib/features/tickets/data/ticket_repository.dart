import '../../../core/network/api_client.dart';
import '../models/ticket_models.dart';
import 'ticket_response_parser.dart';

class TicketRepository {
  TicketRepository(this._apiClient);

  final ApiClient _apiClient;

  Future<TicketOverviewData> fetchOverview({
    String? scope,
    String? status,
    String? priority,
    String? query,
    String? ticketType,
    int limit = 120,
  }) async {
    final ticketsResponse = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/tickets',
      queryParameters: {
        if (scope != null && scope.trim().isNotEmpty) 'scope': scope.trim(),
        if (status != null && status.trim().isNotEmpty) 'status': status.trim(),
        if (priority != null && priority.trim().isNotEmpty)
          'priority': priority.trim(),
        if (ticketType != null && ticketType.trim().isNotEmpty)
          'ticketType': ticketType.trim(),
        if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
        'limit': limit,
      },
    );

    final settingsResponse = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/tickets/settings',
    );

    final ticketsBody = asStringKeyedMap(ticketsResponse.data);
    final tickets = readTicketsList(
      ticketsBody,
    ).map(TicketItem.fromJson).toList();
    final settings = TicketSettingsData.fromJson(
      readObject(asStringKeyedMap(settingsResponse.data), 'settings'),
    );

    return TicketOverviewData(tickets: tickets, settings: settings);
  }

  Future<TicketDetailsData> fetchTicketDetails(String ticketId) async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/tickets/$ticketId',
    );

    final body = asStringKeyedMap(response.data);
    final ticket = TicketItem.fromJson(readTicketMap(body));
    final updates = readUpdatesList(
      body,
    ).map(TicketUpdateItem.fromJson).toList();
    final settingsResponse = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/tickets/settings',
    );
    final settings = TicketSettingsData.fromJson(
      readObject(asStringKeyedMap(settingsResponse.data), 'settings'),
    );
    final meta = readMeta(body);
    final canManage = meta['canManage'] == true;

    return TicketDetailsData(
      ticket: ticket,
      updates: updates,
      settings: settings,
      canManage: canManage,
      canChangeDepartment: meta['canChangeDepartment'] == true,
      isSystemAdmin: meta['isSystemAdmin'] == true,
    );
  }

  Future<TicketItem> createTicket({
    required String title,
    required String description,
    String priority = 'normal',
    String ticketType = 'ticket',
    String? targetDepartmentId,
  }) async {
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/tickets',
      data: {
        'title': title.trim(),
        'description': description.trim(),
        'priority': priority,
        'ticketType': ticketType,
        if (targetDepartmentId != null)
          'targetDepartmentId': targetDepartmentId,
      },
    );

    return parseTicketItem(asStringKeyedMap(response.data));
  }

  Future<TicketDetailsData> addComment({
    required String ticketId,
    required String message,
    bool internalNote = false,
  }) async {
    await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/tickets/$ticketId/comments',
      data: {
        'message': message.trim(),
        if (internalNote) 'visibility': 'internal',
      },
    );
    return fetchTicketDetails(ticketId);
  }

  Future<TicketDetailsData> updateStatus({
    required TicketDetailsData current,
    required String status,
  }) async {
    final ticketId = current.ticket.id;
    final response = await _apiClient.dio.patch<Map<String, dynamic>>(
      '/api/tickets/$ticketId/status',
      data: {'status': status},
    );
    final body = asStringKeyedMap(response.data);
    final ticket = TicketItem.fromJson(readTicketMap(body));
    if (ticket.id != ticketId || ticket.status != status) {
      return fetchTicketDetails(ticketId);
    }
    final updateMap = readObject(body, 'update');
    final update = looksLikeUpdateMap(updateMap)
        ? TicketUpdateItem.fromJson(normalizeUpdateMap(updateMap))
        : null;
    return TicketDetailsData(
      ticket: ticket,
      updates: [
        ...current.updates,
        if (update != null &&
            !current.updates.any((entry) => entry.id == update.id))
          update,
      ],
      settings: current.settings,
      canManage: current.canManage,
      canChangeDepartment: current.canChangeDepartment,
      isSystemAdmin: current.isSystemAdmin,
    );
  }

  Future<TicketDetailsData> assignTicket({
    required String ticketId,
    String? assignedToId,
  }) async {
    await _apiClient.dio.patch<Map<String, dynamic>>(
      '/api/tickets/$ticketId/assignee',
      data: {'assignedToId': assignedToId},
    );
    return fetchTicketDetails(ticketId);
  }

  Future<TicketDetailsData> changeTicketDepartment({
    required String ticketId,
    required String departmentId,
  }) async {
    await _apiClient.dio.patch<Map<String, dynamic>>(
      '/api/tickets/$ticketId/department',
      data: {'departmentId': departmentId},
    );
    return fetchTicketDetails(ticketId);
  }

  Future<void> deleteTicket(String ticketId) async {
    await _apiClient.dio.delete<Map<String, dynamic>>('/api/tickets/$ticketId');
  }

  Future<TicketSettingsData> fetchSettings() async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/tickets/settings',
    );
    return TicketSettingsData.fromJson(
      response.data?['settings'] as Map<String, dynamic>?,
    );
  }

  Future<TicketSupportUsersData> fetchSupportUsers() async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/tickets/support-users',
    );

    final users = (response.data?['users'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(TicketSupportUser.fromJson)
        .toList();
    final supportAgentIds =
        (response.data?['supportAgentIds'] as List<dynamic>? ?? const [])
            .map((entry) => entry.toString())
            .toList();

    return TicketSupportUsersData(
      users: users,
      supportAgentIds: supportAgentIds,
    );
  }

  Future<TicketSettingsData> updateSupportAgents(
    List<String> supportAgentIds, {
    Map<String, List<String>>? exportPermissionsByUserId,
  }) async {
    final response = await _apiClient.dio.put<Map<String, dynamic>>(
      '/api/tickets/settings',
      data: {
        'supportAgentIds': supportAgentIds,
        if (exportPermissionsByUserId != null)
          'exportPermissionsByUserId': exportPermissionsByUserId,
      },
    );
    return TicketSettingsData.fromJson(
      response.data?['settings'] as Map<String, dynamic>?,
    );
  }

  Future<List<TicketActor>> fetchAssignableUsers(String ticketId) async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/tickets/$ticketId/assignees',
    );
    return readObjectList(asStringKeyedMap(response.data), 'users')
        .map(TicketActor.fromJson)
        .toList();
  }

  Future<List<TicketActor>> fetchDepartmentHandlers(
    String departmentId, {
    String handlerType = 'complaint',
  }) async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/tickets/settings/departments/$departmentId/handlers',
      queryParameters: {'handlerType': handlerType},
    );
    final body = asStringKeyedMap(response.data);
    return readObjectList(body, 'users').map(TicketActor.fromJson).toList();
  }

  Future<List<TicketActor>> updateDepartmentHandlers(
    String departmentId,
    List<String> handlerIds, {
    String handlerType = 'complaint',
  }) async {
    final response = await _apiClient.dio.put<Map<String, dynamic>>(
      '/api/tickets/settings/departments/$departmentId/handlers',
      data: {'handlerIds': handlerIds, 'handlerType': handlerType},
    );
    final body = asStringKeyedMap(response.data);
    return readObjectList(body, 'users').map(TicketActor.fromJson).toList();
  }
}
