import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/localization/app_strings.dart';
import '../../../core/utils/formatters.dart';
import '../../../shared/providers/providers.dart';
import 'ops_greeting_occasions_screen.dart';

class OpsNotificationsScreen extends ConsumerStatefulWidget {
  const OpsNotificationsScreen({
    super.key,
    required this.channel,
    this.embedded = false,
  });

  final String channel;
  final bool embedded;

  @override
  ConsumerState<OpsNotificationsScreen> createState() =>
      _OpsNotificationsScreenState();
}

class _OpsNotificationsScreenState
    extends ConsumerState<OpsNotificationsScreen> {
  final _known = <String, Map<String, dynamic>>{};
  Set<String> _selected = {};
  Set<String> _saved = {};
  List<String> _visible = [];
  Map<String, dynamic>? _health;
  Timer? _searchTimer;
  String _query = '';
  String? _error;
  bool _healthError = false;
  bool _loading = true;
  bool _saving = false;
  bool _loaded = false;
  int _revision = 0;

  bool get _isHealth => widget.channel == 'health';
  bool get _isMorning => widget.channel == 'morning';
  bool get _dirty =>
      _selected.length != _saved.length || !_selected.containsAll(_saved);
  String get _endpoint => '/api/admin/ops/${widget.channel}/recipients';

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    await Future.wait([_loadRecipients(), if (_isHealth) _loadHealth()]);
  }

  Future<void> _loadHealth() async {
    try {
      final response = await ref
          .read(authenticatedApiClientProvider)
          .dio
          .get<Map<String, dynamic>>('/api/admin/ops/health');
      if (mounted) {
        setState(() {
          _health = response.data?['data'] as Map<String, dynamic>?;
          _healthError = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _healthError = true);
    }
  }

  Future<void> _loadRecipients() async {
    final revision = ++_revision;
    try {
      final response = await ref
          .read(authenticatedApiClientProvider)
          .dio
          .get<Map<String, dynamic>>(_endpoint, queryParameters: {'q': _query});
      if (!mounted || revision != _revision) return;
      final data = response.data?['data'] as Map<String, dynamic>? ?? const {};
      final users = (data['users'] as List? ?? const [])
          .whereType<Map<String, dynamic>>();
      setState(() {
        if (!_loaded || (!_saving && !_dirty)) {
          _saved = (data['recipients'] as List? ?? const [])
              .whereType<String>()
              .toSet();
          _selected = Set.of(_saved);
          _loaded = true;
        }
        _visible = [];
        for (final user in users) {
          final id = user['id'] as String;
          _known[id] = user;
          if (_query.isEmpty || _searchMatches(user)) _visible.add(id);
        }
        _error = null;
      });
    } catch (_) {
      if (mounted && revision == _revision) {
        setState(() => _error = 'تعذّر تحميل قائمة المستلمين.');
      }
    } finally {
      if (mounted && revision == _revision) setState(() => _loading = false);
    }
  }

  bool _searchMatches(Map<String, dynamic> user) {
    final query = _query.toLowerCase();
    return (user['fullName'] as String? ?? '').toLowerCase().contains(query) ||
        (user['username'] as String? ?? '').toLowerCase().contains(query);
  }

  void _search(String value) {
    _revision++;
    setState(() => _query = value.trim());
    _searchTimer?.cancel();
    _searchTimer = Timer(const Duration(milliseconds: 250), _loadRecipients);
  }

  Future<void> _save() async {
    final selected = Set<String>.of(_selected);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(authenticatedApiClientProvider)
          .dio
          .put<void>(_endpoint, data: {'recipients': selected.toList()});
      if (!mounted) return;
      setState(() => _saved = selected);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.tr('تم حفظ المستلمين.'))));
    } catch (_) {
      if (mounted) setState(() => _error = 'تعذّر حفظ المستلمين.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _openGreetings(Widget screen) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
  }

  void _showMorningSamples() {
    final samples = ref
        .read(authenticatedApiClientProvider)
        .dio
        .get<Map<String, dynamic>>('/api/admin/ops/greetings')
        .then((response) {
          final data = response.data?['data'] as Map<String, dynamic>?;
          final morning = data?['morning'] as Map<String, dynamic>?;
          return morning?['samples'] as List? ?? const [];
        });
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('نماذج التحيات الصباحية')),
        content: SizedBox(
          width: 430,
          child: FutureBuilder<List>(
            future: samples,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Text(context.tr('تعذّر تحميل نماذج التحيات.'));
              }
              if (!snapshot.hasData) return const LinearProgressIndicator();
              return ListView.separated(
                shrinkWrap: true,
                itemCount: snapshot.data!.length,
                separatorBuilder: (_, _) => const Divider(height: 24),
                itemBuilder: (_, index) => Text(
                  snapshot.data![index].toString(),
                  textDirection: TextDirection.rtl,
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('إغلاق')),
          ),
        ],
      ),
    );
  }

  Widget _healthSection(BuildContext context) {
    final data = _health;
    final metrics = data?['metrics'] as Map<String, dynamic>?;
    final temperature = metrics?['temperature'] as Map<String, dynamic>?;
    final disks = (metrics?['disks'] as List? ?? const [])
        .whereType<Map<String, dynamic>>();
    final alerts = (data?['alerts'] as List? ?? const [])
        .whereType<Map<String, dynamic>>();
    final updated = DateTime.tryParse(data?['sampledAt']?.toString() ?? '');
    final limits = data?['limits'] as Map<String, dynamic>? ?? const {};
    final colors = Theme.of(context).colorScheme;

    String number(Object? reading, String suffix) => reading is num
        ? '${reading.toStringAsFixed(0)}$suffix'
        : context.tr('غير متاح');

    Widget reading(String label, Object? value, String unit) =>
        Chip(label: Text('${context.tr(label)}  ${number(value, unit)}'));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.tr('حالة الخادم'),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        if (updated != null)
          Text('${context.tr('آخر قياس')}  ${formatDate(updated)}'),
        if (_healthError)
          Text(
            context.tr('تعذّر تحميل حالة الخادم.'),
            style: TextStyle(color: colors.error),
          ),
        if (metrics == null && !_healthError)
          Text(context.tr('في انتظار أول قياس للخادم.')),
        if (metrics != null) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              reading('الذاكرة', metrics['memory'], '%'),
              reading('المعالج', metrics['cpu'], '%'),
              reading('الحرارة', temperature?['celsius'], ' °C'),
              reading('أخطاء آخر ٥ دقائق', metrics['errors'], ''),
            ],
          ),
          for (final disk in disks)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.storage_outlined),
              title: Text(
                (disk['labels'] as List? ?? const [])
                    .map((label) => context.tr(label.toString()))
                    .join(' · '),
              ),
              subtitle: Text(
                '${context.tr('المستخدم')} ${number(disk['usedPercent'], '%')}  ·  '
                '${context.tr('المتاح')} ${number((disk['freeBytes'] as num?) == null ? null : (disk['freeBytes'] as num) / 1073741824, ' GB')}',
              ),
            ),
          Text(
            '${context.tr('حدود التنبيه')}  '
            '${context.tr('الذاكرة')} ${number(limits['memory'], '%')}  ·  '
            '${context.tr('المعالج')} ${number(limits['cpu'], '%')}  ·  '
            '${context.tr('القرص')} ${number(limits['disk'], '%')}  ·  '
            '${context.tr('الحرارة')} ${number(limits['temperature'], ' °C')}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          for (final alert in alerts)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.warning_amber_rounded, color: colors.error),
              title: Text(
                (alert['summary'] as Map?)?['title']?.toString() ?? '',
              ),
              subtitle: Text(
                (alert['summary'] as Map?)?['reading']?.toString() ?? '',
              ),
            ),
        ],
        const Divider(height: 28),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final title = context.tr(switch (widget.channel) {
      'health' => 'تنبيهات صحة الخادم',
      'morning' => 'التحيات الصباحية',
      _ => 'مستلمو إشعارات النسخ',
    });
    final refreshButton = IconButton(
      tooltip: context.tr('تحديث البيانات'),
      onPressed: _refresh,
      icon: const Icon(Icons.refresh),
    );
    final users = <String>{
      ..._selected.where(
        (id) => _known[id] != null && _searchMatches(_known[id]!),
      ),
      ..._visible,
    }.toList();
    final body = SafeArea(
      child: Column(
        children: [
          Expanded(
            child: RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(20),
                children: [
                  if (widget.embedded)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              title,
                              style: Theme.of(context).textTheme.headlineSmall,
                            ),
                          ),
                          refreshButton,
                        ],
                      ),
                    ),
                  if (_isHealth) ...[
                    Card(
                      child: Column(
                        children: [
                          ListTile(
                            leading: const Icon(Icons.wb_sunny_outlined),
                            title: Text(context.tr('التحيات الصباحية')),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _openGreetings(
                              const OpsNotificationsScreen(channel: 'morning'),
                            ),
                          ),
                          const Divider(height: 1),
                          ListTile(
                            leading: const Icon(Icons.celebration_outlined),
                            title: Text(context.tr('تهاني المناسبات')),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _openGreetings(
                              const OpsGreetingOccasionsScreen(),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    _healthSection(context),
                  ],
                  if (_isMorning)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        onPressed: _showMorningSamples,
                        icon: const Icon(Icons.preview_outlined),
                        label: Text(context.tr('نماذج التحيات الصباحية')),
                      ),
                    ),
                  Text(
                    context.tr('المستلمون'),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    context.tr(switch (widget.channel) {
                      'health' =>
                        'ترسل التنبيهات بالعربي في محادثة خاصة من ismart System.',
                      'morning' =>
                        'تحية خاصة باسم الموظف من الأحد إلى الخميس، الساعة ١٠ صباحًا بتوقيت القاهرة.',
                      _ =>
                        'ترسل نتيجة النسخ بالعربي في محادثة خاصة من ismart Backup.',
                    }),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    onChanged: _search,
                    maxLength: 80,
                    decoration: InputDecoration(
                      counterText: '',
                      prefixIcon: const Icon(Icons.search),
                      hintText: context.tr(
                        'ابحث عن موظف بالاسم أو اسم المستخدم',
                      ),
                    ),
                  ),
                  if (_loading) const LinearProgressIndicator(),
                  if (_error != null)
                    ListTile(
                      title: Text(
                        context.tr(_error!),
                        style: TextStyle(color: colors.error),
                      ),
                      trailing: TextButton(
                        onPressed: _refresh,
                        child: Text(context.tr('إعادة المحاولة')),
                      ),
                    ),
                  if (_loaded && users.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(context.tr('لا توجد حسابات مطابقة.')),
                    ),
                  if (users.isNotEmpty)
                    Card(
                      margin: const EdgeInsets.only(top: 12),
                      elevation: 0,
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          for (
                            var index = 0;
                            index < users.length;
                            index++
                          ) ...[
                            if (index > 0)
                              const Divider(height: 0.5, thickness: 0.5),
                            CheckboxListTile(
                              key: ValueKey(users[index]),
                              value: _selected.contains(users[index]),
                              title: Text(
                                _known[users[index]]?['fullName']?.toString() ??
                                    '',
                              ),
                              subtitle: Text(
                                _known[users[index]]?['username']?.toString() ??
                                    '',
                              ),
                              onChanged:
                                  _saving ||
                                      (_selected.length >= 50 &&
                                          !_selected.contains(users[index]))
                                  ? null
                                  : (value) => setState(() {
                                      if (value == true) {
                                        _selected.add(users[index]);
                                      } else {
                                        _selected.remove(users[index]);
                                      }
                                    }),
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('${context.tr('عدد المستلمين')}  ${_selected.length}'),
                FilledButton.icon(
                  onPressed: _saving || !_dirty || !_loaded ? null : _save,
                  icon: const Icon(Icons.check),
                  label: Text(
                    context.tr(_saving ? 'جارٍ الحفظ...' : 'حفظ المستلمين'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return widget.embedded
        ? body
        : Scaffold(
            appBar: AppBar(title: Text(title), actions: [refreshButton]),
            body: body,
          );
  }
}
