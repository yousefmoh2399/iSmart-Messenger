# بناء سيرفر iSmart وتجربته ورفعه على GitHub

الدليل ده بيشرح من الأول للآخر:

1. تجهّز جهازك للبناء.
2. تبني نسخة Windows ونسخة Linux.
3. تجرّب كل نسخة قبل ما توزّعها.
4. ترفع الكود والنسخ على GitHub، سواء يدوي أو أوتوماتيك.

> دليل التثبيت عند العميل موجود في [`backend/INSTALLATION_GUIDE.md`](../backend/INSTALLATION_GUIDE.md).
> الدليل ده للمطوّر اللي بيطلّع الإصدار.

---

## 1. اللي محتاجه على جهازك

| الأداة | الإصدار | ليه |
|---|---|---|
| Node.js | 22 أو أحدث | تشغيل الباك إند وأداة pkg اللي بتعمل الـ exe |
| Flutter | stable | بناء لوحة التحكم (`desktop_app`) كـ web |
| Git | أي إصدار | الكود و GitHub |
| GitHub CLI (`gh`) | اختياري | رفع الإصدارات من الترمينال |
| Docker Desktop | اختياري | تجربة نسخة Linux على Mac أو Windows |

تقدر تبني **النسختين (Windows و Linux) من أي جهاز**: Mac أو Windows أو Linux.
أداة pkg بتنزّل نسخة Node الخاصة بكل نظام لوحدها.

```bash
node -v
flutter --version
```

---

## 2. البناء

### 2.1 لوحة التحكم (لازم الأول)

السيرفر بيقدّم لوحة التحكم على `/admin/`، فلازم تبنيها **قبل** ما تعمل الباكدج.
لو نسيتها، سكربت الباكدج هيوقف ويقولك.

```bash
cd desktop_app
flutter pub get
flutter build web --release --no-web-resources-cdn --no-tree-shake-icons \
  --dart-define=API_BASE_URL=same-origin --pwa-strategy=none
cd ..
```

الناتج بيطلع في `desktop_app/build/web`.

- `API_BASE_URL=same-origin` معناها إن اللوحة بتكلّم السيرفر اللي فتحها، فتشتغل على أي IP أو بورت من غير ما تعيد البناء.
- `--no-web-resources-cdn` معناها إن كل ملفات Flutter بتكون جوه الباكدج، فاللوحة بتشتغل على شبكة من غير إنترنت.

### 2.2 الباك إند وعمل الباكدج

```bash
cd backend
npm ci
npm test
npm run package:release
```

الأمر الأخير بيعمل الآتي:

1. يبني `dist/ismart-server.exe` لـ Windows و`dist/ismart-server` لـ Linux، وكل واحد فيهم ملف واحد فيه Node نفسه.
2. ينزّل WinSW، وده اللي بيخلي البرنامج خدمة على Windows.
3. يجمّع الباكدجات في `backend/release/`:

```
release/
├── ismart-server-1.0.0-windows-x64.zip
│     ismart-server.exe, winsw.exe, admin-web/, README.txt
└── ismart-server-1.0.0-linux-x64.tar.gz
      ismart-server, install.sh, admin-web/, README.txt
```

رقم الإصدار بيتاخد من `backend/package.json`. عشان تغيّره:

```bash
npm version 1.0.1 --no-git-tag-version
```

خيارات السكربت:

| الخيار | المعنى |
|---|---|
| `--skip-build` | استخدم الـ exe اللي في `dist/` من غير ما تبنيه تاني. أسرع لو غيّرت الـ README أو لوحة التحكم بس |
| `--admin-web <dir>` | مكان بناء لوحة التحكم لو مش في المكان الافتراضي |
| `--allow-missing-admin` | اعمل الباكدج من غير لوحة تحكم. للتجربة بس |

> ⚠️ **حماية مفتاح Firebase:** لو فيه ملف `*firebase-adminsdk*.json` جوه `backend/`، السكربت هيرفض يعمل الباكدج.
> السبب إن pkg كان هيحطّه جوه الـ exe، والـ exe بيتنشر للعامة.
> حط المفتاح على السيرفر نفسه، وخلّي `FIREBASE_SERVICE_ACCOUNT_PATH` يشاور عليه.

> رسايل `Warning Cannot stat ... assets/fonts` و`Failed to generate V8 bytecode ... brotli` اللي بتظهر أثناء البناء عادية:
> - الخطوط موجودة في `src/assets`، والكود بيجرّب أكتر من مسار.
> - ملف brotli بيتضاف كـ source.

