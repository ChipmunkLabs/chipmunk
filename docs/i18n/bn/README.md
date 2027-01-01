<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Chipmunk অ্যাপের আইকন" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>আপনার মডেল। আপনার ওয়ার্কস্পেস। আপনার সিদ্ধান্ত।</strong></p>

<p align="center">macOS-এর জন্য একটি local-first AI workspace, যার iPhone companion বিকশিত হচ্ছে।</p>

<p align="center">
  <a href="#কুইক-স্টার্ট">কুইক স্টার্ট</a> ·
  <a href="#ওয়ার্কস্পেস">ফিচার</a> ·
  <a href="#মডেল-পছন্দ">মডেল</a> ·
  <a href="../../../docs/User-guide.md">ইউজার গাইড</a> ·
  <a href="#প্রকল্পের-অবস্থা">প্রকল্পের অবস্থা</a> ·
  <a href="CONTRIBUTING.md">অবদান</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">সূচি</a></p>

Chipmunk প্রতিদিনের কথোপকথন, personal assistant, documents এবং approval-first
coding কে একই native অ্যাপে একসাথে আনে। নিজের Mac-এ একটি মডেল ব্যবহার করুন,
নিজের কাজ locally গুছিয়ে রাখুন, আর host পাওয়া গেলে paired device থেকে কাজ
চালিয়ে যান। কোন files, accounts এবং operations assistant দেখতে পাবে, সেটি আপনি
ঠিক করেন।

> **Development status:** macOS 1.0.0 (100) GitHub-এ New Year Preview হিসেবে
> পাওয়া যাচ্ছে, বিশ্বস্ত-প্রকল্প ও owner-operated মূল্যায়নের জন্য। এটি
> customer-qualified বা notarized production release নয়। iPhone companion-এর
> simulator ও unsigned-build verification আছে; installation ও real-device
> pairing-এর qualification এখনো বাকি।

## কুইক স্টার্ট

### macOS

আগেই build করা Mac অ্যাপ আছে? খুলে ফেলুন। নতুন eligible profile পাওয়া গেলে
Apple-এর ফ্রি on-device মডেল নিজেই বেছে নেয় — কোনো server, API key, account বা
cloud fallback ছাড়াই। না পেলে Chipmunk কারণটি বলে এবং সরাসরি local-server setup
দেয়; মডেল ছাড়াও chats, artifacts ও project files দেখা চালু থাকে।

source থেকে build করতে full Xcode select করা লাগে, আর পরীক্ষা করা local
package-এর জন্য একটি Apple silicon Mac লাগে। অ্যাপের ন্যূনতম macOS deployment
target 13.0; আলাদা features-এর নিজস্ব OS, hardware বা connection শর্ত আছে।

repository root থেকে:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

optimized local candidate build ও verify করতে (সহ ঐচ্ছিক, আলাদাভাবে restricted
Python worker):

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

local startup diagnostic একটি disposable profile খুলে synthetic loopback stream-এ
চলে, যার মধ্যে saved history ও reported token আছে। এটি কোনো মডেল বা আসল provider
account জিজ্ঞেস করে না। opt-in native layout ও local toolchain fixtures-এর জন্য
`bash Tools/qualify-local.sh --help` ব্যবহার করুন।

pinned Python runtime আনে স্পষ্ট build step, অ্যাপ ব্যবহারের সময় নয়। bundled
candidate-এ isolated checks-এর জন্য Python ইনস্টল করা লাগে না। সাধারণ অ্যাপও সেই
ঐচ্ছিক cache ছাড়াই build হয়।

disposable library দিয়ে শুরু করুন (আগে চল থাকা কোনো Chipmunk process বন্ধ
করুন):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode অ্যাপের ডেটা আলাদা রাখে; এটি OS sandbox **নয়**। ঐচ্ছিক
[isolated Python check](../../../docs/Isolated-Python.md) একটি আলাদা
App Sandbox-restricted worker, যা কেবল সেই build-এই থাকে যে bundle করা verified
runtime বহন করে। এটি একটি disposable copy-তে ঠিক স্পষ্টভাবে রিভিউ করা একটি
synchronous unittest চালায়। আসল project-এ কখনো লেখে না এবং সাধারণ trusted
check-এ ফিরে যায় না। বাকি project run-এ স্বাভাবিক Mac permission থাকে।

installation, rollback ও সমর্থিত systems-এর জন্য
[Mac release guide](../../../docs/Mac-release.md) পড়ুন। সার্বজনীন preview আসে
ZIP হিসেবে, সঙ্গে মিল থাকা checksum — কোনো notarized installer নয়।

### GitHub রিলিজ ইনস্টল করা

