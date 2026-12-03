import 'package:flutter/widgets.dart';

/// App-owned translations for strings that have been migrated from the UI.
/// Keep keys in Arabic so existing Arabic copy remains the source of truth.
class AppStrings {
  AppStrings._();

  static const _english = <String, String>{
    'إعدادات الخادم': 'Server settings',
    'عنوان API': 'API address',
    'سيتم فحص الاتصال بالخادم قبل حفظ العنوان.':
        'The server connection will be checked before saving the address.',
    'إعادة الافتراضي': 'Reset to default',
    'إلغاء': 'Cancel',
    'أدخل عنوان خادم صحيح أولًا.': 'Enter a valid server address first.',
    'حفظ': 'Save',
    'واجهة مكتبية حديثة لإدارة الملفات، متابعة المحادثات الداخلية، والوصول السريع إلى كل ما يخص حسابك من مكان واحد.':
        'A modern desktop app for managing files, following internal conversations, and accessing your account in one place.',
    'تطبيق موبايل': 'Mobile app',
    'ملفات PDF': 'PDF files',
    'شات داخلي': 'Internal chat',
    'تسجيل الدخول': 'Sign in',
    'استخدم حسابك للوصول إلى الملفات والمحادثات.':
        'Use your account to access files and conversations.',
    'اسم المستخدم': 'Username',
    'اسم المستخدم مطلوب': 'Username is required',
    'كلمة المرور': 'Password',
    'كلمة المرور مطلوبة': 'Password is required',
    'تذكر اسم المستخدم': 'Remember username',
    'سنملأه تلقائيًا عند فتح التطبيق مرة أخرى.':
        'We will fill it in automatically the next time you open the app.',
    'الخادم يواجه مشكلة مؤقتة. حاول مرة أخرى بعد قليل.':
        'The server is temporarily unavailable. Try again shortly.',
    'جارٍ فحص الاتصال بالخادم...': 'Checking server connection...',
    'الحساب معطل من الإدارة. تواصل مع المسؤول.':
        'This account was disabled by an administrator. Contact your administrator.',
    'كلمة المرور غير صحيحة.': 'Incorrect password.',
    'اسم المستخدم غير مسجل.': 'Username not found.',
    'فشل تسجيل الدخول. تأكد من بيانات الحساب.':
        'Sign-in failed. Check your account details.',
    'تم تجاوز عدد محاولات تسجيل الدخول. حاول مرة أخرى بعد قليل.':
        'Too many sign-in attempts. Try again shortly.',
    'تعذر الاتصال بالخادم. تحقق من الشبكة وحاول مرة أخرى.':
        'Could not connect to the server. Check your network and try again.',
    'تعذر الاتصال بالخادم. تحقق من عنوان الخادم واتصال الشبكة ثم أعد المحاولة.':
        'Could not connect to the server. Check the server address and network, then try again.',
    'عنوان الخادم غير صحيح أو الخادم غير متاح حاليًا. عدّل الإعدادات ثم أعد المحاولة.':
        'The server address is invalid or unavailable. Update the settings and try again.',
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

