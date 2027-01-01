<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Chipmunk ایپ کا آئیکن" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>آپ کے ماڈل۔ آپ کا ورک اسپیس۔ آپ کے فیصلے۔</strong></p>

<p align="center">macOS کے لیے ایک local-first AI ورک اسپیس، جس کے ساتھ iPhone Companion تیاری میں ہے۔</p>

<p align="center">
  <a href="#فوری-آغاز">فوری آغاز</a> ·
  <a href="#ورک-اسپیس">خصوصیات</a> ·
  <a href="#ماڈل-کے-انتخاب">ماڈلز</a> ·
  <a href="../../../docs/User-guide.md">صارف گائیڈ</a> ·
  <a href="#پروجیکٹ-کی-حالت">پروجیکٹ کی حالت</a> ·
  <a href="CONTRIBUTING.md">شراکت</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <strong>اردو</strong> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">فہرست</a></p>

Chipmunk روزمرہ بات چیت، ذاتی اسسٹنٹس، دستاویزات اور منظوری پر مبنی کوڈنگ کو
ایک ہی نیٹیو ایپ میں لے آتا ہے۔ اپنے Mac پر ایک ماڈل استعمال کریں، اپنا کام
محفوظ مقام پر منظم رکھیں، اور جب میزبان دستیاب ہو تو جوڑے والے ڈیوائس سے جاری
رکھیں۔ فائلز، اکاؤنٹس اور آپریشنز جن تک اسسٹنٹ کی رسائی ہو، یہ انتخاب آپ کا
ہوتا ہے۔

> **تیاری کی حالت:** macOS 1.0.0 (100) GitHub پر New Year Preview کے طور پر
> دستیاب ہے، تاکہ قابلِ اعتماد پروجیکٹ میں مالک خود چلا کر جانچ کی جائے۔ یہ
> کسٹمر کی طرف سے مؤہل شدہ یا notarized پروڈکشن ریلیز نہیں۔ iPhone Companion
> کے لیے سمولیٹر اور بغیر سائن بنالڈ کی تصدیق ہے؛ انسٹال اور اصل ڈیوائس
> پیئرنگ کے لیے ابھی مؤہل کاری باقی ہے۔

## فوری آغاز

### macOS

پہلے سے بنایا ہوا Mac ایپ موجود ہے؟ اسے کھول لیں۔ ایک نیا اہل پروفائل خودکار
طور پر Apple کا مفت on-device ماڈل منتخب کرتا ہے جب وہ دستیاب ہو — نہ سرور،
نہ API key، نہ اکاؤنٹ، نہ کلاؤڈ fallback۔ اور جب دستیاب نہ ہو تو Chipmunk
وجہ بتاتا ہے اور صریح local-server سیٹ اپ پیش کرتا ہے؛ اور ماڈل کے بغیر بھی
چیٹس، Artifacts اور پروجیکٹ فائلز دیکھنا دستیاب رہتا ہے۔

سورس سے بلڈ کرنے کے لیے مکمل Xcode منتخب ہونا اور مقامی ٹیسٹ شدہ پکیج کے لیے
Apple silicon والا Mac درکار ہوتا ہے۔ ایپ کی کم از کم deployment target
macOS 13.0 ہے؛ اور بعض خصوصیات کی OS، ہارڈویئر یا کنکشن کی اپنی ضرورتیں
ہوتی ہیں۔

ریپوزیٹری کے روٹ سے:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

اور بہتر کیے گئے مقامی کینڈیڈیٹ کو بلڈ کرنے اور اس کی تصدیق کے لیے (اس میں
اختیاری الگ سے محدود Python ورکر بھی شامل ہے):

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

مقامی اسٹارٹ اپ ڈائگنوسٹک ایک وقتی پروفائل کھولتا ہے اور ایک مصنوعی loopback
اسٹریم کے خلاف چلتا ہے، جس میں محفوظ شدہ تاریخ اور رپورٹ شدہ tokens شامل ہیں۔
یہ کسی ماڈل یا اصل پرووائیڈر اکاؤنٹ سے نہیں پوچھتا۔ opt-in نیٹیو لے آؤٹ اور
مقامی ٹول چین فکسچرز کے لیے `bash Tools/qualify-local.sh --help` استعمال کریں۔

pinned Python رن ٹائم کو صریح بلڈ اسٹیپ لےاتا ہے، ایپ کے استعمال کے وقت نہیں۔
بائل شدہ کینڈیڈیٹ کے لیے isolated جانچ میں Python انسٹال کرنے کی ضرورت نہیں۔
عام ایپ بھی اسی اختیاری کیش کے بغیر بن سکتی ہے۔

ایک وقتی لائبریری سے شروع کریں (پہلے چل رہی کسی Chipmunk پروسیس کو بند کریں):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode ایپ کا ڈیٹا الگ کرتا ہے؛ یہ OS کا **sandbox** نہیں۔
اختیاری [isolated Python check](../../../docs/Isolated-Python.md) ایک الگ
App Sandbox کے تحت محدود ورکر ہے، جو صرف اسی بلڈ میں دستیاب ہوتا ہے جس میں
تصدیق شدہ رن ٹائم bundled ہو۔ یہ ایک وقتی کاپی میں صریح طور پر جائزہ लिया
گया ایک synchronous unittest چلاتا ہے۔ یہ اصل پروجیکٹ میں کبھی لکھتا نہیں اور
عام قابلِ اعتماد check پر واپس نہیں جاتا۔ باقی پروجیکٹ رنز کے لیے Mac کی عام
اجازتیں برقرار رہتی ہیں۔

انسٹال، رول بیک اور تعاون یافتہ سسٹمز کے لیے
[Mac ریلیز گائیڈ](../../../docs/Mac-release.md) پڑھیں۔ پبلک پریویو ZIP فائل
مطابقت رکھنے والے checksum کے ساتھ دیا جاتا ہے، notarized انسٹالر کے طور پر
نہیں۔

### GitHub ریلیز انسٹال کرنا

