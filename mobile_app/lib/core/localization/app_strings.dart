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
    'الحالة الحالية': 'Current status',
    'حفظ الحالة': 'Save status',
    'جارٍ حفظ الحالة': 'Saving status',
    'تعذّر حفظ الحالة.': 'Could not save the status.',
    'تم حفظ الحالة.': 'Status saved.',
    'قيد المتابعة': 'Active',
    'لا توجد نتائج مطابقة': 'No matching results',
    'جرّب تعديل البحث أو اختيار حالة أخرى.': 'Try another search or choose a different status.',
    'ابحث في الإعدادات': 'Search settings',
    'الحساب': 'Account',
    'لا توجد إعدادات مطابقة للبحث.': 'No matching settings.',
    'تم إرسال الرد': 'Reply sent',
    'تعذّر إرسال الرد.': 'Could not send reply.',
    'وضع العرض': 'Display mode',
    'حسب إعداد الجهاز': 'System default',
    'فاتح': 'Light',
    'داكن': 'Dark',
    'السماح بحذف الحساب ذاتيًا على Android': 'Allow account self-deletion on Android',
    'عند الإيقاف، يطلب التطبيق من المستخدم التواصل مع مسؤول النظام.': 'When off, the app asks users to contact their administrator.',
    'حذف الحساب غير مفعّل. الرجاء التواصل مع مسؤول النظام.': 'Account deletion is disabled. Please contact your administrator.',
    'اكتب اسم المستخدم لتأكيد حذف الحساب.': 'Enter your username to confirm deletion.',
    'تعذّر التحقق من إمكانية حذف الحساب. حاول مرة أخرى.': 'Could not check whether account deletion is available. Try again.',
    'مظهر هذه المحادثة': 'Appearance for this chat',
    'التغييرات تخص هذه المحادثة على جهازك فقط.':
        'Changes apply to this chat on this device.',
    'هل تريد استخدام مظهر التطبيق الافتراضي لهذه المحادثة؟':
        'Use the app’s default appearance for this chat?',
    'تعذّر حفظ مظهر المحادثة. حاول مرة أخرى.':
        'Could not save the chat appearance. Try again.',
    '• أنت (منشئ القناة) فقط من يملك صلاحية إرسال الرسائل والنشر لجميع الأعضاء.\n'
    '• الزملاء المحددون في القائمة هم مستمعون ومستلمون فقط ولا يمكنهم إرسال أي رسائل داخل القناة.\n'
    '• إذا رغبت مستقبلاً بالسماح لأي زميل بالنشر معك، يمكنك ترقيته كمشرف من إعدادات القناة.':
        '• As the channel creator, you can post to all members.\n'
        '• Selected colleagues can receive posts.\n'
        '• To let a colleague post, make them an admin in channel settings.',
    'الوسائط': 'Media',
    'الروابط': 'Links',
    'إضافة +': 'Add +',
    "الأفراد": "People",
    "مباشر": "Direct",
    "غير موجود": "Unavailable",
    "يكتب الآن...": "Typing...",
    "جارٍ الاتصال...": "Connecting...",
    "في انتظار الشبكة...": "Waiting for a connection...",
    "لا يوجد أشخاص مطابقون لنتيجة البحث الحالية.": "No people match your search.",
    "أشخاص غير مرتبطين بفرع محدد": "People without an assigned branch",
    "ابدأ محادثة من زر الكتابة.": "Tap New chat to start a conversation.",
    "لا توجد محادثات تطابق البحث.": "No chats match your search.",
    "لا توجد محادثات مباشرة.": "No direct chats yet.",
    "لا توجد محادثات مفضلة.": "No favorite chats.",
    "لا توجد محادثات مؤرشفة.": "No archived chats.",
    "الملاحظات، الروابط، والمستندات المحفوظة": "Saved notes, links, and documents",
    "ابدأ المحادثة الآن": "Start a conversation",
    "رسالة النظام": "System message",
    "إعلان": "Announcement",
    "مجموعة": "Group",
    "متصل": "Online",
    "نتائج البحث": "Search results",
    "المتصلون الآن": "Online now",
    "بدون قسم": "No department",
    "اختر زميلاً أو أنشئ محادثة جماعية": "Choose a colleague or start a group chat",
    "اختر أعضاء المجموعة": "Choose group members",
    "بيانات المجموعة": "Group details",
    "أدخل اسم ووصف المجموعة": "Enter the group name and description",
    "غرفة قسم جديدة": "New department room",
    "محادثة تلقائية لجميع أفراد القسم": "A chat for everyone in the department",
    "اختر المستلمين (اختياري)": "Choose recipients (optional)",
    "بيانات قناة البث": "Broadcast channel details",
    "أدخل اسم ووصف القناة": "Enter the channel name and description",
    "تم إلغاء الرفع من قبل المستخدم.": "Upload canceled.",
    "تم إلغاء التنزيل من قبل المستخدم.": "Download canceled.",
    "اختر لقطة الشاشة": "Choose a screenshot",
    "ملف الملصق فارغ": "The sticker file is empty",
    "أمس": "Yesterday",
    "عضو": "Member",
    "الرسالة الأصلية": "Original message",
    "تم إرسال طلب التنبيه": "Nudge sent",
    "إعادة إرسال": "Send again",
    "الرد": "Reply",
    "حفظ كرد سريع (/)": "Save as a quick reply (/)",
    "تحويل إلى تذكرة دعم IT": "Convert to an IT support ticket",
    "التذكيرات": "Reminders",
    "إلغاء التمييز بنجمة": "Unstar",
    "تمييز بنجمة": "Star",
    "تحديد": "Select",
    "تنزيل نسخة من جديد": "Download a new copy",
    "حفظ في الجهاز": "Save to device",
    "تثبيت الرسالة": "Pin message",
    "سيتم مسح الرسائل عندك فقط مع بقاء المحادثة في القائمة.": "Your messages will be cleared from your view. The chat will stay in your list.",
    "هل تريد حذف هذه المحادثة ورسائلها من حسابك فقط؟": "Remove this chat and its messages from your account?",
    "هل تريد مغادرة هذه المجموعة الآن؟": "Leave this group?",
    "لم تُقرأ بعد": "Unread",
    "لم يشاهدها أحد بعد": "No one has seen it yet",
    "لم تُسلّم بعد": "Not yet delivered",
    "لم تُسلّم لأحد بعد": "Not yet delivered to anyone",
    "مساحتك السحابية الخاصة": "Your private cloud space",
    "محادثة داخلية": "Internal chat",
    "تم تقييدك: قراءة فقط": "Read-only access",
    "قناة بث: لا تملك صلاحية الإرسال": "You cannot post to this broadcast channel",
    "الغرفة معطلة بواسطة المشرف": "An admin disabled this room",
    "إرسال إلى كل الأقسام": "Send to all departments",
    "جارٍ تأكيد الحفظ": "Confirming save",
    "جارٍ الرفع": "Uploading",
    "إرسال الرسالة": "Send message",
    "🚫 تم حظرك من هذه المجموعة/القناة - لا يمكنك إرسال أو استلام رسائل.": "You are blocked from this group or channel and cannot send or receive messages.",
    "لم تعد عضواً في هذه المجموعة - يمكنك فقط استعراض الرسائل السابقة.": "You are no longer in this group and can only view earlier messages.",
    "لقد غادرت هذه المجموعة - يمكنك فقط استعراض الرسائل السابقة.": "You left this group and can only view earlier messages.",
    "لست عضواً في هذه المحادثة - يمكنك فقط استعراض الرسائل السابقة.": "You are not in this chat and can only view earlier messages.",
    "هذه قناة بث. فقط المشرفون والناشرون المصرح لهم يمكنهم الإرسال فيها.": "Only admins and authorized publishers can post to this broadcast channel.",
    "الغرفة معطلة بواسطة المشرف. المحادثة للقراءة فقط.": "An admin disabled this room. The chat is read-only.",
    'انتهت مهلة انتظار رد تسجيل الدخول. أعد المحاولة.':
        'Sign-in timed out while waiting for a response. Try again.',
    "محتوى محمي: غير مسموح بإعادة التوجيه": "Protected content: forwarding is disabled",
    "ابحث بالاسم أو اسم المستخدم...": "Search by name or username...",
    "الملف": "the file",
    "المرفق": "the attachment",
    "الصورة": "the image",
    "جهاز على الشبكة": "a device on the network",
    "مستخدم النظام": "iSmart user",
    "مهم: لو اخترت \"اختيار المكان\" فسيبدأ الاستلام أولًا، وبعد اكتمال التنزيل سيظهر لك حفظ النظام لاختيار المكان النهائي.": "If you choose “Choose location,” the file downloads first. Your device then asks where to save it.",
    "تم ضبط تذكير لهذه الرسالة": "Reminder set for this message",
    "اضغط مطوّلاً للتسجيل": "Hold to record",
    "يمكنك تمييز أي رسالة بالضغط المطوّل عليها واختيار \"إضافة إلى المفضلة\"": "Touch and hold a message, then choose “Add to favorites.”",
    "بحث في الأعضاء...": "Search members...",
    "بحث بالاسم أو اسم المستخدم...": "Search by name or username...",
    "إرسال فوري": "Send now",
    "اضغط مطوّلاً على أي رسالة داخل المحادثة واختر \"تذكير بهذه الرسالة\" ليصلك إشعار في الوقت المحدد.": "Touch and hold a message and choose “Remind me” to get a notification at the selected time.",
    'إعدادات الخادم': 'Server settings',
    'جارٍ تجهيز التطبيق...': 'Preparing the app...',
    'فشل تهيئة التطبيق.': 'The app could not start.',
    'جارٍ تجهيز تطبيق سطح المكتب...': 'Preparing the desktop app...',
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
    'الإعدادات': 'Settings',
    'الإشعارات والتنبيهات': 'Notifications',
    'إعدادات الإشعارات والتنبيهات': 'Notification settings',
    'نغمات الرسائل، الاهتزاز، وتجميع المحادثات كواتساب':
        'Message sounds, vibration, and WhatsApp-style chat grouping',
    'المظهر والعرض': 'Appearance',
    'الوضع الداكن': 'Dark mode',
    'الوضع الليلي مفعّل حالياً': 'Dark mode is currently on',
    'الوضع النهاري مفعّل حالياً': 'Light mode is currently on',
    'مظهر وألوان المحادثات': 'Chat appearance and colors',
    'تخصيص الألوان والخلفيات': 'Customize colors and backgrounds',
    'سمات سريعة': 'Quick themes',
    'المحادثات والتواصل': 'Chats and communication',
    'زر Enter يرسل الرسالة': 'Enter sends the message',
    'عند التعطيل، يفتح Enter سطراً جديداً والإرسال عبر زر السهم':
        'When off, Enter adds a new line; use the arrow button to send',
    'الرسائل المحفوظة (الملاحظات الذاتية)': 'Saved messages (personal notes)',
    'مساحتك السحابية لحفظ الملاحظات، الروابط، والمستندات':
        'Your cloud space for notes, links, and documents',
    'الرسائل المفضلة': 'Favorite messages',
    'الرسائل المحفوظة للرجوع السريع إليها':
        'Messages saved for quick access',
    'الردود السريعة والقوالب الجاهزة (/)': 'Quick replies and templates (/)',
    'إضافة وتخصيص ردودك الجاهزة التي تظهر عند كتابة / في الشات':
        'Create quick replies that appear when you type / in chat',
    'تذكيرات الرسائل': 'Message reminders',
    'استعراض وإدارة تذكيرات المهام والرسائل المجدولة للتنبيه':
        'View and manage scheduled message and task reminders',
    'مجلدات وتصنيفات الشات': 'Chat folders and categories',
    'إنشاء مجلدات مخصصة لفرز محادثاتك': 'Create folders to organize your chats',
    'التخزين والملفات والذاكرة': 'Storage, files, and memory',
    'إدارة مساحة التخزين والكاش': 'Storage and cache management',
    'تفريغ الذاكرة المؤقتة وتسريع الهاتف دون حذف المحادثات':
        'Clear cached data and speed up your phone without deleting chats',
    'حفظ تلقائي للمستندات بعد المسح': 'Save documents automatically after scanning',
    'تسمية وحفظ ملفات الـ PDF تلقائياً بعد المسح':
        'Name and save PDF files automatically after scanning',
    'مجلدات الحفظ والتخزين': 'Save and storage folders',
    'تخصيص مسار حفظ مستندات PDF والمرفقات':
        'Choose where PDFs and attachments are saved',
    'الملفات والإنتاجية': 'Files and productivity',
    'ملفاتي ومستنداتي السحابية': 'My cloud files and documents',
    'استعراض وإدارة كافة الملفات والمستندات المرفوعة':
        'Browse and manage all uploaded files and documents',
    'الحافظة المشتركة الفورية (Clipboard Sync)':
        'Instant shared clipboard (Clipboard Sync)',
    'نسخ النصوص والروابط والأكواد فوراً بين الموبايل والكمبيوتر':
        'Copy text, links, and code instantly between mobile and desktop',
    'إرسال ملف إلى الكمبيوتر': 'Send a file to desktop',
    'نقل سريع ومباشر للكمبيوتر عبر الشبكة':
        'Transfer files directly to desktop over the network',
    'تذاكر الدعم والشكاوى': 'Support tickets and feedback',
    'إرسال ومتابعة بلاغات IT والمقترحات': 'Submit and track IT issues and suggestions',
    'الأدوات الإدارية والشبكة': 'Administration and network',
    'لوحة إدارة الشات والمستخدمين': 'Chat and user administration',
    'إدارة المستخدمين والأقسام وسجلات النظام':
        'Manage users, departments, and system logs',
    'مراقبة أسطول الطابعات': 'Printer fleet monitoring',
    'فحص الطابعات والعدادات ومستويات الأحبار':
        'Check printers, counters, and toner levels',
    'ماسح أصول IT والمخزون': 'IT assets and inventory scanner',
    'جرد العتاد وقطع الغيار بالكاميرا والباركود':
        'Inventory equipment and spare parts with the camera and barcode',
    'عن المنظومة والأمان': 'About and security',
    'الأجهزة المتصلة والجلسات النشطة': 'Connected devices and active sessions',
    'عرض الأجهزة المسجل الدخول منها وإنهاء الجلسات الأخرى':
        'View signed-in devices and end other sessions',
    'إعدادات الاتصال بالخادم': 'Server connection settings',
    'تعديل عنوان ورابط API الرئيسي': 'Change the main API address',
    'إصدار التطبيق': 'App version',
    'تسجيل الخروج': 'Sign out',
    'إنهاء الجلسة والخروج من الحساب الحالي':
        'End this session and sign out of your account',
    'حذف الحساب نهائيًا': 'Delete account permanently',
    'مسح الحساب وجميع البيانات والمحادثات المرتبطة به':
        'Delete this account and its data and conversations',
    'الملف الشخصي والإعدادات': 'Profile and settings',
    'رجوع': 'Back',
    '— بدون قسم —': '— No department —',
    'تفريغ الكل (0)': 'Clear all (0)',
    '↓ أقل قيمة (أدنى)': '↓ Lowest value (minimum)',
    '∑ جمع إجمالي (مجموع)': '∑ Grand total',
    '+ استخدام': '+ Usage',
    'تطبيق القص': 'Apply crop',
    'تعذر فتح المتصفح أو الخادم غير متصل حالياً. يمكنك قراءة السياسة الكاملة هنا مباشرة.':
        'The browser could not be opened or the server is currently offline. You can read the full policy here.',
    'حفظ وتصدير PDF': 'Save and export PDF',
    'نلتزم بحماية سرية مراسلاتك ومستنداتك المؤسسية. التطبيق خالٍ تماماً من الإعلانات ومن أي تتبع تجاري أو مشاركة بيانات مع جهات تسويقية.':
        'We protect the privacy of your messages and business documents. The app has no ads, commercial tracking, or data sharing with marketing organizations.',
    'تم نسخ اسم المستخدم': 'Username copied',
    'تم تحديث الصورة الشخصية بنجاح': 'Profile photo updated successfully',
    'تغيير صورة الحساب': 'Change profile photo',
    'مسؤول نظام': 'System administrator',
    'نقل إلى قسم آخر': 'Move to another department',
    'حذف التذكرة': 'Delete ticket',
    'اختيار القسم الجديد': 'Choose the new department',
    'تعذر تحميل الأقسام، حاول مرة أخرى.': 'Could not load departments. Try again.',
    'تعذر نقل التذكرة، حاول مرة أخرى.': 'Could not move the ticket. Try again.',
    'تعذر حذف التذكرة، حاول مرة أخرى.': 'Could not delete the ticket. Try again.',
    'حساب موظف': 'Employee account',
    'متصل الآن': 'Online now',
    'غير متصل': 'Offline',
    'خامل': 'Idle',
    'في اجتماع': 'In a meeting',
    'استراحة': 'On a break',
    'تعديل البيانات': 'Edit details',
    'تعديل البيانات الشخصية': 'Edit personal details',
    'مثال: مهندس برمجيات، محاسب، مدير فرع...':
        'Example: software engineer, accountant, branch manager...',
    'تم حفظ البيانات بنجاح': 'Details saved successfully',
    'تغيير كلمة المرور': 'Change password',
    'أدخل كلمة مرور قوية جديدة لتأمين حسابك':
        'Enter a strong new password to secure your account',
    'تم تحديث كلمة المرور بنجاح': 'Password updated successfully',
    'تغيير رابط الخادم (API Base URL)': 'Change server URL (API base URL)',
    'عنوان الخادم': 'Server address',
    'الافتراضي': 'Default',
    'الاسم الكامل': 'Full name',
    'أدخل اسمك المعروض للزملاء': 'Enter the name shown to colleagues',
    'الاسم الكامل مطلوب': 'Full name is required',
    'المسمى الوظيفي': 'Job title',
    'حفظ التعديلات': 'Save changes',
    'كلمة المرور الجديدة': 'New password',
    'تأكيد كلمة المرور': 'Confirm password',
    'تأكيد وتغيير كلمة المرور': 'Confirm and change password',
    'يجب أن تكون كلمة المرور 6 أحرف على الأقل':
        'Password must be at least 6 characters',
    'كلمات المرور غير متطابقة': 'Passwords do not match',
    'افتراضي': 'Default',
    'حفظ': 'Save',
    'اختيار مجلد': 'Choose folder',
    'استعادة الافتراضي': 'Restore default',
    'لا توجد بيانات للمستخدم': 'No user data available',
    'المعلومات الأساسية والصلاحيات': 'Basic information and permissions',
    'المسمى الوظيفي والفرع': 'Job title and branch',
    'غير محدد (يمكنك إضافته بالأسفل)': 'Not set (you can add it below)',
    'الدور والنظام': 'Role and system',
    'اسم المستخدم': 'Username',
    'مستوى الصلاحيات': 'Permission level',
    'صلاحيات إدارية متقدمة': 'Advanced administrator permissions',
    'صلاحيات مستخدم قياسي': 'Standard user permissions',
    'تحديث البيانات الشخصية والفرع': 'Update personal details and branch',
    'المسمى الوظيفي + الفرع': 'Job title + branch',
    'اسم المستخدم (غير قابل للتعديل)': 'Username (cannot be changed)',
    'كلمة مرور جديدة': 'New password',
    'اتركها فارغة إذا كنت لا تريد تغييرها': 'Leave blank to keep your password',
    'جارٍ الحفظ...': 'Saving...',
    'حفظ التغييرات': 'Save changes',
    'الوضع النهاري': 'Light mode',
    'الوضع الليلي': 'Dark mode',
    'تلقائي النظام': 'Follow system',
    'رأس السنة والجليد ❄️': 'New Year snow ❄️',
    'ثلج على الحواف': 'Snow along the edges',
    'هالوين الاحتفالي 🎃': 'Halloween 🎃',
    'يقطين متوهج': 'Glowing pumpkin',
    'ليل تلجرام ✈️': 'Telegram night ✈️',
    'كحلي ليلي': 'Midnight navy',
    'واتساب الرسمي 💬': 'Classic WhatsApp 💬',
    'كلاسيكي': 'Classic',
    'راحة العين 👁️': 'Eye comfort 👁️',
    'المحادثات': 'Chats',
    'الدليل': 'Directory',
    'المستندات': 'Documents',
    'القائمة الرئيسية ومساحة العمل': 'Main menu and workspace',
    'إعادة المحاولة': 'Retry',
    'محادثة جديدة': 'New chat',
    'ترتيب المحادثات': 'Sort chats',
    'مسح البحث': 'Clear search',
    'الملفات': 'Files',
    'اسكان الملفات': 'Scan documents',
    'إرسال للكمبيوتر': 'Send to desktop',
    'ماسح أصول IT': 'IT asset scanner',
    'الرسائل المحفوظة': 'Saved messages',
    'الملف الشخصي': 'Profile',
    'مساحة العمل والملاحظات': 'Workspace and notes',
    'مجلدات المحادثات': 'Chat folders',
    'التذاكر': 'Tickets',
    'مظهر المحادثات': 'Chat appearance',
    'تبديل الثيم': 'Switch theme',
    'إدارة الشات': 'Chat administration',
    'بحث': 'Search',
    'إغلاق اللوحة': 'Close panel',
    'حذف المحادثة من قائمتي': 'Remove conversation from my list',
    'إزالة المحادثة ورسائلها من حسابك فقط':
        'Remove this conversation and its messages from your account only',
    'مسح الرسائل عندي فقط': 'Clear messages for me only',
    'تظل المحادثة في القائمة لكن بدون الرسائل القديمة':
        'Keep the conversation but clear its old messages',
    'مغادرة المجموعة': 'Leave group',
    'حذف نهائي للجميع': 'Delete permanently for everyone',
    'سيتم حذف كل الرسائل والمحادثة نهائيًا من كل الأطراف':
        'The conversation and all messages will be permanently deleted for everyone',
    'يحذف المحادثة بالكامل من كل الأطراف':
        'Delete the conversation for everyone',
    'حذف المحادثة': 'Delete conversation',
    'هل أنت متأكد من حذف هذه المحادثة من قائمتك؟':
        'Are you sure you want to remove this conversation from your list?',
    'حذف': 'Delete',
    'تم حذف المحادثة من قائمتك': 'Conversation removed from your list',
    'تم مسح الرسائل بنجاح': 'Messages cleared successfully',
    'تمت مغادرة المجموعة': 'You left the group',
    'تأكيد الحذف النهائي للطرفين': 'Confirm permanent deletion for both people',
    'تأكيد الحذف النهائي للجميع': 'Confirm permanent deletion for everyone',
    'سيتم حذف المحادثة ورسائلها نهائيًا عندك وعند الطرف الآخر.':
        'The conversation and its messages will be permanently deleted for you and the other person.',
    'سيتم حذف المحادثة ورسائلها نهائيًا للجميع.':
        'The conversation and its messages will be permanently deleted for everyone.',
    'حذف نهائي': 'Delete permanently',
    'تم الحذف النهائي بنجاح': 'Permanently deleted',
    'هل تريد تسجيل الخروج من التطبيق الآن؟': 'Do you want to sign out now?',
    'تم تنفيذ العملية بالفعل': 'This action has already been completed',
    'تم إلغاء كتم الإشعارات': 'Notifications unmuted',
    'تم كتم إشعارات المحادثة': 'Conversation notifications muted',
    'تعذّر فتح المحادثة من الإشعار': 'Could not open the conversation from the notification',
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

  static String english(String label) => _translated(label);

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
    if (arabic.startsWith('تعذر الحفظ: ')) {
      return 'Could not save: ${arabic.substring('تعذر الحفظ: '.length)}';
    }
    if (arabic.startsWith('تعذر التحديث: ')) {
      return 'Could not update: ${arabic.substring('تعذر التحديث: '.length)}';
    }
    if (arabic.startsWith('تعذر فتح الرسائل المحفوظة: ')) {
      return 'Could not open saved messages: ${arabic.substring('تعذر فتح الرسائل المحفوظة: '.length)}';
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
