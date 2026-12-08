import 'dart:async';

import 'package:desktop_app/shared/widgets/desktop_workspace_sidebar.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/api_base_url_store.dart';
import '../../core/config/app_config.dart';
import '../../core/network/api_client.dart';
import '../../core/network/client_version.dart';
import '../../core/network/media_url_resolver.dart';
import '../../core/settings/user_preferences.dart';
import '../../core/settings/user_preferences_store.dart';
import '../../core/theme/theme_mode_store.dart';
import '../../features/admin/data/announcement_repository.dart';
import '../../features/admin/data/backup_repository.dart';
import '../../features/admin/data/system_monitor_repository.dart';
import '../../features/admin/data/update_management_repository.dart';
import '../../features/admin/presentation/announcements_controller.dart';
import '../../features/auth/data/auth_repository.dart';
import '../../features/auth/data/auth_session_manager.dart';
import '../../features/auth/data/session_store.dart';
import '../../features/auth/presentation/auth_controller.dart';
import '../../features/chat/data/chat_local_cache.dart';
import '../../features/chat/data/chat_outbox_service.dart';
import '../../features/chat/data/chat_repository.dart';
import '../../features/chat/data/chat_socket_service.dart';
import '../../features/chat/models/chat_models.dart';
import '../../features/chat/presentation/chat_overview_controller.dart';
import '../../features/chat/presentation/chat_realtime_controller.dart';
import '../../features/files/data/document_repository.dart';
import '../../features/files/presentation/documents_controller.dart';
import '../../features/printers/data/printer_repository.dart';
import '../../features/printers/models/printer_models.dart';
import '../../features/printers/presentation/printer_controller.dart';
import '../../features/tickets/data/ticket_repository.dart';
import '../../features/tickets/models/ticket_models.dart';
import '../../features/tickets/presentation/tickets_controller.dart';
import '../../features/users/data/user_management_repository.dart';
import '../../features/users/presentation/users_controller.dart';
import '../models/admin_announcement.dart';
import '../models/app_server_defaults.dart';
import '../models/app_user.dart';
import '../models/managed_user.dart';
import '../models/remote_document.dart';
import '../services/app_settings_repository.dart';
import '../services/app_error_log_service.dart';
import '../services/desktop_file_save_service.dart';
import '../services/desktop_print_service.dart';
import '../services/desktop_update_agent.dart'
    if (dart.library.html) '../services/desktop_update_agent_web.dart';
import '../services/desktop_update_state_store.dart'
    if (dart.library.html) '../services/desktop_update_state_store_web.dart';
import '../services/lan_file_transfer_service.dart';
import '../services/local_media_storage_service.dart';
import '../services/local_notification_service.dart';
import '../services/print_job_processor.dart';
import '../services/print_job_tracker.dart';
import '../services/web_platform_bridge.dart' as web_bridge;

final pendingChatDropFilesProvider = StateProvider<Map<String, dynamic>?>((ref) => null);

DateTime? _lastChatSocketErrorLogAt;
String? _lastChatSocketErrorText;

bool _shouldLogChatSocketError(Object error) {
  final now = DateTime.now();
  final text = error.toString();
  final shouldLog =
      _lastChatSocketErrorText != text ||
      _lastChatSocketErrorLogAt == null ||
      now.difference(_lastChatSocketErrorLogAt!) > const Duration(seconds: 30);
  if (shouldLog) {
    _lastChatSocketErrorText = text;
    _lastChatSocketErrorLogAt = now;
  }
  return shouldLog;
}

class ServerConnectionState {
  const ServerConnectionState({
    required this.isConnected,
    required this.message,
    required this.baseUrl,
    this.loginReady,
  });

  final bool isConnected;
  final String message;
  final String baseUrl;
  final bool? loginReady;
}

class ServerConnectionController extends AsyncNotifier<ServerConnectionState> {
  @override
  Future<ServerConnectionState> build() async {
    final baseUrl = await ref.watch(apiBaseUrlControllerProvider.future);
    return _check(baseUrl);
  }