موجودہ پریویو کی ZIP اور اس سے مطابقت رکھنے والا SHA-256 checksum
[سرکاری GitHub Releases صفحے](https://github.com/ChipmunkLabs/chipmunk/releases)
سے ڈاؤن لوڈ کریں۔ ٹیسٹ شدہ Mac پکیج Apple silicon (arm64) کے لیے ہے، اور
macOS 13.0 اسی کی deployment target ہے — یہ ضمانت نہیں کہ ہر خصوصیت اسی OS
پر کام کرے گی۔ Apple Intelligence کے لیے macOS 26 یا اس سے نئی والا اہل Mac
درکار ہوتا ہے۔ اور **Developer ID سے سائن شدہ اور Apple سے notarized** ریلیز
بہتر ہے۔

Mac پر اسی ریلیز کے checksum سے آرکائیو کی تصدیق کریں (مثلاً Downloads میں
Terminal کھول کر `shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"` چلائیں، اور مثال
کی جگہ ڈاؤن لوڈ شدہ checksum فائل کا نام رکھ دیں)۔ اگر قدریں مختلف ہوں تو
انسٹال نہ کریں۔ تصدیق شدہ ZIP پر ڈبل کلک کر کے اسے کھولیں، پھر پورا
`Chipmunk.app` بائل Applications میں لے جائیں۔ اور اگر پرانا بلڈ بدل رہے ہیں تو
Chipmunk بند کریں، اپنی لائبریری کا backup لیں، اور نئی ایپ کھولنے سے پہلے
پہلے ایپ کی کاپی رکھ لیں۔

واضح طور پر لیبل شدہ مقامی یا کمیونٹی پریویو ad-hoc سائن ہو سکتی ہے، Apple
notarized کے بجائے۔ macOS اس وقت warn کر سکتا ہے کہ وہ ڈویلپر کی تصدیق نہیں
کر سکتا۔ مطابقت رکھنے والا checksum ڈاؤن لوڈ کو شائع شدہ checksum سے جوڑتا
ہے؛ یہ اپنی موت آپ ناشر پر اعتماد قائم نہیں کرتا۔

اور صرف اسی صورت میں کہ آپ سورس پر اعتماد کرتے ہیں اور ڈاؤن لوڈ کی تصدیق کر
چکے ہیں، ایپ کھول کر دیکھیں، پھر [Apple کی فی-ایپ منظوری کی ہدایات](https://support.apple.com/en-us/102445)
**System Settings → Privacy & Security → Open Anyway** میں فالو کریں اگر وہ
آپشن دستیاب ہو۔ یہ اختیاری ہے، notarized بلڈز کے لیے لازمی نہیں، اور ایپ کو
Apple-trusted نہیں بناتا۔ Gatekeeper کو بند نہ کریں اور malware warn کو skip نہ
کریں۔ اور اگر یقین نہ ہو تو سورس سے بلڈ کریں یا notarized ریلیز کا انتظار
کریں۔

Settings → Help & shortcuts میں ایک اختیاری **Check for updates** بٹن ہوتا
ہے۔ یہ صرف اُس وقت جب آپ کلک کرتے ہیں GitHub پر تازہ ترین پبلک stable ریلیز
چیک کرتا ہے، اپڈیٹ کبھی ڈاؤن لوڈ یا چلا نہیں کرتا، اور آپ کے GitHub credentials
استعمال نہیں کرتا۔ پریویو/prerelease ورژنز اس stable-release چیک کا حصہ نہیں؛
پریویوز کے لیے Releases صفحہ خود دیکھیں۔ پبلک ریلیزز مقامی ریویو کینڈیڈیٹس سے
الگ رہتی ہیں۔ مینٹینرز الگ Apple-notarized بلڈ اور اختیاری محفوظ GitHub ورک فلو
کے لیے [ریلیز سائننگ گائیڈ](../../../docs/Release-signing.md) استعمال کر
سکتے ہیں۔

### iPhone Companion

[Xcode میں Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) کھولیں۔
سمولیٹر ٹیسٹ اور بغیر سائن عام iOS بلڈ کے لیے
[iPhone Companion گائیڈ](../../../Phone/README.md) فالو کریں۔ اصل iPhone پر
انسٹال، سائننگ اور نجی ڈیوائس پیئرنگ الگ مالک- منظورشدہ قدم ہیں۔

## ورک اسپیس

ڈیزائن حوالوں اور مصنوعی انٹرفیس پریویوز کے لیے
[نیٹیو ڈیسک ٹاپ خصوصیات اور ریلیز ریویو](../../../docs/Desktop-product-research.md)
دیکھیں، اور نئی نیٹیو اسکرین شاٹس اور تصدیقی دائرے کے لیے
[انٹیگریٹڈ پروڈکٹ اسپرنٹ](../../../docs/Sustained-product-sprint.md) دیکھیں۔

| خصوصیت | آپ کیا کر سکتے ہیں |
| --- | --- |
| Chat | جوابات اسٹریم کریں، درست مقامی context منتخب کریں، محفوظ TURN سے برانچ کریں، پیغامز کو bookmark کریں، کی بورڈ سے چیٹس بدلیں، read-only حوالہ نافذ کھولیں، drafts بحال کریں، اور Sections کے اندر Projects کو گروپ کریں۔ |
| Chip | چیٹ، کوچنگ، کوئز اور brainstorm modes والا ذاتی اسسٹنٹ۔ محفوظ تھریڈز پرووائیڈر کے حساب سے الگ رہتے ہیں۔ |
| MiniChips | نام والے ساتھیوں کے ساتھ مشترکہ رومز یا براہِ راست پیغامات میں کام کریں۔ ترتیب سے الگ الگ جائزہ لیں، یا متعلقہ مقامی API پر صریح طور پر محدود متوازی بیچ استعمال کریں، پھر منسوب task رپورٹس تیار کر کے محفوظ کریں۔ |
| Code | انڈیکس شدہ فائلز/symbols میں تلاش کریں، مقامی Git commits اور درست diffs دیکھیں، صریح طور پر جائزہ لی گئی multi-file سورس پلان بنائیں، Guided coding task سیٹ اپ بحال کریں، ایڈٹس کا پریویو لیں، اور نامزد check رنز کو اصل exit اور دیکھے گئے ٹیسٹ ثبوت کے ساتھ منظور کریں۔ |
| Code Review | مقامی اور GitHub pull-request diffs دیکھیں، संशोधन کا موازنہ کریں، line-level نوٹس لکھیں، اور مقامی ماڈل سے ریویو مانگیں۔ |
| Artifacts | سورس/پریویو تقسیم شدہ نیٹیو ایڈٹنگ، مقامی Find اور outline، جائزہ لی گئی منتخب متن کی تصحیحات، پروجیکٹ/ٹیگ فلٹرز اور متعلقہ Artifacts کے لنکس، سورس سے مدد شدہ memos اور citation ریویو، checklist پیش رفت، محدود Markdown/CSV جدول ایڈٹنگ، version history اور متن، print-style PDF، ایک Artifact کا قابلِ حمل ایکسپورٹ، یا جانچ شدہ multi-Artifact پیکٹس۔ |
| Schedule | مقامی sources، time zones اور quiet hours کے ساتھ جائزہ لی گئی ذاتی routines بنائیں، inbox دیکھیں، اختیاری طور پر خودکار رنز روکیں یا عام macOS نتیجہ notifications فعال کریں۔ |
| Activity | ایک مقامی صفحے سے زیرِ نظر ریویو، task، نتیجہ اور حالیہ مقامی receipt منزلیں کھولیں، یا منتخب digest کو copy، Artifact یا Chip draft کے لیے جائزہ لیں۔ |
| Device Link | Mac یا iPhone کو صریح طور پر جوڑیں، لائیو activity اور پیش کردہ درست diffs دیکھیں، drafts کا موازنہ کریں، مکمل محفوظ متن صریح طور پر شیئر کریں، اور محدود memory-only cached reads استعمال کریں۔ Coding Monitor، مکمل read-only اور control grants الگ ہیں۔ |
| Menu bar، Scratchpad اور Desktop Chip | ورک اسپیس شارٹ کٹس کھولیں، ماڈل کی حالت، مقامی استعمال اور redacted زیرِ نظر activity دیکھیں، منتخب Scratchpad متن ایڈٹ کریں، اختیاری طور پر on-device dictate کریں اور floating companion استعمال کریں۔ |
| Stats | اصل requests، جب دستیاب ہوں تو پرووائیڈر کی رپورٹ شدہ input/output tokens، ہر route کا استعمال، rolling 24 گھنٹے/7 دن کے مجموعے، اور اگلے slot کے وقت کے ساتھ اختیاری ایپ- لیول request cap۔ |
| Storage اور backups | اجناس میں مصنف شدہ storage ناپیں، اہل پرانی read results یا intermediate Artifact versions کی صفائی کا پریویو لیں، اور مقامی لائبریری کا backup لیں یا بحال کریں۔ خودکار حذف نہیں۔ |

**روزمرہ شارٹ کٹس:** `⌘N` چیٹ شروع کرتا ہے، `⌘F` موجودہ گفتگو میں متن
ढونڈتا ہے، `⌘G` اور `⇧⌘G` میچز کے درمیان لے جاتے ہیں، `⌘K` کمانڈز کھولتا
ہے، `⌥⌘J` چیٹس بدلتا ہے، اور `⌥⌘F` محفوظ مقامی ورک اسپیس میں چیٹس،
Artifacts، موجودہ پرووائیڈر کی Chip گفتگوؤں، MiniChips رومز اور schedule میں
تلاش کرتا ہے۔ حوالہ ڈالنے سے پہلے متن، مقامی طور پر کڈے گئے PDF متن یا
on-device image OCR کا پریویو کے لیے فائل بٹن یا `@file` استعمال کریں۔ صرف
جائزہ لی گئی متن ڈالی جاتی ہے؛ اصل دستاویز/تصویر کبھی ضمنی طور پر اپلوڈ نہیں
ہوتی۔ key-based کلاؤڈ routes الگ طور پر درست image preview اور one-use upload
ریویو دیتی ہیں۔ binaries نارملائز ہوتے ہیں اور چیٹ history میں محفوظ نہیں
رہتے۔ جائزہ لی گئی حوالہ جات یا ساتھیوں کے انتخاب کے لیے `@` اور actions یا
prompt ٹیمپلیٹس کے لیے `/` استعمال کریں۔ چیٹ یا MiniChips میں **Saved prompts**
(bookmark آئیکن) کھولیں تاکہ اپنے fill-in workflows بنائیں اور دوبارہ استعمال
کریں، بھرا ہوا متن دیکھیں اور بھیجے بغیر اسے ڈالیں۔ پروجیکٹ چیٹ میں نوٹ آئیکن
فی-پروجیکٹ brief کھولتا ہے؛ context ریویو بٹن سے اسی درست تصحیح کو صریح طور پر
ایک مقامی جواب میں شامل کریں۔ کلاؤڈ ریویو کے لیے الگ سے غير چیک شدہ brief
کنٹرول ہوتا ہے۔ عام اور لنکڈ بھیج خودکار طور پر اسے شامل نہیں کرتے۔

اختیاری ٹولز منتخب کریں اور **Settings → Sidebar** یا
**More → Customize sidebar** میں ترتیب دیں۔ عام More menu میں صرف چھپے
ٹولز اور customisation ایکشن ہوتے ہیں۔

`⌘,` سے Settings کھولیں۔ **General** آپ کی پسندیدہ send shortcut، اختیاری
default reply ہدایات، متن کا سائز، پڑھنے کی چوڑائی، لانچ رویہ اور لائیو جواب
کی پیروی محفوظ کرتا ہے۔ **Local models** میں صرف loopback سرورز کا صریح
کیٹلاگ فائنڈر ہوتا ہے؛ **Cloud models** اختیاری API routes کا انتظام کرتا
ہے؛ **Usage & limits** اصل ریکارڈ شدہ استعمال اور اختیاری مقامی request cap
دکھاتا ہے۔ **Privacy & access** سیدھا plugin grants، جوڑے ڈیوائسز اور schedules
 سے جوڑتا ہے، جبکہ **Data & backup** لائبریری کے مقامات اور بحالی سنبھالتا
ہے۔ Menu bar پینل میں ورک اسپیس کے فوری ایکشنز، ماڈل اسٹیٹس کا محفوظ خلاصہ،
حالیہ استعمال، سیٹ اپ یا دوبارہ کنکشن کی ضرورت ہونے پر براہِ راست ماڈل
سیٹنگز، اور Desktop Chip دکھانے/چھپانے کے کنٹرول ہوتے ہیں۔
**Settings → Appearance** میں اپنی پسند کا accent رنگ منتخب کریں، یا محدود،
صرف ڈیٹا والی `.chiptheme` فائل کو light/dark contrast preview کے ساتھ
import/export کریں۔ **Menu bar & Chip** میں کلاسیکی Pixel mascot، مکمل جسم
والا Plush Chip منتخب کریں یا اپنی مقامی لائبریری میں آٹھ تک نجی PNG/JPEG
تصاویر import کریں۔ موجودہ Pixel انتخاب محفوظ رہتے ہیں۔ نجی تصاویر نرم حرکت
اور اسٹیٹ مارکر استعمال کرتی ہیں۔

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="بارہ جسم والی اصل Plush Chip بارہ activity poses میں" />
  <br /><sub>نیٹیو رینڈرر سے Plush Chip کی activity حالتیں۔</sub>
</p>

سائیڈبار میں **Sections → Projects → چیٹس** منظم کریں۔ ایک section بنائیں، پھر
اس میں projects بنائیں یا منتقل کریں؛ بغير section والے projects Sections
علاقے کے اندر رہتے ہیں۔ اکیلے چیٹس براہِ راست کسی section کے ہو سکتے ہیں۔
pinned یا archived چیٹس کو ڈسپلے میں ترجیح ہوتی ہے۔ section ہٹانا اس کے
projects، گفتگوؤں، drafts، فولڈر لنکس یا permission policy کو کبھی حذف نہیں
کرتا۔

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats کی مثال requests گنتی، tokens اور اختیاری rolling usage limit" />
  <br /><sub>ڈارک موڈ میں Stats، مصنوعی مثال استعمال کے ساتھ۔</sub>
</p>

Stats میں ریکارڈ شدہ کوششوں اور مکمل نتائج کا قابلِ رسائی rolling activity چارٹ
ہوتا ہے، کسی استنتی شدہ پرووائیڈر کوٹے کے بجائے۔

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="نیٹیو rolling usage activity چارٹ جو مکمل اور دیگر ریکارڈ شدہ کوششیں دکھاتا ہے" />
  <br /><sub>اصل نیٹیو usage activity، مصنوعی ریکارڈ شدہ کوششوں کے ساتھ۔</sub>
</p>

**Data &amp; backup → Optimize library storage** اہل پرانی scheduled results
اور intermediate artifact revisions کا پریویو دیتا ہے۔ ہر category کی الگ
تصدیق ہوتی ہے؛ موجودہ چیٹس، artifacts، پروجیکٹ فائلز، credentials اور اور جگہوں
والے backups اس خصوصیت سے حذف نہیں ہوتے۔

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="نیٹیو لائبریری storage optimization ریویو، درست اہل پرانی scheduled results اور artifact revision آپشنز کے ساتھ" />
  <br /><sub>اصل مقامی storage ریویو، وقتی مصنوعی ریکارڈز کے ساتھ۔</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="قابلِ تلاش Chipmunk Settings جس میں ورک اسپیس، ماڈل، پرائیویسی اور لائبریری category ہیں" />
  <br /><sub>Settings: عام ترجیحات ایک ہی جگہ دستیاب ہیں۔</sub>
</p>

کنٹرولز، شارٹ کٹس، انفرادی خصوصیات اور حدود کے لیے
[ورک اسپیس صارف گائیڈ](../../../docs/User-guide.md#workspace) دیکھیں۔

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="متحدہ مقامی ورک اسپیس تلاش، مصنوعی دستاویز اور task نتائج کے ساتھ" />
  <br /><sub>ورک اسپیس تلاش نجی طور پر چلتی ہے اور کسی ماڈل call استعمال نہیں کرتی۔</sub>
</p>

**Chip ذاتی نوٹس:** منتخب پرووائیڈر کے لیے اختیاری، مالک کے لکھے مقامی
ترجیحات۔ نوٹس کا جائزہ لیں/ایڈٹ کریں اور انہیں صریح طور پر اگلے ایک Mac جواب
میں شامل کریں؛ نہ خودکار memory mining، نہ cross-provider شیئرنگ، نہ
remote-device grant۔

### MiniChips میں Team review

MiniChips روم میں **Team review** استعمال کریں تاکہ کئی آزاد شریک کار، اور
اختیاری طور پر الگ حتمی synthesizer منتخب کریں۔ ہر ایک کو وہی brief ملتا ہے،
مبلا پہلی رپورٹس سے متاثر ہونے کے؛ پھر synthesizer مکمل شراکتوں کو ملاتا ہے
اور اختلاف یا باقی تصدیق کی نشاندہی کرتا ہے۔ بھیجنے سے پہلے وصول کنندگان کا
پلان دیکھیں، نامکمل کام روکیں یا دوبارہ شروع کریں، اور Artifacts میں منسوب
task رپورٹ محفوظ کریں۔ مقامی HTTP routes ایک وقت میں دو یا تین آزاد requests
صریح طور پر چلا سکتی ہیں؛ متعلقہ سرور انہیں قطار میں ڈال سکتا ہے۔ Apple
Intelligence ترتیب سے چلتا ہے۔ جزوی بیچ کبھی خودکار طور پر دوبارہ نہیں چلتا
یا نامکمل رپورٹس کا مجموعہ نہیں بناتا۔ دوبارہ کوشش اصل متوازی route اور پروفائل
کی تصدیق کرتی ہے۔

عام ترتیبی handoffs اور نجی ساتھی گفتگوؤں دستیاب رہتے ہیں۔ منظم ٹیم ریویوز
کے لیے دوبارہ کوشش اصل TURN پروفائلز اور ماڈلز محفوظ کرتی ہے۔ اگر کسی نامکمل
ساتھی کی ذمہ داری، ہدایات یا حل شدہ ماڈل بدل گئی ہو تو وہ انتخاب بحال کریں یا
نیا ریویو شروع کریں۔ عام ترتیبی handoff نامکمل کام کے لیے موجودہ
پروفائلز/ماڈلز استعمال کر سکتا ہے، اس لیے رنز کا موازنہ کرنے سے پہلے رپورٹ کی
نسبت دیکھیں۔ [MiniChips ورک فلو گائیڈ](../../../docs/User-guide.md#minichips)۔

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="MiniChips ٹیم روم، تین منتخب ساتھی، آزاد ریویو پلان اور ایک draft task کے ساتھ" />
  <br /><sub>MiniChips ریویو پلان، مصنوعی task متن اور مقامی ماڈل لیبلز کے ساتھ۔</sub>
</p>

### ثبوت کے ساتھ کوڈنگ

نئی چیٹ سے **Code** (⌘6) آزمائیں۔ **Create practice project…** دو چھوٹے
Python چیلنجز دیتا ہے۔ **Count pages** منتخب کریں، عارضی فولڈر میں ہر فائل کا
جائزہ لیں، پھر **Review guided repair** منتخب کریں۔ پانچ کے صفحات پر گیارہ
ریکارڈز کو تین صفحات درکار ہونے چاہئیں۔ بنیادی حالت (baseline) دیکھیں کہ اصل
کوڈ کہاں ایک کھو دیتا ہے۔

اپنے قابلِ اعتماد فولڈر کے لیے **More → Code → Guided coding task** کھولیں۔

1. پروجیکٹ، متعلقہ موجودہ فائلز اور تعاون یافتہ نامزد check منتخب کریں۔
2. درست command دیکھیں اور ایک baseline run منظور کریں۔
3. تبدیلیاں مسودہ کریں یا مقامی ماڈل کو صرف اپنی جائزہ لی گئی سورس
   snapshotز اور اصل test-output excerpts استعمال کر کے متبادل تجویز کرنے دیں۔
4. ہر diff کا جائزہ لیں۔ اہل Python تجاویز کے لیے **Test a copy…** آپ کو لکھنے
   سے پہلے bundled محدود ورکر میں ایک محفوظ unittest چلانے دیتا ہے۔ آپ ایڈیٹر
   پر واپس جا سکتے ہیں یا صریح طور پر ایڈٹ لاگو کر سکتے ہیں۔
5. تصدیقی run الگ سے منظور کریں۔ اصل exit status اور یہ کہ runner نے چلائی
   گئی ٹیسٹس کی رپورٹ کی یا نہیں، دیکھیں۔ صفر میچنگ ٹیسٹس یا غیر تصدیق شدہ
   آؤٹ پٹ گنتی تصدیق شدہ نامزد check نہیں۔ اور اگر ناکام ہو تو جہاں ثبوت اس کی حمایت
  کریں، مالک کے کنٹرول میں تین تک repair راؤنڈز دستیاب ہیں۔

**Save checkpoint… → Minimal JSON** فائل گنتی اور دیکھے گئے نتائج ریکارڈ
کرتا ہے، بغیر commands، paths، لاگز، اہداف یا پروجیکٹ متن کے۔
**Preview receipt…** وہی خلاصہ دکھاتا ہے جو iPhone Companion آف لائن پڑھ
سکتا ہے۔ ایکسپورٹ گزرے ہوئے رن کی وضاحت کرتا ہے اور چلانے، ایڈٹ کرنے یا جوڑنے
کی کوئی authority نہیں رکھتا۔

Code سے متعلق سیٹنگز آپ کو پروجیکٹ bytes بدلے بغیر font size، syntax
رنگ، line number gutter اور default indentation ایڈٹ کرنے دیتی ہیں۔

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="نیٹیو Code سیٹنگز جس میں font size، gutter، syntax اور indentation کنٹرول ہیں" />
  <br /><sub>نیٹیو Code ایڈیٹر ترجیحات، مصنوعی سورس کے ساتھ لی گئی۔</sub>
</p>

نیٹیو Code ورک اسپیس میں tabs، syntax-رنگ شدہ سورس اور line numbers، Find،
indentation اور نیٹیو undo/redo والا working-copy ایڈیٹر شامل ہے۔ working copy
محفوظ کرنے پر درست diff کھلتا ہے؛ یہ خاموشی سے پروجیکٹ نہیں بدلتا۔ Guided
task کسی صریح طور پر جائزہ لی گئی نامزد ٹیسٹ یا اہل isolated Python مشاہدے کی
درخواست repair پیش کرنے سے پہلے کر سکتا ہے۔

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="نیٹیو Chipmunk Code ورک اسپیس، guided task، فائل tabs، syntax-رنگ شدہ سورس اور صریح ریویو کنٹرولز کے ساتھ" />
  <br /><sub>اصل نیٹیو Code ورک اسپیس، وقتی مصنوعی سورس کے ساتھ لی گئی۔</sub>
</p>

Code میں یہ بھی شامل ہے کہ موجودہ پروجیکٹ فولڈر کے تحت ایک جائزہ لی گئی
سورس/متن فائل کا خصوصی creation، شناخت شدہ diagnostics navigation، اور journal
سے مدد شدہ multi-file recovery/undo، جہاں محفوظ فائل versions اب بھی مطابقت
رکھتے ہوں۔

ایڈٹ journal درست-version بحالی اور محفوظ ایڈٹس کے undo کی سہولت دیتا ہے۔
Guided task recovery جائزہ لی گئی goal/path/runner سیٹ اپ، محدود receipts اور
فائل fingerprintز محفوظ کرتی ہے؛ سیٹ اپ بحال کرنے کے لیے پھر تازہ سورس ریویو
اور baseline درکار ہوتا ہے۔ کوئی پچھلی منظوری دوبارہ استعمال نہیں ہوتی۔
**Plan** صرف جائزہ لی گئی امیدوار مانگتا ہے، صریح سورس preview کے ساتھ۔
**Git history** read-only مقامی commit/branch موازنے اور محدود، بغير سورس copy
خلاصے دیتی ہے؛ **Working changes** الگ طور پر جائزہ لی گئی index-only unstage
اور درست محفوظ undo کی سہولت دیتا ہے، بغیر ڈسک فائلز بدلائے۔
**Project Search** درست-version متن/symbol navigation دیتا ہے۔

کچھ بھی صرف اسی لیے لاگو یا دوبارہ نہیں چلتا کہ ماڈل نے تجویز کیا۔ check
runner تعاون یافتہ command presets استعمال کرتا ہے، ماڈل کی بنائی arbitrary
shell commands نہیں۔ پروجیکٹ scripts آپ کے اکاؤنٹ کی اجازتوں کے ساتھ چلتی
ہیں؛ checks صرف قابلِ اعتماد پروجیکٹس میں چلائیں۔ تبدیلیاں اور ٹیسٹ نتائج خود
دیکھیں۔

Gradle اور Maven checks کے لیے متعلقہ مقامی JDK اور قابلِ تنفيذ runner یا
تعاون یافتہ پروجیکٹ wrapper درکار ہوتا ہے۔ Rust اور Go checks آف لائن
dependency سیٹنگز استعمال کرتے ہیں؛ pytest کے لیے انسٹال شدہ runner اور صریح
root کنفیگریشن درکار ہے۔ .NET VSTest اور build-only presets کے لیے غیر مبہم
root manifest اور پہلے بحال شدہ dependencies درکار ہوتی ہیں۔ آف لائن flags
نیٹ ورک sandbox نہیں؛ بلڈ کوڈ اور wrapper bootstrap Mac اکاؤنٹ کی اجازتیں
برقرار رکھتے ہیں۔

[حقیقی task کوڈنگ گائیڈ](../../../docs/Coding-real-task-guide.md) ·
[موجودہ roadmap اور benchmark پلان](../../../docs/ROADMAP-delivery-audit.md) ·
[قابلِ اعادہ کوڈنگ موازنہ فکسچرز](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

موجودہ implementation Code میں **Subagents** جوڑتا ہے، تاکہ صریح طور پر
منتخب شدہ سورس snapshots (چھ فائلوں تک، 48 KB) کا guided ریویو ہو۔ دو سے چھ
مختلف ریویور ذمہ داریاں منتخب کریں، سورس اور تجویز کردہ call گنتی دیکھیں، پھر
محدود ریویو منظور کریں۔ ہر ذمہ داری کو آزاد context ملتا ہے۔ Apple Intelligence
ترتیب سے چلتا ہے؛ متعلقہ مقامی HTTP route پر دو یا تین شریک کار والی wave صریح
طور پر منتخب کریں۔ سرور requests قطار میں ڈال سکتا ہے۔ اختیاری synthesis صرف
اس وقت چلتا ہے جب تمام مطلوبہ شریک کار کامیاب ہوں۔ ریویو روکیں یا اس کا منسوب
نتیجہ Artifacts میں محفوظ کریں۔ 24 تک scoped reports مکمل اور متوقف حالتوں کے
ساتھ مقامی طور پر checkpoint ہوتی ہیں، inspect/rename/delete اور صریح Artifact
ایکسپورٹ کے ساتھ، کبھی خودکار replay نہیں۔ Subagents ٹیسٹ نہیں چلاتے، فائلز
ایڈٹ نہیں کرتے، tools کو call نہیں کرتے، پیغام نہیں بھیجتے اور بیرونی writes نہیں
کرتے۔ مقامی fixture ٹیسٹس اور اصل Apple on-device ریویور/synthesis task نے آزاد
calls اور artifact handoff کی تصدیق کی۔ ماڈل کی دریافتیں پھر بھی انسانی تصدیق
کی محتاج ہیں۔ متوازی ریویوز الگ اسٹریمز اور قائم جزوی checkpoints دیتے ہیں،
خودکار retry یا رفتار کی ضمانت نہیں۔ یہ خودکار کوڈنگ نہیں اور OpenCode/Grok
برابری کا ثبوت نہیں۔

## ماڈل کے انتخاب

| ماڈل کا ذریعہ | سیٹ اپ | inference کہاں چلتی ہے |
| --- | --- | --- |
| Apple Intelligence | جب دستیاب ہو تو ماڈل پیکر میں Apple Intelligence منتخب کریں۔ | Mac پر Apple کا on-device سسٹم ماڈل |
| متعلقہ مقامی ماڈلز | loopback پر OpenAI-compatible سرور جوڑیں (مثلاً oMLX، Ollama یا LM Studio) اور ماڈل منتخب کریں۔ | آپ کا منتخب مقامی سرور |
| OpenAI / Anthropic / Gemini / Grok API | اپنی API key دیں اور ہر تجویز کردہ کلاؤڈ request کا جائزہ لیں۔ اختیاری طور پر اس Mac پر Keychain میں key یاد رکھیں؛ صریح طور پر دوبارہ کنیکٹ کریں۔ | منتخب بیرونی پرووائیڈر؛ charges لاگو ہو سکتی ہیں |

Chipmunk کے لیے مقامی oMLX/Qwen اور Apple on-device ورک فلووز تصدیق شدہ ہیں۔
سرور، ماڈل اور ٹول کی مطابقت منتخب رن ٹائم پر منحصر ہے؛ یہ جدول یہ نہیں کہتا
کہ ہر ماڈل یا کنفیگریشن مؤہل ہو چکی ہے۔ کلاؤڈ requests اختیاری ہیں، اور
مقامی inference سے مدفوع route پر خودکار سوئچ نہیں۔ اختیاری Gemini اور Grok
متن routes اور فی-پرووائیڈر یاد شدہ key ورک فلو مصنوعی مقامی transports سے
تصدیق شدہ ہیں، لائیو مدفوع اکاؤنٹس سے نہیں۔ چیٹ سبسکرپشنز خودکار طور پر API
رسائی نہیں دیتیں۔

**Apple on-device استعمال:** Apple
[فی-request inference charge نہ ہونے](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)
کی دستاویز کرتی ہے، مقامی ماڈل کے لیے، اور کوئی شائع شدہ مقررہ foreground
پیغام گنجائش نہیں۔ [سسٹم حالات کام پر rate limit لگا سکتے ہیں](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977)۔
Chipmunk کے built-in Apple route کے لیے الگ API key درکار نہیں۔ اس کے لیے
macOS 26 یا اس سے نئی، اہل Mac، فعال Apple Intelligence اور اس کی language assets
تیار ہونا ضروری ہے۔ context کا سائز، زبان کی حمایت، ماڈل کی دستیابی، سسٹم
وسائل اور concurrency پھر بھی حدود لگاتے ہیں۔ یہ لامحدود context یا غیر
منقطع generation کی ضمانت نہیں، اور Chipmunk اس خصوصیت کے لیے Apple کے
Private Cloud Compute route استعمال نہیں کرتا۔

[ماڈل سیٹ اپ، credentials اور billing تفصیلات](../../../docs/User-guide.md#model-choices)

Chipmunk کی ریکارڈ کردہ گنتی، اصل token استعمال (جب پرووائیڈر رپورٹ کرے) اور
rolling request limit دیکھنے کے لیے **More → Stats** (یا `/stats`) کھولیں۔
نامعلوم پرووائیڈر کوٹے یا allowance کی تجدید کے وقت نامعلوم رہتے ہیں؛ ایپ cap
بدلنے سے بیرونی سبسکرپشن، بل یا پرووائیڈر limit نہیں بدلتی۔

## Plugins

ایکسٹینشنز صریح پروجیکٹ grants اور سروس کنکشنز استعمال کرتے ہیں۔ جائزہ لی
گئی writes کی اجازت searches سے الگ ہے اور یہ one-use فیصلے ہیں۔

| انٹیگریشن | دستیاب ورک فلووز |
| --- | --- |
| GitHub | issues/PRs میں تلاش اور diffs کا ریویو؛ منظوری شدہ GitHub CLI کنکشن کے ذریعے جائزہ لی گئی issue creation اور issue/PR تبصرے۔ |
| Gmail | تھریڈز میں تلاش؛ drafts کا ریویو اور creation، یا منظور شدہ دستی token سے ایک وصول کنندہ والا ای میل صریح طور پر تصدیق کریں۔ |
| Slack | اجازت یافتہ پیغامات میں تلاش؛ ایک الگ پیغام کا ریویو اور ایسی موجودہ غیر مشترکہ channel میں post کرنا جس میں آپ رکن ہیں۔ |
| Linear | issues میں تلاش؛ منظور شدہ ٹیم میں issue کا ریویو اور creation۔ |
| Sentry | تنظیم کی غلطیوں میں تلاش؛ منسلک تنظیم میں issue تبصرے کا ریویو اور add کرنا۔ |
| Context7 | لائبریری documentation اور مثالیں دیکھیں۔ |
| Brave Search | ویب نتائج کے لنکس اور snippets لیں۔ |

اکاؤنٹ سیٹ کرنے سے پہلے
[سروس جدول اور کنکشن گائیڈ](../../../docs/User-guide.md#plugins) پڑھیں۔ ہر
write کے لیے صریح پروجیکٹ- لیول grant، پرووائیڈر اجازتوں والا موجودہ مالک-
دیا ہوا token (یا منظور شدہ GitHub CLI لاگ اِن)، اور درست one-time منظوری
درکار ہوتی ہے۔ Chipmunk خودکار طور پر وسیع تر اجازتیں نہیں مانگتا۔ صرف
تلاش والے کنکشنز read-only رہتے ہیں؛ Brave اور Context7 میں write ایکشن نہیں۔
Bulk sends، Slack DMs/shared-channel posts، arbitrary API mutations، PR ریویو
submission اور دیگر غیر دستاویز شدہ writes تعاون یافتہ نہیں۔ لائیو
پرووائیڈر-اکاؤنٹ مؤہل کاری الگ رہتی ہے۔

الگ نیٹیو **Plugins → On this Mac · Calendar & Reminders** اڈاپٹر صریح OS
تفویض، محدود مقامی ایجنڈا ریویو اور انفرادی طور پر منظور شدہ
event/reminder creation کی سہولت دیتا ہے۔ یہ موجودہ آئیٹمز کو ایڈٹ/ڈیلیٹ نہیں
کرتا اور دعوتیں نہیں بناتا۔ منتخب کیلنڈر اکاؤنٹس بیرونی طور پر sync ہو سکتے
ہیں؛ OS کی اجازت اور لائیو اکاؤنٹ رویہ پھر بھی مؤہل کاری کی محتاج ہے۔
[نیٹیو ایجنڈا گائیڈ](../../../docs/User-guide.md#native-calendar-and-reminders)
دیکھیں۔

اپنی ایکسٹینشنز کے لیے **Plugins → Manage custom plugins…** کھولیں تاکہ مقامی
loopback HTTP MCP سرور رجسٹر کریں، اس کے اعلان کردہ tools دریافت کریں، مکمل
descriptor اور درست JSON arguments دیکھیں، اور ایک call صریح طور پر منظور
کریں۔ مقامی پروٹوکول path ایک وقتی echo سرور کے ساتھ ساتھ fixture ٹیسٹس سے
تصدیق شدہ ہے۔ یہ عام remote connector یا خودکار tool runner نہیں؛custom
سرورز ان کے مالک شروع کریں، اور ان کے اپنے ایکشنز دوسری فائلز یا نیٹ ورک تک
پہنچ سکتے ہیں۔ کوئی arbitrary headers نہ، کوئی خودکار tool calls۔

## ڈیٹا، پرائیویسی اور اجازتیں

- مقامی routes آپ کا منتخب میزبان اور مقامی لائبریری استعمال کرتی ہیں۔ کلاؤڈ
  requests اور plugin searches اپنے منزلیں صریح طور پر بتاتے ہیں۔
- پروجیکٹ فولڈر جوڑنا ماڈل کی بلامحدود رسائی نہیں دیتا۔ بھیجنے سے پہلے فائل
  مواد یا منتخب excerpts کا جائزہ لیں۔
- Device Link مقامی طور پر جڑتا ہے؛ کسی بیرونی رسائی کے لیے آپ کا اپنا نجی
  کنکشن، مطابقت رکھنے والا fingerprint اور صریح ڈیوائس grant درکار ہے۔
- Scheduled کام صرف اُس وقت چلتا ہے جب Chipmunk کھلا ہو اور اُس کا Mac
  دستیاب ہو۔
- ماڈل کی آؤٹ پٹ اور tool results کو authorization یا مکمل ایکشن کے ثبوت کی
  طرح نہیں لیا جاتا۔

### لائبرریز کے درمیان artifact لے جانا (مؤہل کاری باقی)

کسی artifact کے options مینو سے **Export portable artifact…** استعمال کریں۔
موجودہ عنوان، قسم اور متن ایکسپورٹ کریں؛ اختیاری طور پر محفوظ versions یا کاپی
شدہ سورس ثبوت شامل کریں۔ الگ `.chipartifact` کاپی encrypt نہیں ہوتی، اس لیے
منتخب فیلڈز اور منزل دیکھیں۔ Artifacts میں **Transfer → Import portable
artifact…** منتخب کریں، پریویو دیکھیں اور اسے نئے بغير فائل شدہ artifact کے
طور پر import کریں۔ موجودہ artifacts کبھی overwrite نہیں ہوتے، اور کاپی میں
پروجیکٹ رسائی، pins، مقامی identities یا پرووائیڈر credentials شامل نہیں
ہوتے۔ عام ایڈیٹرز کے لیے plain-text ایکسپورٹ دستیاب رہتا ہے۔

متعلقہ دستاویزی مجموعے کے لیے **Transfer → Export artifact packet…** منتخب
کریں اور صریح طور پر 2 سے 20 artifacts چیک کریں۔ موجودہ متن دیکھیں اور
اختیاری طور پر محفوظ versions، کاپی شدہ سورس نوٹس اور چیک شدہ دستاویزات کے
درمیان تعلقات شامل کریں؛ تینوں اضافی آپشنز بطورِ ڈیفالٹ بند ہیں۔ بغير encrypt
`.chippacket` (16 MB حد) میں اصل مقامی IDs، ٹیگز، pins، پروجیکٹ grants یا
credentials نہیں ہوتے۔ **Transfer → Import artifact packet…** manifest کا
پریویو دیتا ہے اور ایک ہی transaction میں سبھی نئے بغير فائل شدہ artifact،
revision اور سورس identities بناتا ہے۔ صرف شامل شدہ تعلقات ان نئی کاپیز کے
درمیان remap ہوتے ہیں۔ یہ ورک فلووز حتمی مشترکہ کینڈیڈیٹ کی مؤہل کاری کے
انتظار میں ہیں۔

### لائبریری کا backup اور بحالی

**Settings → Data & backup → Back up** سے بغير encrypt `.chipbackup` فائل
ایکسپورٹ کریں۔ اسے الگ لائبریری میں بحال کریں؛ لانچ پر لائبریری منتخب کریں، اور
فعال کرنے سے پہلے روکی گئی بحال شدہ schedules دیکھیں۔ backup فائلز نجی رکھیں
اور انہیں عام bug-report منسلکات کی طرح شیئر نہ کریں۔
[backup، بحالی اور بحالی کی ہدایات](../../../docs/User-guide.md#back-up-and-restore-a-library)۔

## پروجیکٹ کی حالت

Chipmunk آزاد طور پر تیار شدہ ہے اور فی الحال مقامی Mac کینڈیڈیٹ کے طور پر
موہل ہے۔ implementation میں نیٹیو Swift اجزاء اور محفوظ اصل Node/web پروٹو ٹائپ
شامل ہیں۔ تازہ ترین تیاری کا پاس میں اصل مقامی کوڈنگ فکسچرز اصل test output
اور محدود repair ورک فلو کے ساتھ ہیں۔ کسی پروڈکٹ برتری یا عالمی مطابقت کے
دعویے کا اشارہ نہیں۔

- [1.0.0 پریویو ریلیز نوٹس](../../../docs/Release-notes-1.0.0.md)
- [پیش رفت اور تصدیقی ریکارڈ](../../../V1_PROGRESS.md)
- [موجودہ دائرہ اور باقی مؤہل کاری](../../../docs/Mac-roadmap-status.md)
- [Roadmap ڈیلیوری آڈٹ اور مقابلہ کاری benchmark پلان](../../../docs/ROADMAP-delivery-audit.md)
- [Mac ریلیز اور رول بیک گائیڈ](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Single-item Mac Link](../../../docs/Mac-Link.md)
- [اصل Node پروٹو ٹائپ ٹیسٹنگ نوٹس](../../../docs/User-guide.md#original-nodeweb-prototype)

اصل ڈیوائس انٹرآپریبلٹی، لائیو پرووائیڈر/اکاؤنٹ چیکس، accessibility اور وسیع
تر تقسیم ابھی کھلی مؤہل کاری کے قدم ہیں۔ قابلِ اعادہ نتائج کے لیے
[bug report ٹیمپلیٹ](../../../.github/ISSUE_TEMPLATE/bug_report.md) استعمال
کریں۔ لاگز کو صاف رکھیں اور کبھی credentials، نجی چیٹس یا پیئرنگ کوڈز شامل نہ
کریں۔

## میں نے Chipmunk کیوں شروع کی

میں نے Chipmunk اس وقت شروع کیا جب اپنے Mac Studio پر مقامی ماڈل چلا رہا تھا
اور MacBook سے اُن سے جڑ رہا تھا۔ اسی ورک فلو کے لیے الگ کنفیگریشن، ایک
ٹنل اور ایک CLI درکار تھے، اور اپنے فون پر وہی گفتگو قابلِ اعتماد طور پر جاری
رکھنا میرے بس میں نہیں تھا۔ میں عام سوالات، ذاتی مدد اور پروجیکٹس کے لیے ایک
ہی جگہ چاہتا تھا، بغیر یہ سیٹ اپ ہر بار دوبارہ بنائے۔ Chipmunk میری کوشش ہے
ان ٹولز کو ایک ہی ورک اسپیس کی طرح محسوس کروانے کی۔

## تیاری کی نسبت

Chipmunk میں Claude Code کی شراکتیں میرے مقامی طور پر ہوسٹ شدہ AI ماڈلز سے کی
جاتی ہیں۔ Claude Code وہ ٹول ہے جو اُن ماڈلز کے ساتھ کام کے لیے استعمال ہوتا
ہے۔

پروڈکٹ کی سمت Donghui Kim مقرر کرتا ہے۔ AI شراکتوں کو co-author credit سے
تsóif کیا جاتا ہے صرف اُس وقت جب Donghui صریح طور پر مانگے۔ co-author credit
بطورِ ڈیفالٹ شامل نہیں ہوتا۔ تیاری اور تصدیق
[پروگریس لاگ](../../../V1_PROGRESS.md) میں دستاویزی ہے۔

## لائسنس

[MIT](../../../LICENSE)

<sub>یہ ترجمہ انگریزی ماخذ commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> سے لیا گیا ہے؛ انگریزی دستاویز بنیادی (canonical) ہیں۔</sub>
