# Chipmunk-এ অবদান

<p align="center"><a href="README.md">README</a> · <a href="../../../CONTRIBUTING.md">English</a> · <a href="../../../CONTRIBUTING.ko.md">한국어</a> · <a href="../../../CONTRIBUTING.zh-CN.md">简体中文</a> · <a href="../zh-TW/CONTRIBUTING.md">繁體中文</a> · <a href="../es/CONTRIBUTING.md">Español</a> · <a href="../fr/CONTRIBUTING.md">Français</a> · <a href="../de/CONTRIBUTING.md">Deutsch</a> · <a href="../hi/CONTRIBUTING.md">हिन्दी</a> · <a href="../ar/CONTRIBUTING.md">العربية</a> · <strong>বাংলা</strong> · <a href="../pt-BR/CONTRIBUTING.md">Português (Brasil)</a> · <a href="../id/CONTRIBUTING.md">Bahasa Indonesia</a> · <a href="../ur/CONTRIBUTING.md">اردو</a> · <a href="../ru/CONTRIBUTING.md">Русский</a> · <a href="../ja/CONTRIBUTING.md">日本語</a> · <a href="../pcm/CONTRIBUTING.md">Nigerian Pidgin</a> · <a href="../ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="../README.md">সব ভাষা</a></p>

Chipmunk-এ অবদান রাখতে আগ্রহী হওয়ার জন্য ধন্যবাদ! এটি macOS-এর লোকাল-ফার্স্ট
AI ওয়ার্কস্পেস; iPhone companion তৈরির কাজ চলছে। এই গাইডে লোকাল build-এর
সেটআপ, প্রকল্পের পরীক্ষা চালানো ও কোনো ধারণা থেকে merge হওয়া pull request
পর্যন্ত পরিবর্তন নিয়ে যাওয়ার পদ্ধতি বর্ণনা করা হয়েছে।

Chipmunk স্বাধীনভাবে তৈরি হচ্ছে এবং macOS অ্যাপটি বিশ্বস্ত প্রকল্পে মূল্যায়নের
জন্য প্রকাশ্য প্রিভিউ হিসেবে উপলব্ধ, উৎপাদনের জন্য যাচাইকৃত রিলিজ নয়। নতুন
অবদানকারীরা মনে রাখবেন কোডবেস নিয়মিত বদলাচ্ছে। বড় rewrite-এর পরিবর্তে
ছোট, ভালোভাবে যাচাই করা পরিবর্তনকে গুরুত্ব দিন।

## অবদানের উপায়

- **পুনরুৎপাদন করা যায় এমন সমস্যার কথা জানান।**
  [বাগ রিপোর্ট টেমপ্লেট](../../../.github/ISSUE_TEMPLATE/bug_report.md) ব্যবহার করুন।
- **নতুন সুবিধা বা উন্নতির প্রস্তাব দিন।** Issue-এ কারণ, প্রত্যাশিত আচরণ
  এবং যাচাইয়ের পদ্ধতি লিখুন।
- **ডকুমেন্টেশন উন্নত করুন।** `docs/`, [ব্যবহারকারীর গাইড](../../../docs/User-guide.md)
  বা [README](README.md)-এ সংশোধন করুন।
- **কোড সংশোধন করুন বা নতুন কিছু বাস্তবায়ন করুন।** নেটিভ অ্যাপ, শেয়ার্ড core,
  iPhone companion বা সংরক্ষিত Node/web প্রোটোটাইপে কাজ করুন।

বড় কাজ শুরু করার আগে বিদ্যমান issue দেখে নিন, যাতে একই বিষয় নিয়ে দুবার
issue তৈরি না হয়। [বর্তমান পরিধি ও বাকি যাচাই](../../../docs/Mac-roadmap-status.md)
এবং [অগ্রগতি ও যাচাইয়ের রেকর্ড](../../../V1_PROGRESS.md) পড়ুন, যাতে আপনার
পরিবর্তন পুরোনো হয়ে যাওয়া অংশের বদলে বর্তমান রোডম্যাপের সঙ্গে মেলে।

## পূর্বশর্ত

macOS অ্যাপ তৈরির জন্য নিচের সেটআপটি পরীক্ষা করা হয়েছে:

