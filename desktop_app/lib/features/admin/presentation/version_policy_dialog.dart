import 'package:flutter/material.dart';
import 'package:dio/dio.dart';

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
    this.rule,
  });

  final UpdateManagementRepository repository;
  final List<ManagedUpdateRelease> releases;
  final ManagedVersionRule? rule;

  @override
  State<VersionPolicyDialog> createState() => _VersionPolicyDialogState();
}

class _VersionPolicyDialogState extends State<VersionPolicyDialog> {
  static const _linkOption = 'custom-link';
  static const platforms = {
    'windows': 'Windows',
    'android': 'Android',
    'ios': 'iPhone / iPad',
  };

  final _form = GlobalKey<FormState>();
  final _minimum = TextEditingController();
  final _download = TextEditingController();
  final _policies = <String, ManagedVersionPolicy>{};

  String _platform = 'windows';
  bool _enabled = false;
  bool _blockUnknown = false;
  bool _loading = true;
  bool _loadFailed = false;
  bool _saving = false;
  String? _feedback;
  String? _releaseId;
  bool get _usesLink => _platform != 'windows' || _releaseId == _linkOption;

  Iterable<ManagedUpdateRelease> get _windowsInstallers =>
      widget.releases.where(
        (release) =>
            release.isEnabled &&
            release.platform == 'desktop_windows' &&
            release.version.split('+').first != widget.rule?.version &&
            release.packageType != 'delta' &&
            const {'exe', 'msi'}.contains(release.installerKind) &&
            release.fileName?.isNotEmpty == true &&
            (release.externalDownloadUrl?.isEmpty ?? true),
      );

  @override
  void initState() {
    super.initState();
    final rule = widget.rule;
    if (rule == null) {
      _load();
    } else {
      _platform = rule.platform;
      _enabled = true;
      _loading = false;
      _minimum.text = rule.minimumVersion ?? '';
      _download.text = rule.releaseId == null ? rule.downloadUrl ?? '' : '';
      _releaseId =
          rule.releaseId ?? (rule.downloadUrl == null ? null : _linkOption);
    }
  }

  @override
  void dispose() {
    _minimum.dispose();
    _download.dispose();
    super.dispose();
  }

  void _populate(String platform) {
    final policy = _policies[platform];
    _platform = platform;
    _enabled = policy != null;
    _minimum.text = policy?.minimumVersion ?? '';
    _download.text = policy?.releaseId == null ? policy?.downloadUrl ?? '' : '';
    _blockUnknown = policy?.blockUnknown ?? false;
    _releaseId = policy == null ? null : policy.releaseId ?? _linkOption;
  }

