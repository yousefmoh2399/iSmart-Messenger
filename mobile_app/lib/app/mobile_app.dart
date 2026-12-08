import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:mobile_app/core/localization/app_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../core/config/app_config.dart';
import '../core/localization/app_strings.dart';
import '../core/settings/app_language_controller.dart';
import '../core/theme/app_theme.dart';
import '../core/utils/formatters.dart';
import '../features/auth/presentation/auth_controller.dart';
import '../features/auth/presentation/login_screen.dart';
import '../features/chat/presentation/chat_home_screen.dart';
import '../features/chat/presentation/conversation_screen.dart';
import '../features/chat/models/chat_models.dart';
import '../features/chat/presentation/widgets/share_target_picker_sheet.dart';
import '../features/chat/presentation/widgets/message_reminder_sheet.dart';
import '../features/tickets/presentation/tickets_screen.dart';
import '../features/chat/data/chat_attachment_storage.dart';
import '../shared/models/update_models.dart';
import '../shared/providers/providers.dart';
import '../shared/widgets/required_update_screen.dart';
import '../shared/services/mobile_update_agent.dart';
import '../shared/services/android_share_receiver.dart';
import '../shared/widgets/loading_view.dart';
import '../shared/widgets/update_dialog.dart';

class WorkplaceMobileApp extends ConsumerWidget {
  const WorkplaceMobileApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bootstrap = ref.watch(appBootstrapProvider);
    final notice = ref.watch(requiredClientUpdateProvider);
    final currentServer = ref.watch(apiClientProvider).dio.options.baseUrl;
    final requiredUpdate = notice?.server == currentServer ? notice?.update : null;
    final languageCode =
        ref.watch(appLanguageControllerProvider).valueOrNull ?? 'ar';
    AppStrings.currentLanguageCode = languageCode;
    final themeMode =
        ref.watch(themeModeControllerProvider).valueOrNull ?? ThemeMode.light;
    final chatPreferences = ref.watch(currentChatPreferencesProvider);

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'iSmart Messenger',
      locale: Locale(languageCode),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      theme: AppTheme.lightTheme(chatPreferences),
      darkTheme: AppTheme.darkTheme(chatPreferences),
      themeMode: themeMode,
      themeAnimationDuration: Duration.zero,
      scrollBehavior: const MaterialScrollBehavior().copyWith(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      ),
      builder: (context, child) => Actions(
        actions: <Type, Action<Intent>>{
          EditableTextTapOutsideIntent:
              CallbackAction<EditableTextTapOutsideIntent>(
                onInvoke: (intent) => intent.focusNode.unfocus(),
              ),
        },
        child: requiredUpdate != null
            ? RequiredUpdateScreen(update: requiredUpdate)
            : child ?? const SizedBox.shrink(),
      ),
      home: bootstrap.when(
        skipLoadingOnReload: true,
        skipLoadingOnRefresh: true,
        loading: () => const LoadingView(message: 'جارٍ تجهيز التطبيق...'),
        error: (error, stackTrace) =>
            LoadingView(message: error.toString(), isError: true),
        data: (status) {
          if (status == BootstrapStatus.failed) {
            return const LoadingView(
              message: 'فشل تهيئة التطبيق.',
              isError: true,
            );
          }
          return const _AuthGate();
        },
      ),
    );
  }
}

class _AuthGate extends ConsumerStatefulWidget {
  const _AuthGate();

  @override
  ConsumerState<_AuthGate> createState() => _AuthGateState();
}

enum _IncomingFileSaveTarget { quickSaveDefault, chooseLocation, cancel }