- **Apple silicon Mac**, যাতে **সম্পূর্ণ Xcode নির্বাচিত রয়েছে**। Swift
  toolchain, simulator ও `xcodebuild` আসে Xcode থেকে, শুধু Command Line
  Tools থেকে নয়।
- অ্যাপের সর্বনিম্ন deployment target **macOS 13.0**। আলাদা সুবিধার জন্য নতুন
  OS, উপযুক্ত হার্ডওয়্যার বা সংযোগের শর্ত থাকতে পারে। যেমন Apple Intelligence-এর
  জন্য macOS 26 বা পরবর্তী সংস্করণের যোগ্য Mac দরকার।
- মূল Node/web প্রোটোটাইপ চালাতে বা পরীক্ষা করতে **Node.js 20 বা তার পরের সংস্করণ**।
- **Python 3** কেবল ঐচ্ছিক টুলের জন্য, যেমন বিচ্ছিন্ন Python runtime ডাউনলোড
  ও build input manifest স্ক্রিপ্ট।

Windows ও Linux-এর অ্যাপ build বর্তমান যাচাইকৃত সেটআপের অংশ নয়। শেয়ার্ড
core-টি ([আর্কিটেকচার ওভারভিউ](#আর্কিটেকচার-ওভারভিউ) দেখুন) এমনভাবে সাজানো
হয়েছে যাতে ভবিষ্যতে C++ বা Rust-এর শেয়ার্ড core UI পরিবর্তন ছাড়াই বর্তমান
Swift core-এর সঙ্গে কাজ করতে পারে বা তার জায়গা নিতে পারে।

## লোকাল সেটআপ

সংগঠনের repository clone করে তার root থেকে build চালান:

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

তারপর অ্যাপ চালান:

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

নতুন যোগ্য প্রোফাইলে Apple-এর বিনামূল্যের on-device মডেল পাওয়া গেলে সেটি
স্বয়ংক্রিয়ভাবে বেছে নেওয়া হয়। কোনো সার্ভার, API key, অ্যাকাউন্ট বা ক্লাউড
fallback লাগে না। আসল লাইব্রেরির বদলে অস্থায়ী লাইব্রেরি দিয়ে শুরু করতে
(আগে চলমান Chipmunk process বন্ধ করুন):

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

Temporary mode অ্যাপের ডেটা আলাদা রাখে; এটি OS sandbox নয়।

## বিল্ড, রান ও টেস্ট কমান্ড

নিচের সব কমান্ড repository-এর root থেকে চালান।

### নেটিভ macOS অ্যাপ

```bash
# Swift package কম্পাইল ও unit test চালান। ডিজাইন তুলনার fixture
# বাদ দেওয়া ব্যবহারকারীর গাইড এবং রিলিজ গাইডের নথিভুক্ত
# কমান্ডের সঙ্গে মেলে।
swift build
swift test --skip ZZDesignCompareTests

# রিলিজের কাজের আগে ব্যবহৃত লোকাল যোগ্যতা যাচাই।
# ঐচ্ছিক নেটিভ লেআউট ও toolchain fixture-এর জন্য --help যোগ করুন।
bash Tools/qualify-local.sh

# ad-hoc সাইনিংসহ .app bundle তৈরি করে খুলুন।
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

`ChatViewModelOrchestrationTests`-এর কিছু streaming পরীক্ষা সময়ের ওপর
নির্ভরশীল। এই গাইডের একটি যাচাই রানে ডিফল্ট সমান্তরাল পরীক্ষা চালানোর সময়
"time out waiting" ত্রুটি দেখা গিয়েছিল; কিন্তু
`swift test --no-parallel --filter ChatViewModelOrchestrationTests` দিয়ে ওই
suite-এর সব 58টি পরীক্ষাই পাস করে। তাই ওই suite-এ একাধিক timeout দেখা গেলে
regression ধরে নেওয়ার আগে একে একে আবার চালান।

অনুকূলিত রিলিজ candidate-এর অতিরিক্ত ঐচ্ছিক ধাপ: নির্দিষ্ট সংস্করণের Python
runtime ডাউনলোড (`python3 Tools/IsolatedRunner/prepare-runtime.py --fetch`),
`make-app.sh release --candidate` দিয়ে build এবং `Tools/verify-candidate.sh`-এর
পরীক্ষা। এগুলো প্ল্যাটফর্ম ও toolchain-এর ওপর নির্ভরশীল। পুরো ধাপ
[README কুইক স্টার্ট](README.md#কুইক-স্টার্ট) ও
[Mac রিলিজ গাইড](../../../docs/Mac-release.md)-এ নথিভুক্ত আছে।

### iPhone companion (ঐচ্ছিক)

iPhone companion একটি আলাদা Xcode প্রকল্প। সাইন না করে build করুন এবং এর
simulator পরীক্ষা চালান:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# প্রয়োজনে ইনস্টল করা simulator-এর ডিভাইসের নাম ও OS বদলান।
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

বিস্তারিত জানতে [Phone/README.md](../../../Phone/README.md) দেখুন। আসল
ডিভাইসে ইনস্টল, সাইনিং ও পেয়ারিংয়ের জন্য মালিকের আলাদা অনুমোদন দরকার।

### Node/web prototype (ঐচ্ছিক)

মূল প্রোটোটাইপ `Legacy/prototype/`-এ সংরক্ষিত আর্কাইভে আছে এবং এখনও সেখান থেকেই তার পরীক্ষা করা হয়:

```bash
cd Legacy/prototype
npm start   # loopback host চালায় (node src/host.js)
npm test    # node --test tests/ চালায়
```

প্রোটোটাইপের পরীক্ষার নোট
[ব্যবহারকারীর গাইড](../../../docs/User-guide.md#original-nodeweb-prototype)-এ আছে।

### ধারাবাহিক ইন্টিগ্রেশন (CI)

এই repository-তে ফি-যুক্ত CI নেই। যাচাই নিজের মেশিনে চলে এবং GitHub-hosted
runner-এর ফি লাগতে পারে এমন workflow এড়ানো হয়। প্রয়োজনীয় পরীক্ষা লোকাল
মেশিনে চালান এবং কোনগুলো পাস করেছে তা জানান।

## আর্কিটেকচার ওভারভিউ

- **`Sources/ChipmunkCore/`** — প্ল্যাটফর্মনিরপেক্ষ লজিক: মডেল, লোকাল মডেলের
  ক্যাটালগ, সেশন স্টোর ও inference contracts। এখন এটি SwiftUI লাইব্রেরি
  target; এমনভাবে তৈরি যাতে ভবিষ্যতে শেয়ার্ড core (C++ বা Rust, এখনও সিদ্ধান্ত
  খোলা) UI না বদলে এর সঙ্গে কাজ করতে পারে বা এর জায়গা নিতে পারে।
- **`Sources/ChipmunkApp/`** — শুধু SwiftUI-এর macOS ইন্টারফেস ও অ্যাপের সম্পদ।
- **`tests/ChipmunkCoreTests/`** ও **`tests/ChipmunkAppTests/`** — core লজিক এবং
  বাস্তব `ChatViewModel`, `SessionStoring` ও `OMLXClient`-এর মাধ্যমে view-model
  orchestration-এর unit test।
- **`Phone/`** — iPhone companion-এর Xcode প্রকল্প, যার নিজস্ব contract ও
  visual fixture test `Phone/Tests/`-এর মধ্যে আছে।
- **`Legacy/prototype/`** (`src/`, `public/`, `tests/*.test.js`, `package.json`) —
  মূল Stage-0 Node/web প্রোটোটাইপ, ইচ্ছাকৃতভাবে সংরক্ষিত আর্কাইভে রাখা হয়েছে।
  এর ফাইল ও আচরণ migration-এ দিকনির্দেশনা দেয়; পরিকল্পনা নিয়ে আলোচনা না করে
  মুছবেন বা বদলাবেন না।
- **`Tools/`** — build, সাইনিং, যোগ্যতা যাচাই ও চূড়ান্ত পরীক্ষার shell ও Python
  স্ক্রিপ্ট, যেমন `make-app.sh`, `qualify-local.sh` ও `verify-candidate.sh`।
- **`docs/`** — গাইড ও রেকর্ড: [ব্যবহারকারীর গাইড](../../../docs/User-guide.md),
  [রিলিজ ও rollback](../../../docs/Mac-release.md),
  [রোডম্যাপের অবস্থা](../../../docs/Mac-roadmap-status.md),
  [বিচ্ছিন্ন Python](../../../docs/Isolated-Python.md) ইত্যাদি।
- **`.github/ISSUE_TEMPLATE/`** — [বাগ রিপোর্ট টেমপ্লেট](../../../.github/ISSUE_TEMPLATE/bug_report.md)।

প্যাকেজটি Swift Package Manager দিয়ে তৈরি হয়, হাতে বানানো `.xcodeproj` নয়।
তাই GUI ছাড়াই `swift build` ও `swift test` দিয়ে অ্যাপ তৈরি ও পরীক্ষা করা যায়।

## কোডিংয়ের নিয়ম

- **ছোট, পর্যালোচনাযোগ্য পরিবর্তন।** প্রতি pull request-এ একটি অর্থপূর্ণ
  পরিবর্তন, স্পষ্ট ইনপুট ও গ্রহণযোগ্যতার শর্ত রাখুন। একটি বড় commit-এর বদলে
  feature branch-এ নিয়মিত ছোট commit করুন।
- **প্ল্যাটফর্ম UI-কে শেয়ার্ড লজিক থেকে আলাদা রাখুন।** SwiftUI-এর ওপর নির্ভর
  করে না এমন নতুন লজিক `ChipmunkCore`-এ রাখুন; `ChipmunkApp`-কে ইন্টারফেসে
  কেন্দ্রীভূত রাখুন।
- **বিদ্যমান শৈলী অনুসরণ করুন।** Swift ফাইলের নাম ও বিন্যাস সংশ্লিষ্ট এলাকার
  চলতি শৈলীর মতো রাখুন। Node প্রোটোটাইপের সরল ECMAScript module শৈলী বজায়
  রাখুন। Commit message সংক্ষিপ্ত ও ক্রিয়ামূলক হবে, যেমন "Fix workspace
  navigation" বা "Add the Chip local chat prototype"।
- **আচরণ পরিবর্তন হলে পরীক্ষা যোগ বা হালনাগাদ করুন।** Core ও view-model পরীক্ষা
  `tests/`-এ, companion-এর নিজস্ব পরীক্ষা `Phone/Tests/`-এ। সম্ভব হলে
  স্বাভাবিক ব্যবহারকারীর ওয়ার্কফ্লোর মাধ্যমে পরীক্ষা করুন।
- **ব্যক্তিগত ডেটা repository-এর বাইরে রাখুন।** সেশনের transcript, ব্যক্তিগত
  চ্যাট ডেটা, secrets, মডেল ফাইল বা লাইব্রেরির ব্যাকআপ কখনো commit করবেন না।
  Runtime-এর `/data/` ডিরেক্টরি, `.build/` ও `node_modules/` Git-এ ignore করা আছে।
- **প্রমাণ থেকে সংবেদনশীল তথ্য সরান।** Issue ও মন্তব্যে নাম, পাথ, ইমেইল ঠিকানা,
  অ্যাকাউন্টের তথ্য, credentials, পেয়ারিং কোড ও ব্যক্তিগত repository-এর বিবরণ
  সরান। যেখানে সম্ভব কল্পিত লেখা ও অস্থায়ী প্রকল্প ব্যবহার করুন।
- **সৎভাবে রিপোর্ট করুন।** কোনো পরীক্ষা, build বা যাচাই আসলে চালিয়ে পাস হলেই
  তা বলুন। যেসব পরীক্ষা চালিয়েছেন এবং যেসব এখনো যাচাই হয়নি, দুটোই জানান।

## Branch ও pull request-এর ওয়ার্কফ্লো

সব পরিবর্তন pull request-এর মাধ্যমে `main`-এ পৌঁছায়। Repository-এর
**Protect Main** ruleset ডিফল্ট branch-এর প্রতিটি পরিবর্তনের জন্য PR বাধ্যতামূলক
করে এবং সেখানে branch মুছে ফেলা ও force push আটকায়।

1. **Issue খুলুন বা বিদ্যমান issue খুঁজুন।** বাগের জন্য
   [বাগ রিপোর্ট টেমপ্লেট](../../../.github/ISSUE_TEMPLATE/bug_report.md) ব্যবহার
   করুন। নতুন সুবিধার জন্য সাধারণ issue-তে কারণ, প্রত্যাশিত আচরণ ও যাচাইয়ের
   পদ্ধতি লেখা যায়।
2. **স্পষ্ট নামের branch তৈরি করুন।** `main` থেকে যেমন `local-chat`,
   `session-menu` বা `fix-streaming`। কখনো সরাসরি `main`-এ কাজ করবেন না।
3. **ছোট, অর্থপূর্ণ commit করুন।** প্রতিটি staged diff দেখুন ও সংশ্লিষ্ট পরীক্ষা
   নিজস্ব মেশিনে চালান (`swift test`, `npm test` বা পরিবর্তিত টুল স্ক্রিপ্ট)।
4. **`main`-এর জন্য pull request খুলুন।** পরিবর্তন, যে যাচাই চালিয়েছেন ও বাকি
   সীমাবদ্ধতা লিখুন। PR issue-টি সম্পূর্ণ সমাধান করলে `Fixes #123`-এর মতো
   closing keyword দিয়ে issue-র রেফারেন্স দিন। রেফারেন্স ডিফল্ট branch-এ
   পৌঁছালেই issue বন্ধ হয়।
5. **পর্যালোচনা।** মালিক PR পর্যালোচনা করে `main`-এ merge করেন। অনুমোদিত
   branch-এ প্রথম push-এর পর সাধারণ push করা যায়। Force push-এর জন্য
   স্পষ্ট অনুমতি দরকার। সংশ্লিষ্ট thread-এ পর্যালোচনার মতামতের উত্তর দিন।

## নিরাপত্তা ও গোপনীয়তার সমস্যা জানানো

Chipmunk ব্যক্তিগত ডেটা লোকাল রাখে। প্রকাশ্য issue, commit বা test fixture-এ
credentials, কথোপকথনের transcript কিংবা পেয়ারিং কোড রাখবেন না। সম্ভাব্য
নিরাপত্তা বা গোপনীয়তার সমস্যা হলে সব বিবরণ প্রকাশ করে issue খোলার পরিবর্তে
[বাগ রিপোর্ট টেমপ্লেট](../../../.github/ISSUE_TEMPLATE/bug_report.md)-এর পরামর্শ
অনুসারে মালিকের সঙ্গে ব্যক্তিগতভাবে যোগাযোগ করুন।

## AI অবদান

AI টুল উন্নয়নের কাজে সাহায্য করতে পারে। AI সহকারীর সাহায্যে অবদান রাখার সময়:

- **সহকারীর প্রতিটি দাবি যাচাই করুন।** Build, পরীক্ষা ও ব্যবহারকারীর
  ওয়ার্কফ্লো চালিয়ে PR-এর বর্ণনায় বাস্তব ফলাফল জানান।
- **পরিবর্তন পর্যালোচনাযোগ্য রাখুন।** একবারে বড় আকারের কোড তৈরির পরিবর্তে
  স্পষ্ট ইনপুট ও গ্রহণযোগ্যতার শর্তসহ ছোট অংশে কাজ করতে বলুন।
- **স্বীকৃতি।** রক্ষণাবেক্ষণকারী স্পষ্টভাবে বললেই AI অবদানের জন্য co-author
  credit দেওয়া হয়; অবদানকারীদের ডিফল্টভাবে তা যোগ করা উচিত নয়। বিস্তারিত
  README-এর [উন্নয়নে অবদানের স্বীকৃতি](README.md#উন্নয়নে-অবদানের-স্বীকৃতি) অংশে দেখুন।

## লাইসেন্স

অবদান রাখার মাধ্যমে আপনি সম্মত হন যে আপনার অবদানও প্রকল্পের একই
[MIT License](../../../LICENSE)-এর আওতায় লাইসেন্সপ্রাপ্ত হবে।

## এরপর কোথায় যাবেন

- [README](README.md) — ফিচার, কুইক স্টার্ট, মডেল পছন্দ এবং গোপনীয়তা।
- [ইউজার গাইড](../../../docs/User-guide.md) — রোজকার ব্যবহার, মূল prototype সহ।
- [Mac roadmap status](../../../docs/Mac-roadmap-status.md) — চলমান scope এবং
  বাকি qualification।
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — বিকাশ ও যাচাইয়ের log।
- [Release notes](../../../docs/Release-notes-1.0.0.md) — 1.0.0 preview-এর scope।

<sub>মূল ইংরেজি commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> থেকে অনূদিত; ইংরেজি নথিই প্রামাণ্য উৎস।</sub>
