# Chipmunk में योगदान

<p align="center"><a href="README.md">README</a> · <a href="../../../CONTRIBUTING.md">English</a> · <a href="../../../CONTRIBUTING.ko.md">한국어</a> · <a href="../../../CONTRIBUTING.zh-CN.md">简体中文</a> · <a href="../zh-TW/CONTRIBUTING.md">繁體中文</a> · <a href="../es/CONTRIBUTING.md">Español</a> · <a href="../fr/CONTRIBUTING.md">Français</a> · <a href="../de/CONTRIBUTING.md">Deutsch</a> · <strong>हिन्दी</strong> · <a href="../ar/CONTRIBUTING.md">العربية</a> · <a href="../bn/CONTRIBUTING.md">বাংলা</a> · <a href="../pt-BR/CONTRIBUTING.md">Português (Brasil)</a> · <a href="../id/CONTRIBUTING.md">Bahasa Indonesia</a> · <a href="../ur/CONTRIBUTING.md">اردو</a> · <a href="../ru/CONTRIBUTING.md">Русский</a> · <a href="../ja/CONTRIBUTING.md">日本語</a> · <a href="../pcm/CONTRIBUTING.md">Nigerian Pidgin</a> · <a href="../ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="../README.md">सभी भाषाएँ</a></p>

Chipmunk में योगदान देने की आपकी रुचि के लिए धन्यवाद! यह macOS के लिए
लोकल-फ़र्स्ट AI वर्कस्पेस है; iPhone companion पर काम जारी है। इस गाइड में
बताया गया है कि लोकल build का सेटअप कैसे करें, प्रोजेक्ट की जाँचें कैसे चलाएँ,
और किसी विचार को merge हुए pull request तक कैसे पहुँचाएँ।

Chipmunk स्वतंत्र रूप से विकसित किया जा रहा है। इसका macOS ऐप भरोसेमंद
प्रोजेक्ट में मूल्यांकन के लिए सार्वजनिक प्रीव्यू है, प्रोडक्शन के लिए सत्यापित
रिलीज़ नहीं। नए योगदानकर्ता ध्यान रखें कि कोडबेस लगातार बदल रहा है। बड़े
rewrite के बजाय छोटे, अच्छी तरह परखे गए बदलावों को प्राथमिकता दें।

## योगदान के तरीके

- **दोहराई जा सकने वाली समस्या बताएँ।** इसके लिए
  [बग रिपोर्ट टेम्पलेट](../../../.github/ISSUE_TEMPLATE/bug_report.md) इस्तेमाल करें।
- **नई सुविधा या सुधार सुझाएँ।** किसी issue में उसका मकसद, अपेक्षित व्यवहार
  और उसे सत्यापित करने का तरीका बताएँ।
- **दस्तावेज़ बेहतर बनाएँ।** `docs/`, [यूज़र गाइड](../../../docs/User-guide.md)
  या [README](README.md) में सुधार करें।
- **कोड ठीक करें या नई सुविधा लागू करें।** नैटिव ऐप, साझा core, iPhone companion
  या संरक्षित Node/web प्रोटोटाइप में काम करें।

बड़ा काम शुरू करने से पहले मौजूदा issues देखें, ताकि एक ही समस्या के लिए
दोबारा issue न बने। [मौजूदा दायरा और बाकी सत्यापन](../../../docs/Mac-roadmap-status.md)
और [प्रगति व सत्यापन रिकॉर्ड](../../../V1_PROGRESS.md) भी देखें, ताकि आपका
बदलाव पुराने हो चुके हिस्से के बजाय मौजूदा रोडमैप से मेल खाए।

## पूर्वापेक्षाएँ

macOS ऐप के विकास के लिए नीचे दिया गया सेटअप परखा गया है:

- **Apple silicon वाला Mac**, जिसमें **पूरा Xcode चुना गया हो**। Swift
  toolchain, simulator और `xcodebuild` Xcode से मिलते हैं, अकेले Command Line
  Tools से नहीं।
- ऐप का न्यूनतम deployment target **macOS 13.0** है। अलग-अलग सुविधाओं के लिए
  नए OS, उपयुक्त हार्डवेयर या कनेक्शन की शर्तें हो सकती हैं। उदाहरण के लिए
  Apple Intelligence को macOS 26 या उसके बाद वाला योग्य Mac चाहिए।
- मूल Node/web प्रोटोटाइप चलाने और परखने के लिए **Node.js 20 या उससे नया संस्करण**।
- **Python 3** केवल वैकल्पिक टूल के लिए चाहिए, जैसे पृथक Python runtime
  डाउनलोड करना और build input manifest स्क्रिप्ट।

