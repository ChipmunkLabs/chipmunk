<p align="center"><a href="README.md">README</a> · <a href="../../../README.md">English</a> · <a href="../README.md">সূচি</a></p>

# Chipmunk-এ অবদান

Chipmunk-এ আপনার আগ্রহের জন্য ধন্যবাদ — macOS-এর জন্য একটি local-first AI
workspace, যার iPhone companion বিকশিত হচ্ছে। এই গাইড বলে দেয় কীভাবে local সেটআপ
করবেন, project-এর check চালাবেন, এবং একটি ধারণা থেকে মার্জ করা pull request
পর্যন্ত পরিবর্তন কীভাবে নেবেন।

Chipmunk স্বাধীনভাবে বিকশিত হয় এবং এর macOS অ্যাপ পাওয়া যায় সার্বজনীন preview
হিসেবে, বিশ্বস্ত-প্রকল্প মূল্যায়নের জন্য — qualified production release নয়। নতুন
অবদানকারীদের প্রত্যাশা করা উচিত সক্রিয়ভাবে বদলাতে থাকা codebase, এবং বড় rewrite-এর
বদলে ছোট, ভালোভাবে যাচাই করা পরিবর্তনের মূল্য।

## অবদানের উপায়

- **পুনরুত্পাদনযোগ্য সমস্যা জানান**, এর জন্য ব্যবহার করুন
  [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md)।
- **একটি ফিচার বা উন্নতির প্রস্তাব দিন** কোনো issue-এ, যেখানে প্রেরণা, অপেক্ষিত
  আচরণ এবং সেটি কীভাবে যাচাই করবেন তা স্পষ্ট থাকবে।
- **documentation উন্নত করুন** `docs/`-এ, [ইউজার গাইড](../../../docs/User-guide.md)
  বা [README](README.md)-এ।
- **code ঠিক করুন বা বাস্তবায়ন করুন** native অ্যাপ, shared core, iPhone
  companion, বা সংরক্ষিত Node/web prototype-এ।

বড় কাজ শুরু করার আগে চলমান issue দেখুন যেন duplicate না হয়, এবং দেখুন
[চলমান scope ও বাকি qualification](../../../docs/Mac-roadmap-status.md) ও
[অগ্রগতি ও যাচাই-এর রেকর্ড](../../../V1_PROGRESS.md), যাতে আপনার পরিবর্তন লক্ষ্য
করে চলমান roadmap — এমন কোনো অংশ নয় যা এগিয়ে গেছে।

## পূর্বশর্ত

macOS অ্যাপের জন্য পরীক্ষিত বিকাশ সেটআপ হলো:

- **Apple silicon Mac** যার মধ্যে **full Xcode select করা** (Swift toolchain,
  simulator এবং `xcodebuild` আসে Xcode থেকে, শুধু Command Line Tools থেকে নয়)।
- **macOS 13.0** অ্যাপের ন্যূনতম deployment target হিসেবে। আলাদা features-এর জন্য
  উঁচুতর OS, hardware বা connection শর্ত — উদাহরণস্বরূপ Apple Intelligence-এর জন্য
  macOS 26 বা পরবর্তীর eligible Mac লাগে।
- মূল Node/web prototype চালাতে বা পরীক্ষা করতে **Node.js 20 বা নতুন**।
- **Python 3** শুধু ঐচ্ছিক tooling-এর জন্য, যেমন isolated-Python runtime fetch
  এবং build input manifest script।

