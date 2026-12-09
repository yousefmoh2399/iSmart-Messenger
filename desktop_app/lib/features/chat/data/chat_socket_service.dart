import 'dart:async';
import 'dart:io' as io_dart;
import 'package:flutter/foundation.dart';

import 'package:socket_io_client/socket_io_client.dart' as io;
import '../../../core/network/client_version.dart';
import '../../../shared/services/web_platform_bridge.dart' as web_bridge;

import '../../../../shared/services/print_job_processor.dart';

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

class ChatSocketService implements PrintStatusEmitter {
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
  final Map<String, dynamic Function(dynamic)> _exactHandlers =
      <String, dynamic Function(dynamic)>{};

  Stream<ChatSocketEvent> get events => _eventsController.stream;

  io.Socket? get socket => _socket;

  bool get isConnected => _socket?.connected == true;

  String? get socketId => _socket?.id;

  /// Updates the handshake token stored for future auto-reconnects without
  /// disconnecting an already-healthy socket connection during silent refresh.
  void updateAuthToken(String token) {
    final normalized = token.trim();
    if (normalized.isEmpty || _connectedToken == normalized) {
      return;
    }
    _connectedToken = normalized;
    final socket = _socket;
    if (socket == null) {
      return;
    }
    try {
      final options = socket.io.options;
      if (options is Map) {
        final auth = options['auth'];
        if (auth is Map) {
          auth['token'] = normalized;
        }
        final headers = options['extraHeaders'];
        if (headers is Map) {
          headers['Authorization'] = 'Bearer $normalized';
        }
      }
    } catch (_) {}
  }

  bool _isSessionExpiredError(Object? error) {
    final message = error?.toString().toLowerCase() ?? '';
    return message.contains('session expired') ||
        message.contains('login again') ||
        message.contains('invalid or expired token') ||
        message.contains('token version mismatch');
  }

