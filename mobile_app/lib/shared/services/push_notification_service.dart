import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/config/api_base_url_store.dart';
import '../../core/network/api_client.dart';
import '../../features/auth/data/auth_repository.dart';
import '../../firebase_options.dart';
import 'local_notification_service.dart';
import 'permission_request_coordinator.dart';

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }
    final data = message.data;
    final type = data['type']?.toString();
    final conversationId = data['conversationId']?.toString().trim();

    final plugin = FlutterLocalNotificationsPlugin();

    if (type == 'dismiss_chat' &&
        conversationId != null &&
        conversationId.isNotEmpty) {
      await LocalNotificationService.cancelDeliveredChatNotifications(plugin, {
        conversationId,
      });
      return;
    }

    // iOS shows the alert itself and must never clear the notification
    // center from a background wake; only Android cleans up after logout.
    if (!Platform.isAndroid) return;
    final baseUrl = await ApiBaseUrlStore().load();
    if (await AuthRepository.readStoredAccessToken(serverBaseUrl: baseUrl) ==
        null) {
      await plugin.cancelAll();
      return;
    }
  } catch (_) {}
}

class PushNotificationService {
  PushNotificationService(
    this._apiClient,
    this._authRepository,
    this._localNotificationService,
    this._isConversationVisible,
  );

  static const _deviceIdKey = 'push_device_id';

  final ApiClient _apiClient;
  final AuthRepository _authRepository;
  final LocalNotificationService _localNotificationService;
  final bool Function(String conversationId) _isConversationVisible;

  StreamSubscription<String>? _tokenRefreshSubscription;
  StreamSubscription<RemoteMessage>? _foregroundMessageSubscription;
  StreamSubscription<RemoteMessage>? _openedMessageSubscription;
  final StreamController<Map<String, dynamic>> _openedController =
      StreamController<Map<String, dynamic>>.broadcast();
  Future<void> _registrationTail = Future<void>.value();
  Future<void>? _initialization;
  Future<void>? _registration;
  bool _firebaseReady = false;
  Map<String, dynamic>? _pendingOpenedPayload;

  Stream<Map<String, dynamic>> get openedNotifications =>
      _openedController.stream;

  static Future<void> registerBackgroundHandler() async {
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  }

  Future<void> initialize() async {
    try {
      await (_initialization ??= _initialize());
    } catch (error) {
      _initialization = null;
      debugPrint('[PushNotificationService] Initialization failed: $error');
    }
  }

