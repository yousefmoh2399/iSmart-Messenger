import 'package:flutter/widgets.dart';

import 'generated_english.dart';
import 'generated_english_templates.dart';

/// App-owned translations for strings that have been migrated from the UI.
/// Keep keys in Arabic so existing Arabic copy remains the source of truth.
class AppStrings {
  AppStrings._();

  static String currentLanguageCode = 'ar';
  static const _translationCacheLimit = 4096;
  static final _translationCache = <String, String>{};
  static final _arabicScript = RegExp(r'[\u0600-\u06FF]');

  static const _english = <String, String>{
    'حالة الاتصال غير متاحة': 'Availability unknown',
    'الحالة الحالية': 'Current status',
    'حفظ الحالة': 'Save status',
    'جارٍ حفظ الحالة': 'Saving status',
    'تعذّر حفظ الحالة.': 'Could not save the status.',
    'تم حفظ الحالة.': 'Status saved.',
    'إعادة الإسناد': 'Reassign',
    'رد عام': 'Public reply',
    'السماح بحذف الحساب ذاتيًا على Android': 'Allow account self-deletion on Android',
    'عند الإيقاف، يطلب التطبيق من المستخدم التواصل مع مسؤول النظام.': 'When off, the app asks users to contact their administrator.',
    'إضافة صورة': 'Add a photo',
    "محتوى محمي: غير مسموح بإعادة التوجيه": "Protected content: forwarding is disabled",
    "ابحث بالاسم أو اسم المستخدم...": "Search by name or username...",
    "الملف": "the file",
    "المرفق": "the attachment",
    "الصورة": "the image",
    "جهاز على الشبكة": "a device on the network",
    "مستخدم النظام": "iSmart user",
    "إغلاق الإشعار": "Dismiss notification",
    "إدراج عنصر بالأسفل (+)": "Insert a block below (+)",
    "اضغط لتغيير الأيقونة": "Click to change the icon",
    "تغيير لون الصندوق": "Change callout color",
    "العودة للوحة مراقبة الطابعات": "Back to printer monitoring",
    "فتح صفحة ويب الطابعة (Web UI) في المتصفح": "Open the printer web interface",
    "نسخ للقائمة": "Copy to clipboard",
    "رسالة مفضلة": "Favorite message",
    "خيارات الرسالة (إعادة المحاولة / حذف)": "Message options (retry or delete)",
    "إلغاء التحميل": "Cancel download",
    "اختيار لون مخصص (Hex)": "Choose a custom color (hex)",
    "الوضع الداكن": "Dark mode",
    "المزيد من الإيموجي": "More emoji",
    "ابحث في أعضاء المجموعة...": "Search group members...",
    "تعديل نطاق وتوزيع الفروع لهذا الإصدار": "Edit branch rollout for this release",
    "اضغط على \"إضافة سيرفر جديد\" لإضافة عنوان سيرفر وبورتات الخدمة الخاصة به.": "Click “Add server” to enter a server address and its service ports.",
    'إعدادات الخادم': 'Server settings',
    'جارٍ فحص الاتصال بالخادم…': 'Checking the server connection…',
    'جارٍ حفظ عنوان الخادم…': 'Saving the server address…',
    'تعذّر فحص الاتصال بالخادم.': 'Could not check the server connection.',
    'تعذّر إنهاء الجلسة الحالية لتغيير الخادم.':
        'Could not clear the current session to switch servers.',
    'تعذّر تخزين عنوان الخادم على هذا الجهاز.':
        'Could not store the server address on this device.',
    'تم حفظ عنوان الخادم.': 'Server address saved.',
    'تعذر حفظ عنوان الخادم. حاول مرة أخرى.':
        'Could not save the server address. Try again.',
    'الخادم أعاد خطأ في تسجيل الدخول. حاول مرة أخرى بعد قليل.':
        'The server returned a sign-in error. Try again shortly.',
    'انتهت مهلة انتظار رد تسجيل الدخول. أعد المحاولة.':
        'Sign-in timed out while waiting for a response. Try again.',
    'انقطع الاتصال أثناء محاولة تسجيل الدخول. افحص الاتصال وأعد المحاولة.':
        'The connection dropped during sign-in. Check the connection and try again.',
    'تعذّر التحقق من شهادة الخادم أثناء تسجيل الدخول.':
        'The server certificate could not be verified during sign-in.',
    'الخادم بيرد، لكن تسجيل الدخول غير متاح حاليًا.':
        'The server responded, but sign-in is currently unavailable.',
    'تم الوصول إلى الخادم.': 'Server reachable.',
    'إعادة فحص الاتصال': 'Check connection again',
    'الخادم متصل': 'Server connected',
    'جارٍ تجهيز تطبيق سطح المكتب...': 'Preparing the desktop app...',
    'فشل تهيئة التطبيق. افتح إعدادات الخادم ثم حاول مرة أخرى.':
        'The app could not start. Open server settings and try again.',
    'فشل تهيئة التطبيق.': 'The app could not start.',
    'عنوان API': 'API address',
    'سيتم فحص الاتصال بالخادم قبل حفظ العنوان.':
        'The server connection will be checked before saving the address.',
    'إعادة الافتراضي': 'Reset to default',
    'إلغاء': 'Cancel',
    'إظهار قائمة المحادثات': 'Show conversation list',
    'إخفاء قائمة المحادثات': 'Hide conversation list',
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
    'الملف الشخصي والحساب': 'Profile and account',
    'بياناتك الشخصية، المسمى والفرع، وتغيير كلمة المرور':
        'Personal details, job title and branch, and password changes',
    'المظهر واستوديو الشات': 'Appearance and chat studio',
    'الوضع الليلي، ثيمات تلجرام، رأس السنة والجليد ❄️، وحماية العين':
        'Dark mode, Telegram themes, New Year snow ❄️, and eye comfort',
    'الإشعارات والأصوات': 'Notifications and sounds',
    'نغمات التنبيه المخصصة وأسلوب الظهور على الشاشة':
        'Custom alert sounds and on-screen notification style',
    'التخزين والملفات والذاكرة': 'Storage, files, and memory',
    'مسارات الحفظ وتفريغ الكاش والملفات المؤقتة لتسريع التطبيق':
        'Save locations and cache cleanup to speed up the app',
    'الأدوات الذكية للشات': 'Smart chat tools',
    'الحافظة الفورية بين الأجهزة، الردود السريعة (/)، والتذكيرات المجدولة':
        'Instant device clipboard, quick replies (/), and scheduled reminders',
    'الأجهزة والأمان': 'Devices and security',
    'الأجهزة المسجل الدخول منها، مستوى الصلاحيات، وتسجيل الخروج':
        'Signed-in devices, permission level, and sign-out',
    'المعلومات الأساسية والصلاحيات': 'Basic information and permissions',
    'المسمى الوظيفي والفرع': 'Job title and branch',
    'غير محدد (يمكنك إضافته بالأسفل)': 'Not set (you can add it below)',
    'الدور والنظام': 'Role and system',
    'مستوى الصلاحيات': 'Permission level',
    'صلاحيات إدارية متقدمة': 'Advanced administrator permissions',
    'صلاحيات مستخدم قياسي': 'Standard user permissions',
    'تحديث البيانات الشخصية والفرع': 'Update personal details and branch',
    'الاسم الكامل': 'Full name',
    'الاسم الكامل مطلوب': 'Full name is required',
    'المسمى الوظيفي + الفرع': 'Job title + branch',
    'اسم المستخدم (غير قابل للتعديل)': 'Username (cannot be changed)',
    'كلمة مرور جديدة': 'New password',
    'اتركها فارغة إذا كنت لا تريد تغييرها': 'Leave blank to keep your password',
    'مثال: محاسب - فرع شبرا أو مسؤول مبيعات - فرع الدقي':
        'Example: accountant - Shubra branch or sales representative - Dokki branch',
    'كلمة المرور يجب ألا تقل عن 6 أحرف':
        'Password must be at least 6 characters',
    'جارٍ الحفظ...': 'Saving...',
    'حفظ التغييرات': 'Save changes',
    'الوضع النهاري': 'Light mode',
    'الوضع الليلي': 'Dark mode',
    'تلقائي النظام': 'Follow system',
    'رأس السنة والجليد ❄️': 'New Year snow ❄️',
    'تأثير الثلج على الحواف': 'Snow along the edges',
    'احتفالي ❄️': 'Festive ❄️',
    'هالوين الاحتفالي 🎃': 'Halloween 🎃',
    'أجواء اليقطين والظلال': 'Pumpkin and shadow ambience',
    'احتفالي 🎃': 'Festive 🎃',
    'ليل تلجرام ✈️': 'Telegram night ✈️',
    'كحلي ليلي راقي': 'Elegant midnight navy',
    'الأكثر شعبية': 'Most popular',
    'واتساب الرسمي 💬': 'Classic WhatsApp 💬',
    'النمط الكلاسيكي الأصلي': 'The original classic style',
    'كلاسيكي': 'Classic',
    'راحة وحماية العين 👁️': 'Eye comfort 👁️',
    'Zero Blue دافئ ومريح': 'Warm and comfortable Zero Blue',
    'صحي للعين': 'Eye friendly',
    'سلوك صندوق المحادثة والإرسال': 'Chat input and sending behavior',
    'زر Enter يرسل الرسالة فوراً': 'Enter sends the message',
    'إذا تم التعطيل، زر Enter سينشئ سطرًا جديدًا والإرسال عبر زر السهم أو Ctrl+Enter.':
        'When off, Enter adds a new line. Use the arrow button or Ctrl+Enter to send.',
    'حفظ تلقائي باسم افتراضي بعد المسح الضوئي': 'Auto-save scans with a default name',
    'إذا تم التعطيل، سيُطلب اسم الملف يدويًا قبل حفظ مستند الـ PDF.':
        'When off, you will be asked for a file name before saving a PDF.',
    'نغمة الإشعارات والتنبيه الصوتي': 'Notification and alert sounds',
    'مستوى صوت التنبيه داخل التطبيق': 'In-app alert volume',
    'نغمة الجروبات والقنوات': 'Group and channel tone',
    'نغمة المحادثات الخاصة': 'Direct message tone',
    'طريقة عرض الإشعار': 'Notification display style',
    'إدارة مساحة التخزين والذاكرة المؤقتة (Cache Cleaner)':
        'Storage and cache management',
    'تفريغ كاش التطبيق، ومصغرات الصور، والملفات المؤقتة لتسريع الأداء وتوفير المساحة.':
        'Clear app cache, image thumbnails, and temporary files to improve performance and free space.',
    'إدارة الكاش والذاكرة': 'Manage cache and storage',
    'مسارات الحفظ والتخزين على القرص الصلب': 'Save locations on disk',
    'مجلد ملفات المسح الضوئي (PDF)': 'Scan files folder (PDF)',
    'المسار الافتراضي للمنظومة': 'Default app location',
    'تغيير المجلد': 'Change folder',
    'مجلد تخزين الصور ومرفقات الشات': 'Images and chat attachments folder',
    'أدوات الإنتاجية والشات المتقدمة': 'Productivity and advanced chat tools',
    'الحافظة المشتركة الفورية (الكمبيوتر ⇄ الموبايل)':
        'Instant shared clipboard (desktop ⇄ mobile)',
    'مزامنة النصوص والأكواد والروابط المنسوخة لحظياً بين جميع أجهزتك':
        'Sync copied text, code, and links across your devices',
    'فتح الحافظة': 'Open clipboard',
    'الردود السريعة والقوالب الجاهزة (/)': 'Quick replies and templates (/)',
    'قوالب رسائل جاهزة تظهر تلقائياً بمجرد كتابة / في صندوق الرسائل':
        'Ready-to-use message templates appear when you type / in the composer',
    'تخصيص الردود': 'Customize replies',
    'تذكيرات الرسائل المجدولة': 'Scheduled message reminders',
    'استعراض وإدارة التنبيهات المجدولة للرسائل والمهام الهامة':
        'View and manage scheduled reminders for important messages and tasks',
    'عرض التذكيرات': 'View reminders',
    'إدارة الجلسات والأجهزة النشطة': 'Manage active sessions and devices',
    'الأجهزة المتصلة والجلسات المفتوحة': 'Connected devices and open sessions',
    'عرض كافة الهواتف وأجهزة الكمبيوتر المسجلة حالياً وتسجيل الخروج منها عن بُعد':
        'View all signed-in phones and computers and sign them out remotely',
    'إدارة الأجهزة': 'Manage devices',
    'تسجيل الخروج من الحساب': 'Sign out of account',
    'سيتم إنهاء جلستك الحالية والعودة إلى شاشة تسجيل الدخول.':
        'Your current session will end and you will return to the sign-in screen.',
    'تسجيل الخروج': 'Sign out',
    'متصل الآن': 'Online now',
    'غير متصل': 'Offline',
    'خامل': 'Idle',
    'في اجتماع': 'In a meeting',
    'استراحة': 'On a break',
    'مسؤول نظام': 'System administrator',
    'نقل إلى قسم آخر': 'Move to another department',
    'حذف التذكرة': 'Delete ticket',
    'اختيار القسم الجديد': 'Choose the new department',
    'تعذر تحميل الأقسام، حاول مرة أخرى.': 'Could not load departments. Try again.',
    'تعذر نقل التذكرة، حاول مرة أخرى.': 'Could not move the ticket. Try again.',
    'تعذر حذف التذكرة، حاول مرة أخرى.': 'Could not delete the ticket. Try again.',
    '— بدون قسم —': '— No department —',
    'تفريغ الكل (0)': 'Clear all (0)',
    '↓ أقل قيمة (أدنى)': '↓ Lowest value (minimum)',
    '∑ جمع إجمالي (مجموع)': '∑ Grand total',
    'تم تحديث الصورة الشخصية بنجاح': 'Profile photo updated successfully',
    '+ استخدام': '+ Usage',
    'تطبيق القص': 'Apply crop',
    'تعذر فتح المتصفح أو الخادم غير متصل حالياً. يمكنك قراءة السياسة الكاملة هنا مباشرة.':
        'The browser could not be opened or the server is currently offline. You can read the full policy here.',
    'حفظ وتصدير PDF': 'Save and export PDF',
    'سياسة الخصوصية وأمان البيانات': 'Privacy and data security',
    'نلتزم بحماية سرية مراسلاتك ومستنداتك المؤسسية. التطبيق خالٍ تماماً من الإعلانات ومن أي تتبع تجاري أو مشاركة بيانات مع جهات تسويقية.':
        'We protect the privacy of your messages and business documents. The app has no ads, commercial tracking, or data sharing with marketing organizations.',
    'حساب موظف': 'Employee account',
    'فرع': 'Branch',
    'المحادثات': 'Chats',
    'الملفات': 'Files',
    'مساحة العمل والملاحظات': 'Workspace and notes',
    'السيرفرات والخدمات': 'Servers and services',
    'تذاكر الدعم': 'Support tickets',
    'مراقبة النظام': 'System monitoring',
    'لوحة الإدارة': 'Admin panel',
    'إدارة الطابعات': 'Printer management',
    'التحديثات': 'Updates',
    'التبديل إلى الوضع الفاتح': 'Switch to light mode',
    'التبديل إلى الوضع الداكن': 'Switch to dark mode',
    'الملف الشخصي': 'Profile',
    'حذف المحادثة من قائمتي': 'Remove conversation from my list',
    'إزالة المحادثة ورسائلها من حسابك فقط':
        'Remove this conversation and its messages from your account only',
    'مسح الرسائل عندي فقط': 'Clear messages for me only',
    'تظل المحادثة في القائمة لكن بدون الرسائل القديمة':
        'Keep the conversation but clear its old messages',
    'مغادرة المجموعة': 'Leave group',
    'حذف نهائي للجميع': 'Delete permanently for everyone',
    'يحذف المحادثة بالكامل من كل الأطراف':
        'Delete the conversation for everyone',
    'حذف المحادثة': 'Delete conversation',
    'هل أنت متأكد من حذف هذه المحادثة من قائمتك؟':
        'Are you sure you want to remove this conversation from your list?',
    'حذف': 'Delete',
    'تم حذف المحادثة من قائمتك': 'Conversation removed from your list',
    'تم مسح الرسائل بنجاح': 'Messages cleared successfully',
    'تأكيد الحذف النهائي للطرفين': 'Confirm permanent deletion for both people',
    'تأكيد الحذف النهائي للجميع': 'Confirm permanent deletion for everyone',
    'سيتم حذف المحادثة ورسائلها نهائيًا عندك وعند الطرف الآخر.':
        'The conversation and its messages will be permanently deleted for you and the other person.',
    'سيتم حذف المحادثة ورسائلها نهائيًا للجميع.':
        'The conversation and its messages will be permanently deleted for everyone.',
    'حذف نهائي': 'Delete permanently',
    'تم الحذف النهائي بنجاح': 'Permanently deleted',
    'هل تريد تسجيل الخروج من التطبيق الآن؟': 'Do you want to sign out now?',
    'تغيير أيقونة الصفحة': 'Change page icon',
    'طباعة المرفق': 'Print attachment',
    'نسخ الرابط': 'Copy link',
  };

