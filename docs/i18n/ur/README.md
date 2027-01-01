<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Chipmunk ایپ کا آئیکن" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>آپ کے ماڈل۔ آپ کا ورک اسپیس۔ آپ کے فیصلے۔</strong></p>

<p align="center">macOS کے لیے ایک local-first AI ورک اسپیس، جس کے ساتھ iPhone کی ساتھی ایپ ابھی زیرِ تیاری ہے۔</p>

<p align="center">
  <a href="#فوری-آغاز">فوری آغاز</a> ·
  <a href="#ورک-اسپیس">خصوصیات</a> ·
  <a href="#ماڈل-کے-انتخاب">ماڈلز</a> ·
  <a href="../../../docs/User-guide.md">صارف گائیڈ</a> ·
  <a href="#پروجیکٹ-کی-حالت">پروجیکٹ کی حالت</a> ·
  <a href="CONTRIBUTING.md">شراکت</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <strong>اردو</strong> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">تمام زبانیں</a></p>

Chipmunk روزمرہ بات چیت، ذاتی اسسٹنٹس، دستاویزات اور منظوری پر مبنی کوڈنگ کو
ایک ہی نیٹیو ایپ میں لے آتا ہے۔ اپنے Mac پر ایک ماڈل استعمال کریں، اپنا کام
اپنے آلے پر منظم رکھیں، اور جب میزبان دستیاب ہو تو منسلک ڈیوائس سے جاری
رکھیں۔ فائلز، اکاؤنٹس اور آپریشنز جن تک اسسٹنٹ کی رسائی ہو، یہ سب آپ کی مرضی سے طے ہوتے ہیں۔

> **تیاری کی حالت:** macOS 1.0.0 (100) GitHub پر New Year Preview کے طور پر
> دستیاب ہے، تاکہ کوئی مالک اپنے قابلِ اعتماد پروجیکٹ کے ساتھ خود اسے چلا کر جانچ سکے۔ یہ
> صارفین کے باقاعدہ پروڈکشن استعمال کے لیے جانچ شدہ ریلیز نہیں، نہ ہی Apple کی notarized ریلیز ہے۔ iPhone Companion
> کے لیے سمولیٹر اور بغیر ڈیجیٹل دستخط والے بلڈ کی تصدیق ہے؛ انسٹال اور حقیقی ڈیوائس
> پیئرنگ کے لیے ابھی مطلوبہ جانچ و توثیق باقی ہے۔

## فوری آغاز

### macOS

پہلے سے بنی ہوئی Mac ایپ موجود ہے؟ اسے کھول لیں۔ ایک نیا، اہل پروفائل خودکار
طور پر Apple کا مفت on-device ماڈل منتخب کرتا ہے جب وہ دستیاب ہو — نہ سرور،
نہ API key، نہ اکاؤنٹ، نہ کلاؤڈ پر خودکار منتقلی۔ اور جب دستیاب نہ ہو تو Chipmunk
وجہ بتاتا ہے اور واضح local-server سیٹ اپ پیش کرتا ہے؛ اور ماڈل کے بغیر بھی
چیٹس، Artifacts اور پروجیکٹ فائلیں دیکھی جا سکتی ہیں۔

سورس سے بلڈ کرنے کے لیے مکمل Xcode منتخب ہونا اور مقامی ٹیسٹ شدہ پکیج کے لیے
Apple silicon والا Mac درکار ہوتا ہے۔ ایپ کی کم از کم مطلوبہ deployment target
macOS 13.0 ہے؛ اور بعض خصوصیات کے لیے OS، ہارڈویئر یا کنکشن کی اضافی ضروریات ہیں۔

ریپوزیٹری کے مرکزی فولڈر سے:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

