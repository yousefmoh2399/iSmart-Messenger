import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../../../core/network/api_client.dart';
import '../../../core/settings/user_preferences.dart';
import '../../../features/auth/data/auth_repository.dart';
import '../../../shared/services/local_media_storage_service.dart';
import '../models/chat_models.dart';
import '../utils/chat_attachment_name.dart';
import 'chat_local_cache.dart';
import 'chat_attachment_storage.dart';

class ChatRepository {
  ChatRepository(
    this._apiClient,
    this._localStorage,
    this._preferences, {
    AuthRepository? authRepository,
    ChatLocalCache? cache,
    Dio? downloadDio,
  })  : _authRepository = authRepository,
        _cache = cache ?? ChatLocalCache(),
        _downloadDio = downloadDio;

  final Set<String> _missingAttachmentPreviewUrls = <String>{};
  static const int _maxConcurrentPreviewDownloads = 2;
  int _activePreviewDownloads = 0;
  final Queue<Completer<void>> _previewDownloadQueue = Queue<Completer<void>>();
  final Map<String, Future<Uint8List>> _attachmentPreviewInFlight =
      <String, Future<Uint8List>>{};
  final Map<String, Future<String>> _downloadAttachmentInFlight =
      <String, Future<String>>{};
  static const int _maxPreviewMemoryEntries = 100;
  static const int _maxPreviewBytes = 12 * 1024 * 1024;
  int _previewMemoryBytes = 0;
  final LinkedHashMap<String, Uint8List> _previewMemoryCache =
      LinkedHashMap<String, Uint8List>();

  Uint8List? getCachedPreviewMemory(String messageId) {
    final value = _previewMemoryCache.remove(messageId);
    if (value != null) {
      _previewMemoryCache[messageId] = value;
    }
    return value;
  }

  void _putPreviewMemory(String messageId, Uint8List bytes) {
    if (bytes.isEmpty) return;
    _previewMemoryBytes -= _previewMemoryCache.remove(messageId)?.length ?? 0;
    if (bytes.length > _maxPreviewBytes) return;
    while (_previewMemoryCache.isNotEmpty &&
        (_previewMemoryCache.length >= _maxPreviewMemoryEntries ||
         _previewMemoryBytes + bytes.length > _maxPreviewBytes)) {
      _previewMemoryBytes -= _previewMemoryCache.remove(_previewMemoryCache.keys.first)!.length;
    }
    _previewMemoryCache[messageId] = bytes;
    _previewMemoryBytes += bytes.length;
  }

  final ApiClient _apiClient;
  final LocalMediaStorageService _localStorage;
  final UserPreferences _preferences;
  final AuthRepository? _authRepository;
  final ChatLocalCache _cache;

  ChatLocalCache get cache => _cache;

  /// Dedicated Dio instance for file downloads — no timeouts so large files
  /// never get aborted mid-transfer. The auth token is copied per-request.
  Dio? _downloadDio;

  Dio _getDownloadDio() {
    if (_downloadDio != null) return _downloadDio!;
    _downloadDio = Dio(
      BaseOptions(
        // No connect/receive/send timeout — downloads must never be aborted
        // by timeout. The server controls the flow via TCP backpressure.
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: Duration.zero, // unlimited
        sendTimeout: Duration.zero,    // unlimited
      ),
    );
    return _downloadDio!;
  }

  List<Map<String, dynamic>> _extractList(
    Map<String, dynamic>? data,
    String key,
  ) {
    return (data?[key] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Duration _uploadTimeoutForBytes(int bytes) {
    const minSeconds = 90;
    const maxSeconds = 1800; // 30 minutes for large file/video uploads on slow VPN/mobile networks
    final sizeInMb = bytes / (1024 * 1024);
    final scaledSeconds = minSeconds + (sizeInMb * 8).ceil();
    final seconds = scaledSeconds.clamp(minSeconds, maxSeconds);
    return Duration(seconds: seconds);
  }

  List<ChatConversation> _parseConversationsSafely(
    List<Map<String, dynamic>> rawItems,
  ) {
    final parsed = <ChatConversation>[];
    for (final item in rawItems) {
      try {
        final conv = ChatConversation.fromJson(item);
        if (conv.id.isNotEmpty) {
          parsed.add(conv);
        }
      } catch (_) {
        // Ignore single malformed conversation so others still load
      }
    }
    return parsed;
  }

  Future<List<ChatConversation>> fetchConversations() async {
    try {
      final response = await _apiClient.dio.get<Map<String, dynamic>>(
        '/api/chat/conversations',
      );
      final list = _parseConversationsSafely(
        _extractList(response.data, 'conversations'),
      );
      if (list.isNotEmpty) {
        unawaited(_cache.saveConversations(list));
      }
      return list;
    } catch (e) {
      final cached = await _cache.loadConversations();
      if (cached != null && cached.isNotEmpty) {
        return cached;
      }
      rethrow;
    }
  }

  Future<List<ChatConversation>> fetchManageableConversations() async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/chat/admin/conversations',
    );
    return _parseConversationsSafely(
      _extractList(response.data, 'conversations'),
    );
  }