  Future<ServerConnectionState> refresh({
    String? baseUrl,
    bool preserveConnectedStateOnFailure = false,
  }) async {
    final resolvedBaseUrl =
        baseUrl ??
        ref.read(apiBaseUrlControllerProvider).valueOrNull ??
        AppConfig.defaultApiBaseUrl;
    final result = await _check(resolvedBaseUrl);
    final activeUrl = ref.read(apiBaseUrlControllerProvider).valueOrNull;
    if (activeUrl != null && ApiBaseUrlStore.normalize(activeUrl) != result.baseUrl) return result;
    final previous = state.valueOrNull;
    if (!preserveConnectedStateOnFailure ||
        result.isConnected ||
        previous == null ||
        !previous.isConnected ||
        previous.baseUrl != result.baseUrl) {
      state = AsyncData(result);
    }
    return result;
  }

  Future<ServerConnectionState> probe(String baseUrl) => _check(baseUrl);

  final _checks = <String, Future<ServerConnectionState>>{};

  Future<ServerConnectionState> _check(String baseUrl) {
    final normalized = ApiBaseUrlStore.normalize(baseUrl);
    if (normalized == null) {
      return Future.value(ServerConnectionState(isConnected: false,
        message: 'عنوان السيرفر غير صالح.', baseUrl: baseUrl));
    }
    return _checks.putIfAbsent(normalized, () async {
      final client = Dio(BaseOptions(
        baseUrl: normalized,
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 5),
      ));
      try {
        final response = await client.get<dynamic>('/health',
          options: Options(validateStatus: (code) => code != null, followRedirects: false));
        final connected = response.statusCode == 200 &&
            response.data is Map && response.data['service'] == 'workplace-document-backend' &&
            response.data['status'] == 'ok';
        final readiness = connected ? response.data['loginReady'] : null;
        return ServerConnectionState(
          isConnected: connected,
          loginReady: readiness is bool ? readiness : null,
          message: connected ? 'الخادم متصل' :
            'العنوان ردّ بحالة HTTP ${response.statusCode} بدون نتيجة فحص صالحة. راجع عنوان السيرفر والمنفذ.',
          baseUrl: normalized,
        );
      } on DioException catch (error) {
        final host = Uri.parse(normalized).host;
        final message = switch (error.type) {
          DioExceptionType.badCertificate => 'تعذّر التحقق من شهادة الخادم $host.',
          DioExceptionType.connectionTimeout || DioExceptionType.receiveTimeout =>
            'انتهت مهلة الاتصال بالخادم $host.',
          _ => 'تعذّر الوصول إلى الخادم $host. تحقّق من العنوان والمنفذ والاتصال بالشبكة.',
        };
        return ServerConnectionState(isConnected: false, message: message, baseUrl: normalized);
      } finally {
        client.close(force: true);
        _checks.remove(normalized);
      }
    });
  }
}

class ThemeModeController extends AsyncNotifier<ThemeMode> {
  @override
  Future<ThemeMode> build() async {
    return ref.read(themeModeStoreProvider).load();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    await ref.read(themeModeStoreProvider).save(mode);
    state = AsyncData(mode);
  }

  Future<void> cycleThemeMode() async {
    final current = state.valueOrNull ?? ThemeMode.light;
    final next = switch (current) {
      ThemeMode.light => ThemeMode.dark,
      ThemeMode.dark => ThemeMode.light,
      ThemeMode.system => ThemeMode.light,
    };
    await setThemeMode(next);
  }
}

class ApiBaseUrlController extends AsyncNotifier<String> {
  @override
  Future<String> build() async {
    final value = await ref.read(apiBaseUrlStoreProvider).load();
    setMediaBaseUrl(value);
    return value;
  }

  Future<void> save(String value) async {
    final normalized =
        ApiBaseUrlStore.normalize(value) ?? AppConfig.defaultApiBaseUrl;
    await ref.read(apiBaseUrlStoreProvider).save(value);
    setMediaBaseUrl(normalized);
    state = AsyncData(normalized);
  }