اور بہتر کیے گئے مقامی ریلیز کینڈیڈیٹ کو بلڈ کرنے اور اس کی تصدیق کے لیے (اس میں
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

مقامی اسٹارٹ اپ ڈائگنوسٹک ایک عارضی پروفائل کھولتا ہے اور ایک مصنوعی loopback
اسٹریم سے جڑتا ہے، جس میں محفوظ شدہ گفتگو کی تاریخ اور رپورٹ شدہ tokens شامل ہیں۔
یہ کسی ماڈل یا حقیقی پرووائیڈر اکاؤنٹ کو درخواست نہیں بھیجتا۔ اختیاری نیٹیو لے آؤٹ اور
مقامی ٹول چین کی آزمائشی مثالوں کے لیے `bash Tools/qualify-local.sh --help` استعمال کریں۔

مخصوص ورژن کا Python رن ٹائم باقاعدہ بلڈ مرحلے میں حاصل کیا جاتا ہے، ایپ کے استعمال کے وقت نہیں۔
جس ریلیز کینڈیڈیٹ میں یہ رن ٹائم شامل ہو، اس کی الگ تھلگ جانچ کے لیے Python انسٹال کرنا ضروری نہیں۔
عام ایپ بھی اسی اختیاری کیش کے بغیر بن سکتی ہے۔

ایک عارضی لائبریری سے شروع کریں (پہلے چل رہی کسی Chipmunk پروسیس کو بند کریں):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode ایپ کا ڈیٹا الگ کرتا ہے؛ یہ OS کا sandbox **نہیں** ہے۔
اختیاری [isolated Python check](../../../docs/Isolated-Python.md) ایک الگ
App Sandbox میں محدود ورکر ہے، جو صرف اسی بلڈ میں دستیاب ہوتا ہے جس میں
تصدیق شدہ رن ٹائم bundled ہو۔ یہ ایک عارضی کاپی میں واضح طور پر جائزہ لیا
گیا ایک synchronous unittest چلاتا ہے۔ یہ اصل پروجیکٹ میں کبھی لکھتا نہیں اور
عام قابلِ اعتماد check کو خودکار متبادل کے طور پر نہیں چلاتا۔ باقی پروجیکٹ رنز کے لیے Mac کی عام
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
پر کام کرے گی۔ Apple Intelligence کے لیے macOS 26 یا اس سے نیا ورژن والا اہل Mac
درکار ہوتا ہے۔ اور **Developer ID سے سائن شدہ اور Apple سے notarized** ریلیز
بہتر ہے۔

Mac پر اسی ریلیز کے checksum سے آرکائیو کی تصدیق کریں (مثلاً Downloads میں
Terminal کھول کر `shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"` چلائیں، اور مثال
کی جگہ ڈاؤن لوڈ شدہ checksum فائل کا نام رکھ دیں)۔ اگر قدریں مختلف ہوں تو
انسٹال نہ کریں۔ تصدیق شدہ ZIP پر ڈبل کلک کر کے اسے کھولیں، پھر پورا
`Chipmunk.app` بنڈل Applications میں لے جائیں۔ اور اگر پرانا بلڈ بدل رہے ہیں تو
Chipmunk بند کریں، اپنی لائبریری کا backup لیں، اور نئی ایپ کھولنے سے پہلے
پرانی ایپ کی کاپی رکھ لیں۔

واضح طور پر لیبل شدہ مقامی یا کمیونٹی پریویو ad-hoc سائن ہو سکتی ہے، Apple
notarized کے بجائے۔ macOS یہ تنبیہ دے سکتا ہے کہ وہ ڈویلپر کی تصدیق نہیں
کر سکتا۔ مطابقت رکھنے والا checksum ڈاؤن لوڈ کو شائع شدہ checksum سے جوڑتا
ہے؛ یہ اپنے آپ ناشر پر اعتماد قائم نہیں کرتا۔

اور صرف اسی صورت میں جب آپ سورس پر اعتماد کرتے ہیں اور ڈاؤن لوڈ کی تصدیق کر
چکے ہیں، ایپ کھول کر دیکھیں، پھر [Apple کی فی-ایپ منظوری کی ہدایات](https://support.apple.com/en-us/102445)
**System Settings → Privacy & Security → Open Anyway** میں فالو کریں اگر وہ
آپشن دستیاب ہو۔ یہ اختیاری ہے، notarized بلڈز کے لیے لازمی نہیں، اور اس سے ایپ کو
Apple کی طرف سے اعتماد کی سند نہیں ملتی۔ Gatekeeper کو بند نہ کریں اور نقصان دہ سافٹ ویئر کی وارننگ کو نظر انداز نہ
کریں۔ اور اگر یقین نہ ہو تو سورس سے بلڈ کریں یا notarized ریلیز کا انتظار
کریں۔

Settings → Help & shortcuts میں ایک اختیاری **Check for updates** بٹن ہوتا
ہے۔ یہ صرف اُس وقت جب آپ کلک کرتے ہیں GitHub پر تازہ ترین پبلک stable ریلیز
چیک کرتا ہے، اپ ڈیٹ کبھی ڈاؤن لوڈ یا اس پر عمل درآمد نہیں کرتا، اور آپ کے GitHub credentials
استعمال نہیں کرتا۔ پریویو/prerelease ورژنز اس stable-release چیک کا حصہ نہیں؛
پریویوز کے لیے Releases صفحہ خود دیکھیں۔ پبلک ریلیزز مقامی ریویو ریلیز کینڈیڈیٹس سے
الگ رہتی ہیں۔ مینٹینرز الگ Apple-notarized بلڈ اور اختیاری محفوظ GitHub ورک فلو
کے لیے [ریلیز سائننگ گائیڈ](../../../docs/Release-signing.md) استعمال کر
سکتے ہیں۔

### iPhone Companion

[Xcode میں Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) کھولیں۔
سمولیٹر ٹیسٹ اور بغیر سائن عام iOS بلڈ کے لیے
[iPhone Companion گائیڈ](../../../Phone/README.md) فالو کریں۔ حقیقی iPhone پر
انسٹال، سائننگ اور نجی ڈیوائس پیئرنگ الگ مالک کی منظور کردہ قدم ہیں۔

## ورک اسپیس

ڈیزائن حوالوں اور مصنوعی انٹرفیس پریویوز کے لیے
[نیٹیو ڈیسک ٹاپ خصوصیات اور ریلیز ریویو](../../../docs/Desktop-product-research.md)
دیکھیں، اور نئی نیٹیو اسکرین شاٹس اور تصدیقی دائرے کے لیے
[انٹیگریٹڈ پروڈکٹ اسپرنٹ](../../../docs/Sustained-product-sprint.md) دیکھیں۔

| خصوصیت | آپ کیا کر سکتے ہیں |
| --- | --- |
| Chat | جوابات اسٹریم کریں، عین مقامی context منتخب کریں، محفوظ شدہ گفتگو کے کسی مرحلے سے نئی شاخ شروع کریں، پیغامات کو bookmark کریں، کی بورڈ سے چیٹس بدلیں، read-only حوالہ جاتی ونڈوز کھولیں، drafts بحال کریں، اور Sections کے اندر Projects کو گروپ کریں۔ |
| Chip | چیٹ، کوچنگ، کوئز اور brainstorm modes والا ذاتی اسسٹنٹ۔ محفوظ تھریڈز پرووائیڈر کے حساب سے الگ رہتے ہیں۔ |
| MiniChips | مخصوص ناموں والے ساتھیوں کے ساتھ مشترکہ رومز یا براہِ راست پیغامات میں کام کریں۔ ترتیب سے الگ الگ جائزہ لیں، یا مطابقت رکھنے والے مقامی API پر واضح طور پر محدود متوازی بیچ استعمال کریں، پھر ہر شریک کی شراکت سے منسوب ٹاسک رپورٹس تیار کر کے محفوظ کریں۔ |
| Code | انڈیکس شدہ فائلز/symbols میں تلاش کریں، مقامی Git commits اور درست diffs دیکھیں، کئی فائلوں پر مشتمل، واضح طور پر جائزہ لیا گیا سورس پلان بنائیں، Guided coding task سیٹ اپ بحال کریں، ایڈٹس کا پریویو لیں، اور مخصوص نام والی جانچ کی رنز کو اصل exit status اور واقعی چلائے گئے ٹیسٹ کے شواہد کے ساتھ منظور کریں۔ |
| Code Review | مقامی اور GitHub pull-request diffs دیکھیں، ورژنز کا موازنہ کریں، line-level نوٹس لکھیں، اور مقامی ماڈل سے ریویو مانگیں۔ |
| Artifacts | سورس/پریویو تقسیم شدہ نیٹیو ایڈٹنگ، مقامی Find اور outline، جائزہ لی گئی منتخب متن کی تصحیحات، پروجیکٹ/ٹیگ فلٹرز اور متعلقہ Artifacts کے لنکس، سورس سے مدد شدہ memos اور citation ریویو، checklist پیش رفت، محدود Markdown/CSV جدول ایڈٹنگ، version history اور متن، print-style PDF، ایک Artifact کا قابلِ حمل ایکسپورٹ، یا جانچ شدہ multi-Artifact پیکٹس۔ |
| Schedule | مقامی sources، time zones اور quiet hours کے ساتھ جائزہ لی گئی ذاتی routines بنائیں، inbox دیکھیں، اختیاری طور پر خودکار رنز روکیں یا عام macOS نتیجہ notifications فعال کریں۔ |
| Activity | ایک مقامی صفحے سے زیرِ نظر ریویو، task، نتیجہ اور حالیہ مقامی receipt منزلیں کھولیں، یا منتخب digest کو copy، Artifact یا Chip draft کے لیے جائزہ لیں۔ |
| Device Link | Mac یا iPhone کو واضح طور پر جوڑیں، لائیو activity اور پیش کردہ درست diffs دیکھیں، drafts کا موازنہ کریں، مکمل محفوظ متن واضح طور پر شیئر کریں، اور محدود memory-only cached reads استعمال کریں۔ Coding Monitor، مکمل read-only اور control grants الگ ہیں۔ |
| Menu bar، Scratchpad اور Desktop Chip | ورک اسپیس شارٹ کٹس کھولیں، ماڈل کی حالت، مقامی استعمال اور redacted زیرِ نظر activity دیکھیں، منتخب Scratchpad متن ایڈٹ کریں، اختیاری طور پر on-device dictate کریں اور floating companion استعمال کریں۔ |
| Stats | اصل requests، جب دستیاب ہوں تو پرووائیڈر کی رپورٹ شدہ input/output tokens، ہر route کا استعمال، گزشتہ 24 گھنٹوں اور 7 دن کے مجموعے، اور اگلی درخواست کے دستیاب وقت کے ساتھ اختیاری ایپ سطح کی حد۔ |
| Storage اور backups | مختلف زمروں میں استعمال ہونے والی اسٹوریج کی پیمائش کریں، شرائط پر پوری اترنے والی پرانی read results یا intermediate Artifact versions کی صفائی کا پریویو لیں، اور مقامی لائبریری کا backup لیں یا بحال کریں۔ خودکار حذف نہیں۔ |

**روزمرہ شارٹ کٹس:** `⌘N` چیٹ شروع کرتا ہے، `⌘F` موجودہ گفتگو میں متن
تلاش کرتا ہے، `⌘G` اور `⇧⌘G` میچز کے درمیان لے جاتے ہیں، `⌘K` کمانڈز کھولتا
ہے، `⌥⌘J` چیٹس بدلتا ہے، اور `⌥⌘F` محفوظ مقامی ورک اسپیس میں چیٹس،
Artifacts، موجودہ پرووائیڈر کی Chip گفتگوؤں، MiniChips رومز اور schedule میں
تلاش کرتا ہے۔ حوالہ ڈالنے سے پہلے متن، مقامی طور پر اخذ کردہ PDF ٹیکسٹ یا آلے پر تصویر کے OCR کا پریویو دیکھنے کے لیے فائل بٹن یا `@file` استعمال کریں۔ صرف
جائزہ لیا گیا متن داخل کیا جاتا ہے؛ اصل دستاویز/تصویر کبھی ضمنی طور پر اپلوڈ نہیں
ہوتی۔ key-based کلاؤڈ routes الگ طور پر درست image preview اور one-use upload
ریویو دیتی ہیں۔ binaries نارملائز ہوتے ہیں اور چیٹ history میں محفوظ نہیں
رہتے۔ جائزہ لیے گئے حوالہ جات یا ساتھیوں کے انتخاب کے لیے `@` اور actions یا
prompt ٹیمپلیٹس کے لیے `/` استعمال کریں۔ چیٹ یا MiniChips میں **Saved prompts**
(bookmark آئیکن) کھولیں تاکہ اپنے fill-in workflows بنائیں اور دوبارہ استعمال
کریں، بھرا ہوا متن دیکھیں اور بھیجے بغیر اسے ڈالیں۔ پروجیکٹ چیٹ میں نوٹ آئیکن
ہر پروجیکٹ کا الگ مختصر تعارف (brief) کھولتا ہے؛ context ریویو بٹن سے اسی مخصوص ورژن کو واضح طور پر
ایک مقامی جواب میں شامل کریں۔ کلاؤڈ ریویو کے لیے الگ سے غیر چیک شدہ brief
کنٹرول ہوتا ہے۔ عام یا منسلک ڈیوائس سے بھیجے گئے پیغامات میں یہ خودکار طور پر شامل نہیں ہوتا۔

اختیاری ٹولز منتخب کریں اور **Settings → Sidebar** یا
**More → Customize sidebar** میں ترتیب دیں۔ عام More menu میں صرف چھپے
ٹولز اور customisation ایکشن ہوتے ہیں۔

`⌘,` سے Settings کھولیں۔ **General** آپ کی پسندیدہ send shortcut، اختیاری
default reply ہدایات، متن کا سائز، پڑھنے کی چوڑائی، لانچ رویہ اور لائیو جواب
کی پیروی محفوظ کرتا ہے۔ **Local models** میں صرف loopback سرورز کا واضح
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
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="پورے جسم والا Plush Chip بارہ مختلف سرگرمی کی حالتوں میں" />
  <br /><sub>نیٹیو رینڈرر سے Plush Chip کی activity حالتیں۔</sub>
</p>

سائیڈبار میں **Sections → Projects → چیٹس** منظم کریں۔ ایک section بنائیں، پھر
اس میں projects بنائیں یا منتقل کریں؛ بغیر section والے projects Sections
علاقے کے اندر رہتے ہیں۔ علیحدہ چیٹس براہِ راست کسی section کے ہو سکتے ہیں۔
pinned یا archived چیٹس کو ڈسپلے میں ترجیح ہوتی ہے۔ section ہٹانا اس کے
projects، گفتگوؤں، drafts، فولڈر لنکس یا permission policy کو کبھی حذف نہیں
کرتا۔

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats کی مثال requests گنتی، tokens اور اختیاری rolling usage limit" />
  <br /><sub>ڈارک موڈ میں Stats، مصنوعی مثال استعمال کے ساتھ۔</sub>
</p>

Stats میں ریکارڈ شدہ کوششوں اور مکمل نتائج کا قابلِ رسائی rolling activity چارٹ
ہوتا ہے، کسی قیاس کردہ پرووائیڈر کے کوٹے کے بجائے۔

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="نیٹیو rolling usage activity چارٹ جو مکمل اور دیگر ریکارڈ شدہ کوششیں دکھاتا ہے" />
  <br /><sub>اصل نیٹیو usage activity، مصنوعی ریکارڈ شدہ کوششوں کے ساتھ۔</sub>
</p>

**Data &amp; backup → Optimize library storage** اہل پرانی scheduled results
اور intermediate artifact revisions کا پریویو دیتا ہے۔ ہر category کی الگ
تصدیق ہوتی ہے؛ موجودہ چیٹس، artifacts، پروجیکٹ فائلز، credentials اور دوسری جگہوں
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
  <br /><sub>ورک اسپیس تلاش نجی طور پر چلتی ہے اور کسی ماڈل کو درخواست نہیں بھیجتی۔</sub>
</p>

**Chip ذاتی نوٹس:** منتخب پرووائیڈر کے لیے اختیاری، مالک کی لکھی ہوئی مقامی
ترجیحات۔ نوٹس کا جائزہ لیں یا ترمیم کریں اور انہیں واضح طور پر اگلے ایک Mac جواب
میں شامل کریں؛ نہ خودکار memory mining، نہ cross-provider شیئرنگ، نہ
remote-device grant۔

### MiniChips میں Team review

MiniChips روم میں **Team review** استعمال کریں تاکہ کئی آزاد شریک کار، اور
اختیاری طور پر الگ حتمی synthesizer منتخب کریں۔ ہر ایک کو وہی brief ملتا ہے،
رپورٹس سے متاثر ہوئے بغیر؛ پھر synthesizer مکمل شراکتوں کو ملاتا ہے
اور اختلاف یا باقی تصدیق کی نشاندہی کرتا ہے۔ بھیجنے سے پہلے وصول کنندگان کا
پلان دیکھیں، نامکمل کام روکیں یا دوبارہ شروع کریں، اور Artifacts میں منسوب
task رپورٹ محفوظ کریں۔ مقامی HTTP routes ایک وقت میں دو یا تین آزاد requests
واضح طور پر چلا سکتی ہیں؛ متعلقہ سرور انہیں قطار میں ڈال سکتا ہے۔ Apple
Intelligence ترتیب سے چلتا ہے۔ جزوی بیچ کبھی خودکار طور پر دوبارہ نہیں چلتا
یا نامکمل رپورٹس کا مجموعہ نہیں بناتا۔ دوبارہ کوشش اصل متوازی route اور پروفائل
کی تصدیق کرتی ہے۔

عام ترتیبی handoffs اور نجی ساتھی گفتگوؤں دستیاب رہتے ہیں۔ منظم ٹیم ریویوز
کے لیے دوبارہ کوشش گفتگو کے اصل مرحلوں کے پروفائلز اور ماڈلز محفوظ کرتی ہے۔ اگر کسی نامکمل
ساتھی کی ذمہ داری، ہدایات یا منتخب شدہ حقیقی ماڈل بدل گئی ہو تو وہ انتخاب بحال کریں یا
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
جائزہ لیں، پھر **Review guided repair** منتخب کریں۔ اگر ہر صفحے پر پانچ ریکارڈ ہوں تو گیارہ ریکارڈز کے لیے تین صفحات ضروری ہیں۔
پہلی جانچ (baseline) دیکھیں کہ اصل کوڈ کہاں ایک صفحہ کم شمار کرتا ہے۔

اپنے قابلِ اعتماد فولڈر کے لیے **More → Code → Guided coding task** کھولیں۔

1. پروجیکٹ، متعلقہ موجودہ فائلز اور مخصوص نام کی معاونت رکھنے والی جانچ منتخب کریں۔
2. درست command دیکھیں اور ایک baseline run منظور کریں۔
3. تبدیلیوں کا مسودہ تیار کریں یا مقامی ماڈل کو صرف ان سورس snapshots، جن کا آپ نے جائزہ لیا ہو، اور حقیقی ٹیسٹ آؤٹ پٹ کے اقتباس کو استعمال کر کے متبادل تجویز کرنے دیں۔
4. ہر diff کا جائزہ لیں۔ اہل Python تجاویز کے لیے **Test a copy…** آپ کو لکھنے
   سے پہلے bundled محدود ورکر میں ایک محفوظ unittest چلانے دیتا ہے۔ آپ ایڈیٹر
   پر واپس جا سکتے ہیں یا واضح طور پر ایڈٹ لاگو کر سکتے ہیں۔
5. تصدیقی run الگ سے منظور کریں۔ اصل exit status اور دیکھیں کہ runner نے واقعی چلائے گئے ٹیسٹ رپورٹ کیے ہیں یا نہیں، دیکھیں۔ اگر کوئی مماثل ٹیسٹ نہ چلا ہو، یا آؤٹ پٹ میں تعداد کی تصدیق نہ ہوئی ہو، تو یہ مخصوص جانچ تصدیق شدہ نہیں سمجھی جاتی۔ اور اگر ناکام ہو تو جہاں ثبوت اس کی حمایت
   کریں، مالک کے کنٹرول میں تین تک repair راؤنڈز دستیاب ہیں۔

**Save checkpoint… → Minimal JSON** فائل گنتی اور مشاہدہ کیے گئے نتائج ریکارڈ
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
task کسی واضح طور پر جائزہ لیے گئے نام والے ٹیسٹ یا اہل isolated Python مشاہدے کی
درخواست repair پیش کرنے سے پہلے کر سکتا ہے۔

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="نیٹیو Chipmunk Code ورک اسپیس، guided task، فائل tabs، syntax-رنگ شدہ سورس اور واضح ریویو کنٹرولز کے ساتھ" />
  <br /><sub>اصل نیٹیو Code ورک اسپیس، وقتی مصنوعی سورس کے ساتھ لی گئی۔</sub>
</p>

Code میں یہ بھی شامل ہے کہ موجودہ پروجیکٹ فولڈر کے تحت ایک جائزہ لی گئی
سورس/متن فائل کا محض ایک نئی فائل کی تخلیق، شناخت شدہ diagnostics navigation، اور journal
سے مدد شدہ multi-file recovery/undo، جہاں محفوظ فائل versions اب بھی مطابقت
رکھتے ہوں۔

ایڈٹ journal عین اسی ورژن کی بازیابی اور محفوظ ایڈٹس کے undo کی سہولت دیتا ہے۔
Guided task recovery جائزہ لی گئی goal/path/runner سیٹ اپ، محدود receipts اور
فائل fingerprintز محفوظ کرتی ہے؛ سیٹ اپ بحال کرنے کے لیے پھر تازہ سورس ریویو
اور baseline درکار ہوتا ہے۔ کوئی پچھلی منظوری دوبارہ استعمال نہیں ہوتی۔
**Plan** صرف جائزہ لیے گئے ریلیز کینڈیڈیٹس مانگتا ہے، واضح سورس preview کے ساتھ۔
**Git history** read-only مقامی commit/branch موازنے اور محدود، سورس شامل کیے بغیر نقل کرنے کے قابل محدود خلاصے دیتی ہے؛ **Working changes** الگ طور پر جائزہ لی گئی index-only unstage
اور درست محفوظ undo کی سہولت دیتا ہے، بغیر ڈسک فائلز بدلائے۔
**Project Search** درست-version متن/symbol navigation دیتا ہے۔

کچھ بھی صرف اسی لیے لاگو یا دوبارہ نہیں چلتا کہ ماڈل نے تجویز کیا۔ check
runner تعاون یافتہ command presets استعمال کرتا ہے، ماڈل کی بنائی arbitrary
shell commands نہیں۔ پروجیکٹ scripts آپ کے اکاؤنٹ کی اجازتوں کے ساتھ چلتی
ہیں؛ checks صرف قابلِ اعتماد پروجیکٹس میں چلائیں۔ تبدیلیاں اور ٹیسٹ نتائج خود
دیکھیں۔

Gradle اور Maven checks کے لیے مطابقت رکھنے والا مقامی JDK اور قابلِ عمل runner یا
تعاون یافتہ پروجیکٹ wrapper درکار ہوتا ہے۔ Rust اور Go checks آف لائن
dependency سیٹنگز استعمال کرتے ہیں؛ pytest کے لیے انسٹال شدہ runner اور واضح
root کنفیگریشن درکار ہے۔ .NET VSTest اور build-only presets کے لیے جڑ میں واضح
manifest فائل اور پہلے بحال شدہ dependencies درکار ہوتی ہیں۔ آف لائن flags
نیٹ ورک sandbox نہیں؛ بلڈ کوڈ اور wrapper bootstrap Mac اکاؤنٹ کی اجازتیں
برقرار رکھتے ہیں۔

[حقیقی task کوڈنگ گائیڈ](../../../docs/Coding-real-task-guide.md) ·
[موجودہ roadmap اور benchmark پلان](../../../docs/ROADMAP-delivery-audit.md) ·
[قابلِ اعادہ کوڈنگ موازنہ فکسچرز](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

موجودہ implementation Code میں **Subagents** جوڑتا ہے، تاکہ واضح طور پر
منتخب شدہ سورس snapshots (چھ فائلوں تک، 48 KB) کا guided ریویو ہو۔ دو سے چھ
مختلف ریویور ذمہ داریاں منتخب کریں، سورس اور تجویز کردہ call گنتی دیکھیں، پھر
محدود ریویو منظور کریں۔ ہر ذمہ داری کو آزاد context ملتا ہے۔ Apple Intelligence
ترتیب سے چلتا ہے؛ مطابقت رکھنے والے مقامی HTTP route پر دو یا تین شریک کار والی wave واضح
طور پر منتخب کریں۔ سرور requests قطار میں ڈال سکتا ہے۔ اختیاری نتائج کا جامع خلاصہ صرف
اس وقت بنتا ہے جب تمام مطلوبہ شریک کار کامیاب ہوں۔ ریویو روکیں یا اس کا شریک کاروں کی شناخت کے ساتھ نتیجہ Artifacts میں محفوظ کریں۔ 24 تک scoped reports مکمل اور درمیان میں روکی گئی حالتوں کے
ساتھ مقامی طور پر checkpoint ہوتی ہیں، inspect/rename/delete اور واضح Artifact
ایکسپورٹ کے ساتھ، کبھی خودکار replay نہیں۔ Subagents ٹیسٹ نہیں چلاتے، فائلز
ایڈٹ نہیں کرتے، tools کو call نہیں کرتے، پیغام نہیں بھیجتے اور بیرونی writes نہیں
کرتے۔ مقامی fixture ٹیسٹس اور اصل Apple on-device ریویور/synthesis task نے آزاد
calls اور artifact handoff کی تصدیق کی۔ ماڈل کی پیش کردہ معلومات کو پھر بھی انسانی تصدیق
کی محتاج ہیں۔ متوازی ریویوز الگ اسٹریمز اور قائم جزوی checkpoints دیتے ہیں،
خودکار retry یا رفتار کی ضمانت نہیں۔ یہ خودکار کوڈنگ نہیں اور OpenCode/Grok
برابری کا ثبوت نہیں۔

## ماڈل کے انتخاب

| ماڈل کا ذریعہ | سیٹ اپ | inference کہاں چلتی ہے |
| --- | --- | --- |
| Apple Intelligence | جب دستیاب ہو تو ماڈل منتخب کرنے والے مینو میں Apple Intelligence منتخب کریں۔ | Mac پر Apple کا on-device سسٹم ماڈل |
| مطابقت رکھنے والے مقامی ماڈلز | loopback پر OpenAI-compatible سرور جوڑیں (مثلاً oMLX، Ollama یا LM Studio) اور ماڈل منتخب کریں۔ | آپ کا منتخب مقامی سرور |
| OpenAI / Anthropic / Gemini / Grok API | اپنی API key دیں اور ہر تجویز کردہ کلاؤڈ request کا جائزہ لیں۔ اختیاری طور پر اس Mac پر Keychain میں key یاد رکھیں؛ واضح طور پر دوبارہ کنیکٹ کریں۔ | منتخب بیرونی پرووائیڈر؛ charges لاگو ہو سکتی ہیں |

Chipmunk کے لیے مقامی oMLX/Qwen اور Apple on-device ورک فلووز تصدیق شدہ ہیں۔
سرور، ماڈل اور ٹول کی مطابقت منتخب رن ٹائم پر منحصر ہے؛ یہ جدول یہ نہیں کہتا
کہ ہر ماڈل یا کنفیگریشن مطلوبہ معیار پر پوری اترتی ہے۔ کلاؤڈ requests اختیاری ہیں، اور
مقامی inference سے ادا شدہ route پر خودکار سوئچ نہیں۔ اختیاری Gemini اور Grok
متن routes اور فی-پرووائیڈر یاد شدہ key ورک فلو مصنوعی مقامی transports سے
تصدیق شدہ ہیں، لائیو ادا شدہ اکاؤنٹس سے نہیں۔ چیٹ سبسکرپشنز خودکار طور پر API
رسائی نہیں دیتیں۔

**Apple on-device استعمال:** Apple
[فی-request inference charge نہ ہونے](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)
کی دستاویز کرتی ہے، مقامی ماڈل کے لیے، اور ایپ سامنے کھلی ہو تو پیغامات کی کوئی مقررہ شائع شدہ حد نہیں۔ [سسٹم حالات کام پر rate limit لگا سکتے ہیں](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977)۔
Chipmunk کے built-in Apple route کے لیے الگ API key درکار نہیں۔ اس کے لیے
macOS 26 یا اس سے نیا ورژن، اہل Mac، فعال Apple Intelligence اور اس کی language assets
تیار ہونا ضروری ہے۔ context کا سائز، زبان کی معاونت، ماڈل کی دستیابی، سسٹم
وسائل اور concurrency پھر بھی حدود لگاتے ہیں۔ یہ لامحدود context یا غیر
منقطع generation کی ضمانت نہیں، اور Chipmunk اس خصوصیت کے لیے Apple کا
Private Cloud Compute route استعمال نہیں کرتا۔

[ماڈل سیٹ اپ، credentials اور billing تفصیلات](../../../docs/User-guide.md#model-choices)

Chipmunk کی ریکارڈ کردہ گنتی، اصل token استعمال (جب پرووائیڈر رپورٹ کرے) اور
rolling request limit دیکھنے کے لیے **More → Stats** (یا `/stats`) کھولیں۔
نامعلوم پرووائیڈر کوٹے یا allowance کی تجدید کے وقت نامعلوم رہتے ہیں؛ ایپ کی حد
بدلنے سے بیرونی سبسکرپشن، بل یا پرووائیڈر limit نہیں بدلتی۔

## Plugins

ایکسٹینشنز واضح پروجیکٹ grants اور سروس کنکشنز استعمال کرتے ہیں۔ جائزہ لی
گئی writes کی اجازت searches سے الگ ہے اور یہ one-use فیصلے ہیں۔

| انٹیگریشن | دستیاب ورک فلووز |
| --- | --- |
| GitHub | issues/PRs میں تلاش اور diffs کا ریویو؛ منظوری شدہ GitHub CLI کنکشن کے ذریعے جائزہ لی گئی issue creation اور issue/PR تبصرے۔ |
| Gmail | تھریڈز میں تلاش؛ drafts کا ریویو اور creation، یا منظور شدہ دستی token سے ایک وصول کنندہ والا ای میل واضح طور پر تصدیق کریں۔ |
| Slack | اجازت یافتہ پیغامات میں تلاش؛ ایک الگ پیغام کا ریویو اور ایسی موجودہ غیر مشترکہ channel میں post کرنا جس میں آپ رکن ہیں۔ |
| Linear | issues میں تلاش؛ منظور شدہ ٹیم میں issue کا ریویو اور creation۔ |
| Sentry | تنظیم کی غلطیوں میں تلاش؛ منسلک تنظیم میں issue تبصرے کا ریویو اور add کرنا۔ |
| Context7 | لائبریری documentation اور مثالیں دیکھیں۔ |
| Brave Search | ویب نتائج کے لنکس اور snippets لیں۔ |

اکاؤنٹ سیٹ کرنے سے پہلے
[سروس جدول اور کنکشن گائیڈ](../../../docs/User-guide.md#plugins) پڑھیں۔ ہر
write کے لیے واضح پروجیکٹ کی سطح پر grant، پرووائیڈر اجازتوں والا موجودہ مالک کا پہلے سے فراہم کردہ token (یا منظور شدہ GitHub CLI لاگ اِن)، اور درست one-time منظوری
درکار ہوتی ہے۔ Chipmunk خودکار طور پر وسیع تر اجازتیں نہیں مانگتا۔ صرف
تلاش والے کنکشنز read-only رہتے ہیں؛ Brave اور Context7 میں write ایکشن نہیں۔
Bulk sends، Slack DMs/shared-channel posts، arbitrary API mutations، PR ریویو
submission اور دیگر غیر دستاویز شدہ writes تعاون یافتہ نہیں۔ لائیو
پرووائیڈر-اکاؤنٹ مطلوبہ جانچ و توثیق الگ رہتی ہے۔

الگ نیٹیو **Plugins → On this Mac · Calendar & Reminders** اڈاپٹر واضح OS
تفویض، محدود مقامی ایجنڈا ریویو اور ہر نئے event یا reminder کی الگ منظوری کے بعد تخلیق کی سہولت دیتا ہے۔ یہ موجودہ اندراجات کو ایڈٹ/ڈیلیٹ نہیں
کرتا اور دعوتیں نہیں بناتا۔ منتخب کیلنڈر اکاؤنٹس بیرونی طور پر sync ہو سکتے
ہیں؛ OS کی اجازت اور لائیو اکاؤنٹ رویہ پھر بھی مطلوبہ جانچ و توثیق کی محتاج ہے۔
[نیٹیو ایجنڈا گائیڈ](../../../docs/User-guide.md#native-calendar-and-reminders)
دیکھیں۔

اپنی ایکسٹینشنز کے لیے **Plugins → Manage custom plugins…** کھولیں تاکہ مقامی
loopback HTTP MCP سرور رجسٹر کریں، اس کے اعلان کردہ tools دریافت کریں، مکمل
descriptor اور درست JSON arguments دیکھیں، اور ایک call واضح طور پر منظور
کریں۔ مقامی پروٹوکول path ایک وقتی echo سرور کے ساتھ ساتھ fixture ٹیسٹس سے
تصدیق شدہ ہے۔ یہ عام remote connector یا خودکار tool runner نہیں؛ custom
سرورز ان کے مالک شروع کریں، اور ان کے اپنے ایکشنز دوسری فائلز یا نیٹ ورک تک
پہنچ سکتے ہیں۔ کوئی arbitrary headers نہ، کوئی خودکار tool calls۔

## ڈیٹا، پرائیویسی اور اجازتیں

- مقامی routes آپ کا منتخب میزبان اور مقامی لائبریری استعمال کرتی ہیں۔ کلاؤڈ
  requests اور plugin searches واضح طور پر بتاتے ہیں کہ درخواست کہاں بھیجی جا رہی ہے۔
- پروجیکٹ فولڈر جوڑنا ماڈل کی بلامحدود رسائی نہیں دیتا۔ بھیجنے سے پہلے فائل
  مواد یا منتخب excerpts کا جائزہ لیں۔
- Device Link مقامی طور پر جڑتا ہے؛ کسی ریموٹ رسائی کے لیے آپ کا اپنا نجی
  کنکشن، مطابقت رکھنے والا fingerprint اور واضح ڈیوائس grant درکار ہے۔
- Scheduled کام صرف اُس وقت چلتا ہے جب Chipmunk کھلا ہو اور اُس کا Mac
  دستیاب ہو۔
- ماڈل کی آؤٹ پٹ اور tool results کو authorization یا مکمل ایکشن کے ثبوت کی
  طرح نہیں لیا جاتا۔

### لائبرریز کے درمیان artifact لے جانا (مطلوبہ جانچ و توثیق باقی)

کسی artifact کے options مینو سے **Export portable artifact…** استعمال کریں۔
موجودہ عنوان، قسم اور متن ایکسپورٹ کریں؛ اختیاری طور پر محفوظ versions یا کاپی
شدہ سورس ثبوت شامل کریں۔ الگ `.chipartifact` کاپی encrypt نہیں ہوتی، اس لیے
منتخب فیلڈز اور منزل دیکھیں۔ Artifacts میں **Transfer → Import portable
artifact…** منتخب کریں، پریویو دیکھیں اور اسے ایک نئے، کسی پروجیکٹ سے غیر منسلک artifact کے طور پر import کریں۔ موجودہ artifacts کبھی overwrite نہیں ہوتے، اور کاپی میں
پروجیکٹ رسائی، pins، مقامی identities یا پرووائیڈر credentials شامل نہیں
ہوتے۔ عام ایڈیٹرز کے لیے plain-text ایکسپورٹ دستیاب رہتا ہے۔

متعلقہ دستاویزی مجموعے کے لیے **Transfer → Export artifact packet…** منتخب
کریں اور واضح طور پر 2 سے 20 artifacts چیک کریں۔ موجودہ متن دیکھیں اور
اختیاری طور پر محفوظ versions، کاپی شدہ سورس نوٹس اور چیک شدہ دستاویزات کے
درمیان تعلقات شامل کریں؛ تینوں اضافی آپشنز پہلے سے مقررہ طرزِ عمل کے تحت بند ہیں۔ غیر مرموز
`.chippacket` (16 MB حد) میں اصل مقامی IDs، ٹیگز، pins، پروجیکٹ grants یا
credentials نہیں ہوتے۔ **Transfer → Import artifact packet…** manifest کا
پریویو دیتا ہے اور ایک ہی transaction میں نئے، کسی پروجیکٹ سے غیر منسلک artifacts، revisions اور سورس کی تمام نئی شناختیں بناتا ہے۔ صرف شامل شدہ تعلقات ان نئی کاپیز کے
درمیان remap ہوتے ہیں۔ یہ ورک فلووز حتمی مشترکہ ریلیز کینڈیڈیٹ کی مطلوبہ جانچ و توثیق کے
انتظار میں ہیں۔

### لائبریری کا backup اور بحالی

**Settings → Data & backup → Back up** سے غیر مرموز `.chipbackup` فائل
ایکسپورٹ کریں۔ اسے الگ لائبریری میں بحال کریں؛ لانچ پر لائبریری منتخب کریں، اور
فعال کرنے سے پہلے روکی گئی بحال شدہ schedules دیکھیں۔ backup فائلز نجی رکھیں
اور انہیں عام bug-report منسلکات کی طرح شیئر نہ کریں۔
[بیک اپ، بحالی اور ریکوری کی ہدایات](../../../docs/User-guide.md#back-up-and-restore-a-library)۔

## پروجیکٹ کی حالت

Chipmunk آزاد طور پر تیار شدہ ہے اور فی الحال مقامی Mac ریلیز کینڈیڈیٹ کے طور پر
جانچ کے معیار پر پورا اترتا ہے۔ implementation میں نیٹیو Swift اجزاء اور محفوظ اصل Node/web پروٹو ٹائپ
شامل ہیں۔ ترقی کے تازہ ترین مرحلے میں اصل مقامی کوڈنگ فکسچرز اصل test output
اور محدود repair ورک فلو کے ساتھ ہیں۔ کسی پروڈکٹ برتری یا ہر نظام کے ساتھ مطابقت کے
دعویے کا اشارہ نہیں۔

- [1.0.0 پریویو ریلیز نوٹس](../../../docs/Release-notes-1.0.0.md)
- [پیش رفت اور تصدیق کا ریکارڈ](../../../V1_PROGRESS.md)
- [موجودہ دائرہ اور باقی مطلوبہ جانچ و توثیق](../../../docs/Mac-roadmap-status.md)
- [Roadmap ڈیلیوری آڈٹ اور مقابلہ کاری benchmark پلان](../../../docs/ROADMAP-delivery-audit.md)
- [Mac ریلیز اور رول بیک گائیڈ](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Single-item Mac Link](../../../docs/Mac-Link.md)
- [اصل Node پروٹو ٹائپ ٹیسٹنگ نوٹس](../../../docs/User-guide.md#original-nodeweb-prototype)

حقیقی ڈیوائس انٹرآپریبلٹی، لائیو پرووائیڈر/اکاؤنٹ چیکس، accessibility اور وسیع
تر تقسیم ابھی کھلی مطلوبہ جانچ و توثیق کے قدم ہیں۔ قابلِ اعادہ نتائج کے لیے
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

## ترقی کا کریڈٹ

Chipmunk میں Claude Code کی شراکتیں میرے مقامی طور پر ہوسٹ شدہ AI ماڈلز سے کی
جاتی ہیں۔ Claude Code وہ ٹول ہے جو اُن ماڈلز کے ساتھ کام کے لیے استعمال ہوتا
ہے۔

پروڈکٹ کی سمت Donghui Kim طے کرتے ہیں۔ AI کی شراکت کے لیے co-author credit صرف اسی وقت دیا جاتا ہے
جب Donghui واضح طور پر اس کی درخواست کریں۔ co-author credit
پہلے سے مقررہ طرزِ عمل کے تحت شامل نہیں ہوتا۔ ڈیولپمنٹ اور تصدیق کی تفصیلات
[پروگریس لاگ](../../../V1_PROGRESS.md) میں درج ہیں۔

## لائسنس

[MIT](../../../LICENSE)

<sub>یہ ترجمہ انگریزی ماخذ commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> سے لیا گیا ہے؛ انگریزی دستاویزات بنیادی حوالہ (canonical) ہیں۔ براہِ کرم کسی اردو مادری زبان رکھنے والے فرد سے بھی اس ترجمے کا جائزہ لیں۔</sub>