  Future<void> _initialize() async {
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(
          options: DefaultFirebaseOptions.currentPlatform,
        );
      }
      _firebaseReady = true;
    } catch (e) {
      debugPrint('[PushNotificationService] Firebase initialize failed: $e');
      _firebaseReady = false;
      rethrow;
    }

    final messaging = FirebaseMessaging.instance;
    await messaging.setAutoInitEnabled(true);
    // The permission prompt is deferred to [_registerForAuthenticatedUser]:
    // initialize() also runs on the signed-out path (logout cleanup), and
    // asking on the login screen, before the user has an account, is the
    // moment people most often tap "Don't Allow".
    // Foreground notifications are rendered via LocalNotificationService so
    // mute settings, preview preferences, and active-chat suppression apply.
    await messaging.setForegroundNotificationPresentationOptions(
      alert: false,
      badge: false,
      sound: false,
    );

    _foregroundMessageSubscription = FirebaseMessaging.onMessage.listen((
      message,
    ) async {
      final payload = _messagePayload(message);
      final type = payload['type']?.toString();
      final conversationId = payload['conversationId']?.toString().trim();

      if (type == 'dismiss_chat' &&
          conversationId != null &&
          conversationId.isNotEmpty) {
        await _localNotificationService.cancelConversationNotifications(
          conversationId,
        );
        return;
      }

      if ((type == 'chat' || type == 'chat_reaction') &&
          conversationId != null &&
          conversationId.isNotEmpty &&
          _isConversationVisible(conversationId)) {
        return;
      }

      final authToken = await _authRepository.getToken();
      if (authToken == null || authToken.isEmpty) {
        return;
      }

      final title =
          message.notification?.title ??
          payload['title']?.toString() ??
          'رسالة جديدة';
      final body =
          message.notification?.body ??
          payload['body']?.toString() ??
          'لديك رسالة جديدة';
      await _localNotificationService.showIncomingMessage(
        title: title,
        body: body,
        payload: payload,
      );
    });

    _openedMessageSubscription = FirebaseMessaging.onMessageOpenedApp.listen((
      message,
    ) {
      _emitOpenedPayload(_messagePayload(message));
    });

    _tokenRefreshSubscription = messaging.onTokenRefresh.listen((token) {
      unawaited(_registerToken(token));
    });

    try {
      final initialMessage = await messaging.getInitialMessage();
      if (initialMessage != null) {
        _emitOpenedPayload(_messagePayload(initialMessage));
      }
    } catch (error) {
      debugPrint(
        '[PushNotificationService] Could not read launch notification: $error',
      );
    }
  }

  Future<void> registerForAuthenticatedUser() async {
    if (_registration != null) return _registration!;
    try {
      await (_registration = _registerForAuthenticatedUser());
    } finally {
      _registration = null;
    }
  }

  bool _permissionRequested = false;

  Future<void> _ensureNotificationPermission() async {
    if (_permissionRequested) return;
    _permissionRequested = true;
    await PermissionRequestCoordinator.run(
      () => FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      ),
    );
  }

  Future<void> _registerForAuthenticatedUser() async {
    await initialize();
    if (!_firebaseReady) {
      return;
    }
    try {
      await _ensureNotificationPermission();
      if (Platform.isIOS) {
        String? apnsToken = await FirebaseMessaging.instance.getAPNSToken();
        for (var attempt = 0; apnsToken == null && attempt < 7; attempt++) {
          await Future<void>.delayed(const Duration(seconds: 1));
          apnsToken = await FirebaseMessaging.instance.getAPNSToken();
        }
        if (apnsToken == null) {
          debugPrint(
            '[PushNotificationService] APNs token unavailable on iOS '
            '(check the signed push entitlement and device registration).',
          );
          return;
        }
      }
      final token = await FirebaseMessaging.instance.getToken();
      if (token == null || token.trim().isEmpty) {
        debugPrint('[PushNotificationService] FCM token is empty/null');
        return;
      }
      await _registerToken(token);
    } catch (e) {
      debugPrint(
        '[PushNotificationService] registerForAuthenticatedUser error: $e',
      );
    }
  }

  Future<String?> getCurrentToken() async {
    try {
      if (!_firebaseReady) await initialize();
      if (!_firebaseReady) return null;
      final messaging = FirebaseMessaging.instance;
      if (Platform.isIOS && await messaging.getAPNSToken() == null) return null;
      return await messaging.getToken();
    } catch (_) {
      return null;
    }
  }

  Future<void> unregisterCurrentDevice() async {
    await initialize();
    if (!_firebaseReady) {
      return;
    }
    String? token;
    try {
      token = await FirebaseMessaging.instance.getToken();
    } catch (_) {}
    final authToken = await _authRepository.getToken();
    final deviceId = await _loadOrCreateDeviceId();

    if (authToken != null && authToken.isNotEmpty) {
      try {
        await _apiClient.dio.delete<Map<String, dynamic>>(
          '/api/users/me/push-devices',
          data: {
            if (token != null && token.isNotEmpty) 'token': token,
            'deviceId': deviceId,
          },
          options: Options(headers: {'Authorization': 'Bearer $authToken'}),
        );
      } catch (_) {}
    }

    try {
      await FirebaseMessaging.instance.deleteToken();
    } catch (_) {}
  }

  Future<void> dispose() async {
    await _tokenRefreshSubscription?.cancel();
    await _foregroundMessageSubscription?.cancel();
    await _openedMessageSubscription?.cancel();
    await _openedController.close();
  }

  Map<String, dynamic>? takePendingOpenedPayload() {
    final payload = _pendingOpenedPayload;
    _pendingOpenedPayload = null;
    return payload;
  }

  Future<void> _registerToken(String token) {
    final pending = _registrationTail.then((_) => _sendRegistration(token));
    _registrationTail = pending.catchError((Object _) {});
    return _registrationTail;
  }

  Future<void> _sendRegistration(String token) async {
    final authToken = await _authRepository.getToken();
    if (authToken == null || authToken.isEmpty) {
      return;
    }
    final notificationToneId = await _localNotificationService
        .getCurrentNotificationToneId();
    final groupToneId = await _localNotificationService
        .getCurrentGroupToneId();
    // 'system' is sent as 'default' so older servers still accept the
    // registration; the channel / system-sound flags carry the real choice.
    String serverTone(String id) => id == 'system' ? 'default' : id;
    String? appVersion;
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.version.trim().isNotEmpty) {
        appVersion = info.version.trim();
      }
    } catch (_) {}

    try {
      await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/users/me/push-devices',
        data: {
          'token': token,
          'platform': Platform.isIOS ? 'ios' : 'android',
          'deviceId': await _loadOrCreateDeviceId(),
          'deviceName': Platform.operatingSystem,
          if (appVersion != null) 'appVersion': appVersion,
          'notificationToneId': serverTone(notificationToneId),
          'groupNotificationToneId': serverTone(groupToneId),
          if (Platform.isAndroid) ...{
            'androidChannelId': await _localNotificationService
                .androidChannelIdFor(group: false),
            'groupAndroidChannelId': await _localNotificationService
                .androidChannelIdFor(group: true),
          },
          if (Platform.isIOS) ...{
            'iosSystemSound': notificationToneId == 'system',
            'groupIosSystemSound': groupToneId == 'system',
          },
        },
        options: Options(headers: {'Authorization': 'Bearer $authToken'}),
      );
    } catch (e) {
      debugPrint('[PushNotificationService] _registerToken failed: $e');
    }
  }

  Future<String> _loadOrCreateDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_deviceIdKey);
    if (existing != null && existing.trim().isNotEmpty) {
      return existing.trim();
    }

    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    final created = bytes
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .join();
    await prefs.setString(_deviceIdKey, created);
    return created;
  }

  Map<String, dynamic> _messagePayload(RemoteMessage message) {
    final payload = Map<String, dynamic>.from(message.data);
    final title = message.notification?.title?.trim();
    final body = message.notification?.body?.trim();
    if (title != null && title.isNotEmpty) {
      payload.putIfAbsent('title', () => title);
    }
    if (body != null && body.isNotEmpty) {
      payload.putIfAbsent('body', () => body);
    }
    return payload;
  }

  void _emitOpenedPayload(Map<String, dynamic> payload) {
    if (payload.isEmpty) {
      return;
    }
    if (_openedController.hasListener) {
      _openedController.add(payload);
    } else {
      _pendingOpenedPayload = payload;
    }
  }
}
