import '../features/workspace/presentation/workspace_home_screen.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:desktop_app/core/localization/app_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/chat/models/chat_models.dart';
import '../features/chat/presentation/chat_dashboard_screen.dart';
import '../features/files/presentation/files_dashboard_screen.dart';
import '../features/profile/presentation/profile_screen.dart';
import '../features/printers/presentation/printer_monitoring_screen.dart';
import '../features/servers/presentation/servers_screen.dart';
import '../features/updates/presentation/update_center_screen.dart';
import '../features/purchasing/presentation/screens/purchase_requests_screen.dart';
import '../features/snipeit/presentation/snipeit_screen.dart';
import '../features/admin/presentation/system_monitor_screen.dart';
import '../shared/providers/providers.dart';
import '../shared/services/web_platform_bridge.dart' as web_bridge;
import '../shared/widgets/desktop_workspace_sidebar.dart';

class DesktopWorkspaceShell extends ConsumerStatefulWidget {
  const DesktopWorkspaceShell({super.key});

  @override
  ConsumerState<DesktopWorkspaceShell> createState() =>
      _DesktopWorkspaceShellState();
}

class _DesktopWorkspaceShellState extends ConsumerState<DesktopWorkspaceShell> {
  static const _windowChannel = MethodChannel('dbacd_hub/window');
  StreamSubscription? _updateEventsSub;
  final Set<int> _mountedTabIndices = <int>{0};
  int? _lastTaskbarBadgeCount;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_setCompactWindowAllowed(
        ref.read(activeSectionProvider) == DesktopWorkspaceSection.chat,
      ));
      _initUpdateListener();
      final initialUnread =
          ref.read(chatOverviewControllerProvider).valueOrNull?.totalUnread ?? 0;
      _lastTaskbarBadgeCount = initialUnread;
      unawaited(web_bridge.setTaskbarBadgeCount(initialUnread));
    });
  }

  @override
  void dispose() {
    unawaited(_setCompactWindowAllowed(false));
    _updateEventsSub?.cancel();
    _lastTaskbarBadgeCount = 0;
    unawaited(web_bridge.setTaskbarBadgeCount(0));
    super.dispose();
  }

  Future<void> _setCompactWindowAllowed(bool allowed) async {
    if (kIsWeb) {
      await web_bridge.setElectronCompactWindowAllowed(allowed);
      return;
    }
    if (defaultTargetPlatform != TargetPlatform.windows) return;
    try {
      await _windowChannel.invokeMethod<void>('setCompactWindowAllowed', allowed);
    } on MissingPluginException {
      // Older Windows runners keep their original minimum width.
    }
  }

  void _initUpdateListener() {
    try {
      final agent = ref.read(desktopUpdateAgentProvider);
      _updateEventsSub = agent.events.listen((event) {
        if (!mounted) return;
        if (event.type == 'ready_to_restart') {
          _showUpdateReadyDialog(event.message);
        }
      });
      // Check initial state
      agent.hasPreparedUpdate();
    } catch (_) {}
  }

  Future<void> _showUpdateReadyDialog(String message) async {
    if (!mounted) return;
    final agent = ref.read(desktopUpdateAgentProvider);

    final action = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF10B981).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.check_circle_rounded,
                  color: Color(0xFF10B981),
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              const AppText(
                'اكتمل تنزيل التحديث',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          content: AppText(
            message.isNotEmpty
                ? message
                : 'تم تنزيل حزمة التحديث بنجاح وهي جاهزة للتثبيت.\nهل ترغب في تثبيت التحديث وإعادة تشغيل التطبيق الآن أم المتابعة لاحقاً؟',
            style: const TextStyle(fontSize: 14, height: 1.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('later'),
              child: const AppText('لاحقاً (متابعة العمل)'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.of(ctx).pop('now'),
              icon: const Icon(Icons.restart_alt_rounded, size: 18),
              label: const AppText('تثبيت الآن'),
            ),
          ],
        );
      },
    );

    if (action == 'now') {
      try {
        await agent.restartToApplyPreparedUpdate();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: AppText('فشل بدء التثبيت: $e'), backgroundColor: Colors.red),
          );
        }
      }
    }
  }


  // Getter to read the global active section
  DesktopWorkspaceSection get _activeSection => ref.watch(activeSectionProvider);

  void _navigateTo(DesktopWorkspaceSection section) {
    final current = ref.read(activeSectionProvider);
    if (current == section) {
      if (section == DesktopWorkspaceSection.snipeit) {
        ref.read(snipeitRefreshEventProvider.notifier).update((state) => state + 1);
      }
      return;
    }
    ref.read(activeSectionProvider.notifier).state = section;
    final isChat = section == DesktopWorkspaceSection.chat;
    ref.read(chatSectionVisibleProvider.notifier).state = isChat;
    if (!isChat) {
      ref.read(activeConversationIdProvider.notifier).state = null;
    }
  }


  

  int _stackIndexForSection(DesktopWorkspaceSection section) {
    switch (section) {
      case DesktopWorkspaceSection.chat:
      case DesktopWorkspaceSection.admin:
      case DesktopWorkspaceSection.tickets:
        return 0;
      case DesktopWorkspaceSection.files:
        return 1;
      case DesktopWorkspaceSection.servers:
        return 2;
      case DesktopWorkspaceSection.profile:
        return 3;
      case DesktopWorkspaceSection.printers:
        return 4;
      case DesktopWorkspaceSection.purchaseRequests:
        return 5;
      case DesktopWorkspaceSection.snipeit:
        return 6;
      case DesktopWorkspaceSection.systemMonitor:
        return 7;
      case DesktopWorkspaceSection.workspace:
        return 8;
    }
  }

  Future<void> _confirmAndLogout() async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const AppText('تأكيد تسجيل الخروج'),
        content: const AppText(
          'سيتم تسجيل خروجك من هذا الجهاز. هل تريد المتابعة؟',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const AppText('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const AppText('تسجيل الخروج'),
          ),
        ],
      ),
    );
    if (approved == true) {
      await ref.read(authControllerProvider.notifier).logout();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(activeSectionProvider, (_, section) {
      unawaited(_setCompactWindowAllowed(section == DesktopWorkspaceSection.chat));
    });
    ref.listen<AsyncValue<ChatOverviewData>>(
      chatOverviewControllerProvider,
      (previous, next) {
        final unread = next.valueOrNull?.totalUnread ?? 0;
        if (_lastTaskbarBadgeCount == unread) {
          return;
        }
        _lastTaskbarBadgeCount = unread;
        unawaited(web_bridge.setTaskbarBadgeCount(unread));
      },
    );

    final auth = ref.watch(authControllerProvider);
    final themeMode =
        ref.watch(themeModeControllerProvider).valueOrNull ?? ThemeMode.light;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return auth.when(
      loading: () => const Scaffold(body: SizedBox.expand()),
      error: (_, __) => const Scaffold(body: SizedBox.expand()),
      data: (user) {
        if (user == null) return const Scaffold(body: SizedBox.expand());

        final canOpenAdmin = user.canManageChat;
        final appServerDefaults = ref
            .watch(appServerDefaultsProvider)
            .valueOrNull;
        final cachedAppServerDefaults = ref
            .watch(cachedAppServerDefaultsProvider)
            .valueOrNull;
        final showServersShortcut =
            (appServerDefaults ?? cachedAppServerDefaults)
                ?.showServersShortcut ??
            false;
        if (!showServersShortcut &&
            _activeSection == DesktopWorkspaceSection.servers) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _activeSection == DesktopWorkspaceSection.servers) {
              _navigateTo(DesktopWorkspaceSection.chat);
            }
          });
        }

        final activeIndex = _stackIndexForSection(_activeSection);
        _mountedTabIndices.add(activeIndex);

        return Scaffold(
          body: Row(
            children: [
              DesktopWorkspaceSidebar(
                user: user,
                activeSection: _activeSection,
                currentThemeMode: themeMode,
                isDark: isDark,
                accentColor: Theme.of(context).colorScheme.primary,
                hasPulsingUpdate: ref.watch(desktopUpdateAgentProvider).hasPreparedUpdateNotifier.value,
                onOpenChat: () => _navigateTo(DesktopWorkspaceSection.chat),
                onRefresh: () =>
                    ref.read(chatOverviewControllerProvider.notifier).refresh(),
                onOpenFiles: () => _navigateTo(DesktopWorkspaceSection.files),
                onOpenWorkspace: () =>
                    _navigateTo(DesktopWorkspaceSection.workspace),
                showServersShortcut: showServersShortcut,
                onOpenServers: () =>
                    _navigateTo(DesktopWorkspaceSection.servers),
                onOpenProfile: () =>
                    _navigateTo(DesktopWorkspaceSection.profile),
                onOpenUpdates: () {
                  Navigator.of(context)
                      .push(
                        MaterialPageRoute(
                          builder: (_) => const UpdateCenterScreen(),
                        ),
                      )
                      .then((_) {
                        if (mounted) {
                          ref.read(chatSectionVisibleProvider.notifier).state =
                              _activeSection == DesktopWorkspaceSection.chat;
                        }
                      });
                },
                onToggleTheme: () => ref
                    .read(themeModeControllerProvider.notifier)
                    .cycleThemeMode(),
                onOpenTickets: () =>
                    _navigateTo(DesktopWorkspaceSection.tickets),
                onOpenPrinters: user.canViewPrinterModule
                    ? () => _navigateTo(DesktopWorkspaceSection.printers)
                    : null,

                onOpenPurchaseRequests:
                    user.permissions['canViewPurchaseRequests'] == true ||
                        user.role == 'admin'
                    ? () =>
                          _navigateTo(DesktopWorkspaceSection.purchaseRequests)
                    : null,
                onOpenSnipeit: user.canViewSnipeit
                    ? () => _navigateTo(DesktopWorkspaceSection.snipeit)
                    : null,
                onCreateConversation: () =>
                    _navigateTo(DesktopWorkspaceSection.chat),
                onOpenAdmin: canOpenAdmin
                    ? () => _navigateTo(DesktopWorkspaceSection.admin)
                    : null,
                onOpenSystemMonitor: user.canViewSystemMonitor
                    ? () => _navigateTo(DesktopWorkspaceSection.systemMonitor)
                    : null,
                onLogout: () {
                  _confirmAndLogout();
                },
              ),
              Expanded(
                child: IndexedStack(
                  index: activeIndex,
                  children: [
                    _mountedTabIndices.contains(0)
                        ? ChatDashboardScreen(
                            isWrapped: true,
                            activeSection: _activeSection,
                            onSectionChanged: _navigateTo,
                          )
                        : const SizedBox.shrink(),
                    _mountedTabIndices.contains(1)
                        ? const FilesDashboardScreen(isWrapped: true)
                        : const SizedBox.shrink(),
                    _mountedTabIndices.contains(2)
                        ? ServersScreen(
                            isWrapped: true,
                            isVisible: activeIndex == 2,
                          )
                        : const SizedBox.shrink(),
                    _mountedTabIndices.contains(3)
                        ? const ProfileScreen(isWrapped: true)
                        : const SizedBox.shrink(),
                    _mountedTabIndices.contains(4)
                        ? const PrinterMonitoringScreen(isWrapped: true)
                        : const SizedBox.shrink(),
                    _mountedTabIndices.contains(5)
                        ? const PurchaseRequestsScreen()
                        : const SizedBox.shrink(),
                    _mountedTabIndices.contains(6)
                        ? const SnipeitScreen(isWrapped: true)
                        : const SizedBox.shrink(),
                    _mountedTabIndices.contains(7)
                        ? const SystemMonitorScreen(isWrapped: true)
                        : const SizedBox.shrink(),
                    _mountedTabIndices.contains(8)
                        ? const WorkspaceHomeScreen(isWrapped: true)
                        : const SizedBox.shrink(),
                  ].indexed.map((entry) {
                    return TickerMode(
                      enabled: entry.$1 == activeIndex,
                      child: entry.$2,
                    );
                  }).toList(growable: false),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