class _AuthGateState extends ConsumerState<_AuthGate>
    with WidgetsBindingObserver {
  String? _lastPresenceUserId;
  ProviderSubscription<AuthState>? _authSubscription;
  late final MobileUpdateAgent _updateAgent;
  bool _isUpdateDialogOpen = false;
  StreamSubscription? _socketEventsSubscription;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  StreamSubscription<Map<String, dynamic>>? _notificationTapSubscription;
  StreamSubscription<Map<String, dynamic>>? _pushOpenedSubscription;
  bool _isAutoSyncingPending = false;
  bool _isHandlingNotificationNavigation = false;
  Map<String, dynamic>? _pendingNotificationPayload;
  static const _iosNotifications = MethodChannel('ismart/chat_notifications');
  bool _drainingIOSReplies = false;
  String? _lastServerBannerMessage;
  bool _serverRefreshInFlight = false;
  bool _hasConfirmedServerDisconnect = false;
  int _serverFailureStreak = 0;
  bool _serverRestoreRefreshInFlight = false;
  StreamSubscription<AndroidSharedContent>? _androidShareSubscription;
  AndroidSharedContent? _pendingAndroidShare;
  bool _shareSheetOpen = false;
  bool _checkingShareInbox = false;
  String? _directShareTargetsSignature;

  // Event-driven connection flag.
  // True while the app is still establishing/re-establishing its connection to
  // the server. Suppresses false-positive "server unavailable" banners during
  // cold start and background-to-foreground transitions.
  // Cleared as soon as the socket confirms connection or a health-check succeeds.
  // A 30-second fallback timer surfaces genuine outages if neither event fires.
  bool _isEstablishingConnection = true;
  Timer? _connectionEstablishTimer;
  static const _connectionEstablishTimeoutDuration = Duration(seconds: 30);

  void _setChatVisibility(bool isVisible) {
    final current = ref.read(chatAppVisibilityProvider);
    if (current == isVisible) {
      return;
    }
    Future.microtask(() {
      if (mounted) {
        ref.read(chatAppVisibilityProvider.notifier).state = isVisible;
      }
    });
  }

  void _handleAuthStatusChange(AuthState auth) {
    if (!mounted) {
      return;
    }
    if (auth.status == AuthStatus.unauthenticated) {
      if (Platform.isIOS) unawaited(_setIOSBadge(0));
      debugPrint('[_AuthGateState] User logged out');
      _lastPresenceUserId = null;
      _lastServerBannerMessage = null;
      _setChatVisibility(false);
      ref.read(chatSocketServiceProvider).setPresenceOffline();
      ref.read(chatSocketServiceProvider).disconnect();
      if (!Platform.isIOS) {
        unawaited(_updateAgent.clearUpdateState());
        _updateAgent.stop();
      }
      _isEstablishingConnection = true;
      _connectionEstablishTimer?.cancel();
      return;
    }

    if (auth.status == AuthStatus.authenticated) {
      final user = auth.user!;
      if (Platform.isIOS) unawaited(_drainIOSReplies());
      if (_lastPresenceUserId == user.id) {
        ref
            .read(pushNotificationServiceProvider)
            .registerForAuthenticatedUser();
        unawaited(_tryHandleNotificationNavigation());
        return;
      }

      debugPrint('[_AuthGateState] User changed: ${user.username}');
      _lastPresenceUserId = user.id;
      // Reset server-disconnect state for the new session so stale banners
      // from the previous user's logout don't surface.
      _hasConfirmedServerDisconnect = false;
      _lastServerBannerMessage = null;
      _markConnectionEstablishing();
      final isVisible =
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      _setChatVisibility(isVisible);

      final socket = ref.read(chatSocketServiceProvider);
      if (isVisible) {
        socket.setPresenceOnline();
      } else {
        socket.setPresenceIdle();
      }

      ref.read(pushNotificationServiceProvider).registerForAuthenticatedUser();

      if (!Platform.isIOS) {
        debugPrint(
          '[_AuthGateState] Preparing update agent for ${user.username}',
        );
        unawaited(_updateAgent.start(user));
      }
      ref.invalidate(remoteDocumentsControllerProvider);
      ref.invalidate(adminDocumentsControllerProvider);
      unawaited(_syncAdminServerDefaults());
      // Use quiet=true on login so a transient connectivity hiccup doesn't
      // immediately show the server-unavailable banner to the newly logged-in user.
      unawaited(_refreshServerConnectionState(quiet: true));
      unawaited(_syncPendingUploadsInBackground());
      unawaited(_tryHandleNotificationNavigation());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_drainIncomingShares());
      });
    }
  }

  Future<void> _syncAdminServerDefaults() async {
    try {
      final defaults = await ref
          .read(appSettingsServiceProvider)
          .fetchDefaults();
      final mobileUrl = defaults.mobileBaseUrl?.trim();
      if (mobileUrl == null || mobileUrl.isEmpty) {
        return;
      }
      await ref
          .read(apiBaseUrlControllerProvider.notifier)
          .applyAdminDefault(mobileUrl);
      await ref.read(serverConnectionControllerProvider.notifier).refresh();
    } catch (_) {}
  }

  /// Marks the app as actively connecting/re-connecting.
  /// Suppresses error banners until the connection is established.
  /// A fallback timer fires after 30 s to surface genuine outages.
  void _markConnectionEstablishing() {
    if (!mounted) return;
    _isEstablishingConnection = true;
    _connectionEstablishTimer?.cancel();
    _connectionEstablishTimer = Timer(_connectionEstablishTimeoutDuration, () {
      if (!mounted) return;
      _isEstablishingConnection = false;
      unawaited(_refreshServerConnectionState());
    });
  }

  /// Marks the app as successfully connected.
  /// Cancels the fallback timer and allows error banners to surface.
  void _markConnectionEstablished() {
    if (!mounted) return;
    _isEstablishingConnection = false;
    _connectionEstablishTimer?.cancel();
  }

  Future<void> _refreshServerConnectionState({
    bool quiet = false,
    bool refreshAfterRestore = true,
  }) async {
    if (_serverRefreshInFlight) {
      return;
    }
    final user = ref.read(currentUserProvider);
    if (user == null) {
      return;
    }
    _serverRefreshInFlight = true;
    late final ServerConnectionState result;
    try {
      result = await ref
          .read(serverConnectionControllerProvider.notifier)
          .refresh(preserveConnectedStateOnFailure: quiet);
    } finally {
      _serverRefreshInFlight = false;
    }
    if (!mounted) {
      return;
    }
    if (!result.isConnected) {
      if (quiet ||
          _isEstablishingConnection ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      _serverFailureStreak++;
      if (_serverFailureStreak >= 2) {
        _hasConfirmedServerDisconnect = true;
      }
      return;
    }
    // Connection confirmed — clear establishing flag immediately.
    _markConnectionEstablished();
    _serverFailureStreak = 0;
    if (_hasConfirmedServerDisconnect || _lastServerBannerMessage != null) {
      _hasConfirmedServerDisconnect = false;
      _lastServerBannerMessage = null;
      if (refreshAfterRestore) {
        unawaited(_refreshDataAfterServerRestored());
      }
    }
    _hasConfirmedServerDisconnect = false;
    _lastServerBannerMessage = null;
  }

  Future<void> _ensureSocketConnected() async {
    final socket = ref.read(chatSocketServiceProvider);
    if (socket.isConnected) return;
    try {
      final token = await ref.read(authTokenProvider.future);
      if (token == null || token.isEmpty) return;
      final baseUrl =
          ref.read(apiBaseUrlControllerProvider).valueOrNull ??
          AppConfig.defaultApiBaseUrl;
      await socket.connect(
        baseUrl: baseUrl,
        token: token,
        clientType: 'mobile',
      );
    } catch (_) {}
  }

  Future<void> _refreshDataAfterServerRestored() async {
    if (_serverRestoreRefreshInFlight) {
      return;
    }
    _serverRestoreRefreshInFlight = true;
    try {
      // Connect socket in background without delaying HTTP data refresh
      unawaited(_ensureSocketConnected());
      if (!mounted) {
        return;
      }
      try {
        ref
            .read(chatOverviewControllerProvider.notifier)
            .refresh(showLoader: false);
      } catch (_) {}
      final activeConversationId = ref.read(activeConversationIdProvider);
      if (activeConversationId != null && activeConversationId.isNotEmpty) {
        try {
          ref
              .read(
                conversationMessagesControllerProvider(
                  activeConversationId,
                ).notifier,
              )
              .refresh();
        } catch (_) {}
      }
      ref.read(pushNotificationServiceProvider).registerForAuthenticatedUser();
      unawaited(_syncPendingUploadsInBackground());
    } finally {
      _serverRestoreRefreshInFlight = false;
    }
  }

  void _showConnectionSnackBar(String message, {required bool isError}) {
    // Suppress intrusive disconnect SnackBars during normal mobile usage (WhatsApp style)
    return;
  }

  String _buildServerUnavailableMessage(String details) {
    final trimmed = details.trim();
    if (trimmed.isEmpty) {
      return 'الخادم غير متاح الآن. تحقق من اتصال الإنترنت أو من حالة السيرفر ثم أعد المحاولة.';
    }
    return 'تعذر الوصول إلى الخادم. $trimmed';
  }

  Future<void> _retryServerConnection() async {
    try {
      await ref.read(serverConnectionControllerProvider.notifier).refresh();
      ref.read(serverRecoveryRevisionProvider.notifier).state++;
      ref.invalidate(chatSocketConnectionProvider);
      try {
        await ref.read(authControllerProvider.notifier).refreshCurrentUser();
      } catch (_) {}
    } catch (_) {}
  }

  Future<void> _changeServerBaseUrl() async {
    final currentBaseUrl =
        ref.read(apiBaseUrlControllerProvider).valueOrNull ??
        AppConfig.defaultApiBaseUrl;
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) =>
          _ChangeServerBaseUrlDialog(initialUrl: currentBaseUrl),
    );
    if (!mounted || result == null) {
      return;
    }

    if (result == '__reset__') {
      await ref.read(apiBaseUrlControllerProvider.notifier).reset();
    } else if (result.trim().isNotEmpty) {
      await ref.read(apiBaseUrlControllerProvider.notifier).save(result.trim());
    } else {
      return;
    }

    ref.invalidate(authControllerProvider);
    ref.invalidate(remoteDocumentsControllerProvider);
    ref.invalidate(adminDocumentsControllerProvider);
    ref.invalidate(ticketsControllerProvider);
    ref.invalidate(mobilePrinterControllerProvider);
    await _retryServerConnection();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    // Start in connecting state — suppresses false-positive banners on cold start.
    // Will be cleared when the socket connects or a health check succeeds.
    _markConnectionEstablishing();

    // Initialize update agent
    _updateAgent = MobileUpdateAgent(ref.read(updateCheckServiceProvider));
    _initializeUpdateAgent();

    _authSubscription = ref.listenManual<AuthState>(
      authControllerProvider,
      (_, next) => _handleAuthStatusChange(next),
      fireImmediately: true,
    );
    _listenToNotificationNavigation();
    if (Platform.isIOS) {
      _iosNotifications.setMethodCallHandler((call) async {
        if (call.method == 'repliesReady') await _drainIOSReplies();
      });
      unawaited(_drainIOSReplies());
    }
    _listenToSocketFileRequests();
    _listenToConnectivityChanges();
    _listenToIncomingShares();
    ref.listenManual(chatOverviewControllerProvider, (previous, next) {
      final unread = next.valueOrNull?.totalUnread;
      if (Platform.isIOS && unread != null && unread != previous?.valueOrNull?.totalUnread) {
        unawaited(_setIOSBadge(unread));
      }
      if (previous?.valueOrNull == null && next.valueOrNull != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(_drainIncomingShares());
        });
      }
    }, fireImmediately: true);
  }

  Future<void> _listenToIncomingShares() async {
    _androidShareSubscription = AndroidShareReceiver.events.listen(
      _presentIncomingShare,
    );
    if (Platform.isIOS) {
      await _drainIncomingShares();
    } else {
      final initial = await AndroidShareReceiver.initialize();
      if (initial != null && mounted) _presentIncomingShare(initial);
    }
  }

  Future<void> _drainIncomingShares() async {
    if (!mounted || _shareSheetOpen || _checkingShareInbox) return;
    if (ref.read(authControllerProvider).status != AuthStatus.authenticated ||
        ref.read(chatOverviewControllerProvider).valueOrNull == null) {
      return;
    }
    _checkingShareInbox = true;
    AndroidSharedContent? content;
    try {
      content =
          _pendingAndroidShare ??
          (Platform.isIOS ? await AndroidShareReceiver.takeNext() : null);
    } finally {
      _checkingShareInbox = false;
    }
    if (content != null && mounted) await _presentIncomingShare(content);
  }

  Future<void> _presentIncomingShare(AndroidSharedContent content) async {
    if (!mounted) return;
    _pendingAndroidShare = content;
    final auth = ref.read(authControllerProvider);
    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    if (_shareSheetOpen ||
        auth.status != AuthStatus.authenticated ||
        overview == null) {
      return;
    }
    _shareSheetOpen = true;
    _pendingAndroidShare = null;
    try {
      final directConversation = content.conversationId == null
          ? null
          : overview.conversations
                .where((entry) => entry.id == content.conversationId)
                .firstOrNull;
      if (directConversation != null) {
        await _sendSharedContentToConversation(content, directConversation);
        if (mounted) {
          await Navigator.of(context).push<void>(
            ConversationScreen.route(context, conversation: directConversation),
          );
        }
        return;
      }

      final currentUserId = ref.read(currentUserProvider)?.id ?? '';

      final resolved = await ShareTargetPickerSheet.show(
        context,
        content: content,
        currentUserId: currentUserId,
      );

      if (resolved != null && resolved.isNotEmpty && mounted) {
        if (resolved.length == 1) {
          await Navigator.of(context).push<void>(
            ConversationScreen.route(context, conversation: resolved.first),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Row(
                children: [
                  const Icon(
                    Icons.check_circle_rounded,
                    color: Color(0xFF25D366),
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AppText(
                      'تمت مشاركة المحتوى مع ${resolved.length} محادثات بنجاح',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          );
        }
      }
    } finally {
      _shareSheetOpen = false;
      if (mounted) unawaited(_drainIncomingShares());
    }
  }

  Future<void> _sendSharedContentToConversation(
    AndroidSharedContent content,
    ChatConversation conversation,
  ) async {
    final controller = ref.read(
      conversationMessagesControllerProvider(conversation.id).notifier,
    );
    final mediaGroupId = content.paths.length > 1
        ? 'album_${DateTime.now().microsecondsSinceEpoch}'
        : null;
    final caption = content.text.trim();
    if (content.paths.isEmpty) {
      if (caption.isNotEmpty) {
        await controller.sendMessage(content: caption);
      }
      return;
    }
    for (var i = 0; i < content.paths.length; i++) {
      final path = content.paths[i];
      await controller.sendFile(
        path,
        content: (i == 0 && caption.isNotEmpty) ? caption : null,
        metadata: mediaGroupId == null
            ? null
            : {
                'mediaGroupId': mediaGroupId,
                'mediaGroupSize': content.paths.length,
              },
      );
    }
  }

  void _publishDirectShareTargets(List<ChatConversation> conversations) {
    final targets = conversations
        .where((c) => c.isActive)
        .take(8)
        .map(
          (c) => {
            'id': c.id,
            'label': c.name.trim().isEmpty ? 'محادثة' : c.name.trim(),
          },
        )
        .toList();
    final signature = targets.map((e) => '${e['id']}:${e['label']}').join('|');
    if (signature == _directShareTargetsSignature) return;
    _directShareTargetsSignature = signature;
    AndroidShareReceiver.updateDirectShareTargets(targets).catchError((_) {});
  }

  Future<void> _setIOSBadge(int count) async {
    try {
      await _iosNotifications.invokeMethod<void>('setBadge', count);
    } on PlatformException catch (error) {
      debugPrint('[Notifications] Could not update the iOS badge: ${error.code}');
    } on MissingPluginException {
      // The channel is available only in the native iOS runner.
    }
  }

  Future<void> _drainIOSReplies() async {
    if (!mounted || _drainingIOSReplies) return;
    final user = ref.read(currentUserProvider);
    if (user == null) return;
    _drainingIOSReplies = true;
    try {
      while (mounted && ref.read(currentUserProvider)?.id == user.id) {
        final replies = await _iosNotifications.invokeListMethod<Map>('takeReplies');
        if (replies == null || replies.isEmpty) break;
        for (final reply in replies) {
          if (!mounted || ref.read(currentUserProvider)?.id != user.id) return;
          final recipient = reply['recipientUserId']?.toString();
          if (recipient != null && recipient != user.id) continue;
          await _handleDirectNotificationReply(
            reply['conversationId']?.toString() ?? '',
            reply['replyText']?.toString() ?? '',
            reply['notificationId'],
            messageId: reply['messageId']?.toString(),
          );
        }
      }
    } on PlatformException catch (error) {
      debugPrint('[Notifications] Could not read iOS replies: ${error.code}');
    } on MissingPluginException {
      // The channel is available only in the native iOS runner.
    } finally {
      _drainingIOSReplies = false;
    }
  }

  void _listenToNotificationNavigation() {
    _notificationTapSubscription?.cancel();
    _pushOpenedSubscription?.cancel();

    final localNotifications = ref.read(localNotificationServiceProvider);
    final pushNotifications = ref.read(pushNotificationServiceProvider);

    // Initialize local notifications early to catch cold-start launch details
    unawaited(
      localNotifications.initialize().then((_) {
        if (!mounted) return;
        final pendingLocalPayload = localNotifications
            .takePendingLaunchPayload();
        if (pendingLocalPayload != null) {
          _queueNotificationNavigation(pendingLocalPayload);
        }
      }),
    );

    _notificationTapSubscription = localNotifications.tapEvents.listen(
      _queueNotificationNavigation,
    );
    _pushOpenedSubscription = pushNotifications.openedNotifications.listen(
      _queueNotificationNavigation,
    );

    final pendingOpenedPayload = pushNotifications.takePendingOpenedPayload();
    if (pendingOpenedPayload != null) {
      _queueNotificationNavigation(pendingOpenedPayload);
    }
  }

  void _queueNotificationNavigation(Map<String, dynamic> payload) {
    if (payload.isEmpty) {
      return;
    }
    _pendingNotificationPayload = payload;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_tryHandleNotificationNavigation());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _tryHandleNotificationNavigation() async {
    if (!mounted || _isHandlingNotificationNavigation) {
      return;
    }
    final user = ref.read(currentUserProvider);
    final payload = _pendingNotificationPayload;
    if (user == null || payload == null || payload.isEmpty) {
      return;
    }

    final type = payload['type']?.toString().trim() ?? '';
    final conversationId = payload['conversationId']?.toString().trim() ?? '';
    final ticketId = payload['ticketId']?.toString().trim() ?? '';
    final messageId = payload['messageId']?.toString().trim();
    final isChatNotification =
        type == 'chat' ||
        type == 'chat_reaction' ||
        type == 'chat_reminder' ||
        (type.isEmpty && conversationId.isNotEmpty);

    if (!isChatNotification && type != 'ticket') {
      _pendingNotificationPayload = null;
      return;
    }

    // Direct inline reply from notification
    final replyText = payload['replyText']?.toString().trim();
    if (replyText != null &&
        replyText.isNotEmpty &&
        conversationId.isNotEmpty) {
      _pendingNotificationPayload = null;
      unawaited(
        _handleDirectNotificationReply(
          conversationId,
          replyText,
          payload['notificationId'],
          messageId: messageId,
        ),
      );
      return;
    }

    _pendingNotificationPayload = null;
    _isHandlingNotificationNavigation = true;
    try {
      if (type == 'ticket' && ticketId.isNotEmpty && conversationId.isEmpty) {
        if (!mounted) {
          return;
        }
        unawaited(
          Navigator.of(context, rootNavigator: true).push<void>(
            MaterialPageRoute(
              builder: (_) => TicketDetailsScreen(ticketId: ticketId),
            ),
          ),
        );
        return;
      }

      if (conversationId.isEmpty) {
        return;
      }

      final currentActiveId = ref.read(activeConversationIdProvider);
      if (currentActiveId == conversationId) {
        if (messageId != null && messageId.isNotEmpty) {
          ref
                  .read(
                    conversationNotificationTargetProvider(
                      conversationId,
                    ).notifier,
                  )
                  .state =
              messageId;
        }
        return;
      }

      // 1. Instant open: check if conversation is already in memory overview
      ChatConversation? conversation;
      final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
      if (overview != null) {
        for (final item in overview.conversations) {
          if (item.id == conversationId) {
            conversation = item;
            break;
          }
        }
      }

      // 2. If not found in memory overview, fetch via repository
      conversation ??= await ref
          .read(chatRepositoryProvider)
          .fetchConversation(conversationId);

      if (!mounted) {
        return;
      }

      ref.read(activeConversationIdProvider.notifier).state = conversation.id;
      ref
          .read(localNotificationServiceProvider)
          .cancelConversationNotifications(conversation.id);
      unawaited(
        Navigator.of(context, rootNavigator: true).push<void>(
          ConversationScreen.route(
            context,
            conversation: conversation,
            initialMessageId: messageId == null || messageId.isEmpty
                ? null
                : messageId,
          ),
        ),
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: AppText('تعذر فتح المحادثة: ${error.toString()}')),
      );
    } finally {
      _isHandlingNotificationNavigation = false;
      if (mounted && _pendingNotificationPayload != null) {
        unawaited(_tryHandleNotificationNavigation());
      }
    }
  }

  Future<void> _handleDirectNotificationReply(
    String conversationId,
    String replyText,
    dynamic notificationId, {
    String? messageId,
  }) async {
    final content = replyText.trim();
    if (!mounted || conversationId.isEmpty || content.isEmpty) return;

    final userId = ref.read(currentUserProvider)?.id;
    if (userId == null) return;
    final server = ref.read(apiBaseUrlControllerProvider).valueOrNull;
    final clientMessageId = const Uuid().v4();

    bool isCurrentAccount() =>
        mounted &&
        ref.read(currentUserProvider)?.id == userId &&
        ref.read(apiBaseUrlControllerProvider).valueOrNull == server;

    Future<void> send() async {
      if (!isCurrentAccount()) return;
      try {
        await ref.read(chatRepositoryProvider).sendTextMessage(
          conversationId: conversationId,
          content: content,
          replyToMessageId: messageId,
          clientMessageId: clientMessageId,
        );
      } catch (_) {
        if (!mounted || !isCurrentAccount()) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const AppText('تعذّر إرسال الرد.'),
            duration: const Duration(seconds: 12),
            behavior: SnackBarBehavior.floating,
            action: SnackBarAction(
              label: context.tr('إعادة المحاولة'),
              onPressed: () => unawaited(send()),
            ),
          ),
        );
        return;
      }
      if (!mounted || !isCurrentAccount()) return;
      final notifications = ref.read(localNotificationServiceProvider);
      final id = int.tryParse(notificationId?.toString() ?? '');
      if (id != null) unawaited(notifications.cancel(id));
      unawaited(notifications.cancelConversationNotifications(conversationId));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: AppText('تم إرسال الرد'),
          duration: Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }

    await send();
  }

  void _listenToSocketFileRequests() {
    _socketEventsSubscription?.cancel();
    _socketEventsSubscription = ref.read(chatSocketServiceProvider).events.listen((
      event,
    ) {
      if (event.type == 'force_logout') {
        unawaited(() async {
          try {
            final targetUid = event.payload['targetDeviceUid']
                ?.toString()
                .trim();
            final excludeUid = event.payload['excludeDeviceUid']
                ?.toString()
                .trim();
            if ((targetUid != null && targetUid.isNotEmpty) ||
                (excludeUid != null && excludeUid.isNotEmpty)) {
              final myUid = await ref
                  .read(authRepositoryProvider)
                  .getDeviceUid();
              if (excludeUid != null &&
                  excludeUid.isNotEmpty &&
                  myUid == excludeUid) {
                return;
              }
              if (targetUid != null &&
                  targetUid.isNotEmpty &&
                  myUid != targetUid) {
                return;
              }
            }
            await ref.read(authControllerProvider.notifier).logout();
          } catch (_) {}
        }());
        return;
      }
      if (event.type == 'session_expired') {
        unawaited(ref.read(authControllerProvider.notifier).logout());
        return;
      }
      if (event.type == 'file_receive_requested') {
        unawaited(_handleIncomingFileRequest(event.payload));
        return;
      }
      if (event.type == 'attachment_rehydrate_requested') {
        unawaited(
          ref
              .read(chatRepositoryProvider)
              .respondToAttachmentRehydrate(event.payload),
        );
        return;
      }
      if (event.type == 'socket_connected') {
        // Socket connected — server reachable, clear establishing flag immediately.
        _markConnectionEstablished();
        unawaited(
          _refreshServerConnectionState(quiet: true, refreshAfterRestore: true),
        );
        unawaited(_drainChatOutbox());
        return;
      }
      if (event.type == 'announcements_updated') {
        unawaited(
          _refreshServerConnectionState(quiet: true, refreshAfterRestore: true),
        );
        return;
      }
      if (event.type == 'updates_updated') {
        unawaited(_updateAgent.checkNow(forceEmitExistingTask: true));
        return;
      }
      if (event.type == 'socket_error' || event.type == 'socket_disconnected') {
        // Ignore while still establishing or when app is in background/screen locked.
        if (_isEstablishingConnection ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          return;
        }
        unawaited(_refreshServerConnectionState(quiet: true));
      }
    });
  }

  Future<void> _syncPendingUploadsInBackground() async {
    if (_isAutoSyncingPending) {
      return;
    }
    _isAutoSyncingPending = true;
    ref.read(syncBannerStateProvider.notifier).state = const SyncBannerState(
      isOffline: false,
      isSyncing: true,
      message: 'عاد الاتصال: جاري مزامنة الملفات المعلقة...',
    );
    try {
      final uploaded = await ref
          .read(pendingUploadsControllerProvider.notifier)
          .syncAllPendingUploads(maxItems: 12);
      if (uploaded > 0) {
        ref.read(syncBannerStateProvider.notifier).state = SyncBannerState(
          isOffline: false,
          isSyncing: false,
          message: 'تمت مزامنة $uploaded ملف/ملفات بنجاح.',
        );
      }
    } catch (_) {
      // Silent background sync.
    } finally {
      _isAutoSyncingPending = false;
      if (ref.read(syncBannerStateProvider).isSyncing) {
        ref.read(syncBannerStateProvider.notifier).state =
            SyncBannerState.hidden();
      }
    }
  }

  void _listenToConnectivityChanges() {
    _connectivitySubscription?.cancel();
    _connectivitySubscription = Connectivity().onConnectivityChanged.listen((
      results,
    ) {
      final hasConnection = results.any(
        (entry) => entry != ConnectivityResult.none,
      );
      if (hasConnection) {
        unawaited(_refreshServerConnectionState(quiet: true));
        unawaited(_syncPendingUploadsInBackground());
        unawaited(_drainChatOutbox());
        try {
          ref
              .read(chatOverviewControllerProvider.notifier)
              .refresh(showLoader: false);
        } catch (_) {}
      }
    });
  }

  Future<void> _drainChatOutbox() async {
    try {
      final outbox = ref.read(chatOutboxServiceProvider);
      final repo = ref.read(chatRepositoryProvider);
      await outbox.drainQueue(
        repository: repo,
        onConfirmed: (item, confirmed) {
          if (!mounted) return;
          try {
            ref
                .read(chatOverviewControllerProvider.notifier)
                .applyConfirmedOutboxMessage(
                  item.conversationId,
                  item.tempMessageId,
                  confirmed,
                );
          } catch (_) {}
          try {
            final activeId = ref.read(activeConversationIdProvider);
            if (activeId == item.conversationId) {
              ref
                  .read(
                    conversationMessagesControllerProvider(
                      item.conversationId,
                    ).notifier,
                  )
                  .applyConfirmedOutboxMessage(item.tempMessageId, confirmed);
            }
          } catch (_) {}
        },
        onFailed: (item, error) {
          if (!mounted) return;
          try {
            ref
                .read(chatOverviewControllerProvider.notifier)
                .applyFailedOutboxMessage(
                  item.conversationId,
                  item.tempMessageId,
                  error.toString(),
                );
          } catch (_) {}
          try {
            final activeId = ref.read(activeConversationIdProvider);
            if (activeId == item.conversationId) {
              ref
                  .read(
                    conversationMessagesControllerProvider(
                      item.conversationId,
                    ).notifier,
                  )
                  .applyFailedOutboxMessage(
                    item.tempMessageId,
                    error.toString(),
                  );
            }
          } catch (_) {}
        },
      );
    } catch (_) {}
  }

  Future<void> _handleIncomingFileRequest(Map<String, dynamic> payload) async {
    final jobId = payload['jobId']?.toString();
    if (jobId == null || jobId.isEmpty) {
      return;
    }
    String resultMessage = 'تعذر حفظ الملف الوارد على الموبايل.';
    String? savedPath;
    var success = false;
    try {
      final fileName = payload['fileName']?.toString().trim().isNotEmpty == true
          ? payload['fileName'].toString().trim()
          : 'file';
      final declaredFileSize =
          int.tryParse(payload['fileSize']?.toString() ?? '') ?? 0;
      final transferId = payload['transferId']?.toString().trim() ?? '';
      final inlineBase64 = payload['inlineFileBase64']?.toString().trim() ?? '';
      final rawDownloadUrl = payload['downloadUrl']?.toString().trim() ?? '';
      final effectiveDownloadUrl = rawDownloadUrl.isNotEmpty
          ? rawDownloadUrl
          : (transferId.isNotEmpty
                ? '/api/chat/transfers/$transferId/download'
                : '');

      final fallbackDirectory = await _resolveIncomingFallbackDirectory();
      final saveTarget = await _showIncomingFileSaveDialog(
        fileName: fileName,
        fileSizeBytes: declaredFileSize,
        defaultDirectoryPath: fallbackDirectory.path,
      );
      if (saveTarget == null || saveTarget == _IncomingFileSaveTarget.cancel) {
        await _emitIncomingFileProgress(
          jobId,
          stage: 'rejected',
          progress: 1,
          message: 'تم رفض استقبال الملف على الموبايل.',
        );
        throw Exception('تم إلغاء حفظ الملف.');
      }

      await _emitIncomingFileProgress(
        jobId,
        stage: 'accepted',
        progress: 0.06,
        message: 'تم قبول استقبال الملف على الموبايل.',
      );

      final useSystemSaveDialog =
          (Platform.isAndroid || Platform.isIOS) &&
          saveTarget == _IncomingFileSaveTarget.chooseLocation;
      String targetDirectory;
      if (saveTarget == _IncomingFileSaveTarget.chooseLocation &&
          !useSystemSaveDialog) {
        final selectedDirectory = await FilePicker.platform.getDirectoryPath(
          dialogTitle: 'اختر مكان حفظ الملف الوارد',
        );
        if (selectedDirectory == null || selectedDirectory.trim().isEmpty) {
          throw Exception('لم يتم اختيار مكان للحفظ.');
        }
        targetDirectory = selectedDirectory.trim();
      } else {
        targetDirectory = fallbackDirectory.path;
      }
      final targetPath = useSystemSaveDialog
          ? null
          : _resolveUniquePath(targetDirectory, fileName);
      if (inlineBase64.isNotEmpty) {
        await _emitIncomingFileProgress(
          jobId,
          stage: 'receiving',
          progress: 0.42,
          message: 'جاري تجهيز الملف الوارد على الموبايل...',
        );
        final bytes = base64Decode(inlineBase64);
        await _emitIncomingFileProgress(
          jobId,
          stage: 'saving',
          progress: 0.86,
          message: 'جاري حفظ الملف على الموبايل...',
        );
        if (useSystemSaveDialog) {
          savedPath = await _saveBytesViaSystemPicker(
            bytes: Uint8List.fromList(bytes),
            fileName: fileName,
          );
        } else {
          await File(targetPath!).writeAsBytes(bytes, flush: true);
          savedPath = targetPath;
        }
      } else if (effectiveDownloadUrl.isNotEmpty) {
        final apiClient = ref.read(authenticatedApiClientProvider);
        final resolvedDownloadUrl = _resolveTransferDownloadUrl(
          apiClient.dio.options.baseUrl,
          effectiveDownloadUrl,
        );
        if (useSystemSaveDialog) {
          final response = await apiClient.dio.get<List<int>>(
            resolvedDownloadUrl,
            options: Options(responseType: ResponseType.bytes),
            onReceiveProgress: (received, total) {
              final ratio = total <= 0
                  ? 0.0
                  : (received / total).clamp(0, 1).toDouble();
              final overallProgress = 0.12 + (ratio * 0.72);
              unawaited(
                _emitIncomingFileProgress(
                  jobId,
                  stage: 'downloading',
                  progress: overallProgress,
                  message: total > 0
                      ? 'جاري تنزيل الملف على الموبايل ${(ratio * 100).toStringAsFixed(0)}%'
                      : 'جاري تنزيل الملف على الموبايل...',
                ),
              );
            },
          );
          await _emitIncomingFileProgress(
            jobId,
            stage: 'saving',
            progress: 0.92,
            message: 'تم تنزيل الملف، اختر مكان الحفظ...',
          );
          savedPath = await _saveBytesViaSystemPicker(
            bytes: Uint8List.fromList(response.data ?? const <int>[]),
            fileName: fileName,
          );
        } else {
          var lastProgressReport = 0.0;
          var lastProgressAt = DateTime.fromMillisecondsSinceEpoch(0);
          await apiClient.dio.download(
            resolvedDownloadUrl,
            targetPath!,
            onReceiveProgress: (received, total) {
              final ratio = total <= 0
                  ? 0.0
                  : (received / total).clamp(0, 1).toDouble();
              final overallProgress = 0.12 + (ratio * 0.72);
              final now = DateTime.now();
              final shouldReport =
                  ratio >= 1 ||
                  (overallProgress - lastProgressReport).abs() >= 0.03 ||
                  now.difference(lastProgressAt) >=
                      const Duration(milliseconds: 650);
              if (!shouldReport) {
                return;
              }
              lastProgressReport = overallProgress;
              lastProgressAt = now;
              unawaited(
                _emitIncomingFileProgress(
                  jobId,
                  stage: 'downloading',
                  progress: overallProgress,
                  message: total > 0
                      ? 'جاري تنزيل الملف على الموبايل ${(ratio * 100).toStringAsFixed(0)}%'
                      : 'جاري تنزيل الملف على الموبايل...',
                ),
              );
            },
          );
          await _emitIncomingFileProgress(
            jobId,
            stage: 'saving',
            progress: 0.92,
            message: 'تم تنزيل الملف، جارٍ إنهاء الحفظ...',
          );
          savedPath = targetPath;
        }
      } else {
        throw Exception('مصدر الملف غير صالح.');
      }
      success = true;
      resultMessage = 'تم حفظ الملف الوارد على الموبايل.';

      await _emitIncomingFileProgress(
        jobId,
        stage: 'completed',
        progress: 1,
        message: 'اكتمل حفظ الملف على الموبايل.',
        savedPath: savedPath,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: AppText(
              useSystemSaveDialog
                  ? 'تم حفظ الملف في المكان الذي اخترته.'
                  : 'تم حفظ الملف في: ${p.dirname(savedPath)}',
            ),
          ),
        );
      }
    } catch (error) {
      final cancelled = error.toString().contains('تم إلغاء حفظ الملف');
      resultMessage = cancelled
          ? 'تم إلغاء حفظ الملف على الموبايل.'
          : (error.toString().trim().isEmpty
                ? 'فشل حفظ الملف الوارد على الموبايل.'
                : error.toString());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: AppText(
              cancelled ? resultMessage : 'فشل استقبال الملف: $resultMessage',
            ),
          ),
        );
      }
    } finally {
      ref.read(chatSocketServiceProvider).emitEvent('file_receive_result', {
        'jobId': jobId,
        'success': success,
        'message': resultMessage,
        'savedPath': savedPath,
      });
    }
  }

  Future<void> _emitIncomingFileProgress(
    String jobId, {
    required String stage,
    required double progress,
    required String message,
    String? savedPath,
  }) async {
    ref.read(chatSocketServiceProvider).emitEvent('file_receive_progress', {
      'jobId': jobId,
      'stage': stage,
      'progress': progress.clamp(0, 1),
      'message': message,
      if (savedPath != null && savedPath.trim().isNotEmpty)
        'savedPath': savedPath,
    });
  }

  String _resolveTransferDownloadUrl(String baseUrl, String url) {
    final parsed = Uri.tryParse(url);
    if (parsed == null) {
      return url;
    }
    if (parsed.hasScheme && parsed.hasAuthority) {
      return parsed.toString();
    }
    return Uri.parse(baseUrl).resolveUri(parsed).toString();
  }

  Future<String> _saveBytesViaSystemPicker({
    required Uint8List bytes,
    required String fileName,
  }) async {
    final savedPath = await FilePicker.platform.saveFile(
      dialogTitle: 'اختر مكان حفظ الملف',
      fileName: fileName,
      bytes: bytes,
    );
    if (savedPath == null || savedPath.trim().isEmpty) {
      throw Exception('تم إلغاء حفظ الملف.');
    }
    return savedPath.trim();
  }

  Future<Directory> _resolveIncomingFallbackDirectory() async {
    final documents = await getApplicationDocumentsDirectory();
    final directory = Directory(
      p.join(documents.path, 'iSmart Messenger', 'Storage', 'Incoming'),
    );
    await directory.create(recursive: true);
    return directory;
  }

  String _resolveUniquePath(String directoryPath, String rawFileName) {
    // The name comes from the sending device: never let it escape the folder.
    final fileName = pathSafeAttachmentName(rawFileName);
    final baseName = p.basenameWithoutExtension(fileName);
    final extension = p.extension(fileName);
    var candidate = p.join(directoryPath, fileName);
    var counter = 1;
    while (File(candidate).existsSync()) {
      candidate = p.join(directoryPath, '${baseName}_$counter$extension');
      counter++;
    }
    return candidate;
  }

  Future<_IncomingFileSaveTarget?> _showIncomingFileSaveDialog({
    required String fileName,
    required int fileSizeBytes,
    required String defaultDirectoryPath,
  }) {
    return showDialog<_IncomingFileSaveTarget>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const AppText('استلام ملف جديد'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppText('اسم الملف: $fileName'),
            const SizedBox(height: 6),
            AppText('الحجم: ${formatFileSize(fileSizeBytes)}'),
            const SizedBox(height: 10),
            AppText(
              'المجلد الافتراضي:\n$defaultDirectoryPath',
              style: Theme.of(dialogContext).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            AppText(
              'مهم: لو اخترت "اختيار المكان" فسيبدأ الاستلام أولًا، وبعد اكتمال التنزيل سيظهر لك حفظ النظام لاختيار المكان النهائي.',
              style: Theme.of(dialogContext).textTheme.bodySmall?.copyWith(
                color: Theme.of(dialogContext).colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(_IncomingFileSaveTarget.cancel),
            child: const AppText('إلغاء'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(
              dialogContext,
            ).pop(_IncomingFileSaveTarget.chooseLocation),
            child: const AppText('اختيار المكان'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(
              dialogContext,
            ).pop(_IncomingFileSaveTarget.quickSaveDefault),
            child: const AppText('حفظ سريع'),
          ),
        ],
      ),
    );
  }

  Future<void> _initializeUpdateAgent() async {
    if (Platform.isIOS) return;
    await _updateAgent.initialize();

    // Listen for update events
    if (!mounted) return;
    _updateAgent.events.listen((event) {
      if (!mounted) return;

      if (event.type == 'update_forced' && event.release != null) {
        _showUpdateDialog(
          release: event.release!,
          task: event.task,
          deviceUid: event.deviceUid,
          isMandatory: true,
        );
      } else if (event.type == 'update_available' && event.release != null) {
        _showUpdateDialog(
          release: event.release!,
          task: event.task,
          deviceUid: event.deviceUid,
          isMandatory: false,
        );
      }
    });
  }

  void _showUpdateDialog({
    required MobileUpdateRelease release,
    MobileUpdateTask? task,
    String? deviceUid,
    required bool isMandatory,
  }) {
    if (Platform.isIOS) {
      return;
    }
    if (_isUpdateDialogOpen) {
      return;
    }
    _isUpdateDialogOpen = true;
    UpdateDialog.show(
      context,
      release: release,
      task: task,
      deviceUid: deviceUid,
      isMandatory: isMandatory,
      onUpdate: () {
        debugPrint('User agreed to update');
      },
      onLater: isMandatory
          ? null
          : () {
              debugPrint('User deferred update');
            },
    ).whenComplete(() {
      _isUpdateDialogOpen = false;
    });
  }

  @override
  void dispose() {
    if (Platform.isIOS) _iosNotifications.setMethodCallHandler(null);
    _authSubscription?.close();
    _socketEventsSubscription?.cancel();
    _connectivitySubscription?.cancel();
    _notificationTapSubscription?.cancel();
    _pushOpenedSubscription?.cancel();
    _androidShareSubscription?.cancel();
    _connectionEstablishTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _updateAgent.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final user = ref.read(authControllerProvider).valueOrNull;
    final isVisible = state == AppLifecycleState.resumed;
    _setChatVisibility(isVisible);
    if (isVisible) {
      unawaited(_drainIncomingShares());
      if (Platform.isIOS) unawaited(_drainIOSReplies());
    }
    if (user == null) {
      return;
    }

    final socket = ref.read(chatSocketServiceProvider);
    switch (state) {
      case AppLifecycleState.resumed:
        // Re-establishing after background — suppress banners until socket
        // reconnects or health check succeeds (event-driven, no fixed timer).
        _markConnectionEstablishing();
        socket.setPresenceOnline();
        if (Platform.isIOS) {
          unawaited(
            ref
                .read(pushNotificationServiceProvider)
                .registerForAuthenticatedUser(),
          );
        }
        unawaited(_refreshSessionAndSocketAfterResume());
        unawaited(_syncPendingUploadsInBackground());
        break;
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        socket.setPresenceIdle();
        break;
      case AppLifecycleState.detached:
        socket.setPresenceOffline();
        socket.disconnect();
        break;
    }
  }

  Future<void> _refreshSessionAndSocketAfterResume() async {
    // 1. Instantly trigger fresh message retrieval over HTTP without blocking on WebSocket or token
    try {
      ref
          .read(chatOverviewControllerProvider.notifier)
          .refresh(showLoader: false);
    } catch (_) {}
    final activeId = ref.read(activeConversationIdProvider);
    if (activeId != null && activeId.isNotEmpty) {
      try {
        ref
            .read(conversationMessagesControllerProvider(activeId).notifier)
            .refresh();
      } catch (_) {}
    }

    // 2. Refresh token, reconnect socket, and drain outbox concurrently in the background
    unawaited(() async {
      try {
        await ref.read(authRepositoryProvider).getValidToken();
      } catch (_) {}
      if (!mounted) {
        return;
      }
      try {
        await _ensureSocketConnected();
      } catch (_) {}
      unawaited(_drainChatOutbox());
    }());
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authControllerProvider);
    final syncBanner = ref.watch(syncBannerStateProvider);
    final serverState = ref.watch(serverConnectionControllerProvider);
    switch (authState.status) {
      case AuthStatus.initializing:
        if (_lastPresenceUserId != null) {
          ref.watch(chatRealtimeControllerProvider);
          ref.watch(chatMessageRemindersProvider);
          return Stack(
            children: [
              const ChatHomeScreen(),
              const GlobalAnnouncementOverlay(),
              _MobileReminderAlertBanner(
                onOpenMessage: (convId, msgId) {
                  _queueNotificationNavigation({
                    'type': 'chat',
                    'conversationId': convId,
                    'messageId': msgId,
                  });
                },
              ),
            ],
          );
        }
        return const LoadingView(message: 'جارٍ التحقق من الجلسة...');
      case AuthStatus.unauthenticated:
        return const LoginScreen();
      case AuthStatus.authenticated:
        final user = authState.user!;
        _publishDirectShareTargets(
          ref.read(chatOverviewControllerProvider).valueOrNull?.conversations ??
              const [],
        );
        ref.watch(chatRealtimeControllerProvider);
        ref.watch(chatMessageRemindersProvider);
        return Stack(
          children: [
            const ChatHomeScreen(),
            const GlobalAnnouncementOverlay(),
            _MobileReminderAlertBanner(
              onOpenMessage: (convId, msgId) {
                _queueNotificationNavigation({
                  'type': 'chat',
                  'conversationId': convId,
                  'messageId': msgId,
                });
              },
            ),
          ],
        );
    }
  }
}