  Future<void> connect({
    required String baseUrl,
    required String token,
    String clientType = 'desktop',
    io.Socket? socketOverride,
  }) async {
    if (isConnected &&
        _connectedBaseUrl == baseUrl &&
        _connectedToken == token) {
      return;
    }

    disconnect(clearJoined: false);
    _connectedBaseUrl = baseUrl;
    _connectedToken = token;
    final electron = kIsWeb && web_bridge.isElectron();
    _presenceStatus = electron ? 'idle' : 'online';
    _manualDisconnect = false;

    final clientVersion = await ClientVersion.current;
    if (_connectedBaseUrl != baseUrl || _connectedToken != token) return;
    final completer = Completer<void>();
    Map<String, dynamic> deviceInfo = {};
    if (kIsWeb) {
      if (web_bridge.isElectron()) {
        try {
          final eInfo = await web_bridge.getElectronDeviceInfo();
          deviceInfo = {
            'os': eInfo['osName'] ?? 'windows',
            'osVersion': eInfo['osVersion']?.toString() ?? '',
            'hostname': eInfo['hostName']?.toString() ?? '',
            'platform': 'win32',
            'arch': eInfo['architecture']?.toString() ?? 'x64',
          };
        } catch (_) {
          deviceInfo = {'os': 'windows'};
        }
        try {
          final window = await web_bridge.getElectronWindowState();
          if (window != null &&
              window['systemAvailable'] != false &&
              window['isForeground'] == true &&
              window['isVisible'] == true &&
              window['isMinimized'] != true) {
            _presenceStatus = 'online';
          }
        } catch (_) {}
      } else {
        deviceInfo = {'os': 'web'};
      }
    } else {
      try {
        deviceInfo = {
          'os': io_dart.Platform.operatingSystem,
          'osVersion': io_dart.Platform.operatingSystemVersion,
          'hostname': io_dart.Platform.localHostname,
          'platform': io_dart.Platform.operatingSystem,
        };
      } catch (_) {}
    }
    deviceInfo['appVersion'] = clientVersion.version;

    final socket =
        socketOverride ??
        io.io(
            Uri.parse(baseUrl).origin,
          io.OptionBuilder()
              .setTransports(['websocket', 'polling'])
              .setPath('/socket.io')
              .enableForceNew()
              .disableAutoConnect()
              .enableReconnection()
              .setReconnectionDelay(2000)
              .setReconnectionDelayMax(30000)
              .setReconnectionAttempts(999999)
              .setRandomizationFactor(0.4)
              .setAuth({
                'token': token,
                'monitorOnDemand': true,
                'clientType': clientType,
                'appVersion': clientVersion.version,
                if (electron) 'explicitDesktopPresence': true,
                'deviceInfo': deviceInfo,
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
      _emitPresenceStatus(_presenceStatus);
      _rejoinConversations();
      _eventsController.add(
        const ChatSocketEvent(type: 'socket_connected', payload: {}),
      );
      if (!completer.isCompleted) {
        completer.complete();
      }
    });

    if (socketOverride != null) {
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
    socket.on('app_update_required', (data) {
      final update = RequiredClientUpdate.fromDetails(data, server: baseUrl);
      if (update != null) onUpdateRequired?.call(baseUrl, update);
    });
    socket.onConnectError((error) {
      final update = RequiredClientUpdate.fromDetails(
        error is Map ? error['data'] : null, server: baseUrl,
      );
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
      final oldHandler = _exactHandlers[eventName];
      if (oldHandler != null && _socket != null) {
        _socket!.off(eventName, oldHandler);
      }
      void newHandler(dynamic data) {
        final normalizedData = data is List && data.isNotEmpty
            ? data.first
            : data;
        final payload = normalizedData is Map
            ? Map<String, dynamic>.from(normalizedData)
            : <String, dynamic>{'value': normalizedData};
        _eventsController.add(
          ChatSocketEvent(type: eventName, payload: payload),
        );
      }

      _exactHandlers[eventName] = newHandler;
      socket.on(eventName, newHandler);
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
    bind('app_settings_updated');
    bind('updates_updated');
    bind('update_telemetry');
    bind('departments_updated');
    bind('branches_updated');
    bind('users_updated');
    bind('user_profile_updated');
    bind('force_logout');
    bind('printers_catalog_updated');
    bind('printers_catalog_refresh_requested');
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
    bind('backup_job_updated');
    bind('ticket_settings_updated');
    bind('stickers_updated');
    bind('clipboard_synced');
    bind('clipboard_history_updated');
    bind('quick_replies_updated');
    bind('reminders_updated');
    bind('workspace_docs_updated');
    bind('api_request_telemetry');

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

  Future<bool> markSeen(String conversationId) async {
    final socket = _socket;
    if (socket == null || !socket.connected) return false;
    try {
      // A read receipt describes the open view now and must not be replayed.
      final ack = await socket.volatile.timeout(4000).emitWithAckAsync(
        'message_seen',
        {'conversationId': conversationId},
      );
      return ack is Map && ack['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  void markActivity() {
    setPresenceOnline();
  }

  void setPresenceOnline() {
    if (kIsWeb && web_bridge.isElectron()) return;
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
    if (isConnected) {
      _socket?.emit('presence:activity', {'status': status});
    }
  }

  @override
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
      _exactHandlers.clear();
      return;
    }

    if (socket.connected) {
      socket.emit('presence:activity', {'status': 'offline'});
    }

    for (final entry in _exactHandlers.entries) {
      try {
        socket.off(entry.key, entry.value);
      } catch (_) {}
    }
    _exactHandlers.clear();

    socket.disconnect();
    socket.dispose();

    _socket = null;
    _connectedBaseUrl = null;
    _connectedToken = null;
    if (clearJoined) {
      _joinedConversationIds.clear();
    }
  }

  void reportClientError({
    required String source,
    required String errorMessage,
    Map<String, dynamic>? errorContext,
    String? stackTrace,
  }) {
    if (!isConnected) return;
    _socket?.emitWithAck(
      'report_client_error',
      {
        'source': source,
        'errorMessage': errorMessage,
        'errorContext': errorContext,
        'stackTrace': stackTrace,
      },
      ack: (_) {},
    );
  }

  void dispose() {
    disconnect();
    _eventsController.close();
  }
}

