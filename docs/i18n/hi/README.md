<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Chipmunk ऐप का आइकन" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>आपके मॉडल। आपका workspace। आपके फ़ैसले।</strong></p>

<p align="center">macOS के लिए एक local-first AI workspace, जिसका iPhone companion विकास में है।</p>

<p align="center">
  <a href="#क्विक-स्टार्ट">क्विक स्टार्ट</a> ·
  <a href="#वर्कस्पेस">फ़ीचर</a> ·
  <a href="#मॉडल-विकल्प">मॉडल</a> ·
  <a href="../../../docs/User-guide.md">यूज़र गाइड</a> ·
  <a href="#प्रोजेक्ट-स्थिति">प्रोजेक्ट स्थिति</a> ·
  <a href="CONTRIBUTING.md">योगदान</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">सूची</a></p>

Chipmunk रोज़मर्रा की बातचीत, personal assistants, documents और approval-first
coding को एक ही native ऐप में साथ लाता है। अपने Mac पर एक मॉडल इस्तेमाल करें,
अपना काम locally व्यवस्थित रखें, और host उपलब्ध होने पर paired device से काम
जारी रखें। कौन-सी files, accounts और operations assistant तक पहुँच सकते हैं,
यह आप चुनते हैं।

> **Development status:** macOS 1.0.0 (100) GitHub पर New Year Preview के रूप
> में उपलब्ध है, और यह trusted-project तथा owner-operated मूल्यांकन के लिए है।
> यह customer-qualified या notarized production release नहीं है। iPhone
> companion के पास simulator और unsigned-build verification है; installation
> और real-device pairing के लिए अब भी qualification बाकी है।

## क्विक स्टार्ट

### macOS

पहले से build किया हुआ Mac ऐप है? उसे खोल लीजिए। एक नई eligible profile
उपलब्ध होने पर Apple के मुफ़्त on-device मॉडल को अपने आप चुनती है — किसी
server, API key, account या cloud fallback के बिना। अगर वह उपलब्ध न हो तो
Chipmunk कारण बताता है और स्पष्ट local-server setup देता है; मॉडल के बिना भी
chats, artifacts और project files देखना जारी रहता है।

source से build करने के लिए full Xcode select होना ज़रूरी है, और परखे गए local
package के लिए एक Apple silicon Mac चाहिए। ऐप का न्यूनतम macOS deployment
target 13.0 है; अलग-अलग features के लिए OS, hardware या connection की अपनी
शर्तें हैं।

repository root से:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

optimized local candidate build करने और verify करने के लिए (सहित वैकल्पिक,
अलग से restricted Python worker):

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

local startup diagnostic एक disposable profile खोलकर synthetic loopback stream
पर चलता है, जिसमें saved history और reported tokens भी शामिल हैं। यह किसी मॉडल
या असली provider account से नहीं पूछता। opt-in native layout और local
toolchain fixtures के लिए `bash Tools/qualify-local.sh --help` इस्तेमाल करें।

pinned Python runtime को explicit build step लाता है, ऐप इस्तेमाल करते समय
नहीं। bundled candidate के लिए isolated checks में Python install करने की
ज़रूरत नहीं। सामान्य ऐप भी उस वैकल्पिक cache के बिना build हो सकता है।

disposable library से शुरू करें (पहले चल रहा कोई Chipmunk process बंद करें):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode ऐप का डेटा अलग रखता है; यह OS sandbox **नहीं** है। वैकल्पिक
[isolated Python check](../../../docs/Isolated-Python.md) एक अलग
App Sandbox-restricted worker है, जो केवल उसी build में मिलता है जिसमें
verified runtime bundle हो। यह एक disposable copy में ठीक-ठीक समीक्षित एक
synchronous unittest चलाता है। यह मूल project में कभी नहीं लिखता और सामान्य
trusted check पर लौटता नहीं। बाकी project runs में सामान्य Mac permissions
बनी रहती हैं।

installation, rollback और समर्थित systems के लिए
[Mac release guide](../../../docs/Mac-release.md) पढ़ें। सार्वजनिक preview एक
ZIP के रूप में मिलती है, जिसके साथ मेल खाता checksum होता है — कोई notarized
installer नहीं।

### GitHub रिलीज़ इंस्टॉल करना

