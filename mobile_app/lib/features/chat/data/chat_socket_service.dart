import 'dart:async';
import 'dart:io';

import 'package:socket_io_client/socket_io_client.dart' as io;
import '../../../core/network/client_version.dart';

class ChatSocketEvent {
  const ChatSocketEvent({required this.type, required this.payload});

  final String type;
  final Map<String, dynamic> payload;

  Set<String> get receiptMessageIds {
    final ids = payload['messageIds'];
    return {
      if (payload['messageId'] case final String id when id.isNotEmpty) id,
      if (ids is List) ...ids.whereType<String>().where((id) => id.isNotEmpty),
    };
  }
}

class ChatSocketService {
  ChatSocketService({this.onUpdateRequired});

  final void Function(String, RequiredClientUpdate)? onUpdateRequired;
  final StreamController<ChatSocketEvent> _eventsController =
      StreamController<ChatSocketEvent>.broadcast();
  final Set<String> _joinedConversationIds = <String>{};

  io.Socket? _socket;
  String? _connectedBaseUrl;
  String? _connectedToken;
  String _presenceStatus = 'online';
  bool _manualDisconnect = false;

  Stream<ChatSocketEvent> get events => _eventsController.stream;

  io.Socket? get socket => _socket;

  bool get isConnected => _socket?.connected == true;

  bool _isSessionExpiredError(Object? error) {
    final message = error?.toString().toLowerCase() ?? '';
    return message.contains('session expired') ||
        message.contains('invalid or expired token') ||
        message.contains('token version mismatch') ||
        message.contains('jwt expired');
  }

