import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../shared/models/app_user.dart';

class AuthRepository {
  AuthRepository(
    this._apiClient, {
    this.onSessionCredentialsChanged,
    this.onSessionCleared,
  });

  final ApiClient _apiClient;
  final VoidCallback? onSessionCredentialsChanged;
  final VoidCallback? onSessionCleared;
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
  );
  Future<Map<String, String>>? _tokenRefreshFuture;
  DateTime? _lastSuccessfulRefreshAt;
  String? _lastSuccessfulRefreshAccessToken;

  static const _sessionKey = 'auth_session_v1';
  static const _tokenKey = 'auth_token';
  static const _refreshTokenKey = 'refresh_token';
  static const _rememberUsernameKey = 'remembered_username';
  static const _rememberUserEnabledKey = 'remember_username_enabled';
  static const _deviceUidKey = 'mobile_update_device_uid';
  static const _cachedUserKey = 'cached_authenticated_user';

  int _latestLoginAttemptId = 0;

  StoredAuthSession? _cachedSession;
  bool _isSessionLoaded = false;
  static Future<void> _storageTail = Future<void>.value();

  Future<T> _withStorage<T>(Future<T> Function() operation) {
    final result = _storageTail.then((_) => operation());
    _storageTail = result.then<void>((_) {}, onError: (_, __) {});
    return result;
  }

  Future<StoredAuthSession?> _readSession() {
    if (_isSessionLoaded) return Future.value(_cachedSession);
    return _withStorage(() async {
      if (!_isSessionLoaded) {
        _cachedSession = await _loadStoredSession();
        _isSessionLoaded = true;
      }
      return _cachedSession;
    });
  }

  static StoredAuthSession? _decodeSession(String? value) {
    if (value == null || value.isEmpty) return null;
    try {
      final decoded = jsonDecode(value);
      if (decoded is! Map<String, dynamic>) return null;
      if ([
        'accessToken',
        'refreshToken',
        'userId',
      ].any((key) => decoded[key] != null && decoded[key] is! String)) {
        return null;
      }
      return StoredAuthSession.fromJson(decoded);
    } on FormatException {
      return null;
    }
  }

  static String _originOf(String baseUrl) => Uri.parse(baseUrl).origin;
  String get _serverOrigin => _originOf(_apiClient.dio.options.baseUrl);

  static Future<String?> readStoredAccessToken({
    required String serverBaseUrl,
  }) async {
    final session = _decodeSession(await _storage.read(key: _sessionKey));
    if (session == null ||
        session.serverOrigin != _originOf(serverBaseUrl) ||
        session.accessToken.isEmpty) {
      return null;
    }
    return session.accessToken;
  }

  Future<StoredAuthSession?> _loadStoredSession() async {
    final currentValue = await _storage.read(key: _sessionKey);
    if (currentValue != null) {
      final current = _decodeSession(currentValue);
      if (current != null && current.serverOrigin == null) {
        await _persistSession(current);
        return _cachedSession;
      }
      await _removeUnencryptedCredentials();
      return current?.serverOrigin == _serverOrigin ? current : null;
    }

    final legacyAccess = await _storage.read(key: _tokenKey);
    final legacyRefresh = await _storage.read(key: _refreshTokenKey);
    final StoredAuthSession? legacy;
    if (legacyAccess != null || legacyRefresh != null) {
      legacy = StoredAuthSession(
        accessToken: legacyAccess ?? '',
        refreshToken: legacyRefresh ?? '',
        userId: '',
        generation: 0,
      );
    } else {
      final prefs = await SharedPreferences.getInstance();
      legacy =
          _decodeSession(prefs.getString(_sessionKey)) ??
          _decodeSession(prefs.getString('auth_session'));
    }
    if (legacy != null) await _persistSession(legacy);
    return _cachedSession;
  }

  Future<void> _writeSession(
    StoredAuthSession session, {
    StoredAuthSession? replacing,
  }) => _withStorage(() async {
    if (replacing != null) {
      final onDisk = _decodeSession(await _storage.read(key: _sessionKey));
      if (!identical(_cachedSession, replacing) ||
          onDisk?.serverOrigin != _serverOrigin ||
          onDisk?.accessToken != replacing.accessToken ||
          onDisk?.refreshToken != replacing.refreshToken) {
        throw const ApiException(
          'تغيّرت الجلسة أثناء التجديد.',
          statusCode: 409,
        );
      }
    }
    await _persistSession(session);
  });

  Future<void> _persistSession(StoredAuthSession session) async {
    final boundSession = StoredAuthSession(
      accessToken: session.accessToken,
      refreshToken: session.refreshToken,
      userId: session.userId,
      generation: session.generation,
      serverOrigin: _serverOrigin,
    );
    await _storage.write(
      key: _sessionKey,
      value: jsonEncode(boundSession.toJson()),
    );
    _cachedSession =
        session.accessToken.isNotEmpty || session.refreshToken.isNotEmpty
        ? boundSession
        : null;
    _isSessionLoaded = true;
    try {
      await _storage.delete(key: _tokenKey);
      await _storage.delete(key: _refreshTokenKey);
    } catch (_) {}
    await _removeUnencryptedCredentials();
  }

  static Future<void> _removeUnencryptedCredentials() async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in [
      _sessionKey,
      'auth_session',
      _tokenKey,
      _refreshTokenKey,
    ]) {
      await prefs.remove(key);
    }
  }

  Future<String> _loadOrCreateDeviceUid() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_deviceUidKey);
    if (existing != null && existing.trim().isNotEmpty) {
      return existing.trim();
    }
    final created = const Uuid().v4();
    await prefs.setString(_deviceUidKey, created);
    return created;
  }

  Future<String> getDeviceUid() => _loadOrCreateDeviceUid();

  Future<Map<String, String>> _buildDeviceMetadata() async {
    final deviceUid = await _loadOrCreateDeviceUid();
    String platform = 'android';
    String deviceName = 'هاتف Android';
    if (kIsWeb) {
      platform = 'web';
      deviceName = 'متصفح الويب';
    } else {
      try {
        final os = Platform.operatingSystem.toLowerCase();
        final host = Platform.localHostname.trim();
        final cleanHost =
            (host.isNotEmpty &&
                host.toLowerCase() != 'localhost' &&
                host.toLowerCase() != 'android')
            ? host
            : '';
        if (os == 'android') {
          platform = 'android';
          deviceName = cleanHost.isNotEmpty
              ? 'هاتف Android ($cleanHost)'
              : 'هاتف Android';
        } else if (os == 'ios') {
          platform = 'ios';
          deviceName = cleanHost.isNotEmpty
              ? 'جهاز iPhone ($cleanHost)'
              : 'جهاز iPhone / iPad';
        } else if (os == 'windows') {
          platform = 'windows';
          deviceName = cleanHost.isNotEmpty
              ? 'كمبيوتر Windows ($cleanHost)'
              : 'كمبيوتر المكتب Windows';
        } else if (os == 'macos') {
          platform = 'macos';
          deviceName = cleanHost.isNotEmpty
              ? 'جهاز Mac ($cleanHost)'
              : 'جهاز Mac';
        } else if (os == 'linux') {
          platform = 'linux';
          deviceName = cleanHost.isNotEmpty
              ? 'جهاز Linux ($cleanHost)'
              : 'جهاز Linux';
        }
      } catch (_) {}
    }

    String appVersion = '1.2.9';
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      if (packageInfo.version.trim().isNotEmpty) {
        appVersion = packageInfo.version.trim();
      }
    } catch (_) {}

    return <String, String>{
      'deviceUid': deviceUid,
      'platform': platform,
      'deviceName': deviceName,
      'appVersion': appVersion,
    };
  }

  void _notifySessionCredentialsChanged() {
    onSessionCredentialsChanged?.call();
  }

  Future<void> _clearSession({StoredAuthSession? replacing}) async {
    await _writeSession(
      const StoredAuthSession(
        accessToken: '',
        refreshToken: '',
        userId: '',
        generation: 0,
      ),
      replacing: replacing,
    );
    await _clearCachedUser();
    _notifySessionCredentialsChanged();
    onSessionCleared?.call();
  }

  bool _isConfirmedRevocation(Object error) {
    if (error is DioException) {
      final response = error.response;
      if (response == null) {
        // Network drop, connection reset, or timeout - definitely NOT a revocation!
        return false;
      }
      final statusCode = response.statusCode;
      return statusCode == 401 || statusCode == 403;
    }
    if (error is ApiException) {
      final code = error.statusCode;
      return code == 401 || code == 403;
    }
    return false;
  }

  Future<AppUser?> restoreSession() async {
    final token = await getToken();
    if (token == null || token.isEmpty) {
      return null;
    }
    final gen = await getGeneration();
    final cachedUser = await loadCachedUser();
    if (cachedUser != null) {
      // Offline-first: return cached user IMMEDIATELY for instant WhatsApp-like launch!
      unawaited(() async {
        try {
          final user = await fetchCurrentUser(token: token, generation: gen);
          await _saveCachedUser(user);
        } catch (error) {
          final mapped = _apiClient.mapError(error);
          if (mapped.isUnauthorized) {
            try {
              final refreshed = await refreshToken();
              final refreshedToken = refreshed['token'] ?? await getToken();
              if (refreshedToken != null && refreshedToken.isNotEmpty) {
                final newGen = await getGeneration();
                final user = await fetchCurrentUser(
                  token: refreshedToken,
                  generation: newGen,
                );
                await _saveCachedUser(user);
              }
            } catch (refreshError) {
              final refreshMapped = _apiClient.mapError(refreshError);
              if (refreshMapped.isUnauthorized &&
                  _isConfirmedRevocation(refreshError)) {
                await _clearSession();
              }
            }
          }
        }
      }());
      return cachedUser;
    }
    try {
      final user = await fetchCurrentUser(token: token, generation: gen);
      await _saveCachedUser(user);
      return user;
    } catch (error) {
      final mapped = _apiClient.mapError(error);
      if (mapped.isUnauthorized) {
        try {
          final refreshed = await refreshToken();
          final refreshedToken = refreshed['token'] ?? await getToken();
          if (refreshedToken != null && refreshedToken.isNotEmpty) {
            final newGen = await getGeneration();
            final user = await fetchCurrentUser(
              token: refreshedToken,
              generation: newGen,
            );
            await _saveCachedUser(user);
            return user;
          }
        } catch (refreshError) {
          final refreshMapped = _apiClient.mapError(refreshError);
          if (refreshMapped.isUnauthorized &&
              _isConfirmedRevocation(refreshError)) {
            await _clearSession();
            return null;
          }
          if (cachedUser != null) {
            return cachedUser;
          }
          return null;
        }

        if (cachedUser != null) {
          return cachedUser;
        }
        await _clearSession();
        return null;
      }

      if (cachedUser != null) {
        return cachedUser;
      }
      throw mapped;
    }
  }

  Future<AppUser> login({
    required String username,
    required String password,
    bool rememberUsername = false,
  }) async {
    final attemptId = ++_latestLoginAttemptId;
    try {
      final meta = await _buildDeviceMetadata();
      final cancelToken = CancelToken();
      final deadline = Timer(
        const Duration(seconds: 20),
        () => cancelToken.cancel('Login deadline elapsed'),
      );
      late final Response<Map<String, dynamic>> response;
      try {
        response = await _apiClient.dio.post<Map<String, dynamic>>(
          '/api/auth/login',
          cancelToken: cancelToken,
          data: {
            'username': username,
            'password': password,
            'deviceUid': meta['deviceUid'],
            'deviceName': meta['deviceName'],
            'platform': meta['platform'],
            'appVersion': meta['appVersion'],
          },
        );
      } on DioException catch (error) {
        if (cancelToken.isCancelled ||
            const {
              DioExceptionType.connectionTimeout,
              DioExceptionType.sendTimeout,
              DioExceptionType.receiveTimeout,
            }.contains(error.type)) {
          throw const ApiException(
            'انتهت مهلة انتظار رد تسجيل الدخول. أعد المحاولة.',
          );
        }
        rethrow;
      } finally {
        deadline.cancel();
      }

      final token = response.data?['token'] as String?;
      final refreshTokenVal = response.data?['refreshToken'] as String?;
      if (token == null ||
          token.isEmpty ||
          refreshTokenVal == null ||
          refreshTokenVal.isEmpty) {
        throw const ApiException(
          'استجابة تسجيل الدخول غير صالحة من الخادم.',
          statusCode: 500,
        );
      }

      if (attemptId != _latestLoginAttemptId) {
        throw const StaleLoginAttemptException();
      }

      final previousUser = await loadCachedUser();

      // Atomic Session Swap
      await _writeSession(
        StoredAuthSession(
          accessToken: token,
          refreshToken: refreshTokenVal,
          userId: response.data?['user']?['id'] as String? ?? '',
          generation: 0,
        ),
      );

      await _saveRememberedUsername(username, rememberUsername);
      final user = AppUser.fromJson(
        response.data?['user'] as Map<String, dynamic>,
      );
      await _saveCachedUser(user);

      if (previousUser != null && previousUser.id != user.id) {
        await _clearUserSpecificCaches();
      }

      _notifySessionCredentialsChanged();
      return user;
    } catch (error) {
      if (error is StaleLoginAttemptException) {
        rethrow;
      }
      throw _apiClient.mapError(error);
    }
  }

  Future<void> _clearUserSpecificCaches() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs.getKeys();
      for (final key in keys) {
        if (key.startsWith('chat_pref_') ||
            key.startsWith('printer_pref_') ||
            key.contains('_cache_')) {
          await prefs.remove(key);
        }
      }
    } catch (_) {}
  }

  Future<String?> getToken() async {
    try {
      final session = await _readSession();
      return session?.accessToken.isNotEmpty == true
          ? session!.accessToken
          : null;
    } catch (e) {
      debugPrint('AuthRepository: error reading token: $e');
      if (e is ApiException) rethrow;
      return null;
    }
  }

  Future<String?> getValidToken({
    Duration refreshBefore = const Duration(minutes: 2),
  }) async {
    final token = await getToken();
    if (token == null || token.isEmpty) {
      return null;
    }
    if (!_isTokenExpiringSoon(token, refreshBefore)) {
      return token;
    }
    if (_wasJustRefreshed(token)) {
      return token;
    }

    try {
      final refreshed = await refreshToken();
      return refreshed['token'] ?? await getToken();
    } catch (error) {
      if (error is ApiException && error.isUnauthorized) {
        rethrow;
      }
      if (!_isTokenFullyExpired(token)) {
        return token;
      }
      final fallbackToken = await getToken();
      if (fallbackToken != null && fallbackToken.isNotEmpty) {
        return fallbackToken;
      }
      rethrow;
    }
  }

  Future<String?> getRefreshToken() async {
    try {
      final session = await _readSession();
      return session?.refreshToken.isNotEmpty == true
          ? session!.refreshToken
          : null;
    } catch (e) {
      debugPrint('AuthRepository: error reading refresh token: $e');
      if (e is ApiException) rethrow;
      return null;
    }
  }

  Future<Map<String, String>> refreshToken() async {
    if (_tokenRefreshFuture != null) {
      return _tokenRefreshFuture!;
    }
    _tokenRefreshFuture = _refreshTokenInternal();
    try {
      return await _tokenRefreshFuture!;
    } finally {
      _tokenRefreshFuture = null;
    }
  }

  Future<Map<String, String>> _refreshTokenInternal() async {
    final refreshingSession = await _readSession();
    final rToken = refreshingSession?.refreshToken;
    if (rToken == null || rToken.trim().isEmpty) {
      throw const ApiException(
        'لا يوجد رمز تجديد الجلسة. سجّل الدخول مرة أخرى.',
        statusCode: 401,
      );
    }

    try {
      final meta = await _buildDeviceMetadata();
      final response = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/auth/refresh',
        data: {
          'refreshToken': rToken,
          'deviceUid': meta['deviceUid'],
          'deviceName': meta['deviceName'],
          'platform': meta['platform'],
          'appVersion': meta['appVersion'],
        },
      );

      final newToken = response.data?['token'] as String?;
      final newRefreshToken = response.data?['refreshToken'] as String?;
      if (newToken == null ||
          newToken.isEmpty ||
          newRefreshToken == null ||
          newRefreshToken.isEmpty) {
        throw const ApiException(
          'استجابة تجديد الجلسة غير صالحة من الخادم.',
          statusCode: 500,
        );
      }

      await _writeSession(
        StoredAuthSession(
          accessToken: newToken,
          refreshToken: newRefreshToken,
          userId: refreshingSession!.userId,
          generation: refreshingSession.generation + 1,
        ),
        replacing: refreshingSession,
      );
      _notifySessionCredentialsChanged();
      _lastSuccessfulRefreshAt = DateTime.now().toUtc();
      _lastSuccessfulRefreshAccessToken = newToken;

      return {'token': newToken, 'refreshToken': newRefreshToken};
    } catch (error) {
      final mapped = _apiClient.mapError(error);
      if (identical(_cachedSession, refreshingSession) &&
          mapped.isUnauthorized &&
          _isConfirmedRevocation(error)) {
        await _clearSession(replacing: refreshingSession);
      }
      throw mapped;
    }
  }

  bool _wasJustRefreshed(String token) {
    final refreshedAt = _lastSuccessfulRefreshAt;
    return _lastSuccessfulRefreshAccessToken == token &&
        refreshedAt != null &&
        DateTime.now().toUtc().difference(refreshedAt) <
            const Duration(seconds: 15);
  }

  bool _isTokenFullyExpired(String token) {
    return _isTokenExpiringSoon(token, Duration.zero);
  }

  bool _isTokenExpiringSoon(String token, Duration refreshBefore) {
    try {
      final parts = token.split('.');
      if (parts.length < 2) {
        return true;
      }
      final normalized = base64Url.normalize(parts[1]);
      final payload =
          jsonDecode(utf8.decode(base64Url.decode(normalized)))
              as Map<String, dynamic>;
      final exp = payload['exp'];
      if (exp is! num) {
        return true;
      }
      final expiry = DateTime.fromMillisecondsSinceEpoch(
        exp.toInt() * 1000,
        isUtc: true,
      );
      var effectiveRefreshBefore = refreshBefore;
      final iat = payload['iat'];
      if (iat is num) {
        final issuedAt = DateTime.fromMillisecondsSinceEpoch(
          iat.toInt() * 1000,
          isUtc: true,
        );
        final tokenLifetime = expiry.difference(issuedAt);
        if (tokenLifetime > Duration.zero) {
          final proportionalWindow = Duration(
            milliseconds: (tokenLifetime.inMilliseconds / 5).round(),
          );
          if (proportionalWindow < effectiveRefreshBefore) {
            effectiveRefreshBefore = proportionalWindow;
          }
        }
      }
      final syncedNow = DateTime.now().toUtc().add(ApiClient.serverTimeOffset);
      return expiry.isBefore(syncedNow.add(effectiveRefreshBefore));
    } catch (_) {
      return true;
    }
  }

  Future<AppUser> fetchCurrentUser({
    String? token,
    int? generation,
    String requestSource = 'appBootstrap',
  }) async {
    final resolvedToken = token ?? await getToken();
    final normalizedToken = resolvedToken?.trim();
    if (normalizedToken == null ||
        normalizedToken.isEmpty ||
        normalizedToken.toLowerCase() == 'null') {
      throw const ApiException(
        'Missing authentication token.',
        statusCode: 401,
      );
    }
    final resolvedGen = generation ?? (await getGeneration());
    final response = await _apiClient.dio.get<Map<String, dynamic>>(
      '/api/users/me',
      options: Options(
        headers: {'Authorization': 'Bearer $normalizedToken'},
        extra: {
          'tokenGenerationUsed': resolvedGen,
          'requestSource': requestSource,
        },
      ),
    );
    final user = AppUser.fromJson(
      response.data?['user'] as Map<String, dynamic>,
    );
    await _saveCachedUser(user);
    return user;
  }

  Future<AppUser> updateProfile({
    required String fullName,
    String? jobTitle,
    String? password,
  }) async {
    final token = await getToken();
    String? deviceUid;
    try {
      deviceUid = await _loadOrCreateDeviceUid();
    } catch (_) {}

    final response = await _apiClient.dio.put<Map<String, dynamic>>(
      '/api/users/me',
      data: {
        'fullName': fullName,
        if (jobTitle != null) 'jobTitle': jobTitle,
        if (password != null && password.trim().isNotEmpty)
          'password': password,
        if (deviceUid != null && deviceUid.isNotEmpty) 'deviceUid': deviceUid,
      },
      options: Options(headers: {'Authorization': 'Bearer $token'}),
    );
    final userRaw = response.data?['user'] ?? response.data;
    final user = AppUser.fromJson(userRaw as Map<String, dynamic>);
    final newToken = response.data?['token'] as String?;
    final newRefreshToken = response.data?['refreshToken'] as String?;
    if (newToken != null && newRefreshToken != null) {
      final currentSession = await _readSession();
      final nextGen = (currentSession?.generation ?? 0) + 1;
      await _writeSession(
        StoredAuthSession(
          accessToken: newToken,
          refreshToken: newRefreshToken,
          userId: user.id,
          generation: nextGen,
        ),
      );
      onSessionCredentialsChanged?.call();
    }
    await _saveCachedUser(user);
    return user;
  }

  Future<AppUser> updateChatPreferences({
    required ChatPreferences chatPreferences,
  }) async {
    final token = await getToken();
    final response = await _apiClient.dio.put<Map<String, dynamic>>(
      '/api/users/me',
      data: {'chatPreferences': chatPreferences.toJson()},
      options: Options(headers: {'Authorization': 'Bearer $token'}),
    );
    final user = AppUser.fromJson(
      response.data?['user'] as Map<String, dynamic>,
    );
    await _saveCachedUser(user);
    return user;
  }

  Future<AppUser> uploadAvatar(
    String filePath, {
    Uint8List? fileBytes,
    String? fileName,
  }) async {
    final token = await getToken();
    final resolvedFileName = fileName?.trim().isNotEmpty == true
        ? fileName!.trim()
        : (filePath.isNotEmpty ? p.basename(filePath) : 'avatar.png');
    final response = await _apiClient.dio.post<Map<String, dynamic>>(
      '/api/users/me/avatar',
      data: FormData.fromMap({
        'avatar': fileBytes != null
            ? MultipartFile.fromBytes(fileBytes, filename: resolvedFileName)
            : await MultipartFile.fromFile(
                filePath,
                filename: resolvedFileName,
              ),
      }),
      options: Options(
        headers: {'Authorization': 'Bearer $token'},
        contentType: 'multipart/form-data',
      ),
    );
    final user = AppUser.fromJson(
      response.data?['user'] as Map<String, dynamic>,
    );
    await _saveCachedUser(user);
    return user;
  }

  Future<void> logout({String? pushToken}) async {
    final token = await getToken();
    String? deviceUid;
    try {
      deviceUid = await _loadOrCreateDeviceUid();
    } catch (_) {}

    try {
      if (token != null && token.trim().isNotEmpty) {
        await _apiClient.dio.post<Map<String, dynamic>>(
          '/api/auth/logout',
          data: {
            'deviceUid': deviceUid,
            if (pushToken != null && pushToken.isNotEmpty)
              'pushToken': pushToken,
          },
          options: Options(
            headers: {'Authorization': 'Bearer $token'},
            validateStatus: (code) => code != null && code < 500,
            sendTimeout: const Duration(seconds: 5),
            receiveTimeout: const Duration(seconds: 5),
            extra: {'requestSource': 'auth.logout'},
          ),
        );
      }
    } catch (error) {
      debugPrint('[AuthRepository] Logout request failed: $error');
    } finally {
      await _clearSession();
    }
  }

  Future<void> deleteAccount() async {
    final token = await getToken();
    if (token == null || token.trim().isEmpty) {
      throw const ApiException(
        'انتهت صلاحية الجلسة أو فشل التحقق. سجل الدخول مرة أخرى.',
        statusCode: 401,
      );
    }
    try {
      await _apiClient.dio.delete<Map<String, dynamic>>(
        '/api/users/me',
        options: Options(
          headers: {'Authorization': 'Bearer $token'},
          sendTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 15),
          extra: {'requestSource': 'auth.delete_account'},
        ),
      );
      await _clearSession();
    } catch (error) {
      debugPrint('[AuthRepository] Delete account request failed: $error');
      throw _apiClient.mapError(error);
    }
  }

  Future<void> _saveCachedUser(AppUser user) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('${_cachedUserKey}_origin', _serverOrigin);
    await prefs.setString(_cachedUserKey, jsonEncode(user.toJson()));
  }

  Future<void> _clearCachedUser() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_cachedUserKey);
    await prefs.remove('${_cachedUserKey}_origin');
  }

  Future<AppUser?> loadCachedUser() async {
    final session = await _readSession();
    if (session == null) return null;
    final prefs = await SharedPreferences.getInstance();
    final cachedOrigin = prefs.getString('${_cachedUserKey}_origin');
    if (cachedOrigin != null && cachedOrigin != _serverOrigin) return null;
    final raw = prefs.getString(_cachedUserKey);
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      final user = AppUser.fromJson(decoded);
      return session.userId.isEmpty || session.userId == user.id ? user : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveRememberedUsername(
    String username,
    bool rememberUsername,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_rememberUserEnabledKey, rememberUsername);
    if (rememberUsername) {
      await prefs.setString(_rememberUsernameKey, username.trim());
    } else {
      await prefs.remove(_rememberUsernameKey);
    }
  }

  Future<String?> loadRememberedUsername() async {
    final prefs = await SharedPreferences.getInstance();
    final remember = prefs.getBool(_rememberUserEnabledKey) ?? false;
    if (!remember) {
      return null;
    }
    return prefs.getString(_rememberUsernameKey);
  }

  Future<bool> isRememberUsernameEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_rememberUserEnabledKey) ?? false;
  }

  Future<StoredAuthSession?> getSession() => _readSession();

  Future<int> getGeneration() async {
    final session = await _readSession();
    return session?.generation ?? 0;
  }

  Future<ActiveSessionsOverview> fetchActiveSessions() async {
    try {
      final token = await getValidToken() ?? await getToken();
      if (token == null || token.trim().isEmpty) {
        throw const ApiException('الجلسة غير صالحة.', statusCode: 401);
      }
      final meta = await _buildDeviceMetadata();
      final deviceName = meta['deviceName'] ?? '';
      final response = await _apiClient.dio.get<Map<String, dynamic>>(
        '/api/auth/sessions',
        queryParameters: meta,
        options: Options(
          headers: {
            'Authorization': 'Bearer $token',
            'x-device-uid': meta['deviceUid'],
            if (deviceName.isNotEmpty)
              'x-device-name': Uri.encodeComponent(deviceName),
            'x-device-platform': meta['platform'],
            'x-app-version': meta['appVersion'],
          },
        ),
      );
      return ActiveSessionsOverview.fromJson(
        response.data ?? const <String, dynamic>{},
      );
    } catch (error) {
      throw _apiClient.mapError(error);
    }
  }

  Future<void> revokeSession(String targetDeviceUid) async {
    try {
      final token = await getValidToken() ?? await getToken();
      if (token == null || token.trim().isEmpty) {
        throw const ApiException('الجلسة غير صالحة.', statusCode: 401);
      }
      final currentDeviceUid = await _loadOrCreateDeviceUid();
      await _apiClient.dio.delete<Map<String, dynamic>>(
        '/api/auth/sessions/${Uri.encodeComponent(targetDeviceUid.trim())}',
        queryParameters: {'currentDeviceUid': currentDeviceUid},
        options: Options(
          headers: {
            'Authorization': 'Bearer $token',
            'x-device-uid': currentDeviceUid,
          },
        ),
      );
    } catch (error) {
      throw _apiClient.mapError(error);
    }
  }

  Future<int> revokeOtherSessions() async {
    try {
      final token = await getValidToken() ?? await getToken();
      if (token == null || token.trim().isEmpty) {
        throw const ApiException('الجلسة غير صالحة.', statusCode: 401);
      }
      final currentDeviceUid = await _loadOrCreateDeviceUid();
      final response = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/auth/sessions/revoke-others',
        data: {'currentDeviceUid': currentDeviceUid},
        options: Options(
          headers: {
            'Authorization': 'Bearer $token',
            'x-device-uid': currentDeviceUid,
          },
        ),
      );
      return (response.data?['revokedCount'] as num?)?.toInt() ?? 0;
    } catch (error) {
      throw _apiClient.mapError(error);
    }
  }
}

