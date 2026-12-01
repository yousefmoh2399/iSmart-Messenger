import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/config/api_base_url_store.dart';
import '../../core/settings/user_preferences.dart';
import '../../core/settings/user_preferences_store.dart';
import 'permission_request_coordinator.dart';

@pragma('vm:entry-point')
Future<void> onDidReceiveBackgroundNotificationResponse(
  NotificationResponse response,
) async {
  WidgetsFlutterBinding.ensureInitialized();

  final input = response.input?.trim();
  final actionId = response.actionId;
  debugPrint(
    '[BgNotificationReply] Received notification action: $actionId, input: "$input"',
  );

  if (actionId != 'reply_action' || input == null || input.isEmpty) {
    debugPrint(
      '[BgNotificationReply] Ignored: not a valid reply action or empty input',
    );
    return;
  }
  final payloadStr = response.payload;
  if (payloadStr == null || payloadStr.isEmpty) {
    debugPrint('[BgNotificationReply] Aborting: payload is empty');
    return;
  }

  Map<String, dynamic> payload = {};
  try {
    final decoded = jsonDecode(payloadStr);
    if (decoded is Map) {
      payload = Map<String, dynamic>.from(decoded);
    }
  } catch (e) {
    debugPrint('[BgNotificationReply] Failed to decode payload JSON: $e');
    return;
  }

  final conversationId = payload['conversationId']?.toString().trim();
  if (conversationId == null || conversationId.isEmpty) {
    debugPrint(
      '[BgNotificationReply] Aborting: conversationId missing in payload',
    );
    return;
  }

  try {
    final prefs = await SharedPreferences.getInstance();

    // 1. Resolve Auth Token reliably across SharedPreferences and FlutterSecureStorage
    String? token;
    final sessionV1 = prefs.getString('auth_session_v1');
    if (sessionV1 != null && sessionV1.isNotEmpty) {
      try {
        final decoded = jsonDecode(sessionV1);
        if (decoded is Map) {
          token = decoded['accessToken']?.toString();
        }
      } catch (_) {}
    }
    token ??= prefs.getString('auth_token');
    if (token == null || token.isEmpty) {
      final legacySession = prefs.getString('auth_session');
      if (legacySession != null && legacySession.isNotEmpty) {
        try {
          final decoded = jsonDecode(legacySession);
          if (decoded is Map) {
            token = decoded['accessToken']?.toString();
          }
        } catch (_) {}
      }
    }
    if (token == null || token.isEmpty) {
      try {
        const secureStorage = FlutterSecureStorage();
        final secureSession = await secureStorage.read(key: 'auth_session_v1');
        if (secureSession != null && secureSession.isNotEmpty) {
          final decoded = jsonDecode(secureSession);
          if (decoded is Map) {
            token = decoded['accessToken']?.toString();
          }
        }
        token ??= await secureStorage.read(key: 'auth_token');
      } catch (e) {
        debugPrint('[BgNotificationReply] FlutterSecureStorage error: $e');
      }
    }
    if (token == null || token.isEmpty) {
      debugPrint(
        '[BgNotificationReply] Aborting: no authenticated token found',
      );
      return;
    }

    // 2. Resolve Base URL reliably using ApiBaseUrlStore
    final baseUrl = await ApiBaseUrlStore().load();
    debugPrint(
      '[BgNotificationReply] Base URL: $baseUrl | Posting for conv: $conversationId',
    );

    // 3. Post message to backend with badCertificateCallback and timeouts
    final uri = Uri.parse(
      '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/api/chat/messages',
    );
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..badCertificateCallback =
          (X509Certificate cert, String host, int port) => true;

    final request = await client.postUrl(uri);
    request.headers.contentType = ContentType.json;
    request.headers.set('Authorization', 'Bearer $token');
    final clientMsgId = 'bg_reply_${DateTime.now().millisecondsSinceEpoch}';
    final requestBody = <String, dynamic>{
      'conversationId': conversationId,
      'content': input,
      'messageType': 'text',
      'clientMessageId': clientMsgId,
    };
    final replyToMessageId = payload['messageId']?.toString().trim();
    if (replyToMessageId != null && replyToMessageId.isNotEmpty) {
      requestBody['replyToMessageId'] = replyToMessageId;
    }

    request.write(jsonEncode(requestBody));
    final res = await request.close().timeout(const Duration(seconds: 15));
    final resBody = await utf8
        .decodeStream(res)
        .timeout(const Duration(seconds: 5));
    debugPrint('[BgNotificationReply] Server HTTP ${res.statusCode}: $resBody');
    client.close();
  } catch (e, stack) {
    debugPrint('[BgNotificationReply] Exception during send: $e\n$stack');
  } finally {
    // Always dismiss notification and summary to stop Android's infinite progress spinner!
    try {
      final plugin = FlutterLocalNotificationsPlugin();
      if (response.id != null) {
        await plugin.cancel(response.id!);
      }
      final notifIdFromPayload = int.tryParse(
        payload['notificationId']?.toString() ?? '',
      );
      if (notifIdFromPayload != null && notifIdFromPayload != response.id) {
        await plugin.cancel(notifIdFromPayload);
      }
      final summaryId = (conversationId.hashCode.abs() % 800000) + 1000000;
      await plugin.cancel(summaryId);
      debugPrint(
        '[BgNotificationReply] Cancelled notification IDs successfully',
      );
    } catch (e) {
      debugPrint('[BgNotificationReply] Error cancelling notifications: $e');
    }
  }
}

