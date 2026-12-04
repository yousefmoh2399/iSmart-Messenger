import 'package:cached_network_image/cached_network_image.dart';
import 'package:mobile_app/core/localization/app_strings.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:mobile_app/core/localization/app_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../../core/config/app_config.dart';
import '../../../core/settings/user_preferences.dart';
import '../../../core/utils/formatters.dart';
import '../../../shared/models/app_user.dart';
import '../../../shared/providers/providers.dart';
import '../../../shared/widgets/shimmer_skeleton.dart';
import '../../chat/presentation/chat_admin_management_screen.dart';
import '../../chat/presentation/chat_appearance_screen.dart';
import '../../chat/presentation/conversation_screen.dart';
import '../../chat/presentation/favorite_messages_screen.dart';
import '../../chat/presentation/widgets/create_chat_folder_dialog.dart';
import '../../chat/presentation/widgets/instant_clipboard_sync_sheet.dart';
import '../../chat/presentation/widgets/message_reminder_sheet.dart';
import '../../chat/presentation/widgets/quick_replies_sheet.dart';
import '../../files/presentation/my_files_screen.dart';
import '../../it_assets/presentation/mobile_it_asset_scanner_screen.dart';
import '../../printers/presentation/printer_monitoring_screen.dart';
import '../../tickets/presentation/tickets_screen.dart';
import 'active_sessions_screen.dart';
import 'language_settings_screen.dart';
import 'notification_settings_screen.dart';
import 'privacy_policy_screen.dart';
import 'storage_management_screen.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({
    super.key,
    this.isEmbeddedInTab = false,
  });

  final bool isEmbeddedInTab;

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  bool _uploadingAvatar = false;
  late final Future<PackageInfo?> _packageInfo =
      PackageInfo.fromPlatform().then<PackageInfo?>(
        (info) => info,
        onError: (_) => null,
      );

  Future<void> _pickAvatar() async {
    setState(() => _uploadingAvatar = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: false,
        withData: true,
      );
      final picked = result?.files.single;
      if (picked == null) return;

      if (picked.bytes != null && picked.bytes!.isNotEmpty) {
        await ref.read(authControllerProvider.notifier).uploadAvatar(
          picked.path ?? '',
          fileBytes: picked.bytes,
          fileName: picked.name,
        );
      } else if (picked.path != null && picked.path!.isNotEmpty) {
        await ref.read(authControllerProvider.notifier).uploadAvatar(
          picked.path!,
          fileName: picked.name,
        );
      } else {
        return;
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: AppText('تم تحديث الصورة الشخصية بنجاح')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: AppText(error.toString())),
      );
    } finally {
      if (mounted) {
        setState(() => _uploadingAvatar = false);
      }
    }
  }

  Future<void> _showEditProfileModal(BuildContext context, AppUser user) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _EditProfileSheet(user: user),
    );
  }

  Future<void> _showChangePasswordModal(BuildContext context, AppUser user) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ChangePasswordSheet(user: user),
    );
  }

  Future<void> _showStorageDirectoriesSheet(
    BuildContext context,
    UserPreferences preferences,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        final sheetBg = isDark ? const Color(0xFF1C1C1E) : Colors.white;

        return Consumer(
          builder: (context, ref, _) {
            final prefs = ref.watch(userPreferencesControllerProvider).valueOrNull ??
                preferences;

            return Container(
              decoration: BoxDecoration(
                color: sheetBg,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(24)),
              ),
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4.5,
                      decoration: BoxDecoration(
                        color: isDark ? Colors.white24 : Colors.black12,
                        borderRadius: BorderRadius.circular(2.5),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  const AppText(
                    'مجلدات الحفظ والتخزين',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  AppText(
                    'تخصيص أماكن حفظ المستندات والملفات على جهازك',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: isDark ? Colors.white54 : Colors.black54,
                    ),
                  ),
                  const SizedBox(height: 20),

                  // 1. Scan PDF Folder
                  _buildFolderConfigCard(
                    title: 'مجلد حفظ ملفات المسح (PDF)',
                    path: prefs.scanSaveDirectoryPath ??
                        'المسار الافتراضي داخل التطبيق',
                    isCustom: prefs.scanSaveDirectoryPath != null,
                    isDark: isDark,
                    onPick: () async {
                      final selected =
                          await FilePicker.platform.getDirectoryPath(
                        dialogTitle: 'اختر مجلد حفظ ملفات المسح',
                      );
                      if (selected != null && selected.trim().isNotEmpty) {
                        await ref
                            .read(userPreferencesControllerProvider.notifier)
                            .setScanSaveDirectoryPath(selected.trim());
                      }
                    },
                    onReset: () => ref
                        .read(userPreferencesControllerProvider.notifier)
                        .setScanSaveDirectoryPath(null),
                  ),
                  const SizedBox(height: 14),

                  // 2. Storage Attachments Folder
                  _buildFolderConfigCard(
                    title: 'مجلد تخزين المرفقات والصور',
                    path: prefs.localStorageDirectoryPath ??
                        'iSmart Messenger Storage (داخل مساحة التطبيق)',
                    isCustom: prefs.localStorageDirectoryPath != null,
                    isDark: isDark,
                    onPick: () async {
                      final current = prefs.localStorageDirectoryPath;
                      final selected =
                          await FilePicker.platform.getDirectoryPath(
                        dialogTitle: 'اختر مجلد تخزين الصور والمستندات',
                        initialDirectory: current,
                      );
                      if (selected != null && selected.trim().isNotEmpty) {
                        await ref
                            .read(userPreferencesControllerProvider.notifier)
                            .setLocalStorageDirectoryPath(selected.trim());
                      }
                    },
                    onReset: () => ref
                        .read(userPreferencesControllerProvider.notifier)
                        .setLocalStorageDirectoryPath(null),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildFolderConfigCard({
    required String title,
    required String path,
    required bool isCustom,
    required bool isDark,
    required VoidCallback onPick,
    required VoidCallback onReset,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withOpacity(0.05)
            : Colors.black.withOpacity(0.03),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? Colors.white10 : Colors.black.withOpacity(0.06),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppText(
            title,
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 5),
          AppText(
            path,
            style: TextStyle(
              fontSize: 11.5,
              color: isDark ? Colors.white60 : Colors.black54,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              FilledButton.tonal(
                onPressed: onPick,
                style: FilledButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  textStyle: const TextStyle(fontSize: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                child: const AppText('اختيار مجلد'),
              ),
              if (isCustom) ...[
                const SizedBox(width: 8),
                TextButton(
                  onPressed: onReset,
                  style: TextButton.styleFrom(
                    textStyle: const TextStyle(fontSize: 12),
                  ),
                  child: const AppText('استعادة الافتراضي'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _showChangeServerUrlDialog(BuildContext context) async {
    final currentUrl = ref.read(apiBaseUrlControllerProvider).valueOrNull ??
        AppConfig.defaultApiBaseUrl;

    final newUrl = await showDialog<String>(
      context: context,
      builder: (ctx) => _ChangeServerUrlDialog(initialUrl: currentUrl),
    );

    if (!mounted || newUrl == null || newUrl.trim().isEmpty) return;
    final controller = ref.read(apiBaseUrlControllerProvider.notifier);
    if (newUrl == '__reset__') {
      await controller.reset();
    } else {
      final result = await ref.read(serverConnectionControllerProvider.notifier)
          .probe(newUrl);
      if (!mounted) return;
      if (!result.isConnected) {
        ScaffoldMessenger.of(this.context)
            .showSnackBar(SnackBar(content: AppText(result.message)));
        return;
      }
      await controller.save(result.baseUrl);
    }
    if (mounted) ref.invalidate(authControllerProvider);
  }

  Future<void> _openSavedMessagesDirect(String currentUserId) async {
    try {
      final conv = await ref
          .read(chatOverviewControllerProvider.notifier)
          .openOrCreateSavedMessages(currentUserId);
      if (mounted) {
        Navigator.of(context).push(
          ConversationScreen.route(context, conversation: conv,),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: AppText('تعذر فتح الرسائل المحفوظة: $e')),
        );
      }
    }
  }

  Future<void> _confirmLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        return Dialog(
          backgroundColor: isDark ? const Color(0xFF1C1C1E) : Colors.white,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: const Color(0xFFEF4444).withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: const Center(
                      child: Icon(
                        Icons.logout_rounded,
                        color: Color(0xFFEF4444),
                        size: 26,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const AppText(
                    'تسجيل الخروج',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  AppText(
                    'هل أنت متأكد من رغبتك في تسجيل الخروج من هذا الحساب؟',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      color: isDark ? Colors.white60 : const Color(0xFF64748B),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const AppText('إلغاء'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFDC2626),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const AppText('خروج'),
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

    if (confirmed == true && mounted) {
      await ref.read(authControllerProvider.notifier).logout();
    }
  }

  Future<void> _confirmDeleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        return Dialog(
          backgroundColor: isDark ? const Color(0xFF1C1C1E) : Colors.white,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: const Color(0xFFDC2626).withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: const Center(
                      child: Icon(
                        CupertinoIcons.trash,
                        color: Color(0xFFDC2626),
                        size: 26,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const AppText(
                    'حذف الحساب نهائيًا',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 8),
                  AppText(
                    'هل أنت متأكد من رغبتك في حذف حسابك نهائيًا؟\nسيتم حذف جميع محادثاتك ورسائلك ومستنداتك بشكل لا يمكن استرجاعه، وسيتم إنهاء تسجيل الدخول فوراً.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: isDark ? Colors.white70 : const Color(0xFF64748B),
                    ),
                  ),
                  const SizedBox(height: 22),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const AppText('إلغاء'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFDC2626),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const AppText('حذف نهائي'),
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

    if (confirmed == true && mounted) {
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => const PopScope(
          canPop: false,
          child: Center(
            child: Card(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(strokeWidth: 2.5),
                    SizedBox(width: 16),
                    AppText('جاري حذف الحساب...'),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      try {
        await ref.read(authControllerProvider.notifier).deleteAccount();
        if (mounted && Navigator.canPop(context)) {
          Navigator.pop(context);
        }
      } catch (e) {
        if (mounted && Navigator.canPop(context)) {
          Navigator.pop(context);
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: AppText('تعذر حذف الحساب: $e'),
              backgroundColor: const Color(0xFFDC2626),
            ),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authControllerProvider);
    final userPreferencesState = ref.watch(userPreferencesControllerProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = Theme.of(context).colorScheme;
    final scaffoldBg = colors.surfaceContainerLowest;

    final content = authState.when(
      loading: () => ListView(
        padding: const EdgeInsets.all(16),
        children: const [
          ShimmerSkeleton(height: 160, borderRadius: 24),
          SizedBox(height: 16),
          ShimmerSkeleton(height: 180, borderRadius: 20),
          SizedBox(height: 16),
          ShimmerSkeleton(height: 200, borderRadius: 20),
        ],
      ),
      error: (error, _) => Center(child: AppText(error.toString())),
      data: (user) {
        if (user == null) {
          return const Center(child: AppText('لا توجد بيانات للمستخدم'));
        }

        final preferences =
            userPreferencesState.valueOrNull ?? UserPreferences.defaults();

        final cardColor = colors.surface;
        final dividerColor = colors.outlineVariant.withValues(alpha: 0.55);

        final canAdmin =
            user.can('canCreateUsers') == true ||
            user.can('canCreateDepartments') == true ||
            user.role == 'admin';
        final canPrinters =
            user.canViewPrinterModule == true || user.role == 'admin';
        final canItAssets =
            user.canScanItAssets == true ||
            user.canScanItSpareParts == true ||
            user.canScanItInventory == true ||
            user.role == 'admin';

        final gutter = ((MediaQuery.sizeOf(context).width - 640) / 2)
            .clamp(16.0, double.infinity);
        return ListView(
          key: const PageStorageKey('profile-settings'),
          padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 24),
          children: [
            if (widget.isEmbeddedInTab) ...[
              AppText(
                context.tr('الإعدادات'),
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
            ],
            // ── Top Apple Hero Card ──────────────────────────────────────────
            _buildProfileHeroCard(user),
            const SizedBox(height: 18),

            _buildAppleGroup(
              heading: 'اللغة',
              sectionIcon: CupertinoIcons.globe,
              cardColor: cardColor,
              dividerColor: dividerColor,
              children: [
                _AppleTile(
                  icon: CupertinoIcons.globe,
                  iconColor: const Color(0xFF007AFF),
                  label: 'لغة التطبيق',
                  subtitle: 'العربية · English',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const LanguageSettingsScreen(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),

            // ── Group 3: Notifications ───────────────────────────────────────
            _buildAppleGroup(
              heading: 'الإشعارات والتنبيهات',
              sectionIcon: CupertinoIcons.bell,
              cardColor: cardColor,
              dividerColor: dividerColor,
              children: [
                _AppleTile(
                  icon: CupertinoIcons.bell_fill,
                  iconColor: const Color(0xFFFF3B30),
                  label: 'إعدادات الإشعارات والتنبيهات',
                  subtitle:
                      'نغمات الرسائل، الاهتزاز، وتجميع المحادثات كواتساب',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const NotificationSettingsScreen(),
                      ),
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 18),

            // ── Group 1: Appearance & Display ────────────────────────────────
            _buildAppleGroup(
              heading: 'المظهر والعرض',
              sectionIcon: CupertinoIcons.paintbrush,
              cardColor: cardColor,
              dividerColor: dividerColor,
              children: [
                _AppleTile(
                  icon: isDark
                      ? CupertinoIcons.moon_fill
                      : CupertinoIcons.sun_max_fill,
                  iconColor: const Color(0xFFFF9500),
                  label: 'الوضع الداكن',
                  subtitle: isDark
                      ? 'الوضع الليلي مفعّل حالياً'
                      : 'الوضع النهاري مفعّل حالياً',
                  trailing: CupertinoSwitch(
                    value: isDark,
                    activeTrackColor: const Color(0xFF007AFF),
                    onChanged: (val) {
                      ref
                          .read(themeModeControllerProvider.notifier)
                          .setThemeMode(
                            val ? ThemeMode.dark : ThemeMode.light,
                          );
                    },
                  ),
                  onTap: () {
                    ref
                        .read(themeModeControllerProvider.notifier)
                        .setThemeMode(
                          isDark ? ThemeMode.light : ThemeMode.dark,
                        );
                  },
                ),
                _AppleTile(
                  icon: CupertinoIcons.paintbrush_fill,
                  iconColor: const Color(0xFFAF52DE),
                  label: 'مظهر وألوان المحادثات',
                  subtitle: 'تخصيص الألوان والخلفيات',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const ChatAppearanceScreen(),
                      ),
                    );
                  },
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Divider(height: 1, thickness: 0.5),
                      const SizedBox(height: 10),
                      AppText(
                        'سمات سريعة',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: isDark ? Colors.white70 : Colors.black87,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 68,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          children:
                              [
                                (
                                  id: 'festive_winter',
                                  title: 'رأس السنة والجليد ❄️',
                                  badge: 'ثلج على الحواف',
                                  wpId: 'wp_winter_snow',
                                  color: const Color(0xFF0284C7),
                                ),
                                (
                                  id: 'festive_halloween',
                                  title: 'هالوين الاحتفالي 🎃',
                                  badge: 'يقطين متوهج',
                                  wpId: 'wp_halloween',
                                  color: const Color(0xFFEA580C),
                                ),
                                (
                                  id: 'telegram_night',
                                  title: 'ليل تلجرام ✈️',
                                  badge: 'كحلي ليلي',
                                  wpId: 'tg_night',
                                  color: const Color(0xFF2AABEE),
                                ),
                                (
                                  id: 'whatsapp',
                                  title: 'واتساب الرسمي 💬',
                                  badge: 'كلاسيكي',
                                  wpId: 'wa_classic',
                                  color: const Color(0xFF00A884),
                                ),
                                (
                                  id: 'sage_harmony',
                                  title: 'راحة العين 👁️',
                                  badge: 'Zero Blue',
                                  wpId: 'grad_eye_comfort',
                                  color: const Color(0xFF5F8D76),
                                ),
                              ].map((t) {
                                final chatPrefs = user.chatPreferences;
                                final isSelected =
                                    chatPrefs.themeId == t.id;

                                return Padding(
                                  padding: const EdgeInsets.only(left: 8),
                                  child: InkWell(
                                    onTap: () async {
                                      HapticFeedback.lightImpact();
                                      final next = chatPrefs.copyWith(
                                        themeId: t.id,
                                        wallpaperId: t.wpId,
                                      );
                                      await ref
                                          .read(
                                            authControllerProvider.notifier,
                                          )
                                          .updateChatPreferences(next);
                                      if (context.mounted) {
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          SnackBar(
                                            content: AppText(
                                              'تم تفعيل ${t.title} بنجاح!',
                                            ),
                                            behavior:
                                                SnackBarBehavior.floating,
                                            duration: const Duration(
                                              seconds: 2,
                                            ),
                                          ),
                                        );
                                      }
                                    },
                                    borderRadius: BorderRadius.circular(14),
                                    child: Container(
                                      width: 145,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isSelected
                                            ? t.color.withValues(
                                                alpha: isDark ? 0.22 : 0.12,
                                              )
                                            : (isDark
                                                  ? const Color(0xFF26262A)
                                                  : const Color(
                                                      0xFFF2F2F7,
                                                    )),
                                        borderRadius: BorderRadius.circular(
                                          14,
                                        ),
                                        border: Border.all(
                                          color: isSelected
                                              ? t.color
                                              : (isDark
                                                    ? Colors.white
                                                          .withValues(
                                                            alpha: 0.08,
                                                          )
                                                    : Colors.black
                                                          .withValues(
                                                            alpha: 0.06,
                                                          )),
                                          width: isSelected ? 1.8 : 0.8,
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Row(
                                            children: [
                                              Container(
                                                width: 10,
                                                height: 10,
                                                decoration: BoxDecoration(
                                                  color: t.color,
                                                  shape: BoxShape.circle,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Expanded(
                                                child: AppText(
                                                  t.title,
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    fontWeight: isSelected
                                                        ? FontWeight.w800
                                                        : FontWeight.w600,
                                                    color: isDark
                                                        ? Colors.white
                                                        : Colors.black87,
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ),
                                              if (isSelected)
                                                Icon(
                                                  CupertinoIcons
                                                      .checkmark_alt_circle_fill,
                                                  size: 14,
                                                  color: t.color,
                                                ),
                                            ],
                                          ),
                                          const SizedBox(height: 4),
                                          AppText(
                                            t.badge,
                                            style: TextStyle(
                                              fontSize: 10,
                                              color: isDark
                                                  ? Colors.white60
                                                  : Colors.black54,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              }).toList(),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),

            // ── Group 2: Chat & Messaging ────────────────────────────────────
            _buildAppleGroup(
              heading: 'المحادثات والتواصل',
              sectionIcon: CupertinoIcons.chat_bubble_2,
              cardColor: cardColor,
              dividerColor: dividerColor,
              children: [
                _AppleTile(
                  icon: CupertinoIcons.return_icon,
                  iconColor: const Color(0xFF34C759),
                  label: 'زر Enter يرسل الرسالة',
                  subtitle:
                      'عند التعطيل، يفتح Enter سطراً جديداً والإرسال عبر زر السهم',
                  trailing: CupertinoSwitch(
                    value: preferences.enterSendsMessage,
                    activeTrackColor: const Color(0xFF34C759),
                    onChanged: (val) {
                      ref
                          .read(userPreferencesControllerProvider.notifier)
                          .setEnterSendsMessage(val);
                    },
                  ),
                  onTap: () {
                    ref
                        .read(userPreferencesControllerProvider.notifier)
                        .setEnterSendsMessage(
                          !preferences.enterSendsMessage,
                        );
                  },
                ),
                _AppleTile(
                  icon: CupertinoIcons.bookmark_fill,
                  iconColor: const Color(0xFF5856D6),
                  label: 'الرسائل المحفوظة (الملاحظات الذاتية)',
                  subtitle:
                      'مساحتك السحابية لحفظ الملاحظات، الروابط، والمستندات',
                  onTap: () => _openSavedMessagesDirect(user.id),
                ),
                _AppleTile(
                  icon: CupertinoIcons.star_fill,
                  iconColor: const Color(0xFFFFCC00),
                  label: 'الرسائل المفضلة',
                  subtitle: 'الرسائل المحفوظة للرجوع السريع إليها',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const FavoriteMessagesScreen(),
                      ),
                    );
                  },
                ),
                _AppleTile(
                  icon: CupertinoIcons.bolt_horizontal_circle_fill,
                  iconColor: const Color(0xFF007AFF),
                  label: 'الردود السريعة والقوالب الجاهزة (/)',
                  subtitle:
                      'إضافة وتخصيص ردودك الجاهزة التي تظهر عند كتابة / في الشات',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            const QuickRepliesManagementScreen(),
                      ),
                    );
                  },
                ),
                _AppleTile(
                  icon: CupertinoIcons.alarm_fill,
                  iconColor: const Color(0xFFFF9500),
                  label: 'تذكيرات الرسائل',
                  subtitle:
                      'استعراض وإدارة تذكيرات المهام والرسائل المجدولة للتنبيه',
                  onTap: () {
                    showModalBottomSheet(
                      context: context,
                      isScrollControlled: true,
                      backgroundColor: Colors.transparent,
                      builder: (_) => MessageRemindersSheet(
                        onJumpToMessage: (reminder) {
                          final overview = ref
                              .read(chatOverviewControllerProvider)
                              .valueOrNull;
                          final conv = overview?.conversations
                              .where((c) => c.id == reminder.conversationId)
                              .firstOrNull;
                          if (conv != null && mounted) {
                            Navigator.of(context).push(
                              ConversationScreen.route(context, conversation: conv,
                                  initialMessageId: reminder.messageId,),
                            );
                          }
                        },
                      ),
                    );
                  },
                ),
                _AppleTile(
                  icon: CupertinoIcons.folder_badge_plus,
                  iconColor: const Color(0xFF007AFF),
                  label: 'مجلدات وتصنيفات الشات',
                  subtitle: 'إنشاء مجلدات مخصصة لفرز محادثاتك',
                  onTap: () async {
                    final overview = ref
                        .read(chatOverviewControllerProvider)
                        .valueOrNull;
                    await showCreateOrEditChatFolderDialog(
                      context,
                      availableConversations:
                          overview?.conversations ?? const [],
                      currentUserId: user.id,
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 18),

            // ── Group 4: Storage & Files ─────────────────────────────────────
            _buildAppleGroup(
              heading: 'التخزين والملفات والذاكرة',
              sectionIcon: CupertinoIcons.folder,
              cardColor: cardColor,
              dividerColor: dividerColor,
              children: [
                _AppleTile(
                  icon: CupertinoIcons.circle_grid_hex_fill,
                  iconColor: const Color(0xFF34C759),
                  label: 'إدارة مساحة التخزين والكاش',
                  subtitle:
                      'تفريغ الذاكرة المؤقتة وتسريع الهاتف دون حذف المحادثات',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const StorageManagementScreen(),
                      ),
                    );
                  },
                ),
                _AppleTile(
                  icon: CupertinoIcons.doc_checkmark_fill,
                  iconColor: const Color(0xFF007AFF),
                  label: 'حفظ تلقائي للمستندات بعد المسح',
                  subtitle: 'تسمية وحفظ ملفات الـ PDF تلقائياً بعد المسح',
                  trailing: CupertinoSwitch(
                    value: preferences.autoSaveAfterScan,
                    activeTrackColor: const Color(0xFF007AFF),
                    onChanged: (val) {
                      ref
                          .read(userPreferencesControllerProvider.notifier)
                          .setAutoSaveAfterScan(val);
                    },
                  ),
                  onTap: () {
                    ref
                        .read(userPreferencesControllerProvider.notifier)
                        .setAutoSaveAfterScan(
                          !preferences.autoSaveAfterScan,
                        );
                  },
                ),
                _AppleTile(
                  icon: CupertinoIcons.folder_fill,
                  iconColor: const Color(0xFFFF9500),
                  label: 'مجلدات الحفظ والتخزين',
                  subtitle: 'تخصيص مسار حفظ مستندات PDF والمرفقات',
                  onTap: () =>
                      _showStorageDirectoriesSheet(context, preferences),
                ),
              ],
            ),
            const SizedBox(height: 18),

            // ── Group 5: Productivity & Cloud ────────────────────────────────
            _buildAppleGroup(
              heading: 'الملفات والإنتاجية',
              sectionIcon: CupertinoIcons.doc_text,
              cardColor: cardColor,
              dividerColor: dividerColor,
              children: [
                _AppleTile(
                  icon: CupertinoIcons.cloud_fill,
                  iconColor: const Color(0xFF007AFF),
                  label: 'ملفاتي ومستنداتي السحابية',
                  subtitle:
                      'استعراض وإدارة كافة الملفات والمستندات المرفوعة',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const MyFilesScreen(),
                      ),
                    );
                  },
                ),
                _AppleTile(
                  icon: CupertinoIcons.doc_on_clipboard_fill,
                  iconColor: const Color(0xFF00C7BE),
                  label: 'الحافظة المشتركة الفورية (Clipboard Sync)',
                  subtitle:
                      'نسخ النصوص والروابط والأكواد فوراً بين الموبايل والكمبيوتر',
                  onTap: () => showInstantClipboardSyncSheet(context, ref),
                ),
                _AppleTile(
                  icon: CupertinoIcons.device_laptop,
                  iconColor: const Color(0xFF5856D6),
                  label: 'إرسال ملف إلى الكمبيوتر',
                  subtitle: 'نقل سريع ومباشر للكمبيوتر عبر الشبكة',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const MyFilesScreen(
                          launchDesktopSendPickerOnOpen: true,
                        ),
                      ),
                    );
                  },
                ),
                _AppleTile(
                  icon: CupertinoIcons.headphones,
                  iconColor: const Color(0xFFFF2D55),
                  label: 'تذاكر الدعم والشكاوى',
                  subtitle: 'إرسال ومتابعة بلاغات IT والمقترحات',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const TicketsScreen(),
                      ),
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 18),

            // ── Group 6: Admin & System Tools (if permitted) ─────────────────
            if (canAdmin || canPrinters || canItAssets) ...[
              _buildAppleGroup(
                heading: 'الأدوات الإدارية والشبكة',
                sectionIcon: CupertinoIcons.gear,
                cardColor: cardColor,
                dividerColor: dividerColor,
                children: [
                  if (canAdmin)
                    _AppleTile(
                      icon: CupertinoIcons.shield_fill,
                      iconColor: const Color(0xFF34C759),
                      label: 'لوحة إدارة الشات والمستخدمين',
                      subtitle: 'إدارة المستخدمين والأقسام وسجلات النظام',
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) =>
                                const ChatAdminManagementScreen(),
                          ),
                        );
                      },
                    ),
                  if (canPrinters)
                    _AppleTile(
                      icon: CupertinoIcons.printer_fill,
                      iconColor: const Color(0xFF007AFF),
                      label: 'مراقبة أسطول الطابعات',
                      subtitle: 'فحص الطابعات والعدادات ومستويات الأحبار',
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) =>
                                const MobilePrinterMonitoringScreen(),
                          ),
                        );
                      },
                    ),
                  if (canItAssets)
                    _AppleTile(
                      icon: CupertinoIcons.barcode_viewfinder,
                      iconColor: const Color(0xFF00C7BE),
                      label: 'ماسح أصول IT والمخزون',
                      subtitle:
                          'جرد العتاد وقطع الغيار بالكاميرا والباركود',
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) =>
                                const MobileItAssetScannerScreen(),
                          ),
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: 18),
            ],

            // ── Group 7: About & Legal ───────────────────────────────────────
            _buildAppleGroup(
              heading: 'عن المنظومة والأمان',
              sectionIcon: CupertinoIcons.lock_shield,
              cardColor: cardColor,
              dividerColor: dividerColor,
              children: [
                _AppleTile(
                  icon: CupertinoIcons.device_laptop,
                  iconColor: const Color(0xFF34C759),
                  label: 'الأجهزة المتصلة والجلسات النشطة',
                  subtitle:
                      'عرض الأجهزة المسجل الدخول منها وإنهاء الجلسات الأخرى',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const ActiveSessionsScreen(),
                      ),
                    );
                  },
                ),
                _AppleTile(
                  icon: CupertinoIcons.link,
                  iconColor: const Color(0xFF5856D6),
                  label: 'إعدادات الاتصال بالخادم',
                  subtitle: 'تعديل عنوان ورابط API الرئيسي',
                  onTap: () => _showChangeServerUrlDialog(context),
                ),
                _AppleTile(
                  icon: CupertinoIcons.lock_shield_fill,
                  iconColor: const Color(0xFF007AFF),
                  label: 'سياسة الخصوصية وأمان البيانات',
                  subtitle: 'Privacy Policy & Data Protection',
                  onTap: () {
                    Navigator.of(context).push(
                      CupertinoPageRoute(
                        builder: (_) => const PrivacyPolicyScreen(),
                      ),
                    );
                  },
                ),
                _AppleTile(
                  icon: CupertinoIcons.info_circle_fill,
                  iconColor: const Color(0xFF8E8E93),
                  label: 'إصدار التطبيق',
                  subtitle: 'iSmart Workplace Messenger',
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white12
                          : const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: FutureBuilder<PackageInfo?>(
                      future: _packageInfo,
                      builder: (context, snapshot) => AppText(
                        snapshot.data?.version ?? '—',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 22),

            // ── Group 8: Account Actions (Logout & Delete Account) ────────────
            _buildAppleGroup(
              cardColor: cardColor,
              dividerColor: dividerColor,
              children: [
                _AppleTile(
                  icon: CupertinoIcons.square_arrow_right,
                  iconColor: const Color(0xFFFF3B30),
                  label: 'تسجيل الخروج',
                  subtitle: 'إنهاء الجلسة والخروج من الحساب الحالي',
                  isDestructive: true,
                  onTap: _confirmLogout,
                ),
                _AppleTile(
                  icon: CupertinoIcons.trash,
                  iconColor: const Color(0xFFDC2626),
                  label: 'حذف الحساب نهائيًا',
                  subtitle:
                      'مسح الحساب وجميع البيانات والمحادثات المرتبطة به',
                  isDestructive: true,
                  onTap: _confirmDeleteAccount,
                ),
              ],
            ),
          ],
        );
      },
    );

    if (widget.isEmbeddedInTab) {
      return ColoredBox(color: scaffoldBg, child: content);
    }

    return Scaffold(
      backgroundColor: scaffoldBg,
      appBar: AppBar(
        title: const AppText(
          'الملف الشخصي والإعدادات',
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 17.5),
        ),
        backgroundColor: scaffoldBg,
        scrolledUnderElevation: 0,
        centerTitle: true,
        leading: Navigator.canPop(context)
            ? IconButton(
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                tooltip: AppStrings.current('رجوع'),
                onPressed: () => Navigator.of(context).pop(),
              )
            : null,
      ),
      body: content,
    );
  }

  // ── Profile Hero Card ──────────────────────────────────────────────────────

  Widget _buildProfileHeroCard(AppUser user) {
    final colors = Theme.of(context).colorScheme;
    final name = user.fullName.isEmpty ? user.username : user.fullName;
    final avatar = user.avatarUrl;
    final cardColor = colors.surface;
    return _buildAppleGroup(
      cardColor: cardColor,
      dividerColor: colors.outlineVariant,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Semantics(
                label: context.tr('تغيير صورة الحساب'),
                button: true,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: _uploadingAvatar ? null : _pickAvatar,
                  child: Stack(
                    alignment: AlignmentDirectional.bottomEnd,
                    children: [
                      SizedBox.square(
                        dimension: 64,
                        child: ClipOval(
                          child: ColoredBox(
                            color: colors.primaryContainer,
                            child: avatar == null || avatar.isEmpty
                                ? _buildInitialLetter(name)
                                : CachedNetworkImage(
                                    imageUrl: avatar,
                                    fit: BoxFit.cover,
                                    placeholder: (_, __) =>
                                        _buildInitialLetter(name),
                                    errorWidget: (_, __, ___) =>
                                        _buildInitialLetter(name),
                                  ),
                          ),
                        ),
                      ),
                      Container(
                        width: 25,
                        height: 25,
                        decoration: BoxDecoration(
                          color: colors.primary,
                          shape: BoxShape.circle,
                          border: Border.all(color: cardColor, width: 2),
                        ),
                        alignment: Alignment.center,
                        child: _uploadingAvatar
                            ? SizedBox.square(
                                dimension: 11,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: colors.onPrimary,
                                ),
                              )
                            : Icon(
                                CupertinoIcons.camera_fill,
                                size: 12,
                                color: colors.onPrimary,
                              ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppText(
                      name,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (user.jobTitle.isNotEmpty)
                      AppText(
                        user.jobTitle,
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                    Wrap(
                      spacing: 10,
                      children: [
                        AppText(
                          context.tr(
                            user.role == 'admin' ? 'مسؤول نظام' : 'حساب موظف',
                          ),
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        if (user.branchCode.isNotEmpty)
                          AppText(
                            context.tr('فرع ${user.branchCode}'),
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    AppText(
                      context.tr(
                        user.presenceStatus == 'online'
                          ? 'متصل الآن'
                          : user.lastSeen != null
                          ? 'آخر ظهور ${formatEgyptDateTime(user.lastSeen!)}'
                          : 'غير متصل',
                      ),
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    InkWell(
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: user.username));
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: AppText(context.tr('تم نسخ اسم المستخدم')),
                          ),
                        );
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: AppText(
                          user.username,
                          style: TextStyle(color: colors.primary),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        _AppleTile(
          icon: CupertinoIcons.pencil,
          iconColor: colors.primary,
          label: 'تعديل البيانات',
          onTap: () => _showEditProfileModal(context, user),
        ),
        _AppleTile(
          icon: CupertinoIcons.lock,
          iconColor: colors.primary,
          label: 'كلمة المرور',
          onTap: () => _showChangePasswordModal(context, user),
        ),
      ],
    );
  }

  Widget _buildInitialLetter(String name) {
    final letter = name.trim().isNotEmpty
        ? name.trim().characters.first.toUpperCase()
        : 'U';
    return Center(
      child: AppText(
        letter,
        style: const TextStyle(
          fontSize: 32,
          fontWeight: FontWeight.w900,
          color: Color(0xFF007AFF),
        ),
      ),
    );
  }

  Widget _buildAppleGroup({
    required Color cardColor,
    required Color dividerColor,
    required List<Widget> children,
    String? heading,
    IconData? sectionIcon,
  }) {
    final rows = Container(
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: List.generate(children.length, (index) {
          if (index == children.length - 1) return children[index];
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              children[index],
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 62),
                child: Divider(
                  height: 0.5,
                  thickness: 0.5,
                  color: dividerColor,
                ),
              ),
            ],
          );
        }),
      ),
    );
    if (heading == null) return rows;
    return Material(
      color: cardColor,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: PageStorageKey(heading),
        leading: Icon(sectionIcon, color: Theme.of(context).colorScheme.primary),
        title: AppText(heading, style: const TextStyle(fontWeight: FontWeight.w700)),
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 16),
        children: [rows],
      ),
    );
  }
}

// ── Apple Menu Tile Widget ───────────────────────────────────────────────────

class _AppleTile extends StatelessWidget {
  const _AppleTile({
    required this.icon,
    required this.iconColor,
    required this.label,
    this.subtitle,
    this.trailing,
    this.isDestructive = false,
    this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String label;
  final String? subtitle;
  final Widget? trailing;
  final bool isDestructive;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDestructive
        ? const Color(0xFFFF3B30)
        : (isDark ? Colors.white : const Color(0xFF0F172A));
    final subtitleColor = Theme.of(context).colorScheme.onSurfaceVariant;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: isDestructive
                      ? const Color(0xFFFF3B30).withOpacity(0.12)
                      : iconColor,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Center(
                  child: Icon(
                    icon,
                    color: isDestructive
                        ? const Color(0xFFFF3B30)
                        : Colors.white,
                    size: 19,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppText(
                      context.tr(label),
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: textColor,
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      AppText(
                        context.tr(subtitle!),
                        style: TextStyle(fontSize: 12.5, color: subtitleColor),
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null)
                trailing!
              else if (onTap != null)
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 13,
                  color: isDark ? Colors.white24 : const Color(0xFFB0B0B8),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EditProfileSheet extends ConsumerStatefulWidget {
  const _EditProfileSheet({required this.user});

  final AppUser user;

  @override
  ConsumerState<_EditProfileSheet> createState() => _EditProfileSheetState();
}

class _EditProfileSheetState extends ConsumerState<_EditProfileSheet> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _jobCtrl;
  final _formKey = GlobalKey<FormState>();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.user.fullName);
    _jobCtrl = TextEditingController(text: widget.user.jobTitle);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _jobCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sheetBg = isDark ? const Color(0xFF1C1C1E) : Colors.white;

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: sheetBg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4.5,
                  decoration: BoxDecoration(
                    color: isDark ? Colors.white24 : Colors.black12,
                    borderRadius: BorderRadius.circular(2.5),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              AppText(
                context.tr('تعديل البيانات الشخصية'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 18),
              TextFormField(
                controller: _nameCtrl,
                decoration: InputDecoration(
                  labelText: context.tr(AppStrings.current('الاسم الكامل')),
                  hintText: context.tr(AppStrings.current('أدخل اسمك المعروض للزملاء')),
                  prefixIcon: const Icon(Icons.person_rounded, size: 20),
                  filled: true,
                  fillColor: isDark
                      ? Colors.white.withOpacity(0.06)
                      : Colors.black.withOpacity(0.04),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
                validator: (v) => (v == null || v.trim().length < 2)
                    ? context.tr('الاسم الكامل مطلوب')
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _jobCtrl,
                decoration: InputDecoration(
                  labelText: context.tr(AppStrings.current('المسمى الوظيفي')),
                  hintText: context.tr(AppStrings.current('مثال: مهندس برمجيات، محاسب، مدير فرع...')),
                  prefixIcon: const Icon(Icons.work_outline_rounded, size: 20),
                  filled: true,
                  fillColor: isDark
                      ? Colors.white.withOpacity(0.06)
                      : Colors.black.withOpacity(0.04),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _saving
                    ? null
                    : () async {
                        if (!_formKey.currentState!.validate()) return;
                        setState(() => _saving = true);
                        final navigator = Navigator.of(context);
                        final messenger = ScaffoldMessenger.of(context);
                        final successMessage = context.tr('تم حفظ البيانات بنجاح');
                        try {
                          await ref
                              .read(authControllerProvider.notifier)
                              .updateProfile(
                                fullName: _nameCtrl.text.trim(),
                                jobTitle: _jobCtrl.text.trim(),
                              );
                          if (mounted) {
                            navigator.pop();
                            messenger.showSnackBar(
                              SnackBar(
                                content: AppText(successMessage),
                              ),
                            );
                          }
                        } catch (e) {
                          if (mounted) {
                            setState(() => _saving = false);
                            messenger.showSnackBar(
                              SnackBar(content: AppText('تعذر الحفظ: $e')),
                            );
                          }
                        }
                      },
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF007AFF),
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : AppText(
                        context.tr('حفظ التعديلات'),
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w700),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChangePasswordSheet extends ConsumerStatefulWidget {
  const _ChangePasswordSheet({required this.user});

  final AppUser user;

  @override
  ConsumerState<_ChangePasswordSheet> createState() =>
      _ChangePasswordSheetState();
}

class _ChangePasswordSheetState extends ConsumerState<_ChangePasswordSheet> {
  late final TextEditingController _pwdCtrl;
  late final TextEditingController _confirmCtrl;
  final _formKey = GlobalKey<FormState>();
  bool _obscure = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _pwdCtrl = TextEditingController();
    _confirmCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _pwdCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sheetBg = isDark ? const Color(0xFF1C1C1E) : Colors.white;

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: sheetBg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4.5,
                  decoration: BoxDecoration(
                    color: isDark ? Colors.white24 : Colors.black12,
                    borderRadius: BorderRadius.circular(2.5),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              AppText(
                context.tr('تغيير كلمة المرور'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              AppText(
                context.tr('أدخل كلمة مرور قوية جديدة لتأمين حسابك'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: isDark ? Colors.white54 : Colors.black54,
                ),
              ),
              const SizedBox(height: 18),
              TextFormField(
                controller: _pwdCtrl,
                obscureText: _obscure,
                decoration: InputDecoration(
                  labelText: context.tr(AppStrings.current('كلمة المرور الجديدة')),
                  prefixIcon: const Icon(Icons.lock_outline_rounded, size: 20),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: 19,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                  filled: true,
                  fillColor: isDark
                      ? Colors.white.withOpacity(0.06)
                      : Colors.black.withOpacity(0.04),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
                validator: (v) {
                  if (v == null || v.trim().length < 6) {
                    return context.tr('يجب أن تكون كلمة المرور 6 أحرف على الأقل');
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _confirmCtrl,
                obscureText: _obscure,
                decoration: InputDecoration(
                  labelText: context.tr(AppStrings.current('تأكيد كلمة المرور')),
                  prefixIcon: const Icon(Icons.lock_reset_rounded, size: 20),
                  filled: true,
                  fillColor: isDark
                      ? Colors.white.withOpacity(0.06)
                      : Colors.black.withOpacity(0.04),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
                validator: (v) {
                  if (v != _pwdCtrl.text) {
                    return context.tr('كلمات المرور غير متطابقة');
                  }
                  return null;
                },
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _saving
                    ? null
                    : () async {
                        if (!_formKey.currentState!.validate()) return;
                        setState(() => _saving = true);
                        final navigator = Navigator.of(context);
                        final messenger = ScaffoldMessenger.of(context);
                        final successMessage =
                            context.tr('تم تحديث كلمة المرور بنجاح');
                        try {
                          await ref
                              .read(authControllerProvider.notifier)
                              .updateProfile(
                                fullName: widget.user.fullName,
                                password: _pwdCtrl.text.trim(),
                              );
                          if (mounted) {
                            navigator.pop();
                            messenger.showSnackBar(
                              SnackBar(
                                content: AppText(successMessage),
                              ),
                            );
                          }
                        } catch (e) {
                          if (mounted) {
                            setState(() => _saving = false);
                            messenger.showSnackBar(
                              SnackBar(content: AppText('تعذر التحديث: $e')),
                            );
                          }
                        }
                      },
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF007AFF),
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : AppText(
                        context.tr('تأكيد وتغيير كلمة المرور'),
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w700),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChangeServerUrlDialog extends StatefulWidget {
  const _ChangeServerUrlDialog({required this.initialUrl});

  final String initialUrl;

  @override
  State<_ChangeServerUrlDialog> createState() => _ChangeServerUrlDialogState();
}

class _ChangeServerUrlDialogState extends State<_ChangeServerUrlDialog> {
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AlertDialog(
      backgroundColor: isDark ? const Color(0xFF1C1C1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: AppText(
        context.tr('تغيير رابط الخادم (API Base URL)'),
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
      content: TextField(
        controller: _controller,
        autofocus: true,
        style: const TextStyle(fontSize: 14),
        decoration: InputDecoration(
          labelText: context.tr(AppStrings.current('عنوان الخادم')),
          hintText: 'http://192.168.1.10:5000',
          filled: true,
          fillColor: isDark
              ? const Color(0xFF2C2C2E)
              : const Color(0xFFF2F2F7),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop('__reset__'),
          child: AppText(context.tr('الافتراضي')),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: AppText(context.tr('إلغاء')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: AppText(context.tr('حفظ')),
        ),
      ],
    );
  }
}
