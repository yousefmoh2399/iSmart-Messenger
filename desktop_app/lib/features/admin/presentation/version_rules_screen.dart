import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../../../core/localization/app_strings.dart';
import '../../../core/network/api_exception.dart';
import '../data/update_management_repository.dart';
import '../models/update_management_models.dart';
import 'version_policy_dialog.dart';

class VersionRulesScreen extends StatefulWidget {
  const VersionRulesScreen({
    super.key,
    required this.repository,
    required this.releases,
  });

  final UpdateManagementRepository repository;
  final List<ManagedUpdateRelease> releases;

  @override
  State<VersionRulesScreen> createState() => _VersionRulesScreenState();
}

class _VersionRulesScreenState extends State<VersionRulesScreen> {
  static const _platforms = {
    'windows': 'Windows',
    'android': 'Android',
    'ios': 'iPhone / iPad',
  };

  ManagedVersionRules? _data;
  bool _busy = false;
  String? _error;
  String _platform = 'windows';
  String _search = '';

  @override
  void initState() {
    super.initState();
    _run(() async {});
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      final data = await widget.repository.listVersionRules();
      if (mounted) setState(() => _data = data);
    } catch (error) {
      final mapped = error is DioException ? error.error : error;
      if (mounted) {
        setState(
          () => _error = mapped is ApiException
              ? mapped.message
              : 'تعذّر تحديث قائمة الإصدارات.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addVersion() async {
    final version = await showDialog<String>(
      context: context,
      builder: (_) => _AddVersionDialog(platform: _platforms[_platform]!),
    );
    if (!mounted || version == null) return;
    await _register(version);
  }

  Future<void> _register(String version) => _run(
    () => widget.repository.saveVersionRule(
      platform: _platform,
      version: version,
    ),
  );

  ManagedVersionPolicy? get _replacement => _data?.replacements
      .where((entry) => entry.platform == _platform && entry.available)
      .firstOrNull;

  Future<void> _setBlocked(ManagedVersionRule rule, bool blocked) => _run(
    () => widget.repository.saveVersionRule(
      platform: rule.platform,
      version: rule.version,
      blocked: blocked,
    ),
  );

  Future<void> _editReplacement() async {
    await showDialog<void>(
      context: context,
      builder: (_) => VersionPolicyDialog(
        repository: widget.repository,
        releases: widget.releases,
        sharedPlatform: _platform,
        suggestedReplacement: _replacement,
      ),
    );
    if (mounted) await _run(() async {});
  }

  static int _newestFirst(ManagedVersionRule a, ManagedVersionRule b) {
    final left = a.version.split('-');
    final right = b.version.split('-');
    final leftParts = left.first.split('.');
    final rightParts = right.first.split('.');
    for (var index = 0; index < 3; index++) {
      final difference =
          int.parse(rightParts[index]) - int.parse(leftParts[index]);
      if (difference != 0) return difference;
    }
    if ((left.length == 1) != (right.length == 1)) {
      return left.length == 1 ? -1 : 1;
    }
    return b.version.compareTo(a.version);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final managed =
        _data?.rules.where((rule) => rule.platform == _platform).toList() ?? [];
    final registered = managed.map((rule) => rule.version).toSet();
    final observed =
        _data?.observed
            .where(
              (rule) =>
                  rule.platform == _platform &&
                  !registered.contains(rule.version),
            )
            .toList() ??
        [];
    final hasFloor =
        _data?.floors.any(
          (floor) =>
              floor.platform == _platform &&
              floor.available &&
              floor.floorEnabled,
        ) ??
        false;
    final entries =
        managed.where((rule) => rule.version.contains(_search)).toList()
          ..sort(_newestFirst);
    final suggestions =
        observed.where((rule) => rule.version.contains(_search)).toList()
          ..sort(_newestFirst);

    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('التحديث الإجباري')),
        actions: [
          IconButton(
            tooltip: context.tr('تحديث البيانات'),
            onPressed: _busy ? null : () => _run(() async {}),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: ListView(
              padding: const EdgeInsetsDirectional.fromSTEB(18, 12, 18, 24),
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final platform in _platforms.entries)
                      ChoiceChip(
                        label: Text(platform.value),
                        selected: platform.key == _platform,
                        onSelected: _busy
                            ? null
                            : (_) => setState(() => _platform = platform.key),
                      ),
                    FilledButton.icon(
                      onPressed: _busy || _data == null ? null : _addVersion,
                      icon: const Icon(Icons.add),
                      label: Text(context.tr('إضافة إصدار')),
                    ),
                    TextButton(
                      onPressed: _busy ? null : _editReplacement,
                      child: Text(context.tr('إعداد النسخة البديلة')),
                    ),
                  ],
                ),
                if (_data != null)
                  ListTile(
                    leading: const Icon(Icons.system_update_alt),
                    title: Text(
                      context.tr(
                        _replacement == null
                            ? 'حدّد النسخة البديلة للمنصة أولًا.'
                            : 'الإصدار البديل',
                      ),
                    ),
                    subtitle: _replacement == null
                        ? null
                        : Text(_replacement!.minimumVersion),
                  ),
                const SizedBox(height: 12),
                TextField(
                  onChanged: (value) => setState(() => _search = value.trim()),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: context.tr('ابحث برقم الإصدار'),
                  ),
                ),
                if (_busy) const LinearProgressIndicator(),
                if (_error != null)
                  ListTile(
                    leading: Icon(Icons.error_outline, color: colors.error),
                    title: Text(context.tr(_error!)),
                    trailing: TextButton(
                      onPressed: _busy ? null : () => _run(() async {}),
                      child: Text(context.tr('إعادة المحاولة')),
                    ),
                  ),
                if (hasFloor)
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(
                      context.tr('سياسة الحد الأدنى مفعّلة أيضًا لهذه المنصة.'),
                    ),
                  ),
                if (_data?.floors.any(
                      (item) =>
                          item.platform == _platform &&
                          item.available &&
                          item.blockUnknown,
                    ) ??
                    false)
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(
                      context.tr('النسخ مجهولة الإصدار موقوفة لهذه المنصة.'),
                    ),
                  ),
                if (_data != null) ...[
                  _heading(context, 'الإصدارات المسجّلة'),
                  _group(
                    context,
                    entries.isEmpty
                        ? [
                            ListTile(
                              title: Text(
                                context.tr(
                                  'لا توجد إصدارات مسجّلة تطابق البحث.',
                                ),
                              ),
                            ),
                          ]
                        : entries
                              .map((rule) => _ruleTile(context, rule))
                              .toList(),
                  ),
                  if (suggestions.isNotEmpty) ...[
                    _heading(context, 'إصدارات رصدها الخادم'),
                    _group(
                      context,
                      suggestions
                          .map((rule) => _ruleTile(context, rule))
                          .toList(),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _heading(BuildContext context, String text) => Padding(
    padding: const EdgeInsetsDirectional.only(top: 22, bottom: 8),
    child: Text(
      context.tr(text),
      style: Theme.of(context).textTheme.titleMedium,
    ),
  );

  Widget _group(BuildContext context, List<Widget> tiles) => DecoratedBox(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Column(
      children: [
        for (var i = 0; i < tiles.length; i++) ...[
          if (i > 0)
            const Divider(
              height: 0.5,
              thickness: 0.5,
              indent: 52,
              endIndent: 12,
            ),
          tiles[i],
        ],
      ],
    ),
  );

  Widget _ruleTile(BuildContext context, ManagedVersionRule rule) {
    final colors = Theme.of(context).colorScheme;
    final replacement = _replacement;
    final enforced = rule.effectiveBlocked ?? (rule.blocked && rule.available);
    final isBlocked = enforced || rule.blocked;
    final status = enforced
        ? 'الإصدار موقوف'
        : rule.blocked
        ? 'إيقاف معلّق لعدم توفر البديل'
        : 'الإصدار مسموح';
    final canChange =
        !_busy &&
        (isBlocked ||
            (replacement != null &&
                replacement.minimumVersion != rule.version));
    return ListTile(
      leading: Icon(
        isBlocked ? Icons.block_outlined : Icons.check_circle_outline,
        color: isBlocked ? colors.error : colors.primary,
      ),
      title: Text(
        rule.version,
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.start,
      ),
      subtitle: Text(context.tr(status)),
      trailing: OutlinedButton(
        onPressed: canChange ? () => _setBlocked(rule, !isBlocked) : null,
        child: Text(context.tr(isBlocked ? 'سماح' : 'إيقاف')),
      ),
    );
  }
}

class _AddVersionDialog extends StatefulWidget {
  const _AddVersionDialog({required this.platform});
  final String platform;

  @override
  State<_AddVersionDialog> createState() => _AddVersionDialogState();
}

class _AddVersionDialogState extends State<_AddVersionDialog> {
  final _form = GlobalKey<FormState>();
  final _version = TextEditingController();

  @override
  void dispose() {
    _version.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    void submit() {
      if (_form.currentState!.validate()) {
        Navigator.of(context).pop(_version.text.trim());
      }
    }

    return AlertDialog(
      title: Text('${context.tr('إضافة إصدار')} · ${widget.platform}'),
      content: Form(
        key: _form,
        child: TextFormField(
          controller: _version,
          autofocus: true,
          maxLength: 40,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
            labelText: context.tr('رقم الإصدار'),
            hintText: '1.2.3',
          ),
          validator: (value) =>
              RegExp(
                r'^(0|[1-9]\d{0,8})(\.(0|[1-9]\d{0,8})){2}(-[\w.-]+)?(\+[\w.-]+)?$',
              ).hasMatch(value?.trim() ?? '')
              ? null
              : context.tr('أدخل رقم إصدار صالحًا مثل 1.2.3.'),
          onFieldSubmitted: (_) => submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('إلغاء')),
        ),
        FilledButton(onPressed: submit, child: Text(context.tr('إضافة'))),
      ],
    );
  }
}
