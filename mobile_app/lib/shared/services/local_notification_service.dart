import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/config/api_base_url_store.dart';
import '../../core/localization/app_strings.dart';
import '../../core/settings/user_preferences.dart';
import '../../features/auth/data/auth_repository.dart';
import '../../core/settings/user_preferences_store.dart';
import 'permission_request_coordinator.dart';

@pragma('vm:entry-point')
Future<void> onDidReceiveBackgroundNotificationResponse(
  NotificationResponse response,
) async {
  WidgetsFlutterBinding.ensureInitialized();

  final input = response.input?.trim();
  final actionId = response.actionId;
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

  HttpClient? client;
  try {
    final baseUrl = await ApiBaseUrlStore().load();
    final token = await AuthRepository.readStoredAccessToken(
      serverBaseUrl: baseUrl,
    );
    if (token == null) return;

    final uri = Uri.parse(
      '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/api/chat/messages',
    );
    client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    final request = await client.postUrl(uri);
    request.followRedirects = false;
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
    await res.drain<void>().timeout(const Duration(seconds: 5));
    debugPrint('[BgNotificationReply] Server HTTP ${res.statusCode}');
  } catch (_) {
    debugPrint('[BgNotificationReply] Unable to send notification reply');
  } finally {
    client?.close(force: true);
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

/// A notification sound picked from the phone's own sounds (Android).
class SystemSoundChoice {
  const SystemSoundChoice({required this.uri, required this.title});

  final String uri;
  final String title;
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
  // Plays on the notification stream (not media) and never takes audio focus
  // from music or calls.
  final AudioPlayer _audioPlayer = AudioPlayer(
    handleInterruptions: false,
    handleAudioSessionActivation: false,
    androidApplyAudioAttributes: false,
  );
  bool _audioAttributesApplied = false;
  static const _soundsChannel = MethodChannel('ismart/notification_sounds');
  static const _systemSoundUriKey = 'prefs_system_sound_uri_';
  static const _systemSoundTitleKey = 'prefs_system_sound_title_';
  static const _systemChannelPrefix = 'chat_sys_';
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
    await _refreshAppLanguage();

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
              AppStrings.current('رد'),
              buttonTitle: AppStrings.current('إرسال'),
              placeholder: AppStrings.current('اكتب ردك هنا...'),
              options: {DarwinNotificationActionOption.foreground},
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
    await _ensureSystemSoundChannels(androidPlugin);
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

  Future<void> _refreshAppLanguage() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getString(
        'app_language_code',
      );
      if (saved == 'ar' || saved == 'en') {
        AppStrings.currentLanguageCode = saved!;
      }
    } catch (_) {}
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
      return await _chatNotificationsChannel.invokeMethod<bool>(
            'isAuthorized',
          ) ??
          false;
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
    if (messageId.isEmpty ||
        !const {'chat', 'chat_reaction'}.contains(payload['type'])) {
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
      effectiveTitle = isGroup
          ? AppStrings.current('مجموعة iSmart')
          : AppStrings.current('رسالة جديدة');
      effectiveBody = isGroup
          ? AppStrings.current('لديك رسالة جديدة في المجموعة')
          : AppStrings.current('لديك رسالة جديدة');
    }
    if (effectiveTitle.isEmpty) effectiveTitle = appName;
    if (effectiveBody.isEmpty) {
      effectiveBody = AppStrings.current('لديك رسالة جديدة');
    }
    if (isReminder || isReaction || isTicket || isTestNotification) {
      effectiveTitle = AppStrings.current(effectiveTitle);
      effectiveBody = AppStrings.current(effectiveBody);
    }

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
    // Notifications play through the system (notification channel on Android,
    // UNNotificationSound on iOS) so they follow the phone's notification
    // volume and silent mode. The player is only used for sound-only mode.
    if (isSoundOnly) {
      await _playNotificationTone(toneId, group: isGroup);
      return;
    }
    final androidChannelId = Platform.isAndroid
        ? await androidChannelIdFor(group: isGroup)
        : _androidLocalChannelId;

    final conversationId = payload?['conversationId']?.toString().trim();
    final chatTag =
        isChat && conversationId != null && conversationId.isNotEmpty
        ? 'chat_$conversationId'
        : null;
    final shouldGroup =
        preferences.groupNotificationsByChat &&
        conversationId != null &&
        conversationId.isNotEmpty;
    final notificationId = _nextId++;
    final encodedPayload = payload == null || payload.isEmpty
        ? null
        : jsonEncode({...payload, 'notificationId': notificationId});

    if (Platform.isIOS) {
      await _showIOSNotification(
        id: notificationId,
        title: effectiveTitle,
        body: effectiveBody,
        metadata: {
          if (encodedPayload != null) 'payload': encodedPayload,
          if (conversationId != null) 'conversationId': conversationId,
          if (payload?['type'] is String) 'type': payload!['type'],
          if (shouldGroup) 'threadId': 'chat_$conversationId',
          if (isChat) 'category': 'chat_reply_category',
          if (!tone.isSilent)
            'sound': tone.isSystem ? 'default' : _iosSoundFileForToneId(toneId),
        },
      );
      return;
    }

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
          androidChannelId,
          AppStrings.current('رسائل الشات'),
          channelDescription: AppStrings.current('إشعارات الرسائل الداخلية'),
          importance: Importance.high,
          priority: Priority.high,
          enableVibration: shouldVibrate,
          groupKey: groupKey,
          tag: chatTag,
          setAsGroupSummary: false,
          groupAlertBehavior: GroupAlertBehavior.children,
          actions: isChat
              ? <AndroidNotificationAction>[
                  AndroidNotificationAction(
                    'reply_action',
                    AppStrings.current('رد'),
                    inputs: <AndroidNotificationActionInput>[
                      AndroidNotificationActionInput(
                        label: AppStrings.current('اكتب ردك هنا...'),
                      ),
                    ],
                    allowGeneratedReplies: true,
                    cancelNotification: false,
                  ),
                ]
              : null,
        ),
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

      // 2. Summary notification for this conversation (Android inbox bundle)
      final summaryId =
          (conversationId.hashCode.abs() % 800000) + _summaryIdOffset;
      final summaryText = snippets.length > 1
          ? AppStrings.current('${snippets.length} رسائل جديدة')
          : AppStrings.current('رسالة جديدة');

      final summaryDetails = NotificationDetails(
        android: AndroidNotificationDetails(
          androidChannelId,
          AppStrings.current('رسائل الشات'),
          channelDescription: AppStrings.current('إشعارات الرسائل الداخلية'),
          importance: Importance.high,
          priority: Priority.high,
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
          androidChannelId,
          AppStrings.current('رسائل الشات'),
          channelDescription: AppStrings.current('إشعارات الرسائل الداخلية'),
          importance: Importance.high,
          priority: Priority.high,
          enableVibration: shouldVibrate,
          tag: chatTag,
          actions: isChat
              ? <AndroidNotificationAction>[
                  AndroidNotificationAction(
                    'reply_action',
                    AppStrings.current('رد'),
                    inputs: <AndroidNotificationActionInput>[
                      AndroidNotificationActionInput(
                        label: AppStrings.current('اكتب ردك هنا...'),
                      ),
                    ],
                    allowGeneratedReplies: true,
                    cancelNotification: false,
                  ),
                ]
              : null,
        ),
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

  /// On iOS, confirm delivery through Notification Center.
  Future<bool> showTestNotification() async {
    final title = AppStrings.current('إشعار تجريبي من iSmart');
    final body = AppStrings.current('يستطيع هذا الجهاز عرض إشعارات التطبيق.');
    if (!Platform.isIOS) {
      await showIncomingMessage(
        title: title,
        body: body,
        payload: const {'type': 'test_notification'},
        isTestNotification: true,
      );
      return true;
    }

    final id = DateTime.now().microsecondsSinceEpoch;
    await _showIOSNotification(
      id: id,
      title: title,
      body: body,
      metadata: const {'sound': 'default'},
    );
    for (var attempt = 0; attempt < 6; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (await _chatNotificationsChannel.invokeMethod<bool>(
            'isLocalDelivered',
            id,
          ) ==
          true) {
        return true;
      }
    }
    return false;
  }

  Future<void> _showIOSNotification({
    required int id,
    required String title,
    required String body,
    required Map<String, dynamic> metadata,
  }) => _chatNotificationsChannel.invokeMethod<void>('showLocal', {
    'id': id,
    'title': title,
    'body': body,
    ...metadata,
  });

  Future<void> _prepareTonePlayer() async {
    if (_audioAttributesApplied || !Platform.isAndroid) return;
    _audioAttributesApplied = true;
    await _audioPlayer.setAndroidAudioAttributes(
      const AndroidAudioAttributes(
        contentType: AndroidAudioContentType.sonification,
        usage: AndroidAudioUsage.notification,
      ),
    );
  }

  Future<void> _playNotificationTone(
    String? toneId, {
    bool group = false,
  }) async {
    try {
      final tone = toneId != null
          ? NotificationTone.fromId(toneId)
          : await _loadSelectedTone();
      if (tone.isSilent) {
        return;
      }
      if (tone.isSystem) {
        final sound = await getSystemSound(group: group);
        if (Platform.isAndroid && sound != null) {
          await _soundsChannel.invokeMethod<void>('play', {'uri': sound.uri});
        }
        return;
      }
      if (tone.assetPath == null) return;
      await _prepareTonePlayer();
      await _audioPlayer.stop();
      await _audioPlayer.setAsset(tone.assetPath!);
      unawaited(_audioPlayer.play().catchError((Object _) {}));
    } catch (_) {
      // Ignore audio playback failures and still show the notification.
    }
  }

  Future<void> previewNotificationTone(
    String? toneId, {
    bool group = false,
  }) async {
    final tone = NotificationTone.fromId(toneId);
    if (tone.isSilent) {
      await _audioPlayer.stop();
      return;
    }
    await _playNotificationTone(tone.id, group: group);
  }

  // ── Phone (system) notification sounds ──────────────────────────────────

  Future<SystemSoundChoice?> getSystemSound({required bool group}) async {
    final prefs = await SharedPreferences.getInstance();
    final kind = group ? 'group' : 'message';
    final uri = prefs.getString('$_systemSoundUriKey$kind');
    if (uri == null || uri.isEmpty) return null;
    return SystemSoundChoice(
      uri: uri,
      title: prefs.getString('$_systemSoundTitleKey$kind') ??
          AppStrings.current('نغمة الهاتف'),
    );
  }

  /// Opens Android's sound picker. Returns null when the user cancels or the
  /// platform has no picker (iOS only exposes its default sound to apps).
  Future<SystemSoundChoice?> pickSystemSound({required bool group}) async {
    if (!Platform.isAndroid) return null;
    final current = await getSystemSound(group: group);
    final picked = await _soundsChannel.invokeMapMethod<String, dynamic>(
      'pick',
      {'current': current?.uri},
    );
    final uri = picked?['uri']?.toString() ?? '';
    if (uri.isEmpty) return null;
    final choice = SystemSoundChoice(
      uri: uri,
      title: picked?['title']?.toString() ?? AppStrings.current('نغمة الهاتف'),
    );
    final prefs = await SharedPreferences.getInstance();
    final kind = group ? 'group' : 'message';
    await prefs.setString('$_systemSoundUriKey$kind', choice.uri);
    await prefs.setString('$_systemSoundTitleKey$kind', choice.title);
    await _ensureSystemSoundChannels(
      _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >(),
    );
    return choice;
  }

  static String systemChannelIdForUri(String uri) =>
      '$_systemChannelPrefix${md5.convert(utf8.encode(uri)).toString().substring(0, 16)}';

  /// The Android channel that carries the selected tone; the server sends
  /// pushes on this channel so background notifications sound the same.
  Future<String> androidChannelIdFor({required bool group}) async {
    final preferences = await _preferencesStore.load();
    final toneId = group
        ? preferences.groupToneId
        : preferences.notificationToneId;
    if (toneId == NotificationTone.systemTone.id) {
      final sound = await getSystemSound(group: group);
      if (sound != null) return systemChannelIdForUri(sound.uri);
      return _androidDefaultChannelId;
    }
    return androidFcmChannelIdForToneId(toneId);
  }

  Future<void> _ensureSystemSoundChannels(
    AndroidFlutterLocalNotificationsPlugin? androidPlugin,
  ) async {
    if (androidPlugin == null) return;
    try {
      final inUse = <String>{};
      for (final group in const [false, true]) {
        final sound = await getSystemSound(group: group);
        if (sound == null) continue;
        final id = systemChannelIdForUri(sound.uri);
        if (!inUse.add(id)) continue;
        await androidPlugin.createNotificationChannel(
          AndroidNotificationChannel(
            id,
            AppStrings.current('رسائل الشات - ${sound.title}'),
            description: AppStrings.current('إشعارات الرسائل بنغمة من الهاتف'),
            importance: Importance.high,
            playSound: true,
            sound: UriAndroidNotificationSound(sound.uri),
          ),
        );
      }
      // Channel sounds cannot change after creation, so each picked tone gets
      // its own channel; remove the ones no longer selected.
      final channels = await androidPlugin.getNotificationChannels() ?? [];
      for (final channel in channels) {
        if (channel.id.startsWith(_systemChannelPrefix) &&
            !inUse.contains(channel.id)) {
          await androidPlugin.deleteNotificationChannel(channel.id);
        }
      }
    } catch (error) {
      debugPrint('[LocalNotificationService] System sound channel: $error');
    }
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
      AndroidNotificationChannel(
        _androidLocalChannelId,
        AppStrings.current('رسائل الشات داخل التطبيق'),
        description: AppStrings.current('إشعارات الرسائل عند فتح التطبيق'),
        importance: Importance.high,
        playSound: false,
      ),
    );
    await androidPlugin.createNotificationChannel(
      AndroidNotificationChannel(
        _androidDefaultChannelId,
        AppStrings.current('رسائل الشات'),
        description: AppStrings.current('إشعارات الرسائل الداخلية بالنغمة الافتراضية'),
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('default_tone'),
      ),
    );
    await androidPlugin.createNotificationChannel(
      AndroidNotificationChannel(
        _androidChimeChannelId,
        AppStrings.current('رسائل الشات - رنين'),
        description: AppStrings.current('إشعارات الرسائل الداخلية بنغمة الرنين'),
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('chime_tone'),
      ),
    );
    await androidPlugin.createNotificationChannel(
      AndroidNotificationChannel(
        _androidAlertChannelId,
        AppStrings.current('رسائل الشات - تنبيه'),
        description: AppStrings.current('إشعارات الرسائل الداخلية بنغمة التنبيه'),
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('alert_tone'),
      ),
    );
    await androidPlugin.createNotificationChannel(
      AndroidNotificationChannel(
        _androidSilentChannelId,
        AppStrings.current('رسائل الشات - صامت'),
        description: AppStrings.current('إشعارات الرسائل الداخلية بدون صوت'),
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