  Future<ChatConversation> fetchConversation(String conversationId) async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId',
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
  }

  Future<ChatDirectoryUsersPage> fetchUsersPage({
    String? search,
    String? departmentId,
    String? branchId,
    int? page,
    int? limit,
  }) async {
    final resolvedPage = page ?? 1;
    final resolvedLimit = limit ?? 50;
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/chat/users',
      queryParameters: {
        if (page != null) 'page': page,
        if (limit != null) 'limit': limit,
        if (search != null && search.trim().isNotEmpty) 'q': search.trim(),
        if (departmentId != null && departmentId.trim().isNotEmpty)
          'departmentId': departmentId.trim(),
        if (branchId != null && branchId.trim().isNotEmpty)
          'branchId': branchId.trim(),
      },
    );
    final users = _extractList(
      response.data,
      'users',
    ).map(ChatDirectoryUser.fromJson).toList();
    final pagination = response.data?['pagination'];
    return ChatDirectoryUsersPage(
      users: users,
      page: pagination is Map
          ? (pagination['page'] as int? ?? resolvedPage)
          : resolvedPage,
      limit: pagination is Map
          ? (pagination['limit'] as int? ?? resolvedLimit)
          : resolvedLimit,
      hasMore: pagination is Map ? pagination['hasMore'] == true : false,
    );
  }

  Future<List<ChatDirectoryUser>> fetchUsers({
    String? search,
    String? departmentId,
    String? branchId,
    int? page,
    int? limit,
  }) async {
    final result = await fetchUsersPage(
      search: search,
      departmentId: departmentId,
      branchId: branchId,
      page: page,
      limit: limit,
    );
    return result.users;
  }

  Future<List<DepartmentSummary>> fetchDepartments() async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/departments',
    );
    return _extractList(
      response.data,
      'departments',
    ).map(DepartmentSummary.fromJson).toList();
  }

  Future<List<BranchSummary>> fetchBranches() async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/branches',
    );
    return _extractList(
      response.data,
      'branches',
    ).map(BranchSummary.fromJson).toList();
  }

  Future<List<ChatRole>> fetchRoles() async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/chat/roles',
    );
    return _extractList(response.data, 'roles').map(ChatRole.fromJson).toList();
  }

  Future<List<ChatAuditLog>> fetchAuditLogs({
    String? departmentId,
    int limit = 100,
  }) async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/chat/admin/audit-logs',
      queryParameters: {
        if (departmentId != null && departmentId.isNotEmpty)
          'departmentId': departmentId,
        'limit': limit,
      },
    );
    return _extractList(
      response.data,
      'logs',
    ).map(ChatAuditLog.fromJson).toList();
  }

  Future<List<ChatSystemError>> fetchSystemErrors({
    int limit = 100,
    int? statusCode,
  }) async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/chat/admin/system-errors',
      queryParameters: {
        'limit': limit,
        if (statusCode != null) 'statusCode': statusCode,
      },
    );
    return _extractList(
      response.data,
      'logs',
    ).map(ChatSystemError.fromJson).toList();
  }

  Future<ChatConversation> createDirectConversation(String userId) async {
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/chat/conversations',
      data: {
        'type': 'direct',
        'memberIds': [userId],
      },
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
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
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/chat/conversations',
      data: {
        'type': type,
        'name': name,
        'description': description,
        if (avatarUrl != null && avatarUrl.isNotEmpty) 'avatarUrl': avatarUrl,
        'memberIds': memberIds,
        'adminIds': adminIds,
        if (departmentId != null && departmentId.isNotEmpty)
          'departmentId': departmentId,
      },
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
  }

  Future<ChatMessagesPage> fetchMessages(
    String conversationId, {
    String? cursor,
    int limit = 40,
    bool isScheduled = false,
  }) async {
    try {
      final response = await _apiClient.dio.get<Map<String, dynamic>>(
        '/api/chat/conversations/$conversationId/messages',
        queryParameters: {
          if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
          'limit': limit,
          if (isScheduled) 'isScheduled': 'true',
        },
      );
      final meta = response.data?['meta'] as Map<String, dynamic>? ?? const {};
      if (cursor == null && !isScheduled && response.data != null) {
        unawaited(_cache.saveRawJson('messages_$conversationId', response.data!));
      }
      return ChatMessagesPage(
        messages: _extractList(
          response.data,
          'messages',
        ).map(ChatMessage.fromJson).toList(),
        nextCursor: meta['nextCursor'] as String?,
        hasMore: meta['hasMore'] == true,
        limit: meta['limit'] as int? ?? limit,
      );
    } catch (e) {
      if (e is DioException && cursor == null && !isScheduled) {
        final cached = await _cache.loadRawJson('messages_$conversationId');
        if (cached != null) {
          final meta = cached['meta'] as Map<String, dynamic>? ?? const {};
          return ChatMessagesPage(
            messages: _extractList(cached, 'messages').map(ChatMessage.fromJson).toList(),
            nextCursor: meta['nextCursor'] as String?,
            hasMore: meta['hasMore'] == true,
            limit: meta['limit'] as int? ?? limit,
          );
        }
      }
      rethrow;
    }
  }

  Future<ChatMessage?> fetchNotificationMessage(
    String conversationId,
    String messageId,
  ) async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/messages',
      queryParameters: {'messageId': messageId, 'limit': 1},
    );
    return _extractList(response.data, 'messages')
        .map(ChatMessage.fromJson)
        .where((message) => message.id == messageId &&
            message.conversationId == conversationId)
        .firstOrNull;
  }

  Future<ChatMessagesPage?> getCachedMessages(String conversationId) async {
    final cached = await _cache.loadRawJson('messages_$conversationId');
    if (cached != null) {
      final meta = cached['meta'] as Map<String, dynamic>? ?? const {};
      return ChatMessagesPage(
        messages: _extractList(cached, 'messages').map(ChatMessage.fromJson).toList(),
        nextCursor: meta['nextCursor'] as String?,
        hasMore: meta['hasMore'] == true,
        limit: (meta['limit'] as num?)?.toInt() ?? 40,
      );
    }
    return null;
  }

  Future<ChatSearchResult> searchMessages({
    required String query,
    String? conversationId,
    String? cursor,
    int limit = 25,
  }) async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/chat/search/messages',
      queryParameters: {
        'q': query,
        if (conversationId != null && conversationId.isNotEmpty)
          'conversationId': conversationId,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        'limit': limit,
      },
    );
    final meta = response.data?['meta'] as Map<String, dynamic>? ?? const {};
    return ChatSearchResult(
      messages: _extractList(
        response.data,
        'messages',
      ).map(ChatMessage.fromJson).toList(),
      nextCursor: meta['nextCursor'] as String?,
      hasMore: meta['hasMore'] == true,
    );
  }

  Future<ChatFavoriteMessagesPage> fetchFavoriteMessages({
    String? cursor,
    int limit = 30,
  }) async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/chat/messages/favorites',
      queryParameters: {
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        'limit': limit,
      },
    );
    final meta = response.data?['meta'] as Map<String, dynamic>? ?? const {};
    return ChatFavoriteMessagesPage(
      items: _extractList(
        response.data,
        'items',
      ).map(ChatFavoriteMessageEntry.fromJson).toList(),
      nextCursor: meta['nextCursor'] as String?,
      hasMore: meta['hasMore'] == true,
      limit: meta['limit'] as int? ?? limit,
    );
  }

  Future<ChatPostResult> sendTextMessage({
    required String conversationId,
    required String content,
    String? clientMessageId,
    String? replyToMessageId,
    Map<String, dynamic>? metadata,
    String? messageType,
    String? fileUrl,
    bool isSilent = false,
    bool isScheduled = false,
    DateTime? scheduledFor,
  }) async {
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/chat/messages',
      data: {
        'conversationId': conversationId,
        'content': content,
        'messageType': messageType ?? 'text',
        if (clientMessageId != null) 'clientMessageId': clientMessageId,
        if (replyToMessageId != null && replyToMessageId.isNotEmpty)
          'replyToMessageId': replyToMessageId,
        if (metadata != null) 'metadata': metadata,
        if (fileUrl != null) 'fileUrl': fileUrl,
        if (isSilent) 'isSilent': isSilent,
        if (isScheduled) 'isScheduled': isScheduled,
        if (scheduledFor != null)
          'scheduledFor': scheduledFor.toIso8601String(),
      },
    );
    return ChatPostResult(
      conversation: ChatConversation.fromJson(
        response.data?['conversation'] as Map<String, dynamic>,
      ),
      message: ChatMessage.fromJson(
        response.data?['message'] as Map<String, dynamic>,
      ),
    );
  }

  Future<ChatPostResult> sendFileMessage({
    required String conversationId,
    required String filePath,
    String? content,
    String? replyToMessageId,
    String? customFileName,
    Map<String, dynamic>? metadata,
    CancelToken? cancelToken,
    void Function(int sent, int total)? onProgress,
  }) async {
    final fileName = chatAttachmentBaseName(filePath) ?? 'attachment';
    final safeCustomName = chatAttachmentBaseName(customFileName);
    final fileLength = await File(filePath).length();
    final fileSha256 = await _localStorage.calculateFileSha256(filePath);
    final nextMetadata = <String, dynamic>{
      ...?metadata,
      'attachmentArchive': {'sha256': fileSha256, 'fileSize': fileLength},
    };
    final uploadTimeout = _uploadTimeoutForBytes(fileLength);
    final formData = FormData.fromMap({
      'conversationId': conversationId,
      if (content != null && content.trim().isNotEmpty)
        'content': content.trim(),
      if (replyToMessageId != null && replyToMessageId.isNotEmpty)
        'replyToMessageId': replyToMessageId,
      if (safeCustomName != null && safeCustomName.isNotEmpty)
        'fileName': safeCustomName,
      'metadata': jsonEncode(nextMetadata),
      'file': await MultipartFile.fromFile(filePath, filename: fileName),
    });

    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/chat/messages',
      data: formData,
      cancelToken: cancelToken,
      options: Options(
        contentType: 'multipart/form-data',
        connectTimeout: uploadTimeout,
        sendTimeout: uploadTimeout,
        receiveTimeout: uploadTimeout,
        extra: const {'isTransfer': true},
      ),
      onSendProgress: onProgress,
    );

    final result = ChatPostResult(
      conversation: ChatConversation.fromJson(
        response.data?['conversation'] as Map<String, dynamic>,
      ),
      message: ChatMessage.fromJson(
        response.data?['message'] as Map<String, dynamic>,
      ),
    );
    unawaited(
      _archiveSentAttachment(
        message: result.message,
        sha256Hex: fileSha256,
        filePath: filePath,
        fileName: fileName,
      ),
    );
    return result;
  }

  Future<ChatPostResult> forwardMessage({
    required String conversationId,
    required String sourceMessageId,
    Map<String, dynamic>? metadata,
  }) async {
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/chat/messages',
      data: {
        'conversationId': conversationId,
        'forwardFromMessageId': sourceMessageId,
        if (metadata != null) 'metadata': metadata,
      },
    );

    return ChatPostResult(
      conversation: ChatConversation.fromJson(
        response.data?['conversation'] as Map<String, dynamic>,
      ),
      message: ChatMessage.fromJson(
        response.data?['message'] as Map<String, dynamic>,
      ),
    );
  }

  Future<ChatMessage> editMessage({
    required String messageId,
    required String content,
  }) async {
    final response = await _apiClient.dio.patch<Map<String, dynamic>>(
      '/api/chat/messages/$messageId',
      data: {'content': content},
    );
    return ChatMessage.fromJson(
      response.data?['message'] as Map<String, dynamic>,
    );
  }

  Future<void> nudgeMessage(String messageId) async {
    try {
      await _apiClient.dio.post<dynamic>('/api/chat/messages/$messageId/nudge');
    } on DioException catch (error) {
      final data = error.response?.data;
      throw Exception(data is Map && data['message'] is String
          ? data['message'] : 'تعذّر إرسال التنبيه');
    }
  }

  Future<ChatMessage> toggleReaction({
    required String messageId,
    required String emoji,
  }) async {
    final response = await _apiClient.dio.patch<Map<String, dynamic>>(
      '/api/chat/messages/$messageId/reactions',
      data: {'emoji': emoji},
    );
    return ChatMessage.fromJson(
      response.data?['message'] as Map<String, dynamic>,
    );
  }

  Future<ChatMessage> votePoll(String messageId, List<String> optionIds) async {
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/chat/messages/$messageId/poll/vote',
      data: {'optionIds': optionIds},
    );
    return ChatMessage.fromJson(
      (response.data?['data']?['message'] as Map<String, dynamic>?) ??
          (response.data?['message'] as Map<String, dynamic>),
    );
  }

  Future<ChatMessage> togglePollStatus(String messageId) async {
    final response = await _apiClient.dio.patch<Map<String, dynamic>>(
      '/api/chat/messages/$messageId/poll/toggle',
    );
    return ChatMessage.fromJson(
      (response.data?['data']?['message'] as Map<String, dynamic>?) ??
          (response.data?['message'] as Map<String, dynamic>),
    );
  }

  Future<String> exportPollUrl(String messageId, {String? token}) async {
    final url = '/api/chat/messages/$messageId/poll/export';
    return '${_apiClient.dio.options.baseUrl}$url?token=${token ?? ''}';
  }

  Future<ChatMessage> toggleFavoriteMessage({required String messageId}) async {
    final response = await _apiClient.dio.patch<Map<String, dynamic>>(
      '/api/chat/messages/$messageId/favorite',
    );
    return ChatMessage.fromJson(
      response.data?['message'] as Map<String, dynamic>,
    );
  }

  Future<ChatMessage> sendScheduledMessageNow(String messageId) async {
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/chat/messages/$messageId/send-now',
    );
    final data = response.data?['data'] ?? response.data;
    final msgJson = (data is Map<String, dynamic> ? data['message'] : null) ?? data;
    return ChatMessage.fromJson(msgJson as Map<String, dynamic>);
  }

  Future<void> removeMessage(String messageId, {bool forEveryone = false}) async {
    await _apiClient.dio.delete<Map<String, dynamic>>(
      forEveryone ? '/api/chat/messages/$messageId' : '/api/chat/messages/$messageId/self',
      queryParameters: forEveryone ? {'scope': 'global'} : null,
    );
  }

  Future<void> markConversationSeen(String conversationId) async {
    await _apiClient.dio.post<void>(
      '/api/chat/conversations/$conversationId/seen',
    );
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
    final response = await _apiClient.dio.patch<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/preferences',
      data: {
        if (isMuted != null) 'isMuted': isMuted,
        if (mutedUntil != null)
          'mutedUntil': mutedUntil.toUtc().toIso8601String(),
        if (clearMutedUntil) 'mutedUntil': null,
        if (isArchived != null) 'isArchived': isArchived,
        if (isPinned != null) 'isPinned': isPinned,
        if (isFavorite != null) 'isFavorite': isFavorite,
      },
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
  }

  Future<ChatConversation> setGroupPinnedMessage({
    required String conversationId,
    required String content,
    String? messageId,
  }) async {
    final response = await _apiClient.dio.patch<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/pinned-message',
      data: {
        'content': content.trim(),
        if (messageId != null) 'messageId': messageId,
      },
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
  }

  Future<ChatConversation> clearGroupPinnedMessage({
    required String conversationId,
  }) async {
    final response = await _apiClient.dio.delete<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/pinned-message',
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
  }

  Future<void> leaveConversation(String conversationId) async {
    await _apiClient.dio.post<void>(
      '/api/chat/conversations/$conversationId/leave',
    );
  }

  Future<ChatConversation?> deleteConversation(
    String conversationId, {
    bool deleteForEveryone = false,
  }) async {
    await cache.removeConversation(conversationId);
    final response = await _apiClient.dio.delete<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId',
      queryParameters: {'scope': deleteForEveryone ? 'global' : 'self'},
    );
    final conversationData = response.data?['conversation'];
    if (conversationData is Map<String, dynamic>) {
      return ChatConversation.fromJson(conversationData);
    }
    return null;
  }

  Future<ChatConversation?> clearConversationMessages(
    String conversationId,
  ) async {
    await cache.clearConversationMessages(conversationId);
    final response = await _apiClient.dio.delete<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId',
      queryParameters: {'scope': 'clear'},
    );
    final conversationData = response.data?['conversation'];
    if (conversationData is Map<String, dynamic>) {
      return ChatConversation.fromJson(conversationData);
    }
    return null;
  }

  Future<String?> getCachedAttachmentPath(ChatMessage message) async {
    final targetFile = await _fullAttachmentCacheFile(message);
    if (await targetFile.exists()) {
      final length = await targetFile.length();
      if (length > 0 && (message.fileSize == null ||
          message.fileSize! <= 0 || length == message.fileSize)) {
        return targetFile.path;
      }
    }

    final archive = _attachmentArchiveMetadata(message);
    final sha256Hex = archive?['sha256']?.toString().trim().toLowerCase();
    if (sha256Hex != null && RegExp(r'^[a-f0-9]{64}$').hasMatch(sha256Hex)) {
      final sentArchive = await _localStorage.findSentChatArchive(
        messageId: message.id,
        sha256Hex: sha256Hex,
        preferredPath: _preferences.localStorageDirectoryPath,
      );
      if (sentArchive != null && await sentArchive.exists()) {
        final length = await sentArchive.length();
        if (length > 0) return sentArchive.path;
      }
    }

    final localPath = message.metadata?['localPath']?.toString();
    if (localPath != null && localPath.isNotEmpty) {
      final localFile = File(localPath);
      if (await localFile.exists()) {
        final length = await localFile.length();
        if (length > 0) return localPath;
      }
    }

    try {
      final cacheDirectory = await _localStorage.chatDirectory(
        preferredPath: _preferences.localStorageDirectoryPath,
      );
      if (await cacheDirectory.exists()) {
        final prefix = '${message.id}_';
        await for (final entry in cacheDirectory.list()) {
          if (entry is File) {
            final name = p.basename(entry.path);
            if (entry.path == targetFile.path || !name.startsWith(prefix)) continue;
            final length = await entry.length();
            if (length > 0 && (message.fileSize == null ||
                message.fileSize! <= 0 || length == message.fileSize)) return entry.path;
          }
        }
      }
    } catch (_) {}

    return null;
  }

  Future<bool> isAttachmentCached(ChatMessage message) async {
    final path = await getCachedAttachmentPath(message);
    return path != null;
  }

  Future<String> downloadAttachment(
    ChatMessage message, {
    bool forceRefresh = false,
    CancelToken? cancelToken,
    void Function(int received, int total)? onProgress,
  }) async {
    final pending = _downloadAttachmentInFlight[message.id];
    if (pending != null) return pending;
    final download = _loadAttachment(message, forceRefresh, cancelToken, onProgress);
    _downloadAttachmentInFlight[message.id] = download;
    try {
      return await download;
    } finally {
      _downloadAttachmentInFlight.remove(message.id);
    }
  }

  Future<String> _loadAttachment(ChatMessage message, bool forceRefresh,
      CancelToken? cancelToken, void Function(int, int)? onProgress) async {
    final target = await _fullAttachmentCacheFile(message);
    if (!forceRefresh) {
      final cached = await getCachedAttachmentPath(message);
      if (cached != null) return cached;
    }

    final partialDirectory = Directory(p.join(target.parent.path, '.partial'));
    await partialDirectory.create(recursive: true);
    final partial = File(p.join(partialDirectory.path, p.basename(target.path)));
    final validator = File('${partial.path}.etag');
    if (forceRefresh) {
      if (await partial.exists()) await partial.delete();
      if (await validator.exists()) await validator.delete();
    }
    await _downloadAttachmentFileWithRestore(
      message, _downloadUrlFor(message.fileUrl!), partial.path,
      validator: validator, cancelToken: cancelToken, onProgress: onProgress,
    );
    if (cancelToken?.isCancelled == true) throw cancelToken!.cancelError!;
    await partial.rename(target.path);
    if (await validator.exists()) await validator.delete();
    return target.path;
  }

  Future<void> _downloadAttachmentFileWithRestore(
    ChatMessage message,
    String downloadUrl,
    String savePath, {
    required File validator,
    CancelToken? cancelToken,
    void Function(int received, int total)? onProgress,
    bool skipErrorLog = false,
  }) async {
    final isAudio = message.isAudioMessage ||
        message.messageType == 'audio' ||
        message.metadata?['voiceNote'] == true;
    final maxAttempts = isAudio ? 2 : 5;

    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      int downloadedBytes = 0;
      RandomAccessFile? fileHandle;
      StreamIterator<Uint8List>? iterator;

      try {
        if (cancelToken?.isCancelled == true) throw cancelToken!.cancelError!;
        final partial = File(savePath);
        final previousTag = await validator.exists() ? await validator.readAsString() : null;
        if (previousTag != null && await partial.exists()) {
          downloadedBytes = await partial.length();
        }

        final token = await _authRepository?.getToken();
        final authHeader = token != null ? 'Bearer $token' : null;

        final response = await _getDownloadDio().get<ResponseBody>(
          downloadUrl,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            extra: const {'isTransfer': true},
            headers: {
              if (authHeader != null) 'Authorization': authHeader,
              if (downloadedBytes > 0) 'Range': 'bytes=$downloadedBytes-',
              if (downloadedBytes > 0) 'If-Range': previousTag!,
            },
          ),
        );

        final rawETag = response.headers.value('etag');
        final strongETag = rawETag != null && rawETag.startsWith('"') && rawETag.endsWith('"')
            ? rawETag : null;
        if (response.statusCode == 200) downloadedBytes = 0;
        final contentLength = int.tryParse(response.headers.value(Headers.contentLengthHeader) ?? '');
        int? expectedSize = contentLength ??
            (message.fileSize != null && message.fileSize! > 0 ? message.fileSize : null);
        if (response.statusCode == 206) {
          final contentRange = response.headers.value('content-range') ?? '';
          final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(contentRange);
          if (downloadedBytes == 0 || strongETag != previousTag ||
              match == null || int.parse(match[1]!) != downloadedBytes ||
              int.parse(match[2]!) + 1 != int.parse(match[3]!)) {
            if (await partial.exists()) await partial.delete();
            await response.data?.stream.listen((_) {}).cancel();
            throw const FileSystemException('Invalid attachment range.');
          }
          expectedSize = int.parse(match[3]!);
        }

        fileHandle = await partial.open(mode: downloadedBytes > 0 ? FileMode.append : FileMode.write);
        if (strongETag != null) {
          await validator.writeAsString(strongETag, flush: true);
        } else if (await validator.exists()) {
          await validator.delete();
        }
        final stream = response.data?.stream;
        if (stream == null) throw const FileSystemException('Missing attachment data.');
        final chunkTimeout = Duration(seconds: isAudio ? 10 : 20);

        final chunks = StreamIterator(stream.timeout(chunkTimeout));
        iterator = chunks;
        if (cancelToken != null) {
          unawaited(cancelToken.whenCancel.then((_) => chunks.cancel()).catchError((_) {}));
        }

        while (await chunks.moveNext()) {
          if (cancelToken?.isCancelled == true) throw cancelToken!.cancelError!;
          final chunk = chunks.current;
          await fileHandle.writeFrom(chunk);
          downloadedBytes += chunk.length;
          onProgress?.call(downloadedBytes, expectedSize ?? 0);
        }

        await fileHandle.close();
        fileHandle = null;
        if (cancelToken?.isCancelled == true) throw cancelToken!.cancelError!;
        if (downloadedBytes == 0 || (expectedSize != null && downloadedBytes != expectedSize)) {
          if (expectedSize != null && downloadedBytes > expectedSize) await partial.delete();
          throw const FileSystemException('Incomplete attachment.');
        }
        return;
      } catch (error) {
        await iterator?.cancel();
        if (fileHandle != null) {
          try { await fileHandle.close(); } catch (_) {}
        }
        if (cancelToken?.isCancelled == true ||
            (error is DioException && error.type == DioExceptionType.cancel)) rethrow;

        if (error is DioException) {
          final statusCode = error.response?.statusCode ?? 0;

          // 404 → file not on server, request rehydration then retry
          if (statusCode == 404) {
            if (attempt == 0) {
              await requestAttachmentRehydrate(
                message,
                skipErrorLog: skipErrorLog,
                cancelToken: cancelToken,
              );
            }
            if (attempt < maxAttempts - 1) {
              await _waitForAttachmentRetry(
                cancelToken,
                isAudio
                    ? const Duration(milliseconds: 800)
                    : const Duration(seconds: 3),
              );
              continue;
            }
            rethrow;
          }

          // 416 → partial file is invalid/larger than server file
          if (statusCode == 416) {
            try {
              if (await File(savePath).exists()) await File(savePath).delete();
            } catch (_) {}
            if (attempt < maxAttempts - 1) {
              continue;
            }
            rethrow;
          }
        }

        if (attempt < maxAttempts - 1) {
          await _waitForAttachmentRetry(
            cancelToken,
            isAudio
                ? const Duration(milliseconds: 800)
                : Duration(seconds: 2 * (attempt + 1)),
          );
          continue;
        }

        rethrow;
      }
    }
  }

  Future<void> _waitForAttachmentRetry(CancelToken? token, Duration delay) async {
    if (token == null) {
      await Future<void>.delayed(delay);
      return;
    }
    final timerDone = Completer<void>();
    final timer = Timer(delay, timerDone.complete);
    try {
      await Future.any<void>([timerDone.future, token.whenCancel.then<void>((error) => throw error)]);
    } finally {
      timer.cancel();
    }
  }

  Future<String> saveAttachmentCopy(
    ChatMessage message,
    String destinationDirectoryPath,
  ) async {
    final sourcePath = await downloadAttachment(message);
    final sourceFile = File(sourcePath);
    final fileName = p.basename(message.fileName ?? p.basename(sourcePath));
    final destinationPath = _resolveUniqueFilePath(
      destinationDirectoryPath,
      fileName,
    );
    await sourceFile.copy(destinationPath);
    return destinationPath;
  }

  String _resolveUniqueFilePath(String directoryPath, String rawFileName) {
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

  Future<Uint8List> fetchAttachmentBytes(ChatMessage message) async =>
      File(await downloadAttachment(message)).readAsBytes();

  Future<Uint8List> fetchAttachmentPreviewBytes(ChatMessage message) async {
    final cachedInMemory = getCachedPreviewMemory(message.id);
    if (cachedInMemory != null && cachedInMemory.isNotEmpty) {
      return cachedInMemory;
    }

    final localBytes = await _readLocalAttachmentBytes(message);
    if (localBytes != null) {
      _putPreviewMemory(message.id, localBytes);
      return localBytes;
    }
    final cacheFile = await _previewAttachmentCacheFile(message);
    if (await cacheFile.exists()) {
      final diskBytes = await cacheFile.readAsBytes();
      if (diskBytes.isNotEmpty) {
        _putPreviewMemory(message.id, diskBytes);
      }
      return diskBytes;
    }

    final previewUrl = _inlineUrlFor(message.fileUrl!);
    if (_missingAttachmentPreviewUrls.contains(previewUrl)) {
      throw StateError('Attachment preview is unavailable.');
    }

    final cacheKey = cacheFile.path;
    final existing = _attachmentPreviewInFlight[cacheKey];
    if (existing != null) return existing;

    final future = _fetchAndCacheAttachmentPreview(
      message,
      previewUrl,
      cacheFile,
    );
    _attachmentPreviewInFlight[cacheKey] = future;
    try {
      final downloadedBytes = await future;
      if (downloadedBytes.isNotEmpty) {
        _putPreviewMemory(message.id, downloadedBytes);
      }
      return downloadedBytes;
    } finally {
      _attachmentPreviewInFlight.remove(cacheKey);
    }
  }

  Future<Uint8List> _fetchAndCacheAttachmentPreview(
    ChatMessage message,
    String previewUrl,
    File cacheFile,
  ) async {
    await _acquirePreviewDownloadSlot();
    try {
      final bytes = await _downloadAttachmentBytesWithRestore(
        message,
        previewUrl,
        skipErrorLog: true,
      );
      if (bytes.isNotEmpty) {
        await cacheFile.writeAsBytes(bytes, flush: true);
      }
      return bytes;
    } on DioException catch (error) {
      if ((error.response?.statusCode ?? 0) == 404) {
        _missingAttachmentPreviewUrls.add(previewUrl);
      }
      rethrow;
    } finally {
      _releasePreviewDownloadSlot();
    }
  }

  Future<void> _acquirePreviewDownloadSlot() async {
    if (_activePreviewDownloads < _maxConcurrentPreviewDownloads) {
      _activePreviewDownloads += 1;
      return;
    }
    final completer = Completer<void>();
    _previewDownloadQueue.add(completer);
    await completer.future;
  }

  void _releasePreviewDownloadSlot() {
    final next = _previewDownloadQueue.isEmpty
        ? null
        : _previewDownloadQueue.removeFirst();
    if (next == null) {
      _activePreviewDownloads = (_activePreviewDownloads - 1)
          .clamp(0, _maxConcurrentPreviewDownloads)
          .toInt();
      return;
    }
    next.complete();
  }

  Future<void> requestAttachmentRehydrate(
    ChatMessage message, {
    bool skipErrorLog = false,
    CancelToken? cancelToken,
  }) async {
    try {
      await _apiClient.dio.post<void>(
        '/api/chat/messages/${message.id}/rehydrate/request',
        cancelToken: cancelToken,
        options: Options(
          extra: <String, Object?>{if (skipErrorLog) 'skipErrorLog': true},
        ),
      );
    } on DioException catch (error) {
      if ((error.response?.statusCode ?? 0) == 409) {
        return;
      }
      rethrow;
    }
  }

  Future<void> respondToAttachmentRehydrate(
    Map<String, dynamic> payload,
  ) async {
    final messageId = payload['messageId']?.toString().trim() ?? '';
    final sha256Hex = payload['sha256']?.toString().trim().toLowerCase() ?? '';
    final fileName = payload['fileName']?.toString().trim().isNotEmpty == true
        ? payload['fileName'].toString().trim()
        : 'attachment';
    if (messageId.isEmpty || !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha256Hex)) {
      return;
    }
    final file = await _localStorage.findSentChatArchive(
      messageId: messageId,
      sha256Hex: sha256Hex,
      preferredPath: _preferences.localStorageDirectoryPath,
    );
    if (file == null) return;
    await _uploadRestoredFile(messageId, fileName, file.path);
  }

  Future<Uint8List> _downloadAttachmentBytesWithRestore(
    ChatMessage message,
    String downloadUrl, {
    void Function(int received, int total)? onProgress,
    bool skipErrorLog = false,
  }) async {
    try {
      final response = await _apiClient.dio.get<List<int>>(
        downloadUrl,
        options: Options(
          responseType: ResponseType.bytes,
          extra: <String, Object?>{if (skipErrorLog) 'skipErrorLog': true},
        ),
        onReceiveProgress: onProgress,
      );
      return Uint8List.fromList(response.data ?? const <int>[]);
    } on DioException catch (error) {
      if ((error.response?.statusCode ?? 0) != 404) rethrow;
      await requestAttachmentRehydrate(message, skipErrorLog: skipErrorLog);
      for (var attempt = 0; attempt < 8; attempt += 1) {
        await Future<void>.delayed(const Duration(seconds: 2));
        try {
          final response = await _apiClient.dio.get<List<int>>(
            downloadUrl,
            options: Options(
              responseType: ResponseType.bytes,
              extra: <String, Object?>{if (skipErrorLog) 'skipErrorLog': true},
            ),
            onReceiveProgress: onProgress,
          );
          return Uint8List.fromList(response.data ?? const <int>[]);
        } on DioException catch (retryError) {
          if ((retryError.response?.statusCode ?? 0) != 404 || attempt == 7) {
            rethrow;
          }
        }
      }
      rethrow;
    }
  }

  Future<void> _archiveSentAttachment({
    required ChatMessage message,
    required String sha256Hex,
    required String filePath,
    required String fileName,
  }) async {
    try {
      await _localStorage.archiveSentChatFile(
        messageId: message.id,
        sha256Hex: sha256Hex,
        fileName: fileName,
        sourcePath: filePath,
        preferredPath: _preferences.localStorageDirectoryPath,
      );
    } catch (_) {}
  }

  Future<Uint8List?> _readLocalAttachmentBytes(ChatMessage message) async {
    final cachedPath = await getCachedAttachmentPath(message);
    return cachedPath == null ? null : File(cachedPath).readAsBytes();
  }

  Future<File> _fullAttachmentCacheFile(ChatMessage message) async {
    String fileName = p.basename(message.fileName ?? 'attachment');
    if (fileName == 'attachment') {
      if (message.isAudioMessage) {
        fileName = 'voice_${message.id}.m4a';
      } else if (message.isImageMessage) {
        fileName = 'image_${message.id}.jpg';
      }
    } else if (message.isAudioMessage && !fileName.contains('.')) {
      fileName = '$fileName.m4a';
    }
    final cacheDirectory = await _localStorage.chatDirectory(
      preferredPath: _preferences.localStorageDirectoryPath,
    );
    await cacheDirectory.create(recursive: true);
    return File(
      p.join(
        cacheDirectory.path,
        '${message.id}_${_localStorage.sanitizeFileName(fileName)}',
      ),
    );
  }

  Future<File> _previewAttachmentCacheFile(ChatMessage message) async {
    final cacheDirectory = await _localStorage.chatDirectory(
      preferredPath: _preferences.localStorageDirectoryPath,
    );
    final previewsDirectory = Directory(
      p.join(cacheDirectory.path, 'previews'),
    );
    await previewsDirectory.create(recursive: true);
    final source = '${message.id}:${message.fileUrl ?? ''}';
    final hash = sha1.convert(utf8.encode(source)).toString();
    return File(p.join(previewsDirectory.path, '${message.id}_$hash.preview'));
  }

  Map<String, dynamic>? _attachmentArchiveMetadata(ChatMessage message) {
    final raw = message.metadata?['attachmentArchive'];
    if (raw is Map<String, dynamic>) {
      return raw;
    }
    if (raw is Map) {
      return Map<String, dynamic>.from(raw);
    }
    return null;
  }

  Future<void> _uploadRestoredFile(
    String messageId,
    String fileName,
    String filePath,
  ) async {
    final formData = FormData.fromMap({
      'file': await MultipartFile.fromFile(filePath, filename: fileName),
    });
    await _apiClient.dio.post<void>(
      '/api/chat/messages/$messageId/rehydrate',
      data: formData,
      options: Options(contentType: 'multipart/form-data'),
    );
  }

  String _downloadUrlFor(String fileUrl) {
    final uri = Uri.parse(fileUrl);
    final segments = List<String>.from(uri.pathSegments);
    if (segments.isNotEmpty && segments.last == 'file') {
      segments[segments.length - 1] = 'download';
      final downloadUri = uri.replace(pathSegments: segments);
      return downloadUri.toString();
    }
    return fileUrl;
  }

  String _inlineUrlFor(String fileUrl) {
    final uri = Uri.tryParse(fileUrl.trim());
    if (uri != null) {
      final segments = List<String>.from(uri.pathSegments);
      if (segments.isNotEmpty && segments.last == 'download') {
        segments[segments.length - 1] = 'file';
        return uri.replace(pathSegments: segments).toString();
      }
    }
    return fileUrl.trim();
  }

  Future<DepartmentSummary> createDepartment({
    required String name,
    required String code,
    String description = '',
    List<String> managers = const [],
  }) async {
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/admin/departments',
      data: {
        'name': name,
        'code': code,
        'description': description,
        'managers': managers,
      },
    );
    return DepartmentSummary.fromJson(
      response.data?['department'] as Map<String, dynamic>,
    );
  }

  Future<DepartmentSummary> updateDepartment({
    required String departmentId,
    required String name,
    required String code,
    String description = '',
    List<String> managers = const [],
  }) async {
    final response = await _apiClient.dio.put<Map<String, dynamic>>(
      '/api/admin/departments/$departmentId',
      data: {
        'name': name,
        'code': code,
        'description': description,
        'managers': managers,
      },
    );
    return DepartmentSummary.fromJson(
      response.data?['department'] as Map<String, dynamic>,
    );
  }

  Future<void> deleteDepartment(String departmentId) async {
    await _apiClient.dio.delete<void>('/api/admin/departments/$departmentId');
  }

  Future<BranchSummary> createBranch({
    required String name,
    required String code,
    String description = '',
  }) async {
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/admin/branches',
      data: {'name': name, 'code': code, 'description': description},
    );
    return BranchSummary.fromJson(
      response.data?['branch'] as Map<String, dynamic>,
    );
  }

  Future<BranchSummary> updateBranch({
    required String branchId,
    required String name,
    required String code,
    String description = '',
  }) async {
    final response = await _apiClient.dio.put<Map<String, dynamic>>(
      '/api/admin/branches/$branchId',
      data: {'name': name, 'code': code, 'description': description},
    );
    return BranchSummary.fromJson(
      response.data?['branch'] as Map<String, dynamic>,
    );
  }

  Future<void> deleteBranch(String branchId) async {
    await _apiClient.dio.delete<void>('/api/admin/branches/$branchId');
  }

  Future<ChatRole> updateRolePermissions({
    required String roleId,
    required ChatPermissionSet permissions,
  }) async {
    final response = await _apiClient.dio.put<Map<String, dynamic>>(
      '/api/admin/roles/$roleId',
      data: {'permissions': permissions.toJson()},
    );

    return ChatRole.fromJson(response.data?['role'] as Map<String, dynamic>);
  }

  Future<ChatConversation> updateManagedConversation({
    required String conversationId,
    String? name,
    String? description,
    List<String>? memberIds,
    List<String>? adminIds,
    bool? isArchived,
    bool? isActive,
  }) async {
    final response = await _apiClient.dio.put<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId',
      data: {
        if (name != null) 'name': name,
        if (description != null) 'description': description,
        if (memberIds != null) 'memberIds': memberIds,
        if (adminIds != null) 'adminIds': adminIds,
        if (isArchived != null) 'isArchived': isArchived,
        if (isActive != null) 'isActive': isActive,
      },
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
  }

  Future<void> deleteManagedConversation(String conversationId) async {
    await deleteConversation(conversationId, deleteForEveryone: true);
  }