  Future<void> connect({
    required String baseUrl,
    required String token,
    String clientType = 'mobile',
  }) async {
    if (isConnected &&
        _connectedBaseUrl == baseUrl &&
        _connectedToken == token) {
      return;
    }

    disconnect(clearJoined: false);
    _connectedBaseUrl = baseUrl;
    _connectedToken = token;
    _presenceStatus = 'online';
    _manualDisconnect = false;

    final clientVersion = await ClientVersion.current;
    if (_connectedBaseUrl != baseUrl || _connectedToken != token) return;
    final completer = Completer<void>();
    final socket = io.io(
      baseUrl,
      io.OptionBuilder()
          .setTransports(['websocket'])
          .setPath('/socket.io')
          .enableForceNew()
          .disableAutoConnect()
          .enableReconnection()
          .setReconnectionDelay(1200)
          .setReconnectionDelayMax(30000)
          .setAuth({
            'token': token,
                'monitorOnDemand': true,
            'clientType': clientType,
            'appVersion': clientVersion.version,
            'deviceInfo': {
              'platform': Platform.isIOS ? 'ios' : 'android',
              'os': Platform.operatingSystem,
              'appVersion': clientVersion.version,
            },
          })
          .setExtraHeaders({
            'Authorization': 'Bearer $token',
            'x-client-type': clientType,
          })
          .build(),
    );

    void stopRejectedSocket() {
      _manualDisconnect = true;
      try {
        socket.disconnect();
        socket.dispose();
      } catch (_) {}
      if (identical(_socket, socket)) {
        _socket = null;
        _connectedBaseUrl = null;
        _connectedToken = null;
      }
      if (!completer.isCompleted) {
        completer.complete();
      }
    }

    socket.onConnect((_) {
      _manualDisconnect = false;
      _rejoinConversations();
      _emitPresenceStatus(_presenceStatus);
      _eventsController.add(
        const ChatSocketEvent(type: 'socket_connected', payload: {}),
      );
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    socket.on('app_update_required', (data) {
      final update = RequiredClientUpdate.fromDetails(data);
      if (update != null) onUpdateRequired?.call(baseUrl, update);
    });
    socket.onConnectError((error) {
      final update = RequiredClientUpdate.fromDetails(error is Map ? error['data'] : null);
      if (update != null) {
        onUpdateRequired?.call(baseUrl, update);
        stopRejectedSocket();
        return;
      }
      if (_isSessionExpiredError(error)) {
        _eventsController.add(
          ChatSocketEvent(
            type: 'session_expired',
            payload: {
              'message':
                  error?.toString() ?? 'Session expired. Please login again.',
            },
          ),
        );
        stopRejectedSocket();
        return;
      }
      if (!completer.isCompleted) {
        _eventsController.add(
          ChatSocketEvent(
            type: 'socket_reconnecting',
            payload: {
              'message': error?.toString() ?? 'Socket connection failed',
            },
          ),
        );
        return;
      }
      _eventsController.add(
        ChatSocketEvent(
          type: 'socket_reconnecting',
          payload: {'message': error?.toString() ?? 'Socket connection failed'},
        ),
      );
    });
    socket.onReconnectAttempt((attempt) {
      _eventsController.add(
        ChatSocketEvent(
          type: 'socket_reconnecting',
          payload: {'attempt': attempt},
        ),
      );
    });
    socket.onReconnectError((error) {
      _eventsController.add(
        ChatSocketEvent(
          type: 'socket_reconnecting',
          payload: {'message': error?.toString() ?? 'Socket reconnect failed'},
        ),
      );
    });
    socket.onReconnectFailed((_) {
      _eventsController.add(
        const ChatSocketEvent(type: 'socket_disconnected', payload: {}),
      );
    });
    socket.onError((error) {
      _eventsController.add(
        ChatSocketEvent(
          type: 'socket_error',
          payload: {'message': error?.toString() ?? 'Socket error'},
        ),
      );
    });
    socket.onDisconnect((reason) {
      if (_manualDisconnect) {
        return;
      }
      _eventsController.add(
        ChatSocketEvent(
          type: 'socket_reconnecting',
          payload: {'reason': reason},
        ),
      );
    });

    void bind(String eventName) {
      socket.on(eventName, (data) {
        final normalizedData = data is List && data.isNotEmpty
            ? data.first
            : data;
        final payload = normalizedData is Map
            ? Map<String, dynamic>.from(normalizedData)
            : <String, dynamic>{'value': normalizedData};
        _eventsController.add(
          ChatSocketEvent(type: eventName, payload: payload),
        );
      });
    }

    bind('receive_message');
    bind('scheduled_message_sent');
    bind('typing');
    bind('stop_typing');
    bind('message_seen');
    bind('message_delivered');
    bind('conversation_updated');
    bind('unread_count_updated');
    bind('message_deleted');
    bind('message_updated');
    bind('message_nudge');
    bind('message_reaction_added');
    bind('conversation_deleted');
    bind('conversation_state_changed');
    bind('user_online');
    bind('user_offline');
    bind('presence_updated');
    bind('announcements_updated');
    bind('updates_updated');
    bind('departments_updated');
    bind('branches_updated');
    bind('users_updated');
    bind('user_profile_updated');
    bind('force_logout');
    bind('printers_catalog_updated');
    bind('print_job_status');
    bind('print_job_requested');
    bind('desktop_storage_updated');
    bind('file_save_requested');
    bind('file_save_progress');
    bind('file_save_status');
    bind('file_receive_requested');
    bind('file_receive_progress');
    bind('file_receive_status');
    bind('attachment_rehydrate_requested');
    bind('ticket_updated');
    bind('tickets_updated');
    bind('ticket_settings_updated');
    bind('stickers_updated');
    bind('clipboard_synced');
    bind('clipboard_history_updated');
    bind('quick_replies_updated');
    bind('reminders_updated');
    bind('workspace_docs_updated');

    socket.connect();
    _socket = socket;
    try {
      await completer.future.timeout(const Duration(seconds: 8));
    } on TimeoutException {
      _eventsController.add(
        const ChatSocketEvent(type: 'socket_reconnecting', payload: {}),
      );
      return;
    } catch (e, stackTrace) {
      try {
        socket.disconnect();
        socket.dispose();
      } catch (_) {}
      _socket = null;
      _connectedBaseUrl = null;
      _connectedToken = null;
      Error.throwWithStackTrace(e, stackTrace);
    }
  }

  void joinConversation(String conversationId) {
    _joinedConversationIds.add(conversationId);
    setPresenceOnline();
    _socket?.emit('join_conversation', {'conversationId': conversationId});
  }

  void leaveConversation(String conversationId) {
    _joinedConversationIds.remove(conversationId);
    _socket?.emit('leave_conversation', {'conversationId': conversationId});
  }

  void sendTyping(String conversationId) {
    setPresenceOnline();
    _socket?.emit('typing', {'conversationId': conversationId});
  }

  void stopTyping(String conversationId) {
    _socket?.emit('stop_typing', {'conversationId': conversationId});
  }

  void markSeen(String conversationId) {
    final socket = _socket;
    if (socket == null || !socket.connected) return;
    setPresenceOnline();
    socket.volatile.emit('message_seen', {'conversationId': conversationId});
  }

  void markActivity() {
    setPresenceOnline();
  }

  void setPresenceOnline() {
    setPresenceStatus('online');
  }

  void setPresenceIdle() {
    setPresenceStatus('idle');
  }

  void setPresenceMeeting() {
    setPresenceStatus('meeting');
  }

  void setPresenceLunch() {
    setPresenceStatus('lunch');
  }

  void setPresenceOffline() {
    setPresenceStatus('offline', forceEmit: true);
  }

  void setPresenceStatus(String status, {bool forceEmit = false}) {
    final normalized = switch (status.toLowerCase()) {
      'online' => 'online',
      'idle' => 'idle',
      'meeting' => 'meeting',
      'lunch' => 'lunch',
      'offline' => 'offline',
      _ => 'online',
    };
    if (!forceEmit && _presenceStatus == normalized && isConnected) {
      return;
    }
    _presenceStatus = normalized;
    _emitPresenceStatus(normalized);
  }

  void _emitPresenceStatus(String status) {
    _socket?.emit('presence:activity', {'status': status});
  }

  void emitEvent(String eventName, [Map<String, dynamic> payload = const {}]) {
    _socket?.emit(eventName, payload);
  }

  Future<Map<String, dynamic>> emitWithAck(
    String eventName,
    Map<String, dynamic> payload, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final socket = await _waitForConnectedSocket(timeout: timeout);
    if (socket == null) {
      return <String, dynamic>{
        'ok': false,
        'success': false,
        'error': 'Socket is not connected.',
      };
    }

    final completer = Completer<Map<String, dynamic>>();
    socket.emitWithAck(
      eventName,
      payload,
      ack: (dynamic data) {
        final map = data is Map
            ? Map<String, dynamic>.from(data)
            : <String, dynamic>{
                'ok': false,
                'success': false,
                'error': 'Unexpected ack payload',
              };
        if (!completer.isCompleted) {
          completer.complete(map);
        }
      },
    );

    try {
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      return <String, dynamic>{
        'ok': false,
        'success': false,
        'error': 'Socket ack timeout.',
      };
    }
  }

  Future<io.Socket?> _waitForConnectedSocket({
    required Duration timeout,
  }) async {
    final socket = _socket;
    if (socket == null) {
      return null;
    }
    if (socket.connected) {
      return socket;
    }

    final waitTimeout = timeout < const Duration(seconds: 6)
        ? timeout
        : const Duration(seconds: 6);
    try {
      await events
          .firstWhere((event) => event.type == 'socket_connected')
          .timeout(waitTimeout);
    } catch (_) {}

    final latest = _socket;
    return latest != null && latest.connected ? latest : null;
  }

  void _rejoinConversations() {
    for (final conversationId in _joinedConversationIds) {
      _socket?.emit('join_conversation', {'conversationId': conversationId});
    }
  }

  void disconnect({bool clearJoined = true}) {
    _manualDisconnect = true;
    _presenceStatus = 'offline';
    final socket = _socket;
    if (socket == null) {
      _connectedBaseUrl = null;
      _connectedToken = null;
      if (clearJoined) {
        _joinedConversationIds.clear();
      }
      return;
    }

    if (socket.connected) {
      socket.emit('presence:activity', {'status': 'offline'});
    }
    socket.disconnect();
    socket.dispose();

    _socket = null;
    _connectedBaseUrl = null;
    _connectedToken = null;
    if (clearJoined) {
      _joinedConversationIds.clear();
    }
  }

  void dispose() {
    disconnect();
    _eventsController.close();
  }
}
