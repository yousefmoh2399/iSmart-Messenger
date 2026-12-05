import 'dart:async';
import 'package:desktop_app/core/localization/app_strings.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:desktop_app/features/chat/presentation/chat_appearance_screen.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:dio/dio.dart' show DioException;
import 'package:flutter/foundation.dart';
import 'package:desktop_app/core/localization/app_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:swipe_to/swipe_to.dart';

import '../../../../core/network/ip_address_utils.dart';
import '../../../../core/utils/formatters.dart';
import '../../../../core/network/media_url_resolver.dart';
import '../../../../shared/models/app_user.dart';
import '../../../../shared/providers/providers.dart';
import '../../../../shared/services/web_platform_bridge.dart' as web_bridge;
import '../../../../shared/widgets/app_loading_placeholders.dart';
import '../../../../shared/widgets/button_loading_indicator.dart';
import '../../../../shared/widgets/safe_network_avatar.dart';
import '../../../../shared/widgets/shimmer_skeleton.dart';
import '../../../admin/models/update_management_models.dart';
import '../../data/chat_draft_store.dart';
import '../../data/chat_socket_service.dart';
import '../../models/chat_models.dart';
import '../../utils/chat_attachment_policy.dart';
import '../../utils/chat_search_utils.dart';
import '../chat_appearance.dart';
import '../chat_transfer_manager.dart';
import 'attachment_send_dialogs.dart';
import 'chat_forward_dialog.dart';
import 'broadcast_target_picker_dialog.dart';
import 'authenticated_attachment_image.dart';
import '../download_action_snackbar.dart';
import 'chat_animated_reaction_picker.dart';
import '../../widgets/chat_connection_banner.dart';
import 'chat_audio_attachment_player.dart';
import 'chat_input.dart';
import 'chat_ui_helpers.dart';
import 'desktop_message_actions_dialogs.dart';
import 'desktop_quick_replies.dart';
import 'gif_picker_panel.dart';
import 'message_bubble.dart';
import 'poll_creator_dialog.dart';
import 'scheduled_messages_list.dart';
import 'chat_remote_search_dialog.dart';

class ChatScreen extends ConsumerStatefulWidget {
  static const double headerHeight = 56;

  const ChatScreen({
    required this.conversation,
    required this.currentUser,
    required this.token,
    required this.searchSignal,
    required this.rightPanelVisible,
    required this.onToggleRightPanel,
    required this.onCloseConversation,
    required this.onToggleConversationList,
    required this.conversationListVisible,
    required this.onConversationDeleted,
    this.initialTargetMessageId,
    super.key,
  });

  final ChatConversation conversation;
  final AppUser? currentUser;
  final String? token;
  final int searchSignal;
  final bool rightPanelVisible;
  final VoidCallback onToggleRightPanel;
  final VoidCallback onCloseConversation;
  final VoidCallback onToggleConversationList;
  final bool conversationListVisible;
  final VoidCallback onConversationDeleted;
  final String? initialTargetMessageId;

  @override
  ConsumerState<ChatScreen> createState() => ChatScreenState();
}

class ChatScreenState extends ConsumerState<ChatScreen> {
  static const MethodChannel _windowChannel = MethodChannel('dbacd_hub/window');

  final TextEditingController _messageController = TextEditingController();
  static const _draftStore = ChatDraftStore();
  bool _restoringDraft = false;
  (String, String)? _lastDraftValue;
  static final _mentionAtCursor = RegExp(r'@(\S*)$');
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _searchFocusNode = FocusNode();
  final FocusNode _messageFocusNode = FocusNode();
  final Set<String> _typingUsers = <String>{};
  final Map<String, String> _typingUsersById = <String, String>{};
  final Map<String, Timer> _typingUserTimersById = <String, Timer>{};
  final Set<String> _selectedMessageIds = <String>{};
  final Set<String> _printingAttachmentIds = <String>{};
  final Map<String, GlobalKey> _messageKeys = <String, GlobalKey>{};
  String? _mentionQuery;
  List<ChatDirectoryUser> _mentionResults = [];
  String? _slashReplyQuery;
  late final ProviderContainer _container;

  ChatMessage? _replyingTo;
  bool _isChoosingBroadcastTargetsForText = false;
  ChatMessage? _editingMessage;
  StreamSubscription<ChatSocketEvent>? _eventsSubscription;
  bool _draggingFiles = false;
  bool _showSearch = false;
  int _lastMessageCount = 0;
  int _activeSearchMatchIndex = 0;
  String? _focusedMessageId;
  Timer? _focusedMessageClearTimer;

  bool _broadcastSendToAllDepartments = true;
  Set<String> _broadcastTargetDepartmentIds = <String>{};
  Set<String> _broadcastTargetUserIds = <String>{};
  final _showScrollToBottomButton = ValueNotifier(false);
  int _unreadBelowCount = 0;
  String? _lastSeenMessageId;
  String? _pendingSeenMessageId;
  String? _lastLatestMessageId;
  BranchPeerDevice? _remotePeerDevice;
  bool _isResolvingRemotePeer = false;
  Timer? _stopTypingTimer;
  bool _isTyping = false;

  String get _conversationId => widget.conversation.id;

  static const int _chatMaxUploadBytesUser = 20 * 1024 * 1024;
  static const int _chatMaxUploadBytesAdmin = 200 * 1024 * 1024;

  int _maxChatAttachmentBytes() {
    final customLimitMB = widget.currentUser?.maxAttachmentSizeMB;
    final defaultLimit = widget.currentUser?.role == 'admin'
        ? _chatMaxUploadBytesAdmin
        : _chatMaxUploadBytesUser;

    if (customLimitMB != null) {
      final customBytes = customLimitMB * 1024 * 1024;
      return customBytes > defaultLimit ? customBytes : defaultLimit;
    }
    return defaultLimit;
  }