  Future<void> applyAdminDefault(String value) async {
    final store = ref.read(apiBaseUrlStoreProvider);
    await store.saveAdminDefault(value);
    final isOverride = await store.isUserOverrideEnabled();
    if (isOverride) {
      return;
    }
    final normalized =
        ApiBaseUrlStore.normalize(value) ?? AppConfig.defaultApiBaseUrl;
    setMediaBaseUrl(normalized);
    state = AsyncData(normalized);
  }

  Future<void> reset() async {
    final store = ref.read(apiBaseUrlStoreProvider);
    await store.clear();
    final activeUrl = await store.load();
    setMediaBaseUrl(activeUrl);
    state = AsyncData(activeUrl);
  }
}

class UserPreferencesController extends AsyncNotifier<UserPreferences> {
  @override
  Future<UserPreferences> build() async {
    return ref.read(userPreferencesStoreProvider).load();
  }

  Future<void> savePreferences(UserPreferences value) async {
    await ref.read(userPreferencesStoreProvider).save(value);
    state = AsyncData(value);
  }

  Future<void> setEnterSendsMessage(bool value) async {
    final current = state.valueOrNull ?? UserPreferences.defaults();
    await savePreferences(current.copyWith(enterSendsMessage: value));
  }

  Future<void> setAutoSaveAfterScan(bool value) async {
    final current = state.valueOrNull ?? UserPreferences.defaults();
    await savePreferences(current.copyWith(autoSaveAfterScan: value));
  }

  Future<void> setScanSaveDirectoryPath(String? path) async {
    final current = state.valueOrNull ?? UserPreferences.defaults();
    await savePreferences(
      path == null || path.trim().isEmpty
          ? current.copyWith(clearScanSaveDirectoryPath: true)
          : current.copyWith(scanSaveDirectoryPath: path.trim()),
    );
  }

  Future<void> setLocalStorageDirectoryPath(String? path) async {
    final current = state.valueOrNull ?? UserPreferences.defaults();
    final normalizedPath = path?.trim();
    final preferredPath = normalizedPath == null || normalizedPath.isEmpty
        ? null
        : normalizedPath;
    if (kIsWeb && web_bridge.isElectron()) {
      await web_bridge.initializeElectronStorage(
        preferredDirectoryPath: preferredPath,
      );
    } else {
      await ref
          .read(localMediaStorageServiceProvider)
          .initializeStorageTree(preferredPath: preferredPath);
    }
    await savePreferences(
      normalizedPath == null || normalizedPath.isEmpty
          ? current.copyWith(clearLocalStorageDirectoryPath: true)
          : current.copyWith(localStorageDirectoryPath: normalizedPath),
    );
    ref.invalidate(chatRepositoryProvider);
    ref.invalidate(documentRepositoryProvider);
  }

  Future<void> setPreferredPrinterName(String? printerName) async {
    final current = state.valueOrNull ?? UserPreferences.defaults();
    await savePreferences(
      printerName == null || printerName.trim().isEmpty
          ? current.copyWith(clearPreferredPrinterName: true)
          : current.copyWith(preferredPrinterName: printerName.trim()),
    );
  }

  Future<void> setNotificationVolume(double value) async {
    final current = state.valueOrNull ?? UserPreferences.defaults();
    await savePreferences(current.copyWith(notificationVolume: value));
  }

  Future<void> setNotificationTone(String value) async {
    final current = state.valueOrNull ?? UserPreferences.defaults();
    await savePreferences(current.copyWith(notificationToneId: value));
  }
  Future<void> setGroupTone(String value) async {
    final current = state.valueOrNull ?? UserPreferences.defaults();
    await savePreferences(current.copyWith(groupToneId: value));
  }

  Future<void> setNotificationDisplayMode(String value) async {
    final current = state.valueOrNull ?? UserPreferences.defaults();
    await savePreferences(current.copyWith(notificationDisplayModeId: value));
  }

}

final apiBaseUrlStoreProvider = Provider<ApiBaseUrlStore>(
  (ref) => ApiBaseUrlStore(),
);

final themeModeStoreProvider = Provider<ThemeModeStore>(
  (ref) => ThemeModeStore(),
);
final userPreferencesStoreProvider = Provider<UserPreferencesStore>(
  (ref) => UserPreferencesStore(),
);
final localMediaStorageServiceProvider = Provider<LocalMediaStorageService>(
  (ref) => const LocalMediaStorageService(),
);

