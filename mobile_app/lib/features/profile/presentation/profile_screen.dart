import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:mobile_app/core/localization/app_strings.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:mobile_app/core/localization/app_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/config/app_config.dart';
import '../../../core/settings/user_preferences.dart';
import '../../../core/utils/formatters.dart';
import '../../../shared/models/app_user.dart';
import '../../../shared/providers/providers.dart';
import '../../../shared/widgets/shimmer_skeleton.dart';
import '../../chat/presentation/chat_admin_management_screen.dart';
import '../../chat/presentation/chat_appearance.dart';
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
  final _settingsSearchController = TextEditingController();
  final _settingsSearchFocus = FocusNode();
  List<String> _settingsSearchTerms = const [];

  bool get _isSearchingSettings => _settingsSearchTerms.isNotEmpty;

  @override
  void dispose() {
    _settingsSearchController.dispose();
    _settingsSearchFocus.dispose();
    super.dispose();
  }

  void _updateSettingsSearch(String value) {
    final terms = _normalizeSettingsSearch(value)
        .split(_settingsSearchWhitespace)
        .where((word) => word.isNotEmpty)
        .toList();
    setState(() => _settingsSearchTerms = terms);
  }

  bool _matchesSettingsSearch(Iterable<String> labels) {
    final text = _normalizeSettingsSearch(
      labels.expand((label) => [label, AppStrings.english(label)]).join(' '),
    );
    return _settingsSearchTerms.every(text.contains);
  }

  Widget _buildSettingsSearch() => SearchBar(
    key: const ValueKey('settings-search'),
    controller: _settingsSearchController,
    focusNode: _settingsSearchFocus,
    hintText: context.tr('ابحث في الإعدادات'),
    leading: const Icon(Icons.search),
    textInputAction: TextInputAction.search,
    onChanged: _updateSettingsSearch,
    onSubmitted: (_) => _settingsSearchFocus.unfocus(),
    trailing: [
      if (_settingsSearchController.text.isNotEmpty)
        IconButton(
          tooltip: context.tr('مسح البحث'),
          icon: const Icon(Icons.clear),
          onPressed: () {
            _settingsSearchController.clear();
            _updateSettingsSearch('');
            _settingsSearchFocus.requestFocus();
          },
        ),
    ],
  );

  Widget _buildEmptySearch() => const Padding(
    padding: EdgeInsets.symmetric(vertical: 36),
    child: Center(child: AppText('لا توجد إعدادات مطابقة للبحث.')),
  );

  bool _uploadingAvatar = false;
  bool _handlingAccountDeletion = false;
  String? _savingThemeId;
  late final Future<PackageInfo?> _packageInfo =
      PackageInfo.fromPlatform().then<PackageInfo?>(
        (info) => info,
        onError: (_) => null,
      );

  Future<void> _applyQuickTheme(String themeId) async {
    if (_savingThemeId != null) return;
    final preferences = ref.read(currentChatPreferencesProvider);
    if (preferences.themeId == themeId && preferences.wallpaperId == 'default') {
      return;
    }
    setState(() => _savingThemeId = themeId);
    try {
      await ref.read(authControllerProvider.notifier).updateChatPreferences(
        preferences.copyWith(themeId: themeId, wallpaperId: 'default'),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: AppText('تعذّر حفظ مظهر المحادثة. حاول مرة أخرى.')),
      );
    } finally {
      if (mounted) setState(() => _savingThemeId = null);
    }
  }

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

  Future<void> _confirmDeleteAccount(String username) async {
    if (_handlingAccountDeletion) return;
    _handlingAccountDeletion = true;
    try {
      if (Platform.isAndroid) {
        final defaults = await ref.read(appSettingsRepositoryProvider)
            .fetchDefaults(forceRefresh: true);
        if (!mounted) return;
        if (!defaults.allowAndroidSelfDeletion) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: AppText('حذف الحساب غير مفعّل. الرجاء التواصل مع مسؤول النظام.')),
          );
          return;
        }
      }
      await _showDeleteAccountConfirmation(username);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: AppText('تعذّر التحقق من إمكانية حذف الحساب. حاول مرة أخرى.')),
      );
    } finally {
      _handlingAccountDeletion = false;
    }
  }

  Future<void> _showDeleteAccountConfirmation(String username) async {
    var matchesUsername = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          scrollable: true,
          title: const AppText('حذف الحساب نهائيًا'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const AppText('هل أنت متأكد من رغبتك في حذف حسابك نهائيًا؟\nسيتم حذف جميع محادثاتك ورسائلك ومستنداتك بشكل لا يمكن استرجاعه، وسيتم إنهاء تسجيل الدخول فوراً.'),
              const SizedBox(height: 16),
              const AppText('اكتب اسم المستخدم لتأكيد حذف الحساب.'),
              const SizedBox(height: 8),
              TextField(
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: AppStrings.current('اسم المستخدم'),
                ),
                onChanged: (value) => setDialogState(
                  () => matchesUsername = value.trim() == username,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const AppText('إلغاء'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: matchesUsername
                  ? () => Navigator.pop(dialogContext, true)
                  : null,
              child: const AppText('حذف نهائي'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !mounted) return;

    final navigator = Navigator.of(context, rootNavigator: true);
    final progress = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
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
    navigator.push(progress);
    try {
      await ref.read(authControllerProvider.notifier).deleteAccount();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: AppText('تعذر حذف الحساب: $error'),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    } finally {
      if (navigator.mounted && progress.isActive) {
        navigator.removeRoute(progress);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authControllerProvider);
    final userPreferencesState = ref.watch(userPreferencesControllerProvider);
    final themeMode = ref.watch(themeModeControllerProvider).valueOrNull ?? ThemeMode.light;
    final chatPreferences = ref.watch(currentChatPreferencesProvider);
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
        final groups = <Widget?>[
            if (_isSearchingSettings)
              _buildSearchableGroup(
                heading: 'الحساب',
                cardColor: cardColor,
                dividerColor: dividerColor,
                children: _profileActions(user),
              ),
            _buildSearchableGroup(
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

            _buildSearchableGroup(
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

            _buildSearchableGroup(
              heading: 'المظهر والعرض',
              extraTerms: const ['سمات سريعة', 'حسب إعداد الجهاز', 'فاتح', 'داكن'],
              sectionIcon: CupertinoIcons.paintbrush,
              cardColor: cardColor,
              dividerColor: dividerColor,
              children: [
                _AppleTile(
                  icon: CupertinoIcons.circle_lefthalf_fill,
                  iconColor: const Color(0xFFFF9500),
                  label: 'وضع العرض',
                  trailing: PopupMenuButton<ThemeMode>(
                    initialValue: themeMode,
                    onSelected: ref.read(themeModeControllerProvider.notifier).setThemeMode,
                    itemBuilder: (_) => [
                      for (final (mode, label) in _displayModes)
                        PopupMenuItem(value: mode, child: AppText(label)),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: AppText(_displayModes.firstWhere((entry) => entry.$1 == themeMode).$2),
                    ),
                  ),
                ),
                _AppleTile(
                  icon: CupertinoIcons.paintbrush_fill,
                  iconColor: const Color(0xFFAF52DE),
                  label: 'مظهر وألوان المحادثات',
                  subtitle: 'تخصيص الألوان والخلفيات',
                  onTap: _savingThemeId != null ? null : () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const ChatAppearanceScreen()),
                    );
                  },
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppText('سمات سريعة', style: Theme.of(context).textTheme.titleSmall),
                      const SizedBox(height: 8),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final columns = constraints.maxWidth >= 430 ? 3 : 2;
                          final width = (constraints.maxWidth - 8 * (columns - 1)) / columns;
                          return Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final id in _quickThemes)
                                SizedBox(
                                  width: width,
                                  child: _QuickThemeCard(
                                    theme: ChatAppearanceCatalog.themeById(id),
                                    isDark: isDark,
                                    selected: chatPreferences.themeId == id,
                                    saving: _savingThemeId == id,
                                    onTap: _savingThemeId == null ? () => _applyQuickTheme(id) : null,
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),

            _buildSearchableGroup(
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

            _buildSearchableGroup(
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

            _buildSearchableGroup(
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

            if (canAdmin || canPrinters || canItAssets) ...[
              _buildSearchableGroup(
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
            ],

            _buildSearchableGroup(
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

            _buildSearchableGroup(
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
                  onTap: () => _confirmDeleteAccount(user.username),
                ),
              ],
            ),
        ].nonNulls;

        return ListView(
          key: const PageStorageKey('profile-settings'),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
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
            _buildSettingsSearch(),
            const SizedBox(height: 16),
            if (!_isSearchingSettings) ...[
              _buildProfileHeroCard(user),
              const SizedBox(height: 22),
            ],
            if (groups.isEmpty) _buildEmptySearch(),
            for (final group in groups) ...[
              group,
              const SizedBox(height: 16),
            ],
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
    final theme = Theme.of(context);
    final name = user.fullName.isEmpty ? user.username : user.fullName;
    final avatar = user.avatarUrl;
    final hasAvatar = avatar != null && avatar.isNotEmpty;
    final cardColor = colors.surface;
    final isOnline = user.presenceStatus == 'online';
    final presence = isOnline
        ? context.tr('متصل الآن')
        : user.lastSeen != null
        ? context.tr('آخر ظهور ${formatEgyptDateTime(user.lastSeen!)}')
        : context.tr('غير متصل');

    final avatarCircle = SizedBox.square(
      dimension: 104,
      child: ClipOval(
        child: ColoredBox(
          color: colors.primaryContainer,
          child: hasAvatar
              ? CachedNetworkImage(
                  imageUrl: avatar,
                  fit: BoxFit.cover,
                  placeholder: (_, __) => _buildInitialLetter(name),
                  errorWidget: (_, __, ___) => _buildInitialLetter(name),
                )
              : _buildInitialLetter(name),
        ),
      ),
    );

    return Column(
      children: [
        // Large centered photo: tap to view it full screen (or pick one).
        Semantics(
          label: context.tr('تغيير صورة الحساب'),
          button: true,
          child: GestureDetector(
            onTap: _uploadingAvatar
                ? null
                : hasAvatar
                ? () => _openAvatarViewer(avatar, name)
                : _pickAvatar,
            child: Stack(
              alignment: AlignmentDirectional.bottomEnd,
              children: [
                Hero(tag: 'profile-avatar', child: avatarCircle),
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: colors.primary,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: colors.surfaceContainerLowest,
                      width: 3,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: _uploadingAvatar
                      ? SizedBox.square(
                          dimension: 13,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: colors.onPrimary,
                          ),
                        )
                      : Icon(
                          CupertinoIcons.camera_fill,
                          size: 15,
                          color: colors.onPrimary,
                        ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        AppText(
          name,
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isOnline) ...[
              Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: Color(0xFF34C759),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
            ],
            Flexible(
              child: AppText(
                presence,
                style: TextStyle(
                  fontSize: 13,
                  color: isOnline
                      ? const Color(0xFF34C759)
                      : colors.onSurfaceVariant,
                  fontWeight: isOnline ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),

        // Quick actions row.
        Row(
          children: [
            _ProfileQuickAction(
              icon: CupertinoIcons.pencil,
              label: 'تعديل',
              onTap: () => _showEditProfileModal(context, user),
            ),
            const SizedBox(width: 8),
            _ProfileQuickAction(
              icon: CupertinoIcons.camera,
              label: 'الصورة',
              onTap: _uploadingAvatar ? null : _pickAvatar,
            ),
            const SizedBox(width: 8),
            _ProfileQuickAction(
              icon: CupertinoIcons.bookmark,
              label: 'المحفوظة',
              onTap: () => _openSavedMessagesDirect(user.id),
            ),
            const SizedBox(width: 8),
            _ProfileQuickAction(
              icon: CupertinoIcons.share,
              label: 'مشاركة',
              onTap: () => SharePlus.instance.share(
                ShareParams(text: '$name (@${user.username})'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),

        // Account info, Telegram-style: value first, label underneath.
        _buildAppleGroup(
          cardColor: cardColor,
          dividerColor: colors.outlineVariant.withValues(alpha: 0.55),
          children: [
            _ProfileInfoRow(
              value: '@${user.username}',
              label: 'اسم المستخدم',
              valueColor: colors.primary,
              valueDirection: TextDirection.ltr,
              trailingIcon: CupertinoIcons.doc_on_doc,
              onTap: () {
                Clipboard.setData(ClipboardData(text: user.username));
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: AppText(context.tr('تم نسخ اسم المستخدم'))),
                );
              },
            ),
            if (user.jobTitle.isNotEmpty)
              _ProfileInfoRow(value: user.jobTitle, label: 'المسمى الوظيفي'),
            _ProfileInfoRow(
              value: context.tr(
                user.role == 'admin' ? 'مسؤول نظام' : 'حساب موظف',
              ),
              label: 'نوع الحساب',
            ),
            if (user.branchCode.isNotEmpty)
              _ProfileInfoRow(value: user.branchCode, label: 'الفرع'),
            _AppleTile(
              icon: CupertinoIcons.lock_fill,
              iconColor: const Color(0xFF007AFF),
              label: 'كلمة المرور',
              subtitle: 'تغيير كلمة مرور الحساب',
              onTap: () => _showChangePasswordModal(context, user),
            ),
          ],
        ),
      ],
    );
  }

  void _openAvatarViewer(String avatarUrl, String name) {
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        barrierColor: Colors.black,
        pageBuilder: (context, animation, _) => FadeTransition(
          opacity: animation,
          child: Scaffold(
            backgroundColor: Colors.black,
            appBar: AppBar(
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
              title: Text(name, style: const TextStyle(color: Colors.white)),
              actions: [
                TextButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop();
                    _pickAvatar();
                  },
                  icon: const Icon(CupertinoIcons.camera, color: Colors.white),
                  label: const AppText(
                    'تغيير',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ],
            ),
            body: Center(
              child: InteractiveViewer(
                maxScale: 4,
                child: Hero(
                  tag: 'profile-avatar',
                  child: CachedNetworkImage(
                    imageUrl: avatarUrl,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInitialLetter(String name) {
    final letter = name.trim().isNotEmpty
        ? name.trim().characters.first.toUpperCase()
        : 'U';
    return Center(
      child: AppText(
        letter,
        style: TextStyle(
          fontSize: 40,
          fontWeight: FontWeight.w800,
          color: Theme.of(context).colorScheme.onPrimaryContainer,
        ),
      ),
    );
  }

  List<_AppleTile> _profileActions(AppUser user) {
    final color = Theme.of(context).colorScheme.primary;
    return [
        _AppleTile(
          icon: CupertinoIcons.pencil,
          iconColor: color,
          label: 'تعديل البيانات',
          onTap: () => _showEditProfileModal(context, user),
        ),
        _AppleTile(
          icon: CupertinoIcons.lock,
          iconColor: color,
          label: 'كلمة المرور',
          onTap: () => _showChangePasswordModal(context, user),
        ),
    ];
  }

  Widget? _buildSearchableGroup({
    required Color cardColor,
    required Color dividerColor,
    required List<Widget> children,
    String? heading,
    IconData? sectionIcon,
    List<String> extraTerms = const [],
  }) {
    final groupLabels = [if (heading != null) heading, ...extraTerms];
    final showWholeGroup = !_isSearchingSettings || _matchesSettingsSearch(groupLabels);
    final visibleChildren = showWholeGroup
        ? children
        : children.whereType<_AppleTile>().where((tile) {
            return _matchesSettingsSearch([
              tile.label,
              if (tile.subtitle case final subtitle?) subtitle,
              if (heading != null) heading,
            ]);
          }).toList();
    if (visibleChildren.isEmpty) return null;
    return _buildAppleGroup(
      cardColor: cardColor,
      dividerColor: dividerColor,
      children: visibleChildren,
      heading: heading,
      sectionIcon: sectionIcon,
      showExpanded: _isSearchingSettings,
    );
  }

  Widget _buildAppleGroup({
    required Color cardColor,
    required Color dividerColor,
    required List<Widget> children,
    String? heading,
    IconData? sectionIcon,
    bool showExpanded = false,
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
    if (showExpanded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 12, bottom: 6),
            child: AppText(heading, style: Theme.of(context).textTheme.titleSmall),
          ),
          rows,
        ],
      );
    }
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

final _settingsSearchWhitespace = RegExp(r'\s+');
final _settingsSearchDiacritics = RegExp(r'[\u0640\u064B-\u065F]');
final _settingsSearchAlef = RegExp('[أإآٱ]');

String _normalizeSettingsSearch(String value) => value
    .trim()
    .toLowerCase()
    .replaceAll(_settingsSearchDiacritics, '')
    .replaceAll(_settingsSearchAlef, 'ا')
    .replaceAll('ى', 'ي');

const _displayModes = [
  (ThemeMode.system, 'حسب إعداد الجهاز'),
  (ThemeMode.light, 'فاتح'),
  (ThemeMode.dark, 'داكن'),
];

const _quickThemes = [
  'whatsapp',
  'telegram_night',
  'sage_harmony',
  'festive_winter',
  'festive_halloween',
];

class _QuickThemeCard extends StatelessWidget {
  const _QuickThemeCard({
    required this.theme,
    required this.isDark,
    required this.selected,
    required this.saving,
    required this.onTap,
  });

  final ChatThemeOption theme;
  final bool isDark;
  final bool selected;
  final bool saving;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: selected ? colors.primary : colors.outlineVariant),
    );
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? colors.primaryContainer : colors.surface,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Ink(
                  height: 30,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    gradient: LinearGradient(
                      colors: [
                        isDark ? theme.incomingDarkColor : theme.incomingLightColor,
                        isDark ? theme.outgoingDarkColor : theme.outgoingLightColor,
                        theme.color,
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(child: AppText(theme.title, maxLines: 2, overflow: TextOverflow.ellipsis)),
                    if (saving)
                      const SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else if (selected)
                      Icon(Icons.check_circle, size: 16, color: colors.primary),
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

class _ProfileQuickAction extends StatelessWidget {
  const _ProfileQuickAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Expanded(
      child: Material(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              children: [
                Icon(icon, color: colors.primary, size: 22),
                const SizedBox(height: 4),
                AppText(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.primary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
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

class _ProfileInfoRow extends StatelessWidget {
  const _ProfileInfoRow({
    required this.value,
    required this.label,
    this.valueColor,
    this.valueDirection,
    this.trailingIcon,
    this.onTap,
  });

  final String value;
  final String label;
  final Color? valueColor;
  final TextDirection? valueDirection;
  final IconData? trailingIcon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(18, 11, 16, 11),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    value,
                    textDirection: valueDirection,
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                      color: valueColor ?? colors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  AppText(
                    label,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (trailingIcon != null)
              Icon(trailingIcon, size: 18, color: colors.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}