  void _showChatAttachmentSizeExceededSnackbar() {
    if (!mounted) {
      return;
    }
    final limitMB = _maxChatAttachmentBytes() ~/ (1024 * 1024);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: AppText('الحد الأقصى لحجم مرفقات الشات هو $limitMB ميجا فقط.'),
      ),
    );
  }

  // ── Lifecycle ──────────────────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    _messageController.addListener(_onMessageTextChanged);
    _messageController.addListener(_onMessageDraftChanged);
    _container = ProviderScope.containerOf(context, listen: false);
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final pending = _container.read(pendingChatDropFilesProvider);
      if (pending != null &&
          pending['files'] != null &&
          pending['conversationId'] == _conversationId) {
        final files = pending['files'] as List<dynamic>;
        _container.read(pendingChatDropFilesProvider.notifier).state = null;

        final overview = _container
            .read(chatOverviewControllerProvider)
            .valueOrNull;
        final liveConversation =
            overview?.conversations
                .where((c) => c.id == _conversationId)
                .firstOrNull ??
            widget.conversation;

        if (!_isReadOnlyConversation(liveConversation)) {
          for (final file in files) {
            if (kIsWeb) {
              file.readAsBytes().then((bytes) {
                _sendPickedWebFiles(
                  conversation: liveConversation,
                  files: [
                    PlatformFile(
                      name: file.name,
                      size: bytes.length,
                      bytes: bytes,
                    ),
                  ],
                  isImageBatch: false,
                );
              });
            } else {
              _sendFile(file.path);
            }
          }
        }
      }
    });
    _searchController.addListener(() {
      if (mounted) {
        setState(() {
          _activeSearchMatchIndex = 0;
          _focusedMessageId = null;
        });
      }
    });
    _listenToSocket();
    unawaited(_refreshRemotePeerDevice());
    unawaited(_restoreDraft());
    if (widget.initialTargetMessageId != null) {
      _focusedMessageId = widget.initialTargetMessageId;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(activeConversationIdProvider.notifier).state = _conversationId;
      final controller = ref.read(
        conversationMessagesControllerProvider(_conversationId).notifier,
      );
      controller.refresh(skipIfFresh: true);
      _messageFocusNode.requestFocus();
      if (widget.initialTargetMessageId != null) {
        _scrollToTargetWithRetry(widget.initialTargetMessageId!);
      }
    });
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversation.id != widget.conversation.id) {
      _typingUsers.clear();
      _typingUsersById.clear();
      _clearTypingUserTimers();
      _stopTypingTimer?.cancel();
      _stopTypingTimer = null;
      if (_isTyping) {
        _isTyping = false;
        ref
            .read(
              conversationMessagesControllerProvider(
                oldWidget.conversation.id,
              ).notifier,
            )
            .stopTyping();
      }
      _replyingTo = null;
      _editingMessage = null;
      _showSearch = false;
      _selectedMessageIds.clear();
      _searchController.clear();
      _messageController.clear();
      unawaited(_restoreDraft());
      _lastMessageCount = 0;
      _activeSearchMatchIndex = 0;
      _focusedMessageId = widget.initialTargetMessageId;
      _showScrollToBottomButton.value = false;
      _lastSeenMessageId = null;
      _pendingSeenMessageId = null;
      _lastLatestMessageId = null;
      _unreadBelowCount = 0;
      _messageKeys.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(activeConversationIdProvider.notifier).state = _conversationId;
        final controller = ref.read(
          conversationMessagesControllerProvider(_conversationId).notifier,
        );
        controller.refresh(skipIfFresh: true);
        _messageFocusNode.requestFocus();
        if (widget.initialTargetMessageId != null) {
          _scrollToTargetWithRetry(widget.initialTargetMessageId!);
        }
      });
      unawaited(_refreshRemotePeerDevice());
    } else if (widget.initialTargetMessageId != null &&
        widget.initialTargetMessageId != oldWidget.initialTargetMessageId) {
      _focusedMessageId = widget.initialTargetMessageId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _scrollToTargetWithRetry(widget.initialTargetMessageId!);
      });
    }
    if (oldWidget.searchSignal != widget.searchSignal) {
      _openSearch();
    }
  }

  @override
  void dispose() {
    _messageController.removeListener(_onMessageTextChanged);
    _messageController.removeListener(_onMessageDraftChanged);
    _scrollController.removeListener(_onScroll);
    _showScrollToBottomButton.dispose();
    unawaited(_draftStore.flush());
    final disposedConversationId = _conversationId;
    Future<void>(() {
      final activeConversation = _container.read(activeConversationIdProvider);
      if (activeConversation == disposedConversationId) {
        _container.read(activeConversationIdProvider.notifier).state = null;
      }
    });
    _eventsSubscription?.cancel();
    _stopTypingTimer?.cancel();
    _clearTypingUserTimers();
    if (_isTyping) {
      Future<void>(() {
        _container
            .read(
              conversationMessagesControllerProvider(
                disposedConversationId,
              ).notifier,
            )
            .stopTyping();
      });
    }
    _messageController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _messageFocusNode.dispose();
    _focusedMessageClearTimer?.cancel();
    _scrollController.dispose();
    _messageKeys.clear();
    super.dispose();
  }

  Future<void> _restoreDraft() async {
    final targetConversationId = _conversationId;
    final draft = await _draftStore.load(targetConversationId);
    // After the async gap, verify widget is still mounted and still showing the same conversation
    if (!mounted || draft == null || draft.isEmpty ||
        _messageController.text.isNotEmpty) {
      return;
    }
    if (_conversationId != targetConversationId) return;
    _restoringDraft = true;
    _lastDraftValue = (targetConversationId, draft);
    _messageController.value = TextEditingValue(
      text: draft,
      selection: TextSelection.collapsed(offset: draft.length),
    );
    _restoringDraft = false;
  }

  void _onMessageDraftChanged() {
    if (_restoringDraft) return;
    final draft = (_conversationId, _messageController.text);
    if (_lastDraftValue == draft) return;
    _lastDraftValue = draft;
    unawaited(_draftStore.save(draft.$1, draft.$2));
  }

  void _onMessageTextChanged() {
    final text = _messageController.text;
    final trimmedLeft = text.trimLeft();
    if (trimmedLeft.startsWith('/')) {
      final afterSlash = trimmedLeft.substring(1);
      if (!afterSlash.contains('\n')) {
        if (_slashReplyQuery != afterSlash) {
          setState(() => _slashReplyQuery = afterSlash);
        }
      } else if (_slashReplyQuery != null) {
        setState(() => _slashReplyQuery = null);
      }
    } else if (_slashReplyQuery != null) {
      setState(() => _slashReplyQuery = null);
    }

    if (widget.conversation.type != 'group' &&
        widget.conversation.type != 'department') {
      return;
    }
    final selection = _messageController.selection;
    if (selection.baseOffset >= 0 && selection.baseOffset <= text.length) {
      final textBeforeCursor = text.substring(0, selection.baseOffset);
      final match = _mentionAtCursor.firstMatch(textBeforeCursor);
      if (match != null) {
        final query = match.group(1)!;
        _updateMentionQuery(query);
      } else {
        if (_mentionQuery != null) {
          setState(() => _mentionQuery = null);
        }
      }
    }
  }

  void _updateMentionQuery(String query) {
    if (query == _mentionQuery) return;
    final allMembers = widget.conversation.members;
    final filtered = allMembers.where((m) {
      return ChatSearchUtils.matchesUser(
        user: m,
        query: query,
      );
    }).toList();

    setState(() {
      _mentionQuery = query;
      _mentionResults = filtered;
    });
  }

  void _insertMention(ChatDirectoryUser user) {
    final text = _messageController.text;
    final selection = _messageController.selection;
    final textBeforeCursor = text.substring(0, selection.baseOffset);
    final textAfterCursor = text.substring(selection.baseOffset);

    final match = _mentionAtCursor.firstMatch(textBeforeCursor);
    if (match != null) {
      final replaceStart = textBeforeCursor.lastIndexOf('@');
      final newTextBefore =
          text.substring(0, replaceStart) + '@${user.username} ';

      setState(() {
        _messageController.text = newTextBefore + textAfterCursor;
        _messageController.selection = TextSelection.collapsed(
          offset: newTextBefore.length,
        );
        _mentionQuery = null;
      });
    }
  }

  // ── Socket ─────────────────────────────────────────────────────────────────
  void _listenToSocket() {
    _eventsSubscription?.cancel();
    final socketService = ref.read(chatSocketServiceProvider);
    _eventsSubscription = socketService.events.listen((event) {
      if (!mounted) return;
      final conversationId = event.payload['conversationId']?.toString();

      if (event.type == 'conversation_deleted') {
        if (event.payload['conversationId']?.toString() == _conversationId) {
          widget.onConversationDeleted();
        }
        return;
      }
      if (conversationId != _conversationId) return;

      if (event.type == 'typing') {
        final userId = event.payload['userId']?.toString().trim();
        final fullName = event.payload['fullName']?.toString().trim();
        if (fullName != null && fullName.isNotEmpty) {
          setState(() {
            if (userId != null && userId.isNotEmpty) {
              _typingUsersById[userId] = fullName;
              _typingUsers
                ..clear()
                ..addAll(_typingUsersById.values);
              _scheduleTypingUserExpiry(userId);
            } else {
              _typingUsers.add(fullName);
            }
          });
        }
        return;
      }

      if (event.type == 'stop_typing') {
        final userId = event.payload['userId']?.toString().trim();
        final fullName = event.payload['fullName']?.toString().trim();
        setState(() {
          if (userId != null &&
              userId.isNotEmpty &&
              _typingUsersById.containsKey(userId)) {
            _typingUserTimersById.remove(userId)?.cancel();
            _typingUsersById.remove(userId);
            _typingUsers
              ..clear()
              ..addAll(_typingUsersById.values);
          } else if (fullName != null && fullName.isNotEmpty) {
            _typingUsers.remove(fullName);
            final removedIds = _typingUsersById.entries
                .where((entry) => entry.value == fullName)
                .map((entry) => entry.key)
                .toList();
            for (final removedId in removedIds) {
              _typingUserTimersById.remove(removedId)?.cancel();
            }
            _typingUsersById.removeWhere((_, name) => name == fullName);
          } else {
            _typingUsers.clear();
            _typingUsersById.clear();
            _clearTypingUserTimers();
          }
        });
      }
    });
  }

  void _scheduleTypingUserExpiry(String userId) {
    _typingUserTimersById[userId]?.cancel();
    _typingUserTimersById[userId] = Timer(const Duration(seconds: 4), () {
      _typingUserTimersById.remove(userId);
      if (!mounted) {
        return;
      }
      setState(() {
        _typingUsersById.remove(userId);
        _typingUsers
          ..clear()
          ..addAll(_typingUsersById.values);
      });
    });
  }

  void _clearTypingUserTimers() {
    for (final timer in _typingUserTimersById.values) {
      timer.cancel();
    }
    _typingUserTimersById.clear();
  }

  ChatDirectoryUser? _directPeerFromConversation(
    ChatConversation conversation,
  ) {
    if (conversation.type != 'direct') {
      return null;
    }
    final currentUserId = widget.currentUser?.id ?? '';
    for (final member in conversation.members) {
      if (member.id != currentUserId) {
        return member;
      }
    }
    return null;
  }

  Future<BranchPeerDevice?> _refreshRemotePeerDevice() async {
    final peer = _directPeerFromConversation(widget.conversation);
    if (peer == null) {
      if (mounted) {
        setState(() => _remotePeerDevice = null);
      }
      return null;
    }
    if (mounted) {
      setState(() => _isResolvingRemotePeer = true);
    }
    try {
      var peers = await ref
          .read(updateManagementRepositoryProvider)
          .listBranchPeerDevices(
            userId: peer.id,
            includeSelf: true,
          );
      final resolved = peers.isNotEmpty ? peers.first : null;
      if (mounted) {
        setState(() {
          _remotePeerDevice = resolved;
        });
      }
      return resolved;
    } catch (_) {
      if (mounted) {
        setState(() => _remotePeerDevice = null);
      }
      return null;
    } finally {
      if (mounted) {
        setState(() => _isResolvingRemotePeer = false);
      }
    }
  }

  void _showChatSnackBar(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: AppText(message)));
  }

  Future<bool> _isConversationActuallyVisible() async {
    final isSectionVisible = ref.read(chatSectionVisibleProvider);
    if (!isSectionVisible) {
      return false;
    }
    if (kIsWeb) {
      if (web_bridge.isElectron()) {
        final state = await web_bridge.getElectronWindowState();
        if (state != null) {
          final isVisible = state['isVisible'] != false;
          final isMinimized = state['isMinimized'] == true;
          return isVisible && !isMinimized && state['isForeground'] != false;
        }
      }
      return web_bridge.isPageVisible();
    }
    try {
      final result = await _windowChannel.invokeMethod<dynamic>(
        'getWindowState',
      );
      if (result is Map) {
        final map = Map<Object?, Object?>.from(result);
        final isVisible = map['isVisible'] != false;
        final isMinimized = map['isMinimized'] == true;
        return isVisible && !isMinimized;
      }
      return true;
    } catch (_) {}
    return true;
  }

  void _markConversationSeenForLatestMessage(List<ChatMessage> messages) {
    final userId = widget.currentUser?.id;
    final conversationId = _conversationId;
    if (userId == null || userId.isEmpty || _pendingSeenMessageId != null ||
        !ref.read(chatReadReceiptAllowedProvider(conversationId))) {
      return;
    }
    final unread = messages.where((message) =>
        !message.isDeleted &&
        !message.isScheduled &&
        !message.id.startsWith('temp_') &&
        (message.sender?.id ?? message.senderId) != userId &&
        !message.seenBy.any((receipt) => receipt.userId == userId)).firstOrNull;
    if (unread == null || unread.id == _lastSeenMessageId) return;
    final messageId = unread.id;
    _pendingSeenMessageId = messageId;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        bool canRead() => mounted &&
            _conversationId == conversationId &&
            _scrollController.hasClients &&
            _isNearBottom() &&
            _searchController.text.trim().isEmpty &&
            ModalRoute.of(context)?.isCurrent != false &&
            ref.read(chatReadReceiptAllowedProvider(conversationId));
        if (!canRead() || !await _isConversationActuallyVisible() || !canRead()) {
          return;
        }
        final sent = await ref
            .read(conversationMessagesControllerProvider(conversationId).notifier)
            .markSeen();
        if (mounted && sent && _conversationId == conversationId) {
          _lastSeenMessageId = messageId;
        }
      } catch (_) {
        // The next visible update or reconnect can retry the read receipt.
      } finally {
        if (mounted && _conversationId == conversationId &&
            _pendingSeenMessageId == messageId) {
          _pendingSeenMessageId = null;
        }
      }
    });
  }

  Future<void> _openRemoteDesktopForPeer() async {
    var peerDevice = _remotePeerDevice;
    var ip = normalizeIpAddress(peerDevice?.localIp);
    if (ip.isEmpty) {
      _showChatSnackBar('جارٍ جلب عنوان IP لجهاز المستخدم...');
      peerDevice = await _refreshRemotePeerDevice();
      ip = normalizeIpAddress(peerDevice?.localIp);
    }
    if (ip.isEmpty) {
      _showChatSnackBar(
        'لا يوجد عنوان IP مسجل لهذا المستخدم الآن. تأكد من تشغيل التطبيق على جهازه.',
      );
      return;
    }

    if (kIsWeb) {
      try {
        final ok = await web_bridge.electronOpenRdp(ip);
        if (ok) {
          _showChatSnackBar('تم فتح Remote Desktop ($ip)');
        } else {
          _showChatSnackBar('تعذر فتح Remote Desktop.');
        }
      } catch (e) {
        _showChatSnackBar('خطأ: $e');
      }
      return;
    }

    if (!Platform.isWindows) {
      _showChatSnackBar('فتح Remote Desktop متاح على ويندوز فقط.');
      return;
    }
    try {
      await Process.start('mstsc.exe', ['/v:$ip'], runInShell: true);
      _showChatSnackBar('تم فتح Remote Desktop ($ip)');
    } catch (error) {
      _showChatSnackBar(error.toString());
    }
  }

  Future<void> _probeRemotePeerConnectivity() async {
    var peerDevice = _remotePeerDevice;
    var ip = normalizeIpAddress(peerDevice?.localIp);
    if (ip.isEmpty) {
      _showChatSnackBar('جارٍ جلب عنوان IP لجهاز المستخدم...');
      peerDevice = await _refreshRemotePeerDevice();
      ip = normalizeIpAddress(peerDevice?.localIp);
    }
    if (ip.isEmpty) {
      _showChatSnackBar(
        'لا يوجد عنوان IP مسجل لهذا المستخدم الآن. تأكد من تشغيل التطبيق على جهازه.',
      );
      return;
    }

    if (kIsWeb) {
      try {
        final ok = await web_bridge.electronOpenPing(ip);
        if (ok) {
          _showChatSnackBar('تم فتح نافذة الفحص (Ping $ip)...');
        } else {
          _showChatSnackBar('تعذر فتح نافذة Terminal.');
        }
      } catch (e) {
        _showChatSnackBar('خطأ: $e');
      }
      return;
    }

    if (!Platform.isWindows) {
      _showChatSnackBar('فحص الاتصال عبر Terminal متاح على ويندوز فقط.');
      return;
    }
    try {
      await Process.start(
        'cmd.exe',
        ['/c', 'start', 'cmd.exe', '/k', 'ping', ip],
        runInShell: true,
      );
      _showChatSnackBar('تم فتح نافذة الفحص (Ping $ip)...');
    } catch (error) {
      _showChatSnackBar(error.toString());
    }
  }

  // ── Scroll ─────────────────────────────────────────────────────────────────
  void _onScroll() {
    if (!mounted || !_scrollController.hasClients) return;
    final isNear = _isNearBottom();
    final messagesData = ref
        .read(conversationMessagesControllerProvider(_conversationId))
        .valueOrNull;
    if (isNear) {
      _unreadBelowCount = 0;
      final currentMessages = messagesData?.messages;
      if (currentMessages != null && currentMessages.isNotEmpty) {
        _markConversationSeenForLatestMessage(currentMessages);
      }
    }
    _showScrollToBottomButton.value = !isNear;
    final canLoadMore =
        (messagesData?.hasMore ?? false) &&
        !(messagesData?.isLoadingMore ?? false);
    if (!canLoadMore) return;

    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 300) {
      ref
          .read(
            conversationMessagesControllerProvider(_conversationId).notifier,
          )
          .loadMore();
    }
  }

  bool _isNearBottom() {
    if (!_scrollController.hasClients) return true;
    return _scrollController.position.pixels < 50;
  }

  void _scrollToBottom({bool jump = false}) {
    if (!mounted || !_scrollController.hasClients) return;
    _unreadBelowCount = 0;
    _showScrollToBottomButton.value = false;
    final currentMessages = ref
        .read(conversationMessagesControllerProvider(_conversationId))
        .valueOrNull
        ?.messages;
    if (currentMessages != null && currentMessages.isNotEmpty) {
      _markConversationSeenForLatestMessage(currentMessages);
    }
    if (jump || MediaQuery.disableAnimationsOf(context)) {
      _scrollController.jumpTo(0);
    } else {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      );
    }
  }

  // ── Search ─────────────────────────────────────────────────────────────────
  void _openSearch() {
    if (!mounted) return;
    setState(() {
      _showSearch = true;
      _activeSearchMatchIndex = 0;
      _focusedMessageId = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _searchFocusNode.requestFocus();
    });
  }

  bool get _selectionMode => _selectedMessageIds.isNotEmpty;

  void _toggleMessageSelection(String messageId) {
    setState(() {
      if (_selectedMessageIds.contains(messageId)) {
        _selectedMessageIds.remove(messageId);
      } else {
        _selectedMessageIds.add(messageId);
      }
    });
  }

  void _clearSelection() {
    if (_selectedMessageIds.isEmpty) {
      return;
    }
    setState(_selectedMessageIds.clear);
  }

  Future<void> _scrollToTargetWithRetry(String targetId) async {
    for (var attempt = 0; attempt < 10; attempt++) {
      if (!mounted) return;
      await Future.delayed(Duration(milliseconds: attempt == 0 ? 350 : 250));
      if (!mounted) return;

      final messages = ref
          .read(conversationMessagesControllerProvider(_conversationId))
          .valueOrNull
          ?.messages;

      if (messages != null && messages.isNotEmpty) {
        final found = messages.any((m) => m.id == targetId);
        if (found) {
          if (mounted) {
            setState(() {
              _focusedMessageId = targetId;
            });
          }
          await _scrollToMessageById(targetId);
          _focusedMessageClearTimer?.cancel();
          _focusedMessageClearTimer = Timer(const Duration(seconds: 4), () {
            if (mounted && _focusedMessageId == targetId) {
              setState(() => _focusedMessageId = null);
            }
          });
          return;
        } else {
          final hasMore = ref
              .read(conversationMessagesControllerProvider(_conversationId))
              .valueOrNull
              ?.hasMore ?? false;
          if (hasMore) {
            await ref
                .read(conversationMessagesControllerProvider(_conversationId).notifier)
                .loadMore();
          } else {
            break;
          }
        }
      }
    }
  }

  Future<void> _scrollToMessageById(String messageId) async {
    var key = _messageKeys[messageId];
    var targetContext = key?.currentContext;
    if (targetContext == null && _scrollController.hasClients) {
      final messages = ref
          .read(conversationMessagesControllerProvider(_conversationId))
          .valueOrNull
          ?.messages;
      if (messages != null && messages.isNotEmpty) {
        final targetIndex = messages.indexWhere((m) => m.id == messageId);
        if (targetIndex >= 0) {
          final maxExt = _scrollController.position.maxScrollExtent;
          if (maxExt > 0) {
            final ratio = (targetIndex / messages.length).clamp(0.0, 1.0);
            _scrollController.jumpTo(ratio * maxExt);
            await WidgetsBinding.instance.endOfFrame;
            if (!mounted) return;
            key = _messageKeys[messageId];
            targetContext = key?.currentContext;
          }
        }
      }
    }
    if (targetContext == null || !targetContext.mounted) {
      return;
    }
    await Scrollable.ensureVisible(
      targetContext,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: 0.2,
    );
  }

  void _navigateSearchResult(List<ChatMessage> matches, int delta) {
    if (matches.isEmpty) {
      return;
    }
    setState(() {
      _activeSearchMatchIndex =
          (_activeSearchMatchIndex + delta) % matches.length;
      if (_activeSearchMatchIndex < 0) {
        _activeSearchMatchIndex = matches.length - 1;
      }
      _focusedMessageId = matches[_activeSearchMatchIndex].id;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToMessageById(matches[_activeSearchMatchIndex].id);
    });
  }

  Map<String, dynamic>? _replyMetadata(ChatMessage? replyTarget) {
    if (replyTarget == null) {
      return null;
    }

    // For poll/checklist messages, derive preview from question field in metadata
    String previewContent = replyTarget.content;
    if (previewContent.isEmpty) {
      if (replyTarget.messageType == 'poll') {
        final question = replyTarget.metadata?['question']?.toString();
        previewContent = question != null && question.isNotEmpty
            ? '📊 $question'
            : '📊 استطلاع رأي';
      } else if (replyTarget.messageType == 'checklist') {
        final question = replyTarget.metadata?['question']?.toString();
        previewContent = question != null && question.isNotEmpty
            ? '✅ $question'
            : '✅ قائمة مهام';
      } else if (replyTarget.fileName != null &&
          replyTarget.fileName!.isNotEmpty) {
        previewContent = replyTarget.fileName!;
      }
    }

    return {
      'replyPreview': {
        'senderId': replyTarget.sender?.id ?? replyTarget.senderId,
        'senderName': replyTarget.sender?.displayName ?? 'عضو',
        'content': previewContent,
        'fileName': replyTarget.fileName,
        'messageType': replyTarget.messageType,
      },
    };
  }

  Map<String, dynamic> _forwardMetadataFor(ChatMessage message) {
    return {
      'forwardedFrom': {
        'conversationId': message.conversationId,
        'conversationName': widget.conversation.displayTitle(
          widget.currentUser?.id ?? '',
        ),
        'senderId': message.sender?.id ?? message.senderId,
        'senderName': message.sender?.displayName ?? 'عضو',
        'messageId': message.id,
        'messageType': message.messageType,
        'forwardedAt': DateTime.now().toUtc().toIso8601String(),
      },
    };
  }

  Future<Map<String, dynamic>?> _pickBroadcastTargetsMetadata() async {
    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    final liveConversation =
        overview?.conversations
            .where((entry) => entry.id == _conversationId)
            .firstOrNull ??
        widget.conversation;
    if (liveConversation.type != 'broadcast') {
      return null;
    }

    final departments = overview?.departments ?? const <DepartmentSummary>[];
    final users = overview?.users ?? const <ChatDirectoryUser>[];

    if (!mounted) return null;

    final result = await BroadcastTargetPickerDialog.show(
      context,
      departments: departments,
      users: users,
      currentUserId: widget.currentUser?.id ?? '',
      initialSendToAll: _broadcastSendToAllDepartments,
      initialDepartmentIds: _broadcastTargetDepartmentIds,
      initialUserIds: _broadcastTargetUserIds,
      token: widget.token,
    );

    if (result == null) {
      return null;
    }

    final broadcastTargets =
        result['broadcastTargets'] as Map<String, dynamic>?;
    if (broadcastTargets != null) {
      _broadcastSendToAllDepartments =
          broadcastTargets['sentToAllDepartments'] == true;
      _broadcastTargetDepartmentIds = Set<String>.from(
        (broadcastTargets['departmentIds'] as List? ?? []),
      );
      _broadcastTargetUserIds = Set<String>.from(
        (broadcastTargets['userIds'] as List? ?? []),
      );
    }

    return result;
  }

  Future<void> _jumpToSearchMessage(
    ChatMessage message, {
    String? query,
  }) async {
    await ref
        .read(conversationMessagesControllerProvider(_conversationId).notifier)
        .hydrateMessages([message]);
    if (!mounted) {
      return;
    }
    setState(() {
      _showSearch = true;
      if (query != null && query.trim().isNotEmpty) {
        _searchController.text = query.trim();
      }
      _focusedMessageId = message.id;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToMessageById(message.id);
    });
  }

  Future<void> _showRemoteSearchDialog() async {
    final query = _searchController.text.trim();
    if (!mounted) {
      return;
    }

    await showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (dialogContext) => ChatRemoteSearchDialog(
        conversationId: _conversationId,
        initialQuery: query.isNotEmpty ? query : null,
        onSelectMessage: (message) async {
          Navigator.of(dialogContext).pop();
          await _jumpToSearchMessage(
            message,
            query: _searchController.text.trim().isNotEmpty
                ? _searchController.text.trim()
                : null,
          );
        },
      ),
    );
  }

  Future<void> _forwardSingleMessage(ChatMessage message) async {
    await _forwardMessages([message]);
  }

  Future<void> _nudgeMessage(ChatMessage message) async {
    var result = 'تم إرسال طلب التنبيه';
    try {
      await ref.read(chatRepositoryProvider).nudgeMessage(message.id);
    } catch (error) {
      result = error.toString().replaceFirst('Exception: ', '');
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: AppText(result)));
  }

  List<ChatMessage> _selectedFiles(List<ChatMessage> messages) {
    if (_selectedMessageIds.isEmpty) return const [];
    final albumIds = {
      for (final message in messages)
        if (_selectedMessageIds.contains(message.id) && message.isImageMessage)
          message.metadata?['mediaGroupId']?.toString(),
    }..removeWhere((id) => id == null || id.isEmpty);
    return messages.where((message) {
      if (message.isDeleted || message.id.startsWith('temp_') ||
          !message.hasAttachment || !message.attachmentDownloadAllowed) {
        return false;
      }
      return _selectedMessageIds.contains(message.id) || (message.isImageMessage &&
          albumIds.contains(message.metadata?['mediaGroupId']?.toString()));
    }).toList();
  }

  void _downloadSelected(List<ChatMessage> files) {
    _clearSelection();
    _container.read(chatTransferManagerProvider.notifier).enqueueDownloads(files);
    showChatTransfers(context);
  }

  Future<void> _forwardSelectedMessages(List<ChatMessage> allMessages) async {
    final selectedMessages =
        allMessages
            .where((message) => _selectedMessageIds.contains(message.id))
            .toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    if (selectedMessages.isEmpty) {
      return;
    }
    await _forwardMessages(selectedMessages);
  }

  Future<void> _forwardMessages(List<ChatMessage> messagesToForward) async {
    if (messagesToForward.isEmpty) {
      return;
    }

    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    if (overview == null) {
      return;
    }

    final targets = await ChatForwardDialog.show(
      context,
      currentUserId: widget.currentUser?.id ?? '',
      currentConversationId: _conversationId,
      selectedMessageCount: messagesToForward.length,
      token: widget.token,
    );

    if (targets == null || targets.isEmpty) {
      return;
    }

    // Filter restricted attachments
    var skippedRestrictedCount = 0;
    final validMessages = <ChatMessage>[];
    for (final message in messagesToForward) {
      if (!message.attachmentForwardAllowed || message.metadata?['allowForward'] == false) {
        skippedRestrictedCount++;
      } else {
        validMessages.add(message);
      }
    }

    if (validMessages.isEmpty) {
      if (mounted && skippedRestrictedCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: AppText(
              skippedRestrictedCount == 1
                  ? 'المرسل منع إعادة توجيه هذه الرسالة.'
                  : 'تم تخطي $skippedRestrictedCount رسائل لأن المرسل منع إعادة توجيهها.',
            ),
          ),
        );
      }
      return;
    }

    final repository = ref.read(chatRepositoryProvider);
    final targetConversationIds = <String>{};
    final targetNames = <String>[];

    // Show loading indicator
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
            ),
            SizedBox(width: 12),
            AppText('جاري إعادة توجيه الرسائل...'),
          ],
        ),
        duration: Duration(seconds: 2),
      ),
    );

    for (final target in targets) {
      try {
        switch (target.kind) {
          case ForwardTargetKind.conversation:
            if (target.conversation != null) {
              targetConversationIds.add(target.conversation!.id);
              targetNames.add(target.title);
            }
            break;

          case ForwardTargetKind.user:
            if (target.user != null) {
              // Check if direct conversation already exists in overview
              ChatConversation? existingDirect;
              for (final conv in overview.conversations) {
                if (conv.type == 'direct') {
                  final isWithTarget = conv.members.any((m) => m.id == target.user!.id);
                  if (isWithTarget) {
                    existingDirect = conv;
                    break;
                  }
                }
              }

              if (existingDirect != null) {
                targetConversationIds.add(existingDirect.id);
              } else {
                final created = await repository.createDirectConversation(target.user!.id);
                targetConversationIds.add(created.id);
              }
              targetNames.add(target.title);
            }
            break;

          case ForwardTargetKind.department:
            if (target.department != null) {
              final dept = target.department!;
              // 1. Try to find room conversation for this department
              ChatConversation? deptRoom;
              for (final conv in overview.conversations) {
                if (conv.departmentId == dept.id || conv.id == dept.defaultConversationId) {
                  deptRoom = conv;
                  break;
                }
              }

              if (deptRoom != null) {
                targetConversationIds.add(deptRoom.id);
                targetNames.add('غرفة ${dept.name}');
              } else {
                // If no room conversation exists, forward to each user in this department!
                final deptUsers = overview.users.where((u) =>
                  (u.departmentId == dept.id || u.departmentIds.contains(dept.id)) &&
                  u.id != (widget.currentUser?.id ?? '')
                ).toList();

                if (deptUsers.isEmpty) {
                  targetNames.add(dept.name);
                } else {
                  targetNames.add('${dept.name} (${deptUsers.length} أعضاء)');
                  for (final member in deptUsers) {
                    ChatConversation? memberConv;
                    for (final conv in overview.conversations) {
                      if (conv.type == 'direct' && conv.members.any((m) => m.id == member.id)) {
                        memberConv = conv;
                        break;
                      }
                    }
                    if (memberConv != null) {
                      targetConversationIds.add(memberConv.id);
                    } else {
                      try {
                        final created = await repository.createDirectConversation(member.id);
                        targetConversationIds.add(created.id);
                      } catch (_) {}
                    }
                  }
                }
              }
            }
            break;
        }
      } catch (err) {
        debugPrint('Error resolving forward target: $err');
      }
    }

    if (targetConversationIds.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: AppText('تعذر تحديد وجهة إعادة التوجيه')),
        );
      }
      return;
    }

    try {
      for (final convId in targetConversationIds) {
        for (final message in validMessages) {
          final metadata = _forwardMetadataFor(message);
          await repository.forwardMessage(
            conversationId: convId,
            sourceMessageId: message.id,
            metadata: metadata,
          );
        }
      }

      unawaited(ref.read(chatOverviewControllerProvider.notifier).refresh());

      if (!mounted) return;
      _clearSelection();

      final destinationText = targetNames.length <= 2
          ? targetNames.join(' و ')
          : '${targetNames.first} و ${targetNames.length - 1} وجهات أخرى';

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: AppText(
            'تمت إعادة توجيه ${validMessages.length} رسالة إلى $destinationText بنجاح',
          ),
          backgroundColor: const Color(0xFF34C759),
        ),
      );

      if (skippedRestrictedCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: AppText(
              'تم تخطي $skippedRestrictedCount مرفق لأن المرسل منع إعادة توجيهه.',
            ),
          ),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: AppText('حدث خطأ أثناء إعادة التوجيه: $error')),
      );
    }
  }

  // ── Typing ─────────────────────────────────────────────────────────────────
  void _stopTypingNow() {
    _stopTypingTimer?.cancel();
    _stopTypingTimer = null;
    if (!_isTyping) {
      return;
    }
    _isTyping = false;
    ref
        .read(conversationMessagesControllerProvider(_conversationId).notifier)
        .stopTyping();
  }

  void _scheduleStopTyping() {
    final hasText = _messageController.text.trim().isNotEmpty;
    if (!hasText) {
      _stopTypingNow();
      return;
    }
    if (!_isTyping) {
      _isTyping = true;
      ref
          .read(conversationMessagesControllerProvider(_conversationId).notifier)
          .sendTyping();
    }
    _stopTypingTimer?.cancel();
    _stopTypingTimer = Timer(const Duration(seconds: 2), _stopTypingNow);
  }

  List<String> _extractMentions(String text) {
    if (widget.conversation.type != 'group' &&
        widget.conversation.type != 'department') {
      return const [];
    }
    final mentions = <String>[];
    final regex = RegExp(r'@([A-Za-z0-9_]+)');
    for (final match in regex.allMatches(text)) {
      final username = match.group(1);
      if (username == null) continue;
      if (username.toLowerCase() == 'all') {
        mentions.addAll(widget.conversation.members.map((m) => m.id));
        continue;
      }
      try {
        final user = widget.conversation.members.firstWhere(
          (m) => m.username.toLowerCase() == username.toLowerCase(),
        );
        mentions.add(user.id);
      } catch (_) {}
    }
    return mentions.toSet().toList(); // Ensure unique mentions
  }

  // ── Send ───────────────────────────────────────────────────────────────────
  Future<void> _sendText({
    bool isSilent = false,
    DateTime? scheduledFor,
  }) async {
    if (_isChoosingBroadcastTargetsForText) return;



    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    final conversation =
        overview?.conversations
            .where((c) => c.id == _conversationId)
            .firstOrNull ??
        widget.conversation;
    if (_isReadOnlyConversation(conversation)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: AppText(_readOnlyBannerText(conversation))),
        );
      }
      return;
    }

    final content = _messageController.text.trim();
    if (content.isEmpty) return;

    Map<String, dynamic>? broadcastMetadata;
    if (conversation.type == 'broadcast') {
      _isChoosingBroadcastTargetsForText = true;
      try {
        broadcastMetadata = await _pickBroadcastTargetsMetadata();
        if (!mounted || conversation.id != _conversationId ||
            broadcastMetadata == null) {
          return;
        }
      } finally {
        _isChoosingBroadcastTargetsForText = false;
      }
    }
    final payloadMetadata = <String, dynamic>{
      ...?_replyMetadata(_replyingTo),
      ...?broadcastMetadata,
      if (_extractMentions(content).isNotEmpty)
        'mentions': _extractMentions(content),
    };

    final notifier = ref.read(
      conversationMessagesControllerProvider(_conversationId).notifier,
    );

    final wasEditing = _editingMessage != null;
    final targetEditingMessage = _editingMessage;
    final targetReplyingTo = _replyingTo;

    // Immediately clear text field and reset composer state for instant UI response
    // and to prevent any duplicate sending while network request is in flight.
    _messageController.clear();
    unawaited(_draftStore.clear(_conversationId));
    _stopTypingNow();
    if (mounted) {
      setState(() {
        _replyingTo = null;
        _editingMessage = null;
      });
      _scrollToBottom();
      _messageFocusNode.requestFocus();
    }

    try {
      if (wasEditing && targetEditingMessage != null) {
        await notifier.editMessage(
          messageId: targetEditingMessage.id,
          content: content,
        );
      } else {
        await notifier.sendText(
          content,
          replyToMessageId: targetReplyingTo?.id,
          metadata: payloadMetadata.isEmpty ? null : payloadMetadata,
          isSilent: isSilent,
          scheduledFor: scheduledFor,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('فشل الإرسال: لا يوجد اتصال بالسيرفر حالياً.'),
          ),
        );
      }
    }
  }

  String _formatDesktopReceiptDateTime(DateTime? dateTime) {
    if (dateTime == null) return '—';
    final local = dateTime.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(local.year, local.month, local.day);
    final diff = today.difference(target).inDays;
    final timeStr = appDateFormat('hh:mm a').format(local);

    if (diff == 0) {
      return 'اليوم في $timeStr';
    } else if (diff == 1) {
      return 'أمس في $timeStr';
    } else {
      return '${DateFormat('dd/MM/yyyy').format(local)}، $timeStr';
    }
  }

  Widget _buildDesktopReceiptGroupCard({
    required bool isDark,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required List<dynamic> receipts,
    required String timeField,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF262628) : const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isDark ? Colors.white12 : Colors.black12,
          width: 0.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Icon(icon, color: iconColor, size: 18),
                const SizedBox(width: 10),
                AppText(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                const Spacer(),
                AppText(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.white60 : Colors.black54,
                  ),
                ),
              ],
            ),
          ),
          if (receipts.isNotEmpty) ...[
            Divider(height: 0.5, thickness: 0.5, color: isDark ? Colors.white12 : Colors.black12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 160),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: receipts.length,
                itemBuilder: (context, index) {
                  final user = receipts[index] as Map<String, dynamic>;
                  final rawTime = user[timeField] ?? user['seenAt'] ?? user['deliveredAt'];
                  final itemTime = rawTime != null ? DateTime.tryParse(rawTime.toString()) : null;
                  final displayName = user['displayName']?.toString() ?? user['username']?.toString() ?? 'مستخدم';
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    child: Row(
                      children: [
                        SafeNetworkAvatar(
                          imageUrl: user['avatarUrl']?.toString() ?? '',
                          radius: 14,
                          fallbackText: displayName.isNotEmpty ? displayName[0].toUpperCase() : '?',
                          backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: AppText(
                            displayName,
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                          ),
                        ),
                        if (itemTime != null)
                          AppText(
                            _formatDesktopReceiptDateTime(itemTime),
                            style: TextStyle(fontSize: 11, color: isDark ? Colors.white38 : Colors.black38),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _showMessageDetails(ChatMessage message) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isDirect = widget.conversation.type == 'direct';
    final previewText = message.content.isNotEmpty
        ? message.content
        : (message.fileName ??
            (message.messageType == 'image'
                ? 'صورة'
                : message.messageType == 'gif'
                    ? 'ملصق'
                    : 'رسالة'));

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        contentPadding: const EdgeInsets.symmetric(horizontal: 20),
        title: Row(
          children: [
            Icon(
              Icons.info_outline_rounded,
              color: theme.colorScheme.primary,
              size: 22,
            ),
            const SizedBox(width: 8),
            const AppText(
              'معلومات الرسالة',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
            ),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Message preview
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF2A2A2E) : const Color(0xFFF2F4F7),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppText(
                      previewText,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: AppText(
                        appDateFormat('hh:mm a').format(message.createdAt.toLocal()),
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark ? Colors.white38 : Colors.black38,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              // Receipts fetch
              Flexible(
                child: FutureBuilder<Map<String, dynamic>>(
                  future: ref
                      .read(chatRepositoryProvider)
                      .getReadReceipts(message.id),
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 32),
                        child: Center(child: CircularProgressIndicator()),
                      );
                    }
                    if (snapshot.hasError) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Center(child: AppText('خطأ: ${snapshot.error}')),
                      );
                    }

                    final data = snapshot.data ?? {};
                    final rawSeenBy = data['seenBy'] as List<dynamic>? ?? [];
                    final rawDeliveredTo = data['deliveredTo'] as List<dynamic>? ?? [];

                    final myId = message.senderId;
                    final seenBy = rawSeenBy.where((e) {
                      final uid = (e['_id'] ?? e['userId'] ?? '').toString();
                      return uid.isNotEmpty && uid != myId;
                    }).toList();

                    final deliveredTo = rawDeliveredTo.where((e) {
                      final uid = (e['_id'] ?? e['userId'] ?? '').toString();
                      return uid.isNotEmpty && uid != myId;
                    }).toList();

                    DateTime? directReadTime;
                    if (seenBy.isNotEmpty && seenBy.first['seenAt'] != null) {
                      directReadTime = DateTime.tryParse(seenBy.first['seenAt'].toString());
                    }
                    DateTime? directDeliveredTime;
                    if (deliveredTo.isNotEmpty && deliveredTo.first['deliveredAt'] != null) {
                      directDeliveredTime = DateTime.tryParse(deliveredTo.first['deliveredAt'].toString());
                    }
                    if (directReadTime != null && directDeliveredTime == null) {
                      directDeliveredTime = directReadTime;
                    }

                    final isRead = isDirect ? directReadTime != null : seenBy.isNotEmpty;
                    final isDelivered = isDirect ? directDeliveredTime != null : deliveredTo.isNotEmpty;

                    return SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildDesktopReceiptGroupCard(
                            isDark: isDark,
                            icon: Icons.done_all_rounded,
                            iconColor: isRead ? const Color(0xFF34B7F1) : const Color(0xFF8E8E93),
                            title: 'قُرِئت',
                            subtitle: isDirect
                                ? (directReadTime != null
                                    ? _formatDesktopReceiptDateTime(directReadTime)
                                    : 'لم تُقرأ بعد')
                                : (seenBy.isNotEmpty
                                    ? '${seenBy.length} من الأعضاء'
                                    : 'لم يشاهدها أحد بعد'),
                            receipts: isDirect ? [] : seenBy,
                            timeField: 'seenAt',
                          ),
                          const SizedBox(height: 10),
                          _buildDesktopReceiptGroupCard(
                            isDark: isDark,
                            icon: Icons.done_all_rounded,
                            iconColor: isDelivered ? const Color(0xFF8E8E93) : (isDark ? Colors.white24 : Colors.black26),
                            title: 'سُلِّمت',
                            subtitle: isDirect
                                ? (directDeliveredTime != null
                                    ? _formatDesktopReceiptDateTime(directDeliveredTime)
                                    : 'لم تُسلّم بعد')
                                : (deliveredTo.isNotEmpty
                                    ? '${deliveredTo.length} من الأعضاء'
                                    : 'لم تُسلّم لأحد بعد'),
                            receipts: isDirect ? [] : deliveredTo,
                            timeField: 'deliveredAt',
                          ),
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            decoration: BoxDecoration(
                              color: isDark ? const Color(0xFF262628) : const Color(0xFFF9FAFB),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: isDark ? Colors.white12 : Colors.black12,
                                width: 0.5,
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.done_rounded, color: Color(0xFF8E8E93), size: 18),
                                const SizedBox(width: 10),
                                const AppText('أُرسِلت', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                                const Spacer(),
                                AppText(
                                  _formatDesktopReceiptDateTime(message.createdAt),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: isDark ? Colors.white60 : Colors.black54,
                                  ),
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
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const AppText('إغلاق'),
          ),
        ],
      ),
    );
  }

  void _showScheduledMessages() {
    ScheduledMessagesDialog.show(
      context,
      conversationId: _conversationId,
      onMessageSent: () {
        ref
            .read(conversationMessagesControllerProvider(_conversationId).notifier)
            .refresh();
      },
    );
  }

  void _showSendOptions() {
    final hasContent = _messageController.text.trim().isNotEmpty;
    if (!hasContent) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: AppText('يرجى كتابة نص الرسالة أولاً قبل جدولتها.'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }

    final now = DateTime.now();
    final today6PM = DateTime(now.year, now.month, now.day, 18, 0);
    final tomorrow9AM = DateTime(now.year, now.month, now.day + 1, 9, 0);

    showDialog(
      context: context,
      builder: (dialogContext) {
        final isDark = Theme.of(dialogContext).brightness == Brightness.dark;
        final cardBg = isDark ? const Color(0xFF1E1E20) : Colors.white;
        final borderColor = isDark ? Colors.white12 : const Color(0xFFE5E5EA);

        return Dialog(
          backgroundColor: Colors.transparent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Container(
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: borderColor, width: 0.8),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Header
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                    child: Row(
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: const Color(0xFF007AFF).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: const Icon(
                            Icons.send_rounded,
                            color: Color(0xFF007AFF),
                            size: 18,
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: AppText(
                            'خيارات الإرسال المتقدمة',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close_rounded, size: 20),
                          onPressed: () => Navigator.pop(dialogContext),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, thickness: 0.6, color: borderColor),

                  // Option 1: Silent send
                  ListTile(
                    leading: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: Colors.orange.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.notifications_off_rounded, color: Colors.orange, size: 18),
                    ),
                    title: const AppText('إرسال بدون صوت', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                    subtitle: const AppText('يصل إشعار صامت للمستلم دون إصدار نغمة', style: TextStyle(fontSize: 12)),
                    onTap: () {
                      Navigator.pop(dialogContext);
                      _sendText(isSilent: true);
                    },
                  ),

                  Divider(height: 1, thickness: 0.6, color: borderColor),

                  // Presets title
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: AppText(
                        'جدولة الرسالة',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white60 : Colors.black54,
                        ),
                      ),
                    ),
                  ),

                  // Preset 1: +30 minutes
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.timer_outlined, size: 20, color: Color(0xFF007AFF)),
                    title: const AppText('بعد 30 دقيقة', style: TextStyle(fontSize: 13.5)),
                    trailing: AppText(
                      appDateFormat('hh:mm a').format(now.add(const Duration(minutes: 30))),
                      style: TextStyle(fontSize: 12, color: isDark ? Colors.white38 : Colors.black38),
                    ),
                    onTap: () {
                      Navigator.pop(dialogContext);
                      _sendText(scheduledFor: now.add(const Duration(minutes: 30)));
                    },
                  ),

                  // Preset 2: +1 hour
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.timer_outlined, size: 20, color: Color(0xFF007AFF)),
                    title: const AppText('بعد ساعة واحدة', style: TextStyle(fontSize: 13.5)),
                    trailing: AppText(
                      appDateFormat('hh:mm a').format(now.add(const Duration(hours: 1))),
                      style: TextStyle(fontSize: 12, color: isDark ? Colors.white38 : Colors.black38),
                    ),
                    onTap: () {
                      Navigator.pop(dialogContext);
                      _sendText(scheduledFor: now.add(const Duration(hours: 1)));
                    },
                  ),

                  // Preset 3: Today 6 PM (if before 5:30 PM)
                  if (now.isBefore(today6PM.subtract(const Duration(minutes: 30))))
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.nightlight_round, size: 20, color: Color(0xFF007AFF)),
                      title: const AppText('مساء اليوم (06:00 م)', style: TextStyle(fontSize: 13.5)),
                      onTap: () {
                        Navigator.pop(dialogContext);
                        _sendText(scheduledFor: today6PM);
                      },
                    ),

                  // Preset 4: Tomorrow 9 AM
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.wb_sunny_rounded, size: 20, color: Color(0xFF007AFF)),
                    title: const AppText('صباح الغد (09:00 ص)', style: TextStyle(fontSize: 13.5)),
                    onTap: () {
                      Navigator.pop(dialogContext);
                      _sendText(scheduledFor: tomorrow9AM);
                    },
                  ),

                  // Preset 5: Custom Date/Time
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.edit_calendar_rounded, size: 20, color: Color(0xFF007AFF)),
                    title: const AppText('تحديد موعد مخصص...', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                    onTap: () async {
                      Navigator.pop(dialogContext);
                      final selectedDate = await showDatePicker(
                        context: context,
                        initialDate: DateTime.now(),
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (selectedDate != null && mounted) {
                        final selectedTime = await showTimePicker(
                          context: context,
                          initialTime: TimeOfDay.now(),
                        );
                        if (selectedTime != null && mounted) {
                          final scheduledFor = DateTime(
                            selectedDate.year,
                            selectedDate.month,
                            selectedDate.day,
                            selectedTime.hour,
                            selectedTime.minute,
                          );
                          if (scheduledFor.isAfter(DateTime.now())) {
                            _sendText(scheduledFor: scheduledFor);
                          } else {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: AppText('يجب أن يكون الوقت في المستقبل.'),
                              ),
                            );
                          }
                        }
                      }
                    },
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<List<({String path, Uint8List? bytes, String name})>>
  _readNativeWindowsClipboardFiles() async {
    if (kIsWeb || !Platform.isWindows) {
      return const <({String path, Uint8List? bytes, String name})>[];
    }
    try {
      const psScript = r'''
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
if ([System.Windows.Forms.Clipboard]::ContainsFileDropList()) {
  $files = [System.Windows.Forms.Clipboard]::GetFileDropList()
  @{ type = 'files'; paths = @($files) } | ConvertTo-Json -Compress
} elseif ([System.Windows.Forms.Clipboard]::ContainsImage()) {
  $img = [System.Windows.Forms.Clipboard]::GetImage()
  if ($null -ne $img) {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("clipboard_" + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + ".png")
    $img.Save($tmp, [System.Drawing.Imaging.ImageFormat]::Png)
    $img.Dispose()
    @{ type = 'files'; paths = @($tmp) } | ConvertTo-Json -Compress
  } else {
    '{"type":"none"}'
  }
} else {
  '{"type":"none"}'
}
''';
      final result = await Process.run(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-STA', '-Command', psScript],
        runInShell: false,
      );
      if (result.exitCode != 0) {
        return const <({String path, Uint8List? bytes, String name})>[];
      }
      final stdoutStr = (result.stdout?.toString() ?? '').trim();
      if (stdoutStr.isEmpty) {
        return const <({String path, Uint8List? bytes, String name})>[];
      }
      final decoded = jsonDecode(stdoutStr);
      if (decoded is Map && decoded['type'] == 'files') {
        final rawPaths = decoded['paths'];
        final out = <({String path, Uint8List? bytes, String name})>[];
        if (rawPaths is List) {
          for (final item in rawPaths) {
            final filePath = item?.toString().trim() ?? '';
            if (filePath.isEmpty) continue;
            final f = File(filePath);
            if (await f.exists()) {
              out.add((path: filePath, bytes: null, name: p.windows.basename(filePath)));
            }
          }
        }
        return out;
      }
    } catch (_) {}
    return const <({String path, Uint8List? bytes, String name})>[];
  }

  Future<bool> _handlePasteFromClipboard() async {
    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    final conversation =
        overview?.conversations
            .where((c) => c.id == _conversationId)
            .firstOrNull ??
        widget.conversation;
    if (_isReadOnlyConversation(conversation)) {
      return false;
    }

    // 1. Electron (kIsWeb) clipboard file & image check
    if (kIsWeb) {
      if (!web_bridge.isElectron()) {
        return false;
      }
      final clipRes = await web_bridge.electronReadClipboardFiles();
      if (clipRes['hasFiles'] != true) {
        final err = clipRes['error']?.toString().trim() ?? '';
        if (err.isNotEmpty && clipRes['success'] == false && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: AppText(err)),
          );
          return true;
        }
        return false;
      }

      final rawFiles = clipRes['files'];
      if (rawFiles is! List || rawFiles.isEmpty) {
        return false;
      }

      final platformFiles = <PlatformFile>[];
      for (final item in rawFiles) {
        if (item is! Map) continue;
        final name = item['name']?.toString().trim() ?? 'clipboard_file';
        final b64 = item['base64']?.toString() ?? '';
        final filePath = item['path']?.toString() ?? '';
        final rawSize = item['size'];
        final size = rawSize is int ? rawSize : (int.tryParse(rawSize?.toString() ?? '') ?? 0);

        if (b64.isNotEmpty) {
          try {
            final bytes = base64Decode(b64);
            if (bytes.isNotEmpty) {
              platformFiles.add(
                PlatformFile(
                  name: name,
                  path: filePath.isNotEmpty ? filePath : null,
                  size: size > 0 ? size : bytes.length,
                  bytes: bytes,
                ),
              );
              continue;
            }
          } catch (_) {}
        }

        // Fast path for large files / documents: no base64 bytes loaded into memory!
        if (filePath.isNotEmpty) {
          platformFiles.add(
            PlatformFile(
              name: name,
              path: filePath,
              size: size,
              bytes: null,
            ),
          );
        }
      }

      if (platformFiles.isEmpty) {
        return false;
      }

      if (platformFiles.length == 1) {
        final single = platformFiles.first;
        if (!mounted) return true;
        final sendDraft = await showAttachmentSendDialog(
          context,
          single.path ?? single.name,
          initialBytes: single.bytes,
          knownFileSize: single.size,
        );
        if (sendDraft == null) {
          return true;
        }
        await _sendPreparedFile(
          conversation: conversation,
          sendPath: sendDraft.filePath,
          displayName: sendDraft.displayName,
          restrictForwardAndDownload: sendDraft.restrictForwardAndDownload,
          caption: sendDraft.caption,
          fileBytes: sendDraft.fileBytes ?? single.bytes,
          sourceFileName: sendDraft.displayName,
          knownFileSize: sendDraft.fileSize ?? single.size,
        );
        return true;
      }

      final allImages = platformFiles.every((f) {
        final ext = p.extension(f.name).toLowerCase();
        return const {'.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp'}
            .contains(ext);
      });
      await _sendPickedWebFiles(
        conversation: conversation,
        files: platformFiles,
        isImageBatch: allImages,
      );
      return true;
    }

    // 2. Native Windows Desktop clipboard file & image check
    final copiedFiles = await _readNativeWindowsClipboardFiles();
    if (copiedFiles.isEmpty) {
      return false;
    }

    final paths = copiedFiles.map((f) => f.path).toList();
    if (paths.length == 1) {
      if (!mounted) return true;
      final sendDraft = await showAttachmentSendDialog(context, paths.first);
      if (sendDraft == null) {
        return true;
      }
      await _sendPreparedFile(
        conversation: conversation,
        sendPath: sendDraft.filePath,
        displayName: sendDraft.displayName,
        restrictForwardAndDownload: sendDraft.restrictForwardAndDownload,
        caption: sendDraft.caption,
      );
      return true;
    }

    final restrictForwardAndDownload = await _confirmBatchFileSend(paths);
    if (restrictForwardAndDownload == null) {
      return true;
    }

    Map<String, dynamic>? fixedBroadcastMetadata;
    if (conversation.type == 'broadcast') {
      fixedBroadcastMetadata = await _pickBroadcastTargetsMetadata();
      if (fixedBroadcastMetadata == null) {
        return true;
      }
    }

    final mediaGroupId = 'album_${DateTime.now().microsecondsSinceEpoch}';
    final results = await Future.wait(
      paths.map(
        (path) => _sendPreparedFile(
          conversation: conversation,
          sendPath: path,
          displayName: p.windows.basename(path),
          restrictForwardAndDownload: restrictForwardAndDownload,
          fixedBroadcastMetadata: fixedBroadcastMetadata,
          extraMetadata: {
            'mediaGroupId': mediaGroupId,
            'mediaGroupSize': paths.length,
          },
          showFailureSnackbar: false,
        ),
      ),
    );
    final sentCount = results.where((ok) => ok).length;
    final skippedCount = results.length - sentCount;

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: AppText(
            skippedCount == 0
                ? 'تم إرسال $sentCount ملف.'
                : 'تم إرسال $sentCount ملف وتخطي $skippedCount ملف بسبب الحجم.',
          ),
        ),
      );
    }
    return true;
  }

  Future<void> _sendFile([String? droppedPath]) async {
    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    final conversation =
        overview?.conversations
            .where((c) => c.id == _conversationId)
            .firstOrNull ??
        widget.conversation;
    if (_isReadOnlyConversation(conversation)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: AppText(_readOnlyBannerText(conversation))),
        );
      }
      return;
    }

    if (droppedPath != null && droppedPath.isNotEmpty) {
      await _sendPreparedFile(
        conversation: conversation,
        sendPath: droppedPath,
        displayName: p.windows.basename(droppedPath),
        restrictForwardAndDownload: false,
      );
      return;
    }

    final List<String> paths;
    final Map<String, int> fileSizes = {};

    if (kIsWeb && web_bridge.isElectron()) {
      final electronFiles = await web_bridge.pickElectronFiles(
        allowMultiple: true,
        isImageOnly: false,
      );
      if (electronFiles == null || electronFiles.isEmpty) {
        return;
      }
      paths = electronFiles
          .map((f) => f['path']?.toString())
          .whereType<String>()
          .where((p) => p.isNotEmpty)
          .toList();
      for (final f in electronFiles) {
        final p = f['path']?.toString();
        final sz = (f['size'] as num?)?.toInt();
        if (p != null && sz != null) fileSizes[p] = sz;
      }
    } else {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: kIsWeb,
      );
      if (result == null || result.files.isEmpty) {
        return;
      }

      if (kIsWeb) {
        await _sendPickedWebFiles(
          conversation: conversation,
          files: result.files,
          isImageBatch: false,
        );
        return;
      }

      paths = result.files
          .map((entry) => entry.path)
          .whereType<String>()
          .where((path) => path.isNotEmpty)
          .toList();
    }
    if (paths.isEmpty) {
      return;
    }

    if (paths.length == 1) {
      final singlePath = paths.first;
      if (!mounted) {
        return;
      }
      final sendDraft = await showAttachmentSendDialog(context, singlePath);
      if (sendDraft == null) {
        return;
      }
      await _sendPreparedFile(
        conversation: conversation,
        sendPath: sendDraft.filePath,
        displayName: sendDraft.displayName,
        restrictForwardAndDownload: sendDraft.restrictForwardAndDownload,
        caption: sendDraft.caption,
      );
      return;
    }

    final restrictForwardAndDownload = await _confirmBatchFileSend(paths);
    if (restrictForwardAndDownload == null) {
      return;
    }

    Map<String, dynamic>? fixedBroadcastMetadata;
    if (conversation.type == 'broadcast') {
      fixedBroadcastMetadata = await _pickBroadcastTargetsMetadata();
      if (fixedBroadcastMetadata == null) {
        return;
      }
    }

    final mediaGroupId = 'album_${DateTime.now().microsecondsSinceEpoch}';
    final results = await Future.wait(
      paths.map(
        (path) => _sendPreparedFile(
          conversation: conversation,
          sendPath: path,
          displayName: p.windows.basename(path),
          restrictForwardAndDownload: restrictForwardAndDownload,
          fixedBroadcastMetadata: fixedBroadcastMetadata,
          extraMetadata: {
            'mediaGroupId': mediaGroupId,
            'mediaGroupSize': paths.length,
          },
          showFailureSnackbar: false,
        ),
      ),
    );
    final sentCount = results.where((ok) => ok).length;
    final skippedCount = results.length - sentCount;

    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: AppText(
          skippedCount == 0
              ? 'تم إرسال $sentCount ملف.'
              : 'تم إرسال $sentCount ملف وتخطي $skippedCount ملف بسبب الحجم.',
        ),
      ),
    );
  }

  Future<void> _sendImage() async {
    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    final conversation =
        overview?.conversations
            .where((c) => c.id == _conversationId)
            .firstOrNull ??
        widget.conversation;
    if (_isReadOnlyConversation(conversation)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: AppText(_readOnlyBannerText(conversation))),
        );
      }
      return;
    }

    final List<String> paths;
    final Map<String, int> fileSizes = {};

    if (kIsWeb && web_bridge.isElectron()) {
      final electronFiles = await web_bridge.pickElectronFiles(
        allowMultiple: true,
        isImageOnly: true,
      );
      if (electronFiles == null || electronFiles.isEmpty) {
        return;
      }
      paths = electronFiles
          .map((f) => f['path']?.toString())
          .whereType<String>()
          .where((p) => p.isNotEmpty)
          .toList();
      for (final f in electronFiles) {
        final p = f['path']?.toString();
        final sz = (f['size'] as num?)?.toInt();
        if (p != null && sz != null) fileSizes[p] = sz;
      }
    } else {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: FileType.image,
        withData: kIsWeb,
      );
      if (result == null || result.files.isEmpty) {
        return;
      }

      if (kIsWeb) {
        await _sendPickedWebFiles(
          conversation: conversation,
          files: result.files,
          isImageBatch: true,
        );
        return;
      }

      paths = result.files
          .map((entry) => entry.path)
          .whereType<String>()
          .where((path) => path.isNotEmpty)
          .toList();
    }
    if (paths.isEmpty) {
      return;
    }

    if (paths.length == 1) {
      if (!mounted) {
        return;
      }
      final sendDraft = await showAttachmentSendDialog(context, paths.first);
      if (sendDraft == null) {
        return;
      }
      await _sendPreparedFile(
        conversation: conversation,
        sendPath: sendDraft.filePath,
        displayName: sendDraft.displayName,
        restrictForwardAndDownload: sendDraft.restrictForwardAndDownload,
        caption: sendDraft.caption,
      );
      return;
    }

    final restrictForwardAndDownload = await _confirmBatchFileSend(paths);
    if (restrictForwardAndDownload == null) {
      return;
    }

    Map<String, dynamic>? fixedBroadcastMetadata;
    if (conversation.type == 'broadcast') {
      fixedBroadcastMetadata = await _pickBroadcastTargetsMetadata();
      if (fixedBroadcastMetadata == null) {
        return;
      }
    }

    final mediaGroupId = 'album_${DateTime.now().microsecondsSinceEpoch}';
    final results = await Future.wait(
      paths.map(
        (path) => _sendPreparedFile(
          conversation: conversation,
          sendPath: path,
          displayName: p.windows.basename(path),
          restrictForwardAndDownload: restrictForwardAndDownload,
          fixedBroadcastMetadata: fixedBroadcastMetadata,
          showFailureSnackbar: false,
          extraMetadata: {
            'mediaGroupId': mediaGroupId,
            'mediaGroupSize': paths.length,
          },
        ),
      ),
    );
    final sentCount = results.where((ok) => ok).length;
    final skippedCount = results.length - sentCount;

    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: AppText(
          skippedCount == 0
              ? 'تم إرسال $sentCount صورة.'
              : 'تم إرسال $sentCount صورة وتخطي $skippedCount ملف بسبب الحجم.',
        ),
      ),
    );
  }

  Future<void> _createPoll() async {
    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    final conversation =
        overview?.conversations
            .where((c) => c.id == _conversationId)
            .firstOrNull ??
        widget.conversation;
    if (_isReadOnlyConversation(conversation)) return;

    final pollData = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => const PollCreatorDialog(),
    );

    if (pollData == null || !mounted) return;

    final metadata = {
      'question': pollData['question'],
      'isAnonymous': pollData['isAnonymous'],
      'isMultipleChoice': pollData['isMultipleChoice'],
      'options': pollData['options'],
      'votes': <String, dynamic>{},
    };

    try {
      await ref
          .read(
            conversationMessagesControllerProvider(_conversationId).notifier,
          )
          .sendMessage(
            content: '',
            messageType: 'poll',
            metadata: metadata,
            replyToMessageId: _replyingTo?.id,
          );
      if (mounted) {
        setState(() => _replyingTo = null);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: AppText('Failed to create poll: $e')));
      }
    }
  }

  Future<void> _createChecklist() async {
    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    final conversation =
        overview?.conversations
            .where((c) => c.id == _conversationId)
            .firstOrNull ??
        widget.conversation;
    if (_isReadOnlyConversation(conversation)) return;

    final pollData = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => const PollCreatorDialog(isChecklistMode: true),
    );

    if (pollData == null || !mounted) return;

    final metadata = {
      'question': pollData['question'],
      'isAnonymous': false,
      'isMultipleChoice': true,
      'isChecklist': true,
      'options': pollData['options'],
      'votes': <String, dynamic>{},
    };

    try {
      await ref
          .read(
            conversationMessagesControllerProvider(_conversationId).notifier,
          )
          .sendMessage(
            content: '',
            messageType: 'checklist',
            metadata: metadata,
            replyToMessageId: _replyingTo?.id,
          );
      if (mounted) {
        setState(() => _replyingTo = null);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: AppText('Failed to create checklist: $e')),
        );
      }
    }
  }

  Future<void> _openGifPicker() async {
    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    final conversation =
        overview?.conversations
            .where((c) => c.id == _conversationId)
            .firstOrNull ??
        widget.conversation;
    if (_isReadOnlyConversation(conversation)) return;

    final sticker = await showDialog<LocalSticker>(
      context: context,
      builder: (_) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: const SizedBox(width: 500, height: 600, child: GifPickerPanel()),
      ),
    );

    if (sticker != null && mounted) {
      final ext = resolveStickerExtension(sticker.bytes, sticker.name);
      final safeBaseName = p.basenameWithoutExtension(sticker.name);
      final finalName = '$safeBaseName$ext';
      await _sendPreparedFile(
        conversation: conversation,
        sendPath: finalName,
        displayName: finalName,
        sourceFileName: finalName,
        fileBytes: sticker.bytes,
        restrictForwardAndDownload: false,
        isSticker: true,
      );
    }
  }

  Future<void> _togglePoll(String messageId, bool isCurrentlyClosed) async {
    final actionName =
        isCurrentlyClosed ? 'إعادة فتح التصويت' : 'إغلاق التصويت';
    try {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: AppText('جاري $actionName... ⏳'),
            duration: const Duration(seconds: 1),
          ),
        );
      }
      await ref
          .read(
            conversationMessagesControllerProvider(_conversationId).notifier,
          )
          .togglePollStatus(messageId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: AppText(
              isCurrentlyClosed
                  ? 'تمت إعادة فتح التصويت بنجاح 🔓'
                  : 'تم إغلاق التصويت بنجاح 🔒',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: AppText('فشل $actionName: $e')),
        );
      }
    }
  }

  Future<void> _votePoll(String messageId, List<String> optionIds) async {
    try {
      await ref
          .read(
            conversationMessagesControllerProvider(_conversationId).notifier,
          )
          .votePoll(messageId, optionIds);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: AppText('Failed to vote: $e')));
      }
    }
  }

  Future<void> _exportPoll(String messageId) async {
    try {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('جاري تصدير نتائج الاستطلاع... ⏳'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      final filePathOrName = await ref
          .read(chatRepositoryProvider)
          .downloadPollExport(messageId);

      if (kIsWeb) {
        if (web_bridge.isElectron()) {
          final opened = await web_bridge.openElectronLocalFile(filePathOrName);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: AppText(
                  opened
                      ? 'تم تصدير وفتح ملف النتائج بنجاح! 📊'
                      : 'تم حفظ ملف النتائج في مجلد التنزيلات: $filePathOrName',
                ),
                duration: const Duration(seconds: 3),
              ),
            );
          }
        } else {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: AppText('تم تنزيل ملف النتائج بنجاح! 📊'),
                duration: Duration(seconds: 3),
              ),
            );
          }
        }
        return;
      }

      final result = await OpenFilex.open(filePathOrName);
      if (result.type != ResultType.done) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: AppText(
                'تم حفظ الملف بنجاح ولكن تعذر فتحه تلقائياً: ${result.message}',
              ),
            ),
          );
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: AppText('تم تصدير وفتح ملف النتائج بنجاح! 📊'),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: AppText('فشل تصدير الاستطلاع: $e')));
      }
    }
  }

  Future<void> _sendScreenshotFromOpenWindow() async {
    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    final conversation =
        overview?.conversations
            .where((c) => c.id == _conversationId)
            .firstOrNull ??
        widget.conversation;
    if (_isReadOnlyConversation(conversation)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: AppText(_readOnlyBannerText(conversation))),
        );
      }
      return;
    }

    // ignore: unused_local_variable
    final messagesState = ref.read(
      conversationMessagesControllerProvider(_conversationId),
    );

    final windows = await _listOpenDesktopWindows();
    if (!mounted) {
      return;
    }
    final selectedWindow = windows.isEmpty
        ? null
        : await _showDesktopWindowPicker(windows);
    if (!mounted || (windows.isNotEmpty && selectedWindow == null)) {
      return;
    }

    try {
      // ── Electron (kIsWeb): main process captures and returns base64 PNG ──
      if (kIsWeb) {
        final String? base64Png = selectedWindow == null
            ? await web_bridge.electronCaptureScreen()
            : await web_bridge.electronCaptureWindow(selectedWindow.windowId);

        if (base64Png == null || base64Png.isEmpty) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: AppText('تعذر التقاط لقطة الشاشة.')),
            );
          }
          return;
        }

        final pngBytes = base64Decode(base64Png);
        final fileName =
            'screenshot_${DateTime.now().millisecondsSinceEpoch}.png';
        await _sendPreparedFile(
          conversation: conversation,
          sendPath: fileName,
          fileBytes: pngBytes,
          displayName: fileName,
          restrictForwardAndDownload: false,
        );
        return;
      }

      // ── Native Windows: write to temp file then send ──
      final fileName =
          'screenshot_${DateTime.now().millisecondsSinceEpoch}.bmp';
      final targetPath = p.join(Directory.systemTemp.path, fileName);

      final captured = selectedWindow == null
          ? await _capturePrimaryScreen(targetPath)
          : await _captureSelectedWindow(selectedWindow, targetPath);
      if (!captured) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: AppText(
                'تعذر التقاط لقطة الشاشة. أعد فتح التطبيق بالكامل لو كان محدثًا للتو.',
              ),
            ),
          );
        }
        return;
      }

      final file = File(targetPath);
      if (!await file.exists()) {
        return;
      }

      var finalPath = targetPath;
      var finalName = fileName;
      try {
        final bmpBytes = await file.readAsBytes();
        final ui.Codec codec = await ui.instantiateImageCodec(bmpBytes);
        final ui.FrameInfo frameInfo = await codec.getNextFrame();
        final ui.Image image = frameInfo.image;
        final pngData = await image.toByteData(format: ui.ImageByteFormat.png);
        if (pngData != null) {
          final pngBytes = pngData.buffer.asUint8List();
          final pngFileName = fileName.replaceAll('.bmp', '.png');
          final pngPath = targetPath.replaceAll('.bmp', '.png');
          final pngFile = File(pngPath);
          await pngFile.writeAsBytes(pngBytes, flush: true);
          if (await pngFile.exists()) {
            finalPath = pngPath;
            finalName = pngFileName;
            unawaited(file.delete().catchError((_) => file));
          }
        }
      } catch (e) {
        debugPrint('Failed to compress BMP to PNG: $e');
      }

      await _sendPreparedFile(
        conversation: conversation,
        sendPath: finalPath,
        displayName: finalName,
        restrictForwardAndDownload: false,
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: AppText('تعذر التقاط لقطة الشاشة: $error')),
      );
    }
  }

  Future<bool> _captureSelectedWindow(
    _DesktopOpenWindow selectedWindow,
    String targetPath,
  ) async {
    // Note: Electron (kIsWeb) path is handled upstream in _sendScreenshotFromOpenWindow.
    return await _windowChannel.invokeMethod<bool>('captureWindowImage', {
          'windowId': selectedWindow.windowId,
          'imagePath': targetPath,
        }) ??
        false;
  }

  Future<bool> _capturePrimaryScreen(String targetPath) async {
    // Note: Electron (kIsWeb) path is handled upstream in _sendScreenshotFromOpenWindow.
    try {
      return await _windowChannel.invokeMethod<bool>(
            'capturePrimaryScreenImage',
            {'imagePath': targetPath},
          ) ??
          false;
    } on MissingPluginException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText(
              'ميزة لقطة الشاشة تحتاج إعادة تشغيل كاملة للتطبيق بعد التحديث.',
            ),
          ),
        );
      }
      return false;
    }
  }

  Future<List<_DesktopOpenWindow>> _listOpenDesktopWindows() async {
    try {
      List<Map<String, dynamic>> rawList;
      if (kIsWeb) {
        rawList = await web_bridge.electronListOpenWindows();
      } else {
        final result = await _windowChannel.invokeMethod<dynamic>(
          'listOpenWindows',
        );
        if (result is! List) {
          return const <_DesktopOpenWindow>[];
        }
        rawList = result
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
      return rawList
          .map((entry) {
            final rawId = entry['windowId'];
            final windowId = rawId is int ? rawId : int.tryParse('$rawId');
            final rawTitle = entry['title']?.toString().trim() ?? '';
            final title = rawTitle.isNotEmpty ? rawTitle : 'Untitled window';
            final appName = entry['appName']?.toString().trim() ?? '';
            if (windowId == null || windowId <= 0) {
              return null;
            }
            return _DesktopOpenWindow(
              windowId: windowId,
              title: title,
              appName: appName,
            );
          })
          .whereType<_DesktopOpenWindow>()
          .toList(growable: false)
        ..sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
    } catch (_) {
      return const <_DesktopOpenWindow>[];
    }
  }

  Future<_DesktopOpenWindow?> _showDesktopWindowPicker(
    List<_DesktopOpenWindow> windows,
  ) {
    return showDialog<_DesktopOpenWindow>(
      context: context,
      barrierDismissible: true,
      builder: (context) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final listController = ScrollController();
        return Dialog(
          child: SizedBox(
            width: 560,
            height: 520,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const AppText(
                    'اختَر البرنامج المطلوب تصويره',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  AppText(
                    'اضغط على البرنامج وسيتم إرسال لقطة الشاشة مباشرة.',
                    style: TextStyle(
                      fontSize: 12,
                      color: isDark ? Colors.white60 : const Color(0xFF6E7B88),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isDark
                              ? Colors.white12
                              : const Color(0xFFE3E9F0),
                        ),
                      ),
                      child: Scrollbar(
                        controller: listController,
                        thumbVisibility: true,
                        child: ListView.separated(
                          controller: listController,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          itemCount: windows.length,
                          separatorBuilder: (_, _) => Divider(
                            height: 1,
                            color: isDark
                                ? Colors.white10
                                : const Color(0xFFF0F3F7),
                          ),
                          itemBuilder: (context, index) {
                            final window = windows[index];
                            final subtitle = window.appName.isEmpty
                                ? window.title
                                : '${window.appName} - ${window.title}';
                            return ListTile(
                              dense: true,
                              leading: _buildWindowIcon(window, isDark: isDark),
                              title: AppText(
                                window.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: AppText(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: isDark
                                      ? Colors.white60
                                      : const Color(0xFF6E7B88),
                                ),
                              ),
                              trailing: Icon(
                                Icons.chevron_right_rounded,
                                color: isDark
                                    ? Colors.white38
                                    : const Color(0xFF9AA7B6),
                              ),
                              onTap: () => Navigator.of(context).pop(window),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const AppText('إلغاء'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildWindowIcon(_DesktopOpenWindow window, {required bool isDark}) {
    final key = '${window.appName} ${window.title}'.toLowerCase();
    IconData icon = Icons.apps_rounded;
    Color color = const Color(0xFF2F80ED);

    if (key.contains('chrome') ||
        key.contains('edge') ||
        key.contains('firefox')) {
      icon = Icons.public_rounded;
      color = const Color(0xFF2D9CDB);
    } else if (key.contains('explorer') || key.contains('folder')) {
      icon = Icons.folder_open_rounded;
      color = const Color(0xFFF2B94E);
    } else if (key.contains('word')) {
      icon = Icons.description_rounded;
      color = const Color(0xFF2F80ED);
    } else if (key.contains('excel')) {
      icon = Icons.table_chart_rounded;
      color = const Color(0xFF27AE60);
    } else if (key.contains('powerpoint')) {
      icon = Icons.slideshow_rounded;
      color = const Color(0xFFEB5757);
    } else if (key.contains('code') || key.contains('visual studio')) {
      icon = Icons.code_rounded;
      color = const Color(0xFF9B51E0);
    } else if (key.contains('notepad') || key.contains('text')) {
      icon = Icons.notes_rounded;
      color = const Color(0xFF56CCF2);
    }

    final bg = isDark
        ? color.withValues(alpha: 0.24)
        : color.withValues(alpha: 0.14);
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, size: 19, color: color),
    );
  }

  Future<void> _showComposerReactionPicker() async {
    final messagesState = ref
        .read(conversationMessagesControllerProvider(_conversationId))
        .valueOrNull;
    ChatMessage? target = _replyingTo;
    if (target == null) {
      final messages = messagesState?.messages ?? const <ChatMessage>[];
      for (final message in messages.reversed) {
        if (!message.isDeleted) {
          target = message;
          break;
        }
      }
    }

    if (target == null) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: AppText('لا توجد رسالة متاحة لإضافة رياكت عليها.'),
        ),
      );
      return;
    }

    if (!mounted) {
      return;
    }
    final messageId = target.id;
    await showChatReactionPickerDialog(
      context: context,
      onReact: (unicode) async {
        await ref
            .read(
              conversationMessagesControllerProvider(_conversationId).notifier,
            )
            .toggleReaction(messageId: messageId, emoji: unicode);
      },
    );
  }

  Future<void> _sendPickedWebFiles({
    required ChatConversation conversation,
    required List<PlatformFile> files,
    required bool isImageBatch,
  }) async {
    final usableFiles = files
        .where((entry) =>
            (entry.bytes != null && entry.bytes!.isNotEmpty) ||
            (entry.path != null && entry.path!.isNotEmpty))
        .toList();
    if (usableFiles.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: AppText('تعذر قراءة الملفات من المتصفح.')),
        );
      }
      return;
    }

    if (usableFiles.length == 1) {
      final file = usableFiles.single;
      await _sendPreparedFile(
        conversation: conversation,
        sendPath: file.path ?? file.name,
        displayName: file.name,
        restrictForwardAndDownload: false,
        fileBytes: file.bytes,
        sourceFileName: file.name,
        knownFileSize: file.size,
      );
      return;
    }

    final names = usableFiles.map((entry) => entry.name).toList();
    final restrictForwardAndDownload = await _confirmBatchFileSend(names);
    if (restrictForwardAndDownload == null) {
      return;
    }

    Map<String, dynamic>? fixedBroadcastMetadata;
    if (conversation.type == 'broadcast') {
      fixedBroadcastMetadata = await _pickBroadcastTargetsMetadata();
      if (fixedBroadcastMetadata == null) {
        return;
      }
    }

    final mediaGroupId = isImageBatch
        ? 'album_${DateTime.now().microsecondsSinceEpoch}'
        : null;
    final results = await Future.wait(
      usableFiles.map(
        (file) => _sendPreparedFile(
          conversation: conversation,
          sendPath: file.path ?? file.name,
          displayName: file.name,
          restrictForwardAndDownload: restrictForwardAndDownload,
          fileBytes: file.bytes,
          sourceFileName: file.name,
          knownFileSize: file.size,
          fixedBroadcastMetadata: fixedBroadcastMetadata,
          showFailureSnackbar: false,
          extraMetadata: mediaGroupId == null
              ? null
              : {
                  'mediaGroupId': mediaGroupId,
                  'mediaGroupSize': usableFiles.length,
                },
        ),
      ),
    );
    final sentCount = results.where((ok) => ok).length;
    final skippedCount = results.length - sentCount;

    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: AppText(
          skippedCount == 0
              ? (isImageBatch
                    ? 'تم إرسال $sentCount صورة.'
                    : 'تم إرسال $sentCount ملف.')
              : 'تم إرسال $sentCount وتخطي $skippedCount بسبب الحجم أو نوع الملف.',
        ),
      ),
    );
  }

  Future<bool> _sendPreparedFile({
    required ChatConversation conversation,
    required String sendPath,
    required String displayName,
    required bool restrictForwardAndDownload,
    String? caption,
    Uint8List? fileBytes,
    String? sourceFileName,
    int? knownFileSize,
    Map<String, dynamic>? fixedBroadcastMetadata,
    Map<String, dynamic>? extraMetadata,
    bool isSticker = false,
    bool showFailureSnackbar = true,
  }) async {
    if (isChatAttachmentExtensionBlocked(sendPath)) {
      if (showFailureSnackbar && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: AppText(kChatBlockedAttachmentUserMessage)),
        );
      }
      return false;
    }

    final fileSize = knownFileSize ??
        fileBytes?.length ??
        (kIsWeb ? 0 : await File(sendPath).length());
    if (fileSize > _maxChatAttachmentBytes()) {
      if (showFailureSnackbar && mounted) {
        _showChatAttachmentSizeExceededSnackbar();
      }
      return false;
    }

    final broadcastMetadata =
        fixedBroadcastMetadata ?? await _pickBroadcastTargetsMetadata();
    if (conversation.type == 'broadcast' && broadcastMetadata == null) {
      return false;
    }

    final targetConversationId = conversation.id;
    final capturedReplyTo = _replyingTo;
    final metadata = <String, dynamic>{
      ...?_replyMetadata(capturedReplyTo),
      ...?broadcastMetadata,
      ...?extraMetadata,
      if (_extractMentions(displayName).isNotEmpty)
        'mentions': _extractMentions(displayName),
      'attachmentPolicy': {
        'allowDownload': !restrictForwardAndDownload,
        'allowForward': !restrictForwardAndDownload,
      },
      if (restrictForwardAndDownload)
        'allowForward': false,
      if (isSticker) 'sticker': true,
    };

    if (mounted && _replyingTo != null) {
      setState(() {
        _replyingTo = null;
        _editingMessage = null;
      });
    }

    final transferManager = _container.read(chatTransferManagerProvider.notifier);
    final success = await transferManager.startUpload(
      conversationId: targetConversationId,
      sendPath: sendPath,
      displayName: displayName,
      metadata: metadata,
      caption: caption,
      fileBytes: fileBytes,
      sourceFileName: sourceFileName ?? displayName,
      replyToMessageId: capturedReplyTo?.id,
      onCompleted: () {
        if (mounted && _conversationId == targetConversationId) {
          _scrollToBottom();
        }
      },
      onError: (errMsg) {
        if (showFailureSnackbar && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: AppText(errMsg)),
          );
        }
      },
    );
    return success;
  }

  Future<bool?> _confirmBatchFileSend(List<String> paths) async {
    bool restrictForwardAndDownload = false;
    final imagePaths = kIsWeb
        ? <String>[]
        : paths
              .where((path) {
                final ext = p.extension(path).toLowerCase();
                return ext == '.png' ||
                    ext == '.jpg' ||
                    ext == '.jpeg' ||
                    ext == '.webp' ||
                    ext == '.gif';
              })
              .take(8)
              .toList();

    return showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: AppText('إرسال ${paths.length} ملفات'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (imagePaths.isNotEmpty) ...[
                    const AppText(
                      'معاينة الصور',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: imagePaths
                          .map(
                            (imagePath) => ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: Image.file(
                                File(imagePath),
                                width: 70,
                                height: 70,
                                fit: BoxFit.cover,
                              ),
                            ),
                          )
                          .toList(),
                    ),
                    const SizedBox(height: 12),
                  ],
                  const AppText(
                    'الملفات المحددة',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  ...paths
                      .take(10)
                      .map(
                        (path) => Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: AppText(
                            '• ${p.windows.basename(path)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                  if (paths.length > 10)
                    AppText('... و ${paths.length - 10} ملف إضافي'),
                  const SizedBox(height: 12),
                  CheckboxListTile(
                    value: restrictForwardAndDownload,
                    contentPadding: EdgeInsets.zero,
                    title: const AppText('منع إعادة التوجيه والتحميل'),
                    onChanged: (value) => setDialogState(() {
                      restrictForwardAndDownload = value == true;
                    }),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const AppText('إلغاء'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(context).pop(restrictForwardAndDownload),
              child: const AppText('إرسال'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _revealFileInFolder(String filePath) =>
      ChatTransferManager.showSavedFile(context, filePath, reveal: true);

  Future<void> _openLocalFilePath(String localPath, ChatMessage message) async {
    if (kIsWeb) {
      if (web_bridge.isElectron()) {
        final success = await web_bridge.openElectronLocalFile(localPath);
        if (!success && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            buildDownloadActionSnackBar(
              content: const AppText(
                'تعذر فتح الملف مباشرة. يمكنك نقله أو حفظه في مجلد آخر.',
              ),
              actionLabel: 'نقل / حفظ في...',
              onAction: () => _saveAttachmentAs(message),
            ),
          );
        }
      }
      return;
    }

    // Native Flutter Desktop
    final openResult = await OpenFilex.open(localPath);
    if (openResult.type != ResultType.done) {
      bool openedByFallback = false;
      if (!kIsWeb && Platform.isWindows) {
        try {
          final result = await Process.run(
            'cmd',
            ['/c', 'start', '', localPath],
            runInShell: true,
          );
          openedByFallback = (result.exitCode == 0);
        } catch (_) {}
      }
      if (!openedByFallback && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildDownloadActionSnackBar(
            content: AppText(
              openResult.type == ResultType.noAppToOpen
                  ? 'تم حفظ الملف، ولكن لا يوجد برنامج مثبت لفتحه (${p.extension(localPath)}).'
                  : 'تم حفظ الملف. تعذر فتحه تلقائيًا: ${openResult.message}',
            ),
            actionLabel: 'عرض في المجلد',
            onAction: () => _revealFileInFolder(localPath),
          ),
        );
      }
    }
  }

  Future<void> _saveAttachmentAs(ChatMessage message) async {
    if (!message.attachmentDownloadAllowed) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: AppText('غير مسموح بحفظ هذا المرفق.')),
        );
      }
      return;
    }

    try {
      final suggestedName = p.basename(message.fileName ?? 'attachment');
      String? destinationPath;

      if (kIsWeb) {
        if (web_bridge.isElectron()) {
          destinationPath = await web_bridge.pickElectronSavePath(
            defaultFileName: suggestedName,
            title: 'نقل أو حفظ الملف في...',
          );
        } else {
          final repo = ref.read(chatRepositoryProvider);
          await repo.downloadAttachment(message);
          return;
        }
      } else {
        destinationPath = await FilePicker.platform.saveFile(
          dialogTitle: 'نقل أو حفظ الملف في...',
          fileName: suggestedName,
          lockParentWindow: true,
        );
      }

      if (destinationPath == null || destinationPath.trim().isEmpty) {
        return;
      }

      final transferManager = _container.read(chatTransferManagerProvider.notifier);
      unawaited(
        transferManager.startDownload(
          message: message,
          targetFilePath: destinationPath.trim(),
          openAfterDownload: false,
          onCompleted: (savedPath) {
            if (!mounted) return;
            final fileName = p.basename(savedPath);
            ScaffoldMessenger.of(context).hideCurrentSnackBar();
            ScaffoldMessenger.of(context).showSnackBar(
              buildDownloadActionSnackBar(
                content: Row(
                  children: [
                    const Icon(
                      Icons.check_circle_rounded,
                      color: Color(0xFF34C759),
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: AppText(
                        'تم نقل وحفظ $fileName بنجاح',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                actionLabel: 'عرض في المجلد',
                onAction: () => _revealFileInFolder(savedPath),
              ),
            );
          },
          onError: (errMsg) {
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: AppText(errMsg)),
            );
          },
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: AppText(
            error.toString().trim().isEmpty
                ? 'تعذر حفظ الملف حاليًا'
                : error.toString(),
          ),
        ),
      );
    }
  }

  Future<void> _downloadAttachment(
    ChatMessage message, {
    bool openAfterDownload = false,
    bool forceSaveAs = false,
  }) async {
    if (forceSaveAs) {
      return _saveAttachmentAs(message);
    }

    if (openAfterDownload) {
      return _openAttachment(message);
    }

    if (!message.attachmentDownloadAllowed) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: AppText('هذا المرفق للعرض فقط. المرسل منع التحميل.'),
        ),
      );
      return;
    }
    final transferManager = _container.read(chatTransferManagerProvider.notifier);
    await transferManager.startDownload(
        message: message,
        openAfterDownload: false,
        onCompleted: (savedPath) {
          if (!mounted) return;
          if (kIsWeb && !web_bridge.isElectron()) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: AppText(
                  'تم تنزيل ${message.fileName ?? AppStrings.current('المرفق')} من المتصفح.',
                ),
              ),
            );
            return;
          }
          final fileName = p.basename(savedPath);
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            buildDownloadActionSnackBar(
              content: Row(
                children: [
                  const Icon(
                    Icons.check_circle_rounded,
                    color: Color(0xFF34C759),
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: AppText(
                      'تم حفظ $fileName في مجلد الملفات بنجاح',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              actionLabel: 'عرض في المجلد',
              onAction: () => _revealFileInFolder(savedPath),
            ),
          );
        },
        onError: (errMsg) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: AppText(errMsg)),
          );
        },
      );
  }
  Future<void> _saveReceivedSticker(ChatMessage message) async {
    if (!message.attachmentDownloadAllowed) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: AppText('غير مسموح بحفظ هذا المرفق.')),
        );
      }
      return;
    }
    try {
      Uint8List? bytes;
      try {
        final path = await ref
            .read(chatRepositoryProvider)
            .downloadAttachment(message);
        final file = File(path);
        if (await file.exists()) {
          bytes = await file.readAsBytes();
        }
      } catch (_) {}

      bytes ??= await ref
          .read(chatRepositoryProvider)
          .fetchAttachmentBytes(message);

      if (bytes.isEmpty) {
        throw Exception('ملف الملصق فارغ');
      }

      final ext = resolveStickerExtension(bytes, message.fileName);
      final safeName = message.fileName != null
          ? '${p.basenameWithoutExtension(message.fileName!)}$ext'
          : 'sticker_${message.id.substring(0, 6)}$ext';

      await saveLocalSticker(
        name: safeName,
        bytes: bytes,
        repository: ref.read(chatRepositoryProvider),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('تمت إضافة الملصق إلى مكتبة ملصقاتك بنجاح! ⭐'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: AppText('تعذر حفظ الملصق حاليًا.')),
        );
      }
    }
  }

  Future<void> _retryMessage(ChatMessage message) async {
    try {
      await ref
          .read(
            conversationMessagesControllerProvider(
              _conversationId,
            ).notifier,
          )
          .retryMessage(message);
    } catch (_) {
      // Handled and marked as failed by ConversationMessagesController
    }
  }

  Future<void> _openAttachment(ChatMessage message) async {
    if (!message.attachmentDownloadAllowed) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: AppText('هذا الملف للعرض فقط داخل الشات.')),
        );
      }
      return;
    }

    final transferManager = _container.read(chatTransferManagerProvider.notifier);
    unawaited(
      transferManager.startDownload(
        message: message,
        openAfterDownload: true,
        onCompleted: (savedPath) {
          if (!mounted) return;
          final fileName = p.basename(savedPath);
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            buildDownloadActionSnackBar(
              content: Row(
                children: [
                  const Icon(
                    Icons.check_circle_rounded,
                    color: Color(0xFF34C759),
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: AppText(
                      'تم حفظ $fileName في مجلد الملفات وفتحه بنجاح',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              actionLabel: 'عرض في المجلد',
              onAction: () => _revealFileInFolder(savedPath),
            ),
          );
        },
        onError: (errMsg) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: AppText('تعذر فتح الملف: $errMsg'),
            ),
          );
        },
      ),
    );
  }
  Future<void> _printAttachment(ChatMessage message) async {
    if (!message.isPrintableAttachment) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('هذا النوع من الملفات غير قابل للطباعة.'),
          ),
        );
      }
      return;
    }
    if (!message.attachmentDownloadAllowed) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: AppText('المرسل منع طباعة هذا المرفق.')),
        );
      }
      return;
    }
    final fileUrl = message.fileUrl;
    if (fileUrl == null || fileUrl.isEmpty) {
      return;
    }

    if (kIsWeb && web_bridge.isElectron()) {
      await _showElectronAttachmentPrintDialog(message);
      return;
    }

    final printService = ref.read(desktopPrintServiceProvider);
    final catalog = await printService.getPrinterCatalog();
    if (!mounted) return;

    final prefs = ref.read(userPreferencesControllerProvider).valueOrNull;
    final defaultPrinter = prefs?.preferredPrinterName ?? catalog.defaultPrinter;
    String? selectedPrinter = defaultPrinter;

    final shouldPrint = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: const Row(
                children: [
                  Icon(Icons.print_rounded, color: Color(0xFF007AFF), size: 24),
                  SizedBox(width: 10),
                  AppText('طباعة المرفق', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
                ],
              ),
              content: SizedBox(
                width: 440,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Theme.of(context).dividerColor.withValues(alpha: 0.3)),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            message.isImageMessage
                                ? Icons.image_rounded
                                : (message.isPdfMessage ? Icons.picture_as_pdf_rounded : Icons.insert_drive_file_rounded),
                            color: const Color(0xFF007AFF),
                            size: 28,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                AppText(
                                  message.fileName ?? 'مرفق',
                                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (message.fileSize != null && message.fileSize! > 0)
                                  AppText(
                                    formatFileSize(message.fileSize!),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    const AppText('اختر الطابعة:', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    const SizedBox(height: 8),
                    Container(
                      constraints: const BoxConstraints(maxHeight: 200),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Theme.of(context).dividerColor.withValues(alpha: 0.3)),
                      ),
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          RadioListTile<String?>(
                            value: null,
                            groupValue: selectedPrinter,
                            title: const AppText('طابعة النظام الافتراضية / نافذة الطباعة', style: TextStyle(fontSize: 13)),
                            subtitle: const AppText('فتح نافذة إعدادات الطابعة للطباعة', style: TextStyle(fontSize: 11)),
                            onChanged: (val) => setDialogState(() => selectedPrinter = val),
                          ),
                          ...catalog.printers.map(
                            (printer) => RadioListTile<String?>(
                              value: printer,
                              groupValue: selectedPrinter,
                              title: AppText(printer, style: const TextStyle(fontSize: 13)),
                              subtitle: printer == catalog.defaultPrinter
                                  ? const AppText('طابعة النظام الافتراضية', style: TextStyle(fontSize: 11, color: Color(0xFF007AFF)))
                                  : null,
                              onChanged: (val) => setDialogState(() => selectedPrinter = val),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogCtx).pop(false),
                  child: const AppText('إلغاء'),
                ),
                FilledButton.icon(
                  onPressed: () => Navigator.of(dialogCtx).pop(true),
                  icon: const Icon(Icons.print_rounded, size: 18),
                  label: const AppText('طباعة'),
                ),
              ],
            );
          },
        );
      },
    );

    if (shouldPrint != true || !mounted) {
      return;
    }

    if (selectedPrinter != null) {
      await ref
          .read(userPreferencesControllerProvider.notifier)
          .setPreferredPrinterName(selectedPrinter);
    }

    final downloadUrl = _downloadUrlFor(fileUrl);
    final token = await ref.read(authRepositoryProvider).getValidToken();
    final result = await printService.executePrintJob({
      'fileName': message.fileName ?? 'attachment',
      'mimeType': message.mimeType,
      'downloadUrl': downloadUrl,
      'requestAuthToken': token,
      'source': 'chat_attachment_desktop',
    }, preferredPrinterName: selectedPrinter);
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: AppText(result.message)));
  }

  Future<void> _showElectronAttachmentPrintDialog(ChatMessage message) async {
    if (!_printingAttachmentIds.add(message.id)) return;

    try {
      if (!message.isPdfMessage && !message.isImageMessage) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('اختار الطابعة من قائمة الطباعة في البرنامج اللي هيفتح الملف.'),
          ),
        );
        await _openAttachment(message);
        return;
      }

      final messenger = ScaffoldMessenger.of(context);
      messenger.showSnackBar(
        const SnackBar(content: AppText('جارٍ تجهيز المرفق للطباعة…')),
      );
      final bytes = await ref.read(chatRepositoryProvider).fetchAttachmentBytes(message);
      if (!mounted) return;

      final result = await web_bridge.printBytes(
        bytes: bytes,
        fileName: message.fileName ?? (message.isPdfMessage ? 'attachment.pdf' : 'attachment'),
        mimeType: message.isPdfMessage ? 'application/pdf' : message.mimeType,
        jobId: message.id,
        showPrintDialog: true,
      );
      if (!mounted) return;
      final feedback = switch (result['executionState']) {
        'preview_opened' => 'اضغط علامة الطباعة في معاينة الملف لاختيار الطابعة.',
        'submitted' => 'تم إرسال المرفق للطابعة.',
        _ => null,
      };
      if (feedback != null) {
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(SnackBar(content: AppText(feedback)));
      }
    } catch (error) {
      if (!mounted) return;
      final reason = switch (error) {
        StateError() => error.message,
        DioException() => messageFromChatDioError(error),
        _ => 'راجع اتصالك بالسيرفر وحاول مرة تانية.',
      };
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: AppText('تعذّر طباعة المرفق. $reason')));
    } finally {
      _printingAttachmentIds.remove(message.id);
    }
  }

  Future<void> _confirmMessageDeletion(
    ChatMessage message, {
    required bool canDeleteForEveryone,
  }) async {
    if (!mounted) return;
    final controller = ref.read(conversationMessagesControllerProvider(
      _conversationId,
    ).notifier);
    final scope = message.isFailed
        ? 'self'
        : await showDialog<String>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const AppText('حذف الرسالة'),
              content: AppText(canDeleteForEveryone
                  ? 'اختَر تحذف الرسالة من عندك فقط أو من عند الجميع.'
                  : 'هتتمسح الرسالة من عندك فقط، وهتفضل عند باقي المشاركين.'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const AppText('إلغاء'),
                ),
                if (canDeleteForEveryone)
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext, 'global'),
                    child: const AppText('حذف للجميع'),
                  ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, 'self'),
                  child: const AppText('حذف عندي فقط'),
                ),
              ],
            ),
          );
    if (!mounted || scope == null) return;
    try {
      await controller.deleteMessage(message.id, forEveryone: scope == 'global');
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: AppText('تعذّر حذف الرسالة. راجع الاتصال أو الصلاحيات وحاول تاني.'),
      ));
    }
  }

  String _downloadUrlFor(String fileUrl) {
    // Resolve to absolute URL first — server can return paths like
    // "api/chatmessages/.../file" without a leading slash, which would
    // produce malformed URLs like "http://ip:5000api/...".
    final resolved = resolveApiUrl(fileUrl.trim());
    final uri = Uri.tryParse(resolved);
    if (uri != null) {
      final segments = List<String>.from(uri.pathSegments);
      if (segments.isNotEmpty && segments.last == 'file') {
        segments[segments.length - 1] = 'download';
        return uri.replace(pathSegments: segments).toString();
      }
    }
    return resolved;
  }

  Future<void> _showImagePreview(ChatMessage message) async {
    if (!mounted || message.fileUrl == null || message.fileUrl!.isEmpty) {
      return;
    }

    if (message.attachmentDownloadAllowed) {
      unawaited(
        ref
            .read(chatRepositoryProvider)
            .saveAttachmentToLocalStorage(message)
            .catchError((_) => ''),
      );
    }

    final allMessages =
        ref
            .read(conversationMessagesControllerProvider(_conversationId))
            .valueOrNull
            ?.messages ??
        const <ChatMessage>[];
    final images = _albumFor(message, allMessages);
    final initialIndex = images
        .indexWhere((m) => m.id == message.id)
        .clamp(0, images.length - 1)
        .toInt();
    await showDialog<void>(
      context: context,
      builder: (context) => _FullscreenImageViewer(
        images: images,
        initialIndex: initialIndex,
        onDownload: (msg, ctx) => _startOverlayDownload(
          msg,
          overlayContext: ctx,
        ),
      ),
    );
  }

  List<ChatMessage> _collapseMediaAlbums(List<ChatMessage> messages) {
    final displayed = <ChatMessage>[];
    final groups = <String>{};
    for (final message in messages) {
      final groupId = message.isImageMessage
          ? (message.metadata?['mediaGroupId']?.toString())
          : null;
      if (groupId != null && groupId.isNotEmpty && !groups.add(groupId)) {
        continue;
      }
      displayed.add(message);
    }
    return displayed;
  }

  Map<String, List<ChatMessage>> _buildAlbumsByGroupId(
    List<ChatMessage> messages,
  ) {
    final map = <String, List<ChatMessage>>{};
    for (final item in messages) {
      if (!item.isImageMessage) continue;
      final groupId = item.metadata?['mediaGroupId']?.toString();
      if (groupId == null || groupId.isEmpty) continue;
      (map[groupId] ??= <ChatMessage>[]).add(item);
    }
    for (final album in map.values) {
      album.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    }
    return map;
  }

  List<ChatMessage> _albumFromMap(
    ChatMessage message,
    Map<String, List<ChatMessage>> albumsByGroupId,
  ) {
    final groupId = message.metadata?['mediaGroupId']?.toString();
    if (!message.isImageMessage || groupId == null || groupId.isEmpty) {
      return <ChatMessage>[message];
    }
    return albumsByGroupId[groupId] ?? <ChatMessage>[message];
  }

  List<ChatMessage> _albumFor(ChatMessage message, List<ChatMessage> messages) {
    final groupId = message.metadata?['mediaGroupId']?.toString();
    if (!message.isImageMessage || groupId == null || groupId.isEmpty) {
      return <ChatMessage>[message];
    }
    final album = messages
        .where(
          (item) =>
              item.isImageMessage &&
              item.metadata?['mediaGroupId']?.toString() == groupId,
        )
        .toList();
    album.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return album;
  }

  void _startOverlayDownload(
    ChatMessage message, {
    required BuildContext overlayContext,
  }) {
    Navigator.of(overlayContext).pop();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_saveAttachmentAs(message));
    });
  }

  String _formatDateDivider(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(date.year, date.month, date.day);
    final difference = today.difference(target).inDays;
    if (difference == 0) {
      return 'اليوم';
    } else if (difference == 1) {
      return 'أمس';
    } else {
      return DateFormat('yyyy/MM/dd').format(date);
    }
  }

  // ── Helpers ────────────────────────────────────────────────────────────────
  String? _replyPreviewFor(
    ChatMessage message,
    Map<String, ChatMessage> messageById,
  ) {
    final replyId = message.replyToMessageId;
    if (replyId == null || replyId.isEmpty) return null;
    final replied = messageById[replyId];
    if (replied == null) return message.replyPreviewText ?? 'الرسالة الأصلية';
    if (replied.content.isNotEmpty) return replied.content;
    return replied.fileName ?? 'مرفق';
  }

  String? _replyPreviewSenderFor(
    ChatMessage message,
    Map<String, ChatMessage> messageById,
  ) {
    final replyId = message.replyToMessageId;
    if (replyId == null || replyId.isEmpty) {
      return null;
    }
    final replied = messageById[replyId];
    if (replied != null) {
      final senderName = replied.sender?.displayName ?? 'عضو';
      return senderName.trim().isEmpty ? null : senderName;
    }
    return message.replyPreviewSender;
  }

  Future<void> _showConversationGallery(List<ChatMessage> messages) async {
    final sharedImages = messages
        .where(
          (message) =>
              !message.isDeleted &&
              message.hasAttachment &&
              message.messageType == 'image',
        )
        .toList()
        .reversed
        .toList();
    final sharedFiles = messages
        .where(
          (message) =>
              !message.isDeleted &&
              message.hasAttachment &&
              message.messageType != 'image',
        )
        .toList()
        .reversed
        .toList();

    if (!mounted) {
      return;
    }

    await showDialog<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        child: DefaultTabController(
          length: 2,
          child: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AppText(
                              'معرض المحادثة',
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(height: 4),
                            AppText(
                              'استعراض الصور والملفات المشتركة في شاشة مستقلة.',
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: AppStrings.current('إغلاق'),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Row(
                    children: [
                      _GalleryCountChip(
                        label: '${sharedImages.length} صور',
                        color: const Color(0xFF3390EC),
                      ),
                      const SizedBox(width: 8),
                      _GalleryCountChip(
                        label: '${sharedFiles.length} ملفات',
                        color: const Color(0xFF19A974),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20),
                  child: TabBar(
                    tabs: [
                      Tab(text: 'الصور'),
                      Tab(text: 'الملفات'),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: TabBarView(
                    children: [
                      sharedImages.isEmpty
                          ? const Center(child: AppText('لا توجد صور مشتركة بعد'))
                          : GridView.builder(
                              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                              gridDelegate:
                                  const SliverGridDelegateWithMaxCrossAxisExtent(
                                    maxCrossAxisExtent: 260,
                                    crossAxisSpacing: 14,
                                    mainAxisSpacing: 14,
                                    childAspectRatio: 1,
                                  ),
                              itemCount: sharedImages.length,
                              itemBuilder: (context, index) {
                                final message = sharedImages[index];
                                return InkWell(
                                  onTap: () => showDialog<void>(
                                    context: context,
                                    builder: (context) => Dialog.fullscreen(
                                      backgroundColor: Colors.black,
                                      child: Stack(
                                        children: [
                                          Center(
                                            child: InteractiveViewer(
                                              child:
                                                  AuthenticatedAttachmentImage(
                                                    message: message,
                                                    fit: BoxFit.contain,
                                                    isFullScreen: true,
                                                  ),
                                            ),
                                          ),
                                          PositionedDirectional(
                                            top: 18,
                                            start: 18,
                                            child: IconButton.filledTonal(
                                              onPressed: () =>
                                                  Navigator.of(context).pop(),
                                              icon: const Icon(
                                                Icons.close_rounded,
                                              ),
                                            ),
                                          ),
                                          PositionedDirectional(
                                            top: 18,
                                            end: 18,
                                            child:
                                                message
                                                    .attachmentDownloadAllowed
                                                ? IconButton.filledTonal(
                                                    onPressed: () =>
                                                        _startOverlayDownload(
                                                          message,
                                                          overlayContext:
                                                              context,
                                                        ),
                                                    icon: const Icon(
                                                      Icons.download_rounded,
                                                    ),
                                                  )
                                                : const SizedBox.shrink(),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  borderRadius: BorderRadius.circular(18),
                                  child: Ink(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(18),
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.surfaceContainerHighest,
                                    ),
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(18),
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          AuthenticatedAttachmentImage(
                                            message: message,
                                            fit: BoxFit.cover,
                                          ),
                                          PositionedDirectional(
                                            top: 10,
                                            end: 10,
                                            child:
                                                message
                                                    .attachmentDownloadAllowed
                                                ? IconButton.filledTonal(
                                                    onPressed: () =>
                                                        _startOverlayDownload(
                                                          message,
                                                          overlayContext:
                                                              context,
                                                        ),
                                                    icon: const Icon(
                                                      Icons.download_rounded,
                                                      size: 18,
                                                    ),
                                                    style: IconButton.styleFrom(
                                                      backgroundColor: Colors
                                                          .black
                                                          .withValues(
                                                            alpha: 0.42,
                                                          ),
                                                      foregroundColor:
                                                          Colors.white,
                                                      minimumSize: const Size(
                                                        36,
                                                        36,
                                                      ),
                                                      padding: EdgeInsets.zero,
                                                    ),
                                                  )
                                                : const SizedBox.shrink(),
                                          ),
                                          Positioned(
                                            left: 10,
                                            right: 10,
                                            bottom: 10,
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 10,
                                                    vertical: 6,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: Colors.black.withValues(
                                                  alpha: 0.44,
                                                ),
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                              ),
                                              child: AppText(
                                                DateFormat('dd/MM/yyyy').format(
                                                  message.createdAt.toLocal(),
                                                ),
                                                textAlign: TextAlign.center,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                      sharedFiles.isEmpty
                          ? const Center(
                              child: AppText('لا توجد ملفات مشتركة بعد'),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                              itemCount: sharedFiles.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 10),
                              itemBuilder: (context, index) {
                                final message = sharedFiles[index];
                                return ListTile(
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(18),
                                  ),
                                  tileColor: Theme.of(
                                    context,
                                  ).colorScheme.surfaceContainerLowest,
                                  leading: CircleAvatar(
                                    backgroundColor: const Color(
                                      0xFF19A974,
                                    ).withValues(alpha: 0.12),
                                    child: Icon(
                                      _attachmentIcon(message.messageType),
                                      color: const Color(0xFF19A974),
                                    ),
                                  ),
                                  title: AppText(message.fileName ?? 'مرفق'),
                                  subtitle: AppText(
                                    DateFormat(
                                      'dd/MM/yyyy • HH:mm',
                                    ).format(message.createdAt.toLocal()),
                                  ),
                                  trailing: IconButton(
                                    onPressed: message.attachmentDownloadAllowed
                                        ? () => _startOverlayDownload(
                                            message,
                                            overlayContext: context,
                                          )
                                        : null,
                                    icon: Icon(
                                      message.attachmentDownloadAllowed
                                          ? Icons.download_rounded
                                          : Icons.lock_rounded,
                                    ),
                                    tooltip: message.attachmentDownloadAllowed
                                        ? AppStrings.current('تنزيل')
                                        : AppStrings.current('عرض فقط'),
                                  ),
                                  onTap: () => _openAttachment(message),
                                );
                              },
                            ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _statusText(ChatConversation conversation, {required bool livePresence}) {
    if (_isBlockedFromSending(conversation)) return 'تم تقييدك: قراءة فقط';
    if (!conversation.isActive) return 'الغرفة معطّلة من قِبل المسؤول';
    if (livePresence && _typingUsers.isNotEmpty) {
      if (_typingUsers.length == 1) return '${_typingUsers.first} يكتب...';
      return '${_typingUsers.length} أعضاء يكتبون...';
    }
    if (conversation.type == 'broadcast') {
      return !_canPublishInBroadcast(conversation)
          ? 'قناة بث • استقبال فقط (${conversation.members.length} مستلم)'
          : 'قناة بث • نشر وإشراف (${conversation.members.length} مستلم)';
    }
    if (conversation.type != 'direct') {
      return '${conversation.members.length} عضو';
    }
    final peer = conversation.members
        .where((m) => m.id != widget.currentUser?.id)
        .cast<ChatDirectoryUser?>()
        .firstWhere((_) => true, orElse: () => null);
    if (peer == null) return 'محادثة خاصة';
    return formatPresenceLabel(peer, live: livePresence);
  }

  Color _statusColor(ChatConversation conversation, {required bool livePresence}) {
    if (_isBlockedFromSending(conversation)) return const Color(0xFFF59E0B);
    if (!conversation.isActive) return const Color(0xFFF59E0B);
    if (livePresence && _typingUsers.isNotEmpty) return const Color(0xFF3390EC);
    if (conversation.type != 'direct') {
      return Theme.of(context).colorScheme.onSurfaceVariant;
    }
    final peer = conversation.members
        .where((m) => m.id != widget.currentUser?.id)
        .cast<ChatDirectoryUser?>()
        .firstWhere((_) => true, orElse: () => null);
    if (peer == null) return Theme.of(context).colorScheme.onSurfaceVariant;
    return presenceColor(peer.presenceStatus, live: livePresence);
  }

  List<ChatMessage> _applySearch(List<ChatMessage> source) {
    final query = _searchController.text.trim().toLowerCase();
    if (query.isEmpty) return source;
    return source.where((m) {
      final sender = (m.sender?.displayName ?? '').toLowerCase();
      final content = m.content.toLowerCase();
      final file = (m.fileName ?? '').toLowerCase();
      return sender.contains(query) ||
          content.contains(query) ||
          file.contains(query);
    }).toList();
  }

  bool _isBlockedFromSending(ChatConversation conversation) {
    final currentUserId = widget.currentUser?.id;
    if (currentUserId == null || currentUserId.isEmpty) {
      return false;
    }
    return conversation.blockedMemberIds.any((entry) => entry == currentUserId);
  }

  bool _isReadOnlyConversation(ChatConversation conversation) {
    if (!conversation.isMember || !conversation.canSend) {
      return true;
    }
    if (conversation.isUserBlocked || _isBlockedFromSending(conversation)) {
      return true;
    }
    return !conversation.isActive ||
        !_canPublishInBroadcast(conversation);
  }

  String _readOnlyBannerText(ChatConversation conversation) {
    if (conversation.isUserBlocked || _isBlockedFromSending(conversation)) {
      return '🚫 تم حظرك من هذه المجموعة/القناة - لا يمكنك إرسال أو استلام رسائل.';
    }
    if (conversation.membershipStatus == 'removed') {
      return 'لم تعد عضواً في هذه المجموعة - يمكنك فقط استعراض الرسائل السابقة.';
    }
    if (conversation.membershipStatus == 'left') {
      return 'لقد غادرت هذه المجموعة - يمكنك فقط استعراض الرسائل السابقة.';
    }
    if (!conversation.isMember) {
      return 'لست عضواً في هذه المحادثة - يمكنك فقط استعراض الرسائل السابقة.';
    }
    if (conversation.type == 'broadcast' &&
        !_canPublishInBroadcast(conversation)) {
      return 'هذه قناة بث. فقط المشرفون والناشرون المصرح لهم يمكنهم الإرسال فيها.';
    }
    return 'هذه الغرفة معطّلة من قِبل المسؤول. يمكنك القراءة فقط.';
  }

  bool _canPublishInBroadcast(ChatConversation conversation) {
    if (conversation.type != 'broadcast') {
      return true;
    }
    if (widget.currentUser?.role == 'admin') {
      return true;
    }
    final currentUserId = widget.currentUser?.id;
    if (currentUserId == null || currentUserId.isEmpty) {
      return false;
    }
    if (conversation.createdBy == currentUserId) {
      return true;
    }
    if (conversation.admins.any((entry) => entry.id == currentUserId)) {
      return true;
    }
    return conversation.broadcastPublisherIds.contains(currentUserId);
  }

  // ── Build ──────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    ref.listen(pendingChatDropFilesProvider, (prev, next) {
      if (next != null &&
          next['files'] != null &&
          next['conversationId'] == _conversationId) {
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted) return;
          final files = next['files'] as List<dynamic>;
          ref.read(pendingChatDropFilesProvider.notifier).state = null;

          final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
          final liveConversation =
              overview?.conversations
                  .where((c) => c.id == _conversationId)
                  .firstOrNull ??
              widget.conversation;

          if (_isReadOnlyConversation(liveConversation)) return;

          for (final file in files) {
            if (kIsWeb) {
              final bytes = await file.readAsBytes();
              await _sendPickedWebFiles(
                conversation: liveConversation,
                files: [
                  PlatformFile(
                    name: file.name,
                    size: bytes.length,
                    bytes: bytes,
                  ),
                ],
                isImageBatch: false,
              );
            } else {
              await _sendFile(file.path);
            }
          }
        });
      }
    });

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final softwareRendering = kIsWeb && web_bridge.usesSoftwareRendering();
    final enterSendsMessage =
        ref
            .watch(userPreferencesControllerProvider)
            .valueOrNull
            ?.enterSendsMessage ??
        true;

    final overview = ref.watch(chatOverviewControllerProvider).valueOrNull;
    final liveConversation =
        overview?.conversations
            .where((c) => c.id == _conversationId)
            .firstOrNull ??
        widget.conversation;

    final transferState = ref.watch(chatTransferManagerProvider);
    final messagesValue = ref.watch(
      conversationMessagesControllerProvider(_conversationId),
    );
    final messagesState = messagesValue.valueOrNull;
    final messages = messagesState?.messages ?? const <ChatMessage>[];
    final isReadOnly = _isReadOnlyConversation(liveConversation);
    final canManagePinnedMessage =
        liveConversation.type == 'group' &&
        liveConversation.createdBy == widget.currentUser?.id;
    final filteredMessages = _applySearch(messages);
    final hasSearchQuery = _searchController.text.trim().isNotEmpty;
    if (filteredMessages.isNotEmpty &&
        _activeSearchMatchIndex >= filteredMessages.length) {
      _activeSearchMatchIndex = 0;
    }
    final activeSearchMessageId =
        _focusedMessageId ??
        (hasSearchQuery && filteredMessages.isNotEmpty
            ? filteredMessages[_activeSearchMatchIndex].id
            : null);
    final messageById = <String, ChatMessage>{
      for (final m in messages) m.id: m,
    };
    final albumsByGroupId = _buildAlbumsByGroupId(filteredMessages);
    final runningDownloadsByMessageId = {
      for (final t in transferState.tasks)
        if (t.isDownload && t.isRunning && t.messageId != null) t.messageId!: t,
    };

    final livePresence = ref.watch(chatPresenceAvailableProvider);
    final isNearLatest = _isNearBottom();
    if (messages.length != _lastMessageCount) {
      final isInitial = _lastMessageCount == 0;
      final isNear = _isNearBottom();
      final shouldScroll = !isInitial && isNear;
      final currentLatestMessageId =
          messages.isNotEmpty ? messages.first.id : null;

      if (!isInitial &&
          !isNear &&
          currentLatestMessageId != null &&
          currentLatestMessageId != _lastLatestMessageId) {
        var newMessagesAtBottom = 0;
        if (_lastLatestMessageId != null) {
          for (final msg in messages) {
            if (msg.id == _lastLatestMessageId) break;
            newMessagesAtBottom++;
          }
        } else {
          newMessagesAtBottom = 1;
        }
        if (newMessagesAtBottom > 0) {
          _unreadBelowCount += newMessagesAtBottom;
        }
      }
      _lastLatestMessageId = currentLatestMessageId;
      _lastMessageCount = messages.length;

      if (isNear) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (shouldScroll) {
            _scrollToBottom();
          }
        });
      }
    }

    if (ref.watch(chatReadReceiptAllowedProvider(_conversationId)) && isNearLatest) {
      _markConversationSeenForLatestMessage(messages);
    }

    ref.watch(desktopMessageRemindersProvider);
    final chatPreferences =
        widget.currentUser?.chatPreferences ?? ChatPreferences.defaults;
    final appearance = ChatAppearanceCatalog.resolveAppearance(
      preferences: chatPreferences,
      isDark: isDark,
      colorScheme: Theme.of(context).colorScheme,
    );

    return DropTarget(
      onDragEntered: (_) => setState(() => _draggingFiles = true),
      onDragExited: (_) => setState(() => _draggingFiles = false),
      onDragDone: (details) async {
        setState(() => _draggingFiles = false);
        if (isReadOnly) return;
        for (final file in details.files) {
          if (kIsWeb) {
            final bytes = await file.readAsBytes();
            await _sendPickedWebFiles(
              conversation: widget.conversation,
              files: [
                PlatformFile(name: file.name, size: bytes.length, bytes: bytes),
              ],
              isImageBatch: false,
            );
          } else {
            await _sendFile(file.path);
          }
        }
      },
      child: Stack(
        children: [
          Positioned.fill(
            child: ChatBackdrop(preferences: chatPreferences, isDark: isDark),
          ),

          Column(
            children: [
              // ── Header ───────────────────────────────────────────────────
              _ChatHeader(
                conversation: liveConversation,
                currentUserId: widget.currentUser?.id ?? '',
                statusText: _selectionMode
                    ? '${_selectedMessageIds.length} محددة'
                    : _statusText(liveConversation, livePresence: livePresence),
                statusColor: _statusColor(liveConversation, livePresence: livePresence),
                onToggleInfoPanel: widget.onToggleRightPanel,
                onCloseConversation: widget.onCloseConversation,
                onToggleConversationList: widget.onToggleConversationList,
                conversationListVisible: widget.conversationListVisible,
                rightPanelVisible: widget.rightPanelVisible,
                onOpenSearch: _openSearch,
                onShowScheduled: _showScheduledMessages,
                onOpenGallery: () => _showConversationGallery(messages),
                onOpenRemoteSearch: _showRemoteSearchDialog,
                onOpenRemoteDesktop: _openRemoteDesktopForPeer,
                onProbePeerConnection: _probeRemotePeerConnectivity,
                hasRemotePeerDevice: normalizeIpAddress(
                  _remotePeerDevice?.localIp,
                ).isNotEmpty,
                remotePeerDevice: _remotePeerDevice,
                isResolvingRemotePeer: _isResolvingRemotePeer,
                selectionMode: _selectionMode,
                onClearSelection: _clearSelection,
                onDownloadSelected: _selectedFiles(messages).isNotEmpty
                    ? () => _downloadSelected(_selectedFiles(messages)) : null,
                onForwardSelected: () => _forwardSelectedMessages(messages),
                isDark: isDark,
                appearance: appearance,
              ),

              const ChatConnectionBanner(),
              const DesktopDueReminderBanner(),

              GlobalDesktopMiniAudioPlayerBar(
                onTapSession: (session) {
                  if (session.message.conversationId == _conversationId) {
                    _scrollToMessageById(session.message.id);
                  } else if (session.message.conversationId.isNotEmpty) {
                    desktopJumpToMessageNotifier.value = (
                      conversationId: session.message.conversationId,
                      messageId: session.message.id,
                    );
                  }
                },
              ),

              if (liveConversation.pinnedMessage?.content.trim().isNotEmpty ==
                  true)
                GestureDetector(
                  onTap: () {
                    if (liveConversation.pinnedMessage!.messageId != null) {
                      _scrollToMessageById(
                        liveConversation.pinnedMessage!.messageId!,
                      );
                    }
                  },
                  child: Container(
                    width: double.infinity,
                    margin: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: isDark
                          ? const Color(0xFF1A2735)
                          : const Color(0xFFF4F8FC),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: const Color(0xFF3390EC).withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 2),
                          child: Icon(
                            Icons.push_pin_rounded,
                            size: 16,
                            color: Color(0xFF3390EC),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const AppText(
                                'رسالة مثبتة',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF3390EC),
                                ),
                              ),
                              const SizedBox(height: 2),
                              AppText(liveConversation.pinnedMessage!.content),
                            ],
                          ),
                        ),
                        if (canManagePinnedMessage)
                          IconButton(
                            tooltip: AppStrings.current('تعديل'),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            onPressed: widget.onToggleRightPanel,
                            icon: const Icon(Icons.edit_note_rounded, size: 20),
                          ),
                      ],
                    ),
                  ),
                ),

              AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: _selectionMode
                    ? Container(
                        key: const ValueKey('selection_bar'),
                        width: double.infinity,
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                        color: isDark
                            ? Color.lerp(
                                appearance.incomingBubbleColor,
                                const Color(0xFF18222D),
                                0.26,
                              )
                            : Color.lerp(
                                appearance.incomingBubbleColor,
                                const Color(0xFFF7FAFD),
                                0.72,
                              ),
                        child: Row(
                          children: [
                            AppText(
                              'اختر محادثة الهدف لإعادة التوجيه أو ألغِ التحديد.',
                              style: TextStyle(
                                color: isDark
                                    ? Colors.white70
                                    : const Color(0xFF5C6F82),
                              ),
                            ),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
              ),

              // ── Search bar (animated) ────────────────────────────────────
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: _showSearch
                    ? _SearchBar(
                        key: const ValueKey('search_bar'),
                        controller: _searchController,
                        focusNode: _searchFocusNode,
                        totalMatches: filteredMessages.length,
                        activeMatchIndex: filteredMessages.isEmpty
                            ? 0
                            : _activeSearchMatchIndex + 1,
                        isDark: isDark,
                        appearance: appearance,
                        onPrevious: filteredMessages.isEmpty
                            ? null
                            : () => _navigateSearchResult(filteredMessages, -1),
                        onNext: filteredMessages.isEmpty
                            ? null
                            : () => _navigateSearchResult(filteredMessages, 1),
                        onClose: () => setState(() {
                          _showSearch = false;
                          _searchController.clear();
                          _activeSearchMatchIndex = 0;
                          _focusedMessageId = null;
                        }),
                        onOpenGlobalSearch: _showRemoteSearchDialog,
                      )
                    : const SizedBox.shrink(),
              ),

              // ── Messages ─────────────────────────────────────────────────
              Expanded(
                child: messagesValue.when(
                  skipLoadingOnReload: true,
                  skipLoadingOnRefresh: true,
                  loading: () => const _DesktopChatMessagesLoadingSkeleton(),
                  error: (error, _) => Center(child: AppText(error.toString())),
                  data: (state) {
                    if (filteredMessages.isEmpty &&
                        _searchController.text.isNotEmpty) {
                      return Center(
                        child: AppText(
                          'لا توجد رسائل مطابقة',
                          style: TextStyle(
                            color: isDark
                                ? Colors.white38
                                : const Color(0xFF708499),
                          ),
                        ),
                      );
                    }
                    if (state.messages.isEmpty) {
                      return Center(
                        child: _TelegramEmptyMessages(isDark: isDark),
                      );
                    }
                    final renderedMessages = _collapseMediaAlbums(
                      filteredMessages,
                    );
                    final reduceScrollMotion = MediaQuery.disableAnimationsOf(context);
                    final scrollButtonMotion = reduceScrollMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 180);

                    return Stack(
                      children: [
                        Scrollbar(
                          controller: _scrollController,
                          child: SelectionArea(
                            child: ListView.builder(
                              key: PageStorageKey((
                                widget.currentUser?.id,
                                _conversationId,
                                'messages',
                              )),
                              controller: _scrollController,
                              reverse: true,
                              cacheExtent: softwareRendering ? 180.0 : 500.0,
                              padding: const EdgeInsets.fromLTRB(
                                20,
                                14,
                                20,
                                14,
                              ),
                              itemCount:
                                  renderedMessages.length +
                                  (state.hasMore || state.isLoadingMore
                                      ? 1
                                      : 0),
                              itemBuilder: (context, index) {
                                if (index >= renderedMessages.length) {
                                  return Padding(
                                    padding: const EdgeInsets.only(top: 10, bottom: 10),
                                    child: Center(
                                      child: state.isLoadingMore
                                          ? const SizedBox(
                                              width: 20,
                                              height: 20,
                                              child: ButtonLoadingIndicator(),
                                            )
                                          : _TgOutlinedButton(
                                              label: 'تحميل الرسائل القديمة',
                                              isDark: isDark,
                                              onPressed: () => ref
                                                  .read(
                                                    conversationMessagesControllerProvider(
                                                      _conversationId,
                                                    ).notifier,
                                                  )
                                                  .loadMore(),
                                            ),
                                    ),
                                  );
                                }

                                final message = renderedMessages[index];
                                final older = index < renderedMessages.length - 1
                                    ? renderedMessages[index + 1]
                                    : null;
                                final senderId =
                                    message.sender?.id ?? message.senderId;
                                final olderSenderId =
                                    older?.sender?.id ?? older?.senderId;
                                final isMine = widget.currentUser?.id != null &&
                                    (senderId == widget.currentUser!.id ||
                                        message.sender?.id == widget.currentUser!.id);
                                final shouldBreakGroup =
                                    older == null ||
                                    olderSenderId != senderId ||
                                    message.createdAt
                                            .difference(older.createdAt)
                                            .inMinutes >
                                        6;

                                final newer = index > 0
                                    ? renderedMessages[index - 1]
                                    : null;
                                final newerSenderId =
                                    newer?.sender?.id ?? newer?.senderId;
                                final isLastInGroup =
                                    newer == null ||
                                    newerSenderId != senderId ||
                                    newer.createdAt
                                            .difference(message.createdAt)
                                            .inMinutes >
                                        6;

                                final senderName =
                                    message.sender?.displayName.isNotEmpty ==
                                        true
                                    ? message.sender!.displayName
                                    : (isMine ? 'أنت' : 'عضو');
                                final canEdit =
                                    senderId == widget.currentUser?.id &&
                                    !isReadOnly &&
                                    !message.hasAttachment &&
                                    !message.isDeleted;
                                final canDeleteForEveryone = isMine ||
                                    (liveConversation.type != 'direct' &&
                                        widget.currentUser?.can('canDeleteMessages') == true &&
                                        (widget.currentUser?.role == 'admin' ||
                                            liveConversation.createdBy == widget.currentUser?.id ||
                                            liveConversation.admins.any(
                                              (user) => user.id == widget.currentUser?.id,
                                            )));
                                final isPrivilegedPollExporter =
                                    widget.currentUser?.role == 'admin' ||
                                    widget.currentUser?.role == 'superadmin' ||
                                    widget.currentUser?.role == 'manager';
                                final canExportPoll =
                                    isMine || isPrivilegedPollExporter;
                                final isPrivilegedPollAdmin =
                                    widget.currentUser?.role == 'admin' ||
                                    widget.currentUser?.role == 'superadmin';
                                final canTogglePoll =
                                    isMine || isPrivilegedPollAdmin;

                                final messageLocalDate =
                                    message.createdAt.toLocal();
                                final olderLocalDate =
                                    older?.createdAt.toLocal();
                                final showDate = olderLocalDate == null ||
                                    olderLocalDate.day !=
                                        messageLocalDate.day ||
                                    olderLocalDate.month !=
                                        messageLocalDate.month ||
                                    olderLocalDate.year !=
                                        messageLocalDate.year;

                                final activeDownload =
                                    runningDownloadsByMessageId[message.id];

                                final stableItemKey =
                                    message.metadata?['clientMessageId']
                                        ?.toString() ??
                                    message.id;
                                final itemGlobalKey = _messageKeys.putIfAbsent(
                                  stableItemKey,
                                  GlobalKey.new,
                                );
                                _messageKeys[message.id] = itemGlobalKey;

                                return Padding(
                                  key: itemGlobalKey,
                                  padding: EdgeInsets.only(
                                    bottom: isLastInGroup ? 10 : 2,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      if (showDate)
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 8,
                                          ),
                                          child: Center(
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 12,
                                                vertical: 4,
                                              ),
                                              decoration: BoxDecoration(
                                                color: isDark
                                                    ? const Color(0xFF1E293B)
                                                    : Colors.grey.shade200,
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                                border: Border.all(
                                                  color: isDark
                                                      ? const Color(0xFF334155)
                                                      : Colors.grey.shade300,
                                                ),
                                              ),
                                              child: AppText(
                                                _formatDateDivider(
                                                  messageLocalDate,
                                                ),
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: isDark
                                                      ? Colors.white70
                                                      : Colors.black87,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      SwipeTo(
                                    onRightSwipe: (details) {
                                      if (_selectionMode) return;
                                      if (isReadOnly) return;
                                      setState(() {
                                        _replyingTo = message;
                                        _editingMessage = null;
                                      });
                                    },
                                    onLeftSwipe: (details) {
                                      if (_selectionMode) return;
                                      if (isReadOnly) return;
                                      setState(() {
                                        _replyingTo = message;
                                        _editingMessage = null;
                                      });
                                    },
                                    child: MessageBubble(
                                      message: message,
                                      albumMessages: _albumFromMap(
                                        message,
                                        albumsByGroupId,
                                      ),
                                      onOpenAlbum: _showImagePreview,
                                      isMine: isMine,
                                      showAvatar: !isMine && isLastInGroup,
                                      showSenderName:
                                          liveConversation.type != 'direct' &&
                                          !isMine &&
                                          shouldBreakGroup,
                                      senderName: senderName,
                                      currentUserId:
                                          widget.currentUser?.id ?? '',
                                      avatarUrl: message.sender?.avatarUrl,
                                      token: widget.token,
                                      replyPreview: _replyPreviewFor(
                                        message,
                                        messageById,
                                      ),
                                      replyPreviewSender:
                                          _replyPreviewSenderFor(
                                            message,
                                            messageById,
                                          ),
                                      forwardedFrom: message.forwardedFromName,
                                      highlightQuery:
                                          _searchController.text.trim().isEmpty
                                          ? null
                                          : _searchController.text.trim(),
                                      selected: _selectedMessageIds.contains(
                                        message.id,
                                      ),
                                      selectionMode: _selectionMode,
                                      isActiveSearchMatch:
                                          activeSearchMessageId == message.id,
                                      chatPreferences: chatPreferences,
                                      onShowDetails: isMine ? () => _showMessageDetails(message) : null,
                                      onTap: _selectionMode
                                          ? () => _toggleMessageSelection(
                                              message.id,
                                            )
                                          : null,
                                       onLongPress: () =>
                                           _toggleMessageSelection(message.id),
                                       onForward: () =>
                                           _forwardSingleMessage(message),
                                      onNudge: isMine && liveConversation.type == 'direct' && !message.isScheduled && !message.isDeleted && !message.id.startsWith('temp_') && !message.seenBy.any((r) => r.userId != message.senderId) ? () => _nudgeMessage(message) : null,
                                       onRemindMessage: !message.isDeleted
                                           ? () =>
                                                 showDesktopMessageReminderDialog(
                                                   context,
                                                   conversationId:
                                                       _conversationId,
                                                   conversationTitle:
                                                       liveConversation
                                                           .displayTitle(
                                                             widget.currentUser
                                                                     ?.id ??
                                                                 '',
                                                           ),
                                                   message: message,
                                                 )
                                           : null,
                                       onConvertToTicket: !message.isDeleted
                                           ? () =>
                                                 showDesktopMessageToTicketDialog(
                                                   context,
                                                   conversationTitle:
                                                       liveConversation
                                                           .displayTitle(
                                                             widget.currentUser
                                                                     ?.id ??
                                                                 '',
                                                           ),
                                                   message: message,
                                                 )
                                           : null,
                                       onReply: () {
                                        if (_selectionMode) return;
                                        if (isReadOnly) return;
                                        setState(() {
                                          _replyingTo = message;
                                          _editingMessage = null;
                                        });
                                      },
                                      onCopy: () {
                                        if (!mounted) return;
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          const SnackBar(
                                            content: AppText('تم نسخ الرسالة'),
                                          ),
                                        );
                                      },
                                      onEdit: canEdit
                                          ? () => setState(() {
                                              _editingMessage = message;
                                              _replyingTo = null;
                                              _messageController.text =
                                                  message.content;
                                            })
                                          : null,
                                      onDelete: !message.isDeleted
                                          ? () => _confirmMessageDeletion(
                                                message,
                                                canDeleteForEveryone: canDeleteForEveryone,
                                              )
                                          : null,
                                      onOpenAttachment: () =>
                                          _openAttachment(message),
                                      onToggleFavorite: () => ref
                                          .read(
                                            conversationMessagesControllerProvider(
                                              _conversationId,
                                            ).notifier,
                                          )
                                          .toggleFavoriteMessage(
                                            messageId: message.id,
                                          ),
                                      onPin: canManagePinnedMessage
                                          ? () => ref
                                                .read(
                                                  chatOverviewControllerProvider
                                                      .notifier,
                                                )
                                                .setGroupPinnedMessage(
                                                  conversationId:
                                                      _conversationId,
                                                  content:
                                                      message.content.isNotEmpty
                                                      ? message.content
                                                      : (message.fileName ??
                                                            'Ù…Ø±Ù Ù‚'),
                                                  messageId: message.id,
                                                )
                                          : null,
                                      onVotePoll: (options) =>
                                          _votePoll(message.id, options),
                                      onExportPoll: () =>
                                          _exportPoll(message.id),
                                      canExportPoll: canExportPoll,
                                      canTogglePoll: canTogglePoll,
                                      onTogglePoll: () => _togglePoll(
                                        message.id,
                                        message.isPollClosed,
                                      ),
                                      onSaveAttachment:
                                          message.hasAttachment &&
                                              message.attachmentDownloadAllowed
                                          ? () => _downloadAttachment(
                                              message,
                                              forceSaveAs: true,
                                            )
                                          : null,
                                      onSaveSticker:
                                          (message.isStickerMessage ||
                                                  message.isImageMessage) &&
                                              message.attachmentDownloadAllowed
                                          ? () => _saveReceivedSticker(message)
                                          : null,
                                      onPrintAttachment:
                                          message.isPrintableAttachment
                                          ? () => _printAttachment(message)
                                          : null,
                                      onReact: (emoji) {
                                        if (isReadOnly) {
                                          return Future.value();
                                        }
                                        return ref
                                            .read(
                                              conversationMessagesControllerProvider(
                                                _conversationId,
                                              ).notifier,
                                            )
                                            .toggleReaction(
                                              messageId: message.id,
                                              emoji: emoji,
                                            );
                                      },
                                      onRetry: message.isFailed
                                          ? () => _retryMessage(message)
                                          : null,
                                      isDownloadingAttachment: activeDownload != null,
                                       downloadAttachmentProgress: activeDownload?.progress ?? 0.0,
                                       onCancelDownloadAttachment: activeDownload != null
                                           ? () => ref
                                               .read(chatTransferManagerProvider.notifier)
                                               .cancelTask(activeDownload.id)
                                           : null,
                                       onCancelUploadAttachment: (message.id.startsWith('temp_') ||
                                               message.metadata?['status'] == 'uploading' ||
                                               message.metadata?['status'] == 'pending')
                                           ? () {
                                               final clientMsgId = message.metadata?['clientMessageId']?.toString() ??
                                                   (message.id.startsWith('temp_')
                                                       ? message.id.substring(5)
                                                       : message.id);
                                               final transferManager = ref.read(chatTransferManagerProvider.notifier);
                                               final activeUpload = ref
                                                   .read(chatTransferManagerProvider)
                                                   .tasks
                                                   .where(
                                                     (t) =>
                                                         t.isUpload &&
                                                         t.isRunning &&
                                                         t.conversationId == _conversationId,
                                                   )
                                                   .firstOrNull;
                                               if (activeUpload != null) {
                                                 transferManager.cancelTask(activeUpload.id);
                                               }
                                               ref
                                                   .read(
                                                     conversationMessagesControllerProvider(
                                                       _conversationId,
                                                     ).notifier,
                                                   )
                                                   .cancelPendingUpload(clientMsgId);

                                               if (mounted) {
                                                 ScaffoldMessenger.of(context).showSnackBar(
                                                   const SnackBar(
                                                     content: AppText('تم إلغاء رفع الملف.'),
                                                     duration: Duration(seconds: 2),
                                                   ),
                                                 );
                                               }
                                             }
                                           : null,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                            ),
                          ),
                        ),
                        Positioned(
                          right: 18,
                          bottom: 18,
                          child: ValueListenableBuilder<bool>(
                            valueListenable: _showScrollToBottomButton,
                            builder: (context, showButton, _) => AnimatedSlide(
                              duration: scrollButtonMotion,
                              offset: showButton
                                  ? Offset.zero
                                  : const Offset(0, 1.5),
                              child: AnimatedOpacity(
                                duration: scrollButtonMotion,
                                opacity: showButton ? 1 : 0,
                                child: IgnorePointer(
                                  ignoring: !showButton,
                                  child: Badge(
                                    isLabelVisible: _unreadBelowCount > 0,
                                    label: AppText('$_unreadBelowCount'),
                                    child: Material(
                                      color: Colors.transparent,
                                      child: InkWell(
                                        onTap: () => _scrollToBottom(),
                                        borderRadius: BorderRadius.circular(999),
                                        child: Ink(
                                          width: 46,
                                          height: 46,
                                          decoration: BoxDecoration(
                                            color: isDark
                                                ? const Color(0xFF202B36)
                                                : Colors.white,
                                            shape: BoxShape.circle,
                                            boxShadow: reduceScrollMotion
                                                ? null
                                                : [
                                                    BoxShadow(
                                                      color: Colors.black.withValues(
                                                        alpha: isDark ? 0.28 : 0.14,
                                                      ),
                                                      blurRadius: 18,
                                                      offset: const Offset(0, 8),
                                                    ),
                                                  ],
                                            border: Border.all(
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.outlineVariant,
                                            ),
                                          ),
                                          child: Icon(
                                            Icons.keyboard_arrow_down_rounded,
                                            color: isDark
                                                ? Colors.white
                                                : const Color(0xFF1F2937),
                                            size: 28,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),

              // ── Typing indicator ─────────────────────────────────────────
              SizedBox(
                height: 22,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 160),
                  child: _typingUsers.isEmpty
                      ? const SizedBox.shrink(key: ValueKey('no_typing'))
                      : Padding(
                          key: const ValueKey('typing'),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: AppText(
                              _typingUsers.length == 1
                                  ? '${_typingUsers.first} يكتب...'
                                  : '${_typingUsers.length} أعضاء يكتبون...',
                              style: const TextStyle(
                                fontSize: 12,
                                color: Color(0xFF3390EC),
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                ),
              ),

              // ── Read-only banner ─────────────────────────────────────────
              if (isReadOnly)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF3A2800)
                        : const Color(0xFFFFF7ED),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: const Color(0xFFF59E0B).withValues(alpha: 0.6),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.lock_outline_rounded,
                        size: 16,
                        color: Color(0xFFF59E0B),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: AppText(
                          _readOnlyBannerText(liveConversation),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? const Color(0xFFFCD34D)
                                : const Color(0xFF9A3412),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // ── Reply / edit banner ──────────────────────────────────────
              if (_replyingTo != null || _editingMessage != null)
                _ComposerBanner(
                  isEditing: _editingMessage != null,
                  text: _editingMessage != null
                      ? _editingMessage!.content
                      : (_replyingTo!.content.isNotEmpty
                            ? _replyingTo!.content
                            : (_replyingTo!.fileName ?? 'مرفق')),
                  isDark: isDark,
                  onClose: () => setState(() {
                    _replyingTo = null;
                    _editingMessage = null;
                  }),
                ),


              if (_slashReplyQuery != null && !isReadOnly)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: DesktopQuickRepliesSlashPopup(
                    query: _slashReplyQuery!,
                    onSelectReply: (reply) {
                      setState(() {
                        _messageController.text = reply.content;
                        _messageController.selection = TextSelection.collapsed(
                          offset: reply.content.length,
                        );
                        _slashReplyQuery = null;
                      });
                    },
                    onManageTap: () => showDesktopQuickRepliesDialog(
                      context,
                      onInsertReply: (reply) {
                        if (!mounted) return;
                        setState(() {
                          _messageController.text = reply.content;
                          _messageController.selection =
                              TextSelection.collapsed(
                                offset: reply.content.length,
                              );
                          _slashReplyQuery = null;
                        });
                      },
                    ),
                    onClose: () => setState(() => _slashReplyQuery = null),
                  ),
                ),

              if (_mentionQuery != null && _mentionResults.isNotEmpty)
                Container(
                  constraints: const BoxConstraints(maxHeight: 200),
                  margin: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.1),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: ListView.builder(
                    padding: EdgeInsets.zero,
                    shrinkWrap: true,
                    itemCount: _mentionResults.length,
                    itemBuilder: (context, index) {
                      final user = _mentionResults[index];
                      return ListTile(
                        dense: true,
                        leading: SafeNetworkAvatar(
                          imageUrl: user.avatarUrl,
                          fallbackText: user.displayName.isNotEmpty
                              ? user.displayName[0].toUpperCase()
                              : '?',
                          radius: 14,
                          backgroundColor: Theme.of(
                            context,
                          ).colorScheme.primaryContainer,
                        ),
                        title: AppText(
                          user.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                        subtitle: AppText(
                          '@${user.username}',
                          maxLines: 1,
                          style: const TextStyle(fontSize: 11),
                        ),
                        onTap: () => _insertMention(user),
                      );
                    },
                  ),
                ),

              // ── Input ────────────────────────────────────────────────────
              RepaintBoundary(
                child: ChatInput(
                  controller: _messageController,
                  focusNode: _messageFocusNode,
                  isEditing: _editingMessage != null,
                  isUploading: false,
                  enterSendsMessage: enterSendsMessage,
                  onChanged: (_) {
                    if (!isReadOnly) _scheduleStopTyping();
                  },
                  onSend: _sendText,
                  onSendOptions: _showSendOptions,
                  onAttachFile: () => _sendFile(),
                  onPickImage: _sendImage,
                  onSendScreenshot: _sendScreenshotFromOpenWindow,
                  onOpenReactionPicker: _showComposerReactionPicker,
                  onSendPoll: _createPoll,
                  onSendChecklist: _createChecklist,
                  onSendGif: _openGifPicker,
                  onPasteFromClipboard: _handlePasteFromClipboard,
                  onOpenQuickReplies: () {
                    setState(() {
                      if (_slashReplyQuery != null) {
                        _slashReplyQuery = null;
                      } else {
                        _slashReplyQuery = '';
                      }
                    });
                  },
                  enabled: !isReadOnly,
                ),
              ),
            ],
          ),

          // ── Drag overlay ─────────────────────────────────────────────────
          if (_draggingFiles && !isReadOnly)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  margin: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: const Color(0xFF3390EC).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: const Color(0xFF3390EC),
                      width: 2,
                    ),
                  ),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.upload_file_rounded,
                          size: 48,
                          color: Color(0xFF3390EC),
                        ),
                        const SizedBox(height: 12),
                        AppText(
                          'أفلت الملفات هنا للإرسال',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: isDark
                                ? Colors.white
                                : const Color(0xFF1C2B3A),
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
    );
  }
}

// ── Chat Header ────────────────────────────────────────────────────────────────
class _ChatHeader extends StatelessWidget {
  const _ChatHeader({
    required this.conversation,
    required this.currentUserId,
    required this.statusText,
    required this.statusColor,
    required this.onToggleInfoPanel,
    required this.onCloseConversation,
    required this.onToggleConversationList,
    required this.conversationListVisible,
    required this.rightPanelVisible,
    required this.onOpenSearch,
    required this.onOpenRemoteSearch,
    required this.onOpenGallery,
    required this.onOpenRemoteDesktop,
    required this.onProbePeerConnection,
    required this.hasRemotePeerDevice,
    this.remotePeerDevice,
    required this.isResolvingRemotePeer,
    required this.selectionMode,
    required this.onClearSelection,
    required this.onDownloadSelected,
    required this.onForwardSelected,
    required this.onShowScheduled,
    required this.isDark,
    required this.appearance,
  });

  final ChatConversation conversation;
  final String currentUserId;
  final String statusText;
  final Color statusColor;
  final VoidCallback onToggleInfoPanel;
  final VoidCallback onCloseConversation;
  final VoidCallback onToggleConversationList;
  final bool conversationListVisible;
  final bool rightPanelVisible;
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenRemoteSearch;
  final VoidCallback onOpenGallery;
  final VoidCallback onOpenRemoteDesktop;
  final VoidCallback onProbePeerConnection;
  final bool hasRemotePeerDevice;
  final BranchPeerDevice? remotePeerDevice;
  final bool isResolvingRemotePeer;
  final bool selectionMode;
  final VoidCallback onClearSelection;
  final VoidCallback? onDownloadSelected;
  final VoidCallback onForwardSelected;
  final VoidCallback onShowScheduled;
  final bool isDark;
  final ChatResolvedAppearance appearance;

  @override
  Widget build(BuildContext context) {
    final title = conversation.displayTitle(currentUserId);
    final peer = conversation.type == 'direct'
        ? conversation.members
              .where((m) => m.id != currentUserId)
              .cast<ChatDirectoryUser?>()
              .firstWhere((_) => true, orElse: () => null)
        : null;
    final headerTooltip = (peer?.jobTitle.trim().isNotEmpty == true)
        ? '$title\n💼 ${peer!.jobTitle.trim()}'
        : title;

    final headerBg = Color.lerp(
      appearance.incomingBubbleColor,
      isDark ? const Color(0xFF212121) : Colors.white,
      isDark ? 0.18 : 0.44,
    )!;
    final titleColor = isDark ? Colors.white : const Color(0xFF1C2B3A);
    final iconColor = isDark ? Colors.white60 : const Color(0xFF708499);

    final extraActions = <_TgHeaderIcon>[
      if (!selectionMode && conversation.type == 'direct')
        _TgHeaderIcon(
          icon: isResolvingRemotePeer
              ? Icons.sync_rounded
              : Icons.computer_rounded,
          tooltip: hasRemotePeerDevice
              ? AppStrings.current('فتح Remote Desktop (${remotePeerDevice?.localIp ?? ''})')
              : AppStrings.current('فتح Remote Desktop (انقر للبحث عن IP)'),
          color: hasRemotePeerDevice
              ? iconColor
              : iconColor.withValues(alpha: 0.65),
          onPressed: onOpenRemoteDesktop,
        ),
      if (!selectionMode && conversation.type == 'direct')
        _TgHeaderIcon(
          icon: Icons.terminal_rounded,
          tooltip: hasRemotePeerDevice
              ? AppStrings.current('فحص الاتصال عبر Terminal (${remotePeerDevice?.localIp ?? ''})')
              : AppStrings.current('فحص الاتصال (انقر للبحث عن IP)'),
          color: hasRemotePeerDevice
              ? iconColor
              : iconColor.withValues(alpha: 0.65),
          onPressed: onProbePeerConnection,
        ),
      if (!selectionMode)
        _TgHeaderIcon(
          tooltip: AppStrings.current('مظهر المحادثات'),
          icon: Icons.palette_outlined,
          onPressed: () {
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const ChatAppearanceScreen()),
            );
          },
          color: iconColor,
        ),
      if (!selectionMode)
        _TgHeaderIcon(
          icon: Icons.schedule_rounded,
          tooltip: AppStrings.current('الرسائل المجدولة'),
          color: iconColor,
          onPressed: onShowScheduled,
        ),
      if (!selectionMode)
        _TgHeaderIcon(
          icon: Icons.perm_media_outlined,
          tooltip: AppStrings.current('فتح المعرض'),
          color: iconColor,
          onPressed: onOpenGallery,
        ),
      if (!selectionMode)
        _TgHeaderIcon(
          icon: Icons.travel_explore_rounded,
          tooltip: AppStrings.current('بحث في كل الرسائل'),
          color: iconColor,
          onPressed: onOpenRemoteSearch,
        ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final useActionMenu = constraints.maxWidth < 560;
        return Container(
          height: ChatScreen.headerHeight,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: headerBg,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.06),
                blurRadius: 4,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            children: [
              _TgHeaderIcon(
                icon: conversationListVisible
                    ? Icons.menu_open_rounded
                    : Icons.menu_rounded,
                tooltip: conversationListVisible
                    ? AppStrings.current('إخفاء قائمة المحادثات')
                    : AppStrings.current('إظهار قائمة المحادثات'),
                color: iconColor,
                onPressed: onToggleConversationList,
              ),
              // ── Avatar ────────────────────────────────────────────────────────
              SafeNetworkAvatar(
                radius: 19,
                backgroundColor: conversationTypeAccent(
                  conversation.type,
                ).withValues(alpha: 0.18),
                imageUrl:
                    (conversation.type == 'direct'
                        ? peer?.avatarUrl
                        : conversation.avatarUrl) ??
                    conversation.avatarUrl ??
                    peer?.avatarUrl,
                fallbackIcon: conversationTypeIcon(conversation.type),
                fallbackIconSize: 18,
                fallbackIconColor: conversationTypeAccent(conversation.type),
              ),
              const SizedBox(width: 10),

              // ── Title + status ────────────────────────────────────────────────
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: onToggleInfoPanel,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Tooltip(
                          message: headerTooltip,
                          waitDuration: const Duration(milliseconds: 250),
                          child: AppText(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                              color: titleColor,
                            ),
                          ),
                        ),
                        const SizedBox(height: 1),
                        AppText(
                          (peer?.jobTitle.trim().isNotEmpty == true)
                              ? '${peer!.jobTitle.trim()} • $statusText'
                              : statusText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: statusColor,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              if (useActionMenu && extraActions.isNotEmpty)
                PopupMenuButton<_TgHeaderIcon>(
                  tooltip: AppStrings.current('المزيد'),
                  padding: EdgeInsets.zero,
                  onSelected: (action) => action.onPressed?.call(),
                  itemBuilder: (context) => [
                    for (final action in extraActions)
                      PopupMenuItem(
                        value: action,
                        child: ListTile(
                          leading: Icon(action.icon),
                          title: Text(action.tooltip ?? ''),
                        ),
                      ),
                  ],
                )
              else
                ...extraActions,
              if (selectionMode && onDownloadSelected != null)
                _TgHeaderIcon(
                  icon: Icons.download_rounded,
                  tooltip: AppStrings.current('تنزيل الملفات المحددة'),
                  color: appearance.accent,
                  onPressed: onDownloadSelected!,
                ),
              _TgHeaderIcon(
                icon: selectionMode
                    ? Icons.forward_to_inbox_rounded
                    : Icons.search_rounded,
                tooltip: selectionMode
                    ? AppStrings.current('إعادة توجيه المحدد')
                    : AppStrings.current('بحث في المحادثة'),
                color: selectionMode ? appearance.accent : iconColor,
                onPressed: selectionMode ? onForwardSelected : onOpenSearch,
              ),
              _TgHeaderIcon(
                icon: selectionMode
                    ? Icons.close_rounded
                    : (rightPanelVisible
                          ? Icons.info_rounded
                          : Icons.info_outline_rounded),
                tooltip: selectionMode
                    ? AppStrings.current('إلغاء التحديد')
                    : (rightPanelVisible
                          ? AppStrings.current('إخفاء المعلومات')
                          : AppStrings.current('عرض المعلومات')),
                color: selectionMode
                    ? const Color(0xFFE53935)
                    : (rightPanelVisible ? appearance.accent : iconColor),
                onPressed: selectionMode ? onClearSelection : onToggleInfoPanel,
              ),
              _TgHeaderIcon(
                icon: Icons.close_rounded,
                tooltip: AppStrings.current('إغلاق المحادثة'),
                color: iconColor,
                onPressed: onCloseConversation,
              ),
            ],
          ),
        );
      },
    );
  }
}

class _TgHeaderIcon extends StatelessWidget {
  const _TgHeaderIcon({
    required this.icon,
    required this.onPressed,
    required this.color,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final Color color;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.all(8),
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      icon: Icon(icon, size: 20, color: color),
    );
  }
}

// ── Search Bar ─────────────────────────────────────────────────────────────────
class _SearchBar extends StatelessWidget {
  const _SearchBar({
    required this.controller,
    required this.focusNode,
    required this.totalMatches,
    required this.activeMatchIndex,
    required this.isDark,
    required this.appearance,
    required this.onPrevious,
    required this.onNext,
    required this.onClose,
    required this.onOpenGlobalSearch,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final int totalMatches;
  final int activeMatchIndex;
  final bool isDark;
  final ChatResolvedAppearance appearance;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback onClose;
  final VoidCallback onOpenGlobalSearch;

  @override
  Widget build(BuildContext context) {
    final background = Color.lerp(
      appearance.incomingBubbleColor,
      isDark ? const Color(0xFF1E2936) : Colors.white,
      isDark ? 0.20 : 0.44,
    )!;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
      decoration: BoxDecoration(
        color: background,
        border: Border(
          bottom: BorderSide(color: appearance.accent.withValues(alpha: 0.14)),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.search_rounded, size: 18, color: appearance.accent),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              style: TextStyle(
                fontSize: 14,
                color: isDark ? Colors.white : const Color(0xFF1C2B3A),
              ),
              decoration: InputDecoration(
                hintText: AppStrings.current('البحث في الرسائل...'),
                hintStyle: TextStyle(
                  fontSize: 14,
                  color: isDark ? Colors.white38 : const Color(0xFFADB5BD),
                ),
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (controller.text.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: appearance.accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: AppText(
                totalMatches == 0
                    ? '0 نتيجة'
                    : '$activeMatchIndex / $totalMatches',
                style: TextStyle(
                  fontSize: 12,
                  color: appearance.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: AppStrings.current('بحث في كل الرسائل'),
            onPressed: onOpenGlobalSearch,
            icon: const Icon(Icons.travel_explore_rounded, size: 18),
          ),
          IconButton(
            tooltip: AppStrings.current('النتيجة السابقة'),
            onPressed: onPrevious,
            icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 18),
          ),
          IconButton(
            tooltip: AppStrings.current('النتيجة التالية'),
            onPressed: onNext,
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
          ),
          const SizedBox(width: 4),
          InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onClose,
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(
                Icons.close_rounded,
                size: 18,
                color: isDark ? Colors.white54 : const Color(0xFF708499),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Composer Banner (reply / edit) ─────────────────────────────────────────────
class _ComposerBanner extends StatelessWidget {
  const _ComposerBanner({
    required this.text,
    required this.isEditing,
    required this.isDark,
    required this.onClose,
  });

  final String text;
  final bool isEditing;
  final bool isDark;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final accentColor = isEditing
        ? const Color(0xFF4DCC6E)
        : const Color(0xFF3390EC);

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E2936) : const Color(0xFFF0F7FF),
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: accentColor, width: 3)),
      ),
      child: Row(
        children: [
          Icon(
            isEditing ? Icons.edit_rounded : Icons.reply_rounded,
            size: 16,
            color: accentColor,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                AppText(
                  isEditing ? 'تعديل الرسالة' : 'رد على',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: accentColor,
                  ),
                ),
                const SizedBox(height: 2),
                AppText(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.white60 : const Color(0xFF708499),
                  ),
                ),
              ],
            ),
          ),
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onClose,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(
                Icons.close_rounded,
                size: 16,
                color: isDark ? Colors.white38 : const Color(0xFFADB5BD),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GalleryCountChip extends StatelessWidget {
  const _GalleryCountChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: AppText(
        label,
        style: TextStyle(color: color, fontWeight: FontWeight.w700),
      ),
    );
  }
}

class _DesktopDownloadBanner extends StatelessWidget {
  const _DesktopDownloadBanner({
    required this.fileName,
    required this.progress,
    required this.isDark,
  });

  final String fileName;
  final double progress;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: AppDownloadProgressBanner(fileName: fileName, progress: progress),
    );
  }
}

class _DesktopOpenWindow {
  const _DesktopOpenWindow({
    required this.windowId,
    required this.title,
    required this.appName,
  });

  final int windowId;
  final String title;
  final String appName;
}

class _DesktopChatMessagesLoadingSkeleton extends StatelessWidget {
  const _DesktopChatMessagesLoadingSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
      children: const [
        Align(
          alignment: Alignment.center,
          child: ShimmerSkeleton(width: 128, height: 22, borderRadius: 12),
        ),
        SizedBox(height: 16),
        Align(
          alignment: Alignment.centerLeft,
          child: ShimmerSkeleton(width: 72, height: 12, borderRadius: 999),
        ),
        SizedBox(height: 6),
        Align(
          alignment: Alignment.centerLeft,
          child: ShimmerSkeleton(width: 280, height: 92, borderRadius: 18),
        ),
        SizedBox(height: 10),
        Align(
          alignment: Alignment.centerRight,
          child: ShimmerSkeleton(width: 240, height: 76, borderRadius: 18),
        ),
        SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: ShimmerSkeleton(width: 316, height: 82, borderRadius: 18),
        ),
        SizedBox(height: 10),
        Align(
          alignment: Alignment.centerRight,
          child: ShimmerSkeleton(width: 210, height: 62, borderRadius: 18),
        ),
      ],
    );
  }
}

IconData _attachmentIcon(String type) => switch (type) {
  'image' => Icons.image_outlined,
  'pdf' => Icons.picture_as_pdf_outlined,
  'audio' => Icons.mic_rounded,
  _ => Icons.attach_file_rounded,
};

// ── Empty messages state ───────────────────────────────────────────────────────
class _TelegramEmptyMessages extends StatelessWidget {
  const _TelegramEmptyMessages({required this.isDark});

  final bool isDark;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        decoration: BoxDecoration(
          color: isDark
              ? Colors.black.withValues(alpha: 0.3)
              : Colors.black.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(18),
        ),
        child: AppText(
          'لا توجد رسائل بعد.\nابدأ المحادثة الآن!',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            color: isDark ? Colors.white60 : const Color(0xFF708499),
            height: 1.5,
          ),
        ),
      ),
    );
  }
}

// ── Outlined button (Telegram style) ──────────────────────────────────────────
class _TgOutlinedButton extends StatelessWidget {
  const _TgOutlinedButton({
    required this.label,
    required this.isDark,
    required this.onPressed,
  });

  final String label;
  final bool isDark;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        decoration: BoxDecoration(
          border: Border.all(
            color: const Color(0xFF3390EC).withValues(alpha: 0.5),
          ),
          borderRadius: BorderRadius.circular(16),
          color: const Color(0xFF3390EC).withValues(alpha: 0.08),
        ),
        child: AppText(
          label,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Color(0xFF3390EC),
          ),
        ),
      ),
    );
  }
}


class _FullscreenImageViewer extends StatefulWidget {
  const _FullscreenImageViewer({
    required this.images,
    required this.initialIndex,
    required this.onDownload,
  });
  final List<ChatMessage> images;
  final int initialIndex;
  final void Function(ChatMessage, BuildContext) onDownload;

  @override
  State<_FullscreenImageViewer> createState() => _FullscreenImageViewerState();
}

class _FullscreenImageViewerState extends State<_FullscreenImageViewer> {
  late final PageController _pageController;
  late int _currentIndex;
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _pageController = PageController(initialPage: widget.initialIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _handleKeyEvent(KeyEvent event) {
    if (event is KeyDownEvent) {
      if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
        if (_currentIndex > 0) {
          _pageController.previousPage(duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
        }
      } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
        if (_currentIndex < widget.images.length - 1) {
          _pageController.nextPage(duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: (node, event) {
          _handleKeyEvent(event);
          return KeyEventResult.handled;
        },
        child: Stack(
          children: [
            PageView.builder(
              controller: _pageController,
              onPageChanged: (idx) => setState(() => _currentIndex = idx),
              itemCount: widget.images.length,
              itemBuilder: (_, index) => Center(
                child: InteractiveViewer(
                  child: Hero(
                    tag: 'image_${widget.images[index].id}',
                    child: AuthenticatedAttachmentImage(
                      message: widget.images[index],
                      fit: BoxFit.contain,
                      isFullScreen: true,
                    ),
                  ),
                ),
              ),
            ),
            PositionedDirectional(
              top: 18,
              start: 18,
              child: IconButton.filledTonal(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ),
            if (widget.images[_currentIndex].attachmentDownloadAllowed)
              PositionedDirectional(
                top: 18,
                end: 18,
                child: IconButton.filledTonal(
                  onPressed: () => widget.onDownload(widget.images[_currentIndex], context),
                  icon: const Icon(Icons.download_rounded),
                ),
              ),
            if (widget.images.length > 1)
               Positioned(
                 bottom: 24,
                 left: 0,
                 right: 0,
                 child: Center(
                   child: Container(
                     padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                     decoration: BoxDecoration(
                       color: Colors.black54,
                       borderRadius: BorderRadius.circular(16)
                     ),
                     child: AppText(
                       '${_currentIndex + 1} / ${widget.images.length}',
                       style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)
                     ),
                   )
                 ),
               ),
          ],
        ),
      ),
    );
  }
}