  static String text(BuildContext context, String arabic) {
    if (Localizations.localeOf(context).languageCode != 'en') return arabic;
    return _translated(arabic);
  }

  static String current(String arabic) {
    if (currentLanguageCode != 'en') return arabic;
    return _translated(arabic);
  }

  static String _translated(String arabic) {
    final exact = _english[arabic] ?? generatedEnglish[arabic];
    if (exact != null) return exact;
    if (!_arabicScript.hasMatch(arabic)) return arabic;

    final cached = _translationCache[arabic];
    if (cached != null) return cached;

    final translated = _translateUncached(arabic);
    if (_translationCache.length >= _translationCacheLimit) {
      _translationCache.remove(_translationCache.keys.first);
    }
    _translationCache[arabic] = translated;
    return translated;
  }

  static String _translateUncached(String arabic) {
    final serverPort = RegExp(r'^فتح باستخدام المنفذ (\d+)(?: \((\d+)ms\))?$')
        .firstMatch(arabic);
    if (serverPort != null) {
      final latency = serverPort.group(2);
      return 'Open on port ${serverPort.group(1)}${latency == null ? '' : ' (${latency}ms)'}';
    }
    final voteCount = RegExp(r'^(\d+) (صوت|أصوات)$').firstMatch(arabic);
    if (voteCount != null) {
      return '${voteCount.group(1)} ${voteCount.group(1) == '1' ? 'vote' : 'votes'}';
    }
    final sessionEnd = RegExp(
      r'^سيتم إنهاء جميع الجلسات النشطة الأخرى \((\d+) (جهاز|أجهزة)\) فوراً، وسيبقى حسابك مفتوحاً على هذا (الجهاز|الكمبيوتر) فقط\.$',
    ).firstMatch(arabic);
    if (sessionEnd != null) {
      final count = sessionEnd.group(1)!;
      final device = count == '1' ? 'device' : 'devices';
      final platform = sessionEnd.group(3) == 'الكمبيوتر' ? 'computer' : 'device';
      return 'All other active sessions ($count $device) will be terminated immediately. '
          'Your account will remain signed in on this $platform only.';
    }
    final departments = RegExp(r'^الأقسام \((?:(\d+)/)?(\d+)\)$').firstMatch(arabic);
    if (departments != null) {
      final selected = departments.group(1);
      return 'Departments (${selected == null ? '' : '$selected/'}${departments.group(2)})';
    }
    final colleagues = RegExp(
      r'^الموظفين والزملاء \((?:(\d+)/)?(\d+)\)$',
    ).firstMatch(arabic);
    if (colleagues != null) {
      final selected = colleagues.group(1);
      return 'Employees and colleagues (${selected == null ? '' : '$selected/'}${colleagues.group(2)})';
    }
    if (arabic.startsWith('آخر ظهور ')) {
      return 'Last seen ${arabic.substring('آخر ظهور '.length)}';
    }
    if (arabic.startsWith('فرع ')) {
      return 'Branch ${arabic.substring('فرع '.length)}';
    }
    return _translateGeneratedTemplate(arabic) ?? arabic;
  }
}

