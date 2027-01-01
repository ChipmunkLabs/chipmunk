# Chipmunk میں شراکت

<p align="center"><a href="README.md">README</a> · <a href="../../../CONTRIBUTING.md">English</a> · <a href="../../../CONTRIBUTING.ko.md">한국어</a> · <a href="../../../CONTRIBUTING.zh-CN.md">简体中文</a> · <a href="../zh-TW/CONTRIBUTING.md">繁體中文</a> · <a href="../es/CONTRIBUTING.md">Español</a> · <a href="../fr/CONTRIBUTING.md">Français</a> · <a href="../de/CONTRIBUTING.md">Deutsch</a> · <a href="../hi/CONTRIBUTING.md">हिन्दी</a> · <a href="../ar/CONTRIBUTING.md">العربية</a> · <a href="../bn/CONTRIBUTING.md">বাংলা</a> · <a href="../pt-BR/CONTRIBUTING.md">Português (Brasil)</a> · <a href="../id/CONTRIBUTING.md">Bahasa Indonesia</a> · <strong>اردو</strong> · <a href="../ru/CONTRIBUTING.md">Русский</a> · <a href="../ja/CONTRIBUTING.md">日本語</a> · <a href="../pcm/CONTRIBUTING.md">Nigerian Pidgin</a> · <a href="../ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="../README.md">تمام زبانیں</a></p>

Chipmunk میں دلچسپی کا شکریہ — macOS کے لیے ایک local-first AI ورک اسپیس،
جس کے ساتھ iPhone کی ساتھی ایپ ابھی زیرِ تیاری ہے۔ یہ گائیڈ بتاتی ہے کہ مقامی بلڈ کیسے
سیٹ کریں، پروجیکٹ کے checks کیسے چلائیں، اور کسی تبدیلی کو ابتدائی خیال سے ضم شدہ pull request
تک کیسے لے جائیں۔

Chipmunk آزاد طور پر تیار شدہ ہے اور اس کی macOS ایپ قابلِ اعتماد پروجیکٹس پر جانچ کے لیے پبلک پریویو کے طور پر دستیاب ہے، جانچ شدہ پروڈکشن ریلیز کے طور
پر نہیں۔ نئے شریک کار ایک مسلسل ترقی پذیر codebase کی توقع رکھیں، اور بڑی
دوبارہ لکھائی کے بجائے چھوٹی، اچھی تصدیق شدہ تبدیلیوں کو ترجیح دیں۔

## شراکت کے راستے

- **قابلِ اعادہ مسئلہ رپورٹ کریں**،
  [bug report ٹیمپلیٹ](../../../.github/ISSUE_TEMPLATE/bug_report.md) استعمال
  کرتے ہوئے۔
- **خصوصیت یا بہتری تجویز کریں**، ایسی issue میں جس میں محرک، متوقع رویہ اور
  تصدیق کا طریقہ بیان ہو۔
- **documentation بہتر کریں** — `docs/` میں، [صارف گائیڈ](../../../docs/User-guide.md)
  میں، یا [README](README.md) میں۔
- **کوڈ ٹھیک کریں یا لکھیں** — نیٹیو ایپ میں، مشترکہ کور میں، iPhone Companion
  میں، یا محفوظ اصل Node/web پروٹو ٹائپ میں۔

بڑا کام شروع کرنے سے پہلے موجودہ issues دیکھیں تاکہ وہی کام دوبارہ نہ ہو، اور
[موجودہ دائرہ اور باقی مطلوبہ جانچ و توثیق](../../../docs/Mac-roadmap-status.md) اور
[پیش رفت اور تصدیق کا ریکارڈ](../../../V1_PROGRESS.md) دیکھیں، تاکہ آپ کی تبدیلی
موجودہ roadmap کو نشانہ بنائے، کسی ایسے حصے پر نہیں جو پہلے ہی تبدیل ہو چکا ہے۔

## ابتدائی ضروریات

macOS ایپ کے لیے آزمایا گیا ڈیولپمنٹ سیٹ اپ یہ ہے:

