import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../../../core/localization/app_strings.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/network/client_version.dart';
import '../data/update_management_repository.dart';
import '../models/update_management_models.dart';

class VersionPolicyDialog extends StatefulWidget {
  const VersionPolicyDialog({
    super.key,
    required this.repository,
    required this.releases,
    required this.sharedPlatform,
    this.suggestedReplacement,
  });

  final UpdateManagementRepository repository;
  final List<ManagedUpdateRelease> releases;
  final String sharedPlatform;
  final ManagedVersionPolicy? suggestedReplacement;

  @override
  State<VersionPolicyDialog> createState() => _VersionPolicyDialogState();
}

class _VersionPolicyDialogState extends State<VersionPolicyDialog> {
  static const _linkOption = 'custom-link';
  final _form = GlobalKey<FormState>();
  final _version = TextEditingController();
  final _download = TextEditingController();

  bool _blockUnknown = false;
  bool _blockOlder = false;
  bool _loading = true;
  bool _loadFailed = false;
  bool _saving = false;
  String? _feedback;
  String? _source;

  bool get _isWindows => widget.sharedPlatform == 'windows';
  bool get _usesLink => !_isWindows || _source == _linkOption;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _version.dispose();
    _download.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final policies = await widget.repository.listVersionPolicies();
      if (!mounted) return;
      final existing = policies
          .where((item) => item.platform == widget.sharedPlatform)
          .firstOrNull;
      final config = existing ?? widget.suggestedReplacement;
      setState(() {
        _version.text = config?.minimumVersion ?? '';
        _download.text = config?.releaseId == null
            ? config?.downloadUrl ?? ''
            : '';
        _source = config == null ? null : config.releaseId ?? _linkOption;
        _blockOlder = existing?.floorEnabled ?? false;
        _blockUnknown = existing?.blockUnknown ?? false;
        _loadFailed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _feedback = null;
    });
    try {
      await widget.repository.saveVersionPolicy(
        platform: widget.sharedPlatform,
        enabled: true,
        minimumVersion: _version.text.trim(),
        downloadUrl: _download.text.trim(),
        blockUnknown: _blockUnknown,
        floorEnabled: _blockOlder,
        releaseId: _usesLink ? null : _source,
      );
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) {
        final mapped = error is DioException ? error.error : error;
        setState(
          () => _feedback = mapped is ApiException
              ? mapped.message
              : 'تعذّر حفظ سياسة التحديث.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _buildForm() {
    final installers = widget.releases
        .where(
          (release) =>
              release.isEnabled &&
              release.platform == 'desktop_windows' &&
              release.packageType != 'delta' &&
              const {'exe', 'msi'}.contains(release.installerKind) &&
              release.fileName?.isNotEmpty == true &&
              (release.externalDownloadUrl?.isEmpty ?? true),
        )
        .toList();
    final sourceAvailable =
        _source == _linkOption ||
        installers.any((release) => release.id == _source);

    return Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(context.tr('الإيقاف يطبّق على الأدمن والموظفين.')),
          const SizedBox(height: 12),
          if (_isWindows) ...[
            DropdownButtonFormField<String>(
              initialValue: sourceAvailable ? _source : null,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: context.tr('مصدر تحديث Windows'),
              ),
              items: [
                for (final release in installers)
                  DropdownMenuItem(
                    value: release.id,
                    child: Text(
                      '${release.version} · ${release.fileName}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                DropdownMenuItem(
                  value: _linkOption,
                  child: Text(context.tr('رابط تحديث مباشر')),
                ),
              ],
              validator: (value) => value == null
                  ? context.tr('اختر مُثبّت Windows أو رابط تحديث مباشر.')
                  : null,
              onChanged: _saving
                  ? null
                  : (source) => setState(() {
                      _source = source;
                      if (source != null && source != _linkOption) {
                        _version.text = installers
                            .firstWhere((entry) => entry.id == source)
                            .version
                            .split('+')
                            .first;
                      }
                    }),
            ),
            const SizedBox(height: 12),
          ],
          TextFormField(
            controller: _version,
            enabled: !_saving,
            readOnly: !_usesLink && sourceAvailable,
            validator: (value) =>
                RegExp(
                  r'^(0|[1-9]\d{0,8})(\.(0|[1-9]\d{0,8})){2}$',
                ).hasMatch(value?.trim() ?? '')
                ? null
                : context.tr('أدخل رقم إصدار ثابت مثل 1.2.3.'),
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              labelText: context.tr('الإصدار البديل'),
              hintText: '1.2.3',
            ),
          ),
          if (_usesLink) ...[
            const SizedBox(height: 12),
            TextFormField(
              controller: _download,
              enabled: !_saving,
              validator: (value) {
                final uri = Uri.tryParse(value?.trim() ?? '');
                return uri != null &&
                        isAllowedUpdateLink(uri) &&
                        uri.toString().length <= 2000
                    ? null
                    : context.tr(
                        'أدخل رابط HTTPS أو رابط HTTP بعنوان IP داخلي.',
                      );
              },
              keyboardType: TextInputType.url,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: context.tr('رابط التحديث'),
              ),
            ),
          ],
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _blockOlder,
            onChanged: _saving
                ? null
                : (value) => setState(() => _blockOlder = value),
            title: Text(context.tr('إيقاف كل إصدار أقدم من النسخة البديلة')),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _blockUnknown,
            onChanged: _saving
                ? null
                : (value) => setState(() => _blockUnknown = value),
            title: Text(context.tr('إيقاف النسخ التي لا ترسل رقم إصدار')),
          ),
          if (_feedback != null) Text(context.tr(_feedback!)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(context.tr('إعداد النسخة البديلة')),
      content: SizedBox(
        width: 440,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _loadFailed
            ? Text(context.tr('تعذّر تحميل سياسة التحديث.'))
            : _buildForm(),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(context.tr('إغلاق')),
        ),
        if (_loadFailed)
          TextButton(
            onPressed: () {
              setState(() => _loading = true);
              _load();
            },
            child: Text(context.tr('إعادة المحاولة')),
          ),
        if (!_loading && !_loadFailed)
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(context.tr(_saving ? 'جارٍ الحفظ...' : 'حفظ')),
          ),
      ],
    );
  }
}
