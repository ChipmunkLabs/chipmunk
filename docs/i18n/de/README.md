<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Symbol der Chipmunk-App" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>Deine Modelle. Dein Arbeitsbereich. Deine Entscheidungen.</strong></p>

<p align="center">Ein KI-Arbeitsbereich für macOS mit Local-first-Ansatz, mit einer iPhone-Companion-App in Entwicklung.</p>

<p align="center">
  <a href="#schnellstart">Schnellstart</a> ·
  <a href="#arbeitsbereich">Funktionen</a> ·
  <a href="#modellauswahl">Modelle</a> ·
  <a href="../../../docs/User-guide.md">Benutzerhandbuch</a> ·
  <a href="#projektstatus">Projektstatus</a> ·
  <a href="CONTRIBUTING.md">Beitragen</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <strong>Deutsch</strong> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">Index</a></p>

Chipmunk bringt alltägliche Unterhaltungen, persönliche Assistenten,
Dokumente und Coding mit vorheriger Genehmigung in einer nativen App
zusammen. Nutze ein Modell auf deinem Mac, halte deine Arbeit lokal
organisiert und mach auf einem gekoppelten Gerät weiter, wenn dein
Hostrechner verfügbar ist. Du entscheidest, auf welche Dateien, Konten und
Vorgänge der Assistent zugreifen kann.

> **Entwicklungsstatus:** macOS 1.0.0 (100) ist als New Year Preview auf
> GitHub verfügbar, zur Evaluation durch den Betreiber für
> vertrauenswürdige Projekte. Es ist weder eine kundenqualifizierte noch
> notariserte Produktionsversion. Der iPhone-Companion hat
> Simulator- und unsignierte-Build-Verifizierung; Installation und Kopplung
> mit einem echten Gerät erfordern noch eine Qualifizierung.

## Schnellstart

### macOS

Hast du schon eine gebaute Mac-App? Öffne sie. Ein frisches qualifiziertes
Profil wählt automatisch das kostenlose Apple-Modell auf dem Gerät, wenn es
verfügbar ist — ohne Server, API-Key, Konto oder Cloud-Fallback. Ist es
nicht verfügbar, erklärt Chipmunk den Grund und bietet eine explizite
Einrichtung eines lokalen Servers; das Durchsuchen von Chats, Artifacts und
Projektdateien bleibt ohne Modell verfügbar.

Ein Build aus den Quellen erfordert ein vollständig ausgewähltes Xcode und
einen Apple-silicon-Mac für das getestete lokale Paket. Das minimale
Deployment-Ziel der App ist macOS 13.0; einzelne Funktionen haben
OS-, Hardware- oder Verbindungsanforderungen.

Von der Repository-Wurzel aus:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Für den Build und die Verifizierung des optimierten lokalen Kandidaten
(einschließlich des optionalen, separat eingeschränkten Python-Workers):

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

Die lokale Startdiagnostik öffnet ein Einweg-Profil gegen einen
synthetischen Loopback-Stream, einschließlich gespeicherter Historie und
gemeldeter Tokens. Sie fragt weder ein Modell noch ein echtes
Anbieterkonto ab. Nutze `bash Tools/qualify-local.sh --help` für die opt-in
native Anordnung und lokale Toolchain-Fixtures.

Die gepinnte Python-Runtime wird durch den expliziten Build-Schritt geholt,
nicht bei der Nutzung der Anwendung. Ein gebündelter Kandidat erfordert
keine Python-Installation für isolierte Prüfungen. Die gewöhnliche App kann
auch ohne diesen optionalen Cache gebaut werden.

Starte mit einer Einweg-Bibliothek (beende zuerst jeden vorhandenen
Chipmunk-Prozess):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Der temporäre Modus trennt App-Daten; er ist **kein** OS-Sandbox. Die
optionale [isolierte Python-Prüfung](../../../docs/Isolated-Python.md) ist
ein separater, durch App Sandbox eingeschränkter Worker, verfügbar nur in
einem Build, der die verifizierte Runtime bündelt. Er führt einen explizit
durchesehenen synchronen unittest in einer Einweg-Kopie aus. Er schreibt
nie in das Originalprojekt und fällt nicht auf eine gewöhnliche
Trusted-Prüfung zurück. Andere Projektläufe behalten die normalen
Mac-Berechtigungen.

Für Installation, Rollback und unterstützte Systeme lies den
[Mac-Release-Guide](../../../docs/Mac-release.md). Die öffentliche
Vorschau wird als ZIP mit passender Prüfsumme bereitgestellt, nicht als
notarisierter Installer.

### Installation eines GitHub-Releases

