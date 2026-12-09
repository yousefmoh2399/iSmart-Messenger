import 'dart:async';

import '../../../shared/emoji/animated_emoji.dart';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../../../core/network/api_exception.dart';
import '../../../shared/providers/providers.dart';
import '../data/chat_outbox_service.dart';
import '../data/chat_repository.dart';
import '../data/chat_socket_service.dart';
import '../models/chat_models.dart';
import '../utils/chat_attachment_name.dart';
import '../utils/chat_reaction_emoji_stats.dart';

class ChatOverviewController extends AsyncNotifier<ChatOverviewData> {
  void resetState() {
    state = const AsyncLoading();
  }

  StreamSubscription<ChatSocketEvent>? _eventsSubscription;
  ChatRepository? _chatRepository;
  ChatSocketService? _chatSocketService;
  String _currentUserId = '';
  bool _disposed = false;
  int _usersPage = 1;
  bool _hasMoreUsers = false;
  bool _loadingMoreUsers = false;
  Future<void>? _refreshFuture;
  final Set<String> _processedIncomingMessageIds = <String>{};
  Timer? _conversationsCacheDebounceTimer;

  void _persistConversations(List<ChatConversation> conversations) {
    _conversationsCacheDebounceTimer?.cancel();
    _conversationsCacheDebounceTimer = Timer(const Duration(seconds: 2), () {
      if (_disposed) return;
      _repository().cache.saveConversations(conversations);
      final current = state.valueOrNull;
      if (current != null) {
        _repository().cache.saveOverviewData(current);
      }
    });
  }

  ChatRepository _repository() =>
      _chatRepository ?? ref.read(chatRepositoryProvider);

  bool _isUnauthorized(Object error) {
    if (error is ApiException && error.isUnauthorized) return true;
    if (error is DioException) {
      if (error.response?.statusCode == 401) return true;
      if (error.error is ApiException && (error.error as ApiException).isUnauthorized) return true;
    }
    return false;
  }