Future<ChatConversation> uploadConversationAvatar({
    required String conversationId,
    String? filePath,
    Uint8List? fileBytes,
    String? fileName,
  }) async {
    final token = await _authRepository?.getToken();
    final resolvedFileName = fileName?.trim().isNotEmpty == true
        ? fileName!.trim()
        : (filePath != null ? p.basename(filePath) : 'avatar.jpg');

    final MultipartFile multipartFile;
    if (fileBytes != null) {
      multipartFile = MultipartFile.fromBytes(fileBytes, filename: resolvedFileName);
    } else if (filePath != null && filePath.isNotEmpty) {
      multipartFile = await MultipartFile.fromFile(filePath, filename: resolvedFileName);
    } else {
      throw ArgumentError('Either filePath or fileBytes must be provided');
    }

    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/avatar',
      data: FormData.fromMap({
        'avatar': multipartFile,
      }),
      options: Options(
        headers: {
          if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
        },
        contentType: 'multipart/form-data',
      ),
    );
    final raw = response.data?['data']?['conversation'] ??
        response.data?['conversation'];
    return ChatConversation.fromJson(raw as Map<String, dynamic>);
  }

  Future<ChatConversation> removeConversationAvatar(String conversationId) async {
    final token = await _authRepository?.getToken();
    final response = await _apiClient.dio.delete<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/avatar',
      options: Options(
        headers: {
          if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
        },
      ),
    );
    final raw = response.data?['data']?['conversation'] ??
        response.data?['conversation'];
    return ChatConversation.fromJson(raw as Map<String, dynamic>);
  }

  Future<ChatConversation> addGroupMembers({
    required String conversationId,
    required List<String> userIds,
  }) async {
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/members',
      data: {'userIds': userIds},
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
  }

  Future<ChatConversation> removeGroupMember({
    required String conversationId,
    required String userId,
  }) async {
    final response = await _apiClient.dio.delete<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/members/$userId',
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
  }

  Future<ChatConversation> promoteGroupAdmin({
    required String conversationId,
    required String userId,
  }) async {
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/admins/$userId',
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
  }

  Future<ChatConversation> demoteGroupAdmin({
    required String conversationId,
    required String userId,
  }) async {
    final response = await _apiClient.dio.delete<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/admins/$userId',
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
  }

  Future<ChatConversation> blockGroupMember({
    required String conversationId,
    required String userId,
  }) async {
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/blocked-members/$userId',
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
  }

  Future<ChatConversation> unblockGroupMember({
    required String conversationId,
    required String userId,
  }) async {
    final response = await _apiClient.dio.delete<Map<String, dynamic>>(
      '/api/chat/conversations/$conversationId/blocked-members/$userId',
    );
    return ChatConversation.fromJson(
      response.data?['conversation'] as Map<String, dynamic>,
    );
  }

  // --- Chat Folders ---
  Future<List<ChatFolder>> getFolders() async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/chat/folders',
    );
    final data = response.data?['data'] as List?;
    if (data == null) return [];
    return data
        .map((json) => ChatFolder.fromJson(json as Map<String, dynamic>))
        .toList();
  }

  Future<ChatFolder> createFolder({
    required String name,
    String? icon,
    List<String> conversationIds = const [],
  }) async {
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/chat/folders',
      data: {
        'name': name,
        if (icon != null) 'icon': icon,
        'conversationIds': conversationIds,
      },
    );
    return ChatFolder.fromJson(response.data?['data'] as Map<String, dynamic>);
  }

  Future<ChatFolder> updateFolder({
    required String folderId,
    String? name,
    String? icon,
    List<String>? conversationIds,
  }) async {
    final response = await _apiClient.dio.put<Map<String, dynamic>>(
      '/api/chat/folders/$folderId',
      data: {
        if (name != null) 'name': name,
        if (icon != null) 'icon': icon,
        if (conversationIds != null) 'conversationIds': conversationIds,
      },
    );
    return ChatFolder.fromJson(response.data?['data'] as Map<String, dynamic>);
  }

  Future<ChatFolder> updateFolderMembership({
    required String folderId,
    required String conversationId,
    required bool add,
  }) async {
    final response = await _apiClient.dio.patch<Map<String, dynamic>>(
      '/api/chat/folders/$folderId/membership',
      data: {
        'conversationId': conversationId,
        'action': add ? 'add' : 'remove',
      },
    );
    return ChatFolder.fromJson(response.data?['data'] as Map<String, dynamic>);
  }

  Future<void> deleteFolder(String folderId) async {
    await _apiClient.dio.delete<void>('/api/chat/folders/$folderId');
  }

  Future<List<ChatFolder>> reorderFolders(List<String> folderIds) async {
    final response = await _apiClient.dio.put<Map<String, dynamic>>(
      '/api/chat/folders/reorder',
      data: {'folderIds': folderIds},
    );
    final data = response.data?['data'] as List?;
    if (data == null) return [];
    return data
        .map((json) => ChatFolder.fromJson(json as Map<String, dynamic>))
        .toList();
  }

  Future<Map<String, dynamic>> getReadReceipts(String messageId) async {
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      "/api/chat/messages/$messageId/read-receipts",
    );
    return response.data?["data"] as Map<String, dynamic>? ?? {};
  }

  Future<File> downloadPollExport(String messageId) async {
    final response = await _apiClient.dio.get<List<int>>(
      "/api/chat/messages/$messageId/poll/export",
      options: Options(responseType: ResponseType.bytes),
    );
    final bytes = response.data;
    if (bytes == null) throw Exception("Failed to download export");
    final directory = await _localStorage.chatDirectory(
      preferredPath: _preferences.localStorageDirectoryPath,
    );
    final disposition = response.headers.value("content-disposition") ?? "";
    String filename = "poll_export_$messageId.xlsx";
    if (disposition.contains("filename=")) {
      filename = disposition
          .split("filename=")
          .last
          .replaceAll("\"", "")
          .trim();
    }
    // Content-Disposition is server-controlled: keep the file inside our folder.
    final file = File(p.join(directory.path, pathSafeAttachmentName(filename)));
    await file.writeAsBytes(bytes);
    return file;
  }

  Future<Map<String, dynamic>> fetchUserStickers() async {
    final response =
        await _apiClient.dio.get<Map<String, dynamic>>("/api/chat/stickers");
    return response.data ?? const <String, dynamic>{};
  }

  Future<void> syncUserStickers({
    required List<Map<String, dynamic>> stickers,
    required List<Map<String, dynamic>> packs,
  }) async {
    await _apiClient.dio.put<void>(
      "/api/chat/stickers",
      data: {
        "stickers": stickers,
        "packs": packs,
      },
    );
  }

  Future<void> saveUserSticker(Map<String, dynamic> sticker) async {
    await _apiClient.dio.post<void>(
      "/api/chat/stickers",
      data: sticker,
    );
  }

  Future<void> deleteUserSticker(String stickerId) async {
    await _apiClient.dio.delete<void>("/api/chat/stickers/$stickerId");
  }
}
