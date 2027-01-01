<p align="center"><a href="README.md">README</a> · <a href="../../../README.md">English</a> · <a href="../README.md">सूची</a></p>

# Chipmunk में योगदान

Chipmunk में आपकी रुचि के लिए धन्यवाद — macOS के लिए एक local-first AI workspace,
जिसका iPhone companion विकास में है। यह गाइड बताती है कि local build कैसे सेट अप
करें, project के checks कैसे चलाएँ, और किसी बदलाव को विचार से जुड़े हुए pull
request तक कैसे ले जाएँ।

Chipmunk स्वतंत्र रूप से विकसित होता है और इसका macOS ऐप सार्वजनिक preview के रूप
में trusted-project मूल्यांकन के लिए उपलब्ध है, कोई qualified production release
नहीं। नए योगदानकर्ताओं को लगातार बदलती codebase की अपेक्षा रखनी चाहिए, और बड़े
rewrite की तुलना में छोटे, अच्छी तरह verify किए गए बदलावों को महत्व देना चाहिए।

## योगदान के तरीके

- **दोहराए जाने योग्य समस्या बताएँ**, इसके लिए
  [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md) इस्तेमाल करें।
- **कोई फ़ीचर या सुधार सुझाएँ** किसी issue में, जिसमें प्रेरणा, अपेक्षित व्यवहार
  और उसकी जाँच आप कैसे करेंगे, स्पष्ट हो।
- **documentation सुधारें** `docs/` में, [यूज़र गाइड](../../../docs/User-guide.md)
  में, या [README](README.md) में।
- **code ठीक करें या लागू करें** native app, shared core, iPhone
  companion, या सुरक्षित रखे गए Node/web prototype में।

बड़ा काम शुरू करने से पहले मौजूदा issues देखें ताकि duplicate न बनें, और
[मौजूदा scope और बाकी qualification](../../../docs/Mac-roadmap-status.md) तथा
[प्रगति और verification record](../../../V1_PROGRESS.md) देखें, जिससे आपका
बदलाव मौजूदा roadmap को निशाना बनाए — किसी ऐसे हिस्से को नहीं जो आगे बढ़ चुका है।

## पूर्वापेक्षाएँ

macOS ऐप के लिए परखा गया development setup यह है:

- **Apple silicon Mac** जिसमें **full Xcode select हो** (Swift toolchain,
  simulator और `xcodebuild` Xcode से आते हैं, केवल Command Line Tools से नहीं)।
- **macOS 13.0** ऐप के न्यूनतम deployment target के रूप में। अलग-अलग features के
  लिए ऊँची OS, hardware या connection शर्तें हैं — उदाहरण के लिए Apple
  Intelligence के लिए macOS 26 या उसके बाद वाला eligible Mac चाहिए।
- मूल Node/web prototype चलाने या परखने के लिए **Node.js 20 या नया**।
- **Python 3** केवल वैकल्पिक tooling के लिए, जैसे isolated-Python runtime fetch
  और build input manifest scripts।