class ActiveDeviceSession {
  const ActiveDeviceSession({
    required this.deviceUid,
    required this.deviceName,
    required this.platform,
    this.appVersion,
    this.ipAddress,
    required this.isCurrent,
    required this.isOnline,
    required this.createdAt,
    required this.lastUsedAt,
  });

  final String deviceUid;
  final String deviceName;
  final String platform;
  final String? appVersion;
  final String? ipAddress;
  final bool isCurrent;
  final bool isOnline;
  final DateTime createdAt;
  final DateTime lastUsedAt;

  bool get isDesktop =>
      platform == 'windows' || platform == 'macos' || platform == 'linux';

  bool get isIos => platform == 'ios';

  String get platformDisplayLabel {
    switch (platform.toLowerCase()) {
      case 'windows':
        return 'Windows Desktop';
      case 'android':
        return 'Android Mobile';
      case 'ios':
        return 'iOS (iPhone / iPad)';
      case 'macos':
        return 'macOS Desktop';
      case 'linux':
        return 'Linux Desktop';
      case 'web':
        return 'متصفح الويب';
      default:
        return 'جهاز متصل';
    }
  }

  factory ActiveDeviceSession.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    final createdRaw = json['createdAt']?.toString();
    final lastUsedRaw = json['lastUsedAt']?.toString();
    return ActiveDeviceSession(
      deviceUid: (json['deviceUid'] ?? 'unknown').toString(),
      deviceName: (json['deviceName'] ?? 'جهاز متصل').toString(),
      platform: (json['platform'] ?? 'unknown').toString().toLowerCase(),
      appVersion: json['appVersion']?.toString(),
      ipAddress: json['ipAddress']?.toString(),
      isCurrent: json['isCurrent'] == true,
      isOnline: json['isOnline'] == true,
      createdAt: createdRaw != null
          ? (DateTime.tryParse(createdRaw)?.toLocal() ?? now)
          : now,
      lastUsedAt: lastUsedRaw != null
          ? (DateTime.tryParse(lastUsedRaw)?.toLocal() ?? now)
          : now,
    );
  }
}