class LocalNotificationService {
  LocalNotificationService({
    required this.appName,
    UserPreferencesStore? preferencesStore,
  }) : _preferencesStore = preferencesStore ?? UserPreferencesStore();

  static const _notificationToneIdKey = 'prefs_notification_tone_id';
  static const _legacyNotificationToneIdKey = 'notificationToneId';
  static const _androidLocalChannelId = 'chat_messages_local_v2';
  static const _androidDefaultChannelId = 'chat_messages_default_v1';
  static const _androidChimeChannelId = 'chat_messages_chime_v1';
  static const _androidAlertChannelId = 'chat_messages_alert_v1';
  static const _androidSilentChannelId = 'chat_messages_silent_v1';

  final String appName;
  final UserPreferencesStore _preferencesStore;
  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  final StreamController<Map<String, dynamic>> _tapController =
      StreamController<Map<String, dynamic>>.broadcast();
  final AudioPlayer _audioPlayer = AudioPlayer();
  bool _initialized = false;
  int _nextId = 1;
  Map<String, dynamic>? _pendingLaunchPayload;

  // Active notifications tracking for WhatsApp-style chat grouping
  final Map<String, List<String>> _conversationSnippets = {};
  final Set<String> _recentMessageIds = <String>{};
  final Queue<String> _recentMessageOrder = Queue<String>();
  static const int _summaryIdOffset = 1000000;
  static const int _maxTrackedMessageIds = 100;
  static const _chatNotificationsChannel = MethodChannel(
    'ismart/chat_notifications',
  );

  Stream<Map<String, dynamic>> get tapEvents => _tapController.stream;

  Map<String, dynamic>? takePendingLaunchPayload() {
    final payload = _pendingLaunchPayload;
    _pendingLaunchPayload = null;
    return payload;
  }

  Future<void> cancel(int id) async {
    try {
      await _plugin.cancel(id);
    } catch (_) {}
  }

  /// Cancels all notifications (child messages and summary) for a specific conversation.
  /// Called when a conversation is opened, cleared, or marked as read.
  Future<void> cancelConversationNotifications(String conversationId) async {
    await cancelReadConversationNotifications([conversationId]);
  }

  Future<void> cancelReadConversationNotifications(Iterable<String> ids) async {
    final conversations = ids
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    if (conversations.isEmpty) return;
    for (final id in conversations) {
      _conversationSnippets.remove(id);
    }
    await cancelDeliveredChatNotifications(_plugin, conversations);
  }

  static Future<void> cancelDeliveredChatNotifications(
    FlutterLocalNotificationsPlugin plugin,
    Set<String> conversationIds,
  ) async {
    if (conversationIds.isEmpty) return;
    try {
      if (Platform.isIOS) {
        await _chatNotificationsChannel.invokeMethod<void>(
          'dismissChats',
          conversationIds.toList(),
        );
        return;
      }
      final notificationTags = {for (final id in conversationIds) 'chat_$id'};
      final notificationGroups = {
        for (final id in conversationIds) 'com.ismart.messenger.chat.$id',
      };
      final active = await plugin.getActiveNotifications();
      for (final notification in active) {
        final id = notification.id;
        if (id == null ||
            (!notificationTags.contains(notification.tag) &&
                !notificationGroups.contains(notification.groupKey))) {
          continue;
        }
        await plugin.cancel(id, tag: notification.tag);
      }
    } catch (_) {
      // Android versions without active-notification enumeration still support
      // cancelling the legacy summary and Firebase's tagged notification.
      if (Platform.isAndroid) {
        for (final id in conversationIds) {
          try {
            await plugin.cancel(
              (id.hashCode.abs() % 800000) + _summaryIdOffset,
            );
          } catch (_) {}
          try {
            await plugin.cancel(0, tag: 'chat_$id');
          } catch (_) {}
        }
      }
    }
  }