final apiBaseUrlControllerProvider =
    AsyncNotifierProvider<ApiBaseUrlController, String>(
      ApiBaseUrlController.new,
    );
final serverConnectionControllerProvider =
    AsyncNotifierProvider<ServerConnectionController, ServerConnectionState>(
      ServerConnectionController.new,
    );
final serverRecoveryRevisionProvider = StateProvider<int>((ref) => 0);

final themeModeControllerProvider =
    AsyncNotifierProvider<ThemeModeController, ThemeMode>(
      ThemeModeController.new,
    );
final userPreferencesControllerProvider =
    AsyncNotifierProvider<UserPreferencesController, UserPreferences>(
      UserPreferencesController.new,
    );

final requiredClientUpdateProvider =
    StateProvider<({String server, RequiredClientUpdate update})?>((ref) => null);

void Function(RequiredClientUpdate) _reportRequiredUpdate(Ref ref, String server) {
  final state = ref.read(requiredClientUpdateProvider.notifier);
  return (update) => state.state = (server: server, update: update);
}

final apiClientProvider = Provider<ApiClient>((ref) {
  final baseUrl =
      ref.watch(apiBaseUrlControllerProvider).valueOrNull ??
      AppConfig.defaultApiBaseUrl;
  return ApiClient(
    baseUrl: baseUrl,
    onUpdateRequired: _reportRequiredUpdate(ref, baseUrl),
  );
});

final authRefreshServiceProvider = Provider<AuthRefreshService>((ref) {
  final baseUrl =
      ref.watch(apiBaseUrlControllerProvider).valueOrNull ??
      AppConfig.defaultApiBaseUrl;
  return AuthRefreshService(
    baseUrl: baseUrl,
    onUpdateRequired: _reportRequiredUpdate(ref, baseUrl),
  );
});

final sessionStoreProvider = Provider<SessionStore>((ref) => SessionStore());

/// Bumped when tokens are saved/cleared (silent refresh, login, logout) so
/// [authTokenProvider] and the chat socket use the current JWT.
final authCredentialsRevisionProvider = StateProvider<int>((ref) => 0);

/// Bumped when the session is force-cleared so [authControllerProvider]
/// rebuilds and routes to login.
final sessionInvalidationRevisionProvider = StateProvider<int>((ref) => 0);

final authSessionManagerProvider = Provider<AuthSessionManager>((ref) {
  final refreshService = ref.watch(authRefreshServiceProvider);
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
  });

  void defer(VoidCallback callback) {
    Future<void>.microtask(() {
      if (disposed) {
        return;
      }
      callback();
    });
  }

  return AuthSessionManager(
    tokenStorage: ref.read(sessionStoreProvider),
    refreshService: refreshService,
    onSessionCredentialsChanged: () {
      defer(() {
        ref.read(authCredentialsRevisionProvider.notifier).state++;
      });
    },
    onSessionCleared: () {
      defer(() {
        ref.read(authCredentialsRevisionProvider.notifier).state++;
        ref.read(activeConversationIdProvider.notifier).state = null;
        ref.read(sessionInvalidationRevisionProvider.notifier).state++;
        
        ref.invalidate(chatOverviewControllerProvider);
        ref.invalidate(chatRealtimeControllerProvider);
        ref.invalidate(usersControllerProvider);
        ref.invalidate(documentsControllerProvider);
        ref.invalidate(adminDocumentsControllerProvider);
        ref.invalidate(announcementsControllerProvider);
        ref.invalidate(adminAnnouncementsControllerProvider);
        ref.invalidate(ticketsControllerProvider);
        ref.invalidate(closedTicketsControllerProvider);
        ref.invalidate(printerControllerProvider);

        try {
          ref.read(authControllerProvider.notifier).logout();
        } catch (_) {}
      });
    },
  );
});

