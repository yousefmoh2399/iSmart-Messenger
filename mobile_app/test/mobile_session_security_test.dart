import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/core/config/api_base_url_store.dart';
import 'package:mobile_app/core/network/api_client.dart';
import 'package:mobile_app/features/auth/data/auth_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _sessionKey = 'auth_session_v1';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final oldSession = jsonEncode({
    'accessToken': 'legacy-access',
    'refreshToken': 'legacy-refresh',
    'userId': 'employee',
    'generation': 2,
  });

  test('legacy credentials are moved to secure storage only once', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      _sessionKey: oldSession,
      'auth_token': 'obsolete',
      'refresh_token': 'obsolete',
    });
    final repository = AuthRepository(
      ApiClient(baseUrl: 'https://chat.example'),
    );

    expect(await Future.wait([repository.getToken(), repository.getToken()]), [
      'legacy-access',
      'legacy-access',
    ]);
    expect(
      await AuthRepository.readStoredAccessToken(
        serverBaseUrl: 'https://chat.example',
      ),
      'legacy-access',
    );

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_sessionKey), isNull);
    expect(prefs.getString('auth_token'), isNull);
    expect(prefs.getString('refresh_token'), isNull);
    expect(await repository.getRefreshToken(), 'legacy-refresh');
  });

  test(
    'a cleared secure session never restores an obsolete plaintext copy',
    () async {
      FlutterSecureStorage.setMockInitialValues({_sessionKey: '{}'});
      SharedPreferences.setMockInitialValues({_sessionKey: oldSession});
      final repository = AuthRepository(
        ApiClient(baseUrl: 'https://chat.example'),
      );

      expect(await repository.getToken(), isNull);
      expect(
        await AuthRepository.readStoredAccessToken(
          serverBaseUrl: 'https://chat.example',
        ),
        isNull,
      );
      expect(
        (await SharedPreferences.getInstance()).getString(_sessionKey),
        isNull,
      );
    },
  );

  test(
    'credentialed requests stay on the configured origin and disable redirects',
    () async {
      final api = ApiClient(baseUrl: 'https://chat.example:8443');
      final adapter = _RecordingAdapter();
      api.dio.httpClientAdapter = adapter;
      addTearDown(api.dio.close);

      await api.dio.get<void>(
        '/api/messages',
        options: Options(headers: {'Authorization': 'Bearer fixture'}),
      );
      expect(adapter.requests.single.followRedirects, isFalse);

      await expectLater(
        api.dio.get<void>(
          'https://other.example/messages',
          options: Options(headers: {'Authorization': 'Bearer fixture'}),
        ),
        throwsA(isA<DioException>()),
      );
      expect(adapter.requests, hasLength(1));

      await api.dio.post<void>('/api/auth/login');
      expect(adapter.requests.last.followRedirects, isFalse);
    },
  );

  test(
    'secure credentials stay bound to the original server after an address change',
    () async {
      FlutterSecureStorage.setMockInitialValues({_sessionKey: oldSession});
      SharedPreferences.setMockInitialValues({});
      final original = AuthRepository(
        ApiClient(baseUrl: 'https://chat.example'),
      );
      expect(await original.getToken(), 'legacy-access');

      final other = AuthRepository(
        ApiClient(baseUrl: 'https://chat.example:8443'),
      );
      expect(await other.getToken(), isNull);
      expect(
        await AuthRepository.readStoredAccessToken(
          serverBaseUrl: 'https://other.example',
        ),
        isNull,
      );
    },
  );

  test('a refresh response cannot restore a session after logout', () async {
    FlutterSecureStorage.setMockInitialValues({_sessionKey: oldSession});
    SharedPreferences.setMockInitialValues({});
    final api = ApiClient(baseUrl: 'https://chat.example');
    final adapter = _RefreshAdapter();
    api.dio.httpClientAdapter = adapter;
    addTearDown(api.dio.close);
    final repository = AuthRepository(api);
    final refresh = repository.refreshToken();
    final assertion = expectLater(refresh, throwsException);
    await adapter.started.future;
    await repository.logout();
    adapter.complete.complete(
      ResponseBody.fromString(
        '{"token":"new-access","refreshToken":"new-refresh"}',
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      ),
    );
    await assertion;
    expect(await repository.getToken(), isNull);
  });

  test(
    'server settings accept HTTP endpoints and reject embedded credentials',
    () {
      expect(
        ApiBaseUrlStore.normalize('https://chat.example/'),
        'https://chat.example',
      );
      expect(
        ApiBaseUrlStore.normalize('192.168.0.20'),
        startsWith('http://192.168.0.20:'),
      );
      expect(ApiBaseUrlStore.normalize('https://user@chat.example'), isNull);
      expect(ApiBaseUrlStore.normalize('ftp://chat.example'), isNull);
    },
  );
}

class _RecordingAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString('', 204);
  }

  @override
  void close({bool force = false}) {}
}

class _RefreshAdapter extends _RecordingAdapter {
  final started = Completer<void>();
  final complete = Completer<ResponseBody>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    if (options.path == '/api/auth/refresh') {
      started.complete();
      return complete.future;
    }
    return super.fetch(options, requestStream, cancelFuture);
  }
}