  /// Cancels all active notifications across all chats and categories.
  /// Called on logout or when all messages are read.
  Future<void> cancelAllNotifications() async {
    _conversationSnippets.clear();
    try {
      await _plugin.cancelAll();
    } catch (_) {}
  }

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }

    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    final darwin = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
      notificationCategories: <DarwinNotificationCategory>[
        DarwinNotificationCategory(
          'chat_reply_category',
          actions: <DarwinNotificationAction>[
            DarwinNotificationAction.text(
              'reply_action',
              'رد',
              buttonTitle: 'إرسال',
              placeholder: 'اكتب ردك هنا...',
            ),
          ],
        ),
      ],
    );
    const windows = WindowsInitializationSettings(
      appName: 'Workplace Chat',
      appUserModelId: 'workplace.chat.mobile',
      guid: '5f5a15fb-4364-4385-97fc-70c7ce5e6e61',
    );
    final settings = InitializationSettings(
      android: android,
      iOS: darwin,
      windows: windows,
    );

    await _plugin.initialize(
      settings,
      onDidReceiveNotificationResponse: _handleNotificationResponse,
      onDidReceiveBackgroundNotificationResponse:
          onDidReceiveBackgroundNotificationResponse,
    );
    final androidPlugin = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (androidPlugin != null) {
      await PermissionRequestCoordinator.run(
        androidPlugin.requestNotificationsPermission,
      );
    }
    await _createAndroidNotificationChannels(androidPlugin);
    try {
      final launchDetails = await _plugin.getNotificationAppLaunchDetails();
      if (launchDetails != null &&
          launchDetails.didNotificationLaunchApp &&
          launchDetails.notificationResponse != null) {
        _handleNotificationResponse(launchDetails.notificationResponse!);
      }
    } catch (_) {}
    _initialized = true;
  }

  /// Checks if system notification permission is granted by OS
  Future<bool> areNotificationsEnabled() async {
    if (Platform.isAndroid) {
      final androidPlugin = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      return (await androidPlugin?.areNotificationsEnabled()) ?? true;
    }
    if (Platform.isIOS) {
      final iosPlugin = _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      final options = await iosPlugin?.checkPermissions();
      if (options == null) {
        return true;
      }
      return options.isEnabled || options.isAlertEnabled;
    }
    return true;
  }

  String? _iosSoundFileForToneId(String toneId) {
    return switch (NotificationTone.fromId(toneId).id) {
      'chime' => 'chime_tone.caf',
      'alert' => 'alert_tone.caf',
      'silent' => null,
      _ => 'default_tone.caf',
    };
  }

  bool _shouldSkipDuplicateMessage(
    Map<String, dynamic>? payload, {
    required bool isTestNotification,
  }) {
    if (isTestNotification || payload == null) {
      return false;
    }
    final messageId = payload['messageId']?.toString().trim() ?? '';
    if (messageId.isEmpty || payload['type'] != 'chat') {
      return false;
    }
    if (_recentMessageIds.contains(messageId)) {
      return true;
    }
    _recentMessageIds.add(messageId);
    _recentMessageOrder.addLast(messageId);
    while (_recentMessageOrder.length > _maxTrackedMessageIds) {
      final evicted = _recentMessageOrder.removeFirst();
      _recentMessageIds.remove(evicted);
    }
    return false;
  }

  Future<void> showIncomingMessage({
    required String title,
    required String body,
    Map<String, dynamic>? payload,
    bool isTestNotification = false,
  }) async {
    await initialize();
    final preferences = await _preferencesStore.load();

    // Master notification toggle
    if (!preferences.notificationsEnabled && !isTestNotification) {
      return;
    }

    final isReminder =
        payload?['type'] == 'chat_reminder' || payload?['type'] == 'reminder';
    final isReaction = payload?['type'] == 'chat_reaction';
    final isTicket = payload?['type'] == 'ticket';
    final isGroup =
        payload?['isGroup'] == true ||
        const {
          'group',
          'department',
          'broadcast',
        }.contains(payload?['conversationType']);

    final isChat =
        (payload == null ||
            payload.isEmpty ||
            payload['type'] == 'chat' ||
            payload['type'] == 'chat_reaction' ||
            payload['conversationId'] != null) &&
        !isReminder;

    if (isReaction &&
        !preferences.reactionNotifications &&
        !isTestNotification) {
      return;
    }

    if (isChat && !isReaction) {
      if (isGroup &&
          !preferences.groupNotificationsEnabled &&
          !isTestNotification) {
        return;
      }
      if (!isGroup &&
          !preferences.messageNotificationsEnabled &&
          !isTestNotification) {
        return;
      }
    }

    // Respect preview settings
    final showPreview =
        preferences.notificationDisplayMode !=
            NotificationDisplayMode.hideDetails &&
        (isGroup ? preferences.groupPreview : preferences.messagePreview);
    String effectiveTitle = title.trim();
    String effectiveBody = body.trim();
    if (!showPreview && !isTicket && !isReminder && !isTestNotification) {
      effectiveTitle = isGroup ? 'مجموعة iSmart' : 'رسالة جديدة';
      effectiveBody = isGroup
          ? 'لديك رسالة جديدة في المجموعة'
          : 'لديك رسالة جديدة';
    }
    if (effectiveTitle.isEmpty) effectiveTitle = appName;
    if (effectiveBody.isEmpty) effectiveBody = 'لديك رسالة جديدة';

    // Deduplicate simultaneous Socket.IO and FCM foreground deliveries
    if (_shouldSkipDuplicateMessage(
      payload,
      isTestNotification: isTestNotification,
    )) {
      return;
    }

    // Selected tone & vibration
    final toneId = isGroup
        ? preferences.groupToneId
        : preferences.notificationToneId;
    final tone = NotificationTone.fromId(toneId);
    final shouldVibrate = isGroup
        ? preferences.groupVibrate
        : preferences.messageVibrate;
    final isSoundOnly =
        preferences.notificationDisplayMode ==
            NotificationDisplayMode.soundOnly &&
        !isTestNotification;
    if (!Platform.isIOS || isSoundOnly) {
      await _playNotificationTone(toneId);
    }
    if (isSoundOnly) return;

    final conversationId = payload?['conversationId']?.toString().trim();
    final chatTag =
        isChat && conversationId != null && conversationId.isNotEmpty
        ? 'chat_$conversationId'
        : null;
    final shouldGroup =
        preferences.groupNotificationsByChat &&
        conversationId != null &&
        conversationId.isNotEmpty;
    final iosThreadId = (shouldGroup && conversationId.isNotEmpty)
        ? 'chat_$conversationId'
        : null;
    final iosSoundFile = _iosSoundFileForToneId(toneId);
    final iosDetails = DarwinNotificationDetails(
      presentAlert: !isSoundOnly,
      presentBanner: !isSoundOnly,
      presentList: !isSoundOnly,
      presentBadge: true,
      presentSound: !tone.isSilent && !isSoundOnly && iosSoundFile != null,
      sound: iosSoundFile,
      threadIdentifier: iosThreadId,
      categoryIdentifier: isChat ? 'chat_reply_category' : null,
      interruptionLevel: InterruptionLevel.active,
    );

    final notificationId = _nextId++;
    final encodedPayload = payload == null || payload.isEmpty
        ? null
        : jsonEncode({...payload, 'notificationId': notificationId});

    if (shouldGroup) {
      final groupKey = 'com.ismart.messenger.chat.$conversationId';

      // Record snippet for conversation summary (keep up to 7)
      final snippets = _conversationSnippets.putIfAbsent(
        conversationId,
        () => <String>[],
      );
      snippets.add(effectiveBody);
      if (snippets.length > 7) {
        snippets.removeAt(0);
      }

      // 1. Child notification (individual message with reply button)
      final childDetails = NotificationDetails(
        android: AndroidNotificationDetails(
          _androidLocalChannelId,
          'رسائل الشات داخل التطبيق',
          channelDescription: 'إشعارات الرسائل الداخلية',
          importance: Importance.high,
          priority: Priority.high,
          playSound: false,
          enableVibration: shouldVibrate,
          groupKey: groupKey,
          tag: chatTag,
          setAsGroupSummary: false,
          groupAlertBehavior: GroupAlertBehavior.children,
          actions: isChat
              ? const <AndroidNotificationAction>[
                  AndroidNotificationAction(
                    'reply_action',
                    'رد',
                    inputs: <AndroidNotificationActionInput>[
                      AndroidNotificationActionInput(label: 'اكتب ردك هنا...'),
                    ],
                    allowGeneratedReplies: true,
                    cancelNotification: false,
                  ),
                ]
              : null,
        ),
        iOS: iosDetails,
        windows: WindowsNotificationDetails(
          audio: WindowsNotificationAudio.silent(),
        ),
      );

      await _plugin.show(
        notificationId,
        effectiveTitle,
        effectiveBody,
        childDetails,
        payload: encodedPayload,
      );

      if (Platform.isIOS) {
        // iOS groups notifications natively via `threadIdentifier`; emitting
        // a second summary notification on iOS creates duplicate banners.
        return;
      }

      // 2. Summary notification for this conversation (Android inbox bundle)
      final summaryId =
          (conversationId.hashCode.abs() % 800000) + _summaryIdOffset;
      final summaryText = snippets.length > 1
          ? '${snippets.length} رسائل جديدة'
          : 'رسالة جديدة';

      final summaryDetails = NotificationDetails(
        android: AndroidNotificationDetails(
          _androidLocalChannelId,
          'رسائل الشات داخل التطبيق',
          channelDescription: 'إشعارات الرسائل الداخلية',
          importance: Importance.high,
          priority: Priority.high,
          playSound: false,
          enableVibration: false,
          groupKey: groupKey,
          tag: chatTag,
          setAsGroupSummary: true,
          groupAlertBehavior: GroupAlertBehavior.children,
          styleInformation: InboxStyleInformation(
            List<String>.from(snippets),
            contentTitle: effectiveTitle,
            summaryText: summaryText,
          ),
        ),
        iOS: iosDetails,
        windows: WindowsNotificationDetails(
          audio: WindowsNotificationAudio.silent(),
        ),
      );

      await _plugin.show(
        summaryId,
        effectiveTitle,
        effectiveBody,
        summaryDetails,
        payload: encodedPayload,
      );
    } else {
      // Standalone notification (no grouping)
      final details = NotificationDetails(
        android: AndroidNotificationDetails(
          _androidLocalChannelId,
          'رسائل الشات داخل التطبيق',
          channelDescription: 'إشعارات الرسائل الداخلية',
          importance: Importance.high,
          priority: Priority.high,
          playSound: false,
          enableVibration: shouldVibrate,
          tag: chatTag,
          actions: isChat
              ? const <AndroidNotificationAction>[
                  AndroidNotificationAction(
                    'reply_action',
                    'رد',
                    inputs: <AndroidNotificationActionInput>[
                      AndroidNotificationActionInput(label: 'اكتب ردك هنا...'),
                    ],
                    allowGeneratedReplies: true,
                    cancelNotification: false,
                  ),
                ]
              : null,
        ),
        iOS: iosDetails,
        windows: WindowsNotificationDetails(
          audio: WindowsNotificationAudio.silent(),
        ),
      );

      await _plugin.show(
        notificationId,
        effectiveTitle,
        effectiveBody,
        details,
        payload: encodedPayload,
      );
    }
  }

  /// Sends a simulated grouped notification so the user can verify in real-time
  Future<void> showTestNotification() async {
    const testConvId = 'test_conversation_group';
    await cancelConversationNotifications(testConvId);

    await showIncomingMessage(
      title: 'تجربة الإشعارات (iSmart)',
      body: 'مرحباً بك في iSmart Messenger! 👋',
      payload: const {
        'type': 'chat',
        'conversationId': testConvId,
        'messageId': 'test_msg_1',
      },
      isTestNotification: true,
    );

    await Future<void>.delayed(const Duration(milliseconds: 350));

    await showIncomingMessage(
      title: 'تجربة الإشعارات (iSmart)',
      body: 'هذا مثال على إشعار مجمع كالمحادثات في واتساب 🚀',
      payload: const {
        'type': 'chat',
        'conversationId': testConvId,
        'messageId': 'test_msg_2',
      },
      isTestNotification: true,
    );
  }

  Future<void> _playNotificationTone([String? toneId]) async {
    try {
      final tone = toneId != null
          ? NotificationTone.fromId(toneId)
          : await _loadSelectedTone();
      if (tone.isSilent || tone.assetPath == null) {
        return;
      }
      final prefs = await SharedPreferences.getInstance();
      final volume = prefs.getDouble('prefs_notification_volume') ?? 1.0;
      if (volume <= 0) return;
      await _audioPlayer.stop();
      await _audioPlayer.setVolume(volume);
      await _audioPlayer.setAsset(tone.assetPath!);
      unawaited(_audioPlayer.play().catchError((Object _) {}));
    } catch (_) {
      // Ignore audio playback failures and still show the notification.
    }
  }

  Future<void> previewNotificationTone(String? toneId) async {
    final tone = NotificationTone.fromId(toneId);
    if (tone.isSilent || tone.assetPath == null) {
      await _audioPlayer.stop();
      return;
    }
    try {
      await _audioPlayer.stop();
      final prefs = await SharedPreferences.getInstance();
      await _audioPlayer.setVolume(
        prefs.getDouble('prefs_notification_volume') ?? 1.0,
      );
      await _audioPlayer.setAsset(tone.assetPath!);
      await _audioPlayer.play();
    } catch (_) {}
  }

  Future<NotificationTone> _loadSelectedTone() async {
    final prefs = await SharedPreferences.getInstance();
    final toneId =
        prefs.getString(_notificationToneIdKey) ??
        prefs.getString(_legacyNotificationToneIdKey);
    if (toneId != null && prefs.containsKey(_legacyNotificationToneIdKey)) {
      await prefs.setString(_notificationToneIdKey, toneId);
      await prefs.remove(_legacyNotificationToneIdKey);
    }
    return NotificationTone.fromId(toneId);
  }

  Future<String> getCurrentGroupToneId() async =>
      (await _preferencesStore.load()).groupTone.id;

  Future<String> getCurrentNotificationToneId() async {
    final tone = await _loadSelectedTone();
    return tone.id;
  }

  static String androidFcmChannelIdForToneId(String? toneId) {
    return switch (NotificationTone.fromId(toneId).id) {
      'chime' => _androidChimeChannelId,
      'alert' => _androidAlertChannelId,
      'silent' => _androidSilentChannelId,
      _ => _androidDefaultChannelId,
    };
  }

  Future<void> _createAndroidNotificationChannels(
    AndroidFlutterLocalNotificationsPlugin? androidPlugin,
  ) async {
    if (androidPlugin == null) {
      return;
    }

    await androidPlugin.createNotificationChannel(
      const AndroidNotificationChannel(
        _androidLocalChannelId,
        'رسائل الشات داخل التطبيق',
        description: 'إشعارات الرسائل عند فتح التطبيق',
        importance: Importance.high,
        playSound: false,
      ),
    );
    await androidPlugin.createNotificationChannel(
      const AndroidNotificationChannel(
        _androidDefaultChannelId,
        'رسائل الشات',
        description: 'إشعارات الرسائل الداخلية بالنغمة الافتراضية',
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('default_tone'),
      ),
    );
    await androidPlugin.createNotificationChannel(
      const AndroidNotificationChannel(
        _androidChimeChannelId,
        'رسائل الشات - رنين',
        description: 'إشعارات الرسائل الداخلية بنغمة الرنين',
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('chime_tone'),
      ),
    );
    await androidPlugin.createNotificationChannel(
      const AndroidNotificationChannel(
        _androidAlertChannelId,
        'رسائل الشات - تنبيه',
        description: 'إشعارات الرسائل الداخلية بنغمة التنبيه',
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('alert_tone'),
      ),
    );
    await androidPlugin.createNotificationChannel(
      const AndroidNotificationChannel(
        _androidSilentChannelId,
        'رسائل الشات - صامت',
        description: 'إشعارات الرسائل الداخلية بدون صوت',
        importance: Importance.high,
        playSound: false,
      ),
    );
  }

  void _handleNotificationResponse(NotificationResponse response) {
    final payload = Map<String, dynamic>.from(_decodePayload(response.payload));
    if (response.actionId != null) {
      payload['actionId'] = response.actionId;
    }
    if (response.input != null && response.input!.trim().isNotEmpty) {
      payload['replyText'] = response.input!.trim();
    }
    if (response.id != null) {
      payload['notificationId'] = response.id;
    }
    if (payload.isNotEmpty) {
      if (_tapController.hasListener) {
        _tapController.add(payload);
      } else {
        _pendingLaunchPayload = payload;
      }
    }
  }

  Map<String, dynamic> _decodePayload(String? rawPayload) {
    final trimmed = rawPayload?.trim() ?? '';
    if (trimmed.isEmpty) {
      return const <String, dynamic>{};
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return const <String, dynamic>{};
  }

  Future<void> dispose() async {
    await _tapController.close();
    await _audioPlayer.dispose();
    _conversationSnippets.clear();
  }
}
