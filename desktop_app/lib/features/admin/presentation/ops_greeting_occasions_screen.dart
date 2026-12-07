import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/localization/app_strings.dart';
import '../../../shared/providers/providers.dart';

const _greetingsEndpoint = '/api/admin/ops/greetings';
typedef _GreetingEdit = ({String date, int leadDays});

String _dateKey(DateTime date) => date.toIso8601String().substring(0, 10);

class OpsGreetingOccasionsScreen extends ConsumerStatefulWidget {
  const OpsGreetingOccasionsScreen({super.key});

  @override
  ConsumerState<OpsGreetingOccasionsScreen> createState() =>
      _OpsGreetingOccasionsScreenState();
}

class _OpsGreetingOccasionsScreenState
    extends ConsumerState<OpsGreetingOccasionsScreen> {
  late Future<Map<String, dynamic>> _data;
  bool _saving = false;

  Dio get _dio => ref.read(authenticatedApiClientProvider).dio;

  @override
  void initState() {
    super.initState();
    _data = _load();
  }

  Future<Map<String, dynamic>> _load() async {
    final response = await _dio.get<Map<String, dynamic>>(_greetingsEndpoint);
    return response.data!['data'] as Map<String, dynamic>;
  }

  void _refresh() {
    final next = _load();
    setState(() {
      _data = next;
    });
  }

  Future<void> _save(String code, _GreetingEdit? edit) async {
    setState(() => _saving = true);
    try {
      await _dio.put<void>(
        '$_greetingsEndpoint/occasions/$code',
        data: {
          'active': edit != null,
          if (edit != null) 'occasionDate': edit.date,
          if (edit != null) 'leadDays': edit.leadDays,
        },
      );
      if (mounted) _refresh();
    } on DioException catch (error) {
      if (!mounted) return;
      final body = error.response?.data;
      final message = body is Map ? body['message'] ?? body['error'] : null;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.tr(message is String ? message : 'تعذّر حفظ جدول التهنئة.'),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _edit(Map<String, dynamic> row, DateTime today) async {
    final edit = await showDialog<_GreetingEdit>(
      context: context,
      builder: (_) => _OccasionDialog(row: row, today: today),
    );
    if (mounted && edit != null) await _save(row['code'] as String, edit);
  }

  Widget _occasion(Map<String, dynamic> row, DateTime today) {
    final active = row['active'] == true;
    final result = row['lastResult'] as Map<String, dynamic>?;
    final status = switch (result?['status']) {
      'queued' => 'قيد الإرسال',
      'completed' => 'اكتملت المعالجة',
      'failed' => 'تعذّر استكمال الإرسال',
      _ => null,
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr(row['title'] as String),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              context.tr(
                row['annual'] == true
                    ? 'يتكرر سنويًا بعد التفعيل'
                    : 'تاريخ يُحدَّد لكل سنة',
              ),
            ),
            if (row['missed'] == true)
              Text(context.tr('فات الموعد. حدّد تاريخًا جديدًا.'))
            else if (active)
              Text('${context.tr('موعد الإرسال')}  ${row['sendDate']} · 10:00')
            else
              Text(context.tr('غير مجدولة')),
            if (row['lastQueuedDate'] != null)
              Text(
                '${context.tr('آخر إرسال')}  ${row['lastQueuedDate']}'
                '${status == null ? '' : ' · ${context.tr(status)}'}',
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                OutlinedButton(
                  onPressed: _saving ? null : () => _edit(row, today),
                  child: Text(
                    context.tr(active ? 'تعديل الموعد' : 'معاينة وجدولة'),
                  ),
                ),
                if (active)
                  TextButton(
                    onPressed: _saving
                        ? null
                        : () => _save(row['code'] as String, null),
                    child: Text(context.tr('إيقاف الجدولة')),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.tr('تهاني المناسبات')),
      actions: [
        IconButton(
          onPressed: _saving ? null : _refresh,
          tooltip: context.tr('تحديث البيانات'),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: FutureBuilder<Map<String, dynamic>>(
      future: _data,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: OutlinedButton(
              onPressed: _refresh,
              child: Text(context.tr('تعذّر تحميل المناسبات. أعد المحاولة.')),
            ),
          );
        }
        final data = snapshot.data;
        if (data == null)
          return const Center(child: CircularProgressIndicator());
        final today = DateTime.parse(data['firstSendDate'] as String);
        final occasions = (data['occasions'] as List)
            .cast<Map<String, dynamic>>();
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          children: [
            Text(
              context.tr(
                'تصل كل تهنئة في محادثة خاصة إلى جميع الحسابات النشطة الساعة ١٠ صباحًا بتوقيت القاهرة.',
              ),
            ),
            const SizedBox(height: 12),
            for (final row in occasions) _occasion(row, today),
          ],
        );
      },
    ),
  );
}

class _OccasionDialog extends StatefulWidget {
  const _OccasionDialog({required this.row, required this.today});

  final Map<String, dynamic> row;
  final DateTime today;

  @override
  State<_OccasionDialog> createState() => _OccasionDialogState();
}

class _OccasionDialogState extends State<_OccasionDialog> {
  late int _leadDays = widget.row['leadDays'] as int;
  late DateTime? _date = _initialDate();

  DateTime? _initialDate() {
    final suggested = DateTime.tryParse(
      widget.row['suggestedDate']?.toString() ?? '',
    );
    final date = DateTime.tryParse(
      widget.row['occasionDate']?.toString() ?? '',
    );
    return date != null && !date.isBefore(widget.today) ? date : suggested;
  }

  Future<void> _chooseDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _date ?? widget.today,
      firstDate: widget.today,
      lastDate: DateTime(widget.today.year + 5, 12, 31),
    );
    if (mounted && date != null) setState(() => _date = date);
  }

  @override
  Widget build(BuildContext context) {
    final date = _date;
    final annual = widget.row['annual'] == true;
    final sendDate = date == null
        ? null
        : DateTime.utc(date.year, date.month, date.day - _leadDays);
    final canSchedule =
        sendDate != null &&
        _dateKey(sendDate).compareTo(_dateKey(widget.today)) >= 0;
    return AlertDialog(
      title: Text(context.tr(widget.row['title'] as String)),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.row['text'] as String,
                textDirection: TextDirection.rtl,
              ),
              const Divider(height: 32),
              if (annual && date != null)
                Text('${context.tr('تاريخ المناسبة')}  ${_dateKey(date)}')
              else
                OutlinedButton.icon(
                  onPressed: _chooseDate,
                  icon: const Icon(Icons.event_outlined),
                  label: Text(
                    date == null
                        ? context.tr('اختر تاريخ المناسبة')
                        : _dateKey(date),
                  ),
                ),
              const SizedBox(height: 12),
              Text(context.tr('عدد الأيام قبل المناسبة')),
              DropdownButton<int>(
                value: _leadDays,
                items: [
                  for (var days = 0; days <= 7; days++)
                    DropdownMenuItem(value: days, child: Text('$days')),
                ],
                onChanged: (value) => setState(() => _leadDays = value!),
              ),
              if (sendDate != null)
                Text(
                  '${context.tr('موعد الإرسال')}  ${_dateKey(sendDate)} · 10:00',
                ),
              if (annual && date != null)
                TextButton(
                  onPressed: () => setState(() {
                    _date = DateTime(date.year + 1, date.month, date.day);
                  }),
                  child: Text(context.tr('اختيار موعد العام القادم')),
                ),
              const SizedBox(height: 8),
              Text(context.tr('المستلمون هم جميع الحسابات النشطة.')),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr('إلغاء')),
        ),
        FilledButton(
          onPressed: !canSchedule
              ? null
              : () => Navigator.pop(context, (
                  date: _dateKey(date!),
                  leadDays: _leadDays,
                )),
          child: Text(context.tr('تأكيد الجدولة للجميع')),
        ),
      ],
    );
  }
}