class _ConnectionAlertBanner extends StatelessWidget {
  const _ConnectionAlertBanner({
    required this.message,
    required this.color,
    required this.icon,
  });

  final String message;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 8,
      borderRadius: BorderRadius.circular(16),
      color: color,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Icon(icon, color: Colors.white),
            const SizedBox(width: 10),
            Expanded(
              child: AppText(
                message,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ServerRecoveryBar extends StatelessWidget {
  const _ServerRecoveryBar({
    required this.message,
    required this.onRetry,
    required this.onChangeServer,
  });

  final String message;
  final VoidCallback onRetry;
  final VoidCallback onChangeServer;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 12,
      right: 12,
      bottom: 12,
      child: SafeArea(
        top: false,
        child: Material(
          elevation: 14,
          color: const Color(0xFF7F1D1D),
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.cloud_off_rounded, color: Colors.white),
                    const SizedBox(width: 10),
                    Expanded(
                      child: AppText(
                        message,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: onChangeServer,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white54),
                        ),
                        icon: const Icon(Icons.settings_ethernet, size: 18),
                        label: const AppText('تغيير الرابط'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: onRetry,
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: const Color(0xFF7F1D1D),
                        ),
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const AppText('إعادة الاتصال'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ServerUnavailableDialog extends StatelessWidget {
  const _ServerUnavailableDialog({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black.withValues(alpha: 0.35),
        child: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: Card(
                  elevation: 18,
                  child: Padding(
                    padding: const EdgeInsets.all(22),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.cloud_off_rounded,
                          color: Color(0xFFB42318),
                          size: 42,
                        ),
                        const SizedBox(height: 16),
                        AppText(
                          'الخادم غير متاح حاليا',
                          style: Theme.of(context).textTheme.titleLarge,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 10),
                        AppText(message, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        const SizedBox(
                          width: 26,
                          height: 26,
                          child: CircularProgressIndicator(strokeWidth: 3),
                        ),
                        const SizedBox(height: 10),
                        AppText(
                          'سيتم تحديث الصفحات عند استعادة الاتصال.',
                          style: Theme.of(context).textTheme.bodySmall,
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class GlobalAnnouncementOverlay extends ConsumerStatefulWidget {
  const GlobalAnnouncementOverlay({super.key});

  @override
  ConsumerState<GlobalAnnouncementOverlay> createState() =>
      _GlobalAnnouncementOverlayState();
}

class _GlobalAnnouncementOverlayState
    extends ConsumerState<GlobalAnnouncementOverlay> {
  bool _isCollapsed = false;
  int _currentIndex = 0;
  String? _lastAnnouncementIdsString;
  double? _dragX;
  double? _dragY;

  Color _toneColor(BuildContext context, String tone) {
    final scheme = Theme.of(context).colorScheme;
    return switch (tone) {
      'success' => const Color(0xFF10B981),
      'warning' => const Color(0xFFF59E0B),
      'critical' => scheme.error,
      _ => scheme.primary,
    };
  }

  Widget _buildPaginationButton(
    BuildContext context, {
    required IconData icon,
    required VoidCallback? onPressed,
    required Color color,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Opacity(
      opacity: onPressed == null ? 0.4 : 1.0,
      child: Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : color.withValues(alpha: 0.1),
          shape: BoxShape.circle,
        ),
        child: IconButton(
          iconSize: 14,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(),
          icon: Icon(icon, color: color),
          onPressed: onPressed,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(announcementsControllerProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return state.when(
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
      data: (announcements) {
        final active = announcements.where((a) => a.isActive).toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        if (active.isEmpty) {
          return const SizedBox.shrink();
        }

        final activeIds = active.map((a) => a.id).join(',');
        if (_lastAnnouncementIdsString != activeIds) {
          _lastAnnouncementIdsString = activeIds;
          _isCollapsed = false;
          _currentIndex = 0;
        }

        _currentIndex = _currentIndex.clamp(0, active.length - 1);
        final announcement = active[_currentIndex];
        final color = _toneColor(context, announcement.tone);

        if (_isCollapsed) {
          final screenWidth = MediaQuery.of(context).size.width;
          final screenHeight = MediaQuery.of(context).size.height;
          final defaultX = screenWidth - 16 - 40;
          final defaultY = screenHeight - 100 - 40;

          return Positioned(
            left: _dragX ?? defaultX,
            top: _dragY ?? defaultY,
            child: GestureDetector(
              onPanUpdate: (details) {
                setState(() {
                  _dragX = ((_dragX ?? defaultX) + details.delta.dx).clamp(
                    0.0,
                    screenWidth - 48,
                  );
                  _dragY = ((_dragY ?? defaultY) + details.delta.dy).clamp(
                    0.0,
                    screenHeight - 80,
                  );
                });
              },
              child: FloatingActionButton.small(
                heroTag: 'announcement_badge_mobile',
                backgroundColor: isDark
                    ? const Color(0xFF1E293B)
                    : Colors.white,
                foregroundColor: color,
                elevation: 4,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: color.withValues(alpha: 0.4),
                    width: 1.5,
                  ),
                ),
                onPressed: () {
                  setState(() {
                    _isCollapsed = false;
                  });
                },
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(
                      announcement.isPinned
                          ? Icons.push_pin_rounded
                          : Icons.campaign_rounded,
                      size: 20,
                    ),
                    Positioned(
                      top: -6,
                      right: -6,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: const BoxDecoration(
                          color: Color(0xFFD32F2F),
                          shape: BoxShape.circle,
                        ),
                        constraints: const BoxConstraints(
                          minWidth: 16,
                          minHeight: 16,
                        ),
                        child: Center(
                          child: AppText(
                            '${active.length}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 9,
                              fontWeight: FontWeight.bold,
                              height: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        return Positioned(
          top: 95,
          left: 16,
          right: 16,
          child: Material(
            elevation: 6,
            borderRadius: BorderRadius.circular(16),
            color: isDark ? const Color(0xFF0F172A) : Colors.white,
            shadowColor: Colors.black.withValues(alpha: 0.16),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: color.withValues(alpha: 0.3),
                  width: 1.5,
                ),
                color: color.withValues(alpha: 0.08),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    announcement.isPinned
                        ? Icons.push_pin_outlined
                        : Icons.campaign_outlined,
                    color: color,
                    size: 22,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppText(
                          announcement.title,
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(
                                fontWeight: FontWeight.bold,
                                color: isDark ? Colors.white : Colors.black87,
                              ),
                        ),
                        const SizedBox(height: 3),
                        AppText(
                          announcement.message,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: isDark ? Colors.white70 : Colors.black54,
                                height: 1.35,
                              ),
                        ),
                        if (active.length > 1) ...[
                          const SizedBox(height: 10),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.start,
                            children: [
                              _buildPaginationButton(
                                context,
                                icon: Icons.chevron_right_rounded,
                                onPressed: _currentIndex < active.length - 1
                                    ? () => setState(() => _currentIndex++)
                                    : null,
                                color: color,
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8.0,
                                ),
                                child: AppText(
                                  '${_currentIndex + 1} من ${active.length}',
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(
                                        color: isDark
                                            ? Colors.white70
                                            : Colors.black87,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 11,
                                      ),
                                ),
                              ),
                              _buildPaginationButton(
                                context,
                                icon: Icons.chevron_left_rounded,
                                onPressed: _currentIndex > 0
                                    ? () => setState(() => _currentIndex--)
                                    : null,
                                color: color,
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    iconSize: 18,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    icon: Icon(
                      Icons.close_rounded,
                      color: isDark ? Colors.white60 : Colors.black45,
                    ),
                    onPressed: () {
                      setState(() {
                        _isCollapsed = true;
                      });
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ChangeServerBaseUrlDialog extends StatefulWidget {
  const _ChangeServerBaseUrlDialog({required this.initialUrl});

  final String initialUrl;

  @override
  State<_ChangeServerBaseUrlDialog> createState() =>
      _ChangeServerBaseUrlDialogState();
}

class _ChangeServerBaseUrlDialogState
    extends State<_ChangeServerBaseUrlDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialUrl);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const AppText('تغيير رابط الخادم'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(
          labelText: 'API Base URL',
          hintText: 'http://192.168.1.10:5000',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop('__reset__'),
          child: const AppText('الافتراضي'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const AppText('إلغاء'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: const AppText('حفظ ومحاولة الاتصال'),
        ),
      ],
    );
  }
}

class _MobileReminderAlertBanner extends StatelessWidget {
  const _MobileReminderAlertBanner({required this.onOpenMessage});

  final void Function(String conversationId, String messageId) onOpenMessage;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ValueListenableBuilder<ChatMessageReminder?>(
      valueListenable: ChatMessageRemindersController.dueReminderAlertNotifier,
      builder: (context, reminder, _) {
        if (reminder == null) return const SizedBox.shrink();
        final noteText = reminder.note?.trim() ?? '';
        final hasNote = noteText.isNotEmpty;
        final preview = reminder.contentPreview.trim();
        return Positioned(
          top: MediaQuery.of(context).padding.top + 8,
          left: 12,
          right: 12,
          child: Material(
            elevation: 10,
            borderRadius: BorderRadius.circular(16),
            color: isDark ? const Color(0xFF2E2000) : const Color(0xFFFFFBEB),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: const Color(0xFFF59E0B).withValues(alpha: 0.6),
                  width: 1.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF59E0B).withValues(alpha: 0.2),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.alarm_on_rounded,
                          color: Color(0xFFD97706),
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AppText(
                              '⏰ تذكير: ${reminder.senderName} (${reminder.conversationTitle})',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: isDark
                                    ? const Color(0xFFFDE68A)
                                    : const Color(0xFF92400E),
                              ),
                            ),
                            const SizedBox(height: 2),
                            AppText(
                              hasNote ? '$noteText — "$preview"' : preview,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? Colors.white70
                                    : const Color(0xFF78350F),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () {
                          ChatMessageRemindersController
                                  .dueReminderAlertNotifier
                                  .value =
                              null;
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () {
                          ChatMessageRemindersController
                                  .dueReminderAlertNotifier
                                  .value =
                              null;
                        },
                        child: const AppText('إغلاق'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFFF59E0B),
                          foregroundColor: Colors.black,
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () {
                          final convId = reminder.conversationId;
                          final msgId = reminder.messageId;
                          ChatMessageRemindersController
                                  .dueReminderAlertNotifier
                                  .value =
                              null;
                          onOpenMessage(convId, msgId);
                        },
                        icon: const Icon(Icons.open_in_new_rounded, size: 16),
                        label: const AppText(
                          'الانتقال للرسالة',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