मौजूदा preview का ZIP और उसका मेल खाता SHA-256 checksum
[official GitHub Releases page](https://github.com/ChipmunkLabs/chipmunk/releases)
से उतारें। परखा गया Mac package Apple silicon (arm64) है; macOS 13.0 उसका
deployment target है, यह गारंटी नहीं कि हर feature उस OS पर चलेगा। Apple
Intelligence के लिए macOS 26 या उसके बाद वाला eligible Mac चाहिए।
**Developer ID-signed और Apple-notarized** रिलीज़ को ही तरजीह दें।

Mac पर archive को उसी रिलीज़ के checksum से verify करें (उदाहरण के लिए,
Downloads में Terminal खोलकर `shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`
चलाएँ, और उस उदाहरण की जगह उतारी गई checksum की फ़ाइल का नाम रखें)। मान अलग
हों तो install न करें। verified ZIP पर double-click करके उसे extract करें, फिर
पूरा `Chipmunk.app` bundle Applications में ले जाएँ। पुराना build बदल रहे हों
तो Chipmunk बंद करें, अपनी library का backup लें, और नया खोलने से पहले पुराने
ऐप की एक copy रख लें।

साफ़ लेबल वाली local या community preview ad-hoc signed हो सकती है,
Apple-notarized नहीं। macOS चेतावनी दे सकता है कि वह developer को verify नहीं
कर पा रहा। मेल खाता checksum download की जाँच प्रकाशित checksum से करता है;
यह अपने आप में प्रकाशक पर भरोसा साबित नहीं करता।

बस तभी ऐप खोलकर देखें जब आपको source पर भरोसा हो और download verify हो चुका
हो; फिर [Apple के per-app approval निर्देश](https://support.apple.com/en-us/102445)
मानें और वह विकल्प उपलब्ध हो तो **System Settings → Privacy & Security → Open
Anyway** चुनें। यह वैकल्पिक है, notarized builds के लिए ज़रूरी नहीं, और ऐप को
Apple-trusted नहीं बनाता। Gatekeeper बंद न करें और malware warning को override
न करें। संदेह हो तो source से build करें या notarized रिलीज़ का इंतज़ार करें।

Settings → Help & shortcuts में एक वैकल्पिक **Check for updates** बटन है। यह
आपके दबाने पर ही GitHub पर नई सार्वजनिक stable रिलीज़ देखता है, कोई update
download या execute नहीं करता, और आपकी GitHub credentials इस्तेमाल नहीं
करता। Preview/prerelease versions इस stable-release जाँच में शामिल नहीं हैं;
previews के लिए Releases page हाथ से देखें। सार्वजनिक रिलीज़ें local review
candidates से अलग रहती हैं। Maintainers अलग Apple-notarized build और
वैकल्पिक protected GitHub workflow के लिए
[release signing guide](../../../docs/Release-signing.md) इस्तेमाल कर सकते हैं।

### iPhone companion

Xcode में [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) खोलें।
simulator tests और unsigned generic iOS build के लिए
[iPhone companion guide](../../../Phone/README.md) देखें। असली iPhone
installation, signing और private-device pairing अलग, owner-approved कदम हैं।

## वर्कस्पेस

design references और synthetic interface previews के लिए
[native desktop feature and release review](../../../docs/Desktop-product-research.md)
देखें, और नए native screenshots तथा verification scope के लिए
[integrated product sprint](../../../docs/Sustained-product-sprint.md) देखें।

| फ़ीचर | आप क्या कर सकते हैं |
| --- | --- |
| Chat | Stream जवाब, सटीक local context चुनें, saved turn से branch करें, messages bookmark करें, keyboard से chats बदलें, read-only reference windows खोलें, drafts recover करें और Sections के भीतर Projects group करें। |
| Chip | chat, coaching, quiz और brainstorm modes वाला personal assistant। Saved threads provider के हिसाब से अलग रहते हैं। |
| MiniChips | shared rooms या direct messages में नाम वाले teammates के साथ काम करें। क्रम में स्वतंत्र review करें, या compatible local API पर सीमाबद्ध parallel batches स्पष्ट रूप से चुनें, फिर synthesizing करके attributable task reports save करें। |
| Code | index की हुई files/symbols खोजें, local Git commits और सटीक diffs देखें, सीधा reviewed multi-file source plan बनाएँ, guided coding task setup recover करें, edits का preview देखें, और असली exit तथा देखे गए test प्रमाण के साथ named check runs approve करें। |
| Code Review | local और GitHub pull-request diffs देखें, revisions की तुलना करें, line-level notes लें और local-model review माँगें। |
| Artifacts | native source/preview split editing, local Find और outline, चुने गए text के reviewed revisions, project/tag filters और related-artifact links, source-backed memos और citation review, checklist progress, सीमाबद्ध Markdown/CSV table editing, version history और text, print-style PDF, portable single-artifact exports, या चुने गए multi-artifact packets। |
| Schedule | local sources, time zones और quiet hours वाले reviewed personal routines बनाएँ, inbox देखें, वैकल्पिक रूप से automatic runs रोकें या सामान्य macOS result notifications चालू करें। |
| Activity | एक ही local page से लंबित review, task, result और हाल के local-receipt destinations खोलें, या copy, Artifact या Chip draft के लिए चुने हुए digest की समीक्षा करें। |
| Device Link | Mac या iPhone को स्पष्ट रूप से pair करें, live activity और ठीक-ठीक offered diffs देखें, drafts की तुलना करें, पूरा किया गया saved text स्पष्ट रूप से साझा करें, और सीमाबद्ध memory-only cached reads इस्तेमाल करें। Coding Monitor, full read-only और control grants अलग हैं। |
| Menu bar, Scratchpad और Desktop Chip | workspace shortcuts खोलें, मॉडल की स्थिति, local usage और redacted शेष activity देखें, चुना हुआ Scratchpad text संपादित करें, वैकल्पिक रूप से on-device dictation इस्तेमाल करें और floating companion चालू करें। |
| Stats | असली requests, उपलब्ध होने पर provider द्वारा बताए गए input/output tokens, per-route usage, rolling 24-घंटे/7-दिन के totals, और अगले slot की timing वाला वैकल्पिक app-level request cap। |
| Storage और backups | categorized storage मापें, योग्य पुराने read results या intermediate Artifact versions की सफ़ाई का preview देखें, और local library का backup या restore करें। कोई automatic deletion नहीं। |

**रोज़मर्रा के shortcuts:** `⌘N` chat शुरू करता है, `⌘F` मौजूदा बातचीत में text
ढूँढता है, `⌘G` और `⇧⌘G` matches के बीच घुमाते हैं, `⌘K` commands खोलता है,
`⌥⌘J` chats बदलता है, और `⌥⌘F` chats, artifacts, मौजूदा provider की Chip
बातचीत, MiniChips rooms और schedule में शामिल saved local workspace को खोजता
है। reference डालने से पहले file बटन या `@file` से text, locally extract किया
गया PDF text या on-device image OCR का preview देखें। केवल समीक्षित text
डाला जाता है; मूल document/image कभी चुपचाप upload नहीं होती। key-based cloud
routes अलग से सटीक image preview और one-use upload review देते हैं। Binaries
normalize हो जाते हैं और chat history में नहीं रहते। समीक्षित references या
teammates चुनने के लिए `@` और actions या prompt templates के लिए `/` इस्तेमाल
करें। chat या MiniChips में **Saved prompts** (bookmark icon) खोलकर अपने
fill-in workflows बनाएँ और दोबारा इस्तेमाल करें, भरी गई text का preview देखें
और उसे भेजे बिना डालें। project chat में note icon प्रति-project brief खोलता
है; context review बटन से उसी सटीक revision को एक local जवाब में स्पष्ट रूप से
शामिल करें। Cloud review में brief का अलग unchecked control होता है। सामान्य और linked
sends में वह अपने आप शामिल नहीं होता।

optional tools चुनें और क्रम बदलें **Settings → Sidebar** या
**More → Customize sidebar** में। सामान्य More menu में केवल छिपे हुए tools और
customization action रहते हैं।

Settings `⌘,` से खोलें। **General** में अपना पसंदीदा send shortcut, वैकल्पिक
default reply instructions, text size, reading width, launch behavior और live
reply following सहेजे जाते हैं। **Local models** में एक स्पष्ट loopback-only server
catalog finder शामिल है; **Cloud models** वैकल्पिक API routes चलाता है; **Usage &
limits** असली दर्ज usage और वैकल्पिक local request cap दिखाता है।
**Privacy & access** से plugin grants, paired devices और schedules सीधे खुलते
हैं, जबकि **Data & backup** library की जगहें और recovery सँभालता है। Menu bar
panel में तेज़ workspace actions, सुरक्षित मॉडल status सारांश, हाल का usage,
setup या reconnection ज़रूरत पर सीधे मॉडल settings, और Desktop Chip
show/hide controls हैं। custom accent color **Settings → Appearance** में
चुनें, या सीमाबद्ध, data-only `.chiptheme` फ़ाइल को light/dark contrast preview
के साथ import/export करें। **Menu bar & Chip** में classic Pixel mascot,
पूरे बदन वाला Plush Chip चुनें, या अपनी local library में अधिकतम आठ personal
PNG/JPEG images import करें। मौजूदा Pixel selections बनी रहती हैं। Personal
images में कोमल movement और status markers होते हैं।

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="बारह activity poses में मूल पूरे बदन वाला Plush Chip" />
  <br /><sub>native renderer से Plush Chip की activity states।</sub>
</p>

sidebar में **Sections → Projects → chats** व्यवस्थित करें। एक section बनाएँ,
फिर उसके भीतर projects बनाएँ या ले जाएँ; बिना section वाले projects Sections
क्षेत्र के भीतर ही रहते हैं। standalone chats सीधे किसी section के हो सकते हैं।
Pinned या archived chats को display में प्राथमिकता मिलती है। section हटाने पर
उसके projects, conversations, drafts, folder links या permission policy कभी
delete नहीं होते।

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats, जो उदाहरण request counts, tokens और वैकल्पिक rolling usage limit दिखाता है" />
  <br /><sub>dark mode में Stats, synthetic उदाहरण usage के साथ।</sub>
</p>

Stats में दर्ज किए गए प्रयासों और पूरे हुए नतीजों के लिए सुलभ rolling activity
chart है, किसी अनुमानित provider account quota के लिए नहीं।

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="Native rolling usage activity chart, जो पूरे हुए और दर्ज अन्य प्रयास दिखाता है" />
  <br /><sub>असली native usage activity, synthetic दर्ज प्रयासों के साथ।</sub>
</p>

**Data &amp; backup → Optimize library storage** योग्य पुराने scheduled
results और intermediate artifact revisions का preview दिखाता है। हर category
की अलग पुष्टि है; इस फ़ीचर से मौजूदा chats, artifacts, project files,
credentials और वहाँ के backups delete नहीं होते।

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="Native library storage optimization review, जिसमें योग्य पुराने scheduled results और artifact revision विकल्प ठीक-ठीक दिखते हैं" />
  <br /><sub>असली local storage review, disposable synthetic records के साथ।</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="खोजने योग्य Chipmunk Settings, जिसमें workspace, model, privacy और library categories हैं" />
  <br /><sub>Settings: आम वरीयताएँ एक ही जगह उपलब्ध हैं।</sub>
</p>

controls, shortcuts, अलग-अलग फ़ीचर और सीमाओं के लिए
[workspace यूज़र गाइड](../../../docs/User-guide.md#workspace) देखें।

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="एकीकृत local workspace search, synthetic document और task नतीजों के साथ" />
  <br /><sub>Workspace search निजी रूप से चलता है और किसी मॉडल call का इस्तेमाल नहीं करता।</sub>
</p>

**Chip personal notes:** वैकल्पिक, चुने गए provider के लिए owner-लिखित local
वरीयताएँ। notes की समीक्षा/संपादन करें और उन्हें अगले एक Mac जवाब में स्पष्ट रूप से
शामिल करें; कोई automatic memory mining, cross-provider sharing या
remote-device grant नहीं।

### MiniChips Team review

MiniChips room में **Team review** इस्तेमाल करके कई स्वतंत्र contributors और,
वैकल्पिक रूप से, अलग अंतिम synthesizer चुनें। हर एक को वही brief मिलता है,
पिछली रिपोर्टों से प्रभावित हुए बिना; फिर synthesizer पूरे हुए योगदानों को जोड़ता
है और असहमति या बाकी verification बताता है। भेजने से पहले recipient plan की
समीक्षा करें, अधूरे काम को रोकें या फिर चलाएँ, और Artifacts में attributable
task report save करें। local HTTP routes एक समय में दो या तीन स्वतंत्र
requests स्पष्ट रूप से चला सकते हैं; compatible server उन्हें कतार में लगा सकता है। Apple
Intelligence serial execution इस्तेमाल करता है। आंशिक batch कभी अपने आप दोबारा
नहीं चलता और अधूरी रिपोर्टों को synthesizing नहीं करता। retry मूल parallel
route और profile की जाँच करता है।

सामान्य sequential handoffs और निजी teammate बातचीत पहले की तरह उपलब्ध हैं।
structured team reviews में retry मूल turn profiles और मॉडल बरकरार रखता है।
अधूरे teammate की भूमिका, निर्देश या हल किया गया मॉडल बदल गया हो तो वे विकल्प
वापस लाएँ या नई review शुरू करें। सामान्य sequential handoff अधूरे काम के लिए
मौजूदा profiles/मॉडल ले सकता है, इसलिए runs की तुलना से पहले report attribution
देखें। [MiniChips workflow guide](../../../docs/User-guide.md#minichips).

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="तीन चुने हुए teammates, एक स्वतंत्र review plan और एक draft task वाला MiniChips team room" />
  <br /><sub>synthetic task text और local model labels वाला MiniChips review plan।</sub>
</p>

### प्रमाण के साथ कोडिंग

नए chat से **Code** (⌘6) आज़माएँ। **Create practice project…** दो छोटी Python
चुनौतियाँ देता है। **Count pages** चुनें, temporary folder में हर फ़ाइल देखें,
फिर **Review guided repair** चुनें। पाँच-पाँच entries वाले पन्नों पर ग्यारह
records को तीन पन्नों की ज़रूरत होनी चाहिए। baseline देखें कि मूल कोड कहाँ एक
खो देता है।

अपने भरोसेमंद folder के लिए **More → Code → Guided coding task** खोलें।

1. project, संबंधित मौजूदा फ़ाइलें और एक समर्थित named check चुनें।
2. सटीक command देखें और baseline run approve करें।
3. बदलाव draft करें, या local model को केवल अपने समीक्षित source snapshots और
   असली test-output excerpt से replacements सुझाने दें।
4. हर diff देखें। योग्य Python प्रस्तावों के लिए **Test a copy…** लिखने से पहले
   bundled restricted worker में एक protected unittest चलाने देता है। आप editor
   पर लौट सकते हैं या edit को स्पष्ट रूप से लागू कर सकते हैं।
5. verification run अलग से approve करें। असली exit status देखें और यह भी कि
   runner ने चलाई गई tests बताई या नहीं। शून्य मेल खाती tests या बिना पुष्टि
   हुई output count समर्थित named check नहीं है। वह fail हो तो, जहाँ प्रमाण
   सहारा दे, अधिकतम तीन owner-controlled repair rounds उपलब्ध हैं।

**Save checkpoint… → Minimal JSON** commands, paths, logs, goals या project
text के बिना फ़ाइल संख्याएँ और देखे गए नतीजे दर्ज करता है। **Preview receipt…**
वही सारांश दिखाता है जो iPhone companion offline पढ़ सकता है। export एक बीते
हए run का वर्णन करता है; चलाने, संपादित करने या pair करने की कोई authority नहीं
ले जाता।

Code-specific settings से आप project bytes बदले बिना font size, syntax colors,
line number gutter और default indentation ढाल सकते हैं।

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="Native Code settings, जिसमें font size, gutter, syntax और indentation controls हैं" />
  <br /><sub>native Code editor वरीयताएँ, synthetic source के साथ कैप्चर की गईं।</sub>
</p>

native Code workspace में tabs, syntax-colored source और line numbers, Find,
indentation तथा native undo/redo वाला working-copy editor है। working copy
सहेजने पर सटीक diff खुलता है; यह चुपचाप project नहीं बदलता। Guided task एक
repair दिखाने से पहले स्पष्ट रूप से समीक्षित named test या योग्य isolated Python
observation माँग सकता है।

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="Native Chipmunk Code workspace, जिसमें guided task, file tabs, syntax-colored source और स्पष्ट review controls हैं" />
  <br /><sub>असली native Code workspace, disposable synthetic source के साथ कैप्चर किया गया।</sub>
</p>

Code में यह भी है — मौजूदा project folder के भीतर एक समीक्षित source/text फ़ाइल
का सीधा नया निर्माण, पहचाने गए diagnostic navigation, और जहाँ सहेजी फ़ाइल versions
अभी भी मेल खाते हैं वहाँ journal-backed multi-file recovery/undo।

edit journal सटीक-version recovery और सहेजे गए edits का undo सँभालता है।
Guided task recovery देखे गए goal/path/runner setup, सीमाबद्ध receipts और file
fingerprints सहेजता है; setup restore करने के लिए फिर भी नई source review और
baseline चाहिए। कोई पिछली approval दोबारा इस्तेमाल नहीं होती। **Plan** केवल
समीक्षित candidates माँगता है, स्पष्ट source preview के साथ। **Git history**
read-only local commit/branch तुलनाएँ और सीमाबद्ध, source-free copy summaries
देता है; **Working changes** अलग से समीक्षित index-only unstage और सटीक saved
undo देता है, disk files बदले बिना। **Project Search** सटीक-version
text/symbol navigation देता है।

मॉडल के सुझाने भर से कुछ लागू या दोहराया नहीं जाता। check runner समर्थित command
presets इस्तेमाल करता है, कोई मनमानी model-generated shell commands नहीं।
Project scripts आपकी account की permissions से चलते हैं; checks केवल भरोसेमंद
projects में चलाएँ। बदलाव और test नतीजे ख़ुद देखें।

Gradle और Maven checks के लिए compatible local JDK और executable runner या
समर्थित project wrapper चाहिए। Rust और Go checks offline dependency settings
इस्तेमाल करते हैं; pytest के लिए installed runner और स्पष्ट root configuration
चाहिए। .NET VSTest और build-only presets के लिए कोई अस्पष्टता न रखने वाला root
manifest और पहले restore किए dependencies चाहिए। Offline flags network sandbox
नहीं हैं; build code और wrapper bootstrap Mac account की permissions रखते हैं।

[Real-task coding guide](../../../docs/Coding-real-task-guide.md) ·
[मौजूदा roadmap और benchmark plan](../../../docs/ROADMAP-delivery-audit.md) · [Reproducible coding comparison fixtures](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

मौजूदा implementation Code में **Subagents** जोड़ती है, जो स्पष्ट रूप से चुने गए source
snapshots (अधिकतम छह फ़ाइलें, 48 KB) के guided review के लिए है। 2–6 अलग
reviewer भूमिकाएँ चुनें, sources और प्रस्तावित call count देखें, फिर सीमाबद्ध
review approve करें। हर भूमिका को स्वतंत्र context मिलता है। Apple Intelligence
serially चलता है; compatible local HTTP route पर दो या तीन contributor की wave
स्पष्ट रूप से चुनें। server requests कतार में लगा सकता है। वैकल्पिक synthesis तभी चलता
है जब सभी ज़रूरी contributors सफल हों। review रोकें या उसका attributed नतीजा
Artifacts में save करें। 24 तक scoped reports completed और interrupted स्थिति के
साथ locally checkpoint होते हैं, inspect/rename/delete और स्पष्ट Artifact export
के साथ — कभी automatic replay नहीं। Subagents tests नहीं चलाते, फ़ाइलें संपादित
नहीं करते, tools नहीं बुलाते, messages नहीं भेजते और बाहरी writes नहीं करते।
local fixture tests और एक असली Apple on-device reviewer/synthesis task ने
स्वतंत्र calls और artifact handoff verify किए। मॉडल की खोजें फिर भी मानव
सत्यापन माँगती हैं। Parallel reviews अलग streams और टिकाऊ आंशिक checkpoints
देते हैं, automatic retry या गति की गारंटी नहीं। यह autonomous coding नहीं है
और OpenCode/Grok parity का प्रमाण भी नहीं।

## मॉडल विकल्प

| मॉडल source | Setup | inference कहाँ चलता है |
| --- | --- | --- |
| Apple Intelligence | मॉडल picker में Apple Intelligence select करें, जब वह उपलब्ध हो। | Mac पर Apple का on-device system model |
| Compatible local models | एक loopback OpenAI-compatible server जोड़ें (उदाहरण के लिए oMLX, Ollama या LM Studio) और मॉडल चुनें। | आपका चुना हुआ local server |
| OpenAI / Anthropic / Gemini / Grok API | अपना API key दें और हर प्रस्तावित cloud request देखें। वैकल्पिक रूप से इस Mac पर Keychain में key याद रखें; दोबारा स्पष्ट रूप से reconnect करें। | चुना गया बाहरी provider; शुल्क लग सकते हैं |

Chipmunk के local oMLX/Qwen और Apple on-device workflows verify हो चुके हैं।
server, मॉडल और tool की संगतता चुने गए runtime पर निर्भर है; यह तालिका यह नहीं
सूचित करती कि हर मॉडल या configuration qualified है। Cloud requests वैकल्पिक हैं,
और local inference से किसी भुगतान वाले route पर अपने आप बदलाव नहीं होता। वैकल्पिक
Gemini और Grok text routes तथा प्रति-provider याद रखी गई key का workflow local
synthetic transports से verify हुए हैं, live भुगतान वाले accounts से नहीं। Chat
subscriptions से API access अपने आप नहीं मिलता।

**Apple on-device usage:** Apple local मॉडल के लिए
[प्रति-request inference शुल्क नहीं बताता](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/),
और कोई निश्चित foreground message allowance प्रकाशित नहीं है।
[System conditions काम को rate-limit कर सकती हैं](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977).
Chipmunk के built-in Apple route के लिए अलग API key नहीं चाहिए। उसके लिए macOS 26
या उसके बाद, eligible Mac, चालू Apple Intelligence और उसके language assets तैयार
होंना ज़रूरी है। Context size, भाषा समर्थन, मॉडल की उपलब्धता, system resources और
concurrency फिर भी सीमाएँ लगाते हैं। यह असीमित context या बिना रुके generation की
गारंटी नहीं है, और Chipmunk इस फ़ीचर के लिए Apple के Private Cloud Compute route
का इस्तेमाल नहीं करता।

[मॉडल setup, credentials और billing विवरण](../../../docs/User-guide.md#model-choices)

Chipmunk द्वारा दर्ज की गई संख्याएँ, provider के बताने पर असली token usage, और
चुनने योग्य rolling request limit देखने के लिए **More → Stats** (या `/stats`)
खोलें। अनजान provider quotas या allowance नवीनीकरण समय अनजाने ही रहते हैं; app
cap बदलने से बाहरी subscription, bill या provider limit नहीं बदलती।

## Plugins

Extensions स्पष्ट project grants और service connections इस्तेमाल करते हैं।
समीक्षित writes की permission searches से अलग है और वे one-use फ़ैसले हैं।

| Integration | उपलब्ध workflows |
| --- | --- |
| GitHub | issues/PRs खोजें और diffs देखें; authorized GitHub CLI connection से समीक्षित issue creation और issue/PR comments। |
| Gmail | threads खोजें; drafts देखें और बनाएँ, या authorized manual token से एक recipient वाली email की स्पष्ट रूप से पुष्टि करें।
| Slack | अनुमत messages खोजें; अपने सदस्य वाले मौजूदा, non-shared channel में एक अलग message देखें और पोस्ट करें। |
| Linear | issues खोजें; authorized team में एक issue देखें और बनाएँ। |
| Sentry | organization errors खोजें; जुड़े हुए organization में एक issue comment देखें और जोड़ें। |
| Context7 | library documentation और examples देखें। |
| Brave Search | web result links और snippets लाएँ। |

account configure करने से पहले
[service table और connection guide](../../../docs/User-guide.md#plugins) पढ़ें।
हर write के लिए स्पष्ट project-level grant, provider permissions वाला मौजूदा
owner-प्रदत्त token (या authorized GitHub CLI login), और सटीक, एक-बार की approval
चाहिए। Chipmunk अपने आप broader permissions नहीं माँगता। Search-only connections
read-only रहते हैं; Brave और Context7 में write actions नहीं हैं। Bulk sends,
Slack DMs/shared-channel posts, मनमानी API mutations, PR review submission और
अन्य अनलेखित writes समर्थित नहीं हैं। live provider-account qualification फिर भी
अलग है।

एक अलग native **Plugins → On this Mac · Calendar & Reminders** adapter स्पष्ट OS
authorization, सीमाबद्ध local agenda review और अलग-अलग approve की गई
event/reminder creation सँभालता है। यह मौजूदा items को edit/delete नहीं करता और
invitations नहीं बनाता। चुने गए calendar accounts बाहर से sync हो सकते हैं; OS
permission और live account व्यवहार की अब भी qualification बाकी है।
[native agenda guide](../../../docs/User-guide.md#native-calendar-and-reminders)
देखें।

अपने extensions के लिए **Plugins → Manage custom plugins…** खोलकर एक local
loopback HTTP MCP server register करें, उसके advertised tools खोजें, पूरा
descriptor और सटीक JSON arguments देखें, और एक call स्पष्ट रूप से approve करें। local
protocol path एक disposable echo server और fixture tests दोनों से verify हुआ है।
यह कोई generic remote connector या automatic tool runner नहीं है; custom servers
को उनका मालिक ही चालू करता है, और उनके अपने actions दूसरी files या networks तक
पहुँच सकते हैं। कोई मनमानी headers या automatic tool calls नहीं।

## डेटा, निजता और अनुमतियाँ

- local routes आपका चुना हुआ host और local library इस्तेमाल करते हैं। Cloud
  requests और plugin searches स्पष्ट रूप से अपने destinations बताते हैं।
- project folder जोड़ने से मॉडल तक बिना शर्त पहुँच नहीं मिलती। उन्हें भेजने से
  पहले फ़ाइल सामग्री या चुने हुए excerpts देखें।
- Device Link locally बँधता है; किसी भी remote access के लिए आपका अपना निजी
  connection, मेल खाता fingerprint और स्पष्ट device grant चाहिए।
- Scheduled काम तभी चलता है जब Chipmunk खुला हो और उसका Mac उपलब्ध हो।
- मॉडल output और tool results को authorization या पूरे हुए काम का प्रमाण नहीं
  माना जाता।

### लाइब्रेरी के बीच artifact ले जाना (qualification लंबित)

किसी artifact के options menu से **Export portable artifact…** इस्तेमाल करें।
मौजूदा title, type और text export करें; वैकल्पिक रूप से saved versions या copied
source evidence भी शामिल करें। अलग `.chipartifact` copy encrypted नहीं है, इसलिए
चुने गए fields और destination देख लें। Artifacts में
**Transfer → Import portable artifact…** चुनें, preview देखें और उसे नए unlinked
artifact के रूप में import करें। मौजूदा artifacts कभी overwrite नहीं होते, और
उस copy में project access, pins, local identities या provider credentials नहीं
होते। सामान्य editors के लिए plain-text export पहले की तरह उपलब्ध है।

संबंधित document collection के लिए **Transfer → Export artifact packet…** चुनें
और 2–20 artifacts स्पष्ट रूप से check करें। मौजूदा text देखें और वैकल्पिक रूप से saved
versions, copied source notes तथा checked documents के बीच संबंध शामिल करें; ये
तीनों अतिरिक्त विकल्प default में बंद हैं। बिना encryption वाला `.chippacket`
(16 MB सीमा) में मूल local IDs, tags, pins, project grants या credentials नहीं
होते। **Transfer → Import artifact packet…** manifest का preview दिखाता है और
एक ही transaction में पूरी तरह नई unfiled artifact, revision और source identities
बनाता है। इन नई copies के बीच केवल शामिल किए गए संबंध ही remap होते हैं। ये
workflows अंतिम combined-candidate qualification के इंतज़ार में हैं।

### लाइब्रेरी का backup और restore

**Settings → Data & backup → Back up** से बिना encryption वाली `.chipbackup`
फ़ाइल export करें। उसे किसी अलग library में restore करें; launch पर library
चुनें, और चालू करने से पहले रुके हुए restored schedules देखें। backup फ़ाइलों को
निजी रखें और उन्हें सामान्य bug-report attachments की तरह कभी साझा न करें।
[backup, restore और recovery निर्देश](../../../docs/User-guide.md#back-up-and-restore-a-library)।

## प्रोजेक्ट स्थिति

Chipmunk स्वतंत्र रूप से विकसित होता है और फ़िलहाल एक local Mac candidate के रूप
में qualified है। इसमें native Swift components और सुरक्षित मूल Node/web
prototype शामिल हैं। नए development pass में असली test output वाले असली local
coding fixtures और एक सीमाबद्ध repair workflow शामिल हैं। किसी product-superiority
या सार्वत्रिक संगतता का दावा नहीं है।

- [1.0.0 preview release notes](../../../docs/Release-notes-1.0.0.md)
- [प्रगति और verification record](../../../V1_PROGRESS.md)
- [मौजूदा scope और बाकी qualification](../../../docs/Mac-roadmap-status.md)
- [Roadmap delivery audit और competitive benchmark plan](../../../docs/ROADMAP-delivery-audit.md)
- [Mac release और rollback guide](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Single-item Mac Link](../../../docs/Mac-Link.md)
- [मूल Node prototype के testing notes](../../../docs/User-guide.md#original-nodeweb-prototype)

Physical-device interoperability, live provider/account checks, accessibility और
बड़ा वितरण अभी भी खुली qualification कदमों में हैं। दोहराए जाने योग्य निष्कर्षों
के लिए [bug report template](../../../.github/ISSUE_TEMPLATE/bug_report.md)
इस्तेमाल करें। logs को sanitized रखें और credentials, निजी chats या pairing codes
कभी न डालें।

## मैंने Chipmunk क्यों शुरू किया

मैंने Chipmunk तब शुरू किया, जब मैं अपने Mac Studio पर local मॉडल चला रहा था और
उसे अपने MacBook से खोलता था। उस workflow में अलग configuration, एक tunnel और
एक CLI चाहिए थे, और फ़ोन पर वही बातचीत भरोसे से जारी रखना मेरे बस में नहीं था।
मैं सामान्य सवालों, निजी सहायता और projects के लिए एक ही जगह चाहता था, बिना हर
बार वह setup दोबारा बनाना पड़े। Chipmunk मेरी कोशिश है उन tools को एक ही
workspace की तरह महसूस कराने की।

## विकास में श्रेय

Chipmunk में Claude Code का योगदान मेरे locally hosted AI मॉडलों से होता है।
Claude Code वह tool है जिससे वे मॉडल इस्तेमाल किए जाते हैं।

Donghui Kim product की दिशा तय करते हैं। AI योगदान को co-author credit से ही
स्वीकार किया जाता है, और वह तभी जब Donghui स्पष्ट रूप से माँगें। co-author credit default
में नहीं जोड़ा जाता। विकास और verification
[progress log](../../../V1_PROGRESS.md) में दर्ज हैं।

## लाइसेंस

[MIT](../../../LICENSE)

<sub>अंग्रेज़ी source commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> से अनूदित; अंग्रेज़ी दस्तावेज़ ही canonical हैं।</sub>