Windows और Linux application builds मौजूदा verified setup का हिस्सा नहीं हैं।
shared core
([आर्किटेक्चर](#आर्किटेक्चर-अवलोकन) देखें)
इस तरह व्यवस्थित है कि भविष्य का shared C++ या Rust core मौजूदा Swift core के
बगल बैठ सके या उसे UI छुए बिना बदल सके।

## लोकल सेटअप

organization repository clone करें और repository root से build करें:

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

फिर ऐप चलाएँ:

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

नई eligible profile उपलब्ध होने पर Apple के मुफ़्त on-device मॉडल को अपने आप
चुनती है — किसी server, API key, account या cloud fallback के बिना। अपनी असली
library के बजाय disposable library से शुरू करने के लिए (पहले चल रहा कोई
Chipmunk process बंद करें):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode ऐप का डेटा अलग रखता है; यह OS sandbox नहीं है।

## build, run और test कमांड

नीचे के सभी कमांड repository root से चलते हैं।

### native macOS ऐप

```bash
# Swift package compile करें और unit tests चलाएँ। design
# comparison fixtures छोड़ना यूज़र गाइड और release
# गाइड में दर्ज कमांडों से मेल खाता है।
swift build
swift test --skip ZZDesignCompareTests

# release काम से पहले इस्तेमाल हुआ local qualification pass।
# opt-in native layout और toolchain fixtures के लिए --help जोड़ें।
bash Tools/qualify-local.sh

# ad-hoc signing के साथ .app bundle build करें और उसे खोलें।
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

`ChatViewModelOrchestrationTests` के कुछ streaming cases timing-sensitive हैं:
इस गाइड के एक verification run में वे default parallel test execution के तहत
"time out waiting" failures दे रहे थे, जबकि वही suite
`swift test --no-parallel --filter ChatViewModelOrchestrationTests` से अपने
सारे 58 cases पास कर रही थी। उस suite में timeout failures का समूह दिखे तो उन्हें
regression मानने से पहले serially दोबारा चलाएँ।

optimized release candidate में अतिरिक्त वैकल्पिक कदम जुड़ते हैं: pinned Python
runtime लाना (`python3 Tools/IsolatedRunner/prepare-runtime.py
--fetch`), `make-app.sh release --candidate` से build करना, और
`Tools/verify-candidate.sh` की जाँचें। ये platform और toolchain पर निर्भर हैं;
[README क्विक स्टार्ट](README.md#क्विक-स्टार्ट) और
[Mac release guide](../../../docs/Mac-release.md) पूरा क्रम दर्ज करते हैं।

### iPhone companion (वैकल्पिक)

companion एक अलग Xcode project है। इसे unsigned compile करें और इसके
simulator tests चलाएँ:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# ज़रूरत हो तो install किए simulator का device name और OS रखें।
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

विवरण के लिए [Phone/README.md](../../../Phone/README.md) देखें। Physical
installation, signing और real-device pairing अलग, owner-approved कदम हैं।

### Node/web prototype (वैकल्पिक)

मूल prototype सुरक्षित है और अब भी परखा जाता है:

```bash
npm start   # loopback host चलाता है (node src/host.js)
npm test    # node --test tests/ चलाता है
```

prototype के testing notes
[यूज़र गाइड](../../../docs/User-guide.md#original-nodeweb-prototype) में हैं।

### Continuous integration

इस repository में भुगतान वाला CI नहीं है: verification locally चलता है, और वे
वे workflows टाले जाते हैं जो भुगतान वाले GitHub-hosted runner शुल्क लाते हैं।
संबंधित जाँचें अपनी मशीन पर चलाएँ और बताएँ कि कौन-सी पास हुईं।

## आर्किटेक्चर अवलोकन

- **`Sources/ChipmunkCore/`** — platform-independent logic: मॉडल, local model
  catalog, session store, और inference contracts। आज यह एक SwiftUI library
  target है; इस तरह बनाया गया है कि कोई shared core (C++ या Rust, अभी भी खुला
  फ़ैसला) UI छुए बिना इसके बगल में बैठ सके या इसे बदल सके।
- **`Sources/ChipmunkApp/`** — केवल SwiftUI macOS interface, साथ में app
  resources।
- **`tests/ChipmunkCoreTests/`** और **`tests/ChipmunkAppTests/`** — core logic
  और असली `ChatViewModel`, `SessionStoring`, तथा `OMLXClient` के रास्ते
  view-model orchestration के unit tests।
- **`Phone/`** — iPhone companion Xcode project, जिसका अपना contract और
  visual fixture tests `Phone/Tests/` के नीचे हैं।
- **`src/`, `public/`, `tests/*.test.js`** — मूल Stage-0 Node/web prototype,
  जान-बूझकर सुरक्षित। इसकी files और behavior migration की सूचना देते हैं; plan
  पर बात किए बिना इन्हें हटाएँ या बदलें नहीं।
- **`Tools/`** — build, signing, qualification और verification scripts (shell और
  Python), जिनमें `make-app.sh`, `qualify-local.sh` और `verify-candidate.sh`
  शामिल हैं।
- **`docs/`** — गाइडें और records: [यूज़र गाइड](../../../docs/User-guide.md),
  [release और rollback](../../../docs/Mac-release.md),
  [roadmap status](../../../docs/Mac-roadmap-status.md),
  [isolated Python](../../../docs/Isolated-Python.md), और बहुत कुछ।
- **`.github/ISSUE_TEMPLATE/`** — [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md)।

यह package Swift Package Manager से build होता है (कोई हाथ से बना `.xcodeproj`
नहीं), ताकि ऐप `swift build` और
`swift test` से headless रूप में build हो सके।

## कोडिंग conventions

- **छोटे, समीक्षा योग्य बदलाव।** प्रति pull request एक सार्थक बदलाव, साफ़ inputs
  और acceptance criteria के साथ। एक बड़ा commit बनाने के बजाय feature branch पर
  बार-बार commit करें।
- **platform UI को shared logic से अलग रखें।** जो नई logic SwiftUI पर निर्भर नहीं
  करती वह `ChipmunkCore` में जाए; `ChipmunkApp` को interface पर केंद्रित रखें।
- **आसपास की शैली से मेल खाएँ।** Swift फ़ाइलें अपने क्षेत्र की मौजूदा naming और
  organization रखती हैं; Node prototype अपनी सीधी ECMAScript module शैली रखता
  है। Commit messages छोटे, imperative सारांश होते हैं, उदाहरण के लिए
  "Fix workspace navigation" या "Add the Chip local chat prototype"।
- **व्यवहार बदलने पर tests जोड़ें या बदलें।** Core और view-model tests `tests/`
  के नीचे हैं; companion के अपने tests `Phone/Tests/` के नीचे हैं। व्यावहारिक हो
  तो सामान्य user workflow से परखें।
- **डेटा को repository के बाहर रखें।** session transcripts, personal chat data,
  secrets, model files या library backups कभी commit न करें। runtime `/data/`
  directory, `.build/`, और `node_modules/` Git-ignored हैं।
- **प्रमाण को sanitized रखें।** issues और comments में नाम, paths, email
  addresses, account जानकारी, credentials, pairing codes और निजी repository
  विवरण हटाएँ। जहाँ हो सके कल्पित text और disposable project इस्तेमाल करें।
- **ईमानदारी से बताएँ।** कोई test, build या verification पास हुआ तभी कहें जब वह
  चला हो और पास हुआ हो; जिन जाँचें आपने असल में चलाईं और जो अभी भी unverified
  हैं, दोनों के नाम लें।

## branch और pull request workflow

सभी बदलाव pull requests से `main` तक पहुँचते हैं: repository की
**Protect Main** ruleset हर बदलाव के लिए default branch पर PR माँगती है और वहाँ
branch deletion तथा force pushes रोकती है।

1. **कोई issue खोलें या खोजें।** Bug reports के लिए
   [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md) इस्तेमाल
   होता है; feature proposals सादे issues हो सकते हैं, जिनमें प्रेरणा, अपेक्षित
   व्यवहार और verification स्पष्ट हो।
2. **साफ़ नाम वाली branch** `main` से बनाएँ, जैसे `local-chat`, `session-menu`,
   या `fix-streaming`। `main` पर सीधे काम कभी न करें।
3. **छोटे, सार्थक commits** करें, हर staged diff देखें और संबंधित जाँचें locally
   चलाएँ (`swift test`, `npm test`, या वे tool scripts जिन पर आपने काम किया
   है)।
4. **pull request खोलें** `main` के विरुद्ध, जिसमें बदलाव, आपकी चलाई गई
   verification और बची हुई सीमाएँ स्पष्ट हों। issue को `Fixes #123` जैसे closing
   keyword से reference करें जब PR उसे पूरा हल करे; issue तभी बंद होता है जब वह
   reference default branch पर पहुँचे।
5. **समीक्षा।** owner PRs की समीक्षा करता है और `main` में merge करता है। पहले के
   बाद approved branch पर pushes सामान्य हैं; force pushes के लिए स्पष्ट approval
   चाहिए। संबंधित threads में review feedback पर जवाब देते रहें।

## security और निजता रिपोर्टिंग

Chipmunk personal data locally रखता है: कोई credentials, transcripts या pairing
codes सार्वजनिक issues, commits या test fixtures में नहीं रहते। संभावित
security या निजता समस्याओं के लिए owner से निजी तौर पर संपर्क करें (जैसा
[bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md) सुझाता है),
पूरे सार्वजनिक issue में विवरण डालने से बेहतर।

## AI योगदान

AI tools विकास में मदद कर सकते हैं। जब आप AI assistant के साथ योगदान करें:

- **हर दावे की जाँच करें जो assistant करे।** build, tests और user workflow
  चलाएँ, और PR description में असली नतीजे बताएँ।
- **बदलावों को समीक्षा योग्य रखें।** एक बड़ी generation के बजाय साफ़ inputs और
  acceptance criteria वाले छोटे टुकड़े माँगें।
- **श्रेय।** AI योगदान को co-author credit से ही स्वीकार किया जाता है, और वह तभी
  जब maintainer स्पष्ट रूप से माँगे; योगदानकर्ताओं को default में co-author credit
  नहीं जोड़ना चाहिए। पूरा विवरण README के
  [विकास में श्रेय](README.md#विकास-में-श्रेय) हिस्से में देखें।

## लाइसेंस

योगदान करके आप सहमत होते हैं कि आपके योगदान project के उसी
[MIT License](../../../LICENSE) के नीचे licensed माने जाएँगे, जिस license के नीचे
यह project है।

## आगे कहाँ जाएँ

- [README](README.md) — फ़ीचर, क्विक स्टार्ट, मॉडल विकल्प और निजता।
- [यूज़र गाइड](../../../docs/User-guide.md) — रोज़मर्रा का इस्तेमाल, मूल
  prototype सहित।
- [Mac roadmap status](../../../docs/Mac-roadmap-status.md) — मौजूदा scope और
  बाकी qualification।
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — development और verification log।
- [Release notes](../../../docs/Release-notes-1.0.0.md) — 1.0.0 preview का
  scope।

<sub>अंग्रेज़ी source commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> से अनूदित; अंग्रेज़ी दस्तावेज़ ही canonical हैं।</sub>
