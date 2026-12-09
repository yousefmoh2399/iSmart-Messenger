import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../shared/services/web_platform_bridge.dart' as web_bridge;
import '../models/chat_models.dart';

class ChatLocalCache {
  ChatLocalCache() : _scope = null, _userId = null;

  ChatLocalCache.forAccount({required String serverUrl, required String userId})
    : _scope = 'offline-chat-${_hash(jsonEncode([serverUrl, userId]))}',
      _userId = userId;

  static const legacyProfileServerKey = 'desktop_cached_profile_server_v2';
  static const String _keyPrefix = 'chat_cache_';
  static const _legacyOwnerKey = 'chat_cache_legacy_owner_v2';
  final String? _scope;
  final String? _userId;

  static String _hash(String value) =>
      sha256.convert(utf8.encode(value)).toString().substring(0, 48);

  String _localKey(String key) =>
      _scope == null ? '$_keyPrefix$key' : '$_keyPrefix${_scope}_$key';

  String _privateKey(String key) => '${_scope!}-${_hash(key)}';

  bool get _hasPrivateStorage => _scope != null && web_bridge.isElectron();

  Future<void> bindLegacyCache() async {
    await _allowsLegacyCache(await SharedPreferences.getInstance());
  }

  Future<bool> _allowsLegacyCache(SharedPreferences prefs) async {
    final scope = _scope;
    if (scope == null) return false;
    final owner = prefs.getString(_legacyOwnerKey);
    if (owner != null) return owner == scope;
    if (prefs.containsKey(legacyProfileServerKey)) return false;
    final storedProfile = prefs.getString('desktop_cached_authenticated_user');
    if (storedProfile == null) return false;
    try {
      final profile = jsonDecode(storedProfile);
      if (profile is! Map || profile['id']?.toString() != _userId) return false;
      return prefs.setString(_legacyOwnerKey, scope);
    } on FormatException {
      return false;
    }
  }

