import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../shared/models/app_user.dart';
import '../../../shared/providers/providers.dart';

final conversationAppearanceProvider = AsyncNotifierProvider.autoDispose.family<
    ConversationAppearanceController, ChatPreferences?, String>(
  ConversationAppearanceController.new,
);

class ConversationAppearanceController
    extends AutoDisposeFamilyAsyncNotifier<ChatPreferences?, String> {
  String? _storageKey;

  @override
  Future<ChatPreferences?> build(String conversationId) async {
    final userId = ref.watch(currentUserProvider.select((user) => user?.id));
    final server = ref.watch(apiBaseUrlControllerProvider).valueOrNull;
    if (userId == null || server == null) {
      _storageKey = null;
      return null;
    }
    final key = 'chat_appearance:${jsonEncode([server, userId, conversationId])}';
    _storageKey = key;
    ref.onDispose(() {
      if (_storageKey == key) _storageKey = null;
    });
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(key);
    if (saved == null) return null;
    try {
      return ChatPreferences.fromJson(jsonDecode(saved) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> save(ChatPreferences? appearance) async {
    final key = _storageKey;
    if (key == null) throw StateError('Conversation appearance unavailable');
    final prefs = await SharedPreferences.getInstance();
    final saved = appearance == null
        ? await prefs.remove(key)
        : await prefs.setString(key, jsonEncode(appearance.toJson()));
    if (!saved) throw StateError('Conversation appearance could not be saved');
    if (_storageKey == key) state = AsyncData(appearance);
  }
}
