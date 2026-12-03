import 'package:desktop_app/core/localization/app_strings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final originalLanguage = AppStrings.currentLanguageCode;

  tearDown(() => AppStrings.currentLanguageCode = originalLanguage);

  test('English translates system monitor and admin count templates', () {
    AppStrings.currentLanguageCode = 'en';

    expect(
      AppStrings.current('متوسط زمن طلبات السيرفر 42 ms'),
      'Average server request latency: 42 ms',
    );
    expect(
      AppStrings.current('سجل المشاكل والأخطاء (3)'),
      'Issue and error log (3)',
    );
    expect(AppStrings.current('توليد 12 حساب الآن'), 'Generate 12 accounts now');
    expect(AppStrings.current('آخر تحديث: اليوم'), 'Last updated: اليوم');
    expect(AppStrings.current('المدير: أحمد علي'), 'Manager: أحمد علي');
    expect(AppStrings.current('تحديد الكل (7)'), 'Select all (7)');
    expect(
      AppStrings.current('المرسلون (4) ومشرفو البث (2)'),
      'Senders (4) and broadcast moderators (2)',
    );
    expect(
      AppStrings.current('الأعضاء (9) والمشرفون (2)'),
      'Members (9) and moderators (2)',
    );
    expect(
      AppStrings.current('تم حفظ صلاحيات "مشرف" بنجاح.'),
      '"مشرف" permissions were saved successfully.',
    );
  });
}