  Future<void> _load() async {
    try {
      final policies = await widget.repository.listVersionPolicies();
      if (!mounted) return;
      setState(() {
        _policies
          ..clear()
          ..addEntries(
            policies.map((policy) => MapEntry(policy.platform, policy)),
          );
        _populate(_platform);
        _loadFailed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String? _validateVersion(String? value) {
    final valid = RegExp(
      r'^(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})$',
    ).hasMatch(value?.trim() ?? '');
    return valid ? null : context.tr('أدخل رقم إصدار ثابت مثل 1.2.3.');
  }

  String? _validateUrl(String? value) {
    final url = Uri.tryParse(value?.trim() ?? '');
    if (url == null ||
        !isAllowedUpdateLink(url) ||
        url.toString().length > 2000) {
      return context.tr('أدخل رابط HTTPS أو رابط HTTP بعنوان IP داخلي.');
    }
    return null;
  }

  Future<void> _save() async {
    if (_enabled && !(_form.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _feedback = null;
    });
    try {
      final rule = widget.rule;
      if (rule != null) {
        await widget.repository.saveVersionRule(
          platform: rule.platform,
          version: rule.version,
          blocked: true,
          minimumVersion: _minimum.text.trim(),
          downloadUrl: _usesLink ? _download.text.trim() : null,
          releaseId: _usesLink ? null : _releaseId,
        );
        if (mounted) Navigator.of(context).pop(true);
        return;
      }
      final policy = await widget.repository.saveVersionPolicy(
        platform: _platform,
        enabled: _enabled,
        minimumVersion: _minimum.text.trim(),
        downloadUrl: _download.text.trim(),
        blockUnknown: _blockUnknown,
        releaseId: _usesLink ? null : _releaseId,
      );
      if (!mounted) return;
      setState(() {
        if (policy == null) {
          _policies.remove(_platform);
        } else {
          _policies[_platform] = policy;
        }
        _populate(_platform);
        _feedback = 'تم حفظ سياسة التحديث.';
      });
    } on DioException catch (error) {
      final mapped = error.error;
      if (mounted) {
        setState(
          () => _feedback = mapped is ApiException
              ? mapped.message
              : 'تعذّر حفظ سياسة التحديث.',
        );
      }
    } catch (_) {
      if (mounted) setState(() => _feedback = 'تعذّر حفظ سياسة التحديث.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _buildForm() {
    final installers = _windowsInstallers.toList();
    final selectedInstaller =
        _releaseId == _linkOption ||
            installers.any((item) => item.id == _releaseId)
        ? _releaseId
        : null;
    return Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.rule == null) ...[
            DropdownButtonFormField<String>(
              initialValue: _platform,
              decoration: InputDecoration(labelText: context.tr('المنصة')),
              items: [
                for (final entry in platforms.entries)
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)),
              ],
              onChanged: _saving
                  ? null
                  : (value) {
                      if (value == null) return;
                      setState(() {
                        _populate(value);
                        _feedback = null;
                      });
                    },
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.tr('إيقاف الإصدارات القديمة')),
              subtitle: Text(
                context.tr('سيُطلب من المستخدمين التحديث قبل المتابعة.'),
              ),
              value: _enabled,
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _enabled = value),
            ),
          ] else
            Text(
              context.tr(
                'الأجهزة المتصلة بهذا الإصدار ستحتاج إلى التحديث قبل المتابعة.',
              ),
            ),
          if (_enabled) ...[
            if (_platform == 'windows') ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: ValueKey(_policies['windows']?.releaseId),
                initialValue: selectedInstaller,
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
                    : (id) => setState(() {
                        _releaseId = id;
                        if ((widget.rule != null ||
                                _minimum.text.trim().isEmpty) &&
                            id != null &&
                            id != _linkOption) {
                          _minimum.text = installers
                              .firstWhere((release) => release.id == id)
                              .version
                              .split('+')
                              .first;
                        }
                      }),
              ),
              if (installers.isEmpty)
                Text(
                  context.tr(
                    'ارفع مُثبّت EXE أو MSI وفعّله من تبويب الإصدارات.',
                  ),
                )
              else if (!_usesLink)
                Text(
                  context.tr('المُثبّت المختار متاح للتنزيل قبل تسجيل الدخول.'),
                ),
              if (_policies['windows']?.available == false)
                Text(
                  context.tr(
                    'المُثبّت المحفوظ غير متاح. اختر مُثبّتًا آخر لاستئناف المنع.',
                  ),
                ),
            ],
            const SizedBox(height: 12),
            TextFormField(
              controller: _minimum,
              enabled: !_saving,
              readOnly:
                  widget.rule != null &&
                  !_usesLink &&
                  selectedInstaller != null,
              validator: _validateVersion,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: context.tr(
                  widget.rule == null ? 'أقل إصدار مسموح به' : 'الإصدار البديل',
                ),
                hintText: '1.2.3',
              ),
            ),
            if (_usesLink) ...[
              const SizedBox(height: 12),
              TextFormField(
                controller: _download,
                enabled: !_saving,
                validator: _validateUrl,
                keyboardType: TextInputType.url,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: context.tr('رابط التحديث'),
                ),
              ),
            ],
            const SizedBox(height: 6),
            if (widget.rule == null)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('إيقاف النسخ التي لا ترسل رقم إصدار')),
                subtitle: Text(
                  context.tr(
                    'فعّل هذا الخيار بعد التأكد من أن الإصدار البديل يرسل رقمه.',
                  ),
                ),
                value: _blockUnknown,
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _blockUnknown = value),
              ),
          ],
          if (_feedback != null) ...[
            const SizedBox(height: 8),
            Text(context.tr(_feedback!)),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(
        widget.rule == null
            ? context.tr('سياسة الحد الأدنى')
            : '${context.tr('إيقاف الإصدار')} ${widget.rule!.version}',
      ),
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
              setState(() {
                _loading = true;
                _loadFailed = false;
              });
              _load();
            },
            child: Text(context.tr('إعادة المحاولة')),
          ),
        if (!_loading && !_loadFailed)
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(
              context.tr(
                _saving
                    ? 'جارٍ الحفظ...'
                    : widget.rule == null || widget.rule!.blocked
                    ? 'حفظ'
                    : 'إيقاف الإصدار',
              ),
            ),
          ),
      ],
    );
  }
}
