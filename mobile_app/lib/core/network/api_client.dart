import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../../features/auth/data/auth_repository.dart';
import '../../shared/services/app_error_log_service.dart';
import '../config/app_config.dart';
import 'api_exception.dart';
import 'client_version.dart';

class ApiClient {
  static Duration serverTimeOffset = Duration.zero;

  ApiClient({
    required String baseUrl,
    AuthRepository? authRepository,
    void Function(RequiredClientUpdate)? onUpdateRequired,
  })
    : dio = Dio(
        BaseOptions(
          baseUrl: baseUrl,
          connectTimeout: const Duration(
            seconds: AppConfig.connectTimeoutSeconds,
          ),
          receiveTimeout: const Duration(
            seconds: AppConfig.receiveTimeoutSeconds,
          ),
          sendTimeout: const Duration(seconds: AppConfig.receiveTimeoutSeconds),
        ),
      ),
      _authRepository = authRepository {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final requestPath = options.uri.path.toLowerCase();
          final isAuthEndpoint = const {
            '/api/auth/login',
            '/api/auth/logout',
            '/api/auth/refresh',
          }.contains(requestPath);
          final isPublic =
              isAuthEndpoint ||
              requestPath == '/api/app-settings' ||
              requestPath.startsWith('/api/app-settings/') ||
              requestPath == '/health';

          options.extra['requiresAuth'] ??= !isPublic;
          final carriesCredentials =
              isAuthEndpoint ||
              options.headers.containsKey('Authorization') ||
              (_authRepository != null &&
                  options.extra['requiresAuth'] == true);
          if (carriesCredentials) {
            final server = Uri.tryParse(options.baseUrl);
            final target = options.uri;
            if (server == null ||
                target.scheme != server.scheme ||
                target.host != server.host ||
                target.port != server.port ||
                target.userInfo.isNotEmpty) {
              handler.reject(
                _apiExceptionDioError(
                  options,
                  const ApiException(
                    'تم حظر إرسال بيانات الجلسة إلى خادم مختلف.',
                  ),
                ),
              );
              return;
            }
            options.followRedirects = false;
            if (requestPath.startsWith('/api/')) {
              final client = await ClientVersion.current;
              client.headers.forEach(
                (key, value) => options.headers.putIfAbsent(key, () => value),
              );
            }
          }

          if (_authRepository != null &&
              options.extra['requiresAuth'] == true) {
            try {
              final token = await _authRepository.getValidToken();
              if (token == null || token.isEmpty) {
                handler.reject(
                  _apiExceptionDioError(
                    options,
                    const ApiException(
                      'انتهت صلاحية الجلسة أو فشل التحقق. سجل الدخول مرة أخرى.',
                      statusCode: 401,
                    ),
                  ),
                );
                return;
              }
              options.headers['Authorization'] = 'Bearer $token';
              final generation = await _authRepository.getGeneration();
              options.extra['tokenGenerationUsed'] = generation;
            } catch (error) {
              final mapped = error is ApiException ? error : mapError(error);
              handler.reject(_apiExceptionDioError(options, mapped));
              return;
            }
          }

          final isTransferEndpoint =
              options.data is FormData ||
              options.extra['isTransfer'] == true ||
              requestPath.contains('/transfers') ||
              requestPath.contains('/upload') ||
              requestPath.contains('/download') ||
              requestPath.contains('/releases') ||
              requestPath.contains('/updates') ||
              requestPath.contains('/chat/messages') ||
              requestPath.contains('/documents');
          final isFastEndpoint =
              requestPath.contains('/auth/login') ||
              requestPath.contains('/auth/register') ||
              requestPath.contains('/health');
          if (options.extra['boundedUpdateRequest'] == true) {
            options.connectTimeout = const Duration(seconds: 8);
            options.receiveTimeout = const Duration(seconds: 12);
            if (!kIsWeb) options.sendTimeout = const Duration(seconds: 12);
          } else if (isFastEndpoint) {
            options.connectTimeout = const Duration(seconds: 10);
            options.receiveTimeout = const Duration(seconds: 15);
            options.sendTimeout = const Duration(seconds: 15);
          } else if (isTransferEndpoint) {
            // Generous timeouts for large files, uploads, and downloads over slow branch VPNs and mobile networks
            options.connectTimeout = const Duration(seconds: 45);
            options.receiveTimeout = const Duration(minutes: 30);
            options.sendTimeout = const Duration(minutes: 30);
          } else {
            // Fast failure for normal queries so slow networks don't freeze UI
            options.receiveTimeout = const Duration(seconds: 20);
            options.sendTimeout = const Duration(seconds: 20);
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
            final update = RequiredClientUpdate.fromErrorBody(error.response?.data);
            if (update != null) onUpdateRequired?.call(update);
          }
          _syncServerTime(error.response?.headers.value('date'));

          final requestOptions = error.requestOptions;
          final alreadyRetried =
              requestOptions.extra['retriedAfterRefresh'] == true;
          final isRefreshRequest = requestOptions.path.contains(
            '/api/auth/refresh',
          );
          final isLogoutRequest =
              requestOptions.path.contains('/api/auth/logout') ||
              requestOptions.extra['requestSource'] == 'auth.logout';
          final isLoginRequest = requestOptions.path.contains(
            '/api/auth/login',
          );

          // Handle 401 errors by attempting token refresh once per request.
          if (error.response?.statusCode == 401 &&
              _authRepository != null &&
              !alreadyRetried &&
              !isRefreshRequest &&
              !isLogoutRequest &&
              !isLoginRequest) {
            try {
              final refreshed = await _refreshAccessToken();
              final token = await _authRepository.getToken();
              if (refreshed && token != null && token.isNotEmpty) {
                final options = requestOptions;
                options.extra['retriedAfterRefresh'] = true;
                options.headers['Authorization'] = 'Bearer $token';
                final response = await dio.fetch(options);
                handler.resolve(response);
                return;
              }
            } catch (refreshError) {
              debugPrint('Token refresh failed: $refreshError');
              final mapped = mapError(refreshError);
              if (!mapped.isUnauthorized) {
                handler.reject(_apiExceptionDioError(requestOptions, mapped));
                return;
              }
            }
          }

          // Retry once on network errors (timeout, connection error)
          final isNetworkError =
              error.type == DioExceptionType.connectionTimeout ||
              error.type == DioExceptionType.receiveTimeout ||
              error.type == DioExceptionType.connectionError;
          final alreadyRetriedNetwork =
              requestOptions.extra['retriedNetwork'] == true;
          final isTransferEndpoint =
              requestOptions.path.toLowerCase().contains('/transfers') ||
              requestOptions.path.toLowerCase().contains('/upload');

          final method = requestOptions.method.toUpperCase();
          if (isNetworkError &&
              !alreadyRetriedNetwork &&
              !isTransferEndpoint &&
              (method == 'GET' || method == 'HEAD')) {
            requestOptions.extra['retriedNetwork'] = true;
            await Future.delayed(const Duration(seconds: 2));
            try {
              final response = await dio.fetch(requestOptions);
              return handler.resolve(response);
            } catch (retryError) {
              return handler.next(error);
            }
          }

          final mapped = mapError(error);
          final readable = _readableDioError(error, mapped);
          if (requestOptions.extra['skipErrorLog'] != true) {
            unawaited(AppErrorLogService.instance.recordDioException(readable));
          }
          handler.reject(readable);
        },
      ),
    );
  }

  final Dio dio;
  final AuthRepository? _authRepository;
  Future<bool>? _refreshFuture;

  Future<bool> _refreshAccessToken() async {
    if (_refreshFuture != null) {
      return _refreshFuture!;
    }

    _refreshFuture = () async {
      await _authRepository!.refreshToken();
      final token = await _authRepository.getToken();
      return token != null && token.isNotEmpty;
    }();

    try {
      return await _refreshFuture!;
    } finally {
      _refreshFuture = null;
    }
  }

  DioException _readableDioError(DioException error, ApiException mapped) {
    final readable = error.copyWith(message: mapped.message, error: mapped);
    readable.stringBuilder = (_) => mapped.message;
    return readable;
  }

  DioException _apiExceptionDioError(
    RequestOptions options,
    ApiException error,
  ) {
    final readable = DioException(
      requestOptions: options,
      error: error,
      message: error.message,
      type: DioExceptionType.unknown,
    );
    readable.stringBuilder = (_) => error.message;
    return readable;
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
    if (error is DioException) {
      final errorPayload = error.error;
      if (errorPayload is ApiException) {
        return errorPayload;
      }
      final payload = error.response?.data;
      final statusCode = error.response?.statusCode;
      final requestPath = error.requestOptions.path.toLowerCase();
      final isLoginRequest = requestPath.contains('/api/auth/login');

      if (payload is Map<String, dynamic>) {
        if (payload['details'] is List) {
          final detailsList = (payload['details'] as List)
              .whereType<Map<String, dynamic>>()
              .map((d) => (d['message'] ?? d['msg'])?.toString().trim())
              .whereType<String>()
              .where((m) => m.isNotEmpty)
              .toList();
          if (detailsList.isNotEmpty) {
            return ApiException(detailsList.join('\n'), statusCode: statusCode);
          }
        }
      }
      if (payload is Map<String, dynamic> && payload['message'] is String) {
        final rawMessage = (payload['message'] as String).trim();
        if (statusCode == 401) {
          if (rawMessage.isNotEmpty) {
            return ApiException(
              _translateServerMessage(
                rawMessage,
                statusCode: statusCode,
                requestPath: requestPath,
              ),
              statusCode: 401,
            );
          }
          return const ApiException(
            'انتهت صلاحية الجلسة أو فشل التحقق. سجل الدخول مرة أخرى.',
            statusCode: 401,
          );
        }
        return ApiException(
          _translateServerMessage(
            rawMessage,
            statusCode: statusCode,
            requestPath: requestPath,
          ),
          statusCode: statusCode,
        );
      }

      if (statusCode == 401) {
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
        return const ApiException(
          'الخادم غير متاح حاليا. جاري العمل على الإصلاح، وسيتم تحديث البيانات تلقائيا عند عودة الاتصال.',
        );
      }

      if (error.type == DioExceptionType.cancel) {
        return const ApiException('تم إلغاء العملية.');
      }

      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout ||
          error.type == DioExceptionType.connectionError) {
        final reqPath = error.requestOptions.path.toLowerCase();
        final isTransfer =
            error.requestOptions.data is FormData ||
            error.requestOptions.extra['isTransfer'] == true ||
            reqPath.contains('/download') ||
            reqPath.contains('/upload') ||
            reqPath.contains('/transfers') ||
            reqPath.contains('/chat/messages') ||
            reqPath.contains('/documents');
        if (isTransfer) {
          return const ApiException(
            'تعذر استكمال نقل الملف بسبب ضعف أو انقطاع الاتصال بالشبكة. يرجى التحقق من الاتصال وإعادة المحاولة.',
          );
        }
        return const ApiException(
          'الخادم غير متاح حاليا. جاري العمل على الإصلاح، وسيتم تحديث البيانات تلقائيا عند عودة الاتصال.',
        );
      }
    }

    if (error is ApiException) {
      return error;
    }

    return ApiException(error.toString());
  }

  static String _translateServerMessage(
    String message, {
    required int? statusCode,
    required String requestPath,
  }) {
    final normalized = message.trim();
    final lower = normalized.toLowerCase();

    // Common backend strings (keep clients Arabic-first).
    if (statusCode == 429 ||
        lower.contains('too many') ||
        lower.contains('rate limit')) {
      return 'تم تجاوز عدد المحاولات المسموح. حاول مرة أخرى بعد قليل.';
    }

    if (statusCode == 403 &&
        (lower.contains('permission') ||
            lower.contains('admin access required'))) {
      return 'ليس لديك صلاحية لتنفيذ هذا الإجراء.';
    }

    if (statusCode == 401 &&
        (lower.contains('authentication required') ||
            lower.contains('invalid or expired token') ||
            lower.contains('invalid refresh token') ||
            lower.contains('refresh token expired') ||
            lower.contains('user no longer exists'))) {
      return 'انتهت صلاحية الجلسة أو فشل التحقق. سجل الدخول مرة أخرى.';
    }

    if (statusCode == 404 && lower.contains('not found')) {
      if (lower.contains('department')) {
        return 'القسم المطلوب غير موجود.';
      }
      if (lower.contains('branch')) {
        return 'الفرع المطلوب غير موجود.';
      }
      return 'العنصر المطلوب غير موجود.';
    }

    if (statusCode == 409 && lower.contains('already exists')) {
      if (lower.contains('username')) {
        return 'اسم المستخدم مستخدم بالفعل.';
      }
      if (lower.contains('branch code')) {
        return 'كود الفرع مستخدم بالفعل.';
      }
      if (lower.contains('department code')) {
        return 'كود القسم مستخدم بالفعل.';
      }
      if (lower.contains('role')) {
        return 'اسم الدور مستخدم بالفعل.';
      }
      return 'هذه البيانات موجودة بالفعل.';
    }

    // Fallback: return original message (could already be Arabic).
    return normalized.isEmpty
        ? (statusCode == null
              ? 'حدث خطأ غير متوقع.'
              : 'حدث خطأ غير متوقع (كود: $statusCode).')
        : normalized;
  }
}
