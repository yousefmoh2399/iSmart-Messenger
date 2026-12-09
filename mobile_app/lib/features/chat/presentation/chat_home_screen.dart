import 'chat_realtime_controller.dart';
import 'package:mobile_app/core/localization/app_strings.dart';
import 'chat_download_queue.dart';
import '../../workspace/presentation/workspace_home_screen.dart';
import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:mobile_app/core/localization/app_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../files/presentation/pending_uploads_screen.dart';
import '../../printers/presentation/printer_monitoring_screen.dart';
import '../../scanner/presentation/scanner_session_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/formatters.dart';
import '../../../shared/models/app_user.dart';
import '../../../shared/providers/providers.dart';
import '../../../shared/widgets/shimmer_skeleton.dart';
import '../../files/presentation/my_files_screen.dart';
import '../../home/presentation/home_screen.dart';
import '../../it_assets/presentation/mobile_it_asset_scanner_screen.dart';
import '../../profile/presentation/notification_settings_screen.dart';
import '../../profile/presentation/profile_screen.dart';
import '../../profile/presentation/storage_management_screen.dart';
import '../../tickets/presentation/tickets_screen.dart';
import '../data/chat_socket_service.dart';
import '../models/chat_models.dart';
import '../providers/chat_folders_provider.dart';
import 'chat_admin_management_screen.dart';
import 'chat_appearance.dart';
import 'chat_appearance_screen.dart';
import 'contacts_screen.dart';
import 'conversation_screen.dart';
import 'departments_screen.dart';
import 'favorite_messages_screen.dart';
import 'rooms_screen.dart';
import 'widgets/chat_avatar.dart';
import 'widgets/chat_audio_attachment_player.dart';
import 'widgets/instant_clipboard_sync_sheet.dart';
import 'widgets/message_reminder_sheet.dart';
import 'widgets/new_conversation_sheet.dart';
import 'widgets/chat_folder_inline_item.dart';
import 'widgets/create_chat_folder_dialog.dart';
import 'widgets/chat_mute_duration_sheet.dart';

class ChatHomeScreen extends ConsumerStatefulWidget {
  const ChatHomeScreen({super.key});

  @override
  ConsumerState<ChatHomeScreen> createState() => _ChatHomeScreenState();
}

enum _InboxOrder {
  recent('الأحدث أولًا', Icons.schedule_rounded),
  unread('غير المقروء أولًا', Icons.mark_chat_unread_outlined),
  name('حسب الاسم', Icons.sort_by_alpha_rounded);

  const _InboxOrder(this.label, this.icon);
  final String label;
  final IconData icon;
}

