import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'emoji_text.dart';

/// Downloads Google's Noto animated emoji (Lottie JSON, CC BY 4.0) on first
/// use and keeps them on disk, so each emoji costs the network once per
/// device. Emoji Noto has no animation for are remembered too, and after a
/// network failure nothing is fetched for a couple of minutes.
class NotoEmojiCache {
  NotoEmojiCache._();

  static final NotoEmojiCache instance = NotoEmojiCache._();

  static const _baseUrl = 'https://fonts.gstatic.com/s/e/notoemoji/latest';
  static const _maxBytes = 2 * 1024 * 1024;

  final Map<String, Future<Uint8List?>> _loads = {};
  Future<Directory>? _dir;
  DateTime? _offlineUntil;

  @visibleForTesting
  http.Client? client;

  @visibleForTesting
  Directory? directoryOverride;

  Future<Directory> _directory() => _dir ??= () async {
    final base = directoryOverride ?? await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/noto_emoji');
    await dir.create(recursive: true);
    return dir;
  }();

  /// The Lottie JSON bytes for [emoji], or null when it has no animation or
  /// cannot be fetched right now.
  Future<Uint8List?> load(String emoji) {
    final code = notoEmojiCode(emoji);
    if (code.isEmpty) return Future.value(null);
    return _loads.putIfAbsent(code, () => _load(code));
  }

  Future<Uint8List?> _load(String code) async {
    try {
      final dir = await _directory();
      final file = File('${dir.path}/$code.json');
      if (await file.exists()) return await file.readAsBytes();
      final missing = File('${dir.path}/$code.missing');
      if (await missing.exists()) return null;
      final offlineUntil = _offlineUntil;
      if (offlineUntil != null && DateTime.now().isBefore(offlineUntil)) {
        _loads.remove(code);
        return null;
      }

      final response = await (client ??= http.Client())
          .get(Uri.parse('$_baseUrl/$code/lottie.json'))
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 404 || response.statusCode == 403) {
        await missing.writeAsString('');
        return null;
      }
      final bytes = response.bodyBytes;
      if (response.statusCode != 200 ||
          bytes.isEmpty ||
          bytes.length > _maxBytes ||
          bytes.first != 0x7B /* { */ ) {
        _loads.remove(code);
        return null;
      }
      final temp = File('${file.path}.part');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
      return bytes;
    } on SocketException {
      _markOffline(code);
      return null;
    } on TimeoutException {
      _markOffline(code);
      return null;
    } on http.ClientException {
      _markOffline(code);
      return null;
    } catch (_) {
      _loads.remove(code);
      return null;
    }
  }

  void _markOffline(String code) {
    _offlineUntil = DateTime.now().add(const Duration(minutes: 2));
    _loads.remove(code);
  }
}