  Future<T> _guardAuth<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (error, stackTrace) {
      if (_isUnauthorized(error)) {
        Future<void>.microtask(
          () => ref.read(authControllerProvider.notifier).logoutIfSessionGone(),
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<bool> _waitForAuthenticatedSession() async {
    final authUser = ref.watch(currentUserProvider);
    return authUser != null;
  }

  @override
  Future<ChatOverviewData> build() async {
    final hasSession = await _waitForAuthenticatedSession();
    if (!hasSession) {
      return const ChatOverviewData(
        conversations: [],
        manageableConversations: [],
        users: [],
        departments: [],
        branches: [],
        roles: [],
      );
    }
    unawaited(ref.read(chatSocketConnectionProvider.future));
    _chatRepository = ref.read(chatRepositoryProvider);
    _chatSocketService = ref.read(chatSocketServiceProvider);
    _currentUserId = ref.read(authControllerProvider).valueOrNull?.id ?? '';
    _disposed = false;
    _listenToSocket();
    ref.onDispose(() {
      _disposed = true;
      _conversationsCacheDebounceTimer?.cancel();
      _eventsSubscription?.cancel();
    });

    final cachedOverview = await _repository().cache.loadOverviewData();
    if (cachedOverview != null && cachedOverview.conversations.isNotEmpty) {
      Future.microtask(() => refresh(showLoader: false));
      return cachedOverview;
    }

    final cached = await _repository().cache.loadConversations();
    if (cached != null && cached.isNotEmpty) {
      Future.microtask(() => refresh(showLoader: false));
      return ChatOverviewData(
        conversations: cached,
        manageableConversations: const [],
        users: const [],
        departments: const [],
        branches: const [],
        roles: const [],
      );
    }

    try {
      return await _loadOverview();
    } catch (_) {
      try {
        final fallback = await _repository().fetchConversations();
        return ChatOverviewData(
          conversations: fallback,
          manageableConversations: const [],
          users: const [],
          departments: const [],
          branches: const [],
          roles: const [],
        );
      } catch (_) {
        return const ChatOverviewData(
          conversations: [],
          manageableConversations: [],
          users: [],
          departments: [],
          branches: [],
          roles: [],
        );
      }
    }
  }

  Future<ChatOverviewData> _loadOverview() async {
    final repository = _repository();

    Future<List<T>> safeList<T>(Future<List<T>> Function() loader) async {
      try {
        return await _guardAuth(loader);
      } catch (error) {
        if (error is ApiException && error.isUnauthorized) {
          rethrow;
        }
        return <T>[];
      }
    }

    List<ChatConversation> mergeWithOptimistic(
      List<ChatConversation> incoming,
      List<ChatConversation> existing,
    ) {
      if (incoming.isEmpty && existing.isNotEmpty) {
        return _sortConversations(existing);
      }
      if (existing.isEmpty) {
        return _sortConversations(incoming);
      }
      final existingById = {for (final c in existing) c.id: c};
      final merged = incoming.map((conv) {
        final prev = existingById[conv.id];
        final prevLast = prev?.lastMessage;
        if (prevLast != null &&
            (prevLast.status == 'pending' || prevLast.status == 'failed')) {
          final prevTime = prevLast.createdAt;
          final newTime = conv.lastMessage?.createdAt;
          if (prevTime != null && (newTime == null || prevTime.isAfter(newTime))) {
            return conv.copyWith(
              lastMessage: prevLast,
              updatedAt: prevTime,
            );
          }
        }
        return conv;
      }).toList();
      return _sortConversations(merged);
    }

    // Fast-path: Launch fetchConversations and deliver new messages immediately upon arrival!
    final conversationsFuture = _guardAuth(repository.fetchConversations);
    unawaited(conversationsFuture.then((conversations) {
      if (_disposed) return;
      final current = state.valueOrNull;
      if (current != null) {
        final effectiveConversations = mergeWithOptimistic(
          conversations,
          current.conversations,
        );
        state = AsyncData(
          _copyOverview(
            source: current,
            conversations: effectiveConversations,
          ),
        );
      } else if (conversations.isNotEmpty) {
        state = AsyncData(
          ChatOverviewData(
            conversations: _sortConversations(conversations),
            manageableConversations: const [],
            users: const [],
            departments: const [],
            branches: const [],
            roles: const [],
          ),
        );
      }
    }).catchError((_) {}));

    final results = await Future.wait([
      conversationsFuture,
      _guardAuth(repository.fetchUsersPage),
      _guardAuth(repository.fetchDepartments),
      _guardAuth(repository.fetchBranches),
      safeList(repository.fetchManageableConversations),
      safeList(repository.fetchRoles),
    ]);

    final conversations = results[0] as List<ChatConversation>;
    final usersPage = results[1] as ChatDirectoryUsersPage;
    _usersPage = usersPage.page;
    _hasMoreUsers = usersPage.hasMore;
    final departments = results[2] as List<DepartmentSummary>;
    final branches = results[3] as List<BranchSummary>;
    final rawManageableConversations = results[4] as List<ChatConversation>;
    final roles = results[5] as List<ChatRole>;

    final manageableMap = <String, ChatConversation>{
      for (final conv in conversations)
        if (conv.type != 'direct') conv.id: conv,
      for (final conv in rawManageableConversations)
        if (conv.type != 'direct') conv.id: conv,
    };
    final manageableConversations = _sortConversations(
      manageableMap.values.toList(),
    );

    final existingConversations = state.valueOrNull?.conversations ?? const [];
    final effectiveConversations = mergeWithOptimistic(
      conversations,
      existingConversations,
    );

    final overview = ChatOverviewData(
      conversations: effectiveConversations,
      manageableConversations: manageableConversations,
      users: usersPage.users,
      departments: departments,
      branches: branches,
      roles: roles,
    );
    if (effectiveConversations.isNotEmpty) {
      _repository().cache.saveOverviewData(overview);
      _persistConversations(effectiveConversations);

      // Dismiss stale notifications for chats that were already read on desktop/web
      unawaited(ref.read(localNotificationServiceProvider)
          .cancelReadConversationNotifications(effectiveConversations
              .where((conv) => conv.unreadCount == 0)
              .map((conv) => conv.id)));
    }
    return overview;
  }

  Future<void> loadMoreUsers() async {
    final current = state.valueOrNull;
    if (current == null || !_hasMoreUsers || _loadingMoreUsers) {
      return;
    }
    _loadingMoreUsers = true;
    try {
      final page = await _guardAuth(
        () => _repository().fetchUsersPage(page: _usersPage + 1),
      );
      _usersPage = page.page;
      _hasMoreUsers = page.hasMore;
      final byId = <String, ChatDirectoryUser>{
        for (final user in current.users) user.id: user,
        for (final user in page.users) user.id: user,
      };
      state = AsyncData(
        _copyOverview(source: current, users: byId.values.toList()),
      );
    } finally {
      _loadingMoreUsers = false;
    }
  }

  Future<void> ensureAllUsersLoaded() async {
    final current = state.valueOrNull;
    if (current == null || !_hasMoreUsers) return;
    while (_hasMoreUsers) {
      final beforePage = _usersPage;
      await loadMoreUsers();
      if (_usersPage == beforePage) break;
    }
  }

  void _listenToSocket() {
    _eventsSubscription?.cancel();
    final socketService = _chatSocketService;
    if (socketService == null) {
      return;
    }

    _eventsSubscription = socketService.events.listen((event) {
      if (event.type == 'receive_message') {
        _applyIncomingMessage(ChatMessage.fromJson(event.payload));
        return;
      }

      if (event.type == 'socket_connected') {
        if (state.isLoading && state.valueOrNull == null) {
          return;
        }
        Future<void>.microtask(() async {
          if (_disposed) {
            return;
          }
          await refresh();
        });
        return;
      }

      if (event.type == 'message_seen') {
        _applySeenUpdate(
          conversationId: event.payload['conversationId']?.toString(),
          userId: event.payload['userId']?.toString(),
          messageIds: event.receiptMessageIds,
        );
        return;
      }

      if (event.type == 'message_delivered') {
        _applyDeliveredUpdate(
          conversationId: event.payload['conversationId']?.toString(),
          userId: event.payload['userId']?.toString(),
          messageIds: event.receiptMessageIds,
        );
        return;
      }

      if (event.type == 'message_deleted') {
        _applyMessageDeleted(event.payload['conversationId']?.toString());
        return;
      }

      if (event.type == 'message_updated') {
        _applyMessageUpdated(ChatMessage.fromJson(event.payload));
        return;
      }

      if (event.type == 'conversation_updated' && event.payload['id'] != null) {
        _applyConversationUpdate(ChatConversation.fromJson(event.payload));
        return;
      }

      if (event.type == 'conversation_deleted') {
        _applyConversationDeleted(event.payload['conversationId']?.toString());
        return;
      }

      if (event.type == 'conversation_state_changed') {
        _applyConversationStateUpdate(
          conversationId: event.payload['conversationId']?.toString(),
          isActive: event.payload['isActive'] == true,
        );
        return;
      }

      if (event.type == 'unread_count_updated') {
        _applyUnreadCountUpdate(
          conversationId: event.payload['conversationId']?.toString(),
          unreadCount: event.payload['unreadCount'] as int? ?? 0,
        );
        return;
      }

      if (event.type == 'user_profile_updated') {
        _applyUserProfileUpdate(event.payload);
        return;
      }

      if (event.type == 'users_updated') {
        unawaited(refresh(showLoader: false));
        return;
      }

      if (event.type == 'presence_updated' ||
          event.type == 'user_online' ||
          event.type == 'user_offline') {
        _applyPresenceUpdate(event);
      }
    });
  }

  ChatOverviewData _copyOverview({
    required ChatOverviewData source,
    List<ChatConversation>? conversations,
    List<ChatConversation>? manageableConversations,
    List<ChatDirectoryUser>? users,
  }) {
    if (conversations != null) {
      _persistConversations(conversations);
    }
    return ChatOverviewData(
      conversations: conversations ?? source.conversations,
      manageableConversations:
          manageableConversations ?? source.manageableConversations,
      users: users ?? source.users,
      departments: source.departments,
      branches: source.branches,
      roles: source.roles,
    );
  }

  ChatDirectoryUser _copyProfileUser(
    ChatDirectoryUser source,
    ChatDirectoryUser updated,
  ) {
    return ChatDirectoryUser(
      id: source.id,
      username: updated.username.isNotEmpty
          ? updated.username
          : source.username,
      fullName: updated.fullName.isNotEmpty
          ? updated.fullName
          : source.fullName,
      jobTitle: updated.jobTitle.isNotEmpty
          ? updated.jobTitle
          : source.jobTitle,
      role: updated.role.isNotEmpty ? updated.role : source.role,
      departmentId: updated.departmentId ?? source.departmentId,
      departmentIds: updated.departmentIds.isNotEmpty
          ? updated.departmentIds
          : source.departmentIds,
      branchId: updated.branchId ?? source.branchId,
      branchCode: updated.branchCode.isNotEmpty
          ? updated.branchCode
          : source.branchCode,
      isOnline: source.isOnline,
      presenceStatus: source.presenceStatus,
      isActive: updated.isActive,
      avatarUrl: updated.avatarUrl ?? source.avatarUrl,
      lastSeen: source.lastSeen,
      lastActiveAt: source.lastActiveAt,
    );
  }

  void _applyUserProfileUpdate(Map<String, dynamic> payload) {
    final current = state.valueOrNull;
    if (current == null) {
      return;
    }

    final rawUser = payload['user'];
    if (rawUser is! Map) {
      return;
    }
    final updatedUser = ChatDirectoryUser.fromJson(
      Map<String, dynamic>.from(rawUser),
    );

    List<ChatDirectoryUser> updateUsersInDirectory(
      List<ChatDirectoryUser> users,
    ) {
      final exists = users.any((user) => user.id == updatedUser.id);
      if (!exists) {
        return [...users, updatedUser];
      }
      return users
          .map(
            (user) => user.id == updatedUser.id
                ? _copyProfileUser(user, updatedUser)
                : user,
          )
          .toList();
    }

    List<ChatDirectoryUser> updateUsersInConversation(
      List<ChatDirectoryUser> users,
    ) {
      return users
          .map(
            (user) => user.id == updatedUser.id
                ? _copyProfileUser(user, updatedUser)
                : user,
          )
          .toList();
    }

    List<ChatConversation> updateConversations(
      List<ChatConversation> conversations,
    ) {
      return conversations
          .map(
            (conversation) => conversation.copyWith(
              members: updateUsersInConversation(conversation.members),
              admins: updateUsersInConversation(conversation.admins),
            ),
          )
          .toList();
    }

    state = AsyncData(
      ChatOverviewData(
        conversations: updateConversations(current.conversations),
        manageableConversations: updateConversations(
          current.manageableConversations,
        ),
        users: updateUsersInDirectory(current.users),
        departments: current.departments,
        branches: current.branches,
        roles: current.roles,
      ),
    );
  }

  String get _effectiveCurrentUserId {
    final authId = ref.read(authControllerProvider).valueOrNull?.id.trim();
    if (authId != null && authId.isNotEmpty) {
      _currentUserId = authId;
      return authId;
    }
    final currentId = ref.read(currentUserProvider)?.id.trim();
    if (currentId != null && currentId.isNotEmpty) {
      _currentUserId = currentId;
      return currentId;
    }
    return _currentUserId.trim();
  }

  bool _isMessageFromMe(ChatLastMessage? last, ChatConversation conversation) {
    if (last == null) return false;
    final myId = _effectiveCurrentUserId;
    if (conversation.isSelfChat(myId)) return true;
    if (last.status == 'pending' || (last.id != null && last.id!.startsWith('temp_'))) {
      return true;
    }
    final sId = (last.senderId ?? '').trim();
    if (myId.isNotEmpty && sId.isNotEmpty && sId == myId) {
      return true;
    }
    if (conversation.type == 'direct') {
      final others = conversation.members.where((m) => m.id.trim() != myId).toList();
      if (others.length == 1) {
        final peerId = others.first.id.trim();
        if (peerId.isNotEmpty && sId.isNotEmpty) {
          return sId != peerId;
        }
      }
    }
    return false;
  }

  ChatLastMessage _buildLastMessage(ChatMessage message) {
    String content;
    if (message.content.isNotEmpty) {
      content = message.content;
    } else if (message.messageType == 'poll') {
      final question = message.metadata?['question']?.toString();
      content = question != null && question.isNotEmpty
          ? '📊 $question'
          : '';
    } else if (message.messageType == 'checklist') {
      final question = message.metadata?['question']?.toString();
      content = question != null && question.isNotEmpty
          ? '✅ $question'
          : '';
    } else if (message.fileName != null && message.fileName!.isNotEmpty) {
      content = message.fileName!;
    } else {
      content = '';
    }
    final senderId = message.sender?.id ?? message.senderId;
    final isSeen = message.seenBy.any((e) => e.userId != senderId);
    final isDelivered = message.deliveredTo.any((e) => e.userId != senderId);
    final status = message.isPending
        ? 'pending'
        : message.isFailed
            ? 'failed'
            : isSeen
                ? 'read'
                : isDelivered
                    ? 'delivered'
                    : 'sent';
    return ChatLastMessage(
      id: message.id,
      content: content,
      senderId: senderId,
      senderName: message.sender?.displayName ?? '',
      messageType: message.messageType,
      seenBy: message.seenBy,
      deliveredTo: message.deliveredTo,
      status: status,
      createdAt: message.createdAt,
    );
  }

  List<ChatConversation> _sortConversations(List<ChatConversation> source) {
    // Deduplicate by ID, keeping the latest one
    final Map<String, ChatConversation> uniqueConversations = {};
    for (final c in source) {
      if (!uniqueConversations.containsKey(c.id)) {
        uniqueConversations[c.id] = c;
      } else {
        final existing = uniqueConversations[c.id]!;
        final newTime = _conversationActivityAt(c);
        final existingTime = _conversationActivityAt(existing);
        if (newTime.isAfter(existingTime)) {
          uniqueConversations[c.id] = c;
        }
      }
    }
    final deduplicatedSource = uniqueConversations.values.toList();

    final active = deduplicatedSource
        .where((conversation) => !conversation.isArchived)
        .toList();
    final archived = deduplicatedSource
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

  DateTime _conversationActivityAt(ChatConversation conversation) {
    return conversation.lastMessage?.createdAt ?? conversation.updatedAt;
  }

  ChatDirectoryUser _copyPresenceUser(
    ChatDirectoryUser source, {
    required bool isOnline,
    required String presenceStatus,
    DateTime? lastSeen,
    DateTime? lastActiveAt,
  }) {
    return source.copyWith(
      isOnline: isOnline,
      presenceStatus: presenceStatus,
      lastSeen: lastSeen ?? source.lastSeen,
      lastActiveAt: lastActiveAt ?? source.lastActiveAt,
    );
  }

  void _applyPresenceUpdate(ChatSocketEvent event) {
    final current = state.valueOrNull;
    if (current == null) {
      return;
    }

    final userId = event.payload['userId']?.toString();
    if (userId == null || userId.isEmpty) {
      return;
    }

    final isOnline =
        event.payload['isOnline'] as bool? ?? event.type == 'user_online';
    final presenceStatus =
        event.payload['presenceStatus']?.toString() ??
        (isOnline ? 'online' : 'offline');
    final lastSeen = event.payload['lastSeen'] is String
        ? DateTime.tryParse(event.payload['lastSeen'] as String)
        : null;
    final lastActiveAt = event.payload['lastActiveAt'] is String
        ? DateTime.tryParse(event.payload['lastActiveAt'] as String)
        : null;

    final matchingUser = current.users.cast<ChatDirectoryUser?>().firstWhere(
      (u) => u?.id == userId,
      orElse: () => null,
    );
    if (matchingUser != null &&
        matchingUser.isOnline == isOnline &&
        matchingUser.presenceStatus == presenceStatus) {
      return;
    }

    state = AsyncData(
      ChatOverviewData(
        conversations: current.conversations
            .map(
              (conversation) => conversation.copyWith(
                members: conversation.members
                    .map(
                      (member) => member.id == userId
                          ? _copyPresenceUser(
                              member,
                              isOnline: isOnline,
                              presenceStatus: presenceStatus,
                              lastSeen: lastSeen,
                              lastActiveAt: lastActiveAt,
                            )
                          : member,
                    )
                    .toList(),
              ),
            )
            .toList(),
        manageableConversations: current.manageableConversations
            .map(
              (conversation) => conversation.copyWith(
                members: conversation.members
                    .map(
                      (member) => member.id == userId
                          ? _copyPresenceUser(
                              member,
                              isOnline: isOnline,
                              presenceStatus: presenceStatus,
                              lastSeen: lastSeen,
                              lastActiveAt: lastActiveAt,
                            )
                          : member,
                    )
                    .toList(),
              ),
            )
            .toList(),
        users: current.users
            .map(
              (user) => user.id == userId
                  ? _copyPresenceUser(
                      user,
                      isOnline: isOnline,
                      presenceStatus: presenceStatus,
                      lastSeen: lastSeen,
                      lastActiveAt: lastActiveAt,
                    )
                  : user,
            )
            .toList(),
        departments: current.departments,
        branches: current.branches,
        roles: current.roles,
      ),
    );
  }

  Future<void> _upsertIncomingMessageInCache(ChatMessage message) async {
    try {
      final cached = await _repository().getCachedMessages(message.conversationId);
      if (cached != null) {
        final updated = sortAndDedupeChatMessages([...cached.messages, message]);
        final jsonList = updated.map((m) => m.toJson()).toList();
        await _repository().cache.saveRawJson('messages_${message.conversationId}', {
          'messages': jsonList,
          'meta': {
            'nextCursor': cached.nextCursor,
            'hasMore': cached.hasMore,
            'limit': cached.limit,
          },
        });
      }
    } catch (_) {}
  }

  void _applyIncomingMessage(ChatMessage message) {
    if (message.id.isNotEmpty) {
      if (_processedIncomingMessageIds.contains(message.id)) {
        return;
      }
      _processedIncomingMessageIds.add(message.id);
      if (_processedIncomingMessageIds.length > 500) {
        _processedIncomingMessageIds.remove(_processedIncomingMessageIds.first);
      }
    }

    unawaited(_upsertIncomingMessageInCache(message));

    final current = state.valueOrNull;
    if (current == null) {
      return;
    }

    final myId = _effectiveCurrentUserId.trim();
    final effectiveSenderId = (message.sender?.id ?? message.senderId).trim();
    final isFromCurrentUser =
        myId.isNotEmpty && effectiveSenderId.isNotEmpty && effectiveSenderId == myId;

    final index = current.conversations.indexWhere(
      (conversation) => conversation.id == message.conversationId,
    );

    if (index == -1) {
      Future<void>.microtask(() async {
        try {
          final repository = _repository();
          final conversation = await repository.fetchConversation(
            message.conversationId,
          );
          final latest = state.valueOrNull;
          if (latest == null ||
              latest.conversations.any(
                (entry) => entry.id == conversation.id,
              )) {
            return;
          }

          final inserted = conversation.copyWith(
            lastMessage: _buildLastMessage(message),
            unreadCount: isFromCurrentUser ? 0 : 1,
            updatedAt: message.createdAt,
          );

          state = AsyncData(
            _copyOverview(
              source: latest,
              conversations: _sortConversations([
                inserted,
                ...latest.conversations,
              ]),
            ),
          );
        } catch (_) {}
      });
      return;
    }

    final activeConversationId = ref.read(activeConversationIdProvider);
    final isAppVisible = ref.read(chatAppVisibilityProvider);
    final isActiveConversation =
        activeConversationId == message.conversationId && isAppVisible;
    final updated = [...current.conversations];
    final existing = updated[index];
    updated[index] = existing.copyWith(
      lastMessage: _buildLastMessage(message),
      unreadCount: isFromCurrentUser || isActiveConversation
          ? 0
          : existing.unreadCount + 1,
      updatedAt: message.createdAt,
    );

    state = AsyncData(
      _copyOverview(
        source: current,
        conversations: _sortConversations(updated),
      ),
    );

    if (isActiveConversation && !isFromCurrentUser) {
      Future<void>.microtask(() async {
        if (_disposed) {
          return;
        }
        _chatSocketService?.markSeen(message.conversationId);
        try {
          await _repository().markConversationSeen(message.conversationId);
        } catch (_) {}
      });
    }
  }

  void _applyMessageUpdated(ChatMessage message) {
    final current = state.valueOrNull;
    if (current == null) {
      return;
    }

    final updated = current.conversations.map((conversation) {
      if (conversation.id != message.conversationId) {
        return conversation;
      }

      final lastMessage = conversation.lastMessage;
      if (lastMessage == null || lastMessage.senderId != message.sender?.id) {
        return conversation;
      }

      final sameTimestamp =
          lastMessage.createdAt == null ||
          lastMessage.createdAt!.isAtSameMomentAs(message.createdAt);

      if (!sameTimestamp) {
        return conversation;
      }

      return conversation.copyWith(lastMessage: _buildLastMessage(message));
    }).toList();

    state = AsyncData(_copyOverview(source: current, conversations: updated));
  }

  void _applyMessageDeleted(String? conversationId) {
    if (conversationId == null) {
      return;
    }
    final current = state.valueOrNull;
    if (current == null) {
      return;
    }

    final updated = current.conversations.map((conversation) {
      if (conversation.id != conversationId ||
          conversation.lastMessage == null) {
        return conversation;
      }
      return conversation.copyWith(
        lastMessage: ChatLastMessage(
          content: 'تم حذف رسالة',
          senderId: conversation.lastMessage!.senderId,
          senderName: conversation.lastMessage!.senderName,
          messageType: 'system',
          createdAt: conversation.lastMessage!.createdAt,
        ),
      );
    }).toList();

    state = AsyncData(_copyOverview(source: current, conversations: updated));
  }

  void updateLastMessageOptimistically(
    String conversationId,
    ChatMessage message,
  ) {
    final current = state.valueOrNull;
    if (current == null) return;

    final index =
        current.conversations.indexWhere((c) => c.id == conversationId);
    if (index == -1) return;

    final updated = [...current.conversations];
    final existing = updated[index];
    final lastMessage = _buildLastMessage(message);

    updated[index] = existing.copyWith(
      lastMessage: lastMessage,
      updatedAt: message.createdAt,
    );

    state = AsyncData(
      _copyOverview(
        source: current,
        conversations: _sortConversations(updated),
      ),
    );
  }

  void applyConfirmedOutboxMessage(
    String conversationId,
    String tempId,
    ChatMessage confirmed,
  ) {
    unawaited(_upsertIncomingMessageInCache(confirmed));

    final current = state.valueOrNull;
    if (current == null) return;

    final index =
        current.conversations.indexWhere((c) => c.id == conversationId);
    if (index == -1) return;

    final updated = [...current.conversations];
    final existing = updated[index];
    if (existing.lastMessage?.id == tempId ||
        existing.lastMessage?.id == confirmed.id) {
      updated[index] = existing.copyWith(
        lastMessage: _buildLastMessage(confirmed),
        updatedAt: confirmed.createdAt,
      );
      state = AsyncData(
        _copyOverview(
          source: current,
          conversations: _sortConversations(updated),
        ),
      );
    }
  }

  void applyFailedOutboxMessage(
    String conversationId,
    String tempId,
    String error,
  ) {
    final current = state.valueOrNull;
    if (current == null) return;

    final index =
        current.conversations.indexWhere((c) => c.id == conversationId);
    if (index == -1) return;

    final updated = [...current.conversations];
    final existing = updated[index];
    if (existing.lastMessage?.id == tempId) {
      updated[index] = existing.copyWith(
        lastMessage: existing.lastMessage?.copyWith(
          status: 'failed',
        ),
      );
      state = AsyncData(
        _copyOverview(
          source: current,
          conversations: _sortConversations(updated),
        ),
      );
    }
  }

  void removePendingOutboxMessage(
    String conversationId,
    String tempId,
  ) {
    final current = state.valueOrNull;
    if (current == null) return;
    final index =
        current.conversations.indexWhere((c) => c.id == conversationId);
    if (index == -1) return;
    final updated = [...current.conversations];
    final existing = updated[index];
    if (existing.lastMessage?.id == tempId) {
      unawaited(refresh());
    }
  }

  void _applySeenUpdate({
    required String? conversationId,
    required String? userId,
    required Set<String> messageIds,
  }) {
    if (messageIds.isEmpty) return;
    final current = state.valueOrNull;
    if (conversationId == null || userId == null) {
      return;
    }

    final myId = _effectiveCurrentUserId;
    final isMe = myId.isNotEmpty && userId.trim() == myId;

    if (isMe) {
      ref
          .read(localNotificationServiceProvider)
          .cancelConversationNotifications(conversationId);
    }
    if (current == null) return;

    final updated = current.conversations.map((conversation) {
      if (conversation.id != conversationId) {
        return conversation;
      }
      var conv = conversation;
      final last = conv.lastMessage;
      if ((!isMe || conv.isSelfChat(myId)) &&
          last != null &&
          messageIds.contains(last.id) &&
          _isMessageFromMe(last, conv)) {
        final updatedSeenBy = [
          ...last.seenBy.where((e) => e.userId.trim() != userId.trim()),
          ChatReceipt(userId: userId.trim(), at: DateTime.now()),
        ];
        conv = conv.copyWith(
          lastMessage: last.copyWith(
            seenBy: updatedSeenBy,
            status: 'read',
          ),
        );
      }
      return conv;
    }).toList();

    state = AsyncData(_copyOverview(source: current, conversations: updated));
  }

  void _applyDeliveredUpdate({
    required String? conversationId,
    required String? userId,
    required Set<String> messageIds,
  }) {
    if (messageIds.isEmpty) return;
    final current = state.valueOrNull;
    if (current == null || conversationId == null || userId == null) {
      return;
    }
    final myId = _effectiveCurrentUserId;
    if (myId.isNotEmpty && userId.trim() == myId) {
      return;
    }

    final updated = current.conversations.map((conversation) {
      if (conversation.id != conversationId) {
        return conversation;
      }
      final last = conversation.lastMessage;
      if (last != null && messageIds.contains(last.id) && _isMessageFromMe(last, conversation)) {
        if (!last.isSeenByAny(myId)) {
          final updatedDelivered = [
            ...last.deliveredTo.where((e) => e.userId.trim() != userId.trim()),
            ChatReceipt(userId: userId.trim(), at: DateTime.now()),
          ];
          return conversation.copyWith(
            lastMessage: last.copyWith(
              deliveredTo: updatedDelivered,
              status: last.status == 'read' ? 'read' : 'delivered',
            ),
          );
        }
      }
      return conversation;
    }).toList();

    state = AsyncData(_copyOverview(source: current, conversations: updated));
  }

  void _applyConversationUpdate(ChatConversation conversation) {
    final current = state.valueOrNull;
    if (current == null) {
      return;
    }

    final updated = [...current.conversations];
    final index = updated.indexWhere((entry) => entry.id == conversation.id);
    if (index == -1) {
      updated.insert(0, conversation);
    } else {
      updated[index] = conversation.copyWith(
        unreadCount: conversation.unreadCount > 0
            ? conversation.unreadCount
            : updated[index].unreadCount,
      );
    }

    final manageable = [...current.manageableConversations];
    if (conversation.type != 'direct') {
      final manageableIndex = manageable.indexWhere(
        (entry) => entry.id == conversation.id,
      );
      if (manageableIndex == -1) {
        manageable.insert(0, conversation);
      } else {
        manageable[manageableIndex] = conversation.copyWith(
          unreadCount: conversation.unreadCount > 0
              ? conversation.unreadCount
              : manageable[manageableIndex].unreadCount,
        );
      }
    }

    state = AsyncData(
      _copyOverview(
        source: current,
        conversations: _sortConversations(updated),
        manageableConversations: _sortConversations(manageable),
      ),
    );
  }

  void _applyUnreadCountUpdate({
    required String? conversationId,
    required int unreadCount,
  }) {
    final current = state.valueOrNull;
    if (conversationId == null) {
      return;
    }

    if (unreadCount <= 0) {
      ref
          .read(localNotificationServiceProvider)
          .cancelConversationNotifications(conversationId);
    }
    if (current == null) return;

    final updated = current.conversations
        .map(
          (conversation) => conversation.id == conversationId
              ? conversation.copyWith(unreadCount: unreadCount)
              : conversation,
        )
        .toList();

    final manageable = current.manageableConversations
        .map(
          (conversation) => conversation.id == conversationId
              ? conversation.copyWith(unreadCount: unreadCount)
              : conversation,
        )
        .toList();

    state = AsyncData(
      _copyOverview(
        source: current,
        conversations: updated,
        manageableConversations: manageable,
      ),
    );
  }

  /// Marks conversations as read from the chat list, without opening them.
  /// The list updates at once; the server is told for each conversation, and
  /// its own unread_count_updated events keep other devices in step.
  Future<int> markConversationsRead(Iterable<String> conversationIds) async {
    final targets = conversationIds.toSet().toList();
    if (targets.isEmpty) return 0;
    for (final id in targets) {
      _applyUnreadCountUpdate(conversationId: id, unreadCount: 0);
    }
    _notifySeenOverSocket(targets);
    final results = await Future.wait(
      targets.map(
        (id) => _repository()
            .markConversationSeen(id)
            .then((_) => true)
            .catchError((_) => false),
      ),
    );
    final failed = results.where((ok) => !ok).length;
    if (failed > 0) {
      // Restore the real counts for whatever the server did not accept.
      unawaited(refresh());
    }
    return targets.length - failed;
  }

  void _notifySeenOverSocket(List<String> ids) {
    final socket = _chatSocketService;
    if (socket == null) return;
    for (final id in ids) {
      socket.markSeen(id);
    }
  }

  void _applyConversationDeleted(String? conversationId) {
    final current = state.valueOrNull;
    if (current == null || conversationId == null || conversationId.isEmpty) {
      return;
    }

    final updated = _copyOverview(
      source: current,
      conversations: current.conversations
          .where((conversation) => conversation.id != conversationId)
          .toList(),
      manageableConversations: current.manageableConversations
          .where((conversation) => conversation.id != conversationId)
          .toList(),
    );
    state = AsyncData(updated);
    unawaited(_repository().cache.removeConversation(conversationId));
  }

  void _applyConversationStateUpdate({
    required String? conversationId,
    required bool isActive,
  }) {
    final current = state.valueOrNull;
    if (current == null || conversationId == null || conversationId.isEmpty) {
      return;
    }

    state = AsyncData(
      _copyOverview(
        source: current,
        conversations: current.conversations
            .map(
              (conversation) => conversation.id == conversationId
                  ? conversation.copyWith(isActive: isActive)
                  : conversation,
            )
            .toList(),
        manageableConversations: current.manageableConversations
            .map(
              (conversation) => conversation.id == conversationId
                  ? conversation.copyWith(isActive: isActive)
                  : conversation,
            )
            .toList(),
      ),
    );
  }

  Future<void> refresh({bool showLoader = false}) async {
    final activeRefresh = _refreshFuture;
    if (activeRefresh != null && !showLoader) {
      return activeRefresh;
    }
    final future = _refreshInternal(showLoader: showLoader);
    _refreshFuture = future;
    try {
      await future;
    } finally {
      if (identical(_refreshFuture, future)) {
        _refreshFuture = null;
      }
    }
  }

  Future<void> _refreshInternal({required bool showLoader}) async {
    if (_disposed) {
      return;
    }
    final previous = state.valueOrNull;
    if (showLoader && previous == null) {
      state = const AsyncLoading();
    }
    final next = await AsyncValue.guard(() => _guardAuth(_loadOverview));
    if (_disposed) {
      return;
    }
    if (next.hasError) {
      if (previous != null) {
        state = AsyncData(previous);
        return;
      }
      final cached = await _repository().cache.loadOverviewData();
      if (cached != null && cached.conversations.isNotEmpty) {
        state = AsyncData(cached);
        return;
      }
      state = const AsyncData(ChatOverviewData(
        conversations: [],
        manageableConversations: [],
        users: [],
        departments: [],
        branches: [],
        roles: [],
      ));
      return;
    }
    state = next;
  }

  Future<ChatConversation> openOrCreateSavedMessages(String currentUserId) async {
    final conversations =
        state.valueOrNull?.conversations ?? const <ChatConversation>[];
    final existing =
        conversations.where((c) => c.isSelfChat(currentUserId)).firstOrNull;
    if (existing != null) {
      return existing;
    }
    return createDirectConversation(currentUserId);
  }

  Future<ChatConversation> createDirectConversation(String userId) async {
    final repository = _repository();
    final conversation = await repository.createDirectConversation(userId);
    _applyConversationUpdate(conversation);
    unawaited(refresh());
    return conversation;
  }

  Future<ChatConversation> createConversation({
    required String type,
    required String name,
    String description = '',
    String? avatarUrl,
    List<String> memberIds = const [],
    List<String> adminIds = const [],
    String? departmentId,
  }) async {
    final repository = _repository();
    final conversation = await repository.createConversation(
      type: type,
      name: name,
      description: description,
      avatarUrl: avatarUrl,
      memberIds: memberIds,
      adminIds: adminIds,
      departmentId: departmentId,
    );
    _applyConversationUpdate(conversation);
    unawaited(refresh());
    return conversation;
  }

  Future<ChatConversation> updateConversationPreferences({
    required String conversationId,
    bool? isMuted,
    DateTime? mutedUntil,
    bool clearMutedUntil = false,
    bool? isArchived,
    bool? isPinned,
    bool? isFavorite,
  }) async {
    final repository = _repository();
    final conversation = await repository.updateConversationPreferences(
      conversationId: conversationId,
      isMuted: isMuted,
      mutedUntil: mutedUntil,
      clearMutedUntil: clearMutedUntil,
      isArchived: isArchived,
      isPinned: isPinned,
      isFavorite: isFavorite,
    );
    _applyConversationUpdate(conversation);
    return conversation;
  }

  Future<ChatConversation> setGroupPinnedMessage({
    required String conversationId,
    required String content,
    String? messageId,
  }) async {
    final conversation = await _repository().setGroupPinnedMessage(
      conversationId: conversationId,
      content: content,
      messageId: messageId,
    );
    _applyConversationUpdate(conversation);
    return conversation;
  }

  Future<ChatConversation> clearGroupPinnedMessage({
    required String conversationId,
  }) async {
    final conversation = await _repository().clearGroupPinnedMessage(
      conversationId: conversationId,
    );
    _applyConversationUpdate(conversation);
    return conversation;
  }

  Future<void> leaveConversation(String conversationId) async {
    await _guardAuth(() => _repository().leaveConversation(conversationId));
    await refresh();
  }

  Future<void> deleteConversation(
    String conversationId, {
    bool deleteForEveryone = false,
  }) async {
    _applyConversationDeleted(conversationId);
    try {
      await _guardAuth(
        () => _repository().deleteConversation(
          conversationId,
          deleteForEveryone: deleteForEveryone,
        ),
      );
    } catch (error) {
      final isNotFound =
          error is ApiException &&
          error.statusCode == 404 &&
          !deleteForEveryone;
      if (!isNotFound) {
        await refresh();
        rethrow;
      }
    }
  }

  Future<void> clearConversationMessages(String conversationId) async {
    try {
      final updated = await _guardAuth(
        () => _repository().clearConversationMessages(conversationId),
      );
      if (updated != null) {
        _applyConversationUpdate(updated);
      } else {
        await refresh();
      }
    } catch (_) {
      await refresh();
      rethrow;
    }
  }

  Future<List<ChatAuditLog>> fetchAuditLogs({
    String? departmentId,
    int limit = 100,
  }) {
    final repository = _repository();
    return repository.fetchAuditLogs(departmentId: departmentId, limit: limit);
  }

  Future<List<ChatSystemError>> fetchSystemErrors({
    int limit = 100,
    int? statusCode,
  }) {
    final repository = _repository();
    return repository.fetchSystemErrors(limit: limit, statusCode: statusCode);
  }

  Future<void> createDepartment({
    required String name,
    required String code,
    String description = '',
    List<String> managers = const [],
  }) async {
    final repository = _repository();
    await repository.createDepartment(
      name: name,
      code: code,
      description: description,
      managers: managers,
    );
    await refresh();
  }

  Future<void> updateDepartment({
    required String departmentId,
    required String name,
    required String code,
    String description = '',
    List<String> managers = const [],
  }) async {
    final repository = _repository();
    await repository.updateDepartment(
      departmentId: departmentId,
      name: name,
      code: code,
      description: description,
      managers: managers,
    );
    await refresh();
  }

  Future<void> deleteDepartment(String departmentId) async {
    final repository = _repository();
    await repository.deleteDepartment(departmentId);
    await refresh();
  }

  Future<void> createBranch({
    required String name,
    required String code,
    String description = '',
  }) async {
    final repository = _repository();
    await repository.createBranch(
      name: name,
      code: code,
      description: description,
    );
    await refresh();
  }

  Future<void> updateBranch({
    required String branchId,
    required String name,
    required String code,
    String description = '',
  }) async {
    final repository = _repository();
    await repository.updateBranch(
      branchId: branchId,
      name: name,
      code: code,
      description: description,
    );
    await refresh();
  }

  Future<void> deleteBranch(String branchId) async {
    final repository = _repository();
    await repository.deleteBranch(branchId);
    await refresh();
  }

  Future<void> updateRole({
    required String roleId,
    required ChatPermissionSet permissions,
  }) async {
    final repository = _repository();
    await repository.updateRolePermissions(
      roleId: roleId,
      permissions: permissions,
    );
    await refresh();
  }

  Future<void> updateManagedConversation({
    required String conversationId,
    String? name,
    String? description,
    List<String>? memberIds,
    List<String>? adminIds,
    bool? isArchived,
    bool? isActive,
  }) async {
    final repository = _repository();
    await repository.updateManagedConversation(
      conversationId: conversationId,
      name: name,
      description: description,
      memberIds: memberIds,
      adminIds: adminIds,
      isArchived: isArchived,
      isActive: isActive,
    );
    await refresh();
  }

  Future<void> deleteManagedConversation(String conversationId) async {
    final repository = _repository();
    await repository.deleteManagedConversation(conversationId);
    await refresh();
  }

Future<ChatConversation> uploadConversationAvatar({
    required String conversationId,
    String? filePath,
    Uint8List? fileBytes,
    String? fileName,
  }) async {
    final conversation = await _repository().uploadConversationAvatar(
      conversationId: conversationId,
      filePath: filePath,
      fileBytes: fileBytes,
      fileName: fileName,
    );
    _applyConversationUpdate(conversation);
    return conversation;
  }

  Future<ChatConversation> removeConversationAvatar({
    required String conversationId,
  }) async {
    final conversation = await _repository().removeConversationAvatar(
      conversationId,
    );
    _applyConversationUpdate(conversation);
    return conversation;
  }

  Future<ChatConversation> updateGroupInfo({
    required String conversationId,
    String? name,
    String? description,
  }) async {
    final conversation = await _repository().updateManagedConversation(
      conversationId: conversationId,
      name: name,
      description: description,
    );
    _applyConversationUpdate(conversation);
    return conversation;
  }

  Future<ChatConversation> addGroupMembers({
    required String conversationId,
    required List<String> userIds,
  }) async {
    final conversation = await _repository().addGroupMembers(
      conversationId: conversationId,
      userIds: userIds,
    );
    _applyConversationUpdate(conversation);
    return conversation;
  }

  Future<ChatConversation> removeGroupMember({
    required String conversationId,
    required String userId,
  }) async {
    final conversation = await _repository().removeGroupMember(
      conversationId: conversationId,
      userId: userId,
    );
    _applyConversationUpdate(conversation);
    return conversation;
  }

  Future<ChatConversation> promoteGroupAdmin({
    required String conversationId,
    required String userId,
  }) async {
    final conversation = await _repository().promoteGroupAdmin(
      conversationId: conversationId,
      userId: userId,
    );
    _applyConversationUpdate(conversation);
    return conversation;
  }

  Future<ChatConversation> demoteGroupAdmin({
    required String conversationId,
    required String userId,
  }) async {
    final conversation = await _repository().demoteGroupAdmin(
      conversationId: conversationId,
      userId: userId,
    );
    _applyConversationUpdate(conversation);
    return conversation;
  }

  Future<ChatConversation> blockGroupMember({
    required String conversationId,
    required String userId,
  }) async {
    final conversation = await _repository().blockGroupMember(
      conversationId: conversationId,
      userId: userId,
    );
    _applyConversationUpdate(conversation);
    return conversation;
  }

  Future<ChatConversation> unblockGroupMember({
    required String conversationId,
    required String userId,
  }) async {
    final conversation = await _repository().unblockGroupMember(
      conversationId: conversationId,
      userId: userId,
    );
    _applyConversationUpdate(conversation);
    return conversation;
  }
}

class ConversationMessagesController
    extends AutoDisposeFamilyAsyncNotifier<ConversationMessagesState, String> {
  StreamSubscription<ChatSocketEvent>? _eventsSubscription;
  ChatSocketService? _socketService;
  ChatRepository? _chatRepository;
  bool _isRefreshing = false;
  bool _disposed = false;
  bool _isInitialBuildFetchingNetwork = false;
  ChatRepository _repository() =>
      _chatRepository ?? ref.read(chatRepositoryProvider);

  bool _isUnauthorized(Object error) {
    if (error is ApiException && error.isUnauthorized) return true;
    if (error is DioException) {
      if (error.response?.statusCode == 401) return true;
      if (error.error is ApiException && (error.error as ApiException).isUnauthorized) return true;
    }
    return false;
  }

  Future<T> _guardAuth<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (error, stackTrace) {
      if (_isUnauthorized(error)) {
        Future<void>.microtask(
          () => ref.read(authControllerProvider.notifier).logoutIfSessionGone(),
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  @override
  Future<ConversationMessagesState> build(String arg) async {
    final authUser = ref.watch(currentUserProvider);
    if (authUser == null) {
      return const ConversationMessagesState(
        messages: [],
        nextCursor: null,
        hasMore: false,
        isLoadingMore: false,
      );
    }
    unawaited(ref.read(chatSocketConnectionProvider.future));
    _socketService = ref.read(chatSocketServiceProvider);
    _chatRepository = ref.read(chatRepositoryProvider);
    _disposed = false;
    _socketService?.joinConversation(arg);
    _listenToSocket(arg);
    ref.onDispose(() {
      _disposed = true;
      if (_messagesCacheDebounceTimer?.isActive ?? false) {
        _messagesCacheDebounceTimer?.cancel();
        final current = state.valueOrNull;
        if (current != null) {
          _saveStateToCache(current);
        }
      }
      _eventsSubscription?.cancel();
      _socketService?.leaveConversation(arg);
    });

    final cached = await _repository().getCachedMessages(arg);
    if (cached != null) {
      Future.microtask(() => refresh());
      return ConversationMessagesState.initial(
        _dedupePage(_markPendingAsFailed(cached)),
      );
    }

    _isInitialBuildFetchingNetwork = true;
    try {
      final page = await _guardAuth(() => _repository().fetchMessages(arg));
      return ConversationMessagesState.initial(_dedupePage(page));
    } catch (_) {
      return const ConversationMessagesState(
        messages: [],
        nextCursor: null,
        hasMore: false,
        isLoadingMore: false,
      );
    } finally {
      _isInitialBuildFetchingNetwork = false;
    }
  }

  void _listenToSocket(String conversationId) {
    _eventsSubscription?.cancel();
    final socketService = _socketService;
    if (socketService == null) {
      return;
    }

    _eventsSubscription = socketService.events.listen((event) {
      final current = state.valueOrNull;
      if (current == null) {
        return;
      }

      if (event.type == 'receive_message') {
        try {
          final message = ChatMessage.fromJson(event.payload);
          if (message.conversationId == conversationId) {
            final current = state.valueOrNull;
            if (current != null) {
              _setStateAndCache(
                current.copyWith(
                  messages: _upsertMessage(current.messages, message),
                ),
              );
            } else {
              unawaited(refresh());
            }
          }
        } catch (_) {}
        return;
      }

      if (event.type == 'message_updated') {
        final message = ChatMessage.fromJson(event.payload);
        if (message.conversationId == conversationId) {
          _setStateAndCache(
            current.copyWith(
              messages: _upsertMessage(current.messages, message),
            ),
          );
        }
        return;
      }

      if (event.type == 'message_deleted' &&
          event.payload['conversationId']?.toString() == conversationId) {
        final messageId = event.payload['messageId']?.toString();
        if (messageId != null) {
          _setStateAndCache(
            current.copyWith(
              messages: event.payload['scope'] == 'self'
                  ? current.messages.where((message) => message.id != messageId).toList()
                  : _markMessageDeleted(current.messages, messageId),
            ),
          );
        }
        return;
      }

      if (event.type == 'socket_connected') {
        if (state.isLoading && state.valueOrNull == null) {
          return;
        }
        Future<void>.microtask(() async {
          if (_disposed) {
            return;
          }
          await refresh();
        });
        return;
      }

      if (event.type == 'message_seen' &&
          event.payload['conversationId']?.toString() == conversationId) {
        final messageIds = event.receiptMessageIds;
        final userId = event.payload['userId']?.toString();
        if (userId == null || messageIds.isEmpty) {
          return;
        }

        var matchedAny = false;
        final updatedMessages = current.messages.map((message) {
          final isNotSender =
              (message.sender?.id ?? message.senderId).trim() != userId.trim();
          final shouldMark = isNotSender && messageIds.contains(message.id);
          if (!shouldMark) {
            return message;
          }
          matchedAny = true;
          final alreadySeen = message.seenBy.any(
            (entry) => entry.userId.trim() == userId.trim(),
          );
          if (alreadySeen) {
            return message;
          }
          return message.copyWith(
            seenBy: [
              ...message.seenBy,
              ChatReceipt(userId: userId.trim(), at: DateTime.now()),
            ],
          );
        }).toList();

        _setStateAndCache(current.copyWith(messages: updatedMessages));

        if (!matchedAny && messageIds.isNotEmpty) {
          Future<void>.microtask(() async {
            if (_disposed) {
              return;
            }
            await refresh();
          });
        }
        return;
      }

      if (event.type == 'message_delivered' &&
          event.payload['conversationId']?.toString() == conversationId) {
        final userId = event.payload['userId']?.toString();
        final affectedIds = event.receiptMessageIds;
        if (userId == null || affectedIds.isEmpty) {
          return;
        }

        final updatedMessages = current.messages.map((message) {
          final isNotSender =
              (message.sender?.id ?? message.senderId).trim() != userId.trim();
          final shouldMark = isNotSender && affectedIds.contains(message.id);
          if (!shouldMark) {
            return message;
          }
          final alreadyDelivered = message.deliveredTo.any(
            (entry) => entry.userId.trim() == userId.trim(),
          );
          if (alreadyDelivered) {
            return message;
          }
          return message.copyWith(
            deliveredTo: [
              ...message.deliveredTo,
              ChatReceipt(userId: userId.trim(), at: DateTime.now()),
            ],
          );
        }).toList();

        _setStateAndCache(current.copyWith(messages: updatedMessages));
        return;
      }
    });
  }

  List<ChatMessage> _upsertMessage(
    List<ChatMessage> source,
    ChatMessage message,
  ) {
    return _sortAndDedupeMessages([...source, message]);
  }

  List<ChatMessage> _sortAndDedupeMessages(Iterable<ChatMessage> source) {
    return sortAndDedupeChatMessages(source);
  }

  /// Converts cached messages whose status is `pending` to `failed`.
  /// A pending message in cache means the app was killed before the server
  /// acknowledged it — it will never auto-confirm, so treat it as failed.
  ChatMessagesPage _markPendingAsFailed(ChatMessagesPage page) {
    final outbox = ref.read(chatOutboxServiceProvider);
    final fixed = page.messages.map((m) {
      if (!m.id.startsWith('temp_')) {
        if (m.metadata != null &&
            (m.metadata!.containsKey('status') ||
                m.metadata!.containsKey('error'))) {
          final updated = Map<String, dynamic>.from(m.metadata!);
          updated.remove('status');
          updated.remove('error');
          return m.copyWith(metadata: updated.isEmpty ? null : updated);
        }
        return m;
      }
      final msgStatus = m.metadata?['status']?.toString();
      if (msgStatus == 'pending') {
        final clientMessageId = m.metadata?['clientMessageId']?.toString() ??
            (m.id.startsWith('temp_') ? m.id.substring(5) : m.id);
        if (outbox.isPending(clientMessageId)) {
          return m;
        }
        final updated = Map<String, dynamic>.from(m.metadata ?? {});
        updated['status'] = 'failed';
        return m.copyWith(metadata: updated);
      }
      return m;
    }).toList();
    return ChatMessagesPage(
      messages: fixed,
      nextCursor: page.nextCursor,
      hasMore: page.hasMore,
      limit: page.limit,
    );
  }

  ChatMessagesPage _dedupePage(ChatMessagesPage page) {
    return ChatMessagesPage(
      messages: _sortAndDedupeMessages(page.messages),
      nextCursor: page.nextCursor,
      hasMore: page.hasMore,
      limit: page.limit,
    );
  }

  List<ChatMessage> _markMessageDeleted(
    List<ChatMessage> source,
    String messageId,
  ) {
    return source
        .map(
          (message) => message.id == messageId
              ? message.copyWith(
                  content: '',
                  fileUrl: '',
                  fileName: null,
                  isDeleted: true,
                  metadata: {...?message.metadata, 'deletedLocally': true},
                  updatedAt: DateTime.now(),
                )
              : message,
        )
        .toList();
  }

  ChatMessage _toggleReactionLocally(
    ChatMessage message, {
    required String emoji,
    required String userId,
  }) {
    final metadata = Map<String, dynamic>.from(message.metadata ?? const {});
    final rawReactions = metadata['reactions'];
    final reactions = rawReactions is Map
        ? Map<String, dynamic>.from(rawReactions)
        : <String, dynamic>{};
    final existing = (reactions[emoji] as List<dynamic>? ?? const [])
        .map((entry) => entry.toString())
        .toSet();

    if (existing.contains(userId)) {
      existing.remove(userId);
    } else {
      existing.add(userId);
    }

    if (existing.isEmpty) {
      reactions.remove(emoji);
    } else {
      reactions[emoji] = existing.toList();
    }

    metadata['reactions'] = reactions;
    return message.copyWith(metadata: metadata, updatedAt: DateTime.now());
  }

  ChatMessage _toggleFavoriteLocally(
    ChatMessage message, {
    required String userId,
  }) {
    final metadata = Map<String, dynamic>.from(message.metadata ?? const {});
    final existing = (metadata['favoriteBy'] as List<dynamic>? ?? const [])
        .map((entry) => entry.toString())
        .toSet();
    if (existing.contains(userId)) {
      existing.remove(userId);
    } else {
      existing.add(userId);
    }
    metadata['favoriteBy'] = existing.toList();
    return message.copyWith(metadata: metadata, updatedAt: DateTime.now());
  }

  Future<void> refresh() async {
    if (_isRefreshing || _disposed || _isInitialBuildFetchingNetwork) {
      return;
    }
    _isRefreshing = true;
    try {
      final page = await _guardAuth(() => _repository().fetchMessages(arg));
      if (_disposed) {
        return;
      }
      final current = state.valueOrNull;
      if (current != null && current.messages.isNotEmpty) {
        final pageMap = {for (final m in page.messages) m.id: m};
        final olderMessages = current.messages
            .where((m) => !pageMap.containsKey(m.id))
            .toList();
        final mergedMessages = <ChatMessage>[...olderMessages, ...page.messages];
        _setStateAndCache(
          current.copyWith(
            messages: _sortAndDedupeMessages(mergedMessages),
            hasMore: current.hasMore || page.hasMore,
            nextCursor: current.nextCursor ?? page.nextCursor,
          ),
        );
      } else {
        _setStateAndCache(ConversationMessagesState.initial(_dedupePage(page)));
      }
    } catch (_) {
      if (_disposed) {
        return;
      }
      final current = state.valueOrNull;
      if (current != null) {
        state = AsyncData(current);
      }
    } finally {
      _isRefreshing = false;
    }
  }

  Future<void> loadMore() async {
    final current = state.valueOrNull;
    if (current == null || !current.hasMore || current.isLoadingMore) {
      return;
    }

    state = AsyncData(current.copyWith(isLoadingMore: true));
    try {
      final page = await _guardAuth(
        () => _repository().fetchMessages(arg, cursor: current.nextCursor),
      );
      final merged = _sortAndDedupeMessages([
        ...page.messages,
        ...current.messages,
      ]);
      _setStateAndCache(
        current.copyWith(
          messages: merged,
          nextCursor: page.nextCursor,
          hasMore: page.hasMore,
          isLoadingMore: false,
        ),
      );
    } catch (error, stackTrace) {
      final current = state.valueOrNull;
      if (current != null) {
        state = AsyncData(current.copyWith(isLoadingMore: false));
      } else {
        state = AsyncError(error, stackTrace);
      }
    }
  }

  Future<void> hydrateMessages(List<ChatMessage> messages) async {
    if (messages.isEmpty) {
      return;
    }

    final current =
        state.valueOrNull ??
        const ConversationMessagesState(
          messages: [],
          nextCursor: null,
          hasMore: false,
          isLoadingMore: false,
        );

    var merged = current.messages;
    for (final message in messages) {
      merged = _upsertMessage(merged, message);
    }

    _setStateAndCache(current.copyWith(messages: merged));
  }

  Future<void> sendText(
    String content, {
    String? replyToMessageId,
    Map<String, dynamic>? metadata,
    bool isSilent = false,
    DateTime? scheduledFor,
  }) async {
    return sendMessage(
      content: content,
      replyToMessageId: replyToMessageId,
      metadata: metadata,
      messageType: 'text',
      isSilent: isSilent,
      scheduledFor: scheduledFor,
    );
  }

  Future<void> sendMessage({
    required String content,
    String? messageType,
    String? fileUrl,
    String? replyToMessageId,
    Map<String, dynamic>? metadata,
    bool isSilent = false,
    DateTime? scheduledFor,
    String? clientMessageId,
  }) async {
    final keepAliveLink = ref.keepAlive();
    try {
      _socketService?.markActivity();
      final stableClientMessageId = clientMessageId ?? const Uuid().v4();

      final cleanMetadata = Map<String, dynamic>.from(metadata ?? {});
      cleanMetadata.remove('status');
      cleanMetadata.remove('error');

      final effectiveMetadata = <String, dynamic>{
        ...cleanMetadata,
        'clientMessageId': stableClientMessageId,
      };

      if (scheduledFor != null) {
        await _guardAuth(
          () => _repository().sendTextMessage(
            conversationId: arg,
            content: content,
            clientMessageId: stableClientMessageId,
            replyToMessageId: replyToMessageId,
            metadata: effectiveMetadata,
            messageType: messageType,
            fileUrl: fileUrl,
            isSilent: isSilent,
            isScheduled: true,
            scheduledFor: scheduledFor,
          ),
        );
        return;
      }

      if (state.valueOrNull == null) {
        try {
          await future;
        } catch (_) {}
      }

      final current =
          state.valueOrNull ??
          const ConversationMessagesState(
            messages: [],
            nextCursor: null,
            hasMore: false,
            isLoadingMore: false,
          );

      final authUser = ref.read(authControllerProvider).valueOrNull;
      final currentUserId = authUser?.id ?? '';
      final tempCreatedAt = DateTime.now();

      final tempMessage = ChatMessage(
        id: 'temp_$stableClientMessageId',
        conversationId: arg,
        senderId: currentUserId,
        sender: authUser != null
            ? ChatDirectoryUser(
                id: authUser.id,
                username: authUser.username,
                fullName: authUser.fullName,
                jobTitle: authUser.jobTitle,
                role: authUser.role,
                departmentId: authUser.departmentId,
                departmentIds: authUser.allDepartmentIds,
                branchId: authUser.branchId,
                branchCode: authUser.branchCode,
                isOnline: authUser.isOnline,
                presenceStatus: authUser.presenceStatus,
                isActive: authUser.isActive,
                avatarUrl: authUser.avatarUrl,
                lastSeen: authUser.lastSeen,
                lastActiveAt: authUser.lastActiveAt,
              )
            : null,
        content: content,
        messageType: messageType ?? 'text',
        fileUrl: fileUrl,
        fileName: null,
        fileSize: null,
        mimeType: null,
        replyToMessageId: replyToMessageId,
        isDeleted: false,
        metadata: {
          ...effectiveMetadata,
          'status': 'pending',
        },
        createdAt: tempCreatedAt,
        updatedAt: tempCreatedAt,
        seenBy: const [],
        deliveredTo: const [],
      );

      // Optimistic insert: appears immediately at index 0 in descending order
      _setStateAndCache(
        current.copyWith(
          messages: _upsertMessage(current.messages, tempMessage),
        ),
      );

      // Update conversation item on main screen with clock icon!
      try {
        ref
            .read(chatOverviewControllerProvider.notifier)
            .updateLastMessageOptimistically(arg, tempMessage);
      } catch (_) {}

      // Enqueue in Outbox
      final outboxItem = ChatOutboxItem(
        clientMessageId: stableClientMessageId,
        conversationId: arg,
        content: content,
        messageType: messageType ?? 'text',
        replyToMessageId: replyToMessageId,
        metadata: effectiveMetadata,
        createdAt: tempCreatedAt,
      );
      try {
        await ref.read(chatOutboxServiceProvider).enqueue(outboxItem);
      } catch (_) {}

      try {
        final result = await _guardAuth(
          () => _repository().sendTextMessage(
            conversationId: arg,
            content: content,
            clientMessageId: stableClientMessageId,
            replyToMessageId: replyToMessageId,
            metadata: effectiveMetadata,
            messageType: messageType,
            fileUrl: fileUrl,
            isSilent: isSilent,
            isScheduled: false,
            scheduledFor: null,
          ),
        );

        try {
          await ref.read(chatOutboxServiceProvider).remove(stableClientMessageId);
        } catch (_) {}

        final confirmedMetadata = Map<String, dynamic>.from(
          result.message.metadata ?? const {},
        );
        confirmedMetadata['clientMessageId'] = stableClientMessageId;
        confirmedMetadata.remove('status');
        confirmedMetadata.remove('error');

        final confirmedMessage = result.message.copyWith(
          metadata: confirmedMetadata.isEmpty ? null : confirmedMetadata,
        );

        final latest = state.valueOrNull ?? current;
        final withoutTemp =
            latest.messages.where((m) => m.id != tempMessage.id).toList();
        _setStateAndCache(
          latest.copyWith(
            messages: _upsertMessage(withoutTemp, confirmedMessage),
          ),
          immediate: true,
        );

        try {
          ref
              .read(chatOverviewControllerProvider.notifier)
              .applyConfirmedOutboxMessage(arg, tempMessage.id, confirmedMessage);
        } catch (_) {}
      } catch (error) {
        if (_isNetworkError(error)) {
          // Offline / network failure: WhatsApp-style, message stays pending in chat with clock icon!
          debugPrint(
              '[Chat] Message queued in outbox while offline: $stableClientMessageId');
          return;
        }

        try {
          await ref.read(chatOutboxServiceProvider).remove(stableClientMessageId);
        } catch (_) {}

        final failedMessage = tempMessage.copyWith(
          metadata: {
            ...effectiveMetadata,
            'status': 'failed',
            'error': error.toString(),
          },
        );
        final latest = state.valueOrNull ?? current;
        _setStateAndCache(
          latest.copyWith(
            messages: _upsertMessage(latest.messages, failedMessage),
          ),
        );
        try {
          ref
              .read(chatOverviewControllerProvider.notifier)
              .applyFailedOutboxMessage(arg, tempMessage.id, error.toString());
        } catch (_) {}
        rethrow;
      }
    } finally {
      keepAliveLink.close();
    }
  }

  final _retriesInProgress = <String>{};

  Future<void> retryMessage(ChatMessage message) async {
    final failed = state.valueOrNull?.messages
        .where((item) => item.id == message.id && item.isFailed)
        .firstOrNull;
    if (failed == null || !_retriesInProgress.add(failed.id)) return;

    final clientMessageId = failed.metadata?['clientMessageId']?.toString() ??
        failed.id.substring(5);
    final metadata = Map<String, dynamic>.from(failed.metadata ?? {})
      ..remove('status')
      ..remove('error')
      ..remove('progress');
    final localPath = failed.metadata?['localPath']?.toString();

    try {
      if (localPath != null && localPath.isNotEmpty) {
        await sendFile(
          localPath,
          customFileName: failed.fileName,
          content: failed.content.isEmpty ? null : failed.content,
          replyToMessageId: failed.replyToMessageId,
          metadata: metadata,
          clientMessageId: clientMessageId,
        );
        return;
      }
      if ((failed.fileName?.isNotEmpty ?? false) &&
          (failed.fileUrl?.isEmpty ?? true)) {
        return;
      }

      await sendMessage(
        content: failed.content,
        replyToMessageId: failed.replyToMessageId,
        messageType: failed.messageType,
        fileUrl: failed.fileUrl,
        metadata: metadata,
        clientMessageId: clientMessageId,
      );
    } finally {
      _retriesInProgress.remove(failed.id);
    }
  }

  Future<void> sendFile(
    String filePath, {
    String? content,
    String? replyToMessageId,
    String? customFileName,
    Map<String, dynamic>? metadata,
    String? clientMessageId,
    CancelToken? cancelToken,
    void Function(int sent, int total)? onProgress,
  }) async {
    final keepAliveLink = ref.keepAlive();
    try {
      _socketService?.markActivity();
      final stableClientMessageId = clientMessageId ?? const Uuid().v4();
      final tempCreatedAt = DateTime.now();
      final fileName = chatAttachmentBaseName(customFileName) ??
          chatAttachmentBaseName(filePath) ??
          'ملف مرفق';
      final ext = p.extension(filePath).toLowerCase();
      final isAudio = metadata?['voiceNote'] == true ||
          ext == '.m4a' ||
          ext == '.aac' ||
          ext == '.mp3' ||
          ext == '.wav' ||
          ext == '.ogg';
      final isImage = ext == '.jpg' ||
          ext == '.jpeg' ||
          ext == '.png' ||
          ext == '.webp' ||
          ext == '.gif';
      final isPdf = ext == '.pdf';
      final messageType = isAudio
          ? 'audio'
          : (isImage ? 'image' : (isPdf ? 'pdf' : 'file'));

      final cleanMetadata = Map<String, dynamic>.from(metadata ?? {});
      cleanMetadata.remove('status');
      cleanMetadata.remove('error');

      final effectiveMetadata = <String, dynamic>{
        ...cleanMetadata,
        'clientMessageId': stableClientMessageId,
        'localPath': filePath,
      };

      if (state.valueOrNull == null) {
        try {
          await future;
        } catch (_) {}
      }

      final authUser = ref.read(authControllerProvider).valueOrNull;
      final currentUserId = authUser?.id ?? '';
      final fileObj = File(filePath);
      final fileSize = fileObj.existsSync() ? fileObj.lengthSync() : null;

      final tempMessage = ChatMessage(
        id: 'temp_$stableClientMessageId',
        conversationId: arg,
        senderId: currentUserId,
        sender: authUser != null
            ? ChatDirectoryUser(
                id: authUser.id,
                username: authUser.username,
                fullName: authUser.fullName,
                jobTitle: authUser.jobTitle,
                role: authUser.role,
                departmentId: authUser.departmentId,
                departmentIds: authUser.allDepartmentIds,
                branchId: authUser.branchId,
                branchCode: authUser.branchCode,
                isOnline: authUser.isOnline,
                presenceStatus: authUser.presenceStatus,
                isActive: authUser.isActive,
                avatarUrl: authUser.avatarUrl,
                lastSeen: authUser.lastSeen,
                lastActiveAt: authUser.lastActiveAt,
              )
            : null,
        content: content ?? '',
        messageType: messageType,
        fileUrl: null,
        fileName: fileName,
        fileSize: fileSize,
        mimeType: null,
        replyToMessageId: replyToMessageId,
        isDeleted: false,
        metadata: {
          ...effectiveMetadata,
          'status': 'pending',
        },
        createdAt: tempCreatedAt,
        updatedAt: tempCreatedAt,
        seenBy: const [],
        deliveredTo: const [],
      );

      final current = state.valueOrNull ??
          const ConversationMessagesState(
            messages: [],
            nextCursor: null,
            hasMore: false,
            isLoadingMore: false,
          );

      // Optimistic insert: appears immediately in chat with clock icon!
      _setStateAndCache(
        current.copyWith(
          messages: _upsertMessage(current.messages, tempMessage),
        ),
      );

      // Update conversation item on main screen with clock icon!
      try {
        ref
            .read(chatOverviewControllerProvider.notifier)
            .updateLastMessageOptimistically(arg, tempMessage);
      } catch (_) {}

      // Enqueue in Outbox
      final outboxItem = ChatOutboxItem(
        clientMessageId: stableClientMessageId,
        conversationId: arg,
        content: content ?? '',
        messageType: messageType,
        filePath: filePath,
        customFileName: fileName,
        replyToMessageId: replyToMessageId,
        metadata: effectiveMetadata,
        createdAt: tempCreatedAt,
      );
      try {
        await ref.read(chatOutboxServiceProvider).enqueue(outboxItem);
      } catch (_) {}

      try {
        final result = await _guardAuth(
          () => _repository().sendFileMessage(
            conversationId: arg,
            filePath: filePath,
            content: content,
            replyToMessageId: replyToMessageId,
            customFileName: customFileName,
            metadata: effectiveMetadata,
            cancelToken: cancelToken,
            onProgress: onProgress,
          ),
        );

        try {
          await ref.read(chatOutboxServiceProvider).remove(stableClientMessageId);
        } catch (_) {}

        final confirmedMetadata = Map<String, dynamic>.from(
          result.message.metadata ?? const {},
        );
        confirmedMetadata['clientMessageId'] = stableClientMessageId;
        confirmedMetadata['localPath'] = filePath;
        confirmedMetadata.remove('status');
        confirmedMetadata.remove('error');

        final confirmedMessage = result.message.copyWith(
          metadata: confirmedMetadata.isEmpty ? null : confirmedMetadata,
        );

        final latest = state.valueOrNull ?? current;
        final withoutTemp =
            latest.messages.where((m) => m.id != tempMessage.id).toList();
        _setStateAndCache(
          latest.copyWith(
            messages: _upsertMessage(withoutTemp, confirmedMessage),
          ),
          immediate: true,
        );

        try {
          ref
              .read(chatOverviewControllerProvider.notifier)
              .applyConfirmedOutboxMessage(
                  arg, tempMessage.id, confirmedMessage);
        } catch (_) {}
      } catch (error) {
        final isCancelled = (cancelToken?.isCancelled ?? false) ||
            (error is DioException && error.type == DioExceptionType.cancel) ||
            error.toString().contains('إلغاء') ||
            error.toString().toLowerCase().contains('cancel');
        if (isCancelled) {
          try {
            await ref.read(chatOutboxServiceProvider).remove(stableClientMessageId);
          } catch (_) {}
          final latest = state.valueOrNull ?? current;
          final withoutTemp =
              latest.messages.where((m) => m.id != tempMessage.id).toList();
          _setStateAndCache(
            latest.copyWith(messages: withoutTemp),
            immediate: true,
          );
          try {
            ref
                .read(chatOverviewControllerProvider.notifier)
                .removePendingOutboxMessage(arg, tempMessage.id);
          } catch (_) {}
          debugPrint('[Chat] File upload cancelled by user: $fileName');
          return;
        }

        if (_isNetworkError(error)) {
          // Offline / network failure: WhatsApp-style, message stays pending in chat with clock icon!
          debugPrint(
              '[Chat] File queued in outbox while offline: $stableClientMessageId');
          return;
        }

        try {
          await ref.read(chatOutboxServiceProvider).remove(stableClientMessageId);
        } catch (_) {}

        final failedMessage = tempMessage.copyWith(
          metadata: {
            ...effectiveMetadata,
            'status': 'failed',
            'error': error.toString(),
          },
        );
        final latest = state.valueOrNull ?? current;
        _setStateAndCache(
          latest.copyWith(
            messages: _upsertMessage(latest.messages, failedMessage),
          ),
        );
        try {
          ref
              .read(chatOverviewControllerProvider.notifier)
              .applyFailedOutboxMessage(arg, tempMessage.id, error.toString());
        } catch (_) {}
        rethrow;
      }
    } finally {
      keepAliveLink.close();
    }
  }

  void applyConfirmedOutboxMessage(String tempId, ChatMessage confirmed) {
    final current = state.valueOrNull;
    if (current == null) return;
    final updated = current.messages.where((m) => m.id != tempId).toList();
    _setStateAndCache(
      current.copyWith(
        messages: _upsertMessage(updated, confirmed),
      ),
      immediate: true,
    );
  }

  void applyFailedOutboxMessage(String tempId, String error) {
    final current = state.valueOrNull;
    if (current == null) return;
    final updated = current.messages.map((m) {
      if (m.id == tempId) {
        return m.copyWith(
          metadata: {
            ...?m.metadata,
            'status': 'failed',
            'error': error,
          },
        );
      }
      return m;
    }).toList();
    _setStateAndCache(
      current.copyWith(messages: updated),
      immediate: true,
    );
  }

  void cancelPendingUpload(String clientMessageId) {
    final tempId = clientMessageId.startsWith('temp_')
        ? clientMessageId
        : 'temp_$clientMessageId';
    final pureClientMsgId = clientMessageId.startsWith('temp_')
        ? clientMessageId.substring(5)
        : clientMessageId;

    final cur = state.valueOrNull;
    if (cur != null) {
      final updatedList = cur.messages
          .where((m) =>
              m.id != tempId &&
              m.metadata?['clientMessageId'] != pureClientMsgId)
          .toList();
      _setStateAndCache(
        cur.copyWith(messages: updatedList),
        immediate: true,
      );
    }
    unawaited(ref.read(chatOutboxServiceProvider).remove(pureClientMsgId));
    try {
      ref
          .read(chatOverviewControllerProvider.notifier)
          .removePendingOutboxMessage(arg, tempId);
    } catch (_) {}
  }

  bool _isNetworkError(Object error) => isNetworkOrOfflineError(error);

  Future<void> editMessage({
    required String messageId,
    required String content,
  }) async {
    final updated = await _guardAuth(
      () => _repository().editMessage(messageId: messageId, content: content),
    );
    final current = state.valueOrNull;
    if (current == null) {
      return;
    }
    _setStateAndCache(
      current.copyWith(messages: _upsertMessage(current.messages, updated)),
    );
  }

  Future<void> deleteMessage(String messageId, {bool forEveryone = false}) async {
    final current = state.valueOrNull;
    if (current == null) {
      return;
    }
    final targetIndex = current.messages.indexWhere((m) => m.id == messageId);
    final target = targetIndex != -1 ? current.messages[targetIndex] : null;
    final isFailedOrTemp = messageId.startsWith('temp_') ||
        target?.metadata?['status'] == 'failed';

    if (isFailedOrTemp) {
      _setStateAndCache(
        current.copyWith(
          messages: current.messages.where((m) => m.id != messageId).toList(),
        ),
      );
      return;
    }
    await _guardAuth(() => _repository().removeMessage(messageId, forEveryone: forEveryone));
    final latest = state.valueOrNull ?? current;
    _setStateAndCache(
      latest.copyWith(
        messages: forEveryone
            ? _markMessageDeleted(latest.messages, messageId)
            : latest.messages.where((message) => message.id != messageId).toList(),
      ),
    );
  }

  Future<void> deleteFailedMessage(String messageId) async {
    final current = state.valueOrNull;
    if (current == null) {
      return;
    }
    _setStateAndCache(
      current.copyWith(
        messages: current.messages.where((m) => m.id != messageId).toList(),
      ),
    );
  }

  Future<void> toggleReaction({
    required String messageId,
    required String emoji,
  }) async {
    final current = state.valueOrNull;
    final uid = ref.read(authControllerProvider).valueOrNull?.id.trim();
    ChatMessage? previousMessage;

    if (current != null && uid != null && uid.isNotEmpty) {
      for (final message in current.messages) {
        if (message.id == messageId) {
          previousMessage = message;
          break;
        }
      }
      if (previousMessage != null) {
        final rawReactions = previousMessage.metadata?['reactions'];
        final reactedBefore = rawReactions is Map &&
            (rawReactions[emoji] as List<dynamic>? ?? const [])
                .map((entry) => entry.toString())
                .contains(uid);
        if (!reactedBefore) RecentReactions.markAdded(messageId, emoji);
        _setStateAndCache(
          current.copyWith(
            messages: _upsertMessage(
              current.messages,
              _toggleReactionLocally(
                previousMessage,
                emoji: emoji,
                userId: uid,
              ),
            ),
          ),
        );
      }
    }

    try {
      final updated = await _guardAuth(
        () => _repository().toggleReaction(messageId: messageId, emoji: emoji),
      );
      final latest = state.valueOrNull;
      if (latest != null) {
        _setStateAndCache(
          latest.copyWith(messages: _upsertMessage(latest.messages, updated)),
        );
      }
      if (uid != null &&
          uid.isNotEmpty &&
          chatMessageHasUserReactionEmoji(updated, emoji, uid)) {
        unawaited(ChatReactionEmojiStats.recordUnicodeIfAnimated(emoji));
      }
    } catch (error) {
      final latest = state.valueOrNull;
      if (latest != null && previousMessage != null) {
        _setStateAndCache(
          latest.copyWith(
            messages: _upsertMessage(latest.messages, previousMessage),
          ),
        );
      }
      rethrow;
    }
  }

  Future<void> toggleFavoriteMessage({required String messageId}) async {
    final current = state.valueOrNull;
    final uid = ref.read(authControllerProvider).valueOrNull?.id.trim();
    ChatMessage? previousMessage;

    if (current != null && uid != null && uid.isNotEmpty) {
      for (final message in current.messages) {
        if (message.id == messageId) {
          previousMessage = message;
          break;
        }
      }
      if (previousMessage != null) {
        _setStateAndCache(
          current.copyWith(
            messages: _upsertMessage(
              current.messages,
              _toggleFavoriteLocally(previousMessage, userId: uid),
            ),
          ),
        );
      }
    }

    try {
      final updated = await _guardAuth(
        () => _repository().toggleFavoriteMessage(messageId: messageId),
      );
      final latest = state.valueOrNull;
      if (latest != null) {
        _setStateAndCache(
          latest.copyWith(messages: _upsertMessage(latest.messages, updated)),
        );
      }
    } catch (error) {
      final latest = state.valueOrNull;
      if (latest != null && previousMessage != null) {
        _setStateAndCache(
          latest.copyWith(
            messages: _upsertMessage(latest.messages, previousMessage),
          ),
        );
      }
      rethrow;
    }
  }

  Future<void> votePoll(String messageId, List<String> optionIds) async {
    try {
      final updatedMessage = await ref
          .read(chatRepositoryProvider)
          .votePoll(messageId, optionIds);
      final st = state.valueOrNull;
      if (st != null) {
        _setStateAndCache(
          st.copyWith(messages: _upsertMessage(st.messages, updatedMessage)),
        );
      }
    } catch (error, stack) {
      state = AsyncError(error, stack);
    }
  }

  Future<void> togglePoll(String messageId) async {
    try {
      final updatedMessage = await ref
          .read(chatRepositoryProvider)
          .togglePollStatus(messageId);
      final st = state.valueOrNull;
      if (st != null) {
        _setStateAndCache(
          st.copyWith(messages: _upsertMessage(st.messages, updatedMessage)),
        );
      }
    } catch (error, stack) {
      state = AsyncError(error, stack);
      rethrow;
    }
  }

  Future<void> exportPoll(String messageId) async {
    try {
      if (kIsWeb) {
        final token = await ref.read(authTokenProvider.future);
        final url = await ref
            .read(chatRepositoryProvider)
            .exportPollUrl(messageId, token: token);
        final launched = await launchUrl(
          Uri.parse(url),
          mode: LaunchMode.externalApplication,
        );
        if (!launched) {
          throw Exception('تعذر فتح ملف التصدير');
        }
        return;
      }
      final file = await ref
          .read(chatRepositoryProvider)
          .downloadPollExport(messageId);
      final result = await OpenFilex.open(file.path);
      if (result.type != ResultType.done) {
        throw Exception('Could not open file: ${result.message}');
      }
    } catch (error, stack) {
      // No external-browser fallback on mobile: it would put the access token
      // in the URL (browser history, proxy/VPN logs). Surface the error instead.
      state = AsyncError(error, stack);
    }
  }

  Future<ChatSearchResult> searchMessages(String query, {String? cursor}) {
    return _guardAuth(
      () => _repository().searchMessages(
        query: query,
        conversationId: arg,
        cursor: cursor,
      ),
    );
  }

  Future<void> markSeen() async {
    if (_disposed) {
      return;
    }
    _socketService?.markSeen(arg);
    try {
      await _repository().markConversationSeen(arg);
    } catch (_) {}
  }

  void sendTyping() => _socketService?.sendTyping(arg);

  void stopTyping() => _socketService?.stopTyping(arg);

  Timer? _messagesCacheDebounceTimer;

  Future<void> _saveStateToCache(ConversationMessagesState data) async {
    try {
      final jsonList = data.messages.map((m) => m.toJson()).toList();
      await _repository().cache.saveRawJson('messages_$arg', {
        'messages': jsonList,
        'meta': {'nextCursor': data.nextCursor, 'hasMore': data.hasMore},
      });
    } catch (_) {}
  }

  void _setStateAndCache(ConversationMessagesState data, {bool immediate = false}) {
    state = AsyncData(data);
    _messagesCacheDebounceTimer?.cancel();
    if (immediate) {
      _saveStateToCache(data);
    } else {
      _messagesCacheDebounceTimer = Timer(const Duration(seconds: 4), () {
        _saveStateToCache(data);
      });
    }
  }
}

List<ChatMessage> sortAndDedupeChatMessages(Iterable<ChatMessage> source) {
  final byKey = <String, ChatMessage>{};
  final idToKey = <String, String>{};

  for (final message in source) {
    final clientMsgId = message.metadata?['clientMessageId']?.toString();
    final hasRealId = message.id.isNotEmpty && !message.id.startsWith('temp_');

    String? matchedKey;
    if (hasRealId && idToKey.containsKey(message.id)) {
      matchedKey = idToKey[message.id];
    } else if (clientMsgId != null &&
        clientMsgId.isNotEmpty &&
        byKey.containsKey('client_$clientMsgId')) {
      matchedKey = 'client_$clientMsgId';
    } else if (hasRealId && byKey.containsKey('id_${message.id}')) {
      matchedKey = 'id_${message.id}';
    }

    final key = matchedKey ??
        ((clientMsgId != null && clientMsgId.isNotEmpty)
            ? 'client_$clientMsgId'
            : 'id_${message.id}');

    final existing = byKey[key];
    if (existing == null) {
      byKey[key] = message;
    } else {
      final existingIsTemp = existing.id.startsWith('temp_');
      final messageIsTemp = message.id.startsWith('temp_');
      if (existingIsTemp && !messageIsTemp) {
        byKey[key] = message;
      } else if (!existingIsTemp && messageIsTemp) {
        // Keep confirmed server message
      } else {
        byKey[key] = message;
      }
    }

    if (hasRealId) {
      idToKey[message.id] = key;
    }
  }
  final items = byKey.values.toList();
  items.sort((a, b) {
    final byCreatedAt = b.createdAt.compareTo(a.createdAt);
    if (byCreatedAt != 0) {
      return byCreatedAt;
    }
    return b.id.compareTo(a.id);
  });
  return items;
}