  Future<void> saveRawJson(String key, Map<String, dynamic> data) async {
    try {
      final encoded = jsonEncode(data);
      final prefs = await SharedPreferences.getInstance();
      if (_hasPrivateStorage) {
        try {
          if (await web_bridge.secureStoreSet(_privateKey(key), encoded)) {
            if (prefs.containsKey(_localKey(key))) await prefs.remove(_localKey(key));
            return;
          }
        } catch (_) {}
      }
      await prefs.setString(_localKey(key), encoded);
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> loadRawJson(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final local = prefs.getString(_localKey(key));
      if (local != null) return jsonDecode(local) as Map<String, dynamic>;
      if (_hasPrivateStorage) {
        try {
          final value = await web_bridge.secureStoreGet(_privateKey(key));
          if (value != null) return jsonDecode(value) as Map<String, dynamic>;
        } catch (_) {}
      }
      if (!await _allowsLegacyCache(prefs)) return null;
      final jsonStr = prefs.getString('$_keyPrefix$key');
      if (jsonStr == null) return null;
      final data = jsonDecode(jsonStr) as Map<String, dynamic>;
      await saveRawJson(key, data);
      return data;
    } catch (_) {
      return null;
    }
  }

  /// Removes a single key from the cache.
  Future<void> deleteRawJson(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_localKey(key));
      if (await _allowsLegacyCache(prefs)) await prefs.remove('$_keyPrefix$key');
      if (_hasPrivateStorage) await web_bridge.secureStoreDelete(_privateKey(key));
    } catch (_) {}
  }

  /// Removes every key that starts with [_keyPrefix] from SharedPreferences.
  Future<void> clearAll() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final scope = _scope;
      final prefix = scope == null ? _keyPrefix : '$_keyPrefix${scope}_';
      final keysToRemove = prefs.getKeys().where((k) => k.startsWith(prefix)).toList();
      for (final k in keysToRemove) {
        await prefs.remove(k);
      }
      if (_hasPrivateStorage) await web_bridge.secureStoreDelete(_scope!);
    } catch (_) {}
  }

  Future<void> saveConversations(List<ChatConversation> conversations) async {
    await saveRawJson('conversations', {
      'conversations': conversations
          .map((conversation) => conversation.toJson())
          .toList(),
    });
  }

  Future<List<ChatConversation>?> loadConversations() async {
    final cached = await loadRawJson('conversations');
    final raw = cached?['conversations'];
    if (raw is! List) return null;
    return raw
        .whereType<Map>()
        .map(
          (entry) =>
              ChatConversation.fromJson(Map<String, dynamic>.from(entry)),
        )
        .toList();
  }

  Future<void> saveUsers(List<ChatDirectoryUser> users) async {
    await saveRawJson('users_directory', {
      'users': users.map((user) => user.toJson()).toList(),
    });
  }

  Future<List<ChatDirectoryUser>?> loadUsers() async {
    final cached = await loadRawJson('users_directory');
    final raw = cached?['users'];
    if (raw is! List) return null;
    return raw
        .whereType<Map>()
        .map(
          (entry) =>
              ChatDirectoryUser.fromJson(Map<String, dynamic>.from(entry)),
        )
        .toList();
  }

  Future<void> saveDepartments(List<DepartmentSummary> departments) async {
    await saveRawJson('departments', {
      'departments': departments.map((d) => d.toJson()).toList(),
    });
  }

  Future<List<DepartmentSummary>?> loadDepartments() async {
    final cached = await loadRawJson('departments');
    final raw = cached?['departments'];
    if (raw is! List) return null;
    return raw
        .whereType<Map>()
        .map(
          (entry) =>
              DepartmentSummary.fromJson(Map<String, dynamic>.from(entry)),
        )
        .toList();
  }

  Future<void> saveBranches(List<BranchSummary> branches) async {
    await saveRawJson('branches', {
      'branches': branches.map((b) => b.toJson()).toList(),
    });
  }

  Future<List<BranchSummary>?> loadBranches() async {
    final cached = await loadRawJson('branches');
    final raw = cached?['branches'];
    if (raw is! List) return null;
    return raw
        .whereType<Map>()
        .map(
          (entry) =>
              BranchSummary.fromJson(Map<String, dynamic>.from(entry)),
        )
        .toList();
  }

  Future<void> saveMessages(
    String conversationId,
    ChatMessagesPage page,
  ) async {
    await saveRawJson('messages_$conversationId', {
      'messages': page.messages.map((message) => message.toJson()).toList(),
      'meta': {
        'nextCursor': page.nextCursor,
        'hasMore': page.hasMore,
        'limit': page.limit,
      },
    });
  }

  Future<ChatMessagesPage?> loadMessages(String conversationId) async {
    final cached = await loadRawJson('messages_$conversationId');
    final raw = cached?['messages'];
    if (raw is! List) return null;
    final meta = cached?['meta'] is Map
        ? Map<String, dynamic>.from(cached!['meta'] as Map)
        : const <String, dynamic>{};
    return ChatMessagesPage(
      messages: raw
          .whereType<Map>()
          .map(
            (entry) => ChatMessage.fromJson(Map<String, dynamic>.from(entry)),
          )
          .toList(),
      nextCursor: meta['nextCursor'] as String?,
      hasMore: meta['hasMore'] == true,
      limit: (meta['limit'] as num?)?.toInt() ?? 40,
    );
  }

  Future<void> clearConversationMessages(String conversationId) async {
    await deleteRawJson('messages_$conversationId');
  }

  Future<void> removeConversation(String conversationId) async {
    await clearConversationMessages(conversationId);
    final conversations = await loadConversations();
    if (conversations != null) {
      final updated =
          conversations.where((c) => c.id != conversationId).toList();
      await saveConversations(updated);
    }
  }

  Future<void> saveOutboxItems(List<Map<String, dynamic>> items) async {
    await saveRawJson('outbox_queue', {'items': items});
  }

  Future<List<Map<String, dynamic>>?> loadOutboxItems() async {
    final cached = await loadRawJson('outbox_queue');
    final raw = cached?['items'];
    if (raw is! List) return null;
    return raw
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList();
  }
}
