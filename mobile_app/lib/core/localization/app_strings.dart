import 'package:flutter/widgets.dart';

/// App-owned translations for strings that have been migrated from the UI.
/// Keep keys in Arabic so existing Arabic copy remains the source of truth.
class AppStrings {
  AppStrings._();

  static const _english = <String, String>{
    'إعدادات الخادم': 'Server settings',
    'تحديد عنوان خادم المؤسسة للربط': 'Set the organization server address',
    'عنوان الخادم API': 'Server API address',
    'استخدم الدومين أو العنوان الخاص بالسيرفر. إذا كتبت IP فقط سيتم استكمال http تلقائياً.':
        'Enter the server domain or address. If you enter only an IP address, http:// will be added automatically.',
    'إعادة الافتراضي': 'Reset to default',
    'إلغاء': 'Cancel',
    'أدخل عنوان خادم صحيح أولاً.': 'Enter a valid server address first.',
    'حفظ وتطبيق': 'Save and apply',
    'الخادم الافتراضي': 'Default server',
    'سجّل الدخول بحساب العمل': 'Sign in with your work account',
    'اسم المستخدم أو الكود الوظيفي': 'Username or employee ID',
    'يرجى إدخال اسم المستخدم': 'Enter your username',
    'كلمة المرور': 'Password',
    'يرجى إدخال كلمة المرور': 'Enter your password',
    'تذكر اسم المستخدم': 'Remember username',
    'لحفظ الحساب والدخول السريع مستقبلاً':
        'Save your account for faster sign-in next time',
    'تسجيل الدخول': 'Sign in',
    'سياسة الخصوصية وأمان البيانات': 'Privacy and data security',
    '© 2026 iSmart Messenger • الإصدار المؤسسي الموحد':
        '© 2026 iSmart Messenger • Unified enterprise edition',
    'كلمة المرور غير صحيحة.': 'Incorrect password.',
    'اسم المستخدم غير مسجل.': 'Username not found.',
    'الحساب معطّل من الإدارة. تواصل مع المسؤول.':
        'This account was disabled by an administrator. Contact your administrator.',
    'فشل تسجيل الدخول. تأكد من بيانات الحساب.':
        'Sign-in failed. Check your account details.',
    'تم تجاوز عدد محاولات تسجيل الدخول. حاول مرة أخرى بعد قليل.':
        'Too many sign-in attempts. Try again shortly.',
    'الخادم يواجه مشكلة مؤقتة. حاول مرة أخرى بعد قليل.':
        'The server is temporarily unavailable. Try again shortly.',
    'تعذر الاتصال بالخادم. تحقق من الشبكة وحاول مرة أخرى.':
        'Could not connect to the server. Check your network and try again.',
    'تعذر الاتصال بالخادم. تحقق من عنوان الخادم واتصال الشبكة ثم أعد المحاولة.':
        'Could not connect to the server. Check the server address and network, then try again.',
    'فشل تسجيل الدخول. حاول مرة أخرى.': 'Sign-in failed. Try again.',
  };

  static String text(BuildContext context, String arabic) {
    if (Localizations.localeOf(context).languageCode != 'en') return arabic;
    return _english[arabic] ?? arabic;
  }
}

extension AppStringsContext on BuildContext {
  String tr(String arabic) => AppStrings.text(this, arabic);
}