final authenticatedApiClientProvider = Provider<ApiClient>((ref) {
  final baseUrl =
      ref.watch(apiBaseUrlControllerProvider).valueOrNull ??
      AppConfig.defaultApiBaseUrl;
  return ApiClient(
    baseUrl: baseUrl,
    sessionManager: ref.watch(authSessionManagerProvider),
    onUpdateRequired: _reportRequiredUpdate(ref, baseUrl),
  );
});

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(
    ref.watch(apiClientProvider),
    ref.read(sessionStoreProvider),
    sessionManager: ref.watch(authSessionManagerProvider),
  );
});

final announcementRepositoryProvider = Provider<AnnouncementRepository>((ref) {
  return AnnouncementRepository(
    ref.watch(authenticatedApiClientProvider),
    ref.watch(authRepositoryProvider),
  );
});

final chatLocalCacheProvider = Provider<ChatLocalCache>((ref) {
  final userId = ref.watch(currentUserProvider.select((user) => user?.id));
  final serverUrl = ref.watch(apiBaseUrlControllerProvider).valueOrNull ??
      AppConfig.defaultApiBaseUrl;
  return userId == null || userId.isEmpty
      ? ChatLocalCache()
      : ChatLocalCache.forAccount(serverUrl: serverUrl, userId: userId);
});

final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  return ChatRepository(
    ref.watch(authenticatedApiClientProvider),
    ref.watch(authRepositoryProvider),
    ref.watch(localMediaStorageServiceProvider),
    ref.watch(userPreferencesControllerProvider).valueOrNull ??
        UserPreferences.defaults(),
    ref.watch(chatLocalCacheProvider),
    socketService: ref.watch(chatSocketServiceProvider),
  );
});

