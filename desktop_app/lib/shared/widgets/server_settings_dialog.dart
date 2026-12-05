import 'dart:async';

import 'package:desktop_app/core/localization/app_strings.dart';
import 'package:desktop_app/core/localization/app_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/api_base_url_store.dart';
import '../providers/providers.dart';

class ServerSettingsDialog extends ConsumerStatefulWidget {
  const ServerSettingsDialog({super.key, this.initialUrl});

  final String? initialUrl;

  static Future<bool?> show(BuildContext context, {String? initialUrl}) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ServerSettingsDialog(initialUrl: initialUrl),
    );
  }

  @override
  ConsumerState<ServerSettingsDialog> createState() =>
      _ServerSettingsDialogState();
}

class _ServerSettingsDialogState extends ConsumerState<ServerSettingsDialog> {
  late final TextEditingController _address;
  String? _progress;
  String? _error;

  @override
  void initState() {
    super.initState();
    _address = TextEditingController(
      text:
          widget.initialUrl ??
          ref.read(apiBaseUrlControllerProvider).valueOrNull ??
          '',
    );
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _save({bool reset = false}) async {
    if (_progress != null) return;
    setState(() {
      _progress = 'جارٍ فحص الاتصال بالخادم…';
      _error = null;
    });
    var failureMessage = 'تعذّر فحص الاتصال بالخادم.';
    try {
      final store = ref.read(apiBaseUrlStoreProvider);
      final candidate = ApiBaseUrlStore.normalize(
        reset ? await store.loadDefault() : _address.text,
      );
      if (!mounted) return;
      if (candidate == null) {
        setState(() => _error = 'أدخل عنوان خادم صحيح أولًا.');
        return;
      }

      final connection = ref.read(serverConnectionControllerProvider.notifier);
      final status = await connection.probe(candidate);
      if (!mounted) return;
      if (!status.isConnected) {
        setState(() => _error = status.message);
        return;
      }

      setState(() => _progress = 'جارٍ حفظ عنوان الخادم…');
      final current = await ref.read(apiBaseUrlControllerProvider.future);
      if (!mounted) return;
      final changed = status.baseUrl != current;
      final addressController = ref.read(apiBaseUrlControllerProvider.notifier);
      if (changed) {
        failureMessage = 'تعذّر إنهاء الجلسة الحالية لتغيير الخادم.';
        await ref
            .read(authRepositoryProvider)
            .clearLocalSessionForServerChange();
        if (!mounted) return;
      }
      failureMessage = 'تعذّر تخزين عنوان الخادم على هذا الجهاز.';
      if (reset) {
        await addressController.reset();
      } else {
        await addressController.save(status.baseUrl);
      }
      if (!mounted) return;

      if (changed) {
        ref.read(serverRecoveryRevisionProvider.notifier).state++;
        ref.invalidate(authControllerProvider);
        ref.invalidate(documentsControllerProvider);
        ref.invalidate(adminDocumentsControllerProvider);
        ref.invalidate(usersControllerProvider);
        ref.invalidate(ticketsControllerProvider);
        ref.invalidate(closedTicketsControllerProvider);
        ref.invalidate(printerControllerProvider);
      }
      unawaited(connection.refresh());
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(const SnackBar(content: AppText('تم حفظ عنوان الخادم.')));
      Navigator.of(context).pop(true);
    } catch (error) {
      debugPrint('[ServerSettings] ${error.runtimeType}: $failureMessage');
      if (mounted) setState(() => _error = failureMessage);
    } finally {
      if (mounted) setState(() => _progress = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _progress != null;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: const AppText('إعدادات الخادم'),
        scrollable: true,
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _address,
                enabled: !busy,
                autofocus: true,
                textDirection: TextDirection.ltr,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: context.tr('عنوان API'),
                  hintText: 'http://172.17.100.253:5000',
                ),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                onSubmitted: (_) => _save(),
              ),
              if (_progress case final progress?) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
                const SizedBox(height: 8),
                AppText(progress),
              ],
              if (_error case final error?) ...[
                const SizedBox(height: 12),
                AppText(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => _save(reset: true),
            child: const AppText('إعادة الافتراضي'),
          ),
          TextButton(
            onPressed: busy ? null : () => Navigator.of(context).pop(),
            child: const AppText('إلغاء'),
          ),
          FilledButton(
            onPressed: busy ? null : _save,
            child: const AppText('حفظ'),
          ),
        ],
      ),
    );
  }
}