Lade das ZIP der aktuellen Vorschau und die passende SHA-256-Prüfsumme von
der [offiziellen GitHub-Releases-Seite](https://github.com/ChipmunkLabs/chipmunk/releases)
herunter. Das getestete Mac-Paket ist Apple silicon (arm64); macOS 13.0 ist
sein Deployment-Ziel, keine Garantie, dass jede Funktion auf diesem OS
funktioniert. Apple Intelligence erfordert einen qualifizierten Mac mit
macOS 26 oder neuer. Bevorzuge ein **mit Developer ID signiertes und von
Apple notarisertes** Release.

Verifiziere auf einem Mac das Archiv gegen die Prüfsumme aus demselben
Release (zum Beispiel im Terminal in Downloads, führe
`shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"` aus und ersetze das Beispiel
durch den Namen der heruntergeladenen Prüfsummendatei). Installiere nicht,
wenn die Werte abweichen. Klicke doppelt auf das verifizierte ZIP, um es zu
entpacken, und verschiebe dann das gesamte `Chipmunk.app`-Bundle in
Applications. Wenn du einen älteren Build ersetzt, beende Chipmunk, sichere
deine Bibliothek und behalte eine Kopie der vorherigen App, bevor du die
neue öffnest.

Eine klar gekennzeichnete lokale oder Community-Vorschau kann ad-hoc
signiert sein statt von Apple notarisert. macOS kann warnen, dass es den
Entwickler nicht verifizieren kann. Eine passende Prüfsumme prüft den
Download gegen die veröffentlichte Prüfsumme; sie begründet für sich allein
noch kein Vertrauen in ihren Herausgeber.

Nur wenn du der Quelle vertraust und den Download verifiziert hast, versuche,
die App zu öffnen, und folge dann den [Apple-Anweisungen zur Genehmigung pro
App](https://support.apple.com/en-us/102445) in **System Settings → Privacy
& Security → Open Anyway**, falls diese Option verfügbar ist. Das ist
optional, nicht erforderlich für notariserte Builds, und macht die App nicht
Apple-vertrauenswürdig. Deaktiviere Gatekeeper nicht und überschreibe keine
Malware-Warnung. Wenn du unsicher bist, baue aus den Quellen oder warte auf
ein notarisertes Release.

Settings → Help & shortcuts enthält eine optionale **Check for
updates**-Schaltfläche. Sie prüft nur, wenn du sie klickst, auf das letzte
öffentliche stabile Release auf GitHub, lädt nie eine Aktualisierung
herunter oder führt sie aus und nutzt nicht deine GitHub-Zugangsdaten.
Vorschau-/Pre-Release-Versionen sind nicht Teil dieser
Stable-Release-Prüfung; prüfe die Releases-Seite manuell für Vorschauen.
Öffentliche Releases bleiben getrennt von lokalen Review-Kandidaten.
Maintainer können den [Release-Signing-Guide](../../../docs/Release-signing.md)
für den separaten Apple-notariserten Build und den optionalen geschützten
GitHub-Workflow nutzen.

### iPhone-Companion

Öffne [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) in
Xcode. Für Simulator-Tests und einen unsignierten generischen iOS-Build
folge dem [iPhone-Companion-Guide](../../../Phone/README.md). Tatsächliche
Installation auf dem iPhone, Signierung und Kopplung mit privaten Geräten
bleiben separate, vom Betreiber freigegebene Schritte.

## Arbeitsbereich

Lies die [native Feature- und Release-Review](../../../docs/Desktop-product-research.md)
für Design-Referenzen und synthetische Interface-Vorschauen und den
[integrierten Produktsprint](../../../docs/Sustained-product-sprint.md) für
neuere native Screenshots und den Verifizierungsumfang.

| Funktion | Was du tun kannst |
| --- | --- |
| Chat | Streamt Antworten, wählt den exakten lokalen Kontext, verzweigt von einem gespeicherten Turn, markiert Nachrichten als Lesezeichen, wechselt per Tastatur zwischen Chats, öffnet schreibgeschützte Referenzfenster, stellt Entwürfe wieder her und gruppiert Projects innerhalb von Sections. |
| Chip | Ein persönlicher Assistent mit Chat-, Coaching-, Quiz- und Brainstorming-Modi. Gespeicherte Threads bleiben pro Anbieter getrennt. |
| MiniChips | Arbeite mit benannten Teammitgliedern in gemeinsamen Räumen oder direkten Nachrichten. Unabhängige Review in Serie oder explizite begrenzte parallele Batches auf einer kompatiblen lokalen API, dann Synthese und Speichern attributiver Task-Berichte. |
| Code | Durchsuche indexierte Dateien/Symbole, inspectiere lokale Git-Commits und exakte Diffs, baue einen expliziten durchesehenen Multi-Datei-Quellplan, stelle die Einrichtung einer Guided coding task wieder her, prüfe Edits und genehmige benannte Check-Runs mit tatsächlichem Exit-Status und beobachteten Testbelegen. |
| Code Review | Inspeziere lokale und GitHub-Pull-Request-Diffs, vergleiche Revisionen, nimm zeilenweise Notizen an und starte eine lokale-Modell-Review. |
| Artifacts | Native getrennte Quell-/Vorschau-Bearbeitung, lokales Find und Outline, durchgesehene Editierungen von ausgewähltem Text, Projekt-/Tag-Filter und Links zu verwandten Artifacts, quellgestützte Notizen und Zitat-Review, Checklisten-Fortschritt, begrenzte Markdown/CSV-Tabellenbearbeitung, versionshistorie und -text, PDF im Drucklayout, portable Exporte eines einzelnen Artifacts oder geprüfte Multi-Artifact-Pakete. |
| Schedule | Erstelle durchgesehene persönliche Routinen mit lokalen Quellen, Zeitzonen und Ruhezeiten, inspectiere den Posteingang, setze automatische Läufe optional aus oder aktiviere generische macOS-Ergebnisbenachrichtigungen. |
| Activity | Öffne ausstehende Review-, Task-, Ergebnis- und lokale Beleg-Ziele von einer lokalen Seite aus, oder reviewe einen ausgewählten Digest für eine Kopie, einen Artifact- oder Chip-Entwurf. |
| Device Link | Koppelt explizit Mac oder iPhone, durchsucht die Live-Aktivität und die exakt angebotenen Diffs, vergleicht Entwürfe, teilt abgeschlossenen gespeicherten Text explizit und nutzt begrenzte, nur im Cache gehaltene Lesevorgänge. Coding Monitor und die Schreibgeschützt- und Kontroll-Freigaben sind separat. |
| Menu bar, Scratchpad und Desktop Chip | Öffne Workspace-Shortcuts, sieh den Modellstatus, die lokale Nutzung und die geschwärzte ausstehende Aktivität, editiere ausgewählten Scratchpad-Text, diktiere optional auf dem Gerät und nutze einen schwebenden Companion. |
| Stats | Tatsächliche Anfragen, vom Anbieter gemeldete Ein-/Ausgabe-Tokens, wenn verfügbar, Nutzung pro Route, rollende 24-Stunden-/7-Tage-Summen und ein optionales Limit der App-Anfragen mit dem Zeitpunkt des nächsten Slots. |
| Speicherung und Sicherungen | Miss die kategorisierte Speicherung, prüfe die Bereinigung geeigneter älterer Leseergebnisse oder intermediärer Artifact-Versionen und sichere oder stelle eine lokale Bibliothek. Keine automatische Löschung. |

**Alltagstastenkombinationen:** `⌘N` startet einen Chat, `⌘F` sucht Text in
der aktuellen Unterhaltung, `⌘G` und `⇧⌘G` springen zwischen den Treffern,
`⌘K` öffnet Befehle, `⌥⌘J` wechselt zwischen Chats und `⌥⌘F` durchsucht den
gespeicherten lokalen Arbeitsbereich über Chats, Artifacts,
Chip-Unterhaltungen des aktuellen Anbieters, MiniChips-Räume und Schedule.
Nutze die Datei-Schaltfläche oder `@file`, um Text, lokal extrahierten
PDF-Text oder On-Device-Bild-OCR zu prüfen, bevor du eine Referenz einfügst.
Nur der durchgesehene Text wird eingefügt; das Originaldokument/-Bild wird
nie implizit hochgeladen. Unterstützte schlüsselbasierte Cloud-Routes bieten
separat exakte Bildvorschau und eine Prüfung des Einmal-Hochladens.
Binärdateien werden normalisiert und nicht in der Chat-Historie behalten.
Nutze `@`, um durchgesehene Referenzen oder Teammitglieder auszuwählen, und
`/` für Aktionen oder Prompt-Vorlagen. Öffne **Saved prompts**
(Lesezeichen-Symbol) in einem Chat oder MiniChips, um eigene Ausfüll-Workflows
zu erstellen und wiederzuverwenden, prüfe den ausgefüllten Text und füge ihn
ein, ohne ihn zu senden. In einem Projekt-Chat öffnet das Notiz-Symbol ein
projektweises Briefing; nutze die Kontext-Review-Schaltfläche, um genau
diese Revision explizit in eine lokale Antwort aufzunehmen. Die
Cloud-Review hat eine separate, nicht angekreuzte Briefing-Steuerung.
Gewöhnliche und verknüpfte Sends nehmen sie nicht automatisch auf.

Wähle und sortiere optionale Werkzeuge in **Settings → Sidebar** oder
**More → Customize sidebar**. Das normale More-Menü enthält nur versteckte
Werkzeuge und die Anpassungsaktion.

Öffne die Settings mit `⌘,`. **General** speichert dein bevorzugtes
Send-Shortcut, optionale Standard-Antwortanweisungen, Textgröße, Lesebreite,
Startverhalten und das Folgen von Live-Antworten. **Local models** enthält
einen expliziten Finder für einen Loopback-only-Serverkatalog; **Cloud
models** verwaltet optionale API-Routes; **Usage & limits** zeigt die
tatsächlich aufgezeichnete Nutzung und das optionale lokale
Anfrage-Limit. **Privacy & access** verlinkt direkt auf Plugin-Freigaben,
gekoppelte Geräte und Schedules, während **Data & backup** die
Bibliothekspeicherorte und die Wiederherstellung handhabt. Das
Menu-bar-Panel bietet schnelle Workspace-Aktionen, eine sichere
Modellstatus-Zusammenfassung, jüngste Nutzung, direkte Modelleinstellungen,
wenn Einrichtung oder Rekonnektion nötig ist, und
Desktop-Chip-Anzeigen-/Ausblenden-Steuerungen. Wähle eine eigene Akzentfarbe
in **Settings → Appearance**, oder importiere/exportiere eine begrenzte,
nur-Daten-`.chiptheme`-Datei mit Hell/Dunkel-Kontrastvorschau. Wähle in
**Menu bar & Chip** das klassische Pixel-Maskottchen, den Plush Chip in
Vollkörperform oder importiere bis zu acht persönliche PNG/JPEG-Bilder in
deine lokale Bibliothek. Vorhandene Pixel-Auswahlen bleiben erhalten.
Persönliche Bilder nutzen sanfte Bewegung und Statusmarkierungen.

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="Original-Plush-Chip in Vollkörperform in zwölf Aktivitätsposen" />
  <br /><sub>Aktivitätszustände des Plush Chip aus dem nativen Renderer.</sub>
</p>

Organisiere **Sections → Projects → chats** in der Seitenleiste. Erstelle
eine Sektion und erstelle oder verschiebe dann Projekte hinein; Projekte ohne
Sektion bleiben im Sections-Bereich. Einzelchats können direkt zu einer
Sektion gehören. Angeheftete oder archivierte Chats haben
Anzeigepriorität. Das Entfernen einer Sektion löscht nie ihre Projekte,
Unterhaltungen, Entwürfe, Ordner-Links oder Berechtigungsrichtlinie.

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats mit Beispiel-Anfragezahlen, Tokens und einem optionalen rollenden Nutzungslimit" />
  <br /><sub>Stats im Dunkelmodus, mit synthetischer Beispielnutzung.</sub>
</p>

Stats enthält ein zugängliches rollendes Aktivitätsdiagramm für
aufgezeichnete Versuche und abgeschlossene Ergebnisse, statt eines
abgeleiteten Kontingents des Anbieterkontos.

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="Natives rollendes Nutzungstätigkeitsdiagramm mit abgeschlossenen und anderen aufgezeichneten Versuchen" />
  <br /><sub>Tatsächliche native Nutzungstätigkeit mit synthetischen aufgezeichneten Versuchen.</sub>
</p>

**Data &amp; backup → Optimize library storage** zeigt zur Vorschau geeignete
alte Schedule-Ergebnisse und intermediäre Artifact-Revisionen. Jede
Kategorie hat eine separate Bestätigung; aktuelle Chats, Artifacts,
Projektdateien, Zugangsdaten und Sicherungen anderswo werden durch diese
Funktion nicht gelöscht.

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="Native Speicher-Optimierungs-Review der Bibliothek mit den exakten geeigneten alten Schedule-Ergebnissen und Artifact-Revisions-Optionen" />
  <br /><sub>Tatsächliche lokale Speicher-Review mit Einweg-Synthetik-Datensätzen.</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="Durchsuchbare Chipmunk Settings mit Arbeitsbereich-, Modell-, Datenschutz- und Bibliothekskategorien" />
  <br /><sub>Settings: gängige Einstellungen sind an einem Ort verfügbar.</sub>
</p>

Details zu Bedienelementen, Shortcuts, einzelnen Funktionen und Grenzen
findest du im [Benutzerhandbuch zum
Arbeitsbereich](../../../docs/User-guide.md#workspace).

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="Einheitliche lokale Arbeitsbereichssuche mit synthetischen Dokument- und Task-Ergebnissen" />
  <br /><sub>Die Arbeitsbereichssuche läuft privat und nutzt keinen Modellaufruf.</sub>
</p>

**Persönliche Notizen von Chip:** optionale, vom Betreiber geschriebene
lokale Präferenzen pro ausgewähltem Anbieter. Reviewe/bearbeite Notizen und
nimm sie explizit in die nächste Mac-Antwort auf; kein automatises
Memory-Mining, kein anbieterübergreifendes Teilen, keine
Ferngeräte-Freigabe.

### Team review in MiniChips

Nutze **Team review** im MiniChips-Raum, um mehrere unabhängige Beitragende
zu wählen und optional einen separaten finalen Synthesizer. Jeder erhält
dasselbe Briefing, ohne von früheren Berichten beeinflusst zu werden; der
Synthesizer kombiniert dann die abgeschlossenen Beiträge und identifiziert
Meinungsverschiedenheiten oder verbleibende Verifizierung. Reviewe den
Empfängerplan vor dem Senden, stoppe oder setze unfertige Arbeit fort und
speichere einen attributiven Task-Bericht in Artifacts. Lokale HTTP-Routes
können explizit zwei oder drei unabhängige Anfragen gleichzeitig ausführen;
der kompatible Server kann sie in die Warteschlange stellen. Apple
Intelligence nutzt serielle Ausführung. Ein teilweiser Batch läuft nie
automatisch neu oder synthetisiert unvollständige Berichte. Ein Retry
verifiziert die originale parallele Route und das originale Profil.

Gewöhnliche serielle Übergaben und private Teammitgliedergespräche bleiben
verfügbar. Für strukturierte Team-Reviews bewahrt ein Retry die originalen
Turn-Profile und Modelle. Wenn die Rolle, die Anweisungen oder das
aufgelöste Modell eines unfertigen Teammitglieds sich geändert haben,
stelle diese Wahlen wieder her oder starte eine neue Review. Eine
gewöhnliche serielle Übergabe kann aktuelle Profile/Modelle für unfertige
Arbeit nutzen, also inspectiere die Berichtszuordnung, bevor du Läufe
vergleichst. [MiniChips-Workflow-Guide](../../../docs/User-guide.md#minichips).

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="MiniChips-Teamraum mit drei gewählten Teammitgliedern, einem unabhängigen Review-Plan und einem Task-Entwurf" />
  <br /><sub>MiniChips-Review-Plan mit synthetischem Task-Text und lokalen Modell-Labels.</sub>
</p>

### Coden mit Belegen

Probiere **Code** (⌘6) aus einem neuen Chat. **Create practice project…**
bietet zwei kleine Python-Aufgaben. Wähle **Count pages**, reviewe jede
Datei in einem temporären Ordner und wähle dann **Review guided repair**.
Elf Datensätze auf Seiten à fünf sollten drei Seiten erfordern. Inspectiere
die Baseline, um zu sehen, wo der originale Code einen verliert.

Für deinen eigenen vertrauenswürdigen Ordner öffne **More → Code → Guided
coding task**.

1. Wähle das Projekt, relevante vorhandene Dateien und eine unterstützte
   benannte Prüfung.
2. Reviewe den exakten Befehl und genehmige einen Baseline-Lauf.
3. Entwirf Änderungen oder erlaube dem lokalen Modell, Ersetzungen
   vorzuschlagen — nur mit deinen durchesehenen Quell-Snapshots und dem
   tatsächlichen Testauszug.
4. Reviewe jeden Diff. Für geeignete Python-Vorschläge erlaubt **Test a
   copy…**, einen geschützten unittest in dem gebündelten eingeschränkten
   Worker auszuführen, bevor geschrieben wird. Du kannst zum Editor
   zurückkehren oder die Editierung explizit anwenden.
5. Genehmige separat den Verifizierungslauf. Inspectiere den tatsächlichen
   Exit-Status und ob der Runner ausgeführte Tests gemeldet hat. Null
   passende Tests oder ein unbestätigter Trefferzähler ist keine
   verifizierte benannte Prüfung. Wenn sie fehlschlägt, stehen bis zu drei
   vom Betreiber kontrollierte Reparaturrunden bereit, wenn die Belege es
   stützen.

**Save checkpoint… → Minimal JSON** zeichnet Datei-Zähler und beobachtete
Ergebnisse auf, ohne Befehle, Pfade, Logs, Ziele oder Projekttext. **Preview
receipt…** zeigt dieselbe Zusammenfassung, die der iPhone-Companion offline
lesen kann. Der Export beschreibt einen vergangenen Lauf und trägt keine
Befugnis, auszuführen, zu editieren oder zu koppeln.

Code-spezifische Einstellungen erlauben, Textgröße, Syntaxfarben, die
Nummerngasse und die Standard-Einrückung anzupassen, ohne die
Projektbytes zu ändern.

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="Native Code-Einstellungen mit Textgröße-, Nummerngassen-, Syntax- und Einrückungs-Steuerungen" />
  <br /><sub>Native Code-Editor-Präferenzen, aufgenommen mit synthetischer Quelle.</sub>
</p>

Der native Code-Arbeitsbereich enthält Tabs, syntaxgefärbten Quelltext und
einen Editor für die Arbeitskopie mit Zeilennummern, Find, Einrückung und
nativem undo/redo. Das Speichern der Arbeitskopie öffnet einen exakten
Diff; er ändert das Projekt nicht stillschweigend. Eine Guided task kann
eine explizit durchgesehene benannte Prüfung oder eine geeignete isolierte
Python-Beobachtung verlangen, bevor sie eine Reparatur präsentiert.

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="Native Chipmunk-Code-Arbeitsbereich mit Guided task, Datei-Tabs, syntaxgefärbtem Quelltext und expliziten Review-Steuerungen" />
  <br /><sub>Tatsächlicher nativer Code-Arbeitsbereich, aufgenommen mit Einweg-Synthetik-Quelle.</sub>
</p>

Code enthält außerdem die exklusive Erstellung einer durchesehenen
Quell-/Textdatei unter einem vorhandenen Projektordner, anerkannte
Diagnose-Navigation und journal-gestützte Multi-Datei-Wiederherstellung/undo,
solange die gespeicherten Dateiversionen noch übereinstimmen.

Das Editier-Journal unterstützt die Wiederherstellung exakter Versionen und
undo gespeicherter Editierungen. Die Wiederherstellung einer Guided task
speichert die inspectierte Ziel-/Pfad-/Runner-Einrichtung, begrenzte Belege
und Datei-Fingerprints; das Wiederherstellen einer Einrichtung erfordert
weiterhin eine frische Quell-Review und eine Baseline. Keine frühere
Genehmigung wird wiederverwendet. **Plan** fragt nur durchgesehene Kandidaten
mit expliziter Quellvorschau an. **Git history** bietet schreibgeschützte
lokale Commit-/Branch-Vergleiche und begrenzte, quellfreie
Kopiezusammenfassungen; **Working changes** unterstützt separat ein
durchesehenes, nur-Index-Unstage und ein exaktes gespeichertes undo ohne
Änderung der Dateien auf der Festplatte. **Project Search** gibt exakte
Versionstext-/Symbol-Navigation.

Nichts wird angewendet oder wiederholt, nur weil ein Modell es vorschlägt.
Der Check-Runner nutzt unterstützte Befehls-Presets, keine beliebig vom
Modell generierten Shell-Befehle. Projekt-Skripte laufen mit den
Berechtigungen deines Kontos; führe Prüfungen nur in vertrauenswürdigen
Projekten aus. Reviewe Änderungen und Testergebnisse selbst.

Gradle- und Maven-Prüfungen erfordern ein kompatibles lokales JDK und einen
ausführbaren Runner oder einen unterstützten Projekt-Wrapper. Rust- und
Go-Prüfungen nutzen Offline-Abhängigkeitseinstellungen; pytest erfordert
einen installierten Runner und eine explizite Root-Konfiguration. .NET
VSTest- und build-only-Presets erfordern ein eindeutiges Root-Manifest und
vorher wiederhergestellte Abhängigkeiten. Offline-Flags sind keine
Netzwerk-Sandbox; gebauter Code und Wrapper-Bootstrap behalten die
Berechtigungen des Mac-Kontos.

[Guide zum Coden mit realen Tasks](../../../docs/Coding-real-task-guide.md) ·
[Aktuelle Roadmap und Benchmark-Plan](../../../docs/ROADMAP-delivery-audit.md) · [Reproduzierbare Coding-Vergleichs-Fixtures](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

Die aktuelle Implementierung fügt **Subagents** in Code für eine geführte
Review explizit gewählter Quell-Snapshots hinzu (bis zu sechs Dateien, 48
KB). Wähle 2–6 verschiedene Reviewer-Rollen, inspectiere die Quellen und die
vorgeschlagene Aufrufzahl und genehmige dann die begrenzte Review. Jede
Rolle erhält unabhängigen Kontext. Apple Intelligence läuft seriell; wähle
explizit eine Welle aus zwei oder drei Beitragenden auf einer kompatiblen
lokalen HTTP-Route. Der Server kann Anfragen in die Warteschlange stellen.
Optionale Synthese läuft erst, wenn alle erforderlichen Beitragenden
erfolgreich sind. Stoppe die Review oder speichere ihr attribuiertes
Ergebnis in Artifacts. Bis zu 24 eingegrenzte Berichte werden lokal als
Checkpoints gesichert, mit abgeschlossenen und unterbrochenen Zuständen,
Inspect/Rename/Löschen und explizitem Artifact-Export, nie automatische
Wiederholung. Subagents führen keine Tests aus, editieren keine Dateien,
rufen keine Werkzeuge auf, senden keine Nachrichten und führen keine
externen Schreibvorgänge aus. Lokale Fixture-Tests und ein tatsächlicher
Apple-On-Device-Reviewer-/Synthese-Task verifizierten die unabhängigen
Aufrufe und die Artifact-Übergabe. Modell-Findings erfordern weiterhin
menschliche Verifizierung. Parallele Reviews bieten separate Streams und
dauerhafte partielle Checkpoints, keinen automatischen Retry und keine
Geschwindigkeitsgarantie. Das ist kein autonomes Coden und kein Nachweis der
OpenCode/Grok-Parität.

## Modellauswahl

| Modellquelle | Einrichtung | Wo die Inferenz läuft |
| --- | --- | --- |
| Apple Intelligence | Wähle Apple Intelligence im Modellauswähler, wenn verfügbar. | Apples On-Device-Systemmodell auf dem Mac |
| Kompatible lokale Modelle | Verbinde einen OpenAI-kompatiblen Loopback-Server (zum Beispiel oMLX, Ollama oder LM Studio) und wähle ein Modell. | Dein gewählter lokaler Server |
| OpenAI-/Anthropic-/Gemini-/Grok-API | Liefere deinen eigenen API-Key und reviewe jede vorgeschlagene Cloud-Anfrage. Optional den Key auf diesem Mac im Keychain merken; verbinde explizit neu. | Der gewählte externe Anbieter; Gebühren können anfallen |

Chipmunk hat verifizierte lokale oMLX/Qwen- und Apple-On-Device-Workflows.
Server-, Modell- und Werkzeug-Kompatibilität hängt von der gewählten Runtime
ab; die Tabelle impliziert nicht, dass jedes Modell oder jede Konfiguration
qualifiziert wurde. Cloud-Anfragen sind optional, und es gibt keinen
automatischen Wechsel von lokaler Inferenz zu einer kostenpflichtigen
Route. Die optionalen Gemini- und Grok-Textrouten und der Workflow zum
Merken des Keys pro Anbieter sind über lokale synthetische Transports
verifiziert, nicht über live kostpflichtige Konten. Chat-Abonnements gewähren
nicht automatisch API-Zugriff.

**Apple-On-Device-Nutzung:** Apple dokumentiert [keine
Inferenzgebühr pro Anfrage](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)
für das lokale Modell, ohne veröffentlichtes festes
Foreground-Nachrichtenkontingent. [Systembedingungen können die Arbeit
drosseln](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977).
Für Chipmunks integrierte Apple-Route ist kein separater API-Key erforderlich.
Sie erfordert macOS 26 oder neuer, einen qualifizierten Mac, aktiviertes
Apple Intelligence und vorbereitete Sprachressourcen. Kontextgröße,
Sprachunterstützung, Modellverfügbarkeit, Systemressourcen und
Nebenläufigkeit stellen weiterhin Grenzen. Das ist kein unbegrenzter Kontext
und keine garantierte ununterbrochene Generierung, und Chipmunk nutzt nicht
Apples Private Cloud Compute-Route für diese Funktion.

[Modelle, Zugangsdaten und Abrechnungsdetails](../../../docs/User-guide.md#model-choices)

Öffne **More → Stats** (oder `/stats`), um die von Chipmunk aufgezeichneten
Zähler, die tatsächliche Token-Nutzung, wenn ein Anbieter sie meldet, und
ein rollendes Anfrage-Limit zu sehen, das du wählen kannst. Unbekannte
Anbieterkontingente oder Erneuerungszeitpunkte bleiben unbekannt; das
App-Limit zu ändern verändert kein externes Abonnement, keine Rechnung und
kein Anbieterlimit.

## Plugins

Erweiterungen nutzen explizite Projektfreigaben und Service-Verbindungen.
Durchgesehene Schreibvorgänge haben eine separate Berechtigung von Suchen
und sind Einmal-Entscheidungen.

| Integration | Verfügbare Workflows |
| --- | --- |
| GitHub | Durchsuche Issues/PRs und reviewe Diffs; durchgesehene Issue-Erstellung und Issue-/PR-Kommentare über eine autorisierte GitHub-CLI-Verbindung. |
| Gmail | Durchsuche Threads; reviewe und erstelle Entwürfe oder bestätige explizit eine Ein-Empfänger-E-Mail mit einem autorisierten manuellen Token. |
| Slack | Durchsuche erlaubte Nachrichten; reviewe und poste eine eigenständige Nachricht in einen vorhandenen, nicht geteilten Kanal, dem du angehörst. |
| Linear | Durchsuche Issues; reviewe und erstelle ein Issue in einem autorisierten Team. |
| Sentry | Durchsuche Organisationsfehler; reviewe und füge einen Issue-Kommentar in der verbundenen Organisation hinzu. |
| Context7 | Schlage Bibliotheksdokumentation und Beispiele nach. |
| Brave Search | Rufe Web-Trefferlinks und Snippets ab. |

Lies die [Servicetabelle und den Verbindungs-Guide](../../../docs/User-guide.md#plugins),
bevor du ein Konto konfigurierst. Jeder Schreibvorgang erfordert eine
explizite Freigabe auf Projektebene, einen vorhandenen, vom Betreiber
gestellten Token mit Anbieterberechtigungen (oder den autorisierten
GitHub-CLI-Login) und eine exakte, einmalige Genehmigung. Chipmunk fordert
nicht automatisch weitere Berechtigungen an. Such-only-Verbindungen bleiben
schreibgeschützt; Brave und Context7 haben keine Schreibaktionen.
Massen-Sends, Slack-DM-/geteilte-Kanal-Posts, beliebige API-Mutationen,
PR-Review-Einreichung und andere undokumentierte Schreibvorgänge werden
nicht unterstützt. Die Qualifizierung liveer Anbieterkonten bleibt separat.

Ein separater nativer **Plugins → On this Mac · Calendar & Reminders**-Adapter
unterstützt explizite OS-Autorisierung, begrenzte lokale Agenda-Review und
einzeln genehmigte Event-/Erinnerungserstellung. Er editiert/löscht keine
vorhandenen Elemente und erstellt keine Einladungen. Ausgewählte
Kalenderkonten können extern synchronisieren; die OS-Berechtigung und das
Live-Konto-Verhalten erfordern noch eine Qualifizierung. Lies den
[nativen Agenda-Guide](../../../docs/User-guide.md#native-calendar-and-reminders).

Für eigene Erweiterungen öffne **Plugins → Manage custom plugins…**, um
einen lokalen Loopback-HTTP-MCP-Server zu registrieren, seine angekündigten
Werkzeuge zu entdecken, den vollständigen Descriptor und die exakten
JSON-Argumente zu inspectieren und einen Aufruf explizit zu genehmigen. Der
lokale Protokollpfad ist mit einem Einweg-Echo-Server sowie mit
Fixture-Tests verifiziert. Es ist kein generischer Fernverbinder und kein
automatischer Werkzeug-Runner; eigene Server müssen von ihrem Betreiber
gestartet werden, und ihre eigenen Aktionen können auf andere Dateien oder
Netzwerke zugreifen. Keine beliebigen Header, keine automatischen
Werkzeugaufrufe.

## Daten, Datenschutz und Berechtigungen

- Lokale Routen nutzen deinen gewählten Host und deine lokale Bibliothek.
  Cloud-Anfragen und Plugin-Suchen geben ihre Ziele explizit an.
- Das Verlinken eines Projektordners gewährt keinen uneingeschränkten
  Modellzugriff. Reviewe Dateiinhalt oder ausgewählte Auszüge, bevor du sie
  einreichst.
- Device Link bindet lokal; jeder Fernzugriff erfordert deine eigene private
  Verbindung, einen passenden Fingerprint und eine explizite
  Geräte-Freigabe.
- Geplante Arbeit läuft nur, solange Chipmunk geöffnet ist und sein Mac
  verfügbar ist.
- Modelloutput und Werkzeugergebnisse werden nicht als Genehmigung oder
  Nachweis einer abgeschlossenen Aktion behandelt.

### Ein Artifact zwischen Bibliotheken mitnehmen (Qualifizierung ausstehend)

Nutze das Optionsmenü eines Artifacts für **Export portable artifact…**.
Exportiere den aktuellen Titel, Typ und Text; nimm optional gespeicherte
Versionen oder kopierte Quellbelege auf. Die separate `.chipartifact`-Kopie
ist nicht verschlüsselt, also reviewe die gewählten Felder und das Ziel.
Wähle in Artifacts **Transfer → Import portable artifact…**, prüfe die
Vorschau und importiere als ein neues, unverknüpftes Artifact. Vorhandene
Artifacts werden nie überschrieben, und die Kopie enthält keinen
Projektzugriff, keine Pins, keine lokalen Identitäten und keine
Anbieter-Zugangsdaten. Der Klartext-Export bleibt für gewöhnliche Editoren
verfügbar.

Für eine verwandte Dokumentsammlung wähle **Transfer → Export artifact
packet…** und kreuze explizit 2–20 Artifacts an. Reviewe den aktuellen Text
und nimm optional gespeicherte Versionen, kopierte Quellnotizen und
Beziehungen zwischen den angekreuzten Dokumenten auf; alle drei zusätzlichen
Optionen sind standardmäßig aus. Das unverschlüsselte `.chippacket`
(16-MB-Limit) enthält keine originalen lokalen IDs, Tags, Pins,
Projekt-Freigaben oder Zugangsdaten. **Transfer → Import artifact packet…**
zeigt das Manifest zur Vorschau und erstellt vollständig neue, nicht
abgelegte Artifact-, Revisions- und Quell-Identitäten in einer einzelnen
Transaktion. Nur die einbezogenen Beziehungen werden zwischen diesen neuen
Kopien neu zugeordnet. Diese Workflows warten auf die finale kombinierte
Kandidaten-Qualifizierung.

### Eine Bibliothek sichern und wiederherstellen

Nutze **Settings → Data & backup → Back up**, um eine unverschlüsselte
`.chipbackup`-Datei zu exportieren. Stelle sie in einer separaten
Bibliothek wieder her; wähle die Bibliothek beim Start und reviewe
pausierte wiederhergestellte Schedules, bevor du sie aktivierst. Halte
Sicherungsdateien privat und teile sie nie als gewöhnliche
Bug-Report-Anhänge. [Anweisungen zu Sicherung, Wiederherstellung und
Recovery](../../../docs/User-guide.md#back-up-and-restore-a-library).

## Projektstatus

Chipmunk wird unabhängig entwickelt und ist derzeit als lokaler
Mac-Kandidat qualifiziert. Die Implementierung enthält native
Swift-Komponenten und den bewahrten originalen Node/web-Prototyp. Der letzte
Entwicklungsdurchgang enthält reale lokale Coding-Fixtures mit
tatsächlichem Testoutput und einen begrenzten Reparatur-Workflow. Keine
Produkt-Überlegenheits- oder universelle
Kompatibilitätsbehauptung ist impliziert.

- [Release-Notes der 1.0.0-Vorschau](../../../docs/Release-notes-1.0.0.md)
- [Fortschritts- und Verifizierungsaufzeichnung](../../../V1_PROGRESS.md)
- [Aktueller Umfang und ausstehende Qualifizierung](../../../docs/Mac-roadmap-status.md)
- [Roadmap-Liefer-Audit und Wettbewerbs-Benchmark-Plan](../../../docs/ROADMAP-delivery-audit.md)
- [Mac-Release- und Rollback-Guide](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Mac Link für ein
  EinzelElement](../../../docs/Mac-Link.md)
- [Testnotizen zum originalen Node-Prototyp](../../../docs/User-guide.md#original-nodeweb-prototype)

Interoperabilität mit physischen Geräten, Live-Anbieter-/Konto-Prüfungen,
Barrierefreiheit und eine breitere Distribution sind weiterhin offene
Qualifizierungsschritte. Für reproduzierbare Findings nutze die
[Bug-Report-Vorlage](../../../.github/ISSUE_TEMPLATE/bug_report.md). Halte
Logs gesäubert und nimm nie Zugangsdaten, private Chats oder
Kopplungscodes auf.

## Warum ich Chipmunk gestartet habe

Ich habe Chipmunk gestartet, nachdem ich lokale Modelle auf meinem Mac
Studio laufen ließ und mich von meinem MacBook aus damit verband. Der
Workflow erforderte separate Konfiguration, einen Tunnel und eine CLI, und
ich konnte dieselbe Unterhaltung nicht zuverlässig auf dem Telefon
fortsetzen. Ich wollte einen einzigen Ort für gewöhnliche Fragen,
persönliche Unterstützung und Projekte, ohne dieses Setup jedes Mal neu
aufbauen zu müssen. Chipmunk ist mein Versuch, diese Werkzeuge wie einen
einzigen Arbeitsbereich anfühlen zu lassen.

## Attribution der Entwicklung

Die Claude-Code-Beiträge zu Chipmunk werden mit meinen lokal gehosteten
KI-Modellen gemacht. Claude Code ist das Werkzeug, mit dem mit diesen
Modellen gearbeitet wird.

Donghui Kim setzt die Produktrichtung. KI-Beiträge werden nur durch
Co-Autor-Credit anerkannt, wenn Donghui es explizit verlangt;
Co-Autor-Credit wird nicht standardmäßig hinzugefügt. Entwicklung und
Verifizierung sind in der [Fortschrittsaufzeichnung](../../../V1_PROGRESS.md)
dokumentiert.

## Lizenz

[MIT](../../../LICENSE)

<sub>Aus dem englischen Quell-Commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> übersetzt; die englischen Dokumente sind maßgeblich.</sub>