class _GeneratedTemplatePattern {
  const _GeneratedTemplatePattern({
    required this.sourceLength,
    required this.prefix,
    required this.pattern,
    required this.target,
  });

  final int sourceLength;
  final String prefix;
  final RegExp pattern;
  final String target;
}

final _generatedTemplatePatterns = generatedEnglishTemplates.map((entry) {
  final source = entry.$1;
  final placeholders = RegExp(r'\{\{(\d+)\}\}').allMatches(source).toList();
  final expression = StringBuffer('^');
  var offset = 0;
  for (final placeholder in placeholders) {
    expression.write(RegExp.escape(source.substring(offset, placeholder.start)));
    expression.write('(.*?)');
    offset = placeholder.end;
  }
  expression
    ..write(RegExp.escape(source.substring(offset)))
    ..write(r'$');
  final firstPlaceholder = placeholders.isEmpty ? -1 : placeholders.first.start;
  return _GeneratedTemplatePattern(
    sourceLength: source.length,
    prefix: firstPlaceholder <= 0 ? '' : source.substring(0, firstPlaceholder),
    pattern: RegExp(expression.toString(), dotAll: true),
    target: entry.$2,
  );
}).toList()
  ..sort((a, b) => b.sourceLength.compareTo(a.sourceLength));

final _templatesByInitial = <int, List<_GeneratedTemplatePattern>>{};

String? _translateGeneratedTemplate(String source) {
  final initial = source.codeUnitAt(0);
  if (_templatesByInitial.length >= 64 &&
      !_templatesByInitial.containsKey(initial)) {
    _templatesByInitial.remove(_templatesByInitial.keys.first);
  }
  final candidates = _templatesByInitial.putIfAbsent(initial, () {
    return _generatedTemplatePatterns.where((template) {
      return template.prefix.isEmpty || template.prefix.codeUnitAt(0) == initial;
    }).toList(growable: false);
  });
  for (final template in candidates) {
    if (template.prefix.isNotEmpty && !source.startsWith(template.prefix)) {
      continue;
    }
    final match = template.pattern.firstMatch(source);
    if (match == null) continue;
    return template.target.replaceAllMapped(
      RegExp(r'\{\{(\d+)\}\}'),
      (placeholder) =>
          match.group(int.parse(placeholder.group(1)!) + 1) ?? '',
    );
  }
  return null;
}

extension AppStringsContext on BuildContext {
  String tr(String arabic) => AppStrings.text(this, arabic);
}