class _ChatHomeScreenState extends ConsumerState<ChatHomeScreen> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final TextEditingController _directorySearchController =
      TextEditingController();
  final FocusNode _directorySearchFocusNode = FocusNode();
  final PageStorageBucket _tabStorage = PageStorageBucket();
  final ValueNotifier<bool> _showSearch = ValueNotifier(true);
  double _searchScrollDelta = 0;
  _InboxOrder _inboxOrder = _InboxOrder.recent;
  bool _openingConversation = false;
  final Map<String, Map<String, String>> _typingByConversationId =
      <String, Map<String, String>>{};
  StreamSubscription<ChatSocketEvent>? _chatEventsSubscription;
  int _selectedNavIndex = 0;

  @override
  void initState() {
    super.initState();
    _chatEventsSubscription = ref.read(chatSocketServiceProvider).events.listen(
      (event) {
        if (!mounted) {
          return;
        }
        final conversationId = event.payload['conversationId']?.toString();
        if (conversationId == null || conversationId.isEmpty) {
          return;
        }
        final currentUserId = ref.read(authControllerProvider).valueOrNull?.id;
        switch (event.type) {
          case 'typing':
            final typingUserId = _extractTypingUserId(event.payload);
            final typingUserName = _extractTypingUserName(event.payload);
            if (typingUserId == null ||
                typingUserName == null ||
                typingUserId == currentUserId) {
              return;
            }
            setState(() {
              final entry = _typingByConversationId.putIfAbsent(
                conversationId,
                () => <String, String>{},
              );
              entry[typingUserId] = typingUserName;
            });
            return;
          case 'stop_typing':
            final typingUserId = _extractTypingUserId(event.payload);
            if (typingUserId == null) {
              return;
            }
            setState(() {
              final entry = _typingByConversationId[conversationId];
              entry?.remove(typingUserId);
              if (entry == null || entry.isEmpty) {
                _typingByConversationId.remove(conversationId);
              }
            });
            return;
          case 'receive_message':
            if (_typingByConversationId.containsKey(conversationId)) {
              setState(() {
                _typingByConversationId.remove(conversationId);
              });
            }
            return;
        }
      },
    );
  }

  @override
  void dispose() {
    _chatEventsSubscription?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _directorySearchController.dispose();
    _directorySearchFocusNode.dispose();
    _showSearch.dispose();
    super.dispose();
  }

  void _focusSearch() {
    _showSearch.value = true;
    final focus = _selectedNavIndex == 1
        ? _directorySearchFocusNode
        : _searchFocusNode;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && focus.context != null) focus.requestFocus();
    });
  }

  bool _handleInboxScroll(ScrollNotification notification, bool directory) {
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _searchScrollDelta = 0;
    }
    final delta = switch (notification) {
      ScrollUpdateNotification(
        dragDetails: DragUpdateDetails(),
        scrollDelta: final delta,
      ) => delta ?? 0.0,
      OverscrollNotification(
        dragDetails: DragUpdateDetails(),
        overscroll: final delta,
      ) => delta,
      _ => 0.0,
    };
    final controller = directory ? _directorySearchController : _searchController;
    if (controller.text.trim().isNotEmpty) return false;
    if (delta == 0) return false;
    if (_searchScrollDelta.sign != delta.sign) _searchScrollDelta = 0;
    _searchScrollDelta += delta;
    // Small gestures should scroll content without toggling the header.
    if (_searchScrollDelta.abs() < 20) return false;
    final show = _searchScrollDelta < 0;
    if (_showSearch.value != show) {
      // Scroll notifications arrive during layout.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selectedNavIndex == (directory ? 1 : 0)) {
          _showSearch.value = show;
        }
      });
    }
    return false;
  }

  Widget _collapsibleSearch(Widget child) {
    return ValueListenableBuilder<bool>(
      valueListenable: _showSearch,
      child: child,
      builder: (context, visible, child) => TweenAnimationBuilder<double>(
        tween: Tween<double>(
          begin: visible ? 1 : 0,
          end: visible ? 1 : 0,
        ),
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 150),
        curve: const Cubic(0.23, 1, 0.32, 1),
        child: child,
        builder: (context, fraction, child) {
          if (!visible && fraction == 0) {
            return const SizedBox(width: double.infinity);
          }
          return ClipRect(
            child: Align(
              alignment: Alignment.topCenter,
              heightFactor: fraction,
              child: IgnorePointer(ignoring: !visible, child: child),
            ),
          );
        },
      ),
    );
  }

  Widget _withInboxScroll(Widget child) {
    return NotificationListener<ScrollNotification>(
      onNotification: (event) => _selectedNavIndex < 2 &&
          _handleInboxScroll(event, _selectedNavIndex == 1),
      child: child,
    );
  }

  String? _extractTypingUserId(Map<String, dynamic> payload) {
    return payload['userId']?.toString() ??
        payload['senderId']?.toString() ??
        payload['memberId']?.toString();
  }

  String? _extractTypingUserName(Map<String, dynamic> payload) {
    final value =
        payload['fullName']?.toString() ??
        payload['displayName']?.toString() ??
        payload['name']?.toString();
    if (value == null || value.trim().isEmpty) {
      return null;
    }
    return value.trim();
  }

  String? _typingPreviewText(ChatConversation conversation) {
    final typingUsers = _typingByConversationId[conversation.id]?.values
        .toList();
    if (typingUsers == null || typingUsers.isEmpty) {
      return null;
    }
    if (conversation.type == 'direct') {
      return 'يكتب الآن...';
    }
    if (typingUsers.length == 1) {
      return '${typingUsers.first} يكتب الآن...';
    }
    if (typingUsers.length == 2) {
      return '${typingUsers[0]} و${typingUsers[1]} يكتبان الآن...';
    }
    return '${typingUsers.length} أعضاء يكتبون الآن...';
  }

  Future<void> _showCreateDialog(AppUser user) async {
    final created = await NewConversationSheet.show(context, currentUser: user);

    if (created != null && mounted) {
      Navigator.of(context).push(
        CupertinoPageRoute(
          builder: (_) => ConversationScreen(conversation: created),
        ),
      );
    }
  }

  List<ChatConversation> _filterConversations(
    List<ChatConversation> conversations,
    String currentUserId,
  ) {
    final query = _searchController.text.trim().toLowerCase();
    final filtered = conversations
        .where(
          (conversation) =>
              _matchesConversationQuery(conversation, currentUserId, query),
        )
        .toList();

    final active = filtered
        .where((conversation) => !conversation.isArchived)
        .toList();
    final archived = filtered
        .where((conversation) => conversation.isArchived)
        .toList();

    int byPinnedThenRecent(ChatConversation a, ChatConversation b) {
      if (a.isPinned != b.isPinned) {
        return a.isPinned ? -1 : 1;
      }
      return _conversationActivityAt(b).compareTo(_conversationActivityAt(a));
    }

    active.sort(byPinnedThenRecent);
    archived.sort(byPinnedThenRecent);
    return [...active, ...archived];
  }

  Future<void> _toggleArchive(ChatConversation conversation) async {
    final archiving = !conversation.isArchived;
    await _updateConversationPreferences(conversation, isArchived: archiving);
    if (!mounted || !archiving) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const AppText('تمت أرشفة المحادثة'),
          action: SnackBarAction(
            label: AppStrings.current('تراجع'),
            onPressed: () => _updateConversationPreferences(
              conversation,
              isArchived: false,
            ),
          ),
        ),
      );
  }

  Future<void> _markConversationsRead(
    List<ChatConversation> conversations,
  ) async {
    if (conversations.isEmpty) return;
    HapticFeedback.selectionClick();
    final done = await ref
        .read(chatOverviewControllerProvider.notifier)
        .markConversationsRead(conversations.map((chat) => chat.id));
    if (!mounted || done == conversations.length) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: AppText('تعذر تعليم بعض المحادثات كمقروءة، حاول مرة أخرى.'),
      ),
    );
  }

  DateTime _conversationActivityAt(ChatConversation conversation) {
    return conversation.lastMessage?.createdAt ?? conversation.updatedAt;
  }

  Future<void> _updateConversationPreferences(
    ChatConversation conversation, {
    bool? isMuted,
    DateTime? mutedUntil,
    bool clearMutedUntil = false,
    bool? isArchived,
    bool? isPinned,
    bool? isFavorite,
  }) async {
    try {
      await ref
          .read(chatOverviewControllerProvider.notifier)
          .updateConversationPreferences(
            conversationId: conversation.id,
            isMuted: isMuted,
            mutedUntil: mutedUntil,
            clearMutedUntil: clearMutedUntil,
            isArchived: isArchived,
            isPinned: isPinned,
            isFavorite: isFavorite,
          );
    } catch (error) {
      final text = error.toString().toLowerCase();
      final notFound =
          text.contains('conversation not found') ||
          text.contains('404') ||
          text.contains('غير موجود');
      if (notFound && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: AppText('تم تنفيذ العملية بالفعل')),
        );
        return;
      }
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(error.toString())));
    }
  }

  Future<void> _handleMuteToggle(ChatConversation conversation) async {
    if (conversation.isEffectivelyMuted) {
      await _updateConversationPreferences(
        conversation,
        isMuted: false,
        clearMutedUntil: true,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('تم إلغاء كتم الإشعارات'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      return;
    }

    final authUser = ref.read(authControllerProvider).valueOrNull;
    final currentUserId = authUser?.id ?? '';
    final result = await showSmartMuteDurationSheet(
      context: context,
      conversation: conversation,
      currentUserId: currentUserId,
    );

    if (result != null && mounted) {
      await _updateConversationPreferences(
        conversation,
        isMuted: true,
        mutedUntil: result.toMutedUntil(),
        clearMutedUntil: result.isAlways,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('تم كتم إشعارات المحادثة'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    }
  }

  Future<void> _deleteConversation(ChatConversation conversation) async {
    final authUser = ref.read(authControllerProvider).valueOrNull;
    final canDeleteForEveryone = conversation.type != 'direct' &&
        conversation.type != 'department' &&
        (authUser?.role == 'admin' || conversation.createdBy == authUser?.id);

    final action = await showModalBottomSheet<String>(
      isScrollControlled: true,
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(
                Icons.delete_outline_rounded,
                color: Color(0xFFB91C1C),
              ),
              title: AppText(
                context.tr('حذف المحادثة من قائمتي'),
                style: TextStyle(color: Color(0xFFB91C1C)),
              ),
              subtitle: AppText(context.tr('إزالة المحادثة ورسائلها من حسابك فقط')),
              onTap: () => Navigator.of(context).pop('self'),
            ),
            ListTile(
              leading: const Icon(Icons.layers_clear_outlined),
              title: AppText(context.tr('مسح الرسائل عندي فقط')),
              subtitle: AppText(
                context.tr('تظل المحادثة في القائمة لكن بدون الرسائل القديمة'),
              ),
              onTap: () => Navigator.of(context).pop('clear'),
            ),
            if (conversation.type != 'direct')
              ListTile(
                leading: const Icon(Icons.logout_rounded),
                title: AppText(context.tr('مغادرة المجموعة')),
                onTap: () => Navigator.of(context).pop('leave'),
              ),
            if (canDeleteForEveryone)
              ListTile(
                leading: const Icon(
                  Icons.delete_forever_rounded,
                  color: Color(0xFFB91C1C),
                ),
                title: AppText(
                  context.tr('حذف نهائي للجميع'),
                  style: TextStyle(color: Color(0xFFB91C1C)),
                ),
                subtitle: AppText(
                  context.tr('سيتم حذف كل الرسائل والمحادثة نهائيًا من كل الأطراف'),
                ),
                onTap: () => Navigator.of(context).pop('global'),
              ),
          ],
        ),
      ),
    );

    if (action == null || !mounted) {
      return;
    }

    try {
      if (action == 'self') {
        final confirm = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: AppText(context.tr('حذف المحادثة')),
            content: AppText(context.tr('هل أنت متأكد من حذف هذه المحادثة من قائمتك؟')),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: AppText(context.tr('إلغاء')),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFB91C1C),
                ),
                child: AppText(context.tr('حذف')),
              ),
            ],
          ),
        );
        if (confirm != true || !mounted) return;
        await ref
            .read(chatOverviewControllerProvider.notifier)
            .deleteConversation(conversation.id);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: AppText(context.tr('تم حذف المحادثة من قائمتك'))),
          );
        }
        return;
      }
      if (action == 'clear') {
        await ref
            .read(chatOverviewControllerProvider.notifier)
            .clearConversationMessages(conversation.id);
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(
            SnackBar(content: AppText(context.tr('تم مسح الرسائل بنجاح'))),
          );
        }
        return;
      }
      if (action == 'leave') {
        await ref
            .read(chatOverviewControllerProvider.notifier)
            .leaveConversation(conversation.id);
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(
            SnackBar(content: AppText(context.tr('تمت مغادرة المجموعة'))),
          );
        }
        return;
      }
      if (action == 'global') {
        final shouldDeleteGlobal = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: AppText(
              conversation.type == 'direct'
                  ? context.tr('تأكيد الحذف النهائي للطرفين')
                  : context.tr('تأكيد الحذف النهائي للجميع'),
            ),
            content: AppText(
              conversation.type == 'direct'
                  ? context.tr('سيتم حذف المحادثة ورسائلها نهائيًا عندك وعند الطرف الآخر.')
                  : context.tr('سيتم حذف المحادثة ورسائلها نهائيًا للجميع.'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: AppText(context.tr('إلغاء')),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFB91C1C),
                ),
                child: AppText(context.tr('حذف نهائي')),
              ),
            ],
          ),
        );
        if (shouldDeleteGlobal != true || !mounted) {
          return;
        }
        await ref
            .read(chatOverviewControllerProvider.notifier)
            .deleteConversation(conversation.id, deleteForEveryone: true);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: AppText(context.tr('تم الحذف النهائي بنجاح'))),
          );
        }
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(error.toString())));
    }
  }

  Future<void> _openConversation(
    ChatConversation conversation, {
    String? initialMessageId,
  }) async {
    if (!mounted || _openingConversation) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _openingConversation = true;
    try {
      await Navigator.of(context).push(
        ConversationScreen.route(
          context,
          conversation: conversation,
          initialMessageId: initialMessageId,
        ),
      );
    } finally {
      _openingConversation = false;
    }
  }

  Future<void> _openOrStartDirectConversation(
    ChatDirectoryUser user,
    ChatOverviewData overview,
    String currentUserId,
  ) async {
    ChatConversation? existingConversation;
    for (final conversation in overview.directConversations) {
      final hasPeer = conversation.members.any((entry) => entry.id == user.id);
      final hasCurrentUser = conversation.members.any(
        (entry) => entry.id == currentUserId,
      );
      if (hasPeer && hasCurrentUser) {
        existingConversation = conversation;
        break;
      }
    }

    final conversation =
        existingConversation ??
        await ref
            .read(chatOverviewControllerProvider.notifier)
            .createDirectConversation(user.id);

    if (!mounted) {
      return;
    }
    await _openConversation(conversation);
  }

  Future<void> _openSavedMessagesDirect() async {
    final authUser = ref.read(authControllerProvider).valueOrNull;
    if (authUser == null) return;
    try {
      final conv = await ref
          .read(chatOverviewControllerProvider.notifier)
          .openOrCreateSavedMessages(authUser.id);
      if (mounted) {
        _openConversation(conv);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: AppText('تعذر فتح الرسائل المحفوظة: $e')),
        );
      }
    }
  }

  void _handleWorkspaceAction(String value) {
    switch (value) {
      case 'downloads':
        showChatDownloadQueue(context);
        break;
      case 'clipboardSync':
        showInstantClipboardSyncSheet(context, ref);
        break;
      case 'savedMessages':
        _openSavedMessagesDirect();
        break;
      case 'chat':
        Navigator.of(context).popUntil((route) => route.isFirst);
        break;
      case 'workspace':
        Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => const WorkspaceHomeScreen()));
        break;
      case 'chatFolders':
        _showCreateFolderDialog();
        break;
      case 'markAllRead':
        final unread = (ref.read(chatOverviewControllerProvider).valueOrNull
                    ?.conversations ??
                const <ChatConversation>[])
            .where((chat) => chat.unreadCount > 0)
            .toList();
        _markConversationsRead(unread);
        break;
      case 'files':
        Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => const MyFilesScreen()));
        break;
      case 'sendDesktop':
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) =>
                const MyFilesScreen(launchDesktopSendPickerOnOpen: true),
          ),
        );
        break;
      case 'home':
        Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => const HomeScreen()));
        break;
      case 'itAssetsScanner':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const MobileItAssetScannerScreen()),
        );
        break;
      case 'profile':
        Navigator.of(
          context,
        ).push(CupertinoPageRoute(builder: (_) => const ProfileScreen()));
        break;
      case 'notifications':
        Navigator.of(context).push(
          CupertinoPageRoute(
            builder: (_) => const NotificationSettingsScreen(),
          ),
        );
        break;
      case 'storage':
        Navigator.of(context).push(
          CupertinoPageRoute(builder: (_) => const StorageManagementScreen()),
        );
        break;
      case 'favoriteMessages':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const FavoriteMessagesScreen()),
        );
        break;
      case 'theme':
        ref.read(themeModeControllerProvider.notifier).cycleThemeMode();
        break;
      case 'admin':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const ChatAdminManagementScreen()),
        );
        break;
      case 'appearance':
        Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => const ChatAppearanceScreen()));
        break;
      case 'localFiles':
        Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => const PendingUploadsScreen()));
        break;
      case 'scanner':
        Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => const ScannerSessionScreen()));
        break;
      case 'printers':
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => const MobilePrinterMonitoringScreen(),
          ),
        );
        break;
      case 'tickets':
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => const TicketsScreen(embedded: false),
          ),
        );
        break;
      case 'logout':
        _confirmLogout();
        break;
    }
  }

  Future<void> _showCreateFolderDialog() async {
    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    final authUser = ref.read(authControllerProvider).valueOrNull;
    await showCreateOrEditChatFolderDialog(
      context,
      availableConversations: overview?.conversations ?? const [],
      currentUserId: authUser?.id,
    );
  }

  Future<void> _confirmLogout() async {
    final shouldLogout =
        await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: AppText(context.tr('تسجيل الخروج')),
            content: AppText(context.tr('هل تريد تسجيل الخروج من التطبيق الآن؟')),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: AppText(context.tr('إلغاء')),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: AppText(context.tr('تسجيل الخروج')),
              ),
            ],
          ),
        ) ??
        false;
    if (!shouldLogout || !mounted) {
      return;
    }
    await ref.read(authControllerProvider.notifier).logout();
  }

  bool _matchesConversationQuery(
    ChatConversation conversation,
    String currentUserId,
    String query,
  ) {
    if (query.isEmpty) {
      return true;
    }
    final title = conversation.displayTitle(currentUserId).toLowerCase();
    final preview = _conversationPreview(conversation).toLowerCase();
    final description = conversation.description.toLowerCase();
    return title.contains(query) ||
        preview.contains(query) ||
        description.contains(query);
  }

  bool _matchesUserQuery(
    ChatDirectoryUser user,
    Map<String, DepartmentSummary> departments,
    BranchSummary? branch,
    String query,
  ) {
    if (query.isEmpty) return true;
    return [
      user.displayName,
      user.username,
      user.branchCode,
      branch?.name ?? '',
      for (final id in user.allDepartmentIds) departments[id]?.name ?? '',
    ].any((value) => value.toLowerCase().contains(query));
  }

  @override
  Widget build(BuildContext context) {
    final authUser = ref.watch(authControllerProvider).valueOrNull;
    final overviewState = ref.watch(chatOverviewControllerProvider);
    ref.watch(chatMessageRemindersProvider);
    final themeMode =
        ref.watch(themeModeControllerProvider).valueOrNull ?? ThemeMode.light;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colorScheme = Theme.of(context).colorScheme;
    final chatPreferences =
        authUser?.chatPreferences ?? ChatPreferences.defaults;
    final appearance = ChatAppearanceCatalog.resolveAppearance(
      preferences: chatPreferences,
      isDark: isDark,
      colorScheme: colorScheme,
    );
    final shellBackground = colorScheme.surfaceContainerLowest;

    return Scaffold(
      backgroundColor: shellBackground,
      appBar: _selectedNavIndex >= 2
          ? null
          : AppBar(
              backgroundColor: shellBackground,
              surfaceTintColor: Colors.transparent,
              scrolledUnderElevation: 0,
              elevation: 0,
              title: Builder(
                builder: (context) {
                  final realtime = ref.watch(chatRealtimeControllerProvider);
                  final String? statusText = _selectedNavIndex == 0
                      ? switch (realtime.status) {
                          ChatConnectionStatus.connecting => 'جارٍ الاتصال...',
                          ChatConnectionStatus.reconnecting =>
                            'جارٍ الاتصال...',
                          ChatConnectionStatus.disconnected =>
                            'في انتظار الشبكة...',
                          _ => null,
                        }
                      : null;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppText(
                        switch (_selectedNavIndex) {
                          0 => 'المحادثات',
                          1 => 'دليل الموظفين',
                          _ => '',
                        },
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 22,
                        ),
                      ),
                      if (statusText != null)
                        AppText(
                          statusText,
                          style: TextStyle(
                            fontSize: 11,
                            color: appearance.accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  );
                },
              ),
              centerTitle: false,
              titleSpacing: 8,
              leading: _selectedNavIndex == 0
                  ? Builder(
                      builder: (ctx) => Center(
                        child: _HeaderIconButton(
                          tooltip: AppStrings.current('القائمة الرئيسية ومساحة العمل'),
                          icon: Icons.menu_rounded,
                          appearance: appearance,
                          isDark: isDark,
                          onPressed: () => Scaffold.of(ctx).openEndDrawer(),
                        ),
                      ),
                    )
                  : null,
              actions: [
                // The search bar is usually already on screen; the icon only
                // brings it back after scrolling has collapsed it.
                ValueListenableBuilder<bool>(
                  valueListenable: _showSearch,
                  builder: (context, visible, _) => visible
                      ? const SizedBox.shrink()
                      : IconButton(
                          tooltip: context.tr('بحث'),
                          onPressed: _focusSearch,
                          icon: const Icon(Icons.search_rounded),
                        ),
                ),
                if (_selectedNavIndex == 0 && authUser != null) ...[
                  IconButton(
                    tooltip: context.tr('محادثة جديدة'),
                    onPressed: () => _showCreateDialog(authUser),
                    icon: const Icon(CupertinoIcons.square_pencil, size: 21),
                  ),
                  Center(
                    child: _HeaderMoreButton(
                      appearance: appearance,
                      isDark: isDark,
                      onSelected: _handleWorkspaceAction,
                      showAdmin:
                          authUser.can('canCreateUsers') == true ||
                          authUser.can('canCreateDepartments') == true,
                      themeMode: themeMode,
                    ),
                  ),
                  const SizedBox(width: 14),
                ],
              ],
            ),
      endDrawer: _ChatWorkspaceDrawer(
        user: authUser,
        appearance: appearance,
        isDark: isDark,
        onSelected: _handleWorkspaceAction,
        showAdmin:
            authUser?.can('canCreateUsers') == true ||
            authUser?.can('canCreateDepartments') == true,
        themeMode: themeMode,
      ),
      bottomNavigationBar: _AppleBottomNavigationBar(
        currentIndex: _selectedNavIndex,
        onTap: (index) {
          FocusManager.instance.primaryFocus?.unfocus();
          if (index != _selectedNavIndex) _showSearch.value = true;
          setState(() => _selectedNavIndex = index);
        },
        totalUnread: overviewState.valueOrNull?.totalUnread ?? 0,
        accentColor: appearance.accent,
        isDark: isDark,
      ),
      body: _withInboxScroll(SafeArea(
        child: Column(
          children: [
            GlobalMiniAudioPlayerBar(
              onTapSession: (session) {
                final overview = overviewState.valueOrNull;
                if (overview == null) return;
                for (final conv in overview.conversations) {
                  if (conv.id == session.conversationId) {
                    _openConversation(
                      conv,
                      initialMessageId: session.message.id,
                    );
                    break;
                  }
                }
              },
            ),
            Expanded(
              child: PageStorage(
                bucket: _tabStorage,
                child: _MobileTabTransition(
                  key: ValueKey(_selectedNavIndex),
                  child: _selectedNavIndex == 2
                      ? const HomeScreen()
                      : _selectedNavIndex == 3
                      ? const ProfileScreen(isEmbeddedInTab: true)
                      : overviewState.when(
                          skipLoadingOnReload: true,
                          skipLoadingOnRefresh: true,
                          skipError: true,
                          loading: () => ListView(
                            physics: const NeverScrollableScrollPhysics(),
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
                            children: [
                              const ShimmerSkeleton(height: 40, borderRadius: 12),
                              const SizedBox(height: 14),
                              const Row(
                                children: [
                                  ShimmerSkeleton(width: 44, height: 14, borderRadius: 7),
                                  SizedBox(width: 22),
                                  ShimmerSkeleton(width: 62, height: 14, borderRadius: 7),
                                  SizedBox(width: 22),
                                  ShimmerSkeleton(width: 50, height: 14, borderRadius: 7),
                                ],
                              ),
                              const SizedBox(height: 18),
                              for (var i = 0; i < 7; i++)
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 9),
                                  child: Row(
                                    children: [
                                      ShimmerSkeleton(width: 52, height: 52, borderRadius: 26),
                                      SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            ShimmerSkeleton(width: 130, height: 13, borderRadius: 6),
                                            SizedBox(height: 9),
                                            ShimmerSkeleton(height: 11, borderRadius: 6),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                          error: (error, _) => Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24.0),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.chat_bubble_outline_rounded,
                                    size: 48,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.outline,
                                  ),
                                  const SizedBox(height: 12),
                                  AppText(
                                    'تعذر تحميل المحادثات',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.titleMedium,
                                  ),
                                  const SizedBox(height: 12),
                                  FilledButton.tonalIcon(
                                    onPressed: () => ref
                                        .read(
                                          chatOverviewControllerProvider
                                              .notifier,
                                        )
                                        .refresh(),
                                    icon: const Icon(Icons.refresh_rounded),
                                    label: const AppText('إعادة المحاولة'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          data: (overview) {
                            final currentUserId = authUser?.id ?? '';
                            if (_selectedNavIndex == 1) {
                              final searchQuery = _directorySearchController
                                  .text
                                  .trim()
                                  .toLowerCase();
                              final departmentById = {
                                for (final department in overview.departments)
                                  department.id: department,
                              };
                              final branchById = {
                                for (final branch in overview.branches)
                                  branch.id: branch,
                              };
                              final usersByBranch =
                                  <BranchSummary?, List<ChatDirectoryUser>>{};
                              final visibleUsers = overview.users
                                  .where(
                                    (user) =>
                                        user.id != currentUserId &&
                                        _matchesUserQuery(
                                          user,
                                          departmentById,
                                          branchById[user.branchId],
                                          searchQuery,
                                        ),
                                  )
                                  .toList();
                              final visibleDepartmentIds = visibleUsers
                                  .expand((user) => user.allDepartmentIds)
                                  .toSet();
                              final visibleDepartments = searchQuery.isEmpty
                                  ? overview.departments
                                  : overview.departments
                                        .where(
                                          (department) =>
                                              visibleDepartmentIds.contains(
                                                department.id,
                                              ) ||
                                              department.name
                                                  .toLowerCase()
                                                  .contains(searchQuery),
                                        )
                                        .toList();
                              for (final user in visibleUsers) {
                                usersByBranch
                                    .putIfAbsent(
                                      branchById[user.branchId],
                                      () => <ChatDirectoryUser>[],
                                    )
                                    .add(user);
                              }
                              final orderedBranchEntries = [
                                for (final branch in overview.branches)
                                  if (usersByBranch[branch]?.isNotEmpty == true)
                                    MapEntry(branch, usersByBranch[branch]!),
                                if (usersByBranch[null]?.isNotEmpty == true)
                                  MapEntry<
                                    BranchSummary?,
                                    List<ChatDirectoryUser>
                                  >(null, usersByBranch[null]!),
                              ];

                              return DefaultTabController(
                                key: const ValueKey(
                                  'chat_home_directory_tab_controller',
                                ),
                                length: 3,
                                child: Column(
                                  children: [
                                    _collapsibleSearch(
                                      _buildSearchBar(
                                        isDark: isDark,
                                        colorScheme: colorScheme,
                                        hintText: 'ابحث في الأقسام والفروع والأفراد...',
                                        directory: true,
                                      ),
                                    ),
                                    _buildPillTabBar([
                                      'الأقسام',
                                      'الفروع',
                                      'الأفراد',
                                    ], appearance),
                                    Expanded(
                                      child: TabBarView(
                                        children: [
                                          DepartmentsScreen(
                                            currentUser: authUser,
                                            conversations: overview
                                                .departmentConversations,
                                            departments: visibleDepartments,
                                            users: visibleUsers,
                                            onUserTap: (user) =>
                                                _openOrStartDirectConversation(
                                                  user,
                                                  overview,
                                                  currentUserId,
                                                ),
                                          ),
                                          RefreshIndicator(
                                            onRefresh: () => ref
                                                .read(
                                                  chatOverviewControllerProvider
                                                      .notifier,
                                                )
                                                .refresh(),
                                            child: ListView(
                                              key: const PageStorageKey(
                                                'directory-branches',
                                              ),
                                              padding: const EdgeInsets.only(
                                                top: 8,
                                                bottom: 20,
                                              ),
                                              children: [
                                                if (orderedBranchEntries
                                                    .isEmpty)
                                                  _InlineEmptyState(
                                                    label:
                                                        'لا يوجد أشخاص مطابقون لنتيجة البحث الحالية.',
                                                    appearance: appearance,
                                                    isDark: isDark,
                                                  )
                                                else
                                                  ...orderedBranchEntries.map((
                                                    entry,
                                                  ) {
                                                    final branch = entry.key;
                                                    final users =
                                                        [...entry.value]..sort(
                                                          (a, b) => a
                                                              .displayName
                                                              .compareTo(
                                                                b.displayName,
                                                              ),
                                                        );
                                                    return Padding(
                                                      padding:
                                                          const EdgeInsets.only(
                                                            bottom: 10,
                                                          ),
                                                      child: _DepartmentDirectorySection(
                                                        title:
                                                            branch?.name ??
                                                            'بدون فرع',
                                                        subtitle: branch == null
                                                            ? 'أشخاص غير مرتبطين بفرع محدد'
                                                            : (branch
                                                                      .description
                                                                      .isEmpty
                                                                  ? 'فرع ${branch.code}'
                                                                  : branch
                                                                        .description),
                                                        accent: _branchAccent(
                                                          branch,
                                                        ),
                                                        appearance: appearance,
                                                        isDark: isDark,
                                                        users: users,
                                                        icon: Icons
                                                            .account_tree_rounded,
                                                        conversationForUser: (user) {
                                                          for (final conversation
                                                              in overview
                                                                  .directConversations) {
                                                            final hasPeer =
                                                                conversation
                                                                    .members
                                                                    .any(
                                                                      (
                                                                        member,
                                                                      ) =>
                                                                          member
                                                                              .id ==
                                                                          user.id,
                                                                    );
                                                            final hasCurrent =
                                                                conversation
                                                                    .members
                                                                    .any(
                                                                      (
                                                                        member,
                                                                      ) =>
                                                                          member
                                                                              .id ==
                                                                          currentUserId,
                                                                    );
                                                            if (hasPeer &&
                                                                hasCurrent) {
                                                              return conversation;
                                                            }
                                                          }
                                                          return null;
                                                        },
                                                        onUserTap: (user) =>
                                                            _openOrStartDirectConversation(
                                                              user,
                                                              overview,
                                                              currentUserId,
                                                            ),
                                                      ),
                                                    );
                                                  }),
                                              ],
                                            ),
                                          ),
                                          ContactsScreen(
                                            currentUser: authUser,
                                            users: visibleUsers,
                                            departments: overview.departments,
                                            onStartDirectConversation: ref
                                                .read(
                                                  chatOverviewControllerProvider
                                                      .notifier,
                                                )
                                                .createDirectConversation,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }

                            final searchQuery = _searchController.text
                                .trim()
                                .toLowerCase();
                            final conversations = _filterConversations(
                              overview.conversations,
                              currentUserId,
                            );
                            final active = conversations
                                .where((chat) => !chat.isArchived)
                                .toList();
                            final folders = searchQuery.isEmpty
                                ? (ref.watch(chatFoldersProvider).valueOrNull ??
                                      [])
                                : <ChatFolder>[];
                            final filedIds = folders
                                .expand((folder) => folder.conversationIds)
                                .toSet();
                            final activeById = {
                              for (final chat in active) chat.id: chat,
                            };
                            final inbox = active
                                .where((chat) => !filedIds.contains(chat.id))
                                .toList();
                            if (_inboxOrder != _InboxOrder.recent) {
                              inbox.sort((left, right) {
                                if (left.isPinned != right.isPinned) {
                                  return left.isPinned ? -1 : 1;
                                }
                                final comparison = switch (_inboxOrder) {
                                  _InboxOrder.unread =>
                                    right.unreadCount.compareTo(
                                      left.unreadCount,
                                    ),
                                  _InboxOrder.name =>
                                    left
                                        .displayTitle(currentUserId)
                                        .toLowerCase()
                                        .compareTo(
                                          right
                                              .displayTitle(currentUserId)
                                              .toLowerCase(),
                                        ),
                                  _InboxOrder.recent => 0,
                                };
                                return comparison == 0
                                    ? _conversationActivityAt(
                                        right,
                                      ).compareTo(_conversationActivityAt(left))
                                    : comparison;
                              });
                            }

                            Widget list(
                              List<ChatConversation> chats,
                              String id,
                              String emptyText,
                            ) {
                              return _buildConversationList(
                                conversations: chats,
                                storageId: id,
                                emptyText: emptyText,
                                currentUserId: currentUserId,
                                appearance: appearance,
                                isDark: isDark,
                              );
                            }

                            return DefaultTabController(
                              key: const ValueKey(
                                'chat_home_chats_tab_controller',
                              ),
                              length: 6,
                              child: Column(
                                children: [
                                  _collapsibleSearch(
                                    Builder(
                                      builder: (context) => _buildSearchBar(
                                        isDark: isDark,
                                        colorScheme: colorScheme,
                                        hintText: 'ابحث في المحادثات',
                                        trailing: _buildInboxOrderButton(
                                          context,
                                        ),
                                      ),
                                    ),
                                  ),
                                  _buildPillTabBar(
                                    [
                                      'الكل',
                                      'غير مقروء',
                                      'مباشر',
                                      'المجموعات',
                                      'المفضلة',
                                      'المؤرشفة',
                                    ],
                                    appearance,
                                    badges: [
                                      0,
                                      active
                                          .where((c) => c.unreadCount > 0)
                                          .length,
                                      active
                                          .where(
                                            (c) =>
                                                c.type == 'direct' &&
                                                c.unreadCount > 0,
                                          )
                                          .length,
                                      0,
                                      0,
                                      0,
                                    ],
                                  ),
                                  Expanded(
                                    child: TabBarView(
                                      children: [
                                        _buildConversationList(
                                          conversations: inbox,
                                          storageId: 'inbox',
                                          emptyText: searchQuery.isEmpty
                                              ? 'ابدأ محادثة من زر الكتابة.'
                                              : 'لا توجد محادثات تطابق البحث.',
                                          currentUserId: currentUserId,
                                          appearance: appearance,
                                          isDark: isDark,
                                          folders: folders,
                                          activeById: activeById,
                                          allowFolderDrop: searchQuery.isEmpty,
                                        ),
                                        list(
                                          active
                                              .where(
                                                (chat) => chat.unreadCount > 0,
                                              )
                                              .toList(),
                                          'unread',
                                          'لا توجد محادثات غير مقروءة.',
                                        ),
                                        list(
                                          active
                                              .where(
                                                (chat) => chat.type == 'direct',
                                              )
                                              .toList(),
                                          'direct',
                                          'لا توجد محادثات مباشرة.',
                                        ),
                                        RoomsScreen(
                                          currentUser: authUser,
                                          conversations: _filterConversations(
                                            overview.roomConversations,
                                            currentUserId,
                                          ),
                                        ),
                                        list(
                                          conversations
                                              .where((chat) => chat.isFavorite)
                                              .toList(),
                                          'favorites',
                                          'لا توجد محادثات مفضلة.',
                                        ),
                                        list(
                                          conversations
                                              .where((chat) => chat.isArchived)
                                              .toList(),
                                          'archive',
                                          'لا توجد محادثات مؤرشفة.',
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ),
            ),
          ],
        ),
      )),
    );
  }

  Widget _buildConversationList({
    required List<ChatConversation> conversations,
    required String storageId,
    required String emptyText,
    required String currentUserId,
    required ChatResolvedAppearance appearance,
    required bool isDark,
    List<ChatFolder> folders = const [],
    Map<String, ChatConversation> activeById = const {},
    bool allowFolderDrop = false,
  }) {
    final headerCount = folders.length + (allowFolderDrop ? 1 : 0);
    final firstPopulatedFolderId = conversations.isEmpty
        ? folders
              .where((folder) => folder.conversationIds.any(activeById.containsKey))
              .firstOrNull
              ?.id
        : null;
    final rowIndices = {
      for (var i = 0; i < folders.length; i++) 'folder:${folders[i].id}': i,
      for (var i = 0; i < conversations.length; i++)
        'chat:${conversations[i].id}': headerCount + i,
    };

    Widget row(ChatConversation conversation) => _ConversationCard(
      key: ValueKey('chat:${conversation.id}'),
      conversation: conversation,
      currentUserId: currentUserId,
      typingPreviewText: _typingPreviewText(conversation),
      appearance: appearance,
      isDark: isDark,
      onTap: () => _openConversation(conversation),
      onTogglePin: () => _updateConversationPreferences(
        conversation,
        isPinned: !conversation.isPinned,
      ),
      onToggleMute: () => _handleMuteToggle(conversation),
      onToggleFavorite: () => _updateConversationPreferences(
        conversation,
        isFavorite: !conversation.isFavorite,
      ),
      onDeleteConversation: () => _deleteConversation(conversation),
      onToggleArchive: () => _toggleArchive(conversation),
      onMarkRead: () => _markConversationsRead([conversation]),
    );

    return RefreshIndicator(
      onRefresh: () async {
        await ref.read(chatOverviewControllerProvider.notifier).refresh();
        if (allowFolderDrop && mounted) {
          await ref.read(chatFoldersProvider.notifier).refresh();
        }
      },
      child: ListView.builder(
        key: PageStorageKey(storageId),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: 4, bottom: 20),
        findChildIndexCallback: (key) =>
            key is ValueKey<String> ? rowIndices[key.value] : null,
        itemCount:
            headerCount +
            conversations.length +
            (conversations.isEmpty && folders.isEmpty ? 1 : 0),
        itemBuilder: (context, index) {
          if (index < folders.length) {
            final folder = folders[index];
            return ChatFolderInlineItem(
              key: ValueKey('folder:${folder.id}'),
              folder: folder,
              initiallyExpanded: folder.id == firstPopulatedFolderId,
              currentUserId: currentUserId,
              conversations: folder.conversationIds
                  .map((id) => activeById[id])
                  .whereType<ChatConversation>()
                  .toList(),
              buildConversation: row,
            );
          }
          if (index < headerCount) return const ChatFolderDropZone();
          if (conversations.isEmpty) {
            return _InlineEmptyState(
              label: emptyText,
              appearance: appearance,
              isDark: isDark,
            );
          }
          return row(conversations[index - headerCount]);
        },
      ),
    );
  }

  Widget _buildInboxOrderButton(BuildContext context) {
    return PopupMenuButton<_InboxOrder>(
      tooltip: AppStrings.current('ترتيب المحادثات'),
      initialValue: _inboxOrder,
      icon: Icon(
        _inboxOrder == _InboxOrder.recent
            ? Icons.swap_vert_rounded
            : _inboxOrder.icon,
        size: 20,
        color: _inboxOrder == _InboxOrder.recent
            ? const Color(0xFF8E8E93)
            : Theme.of(context).colorScheme.primary,
      ),
      itemBuilder: (context) => [
        for (final order in _InboxOrder.values)
          CheckedPopupMenuItem(
            value: order,
            checked: order == _inboxOrder,
            child: AppText(order.label),
          ),
      ],
      onSelected: (order) {
        setState(() => _inboxOrder = order);
        DefaultTabController.of(context).animateTo(0);
      },
    );
  }

  /// Telegram-style folder strip: plain labels, a rounded underline under
  /// the current folder and a small unread badge where it matters.
  Widget _buildPillTabBar(
    List<String> tabTitles,
    ChatResolvedAppearance appearance, {
    List<int> badges = const [],
  }) {
    final colors = Theme.of(context).colorScheme;
    // Short folder lists share the width; longer ones scroll like Telegram.
    final scrollable = tabTitles.length > 4;
    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: colors.onSurface.withValues(alpha: 0.07),
            width: 0.8,
          ),
        ),
      ),
      child: TabBar(
        isScrollable: scrollable,
        tabAlignment: scrollable ? TabAlignment.start : TabAlignment.fill,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        labelPadding: const EdgeInsets.symmetric(horizontal: 12),
        indicatorSize: TabBarIndicatorSize.label,
        indicator: UnderlineTabIndicator(
          borderSide: BorderSide(width: 3, color: appearance.accent),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
        ),
        dividerHeight: 0,
        overlayColor: WidgetStateProperty.all(Colors.transparent),
        labelColor: appearance.accent,
        unselectedLabelColor: colors.onSurfaceVariant,
        labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
        tabs: [
          for (var i = 0; i < tabTitles.length; i++)
            Tab(
              height: 42,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: AppText(
                      tabTitles[i],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (i < badges.length && badges[i] > 0) ...[
                    const SizedBox(width: 5),
                    Container(
                      constraints: const BoxConstraints(minWidth: 18),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: appearance.accent,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Text(
                        badges[i] > 99 ? '99+' : '${badges[i]}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSearchBar({
    required bool isDark,
    required ColorScheme colorScheme,
    required String hintText,
    bool directory = false,
    Widget? trailing,
  }) {
    final controller = directory
        ? _directorySearchController
        : _searchController;
    final focusNode = directory ? _directorySearchFocusNode : _searchFocusNode;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 16, 6),
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        decoration: BoxDecoration(
          color: isDark
              ? const Color(0xFF1C1C1E)
              : const Color(0xFFE5E5EA).withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(12),
        ),
        child: TextField(
          controller: controller,
          focusNode: focusNode,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => focusNode.unfocus(),
          style: TextStyle(
            fontSize: 14.5,
            color: isDark ? Colors.white : const Color(0xFF0F172A),
          ),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: context.tr(hintText),
            hintStyle: TextStyle(
              fontSize: 14,
              color: isDark ? Colors.white38 : colorScheme.onSurfaceVariant,
            ),
            prefixIcon: const Icon(
              Icons.search_rounded,
              size: 20,
              color: Color(0xFF8E8E93),
            ),
            suffixIcon: controller.text.trim().isEmpty
                ? trailing
                : IconButton(
                    tooltip: AppStrings.current('مسح البحث'),
                    icon: const Icon(
                      Icons.cancel_rounded,
                      size: 18,
                      color: Color(0xFF8E8E93),
                    ),
                    onPressed: () {
                      controller.clear();
                      setState(() {});
                    },
                  ),
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            filled: false,
            contentPadding: const EdgeInsets.symmetric(vertical: 10),
            isDense: true,
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Apple Minimalist Navigation & Menu Components
// ─────────────────────────────────────────────────────────────────────────────

class _MobileTabTransition extends StatelessWidget {
  const _MobileTabTransition({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 165),
      curve: Curves.easeOutCubic,
      tween: Tween(begin: 0, end: 1),
      child: child,
      builder: (context, value, child) => Transform.translate(
        offset: Offset(0, (1 - value) * 6),
        child: Opacity(opacity: 0.78 + value * 0.22, child: child),
      ),
    );
  }
}

class _AppleBottomNavigationBar extends StatelessWidget {
  const _AppleBottomNavigationBar({
    required this.currentIndex,
    required this.onTap,
    required this.totalUnread,
    required this.accentColor,
    required this.isDark,
  });

  final int currentIndex;
  final ValueChanged<int> onTap;
  final int totalUnread;
  final Color accentColor;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 210);
    final items = [
      _NavTabItem(
        label: 'المحادثات',
        icon: CupertinoIcons.chat_bubble_2,
        activeIcon: CupertinoIcons.chat_bubble_2_fill,
        badgeCount: totalUnread,
      ),
      const _NavTabItem(
        label: 'الدليل',
        icon: CupertinoIcons.person_2,
        activeIcon: CupertinoIcons.person_2_fill,
      ),
      const _NavTabItem(
        label: 'المستندات',
        icon: CupertinoIcons.folder,
        activeIcon: CupertinoIcons.folder_fill,
      ),
      const _NavTabItem(
        label: 'الإعدادات',
        icon: CupertinoIcons.gear_alt,
        activeIcon: CupertinoIcons.gear_alt_fill,
      ),
    ];

    final surface = isDark ? const Color(0xFF1C1C1E) : colors.surface;
    final inactive = colors.onSurfaceVariant;
    return ColoredBox(
      color: isDark ? Colors.black : const Color(0xFFF2F2F7),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Material(
              color: surface,
              borderRadius: BorderRadius.circular(24),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Row(
                  children: [
                    for (var index = 0; index < items.length; index++)
                      Expanded(
                        child: Semantics(
                          selected: currentIndex == index,
                          button: true,
                          label: context.tr(items[index].label),
                          value: items[index].badgeCount > 0
                              ? context.tr(
                                  '${items[index].badgeCount} غير مقروءة',
                                )
                              : null,
                          onTap: () {
                            if (currentIndex == index) return;
                            HapticFeedback.selectionClick();
                            onTap(index);
                          },
                          excludeSemantics: true,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(19),
                            onTap: () {
                              if (currentIndex == index) return;
                              HapticFeedback.selectionClick();
                              onTap(index);
                            },
                            child: AnimatedContainer(
                              duration: duration,
                              curve: Curves.easeOutCubic,
                              padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 3),
                              decoration: BoxDecoration(
                                color: currentIndex == index
                                    ? accentColor.withValues(alpha: isDark ? 0.25 : 0.12)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(19),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Badge(
                                    isLabelVisible: items[index].badgeCount > 0,
                                    label: AppText(items[index].badgeCount > 99 ? '99+' : '${items[index].badgeCount}'),
                                    child: AnimatedSwitcher(
                                      duration: duration,
                                      transitionBuilder: (child, animation) => FadeTransition(
                                        opacity: animation,
                                        child: ScaleTransition(
                                          scale: Tween(begin: 0.86, end: 1.0).animate(animation),
                                          child: child,
                                        ),
                                      ),
                                      child: Icon(
                                        currentIndex == index ? items[index].activeIcon : items[index].icon,
                                        key: ValueKey(currentIndex == index),
                                        size: 22,
                                        color: currentIndex == index ? accentColor : inactive,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  AppText(
                                    context.tr(items[index].label),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: currentIndex == index ? FontWeight.w700 : FontWeight.w500,
                                      color: currentIndex == index ? colors.onSurface : inactive,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavTabItem {
  const _NavTabItem({
    required this.label,
    required this.icon,
    required this.activeIcon,
    this.badgeCount = 0,
  });

  final String label;
  final IconData icon;
  final IconData activeIcon;
  final int badgeCount;
}



class _HomeSectionHeader extends StatelessWidget {
  const _HomeSectionHeader({
    required this.title,
    required this.subtitle,
    required this.appearance,
    required this.isDark,
  });

  final String title;
  final String subtitle;
  final ChatResolvedAppearance appearance;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppText(
            title,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
              color: isDark ? Colors.white : const Color(0xFF162534),
            ),
          ),
          const SizedBox(height: 4),
          AppText(
            subtitle,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: isDark
                  ? Colors.white60
                  : Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            width: 56,
            height: 3,
            decoration: BoxDecoration(
              color: appearance.accent.withValues(alpha: 0.68),
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ],
      ),
    );
  }
}

class _InlineEmptyState extends StatelessWidget {
  const _InlineEmptyState({
    required this.label,
    required this.appearance,
    required this.isDark,
  });

  final String label;
  final ChatResolvedAppearance appearance;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: appearance.accent.withValues(alpha: isDark ? 0.16 : 0.08),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.chat_bubble_outline_rounded,
                size: 26,
                color: appearance.accent,
              ),
            ),
            const SizedBox(height: 14),
            AppText(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: isDark ? Colors.white60 : const Color(0xFF64748B),
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DepartmentDirectorySection extends StatelessWidget {
  const _DepartmentDirectorySection({
    required this.title,
    required this.subtitle,
    required this.accent,
    required this.appearance,
    required this.isDark,
    required this.users,
    required this.conversationForUser,
    required this.onUserTap,
    this.icon = Icons.apartment_rounded,
  });

  final String title;
  final String subtitle;
  final Color accent;
  final ChatResolvedAppearance appearance;
  final bool isDark;
  final List<ChatDirectoryUser> users;
  final ChatConversation? Function(ChatDirectoryUser user) conversationForUser;
  final Future<void> Function(ChatDirectoryUser user) onUserTap;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Container(
        decoration: BoxDecoration(
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.05 : 0.02),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Material(
          color: isDark ? colorScheme.surfaceContainer : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(28),
            side: BorderSide(
              color: isDark
                  ? colorScheme.outlineVariant.withValues(alpha: 0.3)
                  : const Color(0xFFF1F5F9),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 4,
              ),
              childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              initiallyExpanded: false,
              leading: CircleAvatar(
                backgroundColor: accent.withValues(alpha: 0.12),
                child: Icon(icon, color: accent),
              ),
              title: AppText(
                title,
                style: Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
              ),
              subtitle: AppText('$subtitle • ${users.length} شخص'),
              children: [
                for (final user in users)
                  Padding(
                    padding: EdgeInsets.zero,
                    child: _DirectoryUserTile(
                      user: user,
                      accent: accent,
                      appearance: appearance,
                      isDark: isDark,
                      existingConversation: conversationForUser(user),
                      onTap: () => onUserTap(user),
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

class _DirectoryUserTile extends StatelessWidget {
  const _DirectoryUserTile({
    required this.user,
    required this.accent,
    required this.appearance,
    required this.isDark,
    required this.existingConversation,
    required this.onTap,
  });

  final ChatDirectoryUser user;
  final Color accent;
  final ChatResolvedAppearance appearance;
  final bool isDark;
  final ChatConversation? existingConversation;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final hasConversation = existingConversation != null;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Ink(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: isDark ? colorScheme.surfaceContainer : Colors.white,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: isDark
                    ? colorScheme.outlineVariant.withValues(alpha: 0.3)
                    : const Color(0xFFF1F5F9),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.05 : 0.02),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              children: [
                Stack(
                  children: [
                    ChatAvatar(
                      radius: 22,
                      backgroundColor: accent.withValues(alpha: 0.14),
                      avatarUrl: user.avatarUrl,
                      fallback: AppText(
                        _avatarLabel(user.displayName),
                        style: TextStyle(
                          color: accent,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    PositionedDirectional(
                      end: 0,
                      bottom: 0,
                      child: Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: _presenceColor(user.presenceStatus),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: colorScheme.surface,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppText(
                        user.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      AppText(
                        '@${user.username} • ${_presenceText(user)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: hasConversation
                        ? appearance.accent.withValues(alpha: 0.16)
                        : colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: AppText(
                    hasConversation ? 'فتح' : 'ابدأ شات',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: hasConversation ? accent : colorScheme.primary,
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

class _ConversationCard extends ConsumerStatefulWidget {
  const _ConversationCard({
    super.key,
    required this.conversation,
    required this.currentUserId,
    this.typingPreviewText,
    required this.appearance,
    required this.isDark,
    required this.onTap,
    required this.onTogglePin,
    required this.onToggleMute,
    required this.onToggleFavorite,
    required this.onDeleteConversation,
    required this.onToggleArchive,
    required this.onMarkRead,
  });

  final ChatConversation conversation;
  final String currentUserId;
  final String? typingPreviewText;
  final ChatResolvedAppearance appearance;
  final bool isDark;
  final VoidCallback onTap;
  final VoidCallback onTogglePin;
  final VoidCallback onToggleMute;
  final VoidCallback onToggleFavorite;
  final VoidCallback onDeleteConversation;
  final VoidCallback onToggleArchive;
  final VoidCallback onMarkRead;

  @override
  ConsumerState<_ConversationCard> createState() => _ConversationCardState();
}

class _ConversationCardState extends ConsumerState<_ConversationCard> {
  bool _didDragMove = false;
  Offset? _dragStartPos;

  String _directPeerName(ChatDirectoryUser user) {
    if (user.fullName.trim().isNotEmpty) return user.fullName.trim();
    return user.username;
  }

  String _avatarLabel(String title) {
    if (title.isEmpty) return '?';
    return title.characters.first.toUpperCase();
  }

  ChatDirectoryUser? _directPeer() {
    return widget.conversation.members
        .where((m) => m.id != widget.currentUserId)
        .firstOrNull;
  }

  Color _presenceColor(String status) {
    switch (status) {
      case 'online':
        return Colors.green;
      case 'away':
        return Colors.orange;
      case 'dnd':
        return Colors.red;
      default:
        return Colors.grey;
    }
  }

  String _localizedConversationPreview(BuildContext context) {
    final conversation = widget.conversation;
    final last = conversation.lastMessage;
    if (last == null) {
      return context.tr(
        conversation.isSelfChat(widget.currentUserId)
            ? 'الملاحظات، الروابط، والمستندات المحفوظة'
            : 'ابدأ المحادثة الآن',
      );
    }
    final placeholder = _lastMessagePlaceholder(last.messageType);
    final isSystemLabel = switch (last.messageType) {
      'system' => last.content == placeholder || last.content == 'تم حذف رسالة',
      'poll' || 'checklist' => last.content == placeholder,
      _ => false,
    };
    final body = last.content.isEmpty
        ? context.tr(placeholder)
        : isSystemLabel
        ? context.tr(last.content)
        : last.content;
    final isMe = last.senderId != null && last.senderId == widget.currentUserId;
    if (conversation.type == 'direct' ||
        last.senderName.trim().isEmpty ||
        isMe) {
      return body;
    }
    return '${last.senderName}: $body';
  }

  Widget? _buildStatusIcon() {
    if (widget.typingPreviewText != null) return null;
    final last = widget.conversation.lastMessage;
    if (last == null) return null;

    final myId = widget.currentUserId.trim().isNotEmpty
        ? widget.currentUserId.trim()
        : (ref.read(authControllerProvider).valueOrNull?.id.trim() ??
            ref.read(currentUserProvider)?.id.trim() ??
            '');

    bool isMine = false;
    if (widget.conversation.isSelfChat(myId)) {
      isMine = true;
    } else if (last.status == 'pending' ||
        (last.id != null && last.id!.startsWith('temp_'))) {
      isMine = true;
    } else {
      final senderId = (last.senderId ?? '').trim();
      if (myId.isNotEmpty && senderId.isNotEmpty && senderId == myId) {
        isMine = true;
      } else if (widget.conversation.type == 'direct') {
        final others = widget.conversation.members
            .where((m) => m.id.trim() != myId)
            .toList();
        if (others.length == 1) {
          final peerId = others.first.id.trim();
          if (peerId.isNotEmpty && senderId.isNotEmpty) {
            isMine = senderId != peerId;
          }
        }
      }
    }

    if (!isMine) {
      return null;
    }

    // 1. Pending (in outbox or waiting for network) -> Clock icon
    if (last.status == 'pending' ||
        (last.id != null && last.id!.startsWith('temp_'))) {
      return const Icon(
        Icons.access_time_rounded,
        size: 13.5,
        color: Color(0xFF8696A0), // Pending Clock (WhatsApp slate grey)
      );
    }

    // 2. Failed -> Error icon
    if (last.status == 'failed') {
      return const Icon(
        Icons.error_outline_rounded,
        size: 14.5,
        color: Color(0xFFEF4444), // Failed Vivid Red
      );
    }

    // 3. Seen / Read -> WhatsApp / Telegram Iconic Sky Blue Double Check
    if (last.isSeenByAny(myId) || widget.conversation.isSelfChat(myId)) {
      return const Icon(
        Icons.done_all_rounded,
        size: 16.0,
        color: Color(0xFF53BDEB), // WhatsApp Sky Blue Double Check
      );
    }

    // 4. Delivered -> WhatsApp Grey Double Check
    if (last.isDeliveredToAny(myId)) {
      return const Icon(
        Icons.done_all_rounded,
        size: 16.0,
        color: Color(0xFF8696A0), // Delivered Grey Double Check
      );
    }

    // 5. Sent -> Single Grey Check
    return const Icon(
      Icons.done_rounded,
      size: 16.0,
      color: Color(0xFF8696A0), // Single Grey Check
    );
  }

  Color _conversationAccent(String type) {
    if (widget.conversation.isSelfChat(widget.currentUserId)) {
      return const Color(0xFF5856D6);
    }
    switch (type) {
      case 'direct':
        return const Color(0xFF3B82F6);
      case 'group':
        return const Color(0xFF10B981);
      case 'department':
        return const Color(0xFF8B5CF6);
      case 'branch':
        return const Color(0xFFF59E0B);
      case 'broadcast':
        return const Color(0xFFEC4899);
      default:
        return const Color(0xFF6B7280);
    }
  }

  void _showActionMenu(BuildContext context) {
    final folders = ref.read(chatFoldersProvider).valueOrNull ?? [];
    final inFolders = folders
        .where((f) => f.conversationIds.contains(widget.conversation.id))
        .toList();

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Material(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(20),
          clipBehavior: Clip.antiAlias,
          child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.conversation.unreadCount > 0)
              ListTile(
                leading: const Icon(Icons.mark_chat_read_outlined),
                title: const AppText(
                  'تعليم كمقروءة',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                onTap: () {
                  Navigator.pop(context);
                  widget.onMarkRead();
                },
              ),
            ListTile(
              leading: Icon(
                widget.conversation.isArchived
                    ? Icons.unarchive_outlined
                    : Icons.archive_outlined,
              ),
              title: AppText(
                widget.conversation.isArchived
                    ? 'إلغاء الأرشفة'
                    : 'أرشفة المحادثة',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              onTap: () {
                Navigator.pop(context);
                widget.onToggleArchive();
              },
            ),
            ListTile(
              leading: Icon(
                widget.conversation.isPinned
                    ? Icons.push_pin_rounded
                    : Icons.push_pin_outlined,
              ),
              title: AppText(
                widget.conversation.isPinned ? 'إلغاء التثبيت' : 'تثبيت المحادثة',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              onTap: () {
                Navigator.pop(context);
                widget.onTogglePin();
              },
            ),
            Divider(
              height: 0.5,
              thickness: 0.5,
              indent: 56,
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.3),
            ),
            ListTile(
              leading: Icon(
                widget.conversation.isEffectivelyMuted
                    ? Icons.volume_off_rounded
                    : Icons.volume_up_outlined,
              ),
              title: AppText(
                widget.conversation.isEffectivelyMuted
                    ? 'إلغاء كتم الصوت'
                    : 'كتم المحادثة...',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              onTap: () {
                Navigator.pop(context);
                widget.onToggleMute();
              },
            ),
            Divider(
              height: 0.5,
              thickness: 0.5,
              indent: 56,
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.3),
            ),
            ListTile(
              leading: Icon(
                widget.conversation.isFavorite
                    ? Icons.star_rounded
                    : Icons.star_outline_rounded,
                color: widget.conversation.isFavorite
                    ? const Color(0xFFFFB020)
                    : null,
              ),
              title: AppText(
                widget.conversation.isFavorite
                    ? 'إزالة من المفضلة'
                    : 'إضافة إلى المفضلة',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              onTap: () {
                Navigator.pop(context);
                widget.onToggleFavorite();
              },
            ),
            Divider(
              height: 0.5,
              thickness: 0.5,
              indent: 56,
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.3),
            ),
            ListTile(
              leading: const Icon(
                Icons.folder_outlined,
                color: Color(0xFF007AFF),
              ),
              title: AppText(
                inFolders.isNotEmpty ? 'إدارة المجلدات' : 'نقل إلى مجلد...',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: inFolders.isNotEmpty
                  ? AppText(
                      'في: ${inFolders.map((f) => f.name).join('، ')}',
                      style: const TextStyle(fontSize: 12),
                    )
                  : null,
              onTap: () {
                Navigator.pop(context);
                _showMoveToFolderSheet(context);
              },
            ),
            Divider(
              height: 0.5,
              thickness: 0.5,
              indent: 56,
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.3),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded, color: Colors.red),
              title: const AppText(
                'مسح/مغادرة',
                style: TextStyle(color: Colors.red, fontWeight: FontWeight.w600),
              ),
              onTap: () {
                Navigator.pop(context);
                widget.onDeleteConversation();
              },
            ),
          ],
        ),
      ),
    ),
  );
  }

  void _showMoveToFolderSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Consumer(
        builder: (context, ref, _) {
          final folders = ref.watch(chatFoldersProvider).valueOrNull ?? [];

          return Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            padding: const EdgeInsets.symmetric(vertical: 16),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const AppText(
                        'اختر مجلداً للمحادثة',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.pop(sheetContext),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                if (folders.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 20, vertical: 24),
                    child: Center(
                      child: AppText(
                        'لا توجد مجلدات حالياً.\nيمكنك إنشاء مجلد جديد من القائمة أو زر (+).',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.grey),
                      ),
                    ),
                  )
                else
                  ...folders.map((folder) {
                    final isMember =
                        folder.conversationIds.contains(widget.conversation.id);
                    return ListTile(
                      leading: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: const Color(0xFF007AFF).withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.folder_rounded,
                          color: Color(0xFF007AFF),
                        ),
                      ),
                      title: AppText(
                        folder.name,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      trailing: isMember
                          ? const Icon(
                              Icons.check_circle_rounded,
                              color: Color(0xFF34C759),
                            )
                          : const Icon(
                              Icons.radio_button_unchecked_rounded,
                              color: Colors.grey,
                            ),
                      onTap: () async {
                        await ref
                            .read(chatFoldersProvider.notifier)
                            .updateFolderMembership(
                              folderId: folder.id,
                              conversationId: widget.conversation.id,
                              add: !isMember,
                            );
                        HapticFeedback.lightImpact();
                      },
                    );
                  }),
                const SizedBox(height: 8),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final peer = widget.conversation.type == 'direct' ? _directPeer() : null;
    final title = widget.conversation.displayTitle(widget.currentUserId);
    final String tooltipMessage = (peer?.jobTitle.trim().isNotEmpty == true)
        ? '$title\n💼 ${peer!.jobTitle.trim()}'
        : (peer != null && peer.branchCode.isNotEmpty
            ? '$title • فرع ${peer.branchCode}'
            : title);
    final typingPreview = widget.typingPreviewText;
    final preview = typingPreview == null
        ? _localizedConversationPreview(context)
        : context.tr(typingPreview);
    final accent = _conversationAccent(widget.conversation.type);
    final colorScheme = Theme.of(context).colorScheme;
    final isTypingPreview = widget.typingPreviewText != null;
    final hasUnread = widget.conversation.unreadCount > 0;

    return LongPressDraggable<ChatConversation>(
      data: widget.conversation,
      delay: const Duration(milliseconds: 240),
      onDragStarted: () {
        HapticFeedback.mediumImpact();
        ChatFolderDropZone.dragActive.value = true;
        setState(() {
          _didDragMove = false;
          _dragStartPos = null;
        });
      },
      onDragUpdate: (details) {
        _dragStartPos ??= details.globalPosition;
        if ((details.globalPosition - _dragStartPos!).distance > 12) {
          _didDragMove = true;
        }
      },
      onDragEnd: (_) => ChatFolderDropZone.dragActive.value = false,
      onDragCompleted: () {
        HapticFeedback.lightImpact();
      },
      onDraggableCanceled: (velocity, offset) {
        if (!_didDragMove && mounted) {
          _showActionMenu(context);
        }
      },
      feedback: Material(
        elevation: 10,
        shadowColor: Colors.black.withValues(alpha: 0.25),
        borderRadius: BorderRadius.circular(16),
        child: Container(
          width: MediaQuery.of(context).size.width * 0.85,
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
          decoration: BoxDecoration(
            color: colorScheme.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: colorScheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          child: Row(
            children: [
              if (widget.conversation.isSelfChat(widget.currentUserId))
                Container(
                  width: 44,
                  height: 44,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      colors: [Color(0xFF5856D6), Color(0xFF007AFF)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: const Icon(
                    Icons.bookmark_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                )
              else
                ChatAvatar(
                  radius: 22,
                  backgroundColor: accent.withValues(alpha: 0.14),
                  avatarUrl: (widget.conversation.type == 'direct' ? peer?.avatarUrl : widget.conversation.avatarUrl) ?? widget.conversation.avatarUrl ?? peer?.avatarUrl,
                  fallback: AppText(
                    peer != null
                        ? _avatarLabel(peer.displayName)
                        : _avatarLabel(title),
                    style: TextStyle(
                      color: accent,
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                    ),
                  ),
                ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppText(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      preview,
                      style: TextStyle(
                        color: colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              Icon(Icons.drive_file_move_rounded, color: accent, size: 22),
            ],
          ),
        ),
      ),
      childWhenDragging: Opacity(
        opacity: 0.35,
        child: _buildItem(
          context,
          peer,
          title,
          preview,
          accent,
          colorScheme,
          isTypingPreview,
          hasUnread,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          splashColor: widget.appearance.accent.withValues(alpha: 0.08),
          highlightColor: widget.appearance.accent.withValues(alpha: 0.04),
          child: _buildItem(
            context,
            peer,
            title,
            preview,
            accent,
            colorScheme,
            isTypingPreview,
            hasUnread,
          ),
        ),
      ),
    );
  }

    Widget _buildItem(
    BuildContext context,
    ChatDirectoryUser? peer,
    String title,
    String preview,
    Color accent,
    ColorScheme colorScheme,
    bool isTypingPreview,
    bool hasUnread,
  ) {
    final statusIcon = _buildStatusIcon();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  if (widget.conversation.isSelfChat(widget.currentUserId))
                    Container(
                      width: 52,
                      height: 52,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          colors: [Color(0xFF5856D6), Color(0xFF007AFF)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                      ),
                      child: const Icon(
                        Icons.bookmark_rounded,
                        color: Colors.white,
                        size: 26,
                      ),
                    )
                  else
                    ChatAvatar(
                      radius: 26,
                      backgroundColor: accent.withValues(alpha: 0.14),
                      avatarUrl: (widget.conversation.type == 'direct' ? peer?.avatarUrl : widget.conversation.avatarUrl) ?? widget.conversation.avatarUrl ?? peer?.avatarUrl,
                      fallback: AppText(
                        peer != null
                            ? _avatarLabel(peer.displayName)
                            : _avatarLabel(title),
                        style: TextStyle(
                          color: accent,
                          fontWeight: FontWeight.w800,
                          fontSize: 20,
                        ),
                      ),
                    ),
                  if (peer != null && !widget.conversation.isSelfChat(widget.currentUserId))
                    PositionedDirectional(
                      end: 0,
                      bottom: 0,
                      child: Container(
                        width: 14,
                        height: 14,
                        decoration: BoxDecoration(
                          color: _presenceColor(peer.presenceStatus),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: colorScheme.surface,
                            width: 2.5,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: AppText(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 15.5,
                                  color: colorScheme.onSurface,
                                ),
                          ),
                        ),
                        if (widget.conversation.isPinned) ...[
                          const SizedBox(width: 4),
                          Icon(
                            Icons.push_pin_rounded,
                            size: 14,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ],
                        if (widget.conversation.isFavorite) ...[
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.star_rounded,
                            size: 14,
                            color: Color(0xFFFFB020),
                          ),
                        ],
                        if (widget.conversation.isEffectivelyMuted) ...[
                          const SizedBox(width: 4),
                          Icon(
                            Icons.volume_off_rounded,
                            size: 14,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ],
                        const SizedBox(width: 8),
                        AppText(
                          formatChatListTimestamp(
                            widget.conversation.lastMessage?.createdAt ??
                                widget.conversation.updatedAt,
                          ),
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: hasUnread
                                ? widget.appearance.unreadBadgeColor
                                : colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
                            fontWeight: hasUnread
                                ? FontWeight.w700
                                : FontWeight.w500,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (statusIcon != null) ...[
                          statusIcon,
                          const SizedBox(width: 4),
                        ],
                        Expanded(
                          child: _ChatPreviewText(
                            preview: preview,
                            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: isTypingPreview
                                  ? widget.appearance.accent
                                  : hasUnread
                                      ? colorScheme.onSurface
                                      : colorScheme.onSurfaceVariant,
                              fontWeight: hasUnread || isTypingPreview
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              fontSize: 13.5,
                              height: 1.25,
                            ),
                          ),
                        ),
                        if (hasUnread) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            constraints: const BoxConstraints(
                              minWidth: 20,
                              minHeight: 20,
                            ),
                            decoration: BoxDecoration(
                              color: widget.appearance.unreadBadgeColor,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            alignment: Alignment.center,
                            child: AppText(
                              "${widget.conversation.unreadCount}",
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                height: 1.1,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 78.0),
          child: Divider(
            height: 0.5,
            thickness: 0.5,
            color: colorScheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
      ],
    );
  }
}

class _HeaderIconButton extends StatelessWidget {
  const _HeaderIconButton({
    required this.tooltip,
    required this.icon,
    required this.appearance,
    required this.isDark,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final ChatResolvedAppearance appearance;
  final bool isDark;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon),
      style: IconButton.styleFrom(foregroundColor: appearance.accent),
    );
  }
}

class _HeaderMoreButton extends ConsumerWidget {
  const _HeaderMoreButton({
    required this.appearance,
    required this.isDark,
    required this.onSelected,
    required this.showAdmin,
    required this.themeMode,
  });

  final ChatResolvedAppearance appearance;
  final bool isDark;
  final ValueChanged<String> onSelected;
  final bool showAdmin;
  final ThemeMode themeMode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = Theme.of(context).colorScheme;
    final pendingDownloads = ref.watch(chatPendingDownloadCountProvider);
    final unreadTotal =
        ref.watch(chatOverviewControllerProvider).valueOrNull?.totalUnread ?? 0;

    PopupMenuItem<String> action(
      String value,
      IconData icon,
      String label, {
      Color? color,
      int? count,
    }) {
      final foreground = color ?? colors.onSurface;
      return PopupMenuItem(
        value: value,
        child: Row(
          children: [
            Icon(icon, size: 20, color: color ?? colors.onSurfaceVariant),
            const SizedBox(width: 12),
            Expanded(
              child: AppText(label, style: TextStyle(color: foreground)),
            ),
            if (count != null && count > 0) ...[
              const SizedBox(width: 8),
              AppText('$count', style: TextStyle(color: appearance.accent)),
            ],
          ],
        ),
      );
    }

    return PopupMenuButton<String>(
      tooltip: AppStrings.current('إجراءات المحادثات'),
      onSelected: onSelected,
      position: PopupMenuPosition.under,
      color: colors.surface,
      elevation: 3,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colors.outlineVariant),
      ),
      itemBuilder: (context) => [
        if (unreadTotal > 0)
          action(
            'markAllRead',
            Icons.mark_chat_read_outlined,
            'تعليم الكل كمقروء',
            count: unreadTotal,
          ),
        action(
          'chatFolders',
          CupertinoIcons.folder_badge_plus,
          'إنشاء مجلد محادثات',
        ),
        action(
          'downloads',
          Icons.download_outlined,
          'تنزيلات الشات',
          count: pendingDownloads,
        ),
        const PopupMenuDivider(),
        action('favoriteMessages', CupertinoIcons.star, 'الرسائل المفضلة'),
        action(
          'clipboardSync',
          CupertinoIcons.doc_on_clipboard,
          'الحافظة المشتركة',
        ),
        action('workspace', CupertinoIcons.briefcase, 'مساحة العمل والملاحظات'),
        action('appearance', CupertinoIcons.paintbrush, 'مظهر المحادثات'),
        action('theme', switch (themeMode) {
          ThemeMode.dark => Icons.dark_mode_outlined,
          ThemeMode.system => Icons.brightness_auto_outlined,
          ThemeMode.light => Icons.light_mode_outlined,
        }, 'تبديل الثيم'),
        if (showAdmin) action('admin', CupertinoIcons.shield, 'إدارة الشات'),
        const PopupMenuDivider(),
        action(
          'logout',
          Icons.logout_rounded,
          'تسجيل الخروج',
          color: colors.error,
        ),
      ],
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Center(
          child: Badge(
            isLabelVisible: pendingDownloads > 0,
            label: AppText(pendingDownloads > 99 ? '99+' : '$pendingDownloads'),
            child: Icon(Icons.more_horiz_rounded, color: appearance.accent),
          ),
        ),
      ),
    );
  }
}

class _ChatWorkspaceDrawer extends StatelessWidget {
  const _ChatWorkspaceDrawer({
    required this.user,
    required this.appearance,
    required this.isDark,
    required this.onSelected,
    required this.showAdmin,
    required this.themeMode,
  });

  final AppUser? user;
  final ChatResolvedAppearance appearance;
  final bool isDark;
  final ValueChanged<String> onSelected;
  final bool showAdmin;
  final ThemeMode themeMode;

  @override
  Widget build(BuildContext context) {
    final displayName = (user?.fullName.trim().isNotEmpty ?? false)
        ? user!.fullName.trim()
        : (user?.username ?? 'المحادثات');

    // Apple Style Colors
    final bgColor = isDark ? Colors.black : const Color(0xFFF2F2F7);
    final cardColor = isDark ? const Color(0xFF1C1C1E) : Colors.white;
    final textColor = isDark ? Colors.white : Colors.black;
    final subtitleColor = isDark
        ? const Color(0xFFEBEBF5).withOpacity(0.6)
        : const Color(0xFF8E8E93);
    final dividerColor = isDark
        ? const Color(0xFF38383A)
        : const Color(0xFFC6C6C8);
    final primaryColor = const Color(0xFF007AFF);

    return Drawer(
      backgroundColor: bgColor,
      surfaceTintColor: Colors.transparent,
      child: SafeArea(
        child: Column(
          children: [
            // User Profile Section (iOS Style Card)
            Container(
              margin: const EdgeInsets.fromLTRB(16, 20, 16, 16),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: cardColor,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                children: [
                  ChatAvatar(
                    radius: 28,
                    backgroundColor: appearance.accent.withOpacity(
                      isDark ? 0.2 : 0.1,
                    ),
                    avatarUrl: user?.avatarUrl,
                    fallback: AppText(
                      _avatarLabel(displayName),
                      style: TextStyle(
                        color: appearance.accent,
                        fontWeight: FontWeight.w600,
                        fontSize: 20,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AppText(
                          displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                            color: textColor,
                            letterSpacing: -0.5,
                          ),
                        ),
                        const SizedBox(height: 4),
                        AppText(
                          'مساحة العمل',
                          style: TextStyle(
                            fontSize: 14,
                            color: subtitleColor,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  // Core Features Group
                  _buildMenuGroup(
                    cardColor: cardColor,
                    dividerColor: dividerColor,
                    items: [
                      _MenuItem(
                        icon: Icons.chat_bubble_outline_rounded,
                        label: 'المحادثات',
                        onTap: () => onSelected('chat'),
                        iconColor: const Color(0xFF34C759), // Green
                      ),
                      _MenuItem(
                        icon: Icons.folder_open_rounded,
                        label: 'الملفات',
                        onTap: () => onSelected('files'),
                        iconColor: const Color(0xFF007AFF), // Blue
                      ),
                      _MenuItem(
                        icon: Icons.document_scanner_outlined,
                        label: 'اسكان الملفات',
                        onTap: () => onSelected('home'),
                        iconColor: const Color(0xFF5856D6), // Purple
                      ),
                      _MenuItem(
                        icon: Icons.desktop_mac_rounded,
                        label: 'إرسال للكمبيوتر',
                        onTap: () => onSelected('sendDesktop'),
                        iconColor: const Color(0xFFFF9500), // Orange
                      ),
                      if (user?.canScanItAssets == true ||
                          user?.canScanItSpareParts == true ||
                          user?.canScanItInventory == true)
                        _MenuItem(
                          icon: Icons.qr_code_scanner_rounded,
                          label: 'ماسح أصول IT',
                          onTap: () => onSelected('itAssetsScanner'),
                          iconColor: const Color(0xFF00C7BE), // Teal
                        ),
                    ],
                  ),
                  const SizedBox(height: 24),

                  // Personal Group
                  _buildMenuGroup(
                    cardColor: cardColor,
                    dividerColor: dividerColor,
                    items: [
                      _MenuItem(
                        icon: Icons.bookmark_rounded,
                        label: 'الرسائل المحفوظة',
                        onTap: () => onSelected('savedMessages'),
                        iconColor: const Color(0xFF5856D6), // Purple-blue
                      ),
                      _MenuItem(
                        icon: Icons.person_outline_rounded,
                        label: 'الملف الشخصي',
                        onTap: () => onSelected('profile'),
                        iconColor: const Color(0xFF8E8E93), // Gray
                      ),
                      _MenuItem(
                        icon: Icons.star_outline_rounded,
                        label: 'الرسائل المفضلة',
                        onTap: () => onSelected('favoriteMessages'),
                        iconColor: const Color(0xFFFFCC00), // Yellow
                      ),
                      _MenuItem(
                        icon: Icons.edit_note_rounded,
                        label: 'مساحة العمل والملاحظات',
                        onTap: () => onSelected('workspace'),
                        iconColor: const Color(0xFF5856D6),
                      ),
                      _MenuItem(
                        icon: Icons.create_new_folder_outlined,
                        label: 'مجلدات المحادثات',
                        onTap: () => onSelected('chatFolders'),
                        iconColor: const Color(0xFF007AFF), // Blue
                      ),
                      _MenuItem(
                        icon: Icons.support_agent_rounded,
                        label: 'التذاكر',
                        onTap: () => onSelected('tickets'),
                        iconColor: const Color(0xFFFF2D55), // Pink
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),

                  // Settings Group
                  _buildMenuGroup(
                    cardColor: cardColor,
                    dividerColor: dividerColor,
                    items: [
                      _MenuItem(
                        icon: Icons.color_lens_outlined,
                        label: 'مظهر المحادثات',
                        onTap: () => onSelected('appearance'),
                        iconColor: const Color(0xFFAF52DE), // Purple
                      ),
                      _MenuItem(
                        icon: switch (themeMode) {
                          ThemeMode.dark => Icons.dark_mode_outlined,
                          ThemeMode.system => Icons.light_mode_outlined,
                          ThemeMode.light => Icons.light_mode_outlined,
                        },
                        label: 'تبديل الثيم',
                        onTap: () => onSelected('theme'),
                        iconColor: const Color(0xFF34C759),
                      ),
                      if (showAdmin)
                        _MenuItem(
                          icon: Icons.admin_panel_settings_outlined,
                          label: 'إدارة الشات',
                          onTap: () => onSelected('admin'),
                          iconColor: const Color(0xFFFF3B30), // Red
                        ),
                    ],
                  ),
                  const SizedBox(height: 32),

                  // Logout Button (iOS destructive style)
                  GestureDetector(
                    onTap: () {
                      Navigator.of(context).pop();
                      onSelected('logout');
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      decoration: BoxDecoration(
                        color: cardColor,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      alignment: Alignment.center,
                      child: const AppText(
                        'تسجيل الخروج',
                        style: TextStyle(
                          color: Color(0xFFFF3B30),
                          fontSize: 17,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 32),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMenuGroup({
    required Color cardColor,
    required Color dividerColor,
    required List<_MenuItem> items,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: List.generate(items.length, (index) {
          final item = items[index];
          final isLast = index == items.length - 1;
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _DrawerTile(
                icon: item.icon,
                label: item.label,
                onTap: item.onTap,
                iconColor: item.iconColor,
              ),
              if (!isLast)
                Padding(
                  padding: const EdgeInsets.only(
                    right: 56.0,
                  ), // Align with text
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
  }
}

class _MenuItem {
  const _MenuItem({
    required this.icon,
    required this.label,
    required this.onTap,
    required this.iconColor,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color iconColor;
}

class _DrawerTile extends StatelessWidget {
  const _DrawerTile({
    required this.icon,
    required this.label,
    required this.onTap,
    required this.iconColor,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDark ? Colors.white : Colors.black;

    return InkWell(
      onTap: () {
        Navigator.of(context).pop();
        onTap();
      },
      borderRadius: BorderRadius.circular(
        16,
      ), // Match container if it's the only one, or it will clip
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: iconColor,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, color: Colors.white, size: 18),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: AppText(
                context.tr(label),
                style: TextStyle(
                  color: textColor,
                  fontSize: 16,
                  fontWeight: FontWeight.w400,
                  letterSpacing: -0.2,
                ),
              ),
            ),
            Icon(
              Icons
                  .chevron_right_rounded, // Assuming Arabic RTL layout, the arrow might flip, but usually a chevron is fine
              color: isDark ? const Color(0xFF5C5C5E) : const Color(0xFFC6C6C8),
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13),
          const SizedBox(width: 4),
          AppText(
            label,
            style: Theme.of(
              context,
            ).textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

String _presenceText(ChatDirectoryUser user) {
  if (user.presenceStatus == 'online') {
    return 'متصل الآن';
  }
  if (user.presenceStatus == 'idle') {
    final at = user.lastActiveAt ?? user.lastSeen;
    if (at == null) {
      return 'خامل';
    }
    return 'خامل منذ ${formatEgyptTime(at)}';
  }
  final lastSeen = user.lastSeen ?? user.lastActiveAt;
  if (lastSeen == null) {
    return 'غير متصل';
  }
  return 'آخر ظهور ${formatEgyptDateTime(lastSeen, datePattern: 'dd/MM', separator: ' ')}';
}

Color _presenceColor(String status) => switch (status) {
  'online' => const Color(0xFF22C55E),
  'idle' => const Color(0xFFF59E0B),
  _ => const Color(0xFF94A3B8),
};

Color _conversationAccent(String type) => switch (type) {
  'department' => const Color(0xFF19A974),
  'broadcast' => const Color(0xFFE67E22),
  'group' => const Color(0xFF4A90E2),
  _ => const Color(0xFF3390EC),
};

Color _departmentAccent(DepartmentSummary? department) {
  const palette = <Color>[
    Color(0xFF3390EC),
    Color(0xFF19A974),
    Color(0xFFE67E22),
    Color(0xFFEC4899),
    Color(0xFF8B5CF6),
    Color(0xFF0EA5A5),
    Color(0xFFEF4444),
    Color(0xFF4A90E2),
  ];

  final seed =
      '${department?.id ?? 'unassigned'}|${department?.code ?? ''}|${department?.name ?? ''}';
  final hash = seed.runes.fold<int>(
    0,
    (value, rune) => ((value * 37) + rune) & 0x7fffffff,
  );
  return palette[hash % palette.length];
}

Color _branchAccent(BranchSummary? branch) {
  const palette = <Color>[
    Color(0xFF2563EB),
    Color(0xFF0F766E),
    Color(0xFFEA580C),
    Color(0xFFDC2626),
    Color(0xFF7C3AED),
    Color(0xFF0891B2),
    Color(0xFF65A30D),
    Color(0xFFDB2777),
  ];

  final seed =
      '${branch?.id ?? 'unassigned'}|${branch?.code ?? ''}|${branch?.name ?? ''}';
  final hash = seed.runes.fold<int>(
    0,
    (value, rune) => ((value * 41) + rune) & 0x7fffffff,
  );
  return palette[hash % palette.length];
}

String _conversationTypeLabel(String type) => switch (type) {
  'department' => 'قسم',
  'broadcast' => 'إعلان',
  'group' => 'مجموعة',
  _ => 'مباشر',
};

String _conversationPreview(ChatConversation conversation) {
  final lastMessage = conversation.lastMessage;
  if (lastMessage == null) {
    return 'ابدأ المحادثة الآن';
  }

  final body = lastMessage.content.isNotEmpty &&
          !_isBareAttachmentName(lastMessage)
      ? lastMessage.content
      : _lastMessagePlaceholder(lastMessage.messageType);

  if (conversation.type == 'direct' || lastMessage.senderName.trim().isEmpty) {
    return body;
  }

  return '${lastMessage.senderName}: $body';
}

/// Older servers put the raw file name ("voice_1733.m4a", "IMG_0042.jpg")
/// in the preview of a voice note or photo; show a messenger label instead.
bool _isBareAttachmentName(ChatLastMessage message) {
  if (message.messageType != 'audio' && message.messageType != 'image') {
    return false;
  }
  return RegExp(
    r'^[^\s/\\]+\.(m4a|aac|mp3|ogg|opus|wav|jpe?g|png|webp|heic|gif)$',
    caseSensitive: false,
  ).hasMatch(message.content.trim());
}

String _lastMessagePlaceholder(String messageType) => switch (messageType) {
  'poll' => '📊 استطلاع رأي',
  'checklist' => '✅ قائمة مهام',
  'image' => '📷 صورة',
  'pdf' => '📄 ملف PDF',
  'audio' => '🎤 رسالة صوتية',
  'file' => '📎 ملف مرفق',
  'gif' => '🎞 GIF',
  'system' => 'رسالة النظام',
  _ => 'رسالة',
};

String _avatarLabel(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) {
    return '؟';
  }
  return trimmed.substring(0, 1).toUpperCase();
}


/// Attachment labels arrive as "📷 صورة", "🎤 رسالة صوتية (0:12)", ... (also
/// after a "Sender: " prefix in groups). The leading emoji is drawn as a small
/// icon instead, Telegram-style, so it never depends on an emoji font.
const _previewEmojiIcons = <String, IconData>{
  '📷': Icons.photo_camera_rounded,
  '🖼️': Icons.image_rounded,
  '🖼': Icons.image_rounded,
  '🎤': Icons.mic_rounded,
  '📄': Icons.picture_as_pdf_rounded,
  '📎': Icons.attach_file_rounded,
  '📊': Icons.poll_rounded,
  '✅': Icons.checklist_rounded,
  '🎞': Icons.gif_box_rounded,
  '🎥': Icons.videocam_rounded,
  '📍': Icons.location_on_rounded,
};

class _ChatPreviewText extends StatelessWidget {
  const _ChatPreviewText({required this.preview, required this.style});

  final String preview;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    var head = '';
    var body = preview;
    IconData? icon;
    for (final entry in _previewEmojiIcons.entries) {
      final marker = '${entry.key} ';
      if (preview.startsWith(marker)) {
        body = preview.substring(marker.length);
      } else {
        final at = preview.indexOf(': $marker');
        if (at < 0) continue;
        head = preview.substring(0, at + 2);
        body = preview.substring(at + 2 + marker.length);
      }
      icon = entry.value;
      break;
    }
    if (icon == null) {
      return Text(
        preview,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    final size = (style?.fontSize ?? 14) + 2;
    return Text.rich(
      TextSpan(
        children: [
          if (head.isNotEmpty) TextSpan(text: head),
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: 4),
              child: Icon(icon, size: size, color: style?.color),
            ),
          ),
          TextSpan(text: body),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
}