Windows ও Linux অ্যাপ্লিকেশন build বর্তমান verified সেটআপের অংশ নয়। shared core
([আর্কিটেকচার ওভারভিউ](#আর্কিটেকচার-ওভারভিউ) দেখুন) এমনভাবে সাজানো যে ভবিষ্যতের
shared C++ বা Rust core UI না ছুঁয়ে চলমান Swift core-এর পাশে বসতে পারে বা তাকে
বদলাতে পারে।

## লোকাল সেটআপ

organization repository clone করুন এবং repository root থেকে build করুন:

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

নতুন eligible profile পাওয়া গেলে Apple-এর ফ্রি on-device মডেল নিজেই বেছে নেয় —
কোনো server, API key, account বা cloud fallback ছাড়াই। নিজের আসল লাইব্রেরির বদলে
disposable লাইব্রেরি দিয়ে শুরু করতে (আগে চল থাকা কোনো Chipmunk process বন্ধ
করুন):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode অ্যাপের ডেটা আলাদা রাখে; এটি OS sandbox নয়।

## build, run ও test কমান্ড

নিচের সব কমান্ড চলে repository root থেকে।

### native macOS অ্যাপ

```bash
# Swift package compile করুন এবং unit test চালান। design
# comparison fixture বাদ দেওয়া ইউজার গাইড ও release
# গাইডের নথিভুক্ত কমান্ডের সাথে মেলে।
swift build
swift test --skip ZZDesignCompareTests

# release কাজের আগে ব্যবহৃত local qualification pass।
# opt-in native layout ও toolchain fixture-এর জন্য --help যোগ করুন।
bash Tools/qualify-local.sh

# ad-hoc signing সহ .app bundle build করে তা খুলুন।
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

`ChatViewModelOrchestrationTests`-এর কিছু streaming case timing-sensitive: এই
গাইডের একটি verification run-এ সেগুলো default parallel test execution-এর অধীনে
"time out waiting" failure দিচ্ছিল, যখনই সেই suite
`swift test --no-parallel --filter ChatViewModelOrchestrationTests` দিয়ে তার সব
58টি case পাস করছিল। সেই suite-এ timeout failure-এর গুচ্ছ দেখলে তাকে regression
ধরার আগে serially আবার চালান।

optimized release candidate-এ যুক্ত হয় অতিরিক্ত ঐচ্ছিক ধাপ: pinned Python runtime
আনা (`python3 Tools/IsolatedRunner/prepare-runtime.py --fetch`),
`make-app.sh release --candidate` দিয়ে build, এবং `Tools/verify-candidate.sh`-এর
check। এগুলো নির্ভর করে platform ও toolchain-এর উপর; [README কুইক স্টার্ট](README.md#কুইক-স্টার্ট)
এবং [Mac release guide](../../../docs/Mac-release.md) পুরো ক্রমটি নথিভুক্ত করে।

### iPhone companion (ঐচ্ছিক)

companion একটি আলাদা Xcode project। এটি unsigned compile করুন এবং এর simulator
test চালান:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# দরকার হলে ইনস্টল করা simulator-এর device name ও OS বসান।
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

বিস্তারিত দেখুন [Phone/README.md](../../../Phone/README.md)। Physical
installation, signing এবং real-device pairing আলাদা, owner-approved ধাপ।

### Node/web prototype (ঐচ্ছিক)

মূল prototype সংরক্ষিত আছে এবং এখনো পরীক্ষা হয়:

```bash
npm start   # loopback host চালায় (node src/host.js)
npm test    # node --test tests/ চালায়
```

prototype-এর পরীক্ষার নোট আছে
[ইউজার গাইড](../../../docs/User-guide.md#original-nodeweb-prototype)-এ।

### Continuous integration

এই repository-এ চার্জওয়ালা CI নেই: যাচাই চলে locally, এবং যে workflow চার্জওয়ালা
GitHub-hosted runner খরচ আনে সেগুলো এড়ানো হয়। নিজের মেশিনে সংক্রান্ত check
চালান এবং কোনগুলো পাস করেছে জানান।

## আর্কিটেকচার ওভারভিউ

- **`Sources/ChipmunkCore/`** — platform-independent logic: মডেল, local model
  catalog, session store, এবং inference contract। আজ এটি একটি SwiftUI library
  target; এমনভাবে তৈরি যে একটি shared core (C++ বা Rust, এখনো খোলা সিদ্ধান্ত) UI
  না ছুঁয়ে এর পাশে বসতে পারে বা তাকে বদলাতে পারে।
- **`Sources/ChipmunkApp/`** — শুধু SwiftUI macOS interface, সঙ্গে app resource।
- **`tests/ChipmunkCoreTests/`** এবং **`tests/ChipmunkAppTests/`** — core logic
  এবং আসল `ChatViewModel`, `SessionStoring` ও `OMLXClient`-এর মাধ্যমে view-model
  orchestration-এর unit test।
- **`Phone/`** — iPhone companion Xcode project, যার নিজস্ব contract এবং visual
  fixture test `Phone/Tests/`-এর অধীনে।
- **`src/`, `public/`, `tests/*.test.js`** — মূল Stage-0 Node/web prototype,
  জানা-বোঝা করে সংরক্ষিত। এর ফাইল ও আচরণ migration-কে পথ দেখায়; পরিকল্পনা
  আলোচনা না করে এগুলো মুছবেন বা বদলাবেন না।
- **`Tools/`** — build, signing, qualification এবং verification script (shell ও
  Python), যার মধ্যে `make-app.sh`, `qualify-local.sh` এবং `verify-candidate.sh`।
- **`docs/`** — গাইড ও রেকর্ড: [ইউজার গাইড](../../../docs/User-guide.md),
  [release ও rollback](../../../docs/Mac-release.md),
  [roadmap status](../../../docs/Mac-roadmap-status.md),
  [isolated Python](../../../docs/Isolated-Python.md), এবং আরও।
- **`.github/ISSUE_TEMPLATE/`** — [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md)।

এই package তৈরি হয় Swift Package Manager দিয়ে (হাতে বানানো `.xcodeproj` নয়),
যাতে অ্যাপ headlessভাবে `swift build` ও `swift test` দিয়ে build হতে পারে।

## কোডিং conventions

- **ছোট, রিভিউযোগ্য পরিবর্তন।** প্রতি pull request-এ একটি সার্থক পরিবর্তন, স্পষ্ট
  input ও acceptance criterion সহ। একটি বড় commit বানানোর বদলে feature branch-এ
  বারবার commit করুন।
- **platform UI-কে shared logic থেকে আলাদা রাখুন।** যে নতুন logic SwiftUI-এর উপর
  নির্ভর করে না সেটি `ChipmunkCore`-এ যাক; `ChipmunkApp`-কে interface-এ কেন্দ্রিত
  রাখুন।
- **আশেপাশের শৈলীর সাথে মিলুন।** Swift ফাইল ব্যবহার করে তার এলাকার চলমান naming ও
  organization; Node prototype রাখে তার সরল ECMAScript module শৈলী। Commit message
  হয় ছোট, imperative সারসংক্ষেপ, যেমন "Fix workspace navigation" বা "Add the Chip
  local chat prototype"।
- **আচরণ বদলালে test যোগ বা হালনাগাদ করুন।** Core ও view-model test থাকে `tests/`-এর
  অধীনে; companion-এর নিজস্ব test `Phone/Tests/`-এর অধীনে। সম্ভব হলে সাধারণ ইউজার
  workflow দিয়ে পরীক্ষা করুন।
- **ডেটা repository-এর বাইরে রাখুন।** কখনো commit করবেন না session transcript,
  personal chat data, secret, model ফাইল বা লাইব্রেরি backup। runtime `/data/`
  directory, `.build/`, এবং `node_modules/` Git-ignored।
- **প্রমাণকে sanitized রাখুন।** issue ও comment থেকে মুছে ফেলুন নাম, path, email
  address, account তথ্য, credential, pairing code এবং নিজস্ব repository-এর বিবরণ।
  যেখানে সম্ভব ব্যবহার করুন বানানো text এবং disposable project।
- **সৎভাবে জানান।** কোনো test, build বা যাচাই পাস হয়েছে তখনই বলুন যখন সেটি চালানো
  হয়েছে এবং পাস করেছে; কোন check আসলে চালিয়েছেন এবং কোনগুলো এখনো unverified, দুটোর
  নাম নিন।

## branch ও pull request workflow

সব পরিবর্তন pull request দিয়ে পৌঁছায় `main`-এ: repository-এর **Protect Main**
ruleset প্রতিটি পরিবর্তনের জন্য default branch-এ PR চায় এবং সেখানে branch deletion
ও force push আটকায়।

1. **একটি issue খুলুন বা খুঁজুন।** Bug report ব্যবহার করে
   [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md); feature
   প্রস্তাব হতে পারে সাধারণ issue, যেখানে প্রেরণা, অপেক্ষিত আচরণ এবং যাচাই বর্ণিত
   থাকে।
2. **স্পষ্ট নামওয়ালা branch** তৈরি করুন `main` থেকে, যেমন `local-chat`,
   `session-menu`, বা `fix-streaming`। কখনো সরাসরি `main`-এ কাজ করবেন না।
3. **ছোট, সার্থক commit** করুন, প্রতিটি staged diff দেখুন এবং locally সংক্রান্ত
   check চালান (`swift test`, `npm test`, বা যে tool script ছুঁয়েছেন)।
4. **pull request খুলুন** `main`-এর বিপরীতে, যেখানে বর্ণিত থাকে পরিবর্তন, আপনার
   চালানো যাচাই এবং বাকি সীমাবদ্ধতা। issue-কে reference করুন closing keyword যেমন
   `Fixes #123` যখন PR সেটি পুরোপুরি মেটায়; issue বন্ধ হয় শুধু তখনই যখন সেই
   reference default branch-এ পৌঁছায়।
5. **রিভিউ।** owner রিভিউ করেন এবং `main`-এ merge করেন। অনুমোদিত branch-এ
   প্রথমটির পরের push স্বাভাবিক; force push-এর জন্য দরকার স্পষ্ট অনুমোদন। সংক্রান্ত
   thread-এ রিভিউ মতামতের উত্তর দেওয়া চালিয়ে যান।

## security ও গোপনীয়তা রিপোর্টিং

Chipmunk নিজস্ব ডেটা locally রাখে: কোনো credential, transcript বা pairing code
সার্বজনীন issue, commit বা test fixture-এ থাকে না। সম্ভাব্য security বা গোপনীয়তা
সমস্যায় নিজস্বভাবে যোগাযোগ করুন owner-এর সাথে (যেমন পরামর্শ দেয়
[bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md)), পুরো
সার্বজনীন issue খুলে সেখানে বিবরণ দেওয়ার বদলে।

## AI অবদান

AI tool বিকাশে সাহায্য করতে পারে। যখন আপনি AI assistant দিয়ে অবদান রাখেন:

- **assistant যা দাবি করে সব যাচাই করুন।** চালান build, test এবং ইউজার workflow,
  এবং PR বর্ণনায় জানান আসল ফলাফল।
- **পরিবর্তনকে রিভিউযোগ্য রাখুন।** একটি বড় generation-এর বদলে স্পষ্ট input ও
  acceptance criterion সহ ছোট টুকরো চান।
- **শ্রেয়াত্ব।** AI অবদান স্বীকৃত হয় co-author credit দিয়ে, এবং তখনই যখন maintainer
  স্পষ্টভাবে চান; অবদানকারীর default-এ co-author credit যোগ করা উচিত নয়। পুরো
  বিবরণ দেখুন README-এর [বিকাশে কৃতজ্ঞতা](README.md#বিকাশে-কৃতজ্ঞতা)
  অংশে।

## লাইসেন্স

অবদান রেখে আপনি সহমত হন যে আপনার অবদান licensed হবে সেই একই
[MIT License](../../../LICENSE)-এর অধীনে, যার অধীনে এই project আছে।

## এরপর কোথায় যাবেন

- [README](README.md) — ফিচার, কুইক স্টার্ট, মডেল পছন্দ এবং গোপনীয়তা।
- [ইউজার গাইড](../../../docs/User-guide.md) — রোজকার ব্যবহার, মূল prototype সহ।
- [Mac roadmap status](../../../docs/Mac-roadmap-status.md) — চলমান scope এবং
  বাকি qualification।
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — বিকাশ ও যাচাইয়ের log।
- [Release notes](../../../docs/Release-notes-1.0.0.md) — 1.0.0 preview-এর scope।

<sub>ইংরেজি source commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> থেকে অনূদিত; ইংরেজি নথিই canonical।</sub>