final chatOutboxServiceProvider = Provider<ChatOutboxService>((ref) {
  final service = ChatOutboxService(
    repository: ref.watch(chatRepositoryProvider),
    cache: ref.watch(chatLocalCacheProvider),
    socketService: ref.watch(chatSocketServiceProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

final ticketRepositoryProvider = Provider<TicketRepository>((ref) {
  return TicketRepository(
    ref.watch(authenticatedApiClientProvider),
    ref.watch(authRepositoryProvider),
  );
});

final printerRepositoryProvider = Provider<PrinterRepository>((ref) {
  return PrinterRepository(ref.watch(authenticatedApiClientProvider));
});

final backupRepositoryProvider = Provider<BackupRepository>((ref) {
  return BackupRepository(
    ref.watch(authenticatedApiClientProvider),
    ref.watch(authRepositoryProvider),
  );
});

final systemMonitorRepositoryProvider = Provider<SystemMonitorRepository>((ref) {
  return SystemMonitorRepository(ref.watch(authenticatedApiClientProvider));
});

final updateManagementRepositoryProvider = Provider<UpdateManagementRepository>(
  (ref) {
    return UpdateManagementRepository(
      ref.watch(authenticatedApiClientProvider),
      ref.watch(authRepositoryProvider),
    );
  },
);

final chatSocketServiceProvider = Provider<ChatSocketService>((ref) {
  final state = ref.read(requiredClientUpdateProvider.notifier);
  final service = ChatSocketService(
    onUpdateRequired: (server, update) =>
        state.state = (server: server, update: update),
  );
  try {
    AppErrorLogService.instance.chatSocketService = service;
  } catch (_) {}
  ref.onDispose(() {
    try {
      if (AppErrorLogService.instance.chatSocketService == service) {
        AppErrorLogService.instance.chatSocketService = null;
      }
    } catch (_) {}
    service.dispose();
  });
  return service;
});

final printJobTrackerProvider = Provider<PrintJobTracker>((ref) {
  return PrintJobTracker(SharedPreferencesPrintJobStore());
});

final printJobProcessorProvider = Provider<PrintJobProcessor>((ref) {
  return PrintJobProcessor(
    tracker: ref.watch(printJobTrackerProvider),
    executor: ref.watch(desktopPrintServiceProvider),
    statusEmitter: ref.watch(chatSocketServiceProvider),
    logger: ConsolePrintLogger(),
  );
});

final desktopPrintServiceProvider = Provider<DesktopPrintService>((ref) {
  return DesktopPrintService(
    apiClient: ref.watch(authenticatedApiClientProvider),
    authRepository: ref.watch(authRepositoryProvider),
  );
});

final desktopFileSaveServiceProvider = Provider<DesktopFileSaveService>((ref) {
  return DesktopFileSaveService(
    apiClient: ref.watch(authenticatedApiClientProvider),
    authRepository: ref.watch(authRepositoryProvider),
  );
});

final localNotificationServiceProvider = Provider<LocalNotificationService>(
  (ref) => LocalNotificationService(appName: 'iSmart Messenger'),
);

final appSettingsRepositoryProvider = Provider<AppSettingsRepository>((ref) {
  return AppSettingsRepository(apiClient: ref.watch(apiClientProvider));
});

final appSettingsServiceProvider = Provider<AppSettingsRepository>((ref) {
  return ref.watch(appSettingsRepositoryProvider);
});

final publicAppSettingsServiceProvider = Provider<AppSettingsRepository>((ref) {
  return ref.watch(appSettingsRepositoryProvider);
});

final appSettingsRevisionProvider = StateProvider<int>((ref) => 0);

final appServerDefaultsProvider = FutureProvider<AppServerDefaults>((ref) {
  ref.watch(appSettingsRevisionProvider);
  final service = ref.read(publicAppSettingsServiceProvider);
  return service.fetchDefaults();
});

final cachedAppServerDefaultsProvider = FutureProvider<AppServerDefaults>((
  ref,
) async {
  return await ref
          .read(publicAppSettingsServiceProvider)
          .loadCachedDefaults() ??
      AppServerDefaults.fallback;
});

final appSettingsSocketSyncProvider = Provider<void>((ref) {
  DateTime? lastSocketSyncAt;
  final subscription = ref.read(chatSocketServiceProvider).events.listen((
    event,
  ) {
    if (event.type == 'app_settings_updated') {
      lastSocketSyncAt = DateTime.now();
      ref.read(appSettingsRevisionProvider.notifier).state++;
      return;
    }
    if (event.type == 'socket_connected') {
      final now = DateTime.now();
      if (lastSocketSyncAt == null ||
          now.difference(lastSocketSyncAt!) >= const Duration(minutes: 5)) {
        lastSocketSyncAt = now;
        ref.read(appSettingsRevisionProvider.notifier).state++;
      }
    }
  });
  ref.onDispose(subscription.cancel);
});

final lanFileTransferServiceProvider = Provider<LanFileTransferService>((ref) {
  final service = LanFileTransferService();
  ref.onDispose(() {
    unawaited(service.stop());
  });
  return service;
});

final desktopUpdateAgentProvider = Provider<DesktopUpdateAgent>((ref) {
  final agent = DesktopUpdateAgent(
    ref.watch(updateManagementRepositoryProvider),
    DesktopUpdateStateStore(),
  );
  ref.onDispose(agent.dispose);
  return agent;
});

final chatAppVisibilityProvider = StateProvider<bool>((ref) => true);

final chatAppForegroundProvider = StateProvider<bool>((ref) => true);

final chatSectionVisibleProvider = StateProvider<bool>((ref) => true);

final activeConversationIdProvider = StateProvider<String?>((ref) => null);

final desktopNetworkOnlineProvider = StreamProvider<bool>((ref) {
  final events = StreamController<bool>();
  events.add(web_bridge.isLocalNetworkOnline());
  final online = web_bridge.onWindowOnline?.listen((_) => events.add(true));
  final offline = web_bridge.onWindowOffline?.listen((_) => events.add(false));
  ref.onDispose(() {
    online?.cancel();
    offline?.cancel();
    events.close();
  });
  return events.stream;
});

final chatPresenceAvailableProvider = Provider<bool>((ref) {
  final online = ref.watch(desktopNetworkOnlineProvider).valueOrNull ??
      web_bridge.isLocalNetworkOnline();
  return online && ref.watch(chatRealtimeControllerProvider.select((state) => state.isConnected));
});

final chatReadReceiptAllowedProvider = Provider.family<bool, String>((ref, id) {
  return ref.watch(activeConversationIdProvider) == id &&
      ref.watch(chatSectionVisibleProvider) &&
      ref.watch(chatAppVisibilityProvider) &&
      ref.watch(chatAppForegroundProvider) &&
      ref.watch(chatPresenceAvailableProvider);
});

final chatSocketConnectionProvider = FutureProvider<void>((ref) async {
  ref.watch(appSettingsSocketSyncProvider);
  final authUserId = ref.watch(
    authControllerProvider.select((state) => state.valueOrNull?.id),
  );
  final authStatus = ref.watch(
    authControllerProvider.select((state) => state.status),
  );
  ref.watch(serverRecoveryRevisionProvider);
  final socketService = ref.read(chatSocketServiceProvider);
  if (authStatus == AuthStatus.initializing) {
    return;
  }

  String? lastAppliedToken;
  ref.listen<AsyncValue<String?>>(authTokenProvider, (_, next) {
    if (lastAppliedToken == null || next.isLoading || !next.hasValue) {
      return;
    }
    final nextToken = next.valueOrNull?.trim() ?? '';
    if (nextToken.isEmpty || nextToken == lastAppliedToken) {
      return;
    }
    lastAppliedToken = nextToken;
    if (socketService.isConnected) {
      socketService.updateAuthToken(nextToken);
    } else if (authUserId != null && authUserId.isNotEmpty) {
      ref.invalidateSelf();
    }
  });

  final baseUrl = await ref.watch(apiBaseUrlControllerProvider.future);
  final token = await ref.read(authTokenProvider.future);
  if (authUserId == null || authUserId.isEmpty || token == null || token.isEmpty) {
    socketService.disconnect();
    return;
  }
  lastAppliedToken = token.trim();

  try {
    await socketService.connect(
      baseUrl: baseUrl,
      token: token,
      clientType: kIsWeb
          ? (web_bridge.isElectron() ? 'desktop' : 'web')
          : 'desktop',
    );
  } catch (error, stackTrace) {
    // Socket failure should not force logout immediately.
    // REST APIs can still work and token refresh may recover connectivity.
    if (_shouldLogChatSocketError(error)) {
      debugPrint('Chat socket connect failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }
});

final documentRepositoryProvider = Provider<DocumentRepository>((ref) {
  return DocumentRepository(
    ref.watch(authenticatedApiClientProvider),
    ref.watch(authRepositoryProvider),
    ref.watch(localMediaStorageServiceProvider),
    ref.watch(userPreferencesControllerProvider).valueOrNull ??
        UserPreferences.defaults(),
  );
});

final userManagementRepositoryProvider = Provider<UserManagementRepository>((
  ref,
) {
  return UserManagementRepository(
    ref.watch(authenticatedApiClientProvider),
    ref.watch(authRepositoryProvider),
  );
});

enum BootstrapStatus { loading, ready, failed }

final appBootstrapProvider = FutureProvider<BootstrapStatus>((ref) async {
  try {
    await Future.wait([
      ref.read(apiBaseUrlControllerProvider.future),
      ref.read(themeModeControllerProvider.future),
      ref.read(userPreferencesControllerProvider.future),
    ]);
    final preferences =
        ref.read(userPreferencesControllerProvider).valueOrNull ??
        UserPreferences.defaults();
    if (kIsWeb && web_bridge.isElectron()) {
      await web_bridge.initializeElectronStorage(
        preferredDirectoryPath: preferences.localStorageDirectoryPath,
      );
    } else if (kIsWeb) {
      // Plain browser (admin panel hosted by the server at /admin/): there is
      // no local file system, so local media caching is simply unavailable.
      try {
        await ref
            .read(localMediaStorageServiceProvider)
            .initializeStorageTree(
              preferredPath: preferences.localStorageDirectoryPath,
            );
      } catch (_) {}
    } else {
      await ref
          .read(localMediaStorageServiceProvider)
          .initializeStorageTree(
            preferredPath: preferences.localStorageDirectoryPath,
          );
    }
    // The hosted admin panel always talks to the server that served it.
    if (!AppConfig.isSameOriginBuild) {
      try {
        final defaults = await ref
            .read(publicAppSettingsServiceProvider)
            .fetchDefaults()
            .timeout(const Duration(seconds: 4));
        final desktopBaseUrl = defaults.desktopBaseUrl?.trim();
        if (desktopBaseUrl != null && desktopBaseUrl.isNotEmpty) {
          await ref
              .read(apiBaseUrlControllerProvider.notifier)
              .applyAdminDefault(desktopBaseUrl);
        }
      } catch (_) {}
    }

    await ref.read(authControllerProvider.notifier).initializeAuth().timeout(const Duration(seconds: 6), onTimeout: () {});

    return BootstrapStatus.ready;
  } catch (_) {
    return BootstrapStatus.failed;
  }
});

final authControllerProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);

final currentUserProvider = Provider<AppUser?>((ref) {
  return ref.watch(authControllerProvider.select((s) => s.user));
});

final authTokenProvider = FutureProvider<String?>((ref) async {
  ref.watch(authCredentialsRevisionProvider);
  return ref.read(authRepositoryProvider).getValidToken();
});

/// Checks whether a user session and token are active without subscribing
/// callers to silent JWT refresh revisions ([authCredentialsRevisionProvider]).
Future<bool> waitForAuthenticatedSession(
  Ref ref, {
  bool listen = false,
  bool allowOfflineCache = false,
}) async {
  final authUserId = listen
      ? ref.watch(currentUserProvider.select((u) => u?.id))
      : ref.read(currentUserProvider)?.id;
  if (authUserId == null || authUserId.isEmpty) {
    return false;
  }
  if (allowOfflineCache) {
    final auth = ref.read(authControllerProvider);
    final token = auth.session?.accessToken.trim();
    if (auth.status == AuthStatus.authenticated &&
        auth.session?.userId == authUserId &&
        token != null && token.isNotEmpty && token.toLowerCase() != 'null') {
      return true;
    }
  }
  final token = await ref.read(authTokenProvider.future);
  if (token == null ||
      token.trim().isEmpty ||
      token.trim().toLowerCase() == 'null') {
    return false;
  }
  return true;
}



final chatOverviewControllerProvider =
    AsyncNotifierProvider<ChatOverviewController, ChatOverviewData>(
      ChatOverviewController.new,
    );

final conversationMessagesControllerProvider = AsyncNotifierProvider.autoDispose
    .family<ConversationMessagesController, ConversationMessagesState, String>(
      ConversationMessagesController.new,
    );

final chatRealtimeControllerProvider =
    NotifierProvider<ChatRealtimeController, ChatRealtimeState>(
      ChatRealtimeController.new,
    );

final ticketsControllerProvider =
    AsyncNotifierProvider<TicketsController, TicketOverviewData>(
      TicketsController.new,
    );

final closedTicketsControllerProvider =
    AsyncNotifierProvider<ClosedTicketsController, TicketOverviewData>(
      ClosedTicketsController.new,
    );

final printerControllerProvider =
    AsyncNotifierProvider<PrinterController, PrinterOverviewData>(
      PrinterController.new,
    );

final ticketDetailsControllerProvider = AsyncNotifierProvider.autoDispose
    .family<TicketDetailsController, TicketDetailsData, String>(
      TicketDetailsController.new,
    );

final documentsControllerProvider =
    AsyncNotifierProvider<DocumentsController, List<RemoteDocument>>(
      DocumentsController.new,
    );

final adminDocumentsControllerProvider =
    AsyncNotifierProvider<AdminDocumentsController, List<RemoteDocument>>(
      AdminDocumentsController.new,
    );

final usersControllerProvider =
    AsyncNotifierProvider<UsersController, List<ManagedUser>>(
      UsersController.new,
    );

final announcementsControllerProvider =
    AsyncNotifierProvider<AnnouncementsController, List<AdminAnnouncement>>(
      AnnouncementsController.new,
    );

final adminAnnouncementsControllerProvider =
    AsyncNotifierProvider<
      AdminAnnouncementsController,
      List<AdminAnnouncement>
    >(AdminAnnouncementsController.new);

// Global provider for the current workspace section
final activeSectionProvider = StateProvider<DesktopWorkspaceSection>((ref) => DesktopWorkspaceSection.chat);

final pendingNotificationChatProvider =
    StateProvider<({String conversationId, String recipientId})?>((ref) => null);