বর্তমান preview-এর ZIP ও তার মিল থাকা SHA-256 checksum
[official GitHub Releases page](https://github.com/ChipmunkLabs/chipmunk/releases)
থেকে নামান। পরীক্ষিত Mac package হলো Apple silicon (arm64); macOS 13.0 তার
deployment target; এটি নিশ্চয়তা নয় যে সব feature সেই OS-এ চলবে। Apple
Intelligence-এর জন্য macOS 26 বা পরবর্তীর eligible Mac লাগে।
**Developer ID-signed ও Apple-notarized** রিলিজকেই অগ্রাধিকার দিন।

Mac-এ archiveটি সেই রিলিজের checksum দিয়ে verify করুন (উদাহরণস্বরূপ,
Downloads-এ Terminal খুলে `shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"` চালান,
আর উদাহরণের জায়গায় নামানো checksum ফাইলের নাম বসান)। মান আলাদা হলে install
করবেন না। verified ZIP-এ double-click করে extract করুন, তারপর পুরো
`Chipmunk.app` bundle Applications-এ সরান। পুরোনো build বদলাতে হলে Chipmunk
বন্ধ করুন, লাইব্রেরির backup নিন, আর নতুনটা খোলার আগে আগের অ্যাপের একটি কপি রেখে
দিন।

স্পষ্ট লেবেলওয়ালা local বা community preview ad-hoc signed হতে পারে,
Apple-notarized নয়। macOS সতর্ক করতে পারে যে সে developer-কে verify করতে পারছে
না। মিল থাকা checksum download-টিকে প্রকাশিত checksum দিয়ে দেখে; সেটি নিজেই
প্রকাশকের উপর বিশ্বাস সাব্যস্ত করে না।

উৎসের উপর বিশ্বাস থাকলে এবং download verify হয়ে থাকলে তবেই অ্যাপটি খুলে
দেখুন; এরপর [Apple-এর per-app approval নির্দেশ](https://support.apple.com/en-us/102445)
মানুন, এবং সেই অপশন থাকলে **System Settings → Privacy & Security → Open
Anyway** বেছে নিন। এটি ঐচ্ছিক, notarized build-এর জন্য জরুরি নয়, আর অ্যাপকে
Apple-trusted বানায় না। Gatekeeper বন্ধ করবেন না বা malware warning override
করবেন না। সন্দেহ থাকলে source থেকে build করুন বা notarized রিলিজের অপেক্ষা
করুন।

Settings → Help & shortcuts-এ একটি ঐচ্ছিক **Check for updates** বোতাম আছে। এটি
আপনার ক্লিকেই GitHub-এর সর্বশেষ সার্বজনীন stable রিলিজ দেখে, কোনো update
download বা execute করে না, আর আপনার GitHub credential ব্যবহার করে না।
Preview/prerelease version এই stable-release পরীক্ষার অংশ নয়; preview-গুলির জন্য
Releases page নিজে দেখুন। সার্বজনীন রিলিজ আর local review candidate আলাদা থাকে।
Maintainers আলাদা Apple-notarized build ও ঐচ্ছিক protected GitHub workflow-এর
জন্য [release signing guide](../../../docs/Release-signing.md) ব্যবহার করতে
পারেন।

### iPhone companion

Xcode-এ [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) খুলুন।
simulator test ও unsigned generic iOS build-এর জন্য
[iPhone companion guide](../../../Phone/README.md) দেখুন। আসল iPhone
installation, signing ও private-device pairing আলাদা, owner-approved ধাপ।

## ওয়ার্কস্পেস

design reference ও synthetic interface preview-এর জন্য
[native desktop feature and release review](../../../docs/Desktop-product-research.md)
দেখুন, আর নতুন native screenshot ও verification scope-এর জন্য
[integrated product sprint](../../../docs/Sustained-product-sprint.md) দেখুন।

| ফিচার | যা করতে পারবেন |
| --- | --- |
| Chat | Stream উত্তর, সঠিক local context বেছে নিন, saved turn থেকে branch করুন, message bookmark করুন, keyboard দিয়ে chat বদলান, read-only reference window খুলুন, draft ফিরে আনুন, আর Sections-এর মধ্যে Projects গ্রুপ করুন। |
| Chip | chat, coaching, quiz ও brainstorm modeওয়ালা personal assistant। Saved threads provider অনুযায়ী আলাদা থাকে। |
| MiniChips | shared room বা direct message-এ নামওয়ালা teammate দিয়ে কাজ করুন। ক্রমে স্বাধীনভাবে রিভিউ করুন, বা compatible local API-তে স্পষ্টভাবে সীমাবদ্ধ parallel batch নিন, তারপর synthesizing করে attributable task report সংরক্ষণ করুন। |
| Code | index করা files/symbol খুঁজুন, local Git commit ও সঠিক diff দেখুন, সরাসরি রিভিউ করা multi-file source plan বানান, guided coding task setup ফিরে আনুন, edit-এর preview দেখুন, আর আসল exit ও দেখা test প্রমাণসহ named check run approve করুন। |
| Code Review | local ও GitHub pull-request diff দেখুন, revision তুলনা করুন, line-level নোট নিন এবং local-model রিভিউ চান। |
| Artifacts | native source/preview split editing, local Find ও outline, বাছাই করা text-এর রিভিউ করা revision, project/tag filter ও related-artifact link, source-backed memo ও citation review, checklist progress, সীমাবদ্ধ Markdown/CSV table editing, version history ও text, print-style PDF, portable single-artifact export, বা বাছাই করা multi-artifact packet। |
| Schedule | local source, time zone ও quiet hourওয়ালা রিভিউ করা personal routine বানান, inbox দেখুন, চাইলে automatic run থামান বা সাধারণ macOS result notification চালু করুন। |
| Activity | একই local page থেকে অপেক্ষমাণ review, task, result ও সাম্প্রতিক local-receipt destination খুলুন, বা copy, Artifact বা Chip draft-এর জন্য বাছাই করা digest দেখুন। |
| Device Link | Mac বা iPhone-কে স্পষ্টভাবে pair করুন, live activity ও ঠিক যে diff দেওয়া হচ্ছে দেখুন, draft তুলনা করুন, সম্পন্ন saved text স্পষ্টভাবে শেয়ার করুন, আর সীমাবদ্ধ memory-only cached read ব্যবহার করুন। Coding Monitor, full read-only ও control grant আলাদা। |
| Menu bar, Scratchpad ও Desktop Chip | workspace shortcut খুলুন, মডেলের অবস্থা, local usage ও redacted বাকি activity দেখুন, বাছাই করা Scratchpad text সম্পাদনা করুন, চাইলে on-device dictation ব্যবহার করুন এবং floating companion চালু করুন। |
| Stats | আসল request, পাওয়া গেলে provider-বলে করা input/output token, per-route usage, rolling 24-ঘণ্টা/7-দিনের মোট, আর পরবর্তী slot-এর সময়সহ ঐচ্ছিক app-level request cap। |
| Storage ও backups | categorized storage মাপুন, যোগ্য পুরোনো read result বা intermediate Artifact version-এর পরিষ্কারের preview দেখুন, আর local লাইব্রেরির backup নিন বা ফিরিয়ে আনুন। কোনো automatic deletion নেই। |

**রোজকার shortcut:** `⌘N` chat শুরু করে, `⌘F` চলমান কথোপকথনে text খোঁজে, `⌘G`
ও `⇧⌘G` match-এর মধ্যে সরায়, `⌘K` command খোলে, `⌥⌘J` chat বদলায়, আর `⌥⌘F`
chat, artifact, চলমান provider-এর Chip কথোপকথন, MiniChips room ও schedule জুড়ে
saved local workspace খোঁজে। reference ঢোকানোর আগে file বোতাম বা `@file` দিয়ে
text, locally extract করা PDF text বা on-device image OCR-এর preview দেখুন। কেবল
রিভিউ করা text ঢোকে; আসল document/image কখনো নিঃশব্দে upload হয় না। key-based
cloud route আলাদাভাবে সঠিক image preview ও one-use upload review দেয়। Binary
normalize হয় এবং chat history-এ থাকে না। রিভিউ করা reference বা teammate বেছে
নিতে `@` এবং action বা prompt template-এর জন্য `/` ব্যবহার করুন। chat বা
MiniChips-এ **Saved prompts** (bookmark icon) খুলে নিজের fill-in workflow বানান
ও পুনরায় ব্যবহার করুন, ভরাট হওয়া text-এর preview দেখে সেটি না পাঠিয়ে ঢোকান।
project chat-এ note icon প্রতি-project brief খোলে; context review বোতাম দিয়ে
সেই ঠিক revisionটি একটি local উত্তরে স্পষ্টভাবে ঢোকান। Cloud রিভিউতে brief-এর
আলাদা unchecked control আছে। সাধারণ ও linked send-এ সেটি নিজে থেকে ঢোকে না।

ঐচ্ছিক tool বেছে নিন ও ক্রম বদলান **Settings → Sidebar** বা
**More → Customize sidebar**-এ। সাধারণ More menu-এ থাকে শুধু লুকানো tool এবং
customization action।

Settings খুলুন `⌘,` দিয়ে। **General**-এ আপনার পছন্দের send shortcut, ঐচ্ছিক
default reply instruction, text size, reading width, launch behavior ও live reply
following সংরক্ষিত থাকে। **Local models**-এ একটি স্পষ্ট loopback-only server
catalog finder আছে; **Cloud models** ঐচ্ছিক API route নিয়ন্ত্রণ করে;
**Usage & limits** আসল রেকর্ড করা usage ও ঐচ্ছিক local request cap দেখায়।
**Privacy & access** থেকে সরাসরি plugin grant, paired device ও schedule খোলে,
আর **Data & backup** লাইব্রেরির অবস্থান ও recovery সামলায়। Menu bar panel-এ দ্রুত
workspace action, নিরাপদ মডেল status সারসংক্ষেপ, সাম্প্রতিক usage, setup বা
reconnection দরকার হলে সরাসরি মডেল settings, এবং Desktop Chip show/hide control
আছে। custom accent color বেছে নিন **Settings → Appearance**-এ, বা সীমাবদ্ধ,
data-only `.chiptheme` ফাইল light/dark contrast preview সহ import/export করুন।
**Menu bar & Chip**-এ classic Pixel mascot, পুরো দেহওয়ালা Plush Chip বেছে নিন,
বা নিজের local লাইব্রেরিতে সর্বোচ্চ আটটি personal PNG/JPEG image import করুন।
আগের Pixel selection-গুলি অপরিবর্তিত থাকে। Personal image-এ নরম movement ও status
marker থাকে।

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="বারোটি activity pose-এ মূল পুরো-দেহ Plush Chip" />
  <br /><sub>native renderer থেকে Plush Chip-এর activity state।</sub>
</p>

sidebar-এ **Sections → Projects → chats** গুছিয়ে নিন। একটি section বানান, তারপর
তার মধ্যে project বানান বা সরান; section ছাড়া project Sections এলাকার ভেতরেই
থাকে। standalone chat সরাসরি কোনো section-এর হতে পারে। Pinned বা archived
chat-এর display-এ অগ্রাধিকার থাকে। section সরালে তার project, conversation,
draft, folder link বা permission policy কখনো delete হয় না।

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="উদাহরণ request count, token ও ঐচ্ছিক rolling usage limit দেখানো Chipmunk Stats" />
  <br /><sub>dark mode-এ Stats, synthetic উদাহরণ usage সহ।</sub>
</p>

Stats-এ রেকর্ড করা চেষ্টা ও সম্পন্ন ফলাফলের জন্য সহজে বোঝা যায় এমন rolling
activity chart আছে; কোনো অনুমিত provider account quota নয়।

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="সম্পন্ন ও রেকর্ড করা অন্য চেষ্টা দেখানো native rolling usage activity chart" />
  <br /><sub>আসল native usage activity, synthetic রেকর্ড করা চেষ্টা সহ।</sub>
</p>

**Data &amp; backup → Optimize library storage** যোগ্য পুরোনো scheduled result
ও intermediate artifact revision-এর preview দেখায়। প্রতিটি category-এর আলাদা
নিশ্চিতকরণ আছে; এই feature দিয়ে চলমান chat, artifact, project file, credential ও
সেখানকার backup delete হয় না।

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="যোগ্য পুরোনো scheduled result ও artifact revision অপশনসহ native library storage optimization review" />
  <br /><sub>আসল local storage review, disposable synthetic record সহ।</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="খোঁজা যায় এমন Chipmunk Settings, যার মধ্যে workspace, model, privacy ও library category" />
  <br /><sub>Settings: সাধারণ পছন্দ এক জায়গায় পাওয়া যায়।</sub>
</p>

control, shortcut, আলাদা feature ও সীমাবদ্ধতা দেখতে
[ওয়ার্কস্পেস ইউজার গাইড](../../../docs/User-guide.md#workspace) দেখুন।

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="একীভূত local workspace search, synthetic document ও task ফলাফলসহ" />
  <br /><sub>Workspace search নিজস্বভাবে চলে এবং কোনো মডেল call ব্যবহার করে না।</sub>
</p>

**Chip personal notes:** ঐচ্ছিক, বাছাই করা provider-এর জন্য owner-লেখা local
পছন্দ। নোট রিভিউ/সম্পাদনা করুন এবং পরবর্তী একটি Mac উত্তরে সেটি স্পষ্টভাবে
ঢোকান; কোনো automatic memory mining, cross-provider sharing বা remote-device
grant নেই।

### MiniChips Team review

MiniChips room-এ **Team review** ব্যবহার করে একাধিক স্বাধীন contributor এবং,
চাইলে, আলাদা একটি চূড়ান্ত synthesizer বেছে নিন। প্রতিটিই একই brief পায়, আগের
রিপোর্টের প্রভাবে নয়; তারপর synthesizer সম্পন্ন অবদানগুলো যোগ করে এবং দ্বিমত বা
বাকি verification চিহ্নিত করে। পাঠানোর আগে recipient plan দেখুন, অসম্পূর্ণ কাজ
থামান বা আবার চালু করুন, আর Artifacts-এ একটি attributable task report
সংরক্ষণ করুন। local HTTP route এক সময়ে দুই বা তিনটি স্বাধীন request স্পষ্টভাবে
চালাতে পারে; compatible server সেগুলো সারিতে রাখতে পারে। Apple Intelligence
ব্যবহার করে serial execution। আংশিক batch কখনো নিজে থেকে পুনরায় চলে না বা
অসম্পূর্ণ রিপোর্ট synthesizing করে না। retry যাচাই করে মূল parallel route ও
profile।

সাধারণ sequential handoff ও নিজস্ব teammate কথোপকথন আগের মতোই আছে।
structured team রিভিউতে retry রেখে দেয় মূল turn profile ও মডেল। অসম্পূর্ণ
teammate-এর ভূমিকা, নির্দেশ বা নির্ধারিত মডেল বদলে গেলে সেই পছন্দ ফিরিয়ে আনুন
বা নতুন রিভিউ শুরু করুন। সাধারণ sequential handoff অসম্পূর্ণ কাজের জন্য চলমান
profile/মডেল নিতে পারে, তাই run তুলনার আগে report attribution দেখুন।
[MiniChips workflow guide](../../../docs/User-guide.md#minichips)।

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="তিনটি বাছাই করা teammate, একটি স্বাধীন রিভিউ plan ও একটি draft taskওয়ালা MiniChips team room" />
  <br /><sub>synthetic task text ও local model labelসহ MiniChips রিভিউ plan।</sub>
</p>

### প্রমাণসহ কোডিং

নতুন chat থেকে **Code** (⌘6) চেখে দেখুন। **Create practice project…** দুটি ছোট
Python চ্যালেঞ্জ দেয়। **Count pages** বেছে নিন, temporary folder-এ প্রতিটি ফাইল
দেখুন, তারপর **Review guided repair** বেছে নিন। পাঁচটি entryওয়ালা পাতায় এগারোটি
record-এর তিনটি পাতা লাগার কথা। baseline দেখে নিন আসল কোড কোথায় একটি হারায়।

নিজের বিশ্বস্ত folder-এর জন্য **More → Code → Guided coding task** খুলুন।

1. project, প্রাসঙ্গিক চলমান ফাইল এবং একটি সমর্থিত named check বেছে নিন।
2. সঠিক command দেখুন এবং baseline run approve করুন।
3. পরিবর্তন draft করুন, বা local মডেলকে শুধু নিজের রিভিউ করা source snapshot ও
   আসল test-output excerpt থেকে replacement পরামর্শ দিতে দিন।
4. প্রতিটি diff দেখুন। যোগ্য Python প্রস্তাবের জন্য **Test a copy…** লেখার আগে
   bundled restricted worker-এ একটি protected unittest চালাতে দেয়। আপনি
   editor-এ ফিরতে পারেন বা editটি স্পষ্টভাবে প্রয়োগ করতে পারেন।
5. verification run আলাদাভাবে approve করুন। আসল exit status দেখুন এবং runner কি
   চালাানো test জানিয়েছেও দেখুন। শূন্য মিল থাকা test বা অনিশ্চিত output count
   সমর্থিত named check নয়। fail হলে, যেখানে প্রমাণ সাপোর্ট দেয়, সর্বোচ্চ তিনটি
   owner-controlled repair round পাওয়া যায়।

**Save checkpoint… → Minimal JSON** command, path, log, goal বা project text
ছাড়াই ফাইল সংখ্যা ও দেখা ফলাফল রেকর্ড করে। **Preview receipt…** সেই একই
সারসংক্ষেপ দেখায় যা iPhone companion offline পড়তে পারে। export একটি অতীত run-এর
বর্ণনা; চালাানো, সম্পাদনা বা pair করার কোনো authority বহন করে না।

Code-specific setting দিয়ে font size, syntax color, line number gutter ও default
indentation ঠিক করা যায়, project-এর byte না বদলে।

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="font size, gutter, syntax ও indentation controlওয়ালা native Code settings" />
  <br /><sub>native Code editor পছন্দ, synthetic source নিয়ে তোলা।</sub>
</p>

native Code workspace-এ আছে tab, syntax-colored source এবং line number, Find,
indentation ও native undo/redoওয়ালা working-copy editor। working copy সংরক্ষণ
করলে খোলে সঠিক diff; এটি নিঃশব্দে project বদলায় না। Guided task কোনো repair
দেখানোর আগে সরাসরি রিভিউ করা named test বা যোগ্য isolated Python observation
চাইতে পারে।

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="guided task, file tab, syntax-colored source ও স্পষ্ট রিভিউ control দেখানো native Chipmunk Code workspace" />
  <br /><sub>আসল native Code workspace, disposable synthetic source নিয়ে তোলা।</sub>
</p>

Code-এ আরও আছে — চলমান project folder-এর ভেতরে একটি রিভিউ করা source/text
ফাইলের সরাসরি নতুন তৈরি, চেনা যায় এমন diagnostic navigation, এবং যেখানে
সংরক্ষিত ফাইল version মিলে তাতে journal-backed multi-file recovery/undo।

edit journal সামলায় সঠিক-version ফিরিয়ে আনা ও সংরক্ষিত edit-এর undo। Guided
task recovery সংরক্ষণ করে দেখা goal/path/runner setup, সীমাবদ্ধ receipt ও file
fingerprint; setup ফিরিয়ে আনলে তবু লাগে নতুন source review ও baseline। আগের
কোনো approval পুনরায় ব্যবহার হয় না। **Plan** চায় কেবল রিভিউ করা candidate, স্পষ্ট
source preview সহ। **Git history** দেয় read-only local commit/branch তুলনা এবং
সীমাবদ্ধ, source-free copy সারসংক্ষেপ; **Working changes** আলাদাভাবে রিভিউ করা
index-only unstage এবং disk ফাইল না বদলে সঠিক সংরক্ষিত undo সমর্থন করে।
**Project Search** দেয় সঠিক-version text/symbol navigation।

মডেলের পরামর্শ মাত্রই কিছু প্রয়োগ বা পুনরায় চলে না। check runner ব্যবহার করে
সমর্থিত command preset, ইচ্ছেমতো model-generated shell command নয়। Project
script চলে আপনার account-এর permission-এ; check শুধু বিশ্বস্ত project-এই
চালাবেন। পরিবর্তন ও test ফলাফল নিজে দেখুন।

Gradle ও Maven check-এর জন্য লাগে compatible local JDK এবং executable runner বা
সমর্থিত project wrapper। Rust ও Go check ব্যবহার করে offline dependency setting;
pytest-এর লাগে ইনস্টল করা runner ও স্পষ্ট root configuration। .NET VSTest ও
build-only preset-এর লাগে অনিশ্চিত নয় এমন root manifest এবং আগে restore করা
dependency। Offline flag network sandbox নয়; build code ও wrapper bootstrap ধরে
রাখে Mac account-এর permission।

[Real-task coding guide](../../../docs/Coding-real-task-guide.md) ·
[চলমান roadmap ও benchmark plan](../../../docs/ROADMAP-delivery-audit.md) · [Reproducible coding comparison fixtures](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

বর্তমান implementation Code-এ যোগ করে **Subagents**, যা স্পষ্টভাবে বাছাই করা
source snapshot-এর (সর্বোচ্চ ছয় ফাইল, 48 KB) guided রিভিউয়ের জন্য। 2–6টি আলাদা
reviewer ভূমিকা বেছে নিন, source ও প্রস্তাবিত call count দেখুন, তারপর সীমাবদ্ধ
রিভিউ approve করুন। প্রতিটি ভূমিকা পায় স্বাধীন context। Apple Intelligence
serially চলে; compatible local HTTP route-এ দুই বা তিন contributor-এর wave
স্পষ্টভাবে বেছে নিন। server request সারিতে রাখতে পারে। ঐচ্ছিক synthesis চলে
শুধু তখনই যখন সব প্রয়োজনীয় contributor সফল হয়। রিভিউ থামান বা তার attributed
ফলাফল Artifacts-এ সংরক্ষণ করুন। সর্বোচ্চ 24টি scoped report completed ও
interrupted অবস্থাসহ locally checkpoint হয়, সঙ্গে inspect/rename/delete ও স্পষ্ট
Artifact export — কখনো automatic replay নয়। Subagent test চালায় না, ফাইল
সম্পাদনা করে না, tool ডাকে না, message পাঠায় না এবং বাইরের write করে না। local
fixture test এবং একটি আসল Apple on-device reviewer/synthesis কাজ যাচাই করেছে
স্বাধীন call ও artifact handoff। মডেলের ফলাফল তবু মানুষের যাচাই চায়। Parallel
রিভিউ দেয় আলাদা stream ও টেকসই আংশিক checkpoint, automatic retry বা গতির
নিশ্চয়তা নয়। এটি autonomous coding নয় এবং OpenCode/Grok parity-র প্রমাণও নয়।

## মডেল পছন্দ

| মডেল source | Setup | inference কোথায় চলে |
| --- | --- | --- |
| Apple Intelligence | মডেল picker-এ Apple Intelligence select করুন, পাওয়া গেলে। | Mac-এ Apple-এর on-device system মডেল |
| Compatible local models | একটি loopback OpenAI-compatible server যুক্ত করুন (উদাহরণস্বরূপ oMLX, Ollama বা LM Studio) এবং মডেল বেছে নিন। | আপনার বাছাই করা local server |
| OpenAI / Anthropic / Gemini / Grok API | নিজের API key দিন এবং প্রতিটি প্রস্তাবিত cloud request দেখুন। চাইলে এই Mac-এ Keychain-এ key মনে রাখুন; স্পষ্টভাবে আবার connect করুন। | বাছাই করা বাইরের provider; চার্জ লাগতে পারে |

Chipmunk-এর local oMLX/Qwen ও Apple on-device workflow যাচাই হয়েছে। server,
মডেল ও tool-এর সঙ্গতি নির্ভর করে বাছাই করা runtime-এর উপর; এই টেবিল বোঝায় না
যে প্রতিটি মডেল বা configuration qualified। Cloud request ঐচ্ছিক, এবং local
inference থেকে কোনো চার্জওয়ালা route-এ স্বয়ংক্রিয় পরিবর্তন নেই। ঐচ্ছিক Gemini ও
Grok text route এবং প্রতি-provider মনে রাখা key-র workflow যাচাই হয়েছে local
synthetic transport দিয়ে, live চার্জওয়ালা account দিয়ে নয়। Chat subscription
থেকে নিজে থেকেই API access আসে না।

**Apple on-device ব্যবহার:** Apple local মডেলের জন্য
[প্রতি-request inference চার্জ জানায় না](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/),
আর কোনো নির্দিষ্ট foreground message allowance প্রকাশিত নেই।
[System condition কাজকে rate-limit করতে পারে](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977)।
Chipmunk-এর built-in Apple route-এর জন্য আলাদা API key লাগে না। তার জন্য লাগে
macOS 26 বা পরবর্তী, eligible Mac, চালু Apple Intelligence এবং তৈরি language
asset। Context size, ভাষা সমর্থন, মডেলের উপলব্ধতা, system resource ও concurrency
তবু সীমা আরোপ করে। এটি অসীম context বা থামাবিহীন generation-এর নিশ্চয়তা নয়, এবং
Chipmunk এই feature-এর জন্য Apple-এর Private Cloud Compute route ব্যবহার করে না।

[মডেল setup, credential ও billing বিবরণ](../../../docs/User-guide.md#model-choices)

Chipmunk-এর রেকর্ড করা সংখ্যা, provider বললে আসল token usage, এবং বেছে নেওয়া
যায় এমন rolling request limit দেখতে **More → Stats** (বা `/stats`) খুলুন। অজানা
provider quota বা allowance নবায়নের সময় অজানাতেই থাকে; app cap বদলালে বাইরের
subscription, bill বা provider limit বদলায় না।

## Plugins

Extension ব্যবহার করে স্পষ্ট project grant ও service connection। রিভিউ করা
write-এর permission search থেকে আলাদা, এবং সেটি one-use সিদ্ধান্ত।

| Integration | উপলব্ধ workflow |
| --- | --- |
| GitHub | issue/PR খুঁজুন ও diff দেখুন; authorized GitHub CLI connection দিয়ে রিভিউ করা issue তৈরি এবং issue/PR comment। |
| Gmail | thread খুঁজুন; draft দেখুন ও বানান, বা authorized manual token দিয়ে এক প্রাপকের email-এর স্পষ্ট নিশ্চিতকরণ করুন। |
| Slack | অনুমতি পাওয়া message খুঁজুন; নিজের সদস্য থাকা বিদ্যমান, non-shared channel-এ একটি আলাদা message দেখুন ও পোস্ট করুন। |
| Linear | issue খুঁজুন; authorized team-এ একটি issue দেখুন ও বানান। |
| Sentry | organization-এর error খুঁজুন; যুক্ত organization-এ একটি issue comment দেখুন ও যোগ করুন। |
| Context7 | library documentation ও উদাহরণ দেখুন। |
| Brave Search | web result link ও snippet আনুন। |

account কনফিগার করার আগে
[service table ও connection guide](../../../docs/User-guide.md#plugins) পড়ুন।
প্রতিটি write-এর লাগে স্পষ্ট project-level grant, provider permissionওয়ালা
বিদ্যমান owner-দেওয়া token (বা authorized GitHub CLI login), এবং সঠিক, একবারের
approval। Chipmunk নিজে থেকে broader permission চায় না। Search-only connection
read-only থাকে; Brave ও Context7-এ write action নেই। Bulk send, Slack
DM/shared-channel পোস্ট, ইচ্ছেমতো API mutation, PR রিভিউ জমা এবং বাকি অনথিভুক্ত
write সমর্থিত নয়। live provider-account qualification আলাদাই থাকে।

একটি আলাদা native **Plugins → On this Mac · Calendar & Reminders** adapter
সমর্থন করে স্পষ্ট OS authorization, সীমাবদ্ধ local agenda রিভিউ এবং আলাদাভাবে
approve করা event/reminder তৈরি। এটি বিদ্যমান item edit/delete করে না বা
invitation বানায় না। বাছাই করা calendar account বাইরে থেকে sync হতে পারে; OS
permission ও live account আচরণের এখনো qualification দরকার। [native agenda
guide](../../../docs/User-guide.md#native-calendar-and-reminders) দেখুন।

নিজের extension-এর জন্য **Plugins → Manage custom plugins…** খুলে একটি local
loopback HTTP MCP server register করুন, তার advertised tool খুঁজুন, পুরো
descriptor ও সঠিক JSON argument দেখুন, এবং একটি call স্পষ্টভাবে approve করুন।
local protocol path যাচাই হয়েছে একটি disposable echo server এবং fixture test
দিয়ে। এটি generic remote connector বা automatic tool runner নয়; custom server
চালু করতে হয় তার মালিককেই, এবং তার নিজের কাজ অন্য ফাইল বা network-এ যেতে পারে।
ইচ্ছেমতো header বা automatic tool call নেই।

## ডেটা, গোপনীয়তা এবং অনুমতি

- local route ব্যবহার করে আপনার বাছাই করা host ও local লাইব্রেরি। Cloud request
  ও plugin search স্পষ্টভাবে তার destination বলে।
- project folder যুক্ত করলে মডেলের অবাধ access মেলে না। পাঠানোর আগে ফাইলের
  সামগ্রী বা বাছাই করা excerpt দেখুন।
- Device Link locally বাঁধে; যেকোনো remote access-এর লাগে নিজের নিজস্ব
  connection, মিল থাকা fingerprint এবং স্পষ্ট device grant।
- Scheduled কাজ চলে শুধু Chipmunk খোলা থাকলে এবং তার Mac পাওয়া গেলে।
- মডেলের output ও tool ফলাফলকে authorization বা সম্পন্ন কাজের প্রমাণ হিসেবে ধরা
  হয় না।

### লাইব্রেরির মধ্যে artifact নেওয়া (qualification বাকি)

কোনো artifact-এর options menu থেকে **Export portable artifact…** ব্যবহার করুন।
রপ্তানি করুন চলমান title, type ও text; চাইলে সংরক্ষিত version বা কপি করা source
evidence রাখুন। আলাদা `.chipartifact` কপি encrypted নয়, তাই বাছাই করা field ও
destination দেখে নিন। Artifacts-এ **Transfer → Import portable artifact…**
বেছে নিন, preview দেখুন এবং নতুন unlinked artifact হিসেবে import করুন। বিদ্যমান
artifact কখনো overwrite হয় না, আর সেই কপিতে থাকে না project access, pin, local
identity বা provider credential। সাধারণ editor-এর জন্য plain-text export আগের
মতোই আছে।

সম্পর্কিত document collection-এর জন্য **Transfer → Export artifact packet…**
বেছে নিন এবং 2–20টি artifact স্পষ্টভাবে check করুন। চলমান text দেখুন এবং চাইলে
সংরক্ষিত version, কপি করা source নোট এবং check করা document-এর মধ্যে সম্পর্ক
রাখুন; তিনটি অতিরিক্ত অপশনই default-এ বন্ধ। encrypted-না `.chippacket` (16 MB
সীমা)-এ থাকে না আসল local ID, tag, pin, project grant বা credential।
**Transfer → Import artifact packet…** manifest-এর preview দেখায় এবং একটিই
transaction-এ সম্পূর্ণ নতুন unfiled artifact, revision ও source identity তৈরি
করে। এই নতুন কপির মধ্যে কেবল অন্তর্ভুক্ত সম্পর্কই remap হয়। এই workflow শেষ
combined-candidate qualification-এর অপেক্ষায়।

### লাইব্রেরির backup ও restore

**Settings → Data & backup → Back up** দিয়ে encrypted-না `.chipbackup` ফাইল
রপ্তানি করুন। সেটি আলাদা লাইব্রেরিতে restore করুন; launch-এ লাইব্রেরি বেছে নিন,
এবং চালু করার আগে থামানো restored schedule দেখুন। backup ফাইল নিজস্ব রাখুন এবং
সাধারণ bug-report attachment হিসেবে কখনো শেয়ার করবেন না।
[backup, restore ও recovery নির্দেশ](../../../docs/User-guide.md#back-up-and-restore-a-library)।

## প্রকল্পের অবস্থা

Chipmunk স্বাধীনভাবে বিকশিত হয় এবং এখন একটি local Mac candidate হিসেবে
qualified। implementation-এ আছে native Swift component এবং সংরক্ষিত মূল Node/web
prototype। সর্বশেষ বিকাশ পর্বে আছে আসল test outputওয়ালা আসল local coding fixture
এবং একটি সীমাবদ্ধ repair workflow। কোনো product-superiority বা সর্বজনীন সঙ্গতির
দাবি এখানে নিহিত নেই।

- [1.0.0 preview release notes](../../../docs/Release-notes-1.0.0.md)
- [অগ্রগতি ও যাচাই-এর রেকর্ড](../../../V1_PROGRESS.md)
- [চলমান scope ও বাকি qualification](../../../docs/Mac-roadmap-status.md)
- [Roadmap delivery audit ও competitive benchmark plan](../../../docs/ROADMAP-delivery-audit.md)
- [Mac release ও rollback guide](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Single-item Mac Link](../../../docs/Mac-Link.md)
- [মূল Node prototype-এর পরীক্ষার নোট](../../../docs/User-guide.md#original-nodeweb-prototype)

Physical-device interoperability, live provider/account পরীক্ষা, accessibility
এবং broader বিতরণ এখনো খোলা qualification ধাপ। পুনরুত্পাদনযোগ্য ফলাফলের জন্য
ব্যবহার করুন [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md)।
log-কে sanitized রাখুন এবং কখনো credential, নিজস্ব chat বা pairing code রাখবেন না।

## আমি Chipmunk কেন শুরু করলাম

Chipmunk শুরু করলাম আমি যখন নিজের Mac Studio-এ local মডেল চালাতাম এবং সেগুলোতে
নিজের MacBook থেকে যুক্ত হতাম। সেই workflow-এ লাগত আলাদা configuration, একটি
tunnel এবং একটি CLI, আর ফোনে একই কথোপকথন নির্ভরযোগ্যভাবে চালিয়ে নেওয়া আমার
পক্ষে হত না। আমি চাইছিলাম সাধারণ প্রশ্ন, নিজস্ব সহায়তা এবং project-এর জন্য
একটিই জায়গা, বারবার সেই setup নতুন করে না বানিয়ে। Chipmunk আমার চেষ্টা সেই
toolগুলোকে একটিই ওয়ার্কস্পেসের মতো লাগানোর।

## বিকাশে কৃতজ্ঞতা

Chipmunk-এ Claude Code-এর অবদান আসে আমার locally hosted AI মডেল দিয়ে। Claude
Code হলো সেই tool, যার দিয়ে মডেলগুলোতে কাজ করা হয়।

product-এর দিক ঠিক করেন Donghui Kim। AI অবদান স্বীকৃত হয় co-author credit দিয়ে,
এবং তখনই যখন Donghui স্পষ্টভাবে চান। default-এ co-author credit যোগ হয় না।
বিকাশ ও যাচাই নথিভুক্ত আছে
[progress log](../../../V1_PROGRESS.md)-এ।

## লাইসেন্স

[MIT](../../../LICENSE)

<sub>ইংরেজি source commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> থেকে অনূদিত; ইংরেজি নথিই canonical।</sub>
