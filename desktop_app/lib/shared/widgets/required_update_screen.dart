import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/localization/app_strings.dart';
import '../../core/network/client_version.dart';
import '../providers/providers.dart';

class RequiredUpdateScreen extends ConsumerStatefulWidget {
  const RequiredUpdateScreen({super.key, required this.update});

  final RequiredClientUpdate update;

  @override
  ConsumerState<RequiredUpdateScreen> createState() =>
      _RequiredUpdateScreenState();
}

class _RequiredUpdateScreenState extends ConsumerState<RequiredUpdateScreen> {
  bool _checking = false;
  String? _message;

  Future<void> _openDownload() async {
    try {
      if (await launchUrl(
        widget.update.downloadUrl,
        mode: LaunchMode.externalApplication,
      )) {
        return;
      }
    } catch (_) {}
    if (mounted) setState(() => _message = 'تعذّر فتح رابط التحديث.');
  }

  Future<void> _checkAgain() async {
    final state = ref.read(requiredClientUpdateProvider.notifier);
    final notice = state.state;
    final dio = ref.read(apiClientProvider).dio;
    if (notice == null) return;
    final cancelToken = CancelToken();
    final deadline = Timer(const Duration(seconds: 10), cancelToken.cancel);
    setState(() {
      _checking = true;
      _message = null;
    });
    try {
      final version = (await ClientVersion.current).version;
      await dio.get<void>(
        '/api/updates/version-policy/${notice.update.platform}',
        queryParameters: {if (version != null) 'version': version},
        cancelToken: cancelToken,
        options: Options(
          receiveTimeout: const Duration(seconds: 8),
          extra: {
            'requiresAuth': false,
            'skipErrorLog': true,
            'networkRetryCount': 1,
            'retriedNetwork': true,
          },
        ),
      );
      if (mounted && state.state == notice) state.state = null;
    } on DioException catch (error) {
      if (mounted) {
        setState(
          () => _message = error.response?.statusCode == 426
              ? 'التحديث ما زال مطلوبًا.'
              : 'تعذّر التحقق من الخادم. حاول مرة أخرى.',
        );
      }
    } finally {
      deadline.cancel();
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(
                    Icons.system_update,
                    color: theme.colorScheme.primary,
                    size: 48,
                  ),
                  const SizedBox(height: 20),
                  Text(
                    context.tr('التحديث مطلوب'),
                    style: theme.textTheme.headlineSmall,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    widget.update.blockedVersion == null
                        ? '${context.tr('نسختك قديمة. حدّث التطبيق للمتابعة.')}\n'
                              '${context.tr('أقل إصدار مسموح به')} ${widget.update.minimumVersion}'
                        : '${context.tr('هذا الإصدار موقوف. حدّث التطبيق للمتابعة.')}\n'
                              '${context.tr('الإصدار البديل')} ${widget.update.minimumVersion}',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: _openDownload,
                    icon: const Icon(Icons.open_in_new),
                    label: Text(context.tr('فتح رابط التحديث')),
                  ),
                  TextButton(
                    onPressed: _checking ? null : _checkAgain,
                    child: Text(
                      context.tr(
                        _checking
                            ? 'جارٍ التحقق من التحديث...'
                            : 'إعادة التحقق',
                      ),
                    ),
                  ),
                  if (_message != null)
                    Text(
                      context.tr(_message!),
                      style: TextStyle(color: theme.colorScheme.error),
                      textAlign: TextAlign.center,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
