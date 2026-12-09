# iSmart Server — دليل التثبيت

السيرفر بيتوزّع كملف واحد (exe على Windows / binary على Linux) من **GitHub Releases**.
أول ما تشغّله بيفتح **معالج تثبيت بواجهة ويب** بيعمل كل حاجة تلقائياً ويتحقق منها:

| الخطوة | اللي بيحصل |
|---|---|
| فحص النظام | صلاحيات المدير، البورت فاضي، المساحة، دعم المعالج لـ MongoDB (AVX) |
| نسخ الملفات | البرنامج + لوحة الإدارة إلى مجلد التثبيت |
| MongoDB | تنزيل وتثبيت وتشغيل كخدمة (أو الاتصال بسيرفر موجود) |
| Redis | اختياري |
| الإعدادات | ملف config مع JWT secret عشوائي، وإنشاء حساب الأدمن |
| الجدار الناري | فتح بورت الـ API |
| الخدمة | تسجيل الخدمة لتعمل تلقائياً مع تشغيل السيرفر وإعادة تشغيلها لو وقعت |
| التحقق | انتظار `/health` وتسجيل دخول الأدمن فعلياً |

التثبيت آمن للتكرار: إعادة تشغيله بتحافظ على البيانات وقاعدة البيانات و JWT secret (المستخدمين مش هيتعمل لهم logout).

---

## Windows (Server 2016+ / Windows 10+ — 64 bit)

1. نزّل `ismart-server-<version>-windows-x64.zip` من صفحة Releases وفكّه.
2. دبل كليك على `ismart-server.exe` ← وافق على طلب صلاحيات المدير.
3. المتصفح هيفتح على معالج التثبيت. املأ البيانات واضغط **ابدأ التثبيت**.

بعد التثبيت:

- **لوحة الإدارة:** `http://<server-ip>:<port>/admin/` (فيه اختصار على سطح المكتب)
- **إدارة السيرفر** (حالة الخدمة، إعادة تشغيل، السجل، تعديل الإعدادات، التحديث، إلغاء التثبيت):
  Start Menu ← iSmart Server ← **iSmart Server Console**
- الخدمة اسمها `iSmartBackend` (تظهر في `services.msc`) والسجل في `C:\ProgramData\iSmart\logs`.

> سيرفر بدون إنترنت: حط ملف MongoDB MSI (`mongodb-windows-x86_64-*.msi`) في فولدر اسمه `offline` جنب البرنامج.

## Linux (Ubuntu 20.04/22.04/24.04، Debian 12، RHEL/Rocky/Alma 8–9)

```bash
tar xzf ismart-server-<version>-linux-x64.tar.gz
cd ismart-server-<version>-linux-x64
sudo ./install.sh
```

الترمينال هيطبع رابط زي `http://10.0.0.5:8090/?token=...` — افتحه من أي جهاز على الشبكة
(زي Proxmox/ESXi) وكمّل التثبيت من المتصفح.

بعد التثبيت:

- **لوحة الإدارة:** `http://<server-ip>:<port>/admin/`
- **إدارة السيرفر:** `sudo /opt/ismart/ismart-server --setup`
- **السجل:** `journalctl -u ismart-backend -f`

> **Proxmox / ESXi:** MongoDB 5+ محتاج AVX. لو الـ VM نوع المعالج فيها `kvm64` غيّره لـ `host`،
> وإلا اختار "MongoDB موجود بالفعل" في المعالج.

## أوامر سطر الأوامر

| الأمر | الوظيفة |
|---|---|
| `ismart-server --setup` | معالج التثبيت / لوحة إدارة السيرفر |
| `ismart-server --setup --unattended --answers answers.json` | تثبيت بدون واجهة (سكربتات) |
| `ismart-server --doctor` | تقرير حالة (الخدمة، الـ API، قاعدة البيانات، Redis) |
| `ismart-server --backup` | نسخة احتياطية فورية |
| `ismart-server --uninstall [--remove-data]` | إزالة الخدمة (البيانات تفضل إلا لو طلبت حذفها) |

مثال `answers.json`:

```json
{
  "publicHost": "10.0.0.5",
  "port": 5000,
  "mongoMode": "local",
  "redis": true,
  "adminUsername": "admin",
  "adminPassword": "change-me-now",
  "adminFullName": "System Administrator"
}
```

## التحديث لإصدار جديد

نزّل الإصدار الجديد وشغّله ← **تعديل الإعدادات / تحديث البرنامج** ← تطبيق.
البرنامج بيوقف الخدمة، يستبدل الملفات، ويشغّلها تاني ويتأكد إنها شغالة.

## بناء الإصدار (للمطورين)

```bash
cd desktop_app
flutter build web --release --no-web-resources-cdn --no-tree-shake-icons \
  --dart-define=API_BASE_URL=same-origin --pwa-strategy=none
cd ../backend
npm ci
npm run package:release   # release/*.zip و release/*.tar.gz
```

أو ببساطة ارفع tag زي `server-v1.2.0` على GitHub وهيتبني وينزل في Releases تلقائياً
(`.github/workflows/server-release.yml`).