class ActiveSessionsOverview {
  const ActiveSessionsOverview({
    required this.currentDeviceUid,
    required this.sessions,
  });

  final String? currentDeviceUid;
  final List<ActiveDeviceSession> sessions;

  ActiveDeviceSession? get currentSession {
    for (final s in sessions) {
      if (s.isCurrent) return s;
    }
    return sessions.isNotEmpty ? sessions.first : null;
  }

  List<ActiveDeviceSession> get otherSessions =>
      sessions.where((s) => !s.isCurrent).toList();

  factory ActiveSessionsOverview.fromJson(Map<String, dynamic> json) {
    final rawList = json['sessions'];
    final sessions = rawList is List
        ? rawList
              .whereType<Map>()
              .map(
                (item) => ActiveDeviceSession.fromJson(
                  Map<String, dynamic>.from(item),
                ),
              )
              .toList()
        : <ActiveDeviceSession>[];
    return ActiveSessionsOverview(
      currentDeviceUid: json['currentDeviceUid']?.toString(),
      sessions: sessions,
    );
  }
}

class StoredAuthSession {
  const StoredAuthSession({
    required this.accessToken,
    required this.refreshToken,
    required this.userId,
    required this.generation,
    this.serverOrigin,
  });

  final String accessToken;
  final String refreshToken;
  final String userId;
  final int generation;
  final String? serverOrigin;

  Map<String, dynamic> toJson() => {
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'userId': userId,
    'generation': generation,
    if (serverOrigin != null) 'serverOrigin': serverOrigin,
  };

  factory StoredAuthSession.fromJson(Map<String, dynamic> json) {
    return StoredAuthSession(
      accessToken: json['accessToken'] as String? ?? '',
      refreshToken: json['refreshToken'] as String? ?? '',
      userId: json['userId'] as String? ?? '',
      generation: json['generation'] is num
          ? (json['generation'] as num).toInt()
          : 0,
      serverOrigin: json['serverOrigin'] as String?,
    );
  }
}

class StaleLoginAttemptException implements Exception {
  const StaleLoginAttemptException();

  @override
  String toString() => 'Stale login attempt';
}