---

## 3. التجربة قبل التوزيع

### 3.1 تجربة سريعة على جهازك (من غير تثبيت)

```bash
cd backend
cp .env.example .env
npm run dev
```

قبل `npm run dev`، عدّل `.env`: حط `MONGO_URI` لقاعدة بيانات تجريبية، و`JWT_SECRET` عشوائي.

افتح `http://localhost:<PORT>/health` ولازم يرجع `ok`.

### 3.2 تجربة نسخة Linux (Docker، من Mac أو Windows أو Linux)

الـ container ده فيه systemd، فبيجرّب الخدمة الحقيقية زي سيرفر بالظبط:

```bash
cd backend
docker build -t ismart-linux-test scripts/linux-test
docker run -d --name ismart-lt --privileged --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  -p 8090:8090 -p 5000:5000 ismart-linux-test
docker cp release/ismart-server-1.0.0-linux-x64.tar.gz ismart-lt:/root/
docker exec -it ismart-lt sh -c \
  "cd /root && tar xzf ismart-server-*-linux-x64.tar.gz && cd ismart-server-*-linux-x64 && ./install.sh"
```

1. الترمينال هيطبع رابط فيه `?token=...`. افتحه في المتصفح بس بدّل الـ IP بـ `localhost`.
2. في المعالج، اختار البورت **5000** (عشان يطابق الـ `-p` اللي فوق)، وكمّل التثبيت.
3. بعد ما يخلص، اعمل الاختبارات دي:

| الاختبار | المفروض |
|---|---|
| `http://localhost:5000/health` | يرجع `"status":"ok"` و `"loginReady":true` |
| `http://localhost:5000/admin/` | لوحة التحكم تفتح، وتسجّل دخول بالأدمن اللي عملته، وكل أقسام القايمة تفتح من غير أخطاء |
| `docker exec ismart-lt systemctl status ismart-backend` | `active (running)` |
| `docker exec ismart-lt /opt/ismart/ismart-server --doctor` | كل البنود ✓ |
| زرار "نسخة احتياطية الآن" في كونسول الإدارة | يطلع ملف في فولدر backups |
| `docker restart ismart-lt` وبعدين `/health` | السيرفر يقوم لوحده بعد إعادة التشغيل |

التنضيف بعد ما تخلص:

```bash
docker rm -f ismart-lt
```

> لو Docker علّق بـ `500 Internal Server Error`، اقفل Docker Desktop خالص وافتحه تاني.

### 3.3 تجربة نسخة Windows

محتاج **جهاز Windows حقيقي أو VM**: Windows Server 2016 أو أحدث، أو Windows 10/11، 64 bit.
أسهل طريقة:

- **Hyper-V أو VirtualBox أو VMware**: نزّل نسخة تجريبية مجانية من Windows Server 2022 Evaluation من موقع Microsoft.
- أو أي جهاز Windows فاضي عندك في الشغل.

الخطوات:

1. انقل `ismart-server-<version>-windows-x64.zip` للجهاز وفكّه.
2. دبل كليك على `ismart-server.exe` ← وافق على طلب الأدمن ← هيفتح المعالج في المتصفح.
3. كمّل التثبيت، وبعدين اعمل الاختبارات دي:

| الاختبار | المفروض |
|---|---|
| `services.msc` | خدمة `iSmartBackend` شغالة و Automatic |
| `http://localhost:<port>/admin/` | لوحة التحكم تفتح، وتسجّل دخول، وكل الأقسام تفتح |
| Start Menu ← iSmart Server ← **iSmart Server Console** | الكونسول يفتح، وإيقاف وتشغيل وإعادة تشغيل الخدمة شغالين |
| "نسخة احتياطية الآن" | يطلع ملف في `C:\ProgramData\iSmart\backups` |
| من جهاز تاني على الشبكة: `http://<server-ip>:<port>/health` | `ok`، وده معناه إن الجدار الناري اتفتح |
| `ismart-server.exe --doctor` من cmd as Administrator | كل البنود ✓ |
| Restart للجهاز | الخدمة تقوم لوحدها |
| صلاحيات `C:\ProgramData\iSmart\config` | SYSTEM و Administrators بس |