Windows और Linux ऐप के build मौजूदा सत्यापित सेटअप का हिस्सा नहीं हैं।
साझा core (देखें [आर्किटेक्चर](#आर्किटेक्चर-अवलोकन)) इस तरह व्यवस्थित है कि
भविष्य का साझा C++ या Rust core UI बदले बिना मौजूदा Swift core के साथ काम कर
सके या उसकी जगह ले सके।

## लोकल सेटअप

संगठन की repository क्लोन करें और उसके root से build चलाएँ:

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

ज़रूरी शर्तें पूरी करने वाली नई प्रोफ़ाइल उपलब्ध होने पर Apple का मुफ़्त
on-device मॉडल अपने आप चुन लेती है; इसके लिए सर्वर, API key, खाता या
क्लाउड फ़ॉलबैक नहीं चाहिए। अपनी असली लाइब्रेरी के बजाय अस्थायी लाइब्रेरी से
शुरू करने के लिए (पहले चल रहा Chipmunk process बंद करें):

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

Temporary mode ऐप के डेटा को अलग रखता है; यह OS sandbox नहीं है।

## बिल्ड, रन और टेस्ट कमांड

नीचे दिए गए सभी कमांड repository के root से चलाएँ।

### नैटिव macOS ऐप

```bash
# Swift पैकेज कंपाइल करें और यूनिट टेस्ट चलाएँ। डिज़ाइन की तुलना
# वाले फ़िक्स्चर को छोड़ना यूज़र गाइड और रिलीज़ गाइड में दिए कमांडों
# से मेल खाता है।
swift build
swift test --skip ZZDesignCompareTests

# रिलीज़ के काम से पहले की लोकल सत्यापन जाँच।
# वैकल्पिक नैटिव लेआउट और toolchain फ़िक्स्चर के लिए --help जोड़ें।
bash Tools/qualify-local.sh

# ad-hoc हस्ताक्षर के साथ .app bundle बनाएँ और खोलें।
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

`ChatViewModelOrchestrationTests` में कुछ streaming टेस्ट समय के प्रति
संवेदनशील हैं। इस गाइड के लिए किए गए एक सत्यापन रन में सामान्य समानांतर
टेस्ट के दौरान "time out waiting" त्रुटियाँ मिलीं, लेकिन
`swift test --no-parallel --filter ChatViewModelOrchestrationTests` से उसी
suite के सभी 58 टेस्ट पास हुए। इस suite में एक साथ कई timeout दिखें तो
उन्हें regression मानने से पहले क्रम से दोबारा चलाएँ।

अनुकूलित रिलीज़ candidate के लिए कुछ अतिरिक्त वैकल्पिक चरण हैं: तय संस्करण
का Python runtime डाउनलोड करना (`python3 Tools/IsolatedRunner/prepare-runtime.py
--fetch`), `make-app.sh release --candidate` से build बनाना और
`Tools/verify-candidate.sh` की जाँचें चलाना। ये चरण प्लेटफ़ॉर्म और toolchain
पर निर्भर हैं; पूरा क्रम [README क्विक स्टार्ट](README.md#क्विक-स्टार्ट) और
[Mac रिलीज़ गाइड](../../../docs/Mac-release.md) में दिया है।

### iPhone companion (वैकल्पिक)

iPhone companion एक अलग Xcode प्रोजेक्ट है। बिना हस्ताक्षर वाला build
बनाएँ और simulator पर उसके टेस्ट चलाएँ:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# ज़रूरत हो तो इंस्टॉल किए simulator का डिवाइस नाम और OS बदलें।
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

विवरण के लिए [Phone/README.md](../../../Phone/README.md) देखें। असली
डिवाइस पर इंस्टॉलेशन, हस्ताक्षर और पेयरिंग के लिए मालिक की अलग अनुमति चाहिए।

### Node/web prototype (वैकल्पिक)

मूल प्रोटोटाइप `Legacy/prototype/` में संग्रहित (आर्काइव) है और अब भी वहाँ से उसकी जाँच होती है:

```bash
cd Legacy/prototype
npm start   # loopback host चलाता है (node src/host.js)
npm test    # node --test tests/ चलाता है
```

प्रोटोटाइप की जाँच के नोट
[यूज़र गाइड](../../../docs/User-guide.md#original-nodeweb-prototype) में हैं।

### निरंतर एकीकरण (CI)

इस repository में भुगतान वाला CI नहीं है। सत्यापन लोकल रूप से होता है और
GitHub-hosted runner का शुल्क लगाने वाले workflows नहीं चलाए जाते। ज़रूरी
जाँचें अपनी मशीन पर चलाएँ और बताएँ कि कौन-सी पास हुईं।

## आर्किटेक्चर अवलोकन

- **`Sources/ChipmunkCore/`** — प्लेटफ़ॉर्म से स्वतंत्र लॉजिक: मॉडल, लोकल मॉडल
  कैटलॉग, सेशन स्टोर और inference contracts। अभी यह SwiftUI लाइब्रेरी target
  है। भविष्य में कोई साझा core (C++ या Rust, फ़ैसला अभी खुला है) UI बदले बिना
  इसके साथ काम कर सकेगा या इसकी जगह ले सकेगा।
- **`Sources/ChipmunkApp/`** — सिर्फ़ SwiftUI का macOS इंटरफ़ेस और ऐप के संसाधन।
- **`tests/ChipmunkCoreTests/`** और **`tests/ChipmunkAppTests/`** — core लॉजिक व
  वास्तविक `ChatViewModel`, `SessionStoring` और `OMLXClient` के ज़रिए
  view-model orchestration के unit tests।
- **`Phone/`** — iPhone companion का Xcode प्रोजेक्ट; उसके अपने contract और
  visual fixture tests `Phone/Tests/` में हैं।
- **`Legacy/prototype/`** (`src/`, `public/`, `tests/*.test.js`, `package.json`) —
  मूल Stage-0 Node/web प्रोटोटाइप, जिसे जानबूझकर संग्रहित (आर्काइव) रखा गया है।
  इसकी फ़ाइलें और व्यवहार migration में मार्गदर्शन देते हैं। योजना पर चर्चा
  किए बिना इन्हें हटाएँ या बदलें नहीं।
- **`Tools/`** — build, हस्ताक्षर, योग्यता परीक्षण और सत्यापन की shell व Python
  स्क्रिप्ट, जिनमें `make-app.sh`, `qualify-local.sh` और `verify-candidate.sh` हैं।
- **`docs/`** — गाइड और रिकॉर्ड: [यूज़र गाइड](../../../docs/User-guide.md),
  [रिलीज़ और rollback](../../../docs/Mac-release.md),
  [रोडमैप की स्थिति](../../../docs/Mac-roadmap-status.md),
  [पृथक Python](../../../docs/Isolated-Python.md) व अन्य।
- **`.github/ISSUE_TEMPLATE/`** — [बग रिपोर्ट टेम्पलेट](../../../.github/ISSUE_TEMPLATE/bug_report.md)।

पैकेज Swift Package Manager से बनता है, हाथ से तैयार `.xcodeproj` से नहीं।
इसलिए ऐप को बिना GUI के `swift build` और `swift test` से बनाया और परखा
जा सकता है।

## कोडिंग के नियम

- **छोटे, समीक्षा योग्य बदलाव।** हर pull request में एक सार्थक बदलाव, स्पष्ट
  इनपुट और स्वीकृति की शर्तें रखें। एक बड़ा commit बनाने के बजाय feature
  branch पर समय-समय पर छोटे commits करें।
- **प्लेटफ़ॉर्म UI को साझा लॉजिक से अलग रखें।** SwiftUI पर निर्भर न होने वाला
  नया लॉजिक `ChipmunkCore` में रखें; `ChipmunkApp` इंटरफ़ेस पर केंद्रित रहे।
- **मौजूदा शैली अपनाएँ।** Swift फ़ाइलों के नाम और संगठन उसी क्षेत्र की शैली
  के अनुरूप हों। Node प्रोटोटाइप की सीधी ECMAScript module शैली बनाए रखें।
  Commit message छोटे और क्रियात्मक हों, जैसे "Fix workspace navigation" या
  "Add the Chip local chat prototype"।
- **व्यवहार बदलने पर टेस्ट जोड़ें या अपडेट करें।** Core व view-model टेस्ट
  `tests/` में, companion के टेस्ट `Phone/Tests/` में हैं। जहाँ व्यावहारिक हो
  वहाँ सामान्य यूज़र कार्यप्रवाह से टेस्ट करें।
- **निजी डेटा repository से बाहर रखें।** सेशन ट्रांसक्रिप्ट, निजी चैट डेटा,
  secrets, मॉडल फ़ाइलें या लाइब्रेरी के बैकअप कभी commit न करें। Runtime का
  `/data/` डायरेक्ट्री, `.build/` और `node_modules/` Git में ignore किए गए हैं।
- **प्रमाण से संवेदनशील जानकारी हटाएँ।** Issues व comments से नाम, पाथ,
  ईमेल पते, खाता जानकारी, credentials, पेयरिंग कोड और निजी repository के
  विवरण हटाएँ। जहाँ संभव हो, काल्पनिक टेक्स्ट और अस्थायी प्रोजेक्ट इस्तेमाल करें।
- **ईमानदारी से रिपोर्ट करें।** टेस्ट, build या सत्यापन के पास होने का दावा तभी
  करें जब वह चला हो और पास हुआ हो। वास्तव में चलाई गई जाँचें और बाकी अपुष्ट
  जाँचें दोनों बताएँ।

## Branch और pull request का कार्यप्रवाह

हर बदलाव pull request के ज़रिए `main` तक पहुँचता है। Repository का
**Protect Main** ruleset डिफ़ॉल्ट branch में हर बदलाव के लिए PR अनिवार्य
करता है और वहाँ branch deletion व force push रोकता है।

1. **Issue खोलें या मौजूदा issue खोजें।** बग के लिए
   [बग रिपोर्ट टेम्पलेट](../../../.github/ISSUE_TEMPLATE/bug_report.md) इस्तेमाल
   करें। नई सुविधा के लिए सामान्य issue में मकसद, अपेक्षित व्यवहार और सत्यापन
   का तरीका लिखा जा सकता है।
2. **स्पष्ट नाम वाली branch बनाएँ।** इसे `main` से बनाएँ, जैसे `local-chat`,
   `session-menu` या `fix-streaming`। सीधे `main` पर कभी काम न करें।
3. **छोटे, सार्थक commits करें।** हर staged diff देखें और ज़रूरी जाँचें लोकल
   मशीन पर चलाएँ (`swift test`, `npm test` या बदली गई टूल स्क्रिप्ट)।
4. **`main` के लिए pull request खोलें।** बदलाव, वास्तव में चलाए गए सत्यापन और
   बची सीमाएँ बताएँ। PR issue को पूरी तरह हल करता है तो `Fixes #123` जैसे
   closing keyword से issue का संदर्भ दें। issue तभी बंद होता है जब वह संदर्भ
   डिफ़ॉल्ट branch में पहुँचता है।
5. **समीक्षा।** मालिक PR की समीक्षा करके उसे `main` में merge करते हैं। मंज़ूर
   branch में पहले push के बाद सामान्य pushes किए जा सकते हैं। force push के
   लिए स्पष्ट मंज़ूरी चाहिए। संबंधित threads में समीक्षा के सुझावों पर जवाब देते
   रहें।

## सुरक्षा और निजता संबंधी समस्याएँ बताना

Chipmunk निजी डेटा लोकल रखता है। सार्वजनिक issues, commits या टेस्ट फ़िक्स्चर
में credentials, बातचीत के ट्रांसक्रिप्ट या पेयरिंग कोड न डालें। सुरक्षा या
निजता की संभावित समस्या हो तो पूरे विवरण वाला सार्वजनिक issue खोलने के बजाय
मालिक से निजी तौर पर संपर्क करें, जैसा
[बग रिपोर्ट टेम्पलेट](../../../.github/ISSUE_TEMPLATE/bug_report.md) सुझाता है।

## AI योगदान

AI टूल विकास में मदद कर सकते हैं। AI सहायक के साथ योगदान देते समय:

- **सहायक के हर दावे की पुष्टि करें।** Build, टेस्ट और यूज़र कार्यप्रवाह चलाएँ
  और PR विवरण में वास्तविक नतीजे बताएँ।
- **बदलावों को समीक्षा योग्य रखें।** एक साथ बहुत सारा कोड बनवाने के बजाय
  स्पष्ट इनपुट और स्वीकृति की शर्तों वाले छोटे हिस्से माँगें।
- **श्रेय।** अनुरक्षक के स्पष्ट अनुरोध पर ही AI योगदान के लिए co-author credit
  दिया जाता है; योगदानकर्ता इसे डिफ़ॉल्ट रूप से न जोड़ें। पूरा विवरण README
  के [विकास में श्रेय](README.md#विकास-में-श्रेय) खंड में है।

## लाइसेंस

योगदान देकर आप सहमत होते हैं कि आपका योगदान भी प्रोजेक्ट के
[MIT License](../../../LICENSE) के अंतर्गत लाइसेंस होगा।

## आगे कहाँ जाएँ

- [README](README.md) — फ़ीचर, क्विक स्टार्ट, मॉडल विकल्प और निजता।
- [यूज़र गाइड](../../../docs/User-guide.md) — रोज़मर्रा का इस्तेमाल, मूल
  prototype सहित।
- [Mac roadmap status](../../../docs/Mac-roadmap-status.md) — मौजूदा scope और
  बाकी qualification।
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — development और verification log।
- [Release notes](../../../docs/Release-notes-1.0.0.md) — 1.0.0 preview का
  scope।

<sub>मूल अंग्रेज़ी commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> से अनूदित; अंग्रेज़ी दस्तावेज़ ही प्रामाणिक संदर्भ हैं।</sub>