- **Apple silicon والا Mac** جس میں **مکمل Xcode منتخب** ہو (Swift ٹول چین،
  سمولیٹر اور `xcodebuild` Xcode سے آتے ہیں، صرف Command Line Tools سے نہیں)۔
- **macOS 13.0** بطورِ کم از کم مطلوبہ deployment target۔ بعض خصوصیات کی OS،
  ہارڈویئر یا کنکشن کی ضرورتیں زیادہ ہوتی ہیں — مثلاً Apple Intelligence کے
  لیے macOS 26 یا اس سے نیا ورژن والا اہل Mac درکار ہوتا ہے۔
- **Node.js 20 یا اس سے نیا ورژن** تاکہ اصل Node/web پروٹو ٹائپ چلا یا ٹیسٹ کی جا
  سکے۔
- **Python 3** صرف اختیاری ٹولز کے لیے، مثلاً isolated-Python رن ٹائم کی
  fetch اور بلڈ input manifest scripts کے لیے۔

Windows اور Linux ایپ بلڈز موجودہ تصدیق شدہ سیٹ اپ کا حصہ نہیں۔ مشترکہ کور
([بنیادی ڈھانچے کا جائزہ](#بنیادی-ڈھانچے-کا-جائزہ) دیکھیں) ایسے منظم ہے کہ مستقبل میں
مشترکہ C++ یا Rust کور موجودہ Swift کور کے ساتھ موجود رہ سکے سکتی ہے یا اس کی جگہ
لے سکتی ہے، بغیر UI کو چھوئے۔

## مقامی سیٹ اپ

تنظیم کی repository clone کریں اور repository کے روٹ سے بلڈ کریں:

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

پھر ایپ چلائیں:

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

نیا، اہل پروفائل خودکار طور پر Apple کا مفت on-device ماڈل منتخب کرتا ہے جب وہ
دستیاب ہو — نہ سرور، نہ API key، نہ اکاؤنٹ، نہ کلاؤڈ پر خودکار منتقلی۔ اور اپنی اصل
لائبریری کی جگہ عارضی لائبریری سے شروع کرنے کے لیے (پہلے چل رہی کسی Chipmunk
پروسیس کو بند کریں):

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

Temporary mode ایپ کا ڈیٹا الگ کرتا ہے؛ یہ OS کا sandbox نہیں۔

## بلڈ، رن اور ٹیسٹ کمانڈز

درج ذیل تمام کمانڈز repository کے روٹ سے چلتی ہیں۔

### نیٹیو macOS ایپ

```bash
# Swift پکیج compile کریں اور unit ٹیسٹ چلائیں۔ design comparison
# فکسچرز کو skip کرنا صارف گائیڈ اور ریلیز گائیڈ کی دستاویز شدہ کمانڈز سے
# مطابقت رکھتا ہے۔
swift build
swift test --skip ZZDesignCompareTests

# ریلیز کے کام سے پہلے استعمال ہونے والا مقامی جانچ و توثیق کا مرحلہ۔
# اختیاری نیٹیو لے آؤٹ اور ٹول چین فکسچرز کے لیے ‎--help‎ شامل کریں۔
bash Tools/qualify-local.sh

# ad-hoc سائننگ کے ساتھ .app بنڈل بنائیں اور اسے کھولیں۔
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

`ChatViewModelOrchestrationTests` کے کچھ streaming کیسز timing-sensitive ہیں:
اس گائیڈ کی ایک تصدیقی run میں وہ default متوازی ٹیسٹ execution کے تحت "time
out waiting" ناکامیاں رپورٹ کیں، جبکہ اسی suite کے تمام 58 کیسز
`swift test --no-parallel --filter ChatViewModelOrchestrationTests` کے ساتھ
کامیابی سے پاس ہوئے۔ اگر اسی suite میں timeout ناکامیوں کا مجموعہ نظر آئے تو اُنہیں
regression ماننے سے پہلے ترتیب سے دوبارہ چلائیں۔

بہتر کیے گئے ریلیز کینڈیڈیٹ میں اضافی اختیاری مراحل شامل ہیں: pinned Python
رن ٹائم کی fetch (`python3 Tools/IsolatedRunner/prepare-runtime.py --fetch`)،
`make-app.sh release --candidate` سے بلڈ، اور `Tools/verify-candidate.sh`
چیکس۔ یہ پلیٹ فارم اور ٹول چین پر منحصر ہیں؛ [README فوری آغاز](README.md#فوری-آغاز)
اور [Mac ریلیز گائیڈ](../../../docs/Mac-release.md) پورا سلسلہ دستاویز کرتی
ہیں۔

### iPhone Companion (اختیاری)

Companion ایک الگ Xcode پروجیکٹ ہے۔ اسے بغیر سائن compile کریں اور اس کے
سمولیٹر ٹیسٹ چلائیں:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# ضرورت ہو تو انسٹال شدہ سمولیٹر کا ڈیوائس نام اور OS بدل دیں۔
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

تفصیلات کے لیے [Phone/README.md](../../../Phone/README.md) دیکھیں۔ اصل
انسٹال، سائننگ اور حقیقی ڈیوائس پیئرنگ الگ مالک کی منظور کردہ قدم ہیں۔

### Node/web پروٹو ٹائپ (اختیاری)

اصل پروٹو ٹائپ `Legacy/prototype/` میں محفوظ آرکائیو ہے اور اب بھی وہیں سے ٹیسٹ ہوتا ہے:

```bash
cd Legacy/prototype
npm start   # loopback host چلاتا ہے (node src/host.js)
npm test    # node --test tests/ چلاتا ہے
```

پروٹو ٹائپ کے ٹیسٹنگ نوٹس
[صارف گائیڈ](../../../docs/User-guide.md#original-nodeweb-prototype) میں ہیں۔

### مسلسل انٹیگریشن

اس repository میں ادا شدہ CI نہیں: تصدیق مقامی طور پر چلتی ہے، اور وہ workflows
جن سے ادا شدہ GitHub-hosted runner charges آئیں، ٹال دیے جاتے ہیں۔ متعلقہ چیکس
اپنی مشین پر چلائیں اور بتائیں کہ کون سے پاس ہوئے۔

## بنیادی ڈھانچے کا جائزہ

- **`Sources/ChipmunkCore/`** — پلیٹ فارم سے آزاد منطق: ماڈلز، مقامی ماڈل کیٹلاگ،
  session store، اور inference contracts۔ فی الحال یہ SwiftUI لائبریری target
  ہے؛ اس کا ڈیزائن ایسا ہے کہ مشترکہ کور (C++ یا Rust، جو ابھی کھلا فیصلہ ہے) اس کے
  ساتھ موجود رہ سکے یا اس کی جگہ لے، بغیر UI کو چھوئے۔
- **`Sources/ChipmunkApp/`** — صرف SwiftUI macOS انٹرفیس، اور ایپ کے resources۔
- **`tests/ChipmunkCoreTests/`** اور **`tests/ChipmunkAppTests/`** — بنیادی
  منطق اور view-model orchestration کے unit ٹیسٹس، اصل `ChatViewModel`،
  `SessionStoring` اور `OMLXClient` کے ذریعے۔
- **`Phone/`** — iPhone Companion کا Xcode پروجیکٹ، اپنے contract اور بصری
  fixture ٹیسٹس کے ساتھ `Phone/Tests/` کے تحت۔
- **`Legacy/prototype/`** (`src/`، `public/`، `tests/*.test.js`، `package.json`) —
  اصل Stage-0 Node/web پروٹو ٹائپ، جان بوجھ کر محفوظ آرکائیو ہے۔ اس کی فائلز
  اور رویہ migration کی رہنمائی کرتے ہیں؛ انہیں حذف یا بدلنے سے پہلے پلان پر
  بات کریں۔
- **`Tools/`** — بلڈ، سائننگ، مطلوبہ جانچ و توثیق اور تصدیقی scripts (shell اور Python)،
  جن میں `make-app.sh`، `qualify-local.sh` اور `verify-candidate.sh` شامل ہیں۔
- **`docs/`** — گائیڈز اور ریکارڈز: [صارف گائیڈ](../../../docs/User-guide.md)،
  [ریلیز اور رول بیک](../../../docs/Mac-release.md)،
  [roadmap کی حالت](../../../docs/Mac-roadmap-status.md)،
  [isolated Python](../../../docs/Isolated-Python.md)، اور مزید۔
- **`.github/ISSUE_TEMPLATE/`** — [bug report ٹیمپلیٹ](../../../.github/ISSUE_TEMPLATE/bug_report.md)۔

یہ پکیج Swift Package Manager سے بنتی ہے (ہاتھ سے بنی `.xcodeproj` نہیں)، تاکہ
ایپ headless طور پر `swift build` اور `swift test` سے بنے۔

## کوڈنگ کے اصول

- **چھوٹی، قابلِ ریویو تبدیلیاں۔** ہر pull request میں ایک بامقصد تبدیلی،
  واضح inputs اور acceptance criteria کے ساتھ۔ feature branch پر بار بار commit
  کریں، ایک بڑا commit نہ بنائیں۔
- **پلیٹ فارم UI کو مشترکہ منطق سے الگ رکھیں۔** نئی منطق جو SwiftUI پر
  منحصر نہیں، `ChipmunkCore` میں ہونی چاہیے؛ `ChipmunkApp` کو انٹرفیس پر مرکوز
  رکھیں۔
- **موجودہ کوڈ کے انداز سے مطابقت رکھیں۔** Swift فائلز اپنے علاقے کی موجودہ naming اور
  تنظیم استعمال کرتی ہیں؛ Node پروٹو ٹائپ اپنا سادہ ECMAScript module اسٹائل
  رکھتا ہے۔ commit messages مختصر، حکم کے انداز میں خلاصے ہوتے ہیں، مثلاً "Fix workspace
  navigation" یا "Add the Chip local chat prototype"۔
- **رویے کی تبدیلیوں کے ساتھ ٹیسٹس شامل کریں یا اپڈیٹ کریں۔** کور اور view-model
  ٹیسٹس `tests/` کے تحت ہیں؛ Companion کے اپنے ٹیسٹس `Phone/Tests/` میں ہیں۔
  ممکن ہو تو عام صارف ورک فلو کے ذریعے ٹیسٹ کریں۔
- **ڈیٹا کو repository سے باہر رکھیں۔** session transcripts، نجی چیٹ ڈیٹا،
  secrets، ماڈل فائلز یا لائبریری backups کبھی commit نہ کریں۔ رن ٹائم کی
  `/data/` ڈائریکٹری، `.build/` اور `node_modules/` Git-ignored ہیں۔
- **ثبوت صاف کریں۔** issues اور تبصروں میں نام، paths، ای میل ایڈریسز، اکاؤنٹ
  معلومات، credentials، پیئرنگ کوڈز اور نجی repository تفصیلات نکال دیں۔ جہاں بھی ممکن ہو، مصنوعی متن اور وقتی پروجیکٹ استعمال کریں۔
- **ایمانداری سے رپورٹ کریں۔** ٹیسٹ، بلڈ یا تصدیق کے پاس ہونے کا دعویٰ تب ہی
  کریں جب وہ چلا اور پاس ہوا؛ وہ checks بتائیں جو واقعی چلائیں، اور وہ بھی جو
  غیر تصدیق شدہ رہیں۔

## برانچ اور pull request ورک فلو

ساری تبدیلیاں `main` تک pull requests سے پہنچتی ہیں: repository کی
**Protect Main** ruleset کے لیے ہر تبدیلی پر default branch کے لیے PR لازمی
ہے، اور وہاں branch deletion اور force pushes رکے ہوتے ہیں۔

1. **issue کھولیں یا ڈھونڈیں۔** bug reports
   [bug report ٹیمپلیٹ](../../../.github/ISSUE_TEMPLATE/bug_report.md) استعمال
   کرتی ہیں؛ feature proposals سادہ issues ہو سکتی ہیں جو محرک، متوقع رویہ اور
   تصدیق بیان کریں۔
2. **واضح نام والی branch بنائیں** `main` سے، مثلاً `local-chat`،
   `session-menu` یا `fix-streaming`۔ `main` پر براہِ راست کام کبھی نہ کریں۔
3. **چھوٹی، بامقصد commits کریں**، ہر staged diff دیکھیں اور متعلقہ
   checks مقامی طور پر چلائیں (`swift test`، `npm test`، یا وہ tool scripts جنہیں
   آپ نے بدلی ہوں)۔
4. **pull request کھولیں** `main` کے لیے، جس میں تبدیلی، آپ کی چلائی تصدیق اور
   باقی حدود بیان ہوں۔ issue کو closing keyword مثلاً `Fixes #123` سے
   reference کریں جب PR اُسے پورا حل کرے؛ issue صرف اُس وقت بند ہوتا ہے جب یہ
   reference default branch پر پہنچے۔
5. **ریویو۔** مالک خود PRs ریویو کر کے `main` میں merge کرتا ہے۔ منظور شدہ
   branch پر پہلی push کے بعد مزید pushes معمول ہیں؛ force pushes کے لیے واضح منظوری
   درکار ہے۔ متعلقہ threads میں ریویو فیڈ بیک کے جواب دیتے رہیں۔

## سیکیورٹی اور پرائیویسی رپورٹنگ

Chipmunk نجی ڈیٹا مقامی رکھتا ہے: credentials، transcripts یا پیئرنگ کوڈز کا
مقام پبلک issues، commits یا ٹیسٹ فکسچرز میں نہیں۔ ممکنہ سیکیورٹی یا پرائیویسی
مسائل کے لیے مالک سے نجی طور پر رابطہ کریں (جیسا
[bug report ٹیمپلیٹ](../../../.github/ISSUE_TEMPLATE/bug_report.md) مشورہ دیتا
ہے)، تفصیلات والے مکمل پبلک issue کھولنے کے بجائے۔

## AI شراکتیں

AI ٹولز ڈیولپمنٹ میں معاون ثابت ہو سکتے ہیں۔ جب آپ AI اسسٹنٹ کے ساتھ شراکت کریں:

- **ہر وہ دعویٰ جسے اسسٹنٹ کرے، تصدیق کریں۔** بلڈ، ٹیسٹس اور صارف ورک فلو
  چلائیں، اور PR کی وضاحت میں اصل نتائج رپورٹ کریں۔
- **تبدیلیوں کو قابلِ ریویو رکھیں۔** ایک بڑی generation کی جگہ واضح inputs اور
  acceptance criteria والے چھوٹے ٹکڑے مانگیں۔
- **نسبت۔** AI شراکتوں کے لیے co-author credit صرف اُس وقت دیا جاتا ہے
  جب مینٹینر واضح طور پر مانگے؛ شریک کاروں کو پہلے سے مقررہ طرزِ عمل کے تحت co-author credit
  شامل نہیں کرنا چاہیے۔ پورے بیان کے لیے README کے
  [ترقی کا کریڈٹ](README.md#ترقی-کا-کریڈٹ) سیکشن دیکھیں۔

## لائسنس

شراکت سے آپ متفق ہوتے ہیں کہ آپ کی شراکتیں
[MIT لائسنس](../../../LICENSE) کے تحت لائسنس یافتہ ہوں گی، یعنی وہی لائسنس جو
پروجیکٹ کا ہے۔

## آگے کہاں جائیں

- [README](README.md) — خصوصیات، فوری آغاز، ماڈل کے انتخاب اور
  پرائیویسی۔
- [صارف گائیڈ](../../../docs/User-guide.md) — روزمرہ استعمال، بشمول اصل
  پروٹو ٹائپ۔
- [Mac roadmap کی حالت](../../../docs/Mac-roadmap-status.md) — موجودہ دائرہ اور
  باقی مطلوبہ جانچ و توثیق۔
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — ترقی اور تصدیقی لاگ۔
- [ریلیز نوٹس](../../../docs/Release-notes-1.0.0.md) — 1.0.0 پریویو کا دائرہ۔

<sub>یہ ترجمہ انگریزی ماخذ commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> سے لیا گیا ہے؛ انگریزی دستاویزات بنیادی حوالہ (canonical) ہیں۔ براہِ کرم کسی اردو مادری زبان رکھنے والے فرد سے بھی اس ترجمے کا جائزہ لیں۔</sub>
