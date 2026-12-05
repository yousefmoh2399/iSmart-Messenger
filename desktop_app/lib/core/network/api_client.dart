import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../features/auth/data/auth_session_manager.dart';
import '../../shared/services/app_error_log_service.dart';
import 'api_exception.dart';
import 'client_version.dart';

class ApiClient {
  static Duration serverTimeOffset = Duration.zero;

  ApiClient({
    required String baseUrl,
    AuthSessionManager? sessionManager,
    void Function(RequiredClientUpdate)? onUpdateRequired,
  })
    : dio = Dio(
        BaseOptions(
          baseUrl: baseUrl,
          connectTimeout: const Duration(seconds: 25),
          receiveTimeout: const Duration(minutes: 10),
          sendTimeout: kIsWeb ? null : const Duration(minutes: 10),
        ),
      ),
      _sessionManager = sessionManager {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          if (kIsWeb) {
            options.sendTimeout = null;
          }

          final requestPath = options.path.toLowerCase();
          options.extra['requiresAuth'] ??= !_isPublicAuthPath(requestPath);

          final apiPath = options.uri.path;
          final reportsVersion =
              apiPath == '/api/auth/login' ||
              (apiPath.startsWith('/api/') &&
                  (options.headers.containsKey('Authorization') ||
                      (_sessionManager != null &&
                          options.extra['requiresAuth'] == true)));
          if (reportsVersion && hasSameServer(options.uri, baseUrl)) {
            final client = await ClientVersion.current;
            client.headers.forEach(
              (key, value) => options.headers.putIfAbsent(key, () => value),
            );
          }

          String? tokenFingerprint;
          if (_sessionManager != null &&
              options.extra['requiresAuth'] == true) {
            await _sessionManager.initialize();
            final token = _sessionManager.accessToken;
            final normalizedToken = token?.trim();
            final hasUsableToken =
                normalizedToken != null &&
                normalizedToken.isNotEmpty &&
                normalizedToken.toLowerCase() != 'null';

            if (hasUsableToken) {
              options.headers['Authorization'] = 'Bearer $normalizedToken';
              options.extra['accessTokenUsed'] = normalizedToken;
              options.extra['tokenGenerationUsed'] =
                  _sessionManager.tokenGeneration;
              tokenFingerprint =
                  '${normalizedToken.length}:${normalizedToken.substring(max(0, normalizedToken.length - 6))}';
            } else {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.cancel,
                  error: const MissingAuthTokenException(),
                ),
              );
              return;
            }
          }

          if (tokenFingerprint == null &&
              options.headers.containsKey('Authorization')) {
            final authHeader = options.headers['Authorization'] as String?;
            if (authHeader != null && authHeader.startsWith('Bearer ')) {
              final tokenVal = authHeader.substring(7).trim();
              if (tokenVal.isNotEmpty && tokenVal.toLowerCase() != 'null') {
                tokenFingerprint =
                    '${tokenVal.length}:${tokenVal.substring(max(0, tokenVal.length - 6))}';
              }
            }
          }

          final time = DateTime.now().toIso8601String();
          final source = options.extra['requestSource'] ?? 'unknown';
          final hasAuth = options.headers.containsKey('Authorization');
          final retryCount = (options.extra['authRetryCount'] as int?) ?? 0;
          final gen = options.extra['tokenGenerationUsed'] ?? 'null';

          if (kDebugMode) {
            debugPrint(
              '[API]\n'
              'time=$time\n'
              'source=$source\n'
              '${options.method} ${options.path}\n'
              'auth=$hasAuth\n'
              'token=$tokenFingerprint\n'
              'generation=$gen\n'
              'authRetryCount=$retryCount',
            );
          }

          final isTransferEndpoint =
              options.data is FormData ||
              options.extra['isTransfer'] == true ||
              requestPath.contains('/transfers') ||
              requestPath.contains('/upload') ||
              requestPath.contains('/download') ||
              requestPath.contains('/releases') ||
              requestPath.contains('/updates') ||
              requestPath.contains('/chat/messages/') ||
              requestPath.contains('/documents/');
          final isFastEndpoint = requestPath.contains('/auth/login') ||
              requestPath.contains('/auth/register') ||
              requestPath.contains('/health');
          if (options.extra['boundedUpdateRequest'] == true) {
            options.connectTimeout = const Duration(seconds: 8);
            options.receiveTimeout = const Duration(seconds: 12);
            if (!kIsWeb) options.sendTimeout = const Duration(seconds: 12);
          } else if (isFastEndpoint) {
            options.connectTimeout = const Duration(seconds: 15);
            options.receiveTimeout = const Duration(seconds: 20);
            if (!kIsWeb) {
              options.sendTimeout = const Duration(seconds: 20);
            }
          } else if (isTransferEndpoint) {
            // Generous timeouts for large files, uploads, and downloads over slow branch VPNs
            options.connectTimeout = const Duration(seconds: 45);
            options.receiveTimeout = const Duration(minutes: 30);
            if (!kIsWeb) {
              options.sendTimeout = const Duration(minutes: 30);
            }
          } else {
            // Bounded connect/receive/send timeouts for branch VPNs with high jitter
            // so dead connections fail over to local cache promptly.
            options.connectTimeout ??= const Duration(seconds: 15);
            options.receiveTimeout = const Duration(seconds: 20);
            if (!kIsWeb) {
              options.sendTimeout = const Duration(seconds: 20);
            }
          }

          handler.next(options);
        },
        onResponse: (response, handler) {
          _syncServerTime(response.headers.value('date'));
          handler.next(response);
        },
        onError: (error, handler) async {
          if (error.response?.statusCode == 426 &&
              hasSameServer(error.requestOptions.uri, baseUrl)) {
            final update = RequiredClientUpdate.fromErrorBody(
              error.response?.data, server: baseUrl,
            );
            if (update != null) onUpdateRequired?.call(update);
          }
          _syncServerTime(error.response?.headers.value('date'));

          final requestOptions = error.requestOptions;
          final statusCode = error.response?.statusCode;
          final requiresAuth = requestOptions.extra['requiresAuth'] == true;
          final retryCount =
              (requestOptions.extra['authRetryCount'] as int?) ?? 0;

          if (statusCode == 401 &&
              _sessionManager != null &&
              requiresAuth &&
              retryCount < 1) {
            await _sessionManager.initialize();
            final generationUsed =
                requestOptions.extra['tokenGenerationUsed'] as int?;
            final currentGeneration = _sessionManager.tokenGeneration;
            final retriedWithLatest =
                requestOptions.extra['retriedWithLatestToken'] == true;

            if (!retriedWithLatest &&
                generationUsed != null &&
                generationUsed < currentGeneration &&
                _sessionManager.accessToken != null) {
              if (!_isReplayableRequestData(requestOptions.data)) {
                handler.reject(_notReplayableDioError(requestOptions));
                return;
              }

              final retryOptions = _cloneRequestOptions(requestOptions);
              retryOptions.extra['retriedWithLatestToken'] = true;
              retryOptions.extra['authRetryCount'] = retryCount + 1;
              retryOptions.headers['Authorization'] =
                  'Bearer ${_sessionManager.accessToken}';
              retryOptions.extra['accessTokenUsed'] =
                  _sessionManager.accessToken;
              retryOptions.extra['tokenGenerationUsed'] =
                  _sessionManager.tokenGeneration;

              try {
                handler.resolve(await dio.fetch(retryOptions));
                return;
              } catch (_) {
                handler.next(error);
                return;
              }
            }

            try {
              if (kDebugMode) {
                debugPrint(
                  '[API] 401 for ${requestOptions.path}; joining auth refresh '
                  'generation=$currentGeneration retryCount=$retryCount',
                );
              }
              final refreshResult = await _sessionManager.refreshOnce();
              if (!_isReplayableRequestData(requestOptions.data)) {
                handler.reject(_notReplayableDioError(requestOptions));
                return;
              }
              final retryOptions = _cloneRequestOptions(requestOptions);
              retryOptions.extra['authRetryCount'] = retryCount + 1;
              retryOptions.headers['Authorization'] =
                  'Bearer ${refreshResult.accessToken}';
              retryOptions.extra['accessTokenUsed'] = refreshResult.accessToken;
              retryOptions.extra['tokenGenerationUsed'] =
                  _sessionManager.tokenGeneration;
              handler.resolve(await dio.fetch(retryOptions));
              return;
            } catch (refreshError) {
              final mapped = refreshError is AuthRefreshFailure
                  ? _sessionManager.mapRefreshFailure(refreshError)
                  : mapError(refreshError);
              final readable = _readableDioError(error, mapped);
              final isTempNetworkError = refreshError is RefreshNetworkException;
              if (requestOptions.extra['skipErrorLog'] != true && !isTempNetworkError) {
                unawaited(
                  AppErrorLogService.instance.recordDioException(
                    readable,
                    source: 'api_auth_refresh',
                  ),
                );
              }
              handler.reject(readable);
              return;
            }
          }

          // Transient network failure auto-retry (especially for branch VPN packet drops and latency spikes).
          // Keep 503 out of automatic retry so backend backpressure queue/rate-limit signals work properly.
          final isTransientNetworkError =
              error.type == DioExceptionType.connectionTimeout ||
              error.type == DioExceptionType.connectionError ||
              error.type == DioExceptionType.sendTimeout ||
              (statusCode != null &&
                  (statusCode == 502 || statusCode == 504));
          final isIdempotentMethod =
              requestOptions.method.toUpperCase() == 'GET' ||
              requestOptions.method.toUpperCase() == 'HEAD' ||
              requestOptions.extra['allowRetry'] == true;
          final networkRetryCount =
              (requestOptions.extra['networkRetryCount'] as int?) ?? 0;

          if (isTransientNetworkError &&
              isIdempotentMethod &&
              networkRetryCount < 1 &&
              _isReplayableRequestData(requestOptions.data)) {
            final retryDelay =
                Duration(milliseconds: 600 * (networkRetryCount + 1));
            if (kDebugMode) {
              debugPrint(
                '[API] Transient network error (${error.type}) on ${requestOptions.method} ${requestOptions.path}. Retrying attempt ${networkRetryCount + 1} after ${retryDelay.inMilliseconds}ms...',
              );
            }
            await Future.delayed(retryDelay);
            final retryOptions = _cloneRequestOptions(requestOptions);
            retryOptions.extra['networkRetryCount'] = networkRetryCount + 1;
            try {
              handler.resolve(await dio.fetch(retryOptions));
              return;
            } catch (_) {
              // If retry fails, fall through to normal error handling
            }
          }

          final readable = _readableDioError(error, mapError(error));
          final isCancelled = error.type == DioExceptionType.cancel ||
              error.error is MissingAuthTokenException;
          if (requestOptions.extra['skipErrorLog'] != true && !isCancelled) {
            unawaited(AppErrorLogService.instance.recordDioException(readable));
          }
          handler.reject(readable);
        },
      ),
    );
  }

  final Dio dio;
  final AuthSessionManager? _sessionManager;

  DioException _readableDioError(DioException error, ApiException mapped) {
    final readable = error.copyWith(message: mapped.message, error: mapped);
    readable.stringBuilder = (_) => mapped.message;
    return readable;
  }

  DioException _notReplayableDioError(RequestOptions options) {
    final error = DioException(
      requestOptions: options,
      error: const RequestNotReplayableException(
        'تم تحديث الجلسة، لكن تعذر إعادة إرسال هذا الطلب تلقائيا. أعد المحاولة يدويا.',
      ),
      message:
          'تم تحديث الجلسة، لكن تعذر إعادة إرسال هذا الطلب تلقائيا. أعد المحاولة يدويا.',
      type: DioExceptionType.unknown,
    );
    error.stringBuilder = (_) => error.message ?? '';
    return error;
  }

  bool _isReplayableRequestData(Object? data) {
    if (data == null) return true;
    if (data is Stream) return false;
    if (data is FormData) return false;
    return true;
  }

  bool _isPublicAuthPath(String requestPath) {
    return requestPath.contains('/api/auth/login') ||
        requestPath.contains('/api/auth/register') ||
        requestPath.contains('/api/auth/logout') ||
        requestPath.contains('/api/auth/forgot-password') ||
        requestPath.contains('/api/auth/reset-password') ||
        requestPath.contains('/api/auth/refresh') ||
        requestPath.contains('/api/app-settings') ||
        requestPath.contains('/health');
  }

  RequestOptions _cloneRequestOptions(RequestOptions request) {
    return request.copyWith(
      headers: Map<String, dynamic>.from(request.headers),
      extra: Map<String, dynamic>.from(request.extra),
    );
  }

  void _syncServerTime(String? dateStr) {
    if (kIsWeb || dateStr == null) return;
    try {
      final serverTime = HttpDate.parse(dateStr).toUtc();
      ApiClient.serverTimeOffset = serverTime.difference(
        DateTime.now().toUtc(),
      );
    } catch (_) {}
  }

  ApiException mapError(Object error) {
    if (error is RequestNotReplayableException) {
      return ApiException(error.message);
    }
    if (error is AuthRefreshFailure) {
      return ApiException(error.message);
    }
    if (error is DioException) {
      final errorPayload = error.error;
      if (errorPayload is ApiException) {
        return errorPayload;
      }
      if (errorPayload is RequestNotReplayableException) {
        return ApiException(errorPayload.message);
      }

      final payload = error.response?.data;
      final statusCode = error.response?.statusCode;

      String? serverMessage;
      if (payload is Map<String, dynamic>) {
        if (payload['details'] is List) {
          final detailsList = (payload['details'] as List)
              .whereType<Map<String, dynamic>>()
              .map((d) => (d['message'] ?? d['msg'])?.toString().trim())
              .whereType<String>()
              .where((m) => m.isNotEmpty)
              .toList();
          if (detailsList.isNotEmpty) {
            serverMessage = detailsList.join('\n');
          }
        }
        serverMessage ??=
            (payload['message'] as String?)?.trim() ??
            (payload['error'] as String?)?.trim();
      }

      if (statusCode == 401) {
        if (serverMessage != null && serverMessage.isNotEmpty) {
          return ApiException(serverMessage, statusCode: 401);
        }
        return const ApiException(
          'انتهت صلاحية الجلسة أو فشل التحقق. سجل الدخول مرة أخرى.',
          statusCode: 401,
        );
      }

      if (statusCode == 403) {
        return const ApiException(
          'ليس لديك صلاحية لتنفيذ هذا الإجراء.',
          statusCode: 403,
        );
      }

      if (statusCode == 404) {
        return const ApiException('العنصر المطلوب غير موجود.', statusCode: 404);
      }

      if (statusCode == 409) {
        return const ApiException(
          'لا يمكن إتمام العملية بسبب تعارض في البيانات.',
          statusCode: 409,
        );
      }

      if (statusCode == 429) {
        return const ApiException(
          'تم تجاوز عدد المحاولات المسموح. حاول مرة أخرى بعد قليل.',
          statusCode: 429,
        );
      }

      if (statusCode != null && statusCode >= 500) {
        return ApiException(
          'الخادم غير متاح حاليا. سيتم تحديث البيانات تلقائيا عند عودة الاتصال.',
          statusCode: statusCode,
        );
      }

      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout ||
          error.type == DioExceptionType.connectionError) {
        final reqPath = error.requestOptions.path.toLowerCase();
        final isTransfer = error.requestOptions.extra['isTransfer'] == true ||
            reqPath.contains('/download') ||
            reqPath.contains('/upload') ||
            reqPath.contains('/transfers') ||
            reqPath.contains('/chat/messages/') ||
            reqPath.contains('/documents/');
        if (isTransfer) {
          return const ApiException(
            'فشل نقل الملف بسبب ضعف أو انقطاع شبكة الـ VPN. يرجى التحقق من الاتصال وإعادة المحاولة.',
          );
        }
        return const ApiException(
          'الخادم غير متاح حاليا. سيتم تحديث البيانات تلقائيا عند عودة الاتصال.',
        );
      }

      if (serverMessage != null && serverMessage.isNotEmpty) {
        return ApiException(serverMessage, statusCode: statusCode);
      }
    }

    if (error is ApiException) {
      return error;
    }
    return ApiException(error.toString());
  }
}

class MissingAuthTokenException implements Exception {
  const MissingAuthTokenException();

  @override
  String toString() => 'Missing or invalid authentication token';
}
