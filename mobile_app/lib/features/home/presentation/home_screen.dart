import 'package:flutter/material.dart';
import 'package:mobile_app/core/localization/app_strings.dart';
import 'package:mobile_app/core/localization/app_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../shared/models/admin_announcement.dart';
import '../../../shared/models/remote_document.dart';
import '../../../shared/providers/providers.dart';
import '../../../shared/widgets/announcements_skeleton_strip.dart';
import '../../chat/presentation/chat_admin_management_screen.dart';
import '../../files/presentation/my_files_screen.dart';
import '../../files/presentation/pending_uploads_screen.dart';
import '../../it_assets/presentation/mobile_it_asset_scanner_screen.dart';
import '../../printers/presentation/printer_monitoring_screen.dart';
import '../../scanner/presentation/scanner_session_screen.dart';
import '../../tickets/presentation/tickets_screen.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authControllerProvider);
    final draftState = ref.watch(scanSessionControllerProvider);
    final announcementsState = ref.watch(announcementsControllerProvider);
    final remoteDocsState = ref.watch(remoteDocumentsControllerProvider);
    final localDocsState = ref.watch(pendingUploadsControllerProvider);
    final themeMode =
        ref.watch(themeModeControllerProvider).valueOrNull ?? ThemeMode.light;
    final syncBanner = ref.watch(syncBannerStateProvider);

    final user = authState.valueOrNull;
    final draftPagesCount = draftState.valueOrNull?.pages.length ?? 0;
    final cloudFilesCount = remoteDocsState.valueOrNull?.length ?? 0;
    final localFilesCount = localDocsState.valueOrNull?.length ?? 0;
    final recentDocs = [...?remoteDocsState.valueOrNull]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    if (recentDocs.length > 8) recentDocs.removeRange(8, recentDocs.length);

    final isAdmin = user?.isAdmin == true;
    final canManageChat = user?.canManageChat == true;
    final canViewPrinters = user?.canViewPrinterModule == true;
    final canViewItAssets =
        user?.canScanItAssets == true ||
        user?.canScanItSpareParts == true ||
        user?.canScanItInventory == true;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final palette = context.appThemePalette;
    final colors = Theme.of(context).colorScheme;
    final scaffoldBg = colors.surfaceContainerLowest;
    final cardBg = colors.surface;
    final borderCol = colors.outlineVariant.withValues(alpha: 0.48);
    final gutter = ((MediaQuery.sizeOf(context).width - 760) / 2).clamp(
      16.0,
      double.infinity,
    );

    final printersColor = isDark
        ? const Color(0xFF14B8A6)
        : const Color(0xFF0D9488);
    final ticketsColor = isDark
        ? const Color(0xFF8B5CF6)
        : const Color(0xFF6D28D9);

    final avatarLetter = user?.fullName.trim().isNotEmpty == true
        ? user!.fullName.trim().characters.first.toUpperCase()
        : (user?.username.trim().isNotEmpty == true
              ? user!.username.trim().characters.first.toUpperCase()
              : 'U');

    return Scaffold(
      backgroundColor: scaffoldBg,
      appBar: AppBar(
        title: const AppText(
          'مساحة العمل',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            tooltip: AppStrings.current('تحديث البيانات'),
            onPressed: () {
              ref.read(remoteDocumentsControllerProvider.notifier).refresh();
              ref.read(pendingUploadsControllerProvider.notifier).refresh();
              ref.read(announcementsControllerProvider.notifier).refresh();
            },
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            tooltip: AppStrings.current('تبديل الثيم'),
            onPressed: () =>
                ref.read(themeModeControllerProvider.notifier).cycleThemeMode(),
            icon: Icon(switch (themeMode) {
              ThemeMode.dark => Icons.dark_mode_outlined,
              ThemeMode.system => Icons.light_mode_outlined,
              ThemeMode.light => Icons.light_mode_outlined,
            }),
          ),
        ],
      ),
      body: ListView(
        key: const PageStorageKey('workspace-home'),
        padding: EdgeInsets.fromLTRB(gutter, 10, gutter, 26),
        children: [
          // 1. Compact greeting header.
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: AppText(
                    avatarLetter,
                    style: TextStyle(
                      color: colors.onPrimaryContainer,
                      fontWeight: FontWeight.w800,
                      fontSize: 20,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppText(
                      'مرحباً، ${user?.fullName ?? user?.username ?? AppStrings.current('مستخدم النظام')}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 17,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    AppText(
                      [
                        AppStrings.current(
                          isAdmin ? 'مسؤول النظام' : 'حساب موظف',
                        ),
                        if ((user?.branchCode ?? '').isNotEmpty)
                          '${AppStrings.current('فرع')} ${user!.branchCode}',
                      ].join(' · '),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: palette.accent,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // 2. Sync Offline / Progress Banner
          if (syncBanner.isOffline || syncBanner.isSyncing) ...[
            _SyncStatusBanner(state: syncBanner),
            const SizedBox(height: 12),
          ],

          // 3. System Announcements Strip
          _AnnouncementsStrip(announcementsState: announcementsState),

          // 4. Scanner hero: start a scan, or pick up the saved draft.
          _ScanHeroCard(
            draftPagesCount: draftPagesCount,
            onOpen: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const ScannerSessionScreen()),
            ),
          ),
          const SizedBox(height: 22),

          // 5. Documents: one grouped list with live counts.
          const _SectionHeader('مستنداتي'),
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: borderCol),
            ),
            child: Column(
              children: [
                _ActionListTile(
                  title: 'ملفاتي السحابية',
                  subtitle: 'المرفوعة والمشتركة والمجلدات',
                  icon: Icons.cloud_done_rounded,
                  iconColor: const Color(0xFF007AFF),
                  badge: '$cloudFilesCount',
                  showTopDivider: false,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const MyFilesScreen()),
                  ),
                ),
                _ActionListTile(
                  title: 'ملفاتي المحلية',
                  subtitle: 'الممسوحة والمحفوظة بالهاتف',
                  icon: Icons.folder_special_rounded,
                  iconColor: const Color(0xFFF59E0B),
                  badge: '$localFilesCount',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const PendingUploadsScreen(),
                    ),
                  ),
                ),
                _ActionListTile(
                  title: 'إرسال ملف للكمبيوتر أو الطابعة',
                  subtitle: 'أرسل ملفاً من جهازك لسطح المكتب أو اطبعه عن بعد',
                  icon: Icons.desktop_windows_rounded,
                  iconColor: const Color(0xFF0EA5E9),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const MyFilesScreen(
                        launchDesktopSendPickerOnOpen: true,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // 6. Recent documents, newest first.
          if (recentDocs.isNotEmpty) ...[
            const SizedBox(height: 22),
            _SectionHeader(
              'أحدث المستندات',
              actionLabel: 'عرض الكل',
              onAction: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const MyFilesScreen()),
              ),
            ),
            SizedBox(
              height: 148,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: recentDocs.length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (context, index) => _RecentDocumentCard(
                  document: recentDocs[index],
                  cardBg: cardBg,
                  borderCol: borderCol,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const MyFilesScreen()),
                  ),
                ),
              ),
            ),
          ],

          const SizedBox(height: 22),

          // 7. Operations & admin.
          const _SectionHeader('العمليات والإدارة'),
          // 10. Bento Group for Operations & Admin
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: borderCol),
            ),
            child: Column(
              children: [
                if (canManageChat)
                  _ActionListTile(
                    title: 'إدارة الشات والغرف والمجموعات',
                    subtitle:
                        'التحكم في الموظفين، الأقسام، المجموعات، وقنوات البث',
                    icon: Icons.admin_panel_settings_rounded,
                    iconColor: palette.success,
                    showTopDivider: false,
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const ChatAdminManagementScreen(),
                        ),
                      );
                    },
                  ),
                if (canViewPrinters)
                  _ActionListTile(
                    title: 'مراقبة الطابعات والأحبار',
                    subtitle: 'متابعة حالة الطابعات بالفروع واستهلاك الورق',
                    icon: Icons.print_rounded,
                    iconColor: printersColor,
                    showTopDivider: canManageChat,
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const MobilePrinterMonitoringScreen(),
                        ),
                      );
                    },
                  ),
                if (canViewItAssets)
                  _ActionListTile(
                    title: 'ماسح أصول ومخزون IT',
                    subtitle: user?.canManageItInventory == true
                        ? 'مسح QR لعرض الأجهزة أو تسجيل الجرد الفعلي'
                        : 'مسح QR وعرض بيانات الجهاز وسجل حركته',
                    icon: Icons.qr_code_scanner_rounded,
                    iconColor: const Color(0xFF2563EB),
                    showTopDivider: canManageChat || canViewPrinters,
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const MobileItAssetScannerScreen(),
                        ),
                      );
                    },
                  ),
                _ActionListTile(
                  title: 'تذاكر الدعم الفني',
                  subtitle:
                      'متابعة طلبات الصيانة والدعم وحالة التذاكر المفتوحة',
                  icon: Icons.confirmation_number_rounded,
                  iconColor: ticketsColor,
                  showTopDivider:
                      canManageChat || canViewPrinters || canViewItAssets,
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const TicketsScreen()),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionListTile extends StatelessWidget {
  const _ActionListTile({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.iconColor,
    required this.onTap,
    this.showTopDivider = true,
    this.badge,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color iconColor;
  final VoidCallback onTap;
  final bool showTopDivider;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Column(
          children: [
            if (showTopDivider)
              Divider(
                height: 0.5,
                thickness: 0.5,
                indent: 64,
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: iconColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(icon, color: iconColor, size: 21),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AppText(
                          title,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        if (subtitle.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          AppText(
                            subtitle,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontSize: 12,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (badge != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: iconColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        badge!,
                        style: TextStyle(
                          color: iconColor,
                          fontWeight: FontWeight.w800,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: theme.colorScheme.onSurfaceVariant.withValues(
                      alpha: 0.45,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SyncStatusBanner extends StatelessWidget {
  const _SyncStatusBanner({required this.state});

  final SyncBannerState state;

  @override
  Widget build(BuildContext context) {
    final color = state.isOffline
        ? const Color(0xFFB45309)
        : const Color(0xFF166534);
    final icon = state.isOffline ? Icons.cloud_off_rounded : Icons.sync_rounded;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.12 : 0.08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: AppText(
              state.message,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: color,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AnnouncementsStrip extends StatefulWidget {
  const _AnnouncementsStrip({required this.announcementsState});

  final AsyncValue<List<AdminAnnouncement>> announcementsState;

  @override
  State<_AnnouncementsStrip> createState() => _AnnouncementsStripState();
}

class _AnnouncementsStripState extends State<_AnnouncementsStrip> {
  final PageController _pageController = PageController(viewportFraction: 0.93);
  int _currentPage = 0;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Color _toneColor(BuildContext context, String tone) {
    final scheme = Theme.of(context).colorScheme;
    return switch (tone) {
      'success' => const Color(0xFF10B981),
      'warning' => const Color(0xFFF59E0B),
      'critical' => scheme.error,
      _ => scheme.primary,
    };
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return widget.announcementsState.when(
      loading: () => const AnnouncementsSkeletonStrip(),
      error: (_, __) => const SizedBox.shrink(),
      data: (announcements) {
        if (announcements.isEmpty) {
          return const SizedBox.shrink();
        }

        final visible = announcements
            .where((announcement) => announcement.isActive)
            .take(3)
            .toList();
        if (visible.isEmpty) {
          return const SizedBox.shrink();
        }
        return Column(
          children: [
            SizedBox(
              height: 120,
              child: PageView.builder(
                controller: _pageController,
                onPageChanged: (idx) => setState(() => _currentPage = idx),
                itemCount: visible.length,
                itemBuilder: (context, index) {
                  final announcement = visible[index];
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: _toneColor(
                          context,
                          announcement.tone,
                        ).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: _toneColor(
                            context,
                            announcement.tone,
                          ).withValues(alpha: 0.25),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              color: isDark
                                  ? Theme.of(
                                      context,
                                    ).colorScheme.surfaceContainerHigh
                                  : Colors.white,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Icon(
                              announcement.isPinned
                                  ? Icons.push_pin_outlined
                                  : Icons.campaign_outlined,
                              color: _toneColor(context, announcement.tone),
                              size: 20,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                AppText(
                                  announcement.title,
                                  style: Theme.of(context).textTheme.titleMedium
                                      ?.copyWith(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 15,
                                      ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 4),
                                Expanded(
                                  child: AppText(
                                    announcement.message,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(
                                          color: Theme.of(context)
                                              .textTheme
                                              .bodyMedium
                                              ?.color
                                              ?.withValues(alpha: 0.8),
                                          fontSize: 13,
                                          height: 1.4,
                                        ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            if (visible.length > 1)
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(visible.length, (index) {
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      height: 6,
                      width: _currentPage == index ? 16 : 6,
                      decoration: BoxDecoration(
                        color: _currentPage == index
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.onSurfaceVariant
                                  .withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    );
                  }),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title, {this.actionLabel, this.onAction});

  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 4, bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: AppText(
              title,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w900,
                fontSize: 17,
              ),
            ),
          ),
          if (actionLabel != null)
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: AppText(
                actionLabel!,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
        ],
      ),
    );
  }
}

/// The scanner entry: one tap opens the camera session; a saved draft shows
/// as a resume pill inside the same card instead of a separate banner.
class _ScanHeroCard extends StatelessWidget {
  const _ScanHeroCard({required this.draftPagesCount, required this.onOpen});

  final int draftPagesCount;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final hasDraft = draftPagesCount > 0;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onOpen,
        borderRadius: BorderRadius.circular(24),
        child: Ink(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF0A84FF), Color(0xFF1D4ED8)],
              begin: AlignmentDirectional.topStart,
              end: AlignmentDirectional.bottomEnd,
            ),
            borderRadius: BorderRadius.circular(24),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Icon(
                        Icons.document_scanner_rounded,
                        color: Colors.white,
                        size: 28,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const AppText(
                            'الماسح الضوئي',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w900,
                              fontSize: 18,
                            ),
                          ),
                          const SizedBox(height: 3),
                          AppText(
                            'قص تلقائي للحواف وتحسين الصورة وتصدير PDF',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.85),
                              fontSize: 12.5,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: _HeroButton(
                        icon: Icons.camera_alt_rounded,
                        label: hasDraft ? 'مسح جديد' : 'ابدأ المسح الضوئي الآن',
                        filled: !hasDraft,
                        onTap: onOpen,
                      ),
                    ),
                    if (hasDraft) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: _HeroButton(
                          icon: Icons.restore_page_rounded,
                          label: 'المسودة ($draftPagesCount)',
                          filled: true,
                          onTap: onOpen,
                        ),
                      ),
                    ],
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

class _HeroButton extends StatelessWidget {
  const _HeroButton({
    required this.icon,
    required this.label,
    required this.filled,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool filled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const blue = Color(0xFF0A84FF);
    final fg = filled ? blue : Colors.white;
    return Material(
      color: filled ? Colors.white : Colors.white.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 17, color: fg),
              const SizedBox(width: 6),
              Flexible(
                child: AppText(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: fg,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A page-shaped thumbnail card for the "recent documents" strip.
class _RecentDocumentCard extends StatelessWidget {
  const _RecentDocumentCard({
    required this.document,
    required this.cardBg,
    required this.borderCol,
    required this.onTap,
  });

  final RemoteDocument document;
  final Color cardBg;
  final Color borderCol;
  final VoidCallback onTap;

  static String _ago(DateTime date) {
    final d = DateTime.now().difference(date);
    if (d.inMinutes < 60) return '${d.inMinutes.clamp(1, 59)} د';
    if (d.inHours < 24) return '${d.inHours} س';
    if (d.inDays < 7) return '${d.inDays} ي';
    return '${date.day}/${date.month}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isPdf = document.mimeType.contains('pdf');
    final accent = isPdf ? const Color(0xFFEF4444) : const Color(0xFF0A84FF);
    final name = document.originalName.isNotEmpty
        ? document.originalName
        : document.fileName;
    return SizedBox(
      width: 116,
      child: Material(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: borderCol),
            ),
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.09),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Stack(
                      children: [
                        Center(
                          child: Icon(
                            isPdf
                                ? Icons.picture_as_pdf_rounded
                                : Icons.insert_drive_file_rounded,
                            color: accent,
                            size: 30,
                          ),
                        ),
                        PositionedDirectional(
                          top: 5,
                          end: 5,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: accent,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '${document.pageCount} ص',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 12.5,
                  ),
                ),
                Text(
                  _ago(document.createdAt),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