> على Server 2016، المثبّت بيختار MongoDB 6.0 لوحده. على Server 2019 أو أحدث بيختار 7.0.
> لو الويندوز أقدم من 2016، هيطلع رسالة واضحة إنه مش مدعوم.

---

## 4. الرفع على GitHub

### 4.1 قبل أي رفع: الأسرار

- ملف `backend/.env` موجود في `.gitignore`، **ومينفعش يترفع أبداً**.
- لو كان اترفع قبل كده (وده حصل في الـ history بتاع المشروع)، **غيّر كل الأسرار اللي كانت فيه**: `JWT_SECRET`، وباسوردات الأدمن، و`RESTORE_EMERGENCY_TOKEN`.
  مسحه من الـ history مش كفاية، لأن أي حد عمل clone قبل كده عنده نسخة.
- اتأكد إن مفيش أسرار هترفع:

```bash
git status
git diff --cached --name-only | grep -Ei '\.env$|adminsdk|\.pem$|\.key$'
```

  الأمر التاني المفروض ميطبعش حاجة.

### 4.2 رفع الكود

```bash
git push -u origin release/clean-installer-v1
gh pr create --base main --title "Server installer and release packages"
```

بعد المراجعة اعمل Merge للـ PR من صفحة GitHub.

### 4.3 الطريقة الأوتوماتيك لنشر الإصدار (المفضّلة)

المشروع فيه workflow جاهز: `.github/workflows/server-release.yml`.
أول ما ترفع **tag** بيبدأ بـ `server-v`، GitHub بيعمل الآتي لوحده:

1. يبني لوحة التحكم.
2. يشغّل اختبارات الباك إند.
3. يحط رقم الإصدار من اسم الـ tag.
4. يعمل الباكدجين (Windows و Linux).
5. ينشر **GitHub Release** والملفات متعلّقة فيه.

```bash
git checkout main
git pull
git tag server-v1.0.1
git push origin server-v1.0.1
```

تابع البناء من تاب **Actions** في الريبو، أو من الترمينال:

```bash
gh run watch
```

لما يخلص هتلاقي الإصدار في **Releases**، وفيه الـ zip والـ tar.gz.

- لو عايز تجرّب الـ workflow من غير ما تنشر: Actions ← **Server release** ← **Run workflow**.
  هيبني الباكدجات وتنزّلها كـ artifact من غير Release.
- لو البناء فشل: افتح الـ run في Actions وشوف الخطوة الحمرا، صلّح، واعمل tag جديد (`server-v1.0.2`).
  متعيدش استخدام نفس الـ tag.

### 4.4 الطريقة اليدوية (لو عايز ترفع الملفات اللي بنيتها بنفسك)

```bash
cd backend
gh release create server-v1.0.1 \
  release/ismart-server-1.0.1-windows-x64.zip \
  release/ismart-server-1.0.1-linux-x64.tar.gz \
  --title "iSmart Server 1.0.1" \
  --notes "راجع backend/INSTALLATION_GUIDE.md للتثبيت"
```

أو من الموقع: **Releases ← Draft a new release** ← اختار أو اعمل الـ tag ← اسحب الملفين ← **Publish**.

> متحطّش الملفات دي جوه الريبو نفسه. فولدرات `backend/release/` و`backend/dist/` متجاهلة في git،
> والملفات أكبر من حد GitHub للملف الواحد (100MB). مكانها الطبيعي هو Releases.

### 4.5 الريبو private؟

لو الريبو private، العملاء مش هيقدروا ينزّلوا من Releases. عندك اختيارين:

- اعمل ريبو public تاني للإصدارات بس، وارفع عليه الملفات (4.4) باستخدام `--repo <owner>/<releases-repo>`.
- أو انقل الملفات بنفسك (فلاشة أو شبكة داخلية). الباكدج كامل ومبيحتاجش GitHub عشان يتثبّت.

---

## 5. Checklist سريعة لكل إصدار

- [ ] `npm test` في `backend` ناجح
- [ ] بناء لوحة التحكم (`flutter build web ...`)
- [ ] `npm run package:release` من غير أخطاء
- [ ] تجربة Linux في Docker (القسم 3.2): التثبيت، اللوحة، backup، restart
- [ ] تجربة Windows على VM (القسم 3.3)
- [ ] مفيش `.env` ولا مفاتيح في الـ commit
- [ ] Merge على `main` ← `git tag server-vX.Y.Z` ← `git push origin server-vX.Y.Z`
- [ ] الملفين ظاهرين في صفحة Release
