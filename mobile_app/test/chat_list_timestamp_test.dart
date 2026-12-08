import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mobile_app/core/localization/app_strings.dart';
import 'package:mobile_app/core/utils/formatters.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting('en');
    await initializeDateFormatting('ar');
  });

  tearDown(() => AppStrings.currentLanguageCode = 'ar');

  // Midday UTC keeps every case on the same calendar day in Egypt time.
  final now = DateTime.utc(2026, 6, 10, 10);

  test('today shows the time, yesterday a word', () {
    AppStrings.currentLanguageCode = 'en';
    final today = formatChatListTimestamp(DateTime.utc(2026, 6, 10, 8), now: now);
    expect(today, contains(':'));
    expect(
      formatChatListTimestamp(DateTime.utc(2026, 6, 9, 10), now: now),
      'Yesterday',
    );
    AppStrings.currentLanguageCode = 'ar';
    expect(
      formatChatListTimestamp(DateTime.utc(2026, 6, 9, 10), now: now),
      'أمس',
    );
  });

  test('this week shows the weekday, older ones a date', () {
    AppStrings.currentLanguageCode = 'en';
    expect(
      formatChatListTimestamp(DateTime.utc(2026, 6, 7, 10), now: now),
      'Sunday',
    );
    expect(
      formatChatListTimestamp(DateTime.utc(2026, 5, 2, 10), now: now),
      '2/5',
    );
    expect(
      formatChatListTimestamp(DateTime.utc(2025, 12, 25, 10), now: now),
      '25/12/2025',
    );
  });
}
