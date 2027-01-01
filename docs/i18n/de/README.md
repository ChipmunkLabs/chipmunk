<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Symbol der Chipmunk-App" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>Deine Modelle. Dein Arbeitsbereich. Deine Entscheidungen.</strong></p>

<p align="center">Ein lokal ausgerichteter KI-Arbeitsbereich für macOS. Eine Begleit-App für das iPhone ist in Entwicklung.</p>

<p align="center">
  <a href="#schnellstart">Schnellstart</a> ·
  <a href="#arbeitsbereich">Funktionen</a> ·
  <a href="#modellauswahl">Modelle</a> ·
  <a href="../../../docs/User-guide.md">Benutzerhandbuch</a> ·
  <a href="#projektstatus">Projektstatus</a> ·
  <a href="CONTRIBUTING.md">Beitragen</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <strong>Deutsch</strong> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">Alle Sprachen</a></p>

Chipmunk vereint alltägliche Unterhaltungen, persönliche Assistenten, Dokumente
und Programmierung mit ausdrücklicher Freigabe in einer nativen App. Nutze ein
Modell auf deinem Mac, organisiere deine Arbeit lokal und setze sie auf einem
gekoppelten Gerät fort, wenn dein Hostrechner verfügbar ist. Du entscheidest, auf
welche Dateien, Konten und Vorgänge der Assistent zugreifen kann.

> **Entwicklungsstatus:** Chipmunk für macOS 1.0.0 (100) ist als New Year Preview auf GitHub verfügbar, zur eigenverantwortlichen Erprobung in vertrauenswürdigen Projekten. Es handelt sich nicht um eine für den Kundeneinsatz qualifizierte oder notarisierte Produktionsversion. Die iPhone-Begleit-App wurde im Simulator und anhand eines unsignierten Builds geprüft; Installation und Kopplung mit echten Geräten müssen noch geprüft werden.

## Schnellstart

### macOS

Hast du die Mac-App bereits gebaut? Öffne sie. Ein neues Profil auf einem
unterstützten Gerät wählt automatisch das kostenlose Apple-Modell auf dem Gerät,
wenn es verfügbar ist — ohne Server, API-Key, Konto oder Cloud-Fallback. Ist es
nicht verfügbar, erklärt Chipmunk den Grund und bietet eine explizite Einrichtung
eines lokalen Servers; das Durchsuchen von Chats, Artifacts und Projektdateien
bleibt ohne Modell verfügbar.

Ein Build aus den Quellen erfordert für die getestete lokale Version einen Mac mit
Apple silicon und die vollständige Installation von Xcode als aktive
Entwicklerumgebung. Das minimale Deployment-Ziel der App ist macOS 13.0; einzelne
Funktionen haben OS-, Hardware- oder Verbindungsanforderungen.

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

Die lokale Startdiagnostik verwendet ein temporäres Profil mit einem simulierten
Loopback-Stream, einschließlich gespeicherter Historie und gemeldeter Tokens. Sie
fragt weder ein Modell noch ein echtes Anbieterkonto ab. Nutze `bash
Tools/qualify-local.sh --help` für die optionalen Testfälle für das native Layout
und die lokale Toolchain.

Die Python-Laufzeit in der festgelegten Version wird beim ausdrücklichen
Build-Schritt abgerufen, nicht bei der Nutzung der Anwendung. Bei einem Build mit
integrierter Laufzeit ist für isolierte Prüfungen keine separate
Python-Installation nötig. Die gewöhnliche App kann auch ohne diesen optionalen
Cache gebaut werden.

Starte mit einer temporären Testbibliothek (beende zuerst jeden vorhandenen
Chipmunk-Prozess):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Der temporäre Modus trennt App-Daten; er ist **keine** Sandbox des
Betriebssystems. Die optionale [isolierte
Python-Prüfung](../../../docs/Isolated-Python.md) ist ein separater Worker mit den
Einschränkungen der App Sandbox, verfügbar nur in einem Build, der die
verifizierte Runtime bündelt. Er führt einen ausdrücklich geprüften synchronen
unittest in einer temporären Kopie aus. Er schreibt nie in das Originalprojekt und
fällt nicht auf eine gewöhnliche Prüfung in einem vertrauenswürdigen Projekt
zurück. Andere Projektläufe behalten die normalen Mac-Berechtigungen.

Für Installation, Rollback und unterstützte Systeme lies den
[Mac-Release-Guide](../../../docs/Mac-release.md). Die öffentliche Vorschau wird
als ZIP mit passender Prüfsumme bereitgestellt, nicht als notarisierter Installer.

### Installation eines GitHub-Releases

Lade das ZIP der aktuellen Vorschau und die passende SHA-256-Prüfsumme von der
[offiziellen
GitHub-Releases-Seite](https://github.com/ChipmunkLabs/chipmunk/releases)
herunter. Das getestete Mac-Paket ist für Apple silicon (arm64); macOS 13.0 ist
sein Deployment-Ziel, keine Garantie, dass jede Funktion auf diesem OS
funktioniert. Apple Intelligence erfordert einen kompatiblen Mac mit macOS 26 oder
neuer. Bevorzuge ein **mit Developer ID signiertes und von Apple notarisiertes**
Release.

Prüfe das Archiv auf dem Mac anhand der Prüfsumme aus demselben Release (zum
Beispiel im Terminal in Downloads, führe `shasum -a 256 -c
"YOUR-ARCHIVE.zip.sha256"` aus und ersetze das Beispiel durch den Namen der
heruntergeladenen Prüfsummendatei). Installiere nicht, wenn die Werte abweichen.
Klicke doppelt auf das verifizierte ZIP, um es zu entpacken, und verschiebe dann
das gesamte `Chipmunk.app`-Bundle in den Ordner „Programme“ (Applications). Wenn
du einen älteren Build ersetzt, beende Chipmunk, sichere deine Bibliothek und
behalte eine Kopie der vorherigen App, bevor du die neue öffnest.

Eine klar gekennzeichnete lokale oder Community-Vorschau kann ad-hoc signiert sein
statt von Apple notarisiert. macOS kann warnen, dass es den Entwickler nicht
verifizieren kann. Eine übereinstimmende Prüfsumme bestätigt, dass der Download
der veröffentlichten Prüfsumme entspricht; sie ist allein aber kein
Vertrauensnachweis für den Herausgeber.

Nur wenn du der Quelle vertraust und den Download verifiziert hast, versuche, die
App zu öffnen, und folge dann den [Apple-Anweisungen zur Genehmigung pro
App](https://support.apple.com/en-us/102445) in **System Settings → Privacy &
Security → Open Anyway**, falls diese Option verfügbar ist. Das ist optional,
nicht erforderlich für notarisierte Builds, und begründet kein Vertrauen seitens
Apple in die App. Deaktiviere Gatekeeper nicht und ignoriere keine Warnung vor
Schadsoftware. Wenn du unsicher bist, erstelle einen Build aus dem Quellcode oder
warte auf ein notarisiertes Release.

Settings → Help & shortcuts enthält eine optionale **Check for
updates**-Schaltfläche. Sie sucht nur nach deinem Klick nach dem neuesten
öffentlichen stabilen Release auf GitHub, lädt niemals ein Update herunter und
führt es auch nicht aus und nutzt nicht deine GitHub-Zugangsdaten.
Vorschau-/Pre-Release-Versionen sind nicht Teil dieser Stable-Release-Prüfung;
prüfe die Releases-Seite für Vorschauversionen manuell. Öffentliche Releases
bleiben getrennt von lokalen Review-Kandidaten. Maintainer können den
[Release-Signing-Guide](../../../docs/Release-signing.md) für den separaten
Apple-notarisierten Build und den optionalen geschützten GitHub-Workflow nutzen.

### iPhone-Companion

Öffne [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) in Xcode. Für
Simulator-Tests und einen unsignierten generischen iOS-Build folge dem
[iPhone-Companion-Guide](../../../Phone/README.md). Die Installation auf einem
echten iPhone, Signierung und Kopplung mit privaten Geräten bleiben separate, vom
Betreiber freigegebene Schritte.

## Arbeitsbereich

Lies die [Übersicht über native Funktionen und
Releases](../../../docs/Desktop-product-research.md) mit Design-Referenzen und
simulierten Oberflächenansichten und den [integrierten
Produktsprint](../../../docs/Sustained-product-sprint.md) mit neueren Screenshots
der nativen App und dem Umfang der Prüfungen.

| Funktion | Was du tun kannst |
| --- | --- |
| Chat | Streame Antworten, wähle den genauen lokalen Kontext, erstelle eine Abzweigung ab einem gespeicherten Gesprächsschritt, setze Lesezeichen für Nachrichten, wechsle per Tastatur den Chat, öffne schreibgeschützte Referenzfenster, stelle Entwürfe wieder her und gruppiere Projects innerhalb von Sections. |
| Chip | Ein persönlicher Assistent mit Chat-, Coaching-, Quiz- und Brainstorming-Modi. Gespeicherte Unterhaltungen bleiben nach Anbieter getrennt. |
| MiniChips | Arbeite mit benannten Teammitgliedern in gemeinsamen Räumen oder Direktnachrichten. Führe unabhängige Prüfungen nacheinander oder ausdrücklich begrenzte parallele Gruppen auf einer kompatiblen lokalen API durch. Fasse Beiträge zusammen und speichere Aufgabenberichte mit Zuordnung der Beiträge. |
| Code | Durchsuche indexierte Dateien und Symbole, prüfe lokale Git-Commits und exakte Diffs, erstelle einen ausdrücklich geprüften Änderungsplan für mehrere Dateien, stelle die Einrichtung einer Guided coding task wieder her, prüfe Änderungen und genehmige benannte Prüfungen mit tatsächlichem Exit-Status und nachvollziehbaren Testbelegen. |
| Code Review | Prüfe Diffs lokaler Änderungen und GitHub-Pull-Requests, vergleiche Revisionen, mache zeilenweise Notizen und fordere eine Prüfung durch ein lokales Modell an. |
| Artifacts | Native Quelltext- und Vorschauansicht, lokale Suche und Gliederung, geprüfte Änderungen an ausgewähltem Text, Filter nach Projekt und Tag und Verknüpfungen verwandter Artifacts, quellenbasierte Notizen und Prüfung von Zitaten, Checklistenfortschritt, begrenzte Bearbeitung von Markdown-/CSV-Tabellen, Versionsverlauf und -text, PDF im Drucklayout, portable Einzelexporte oder geprüfte Pakete aus mehreren Artifacts. |
| Schedule | Erstelle geprüfte persönliche Routinen mit lokalen Quellen, Zeitzonen und Ruhezeiten, sieh den Posteingang ein, pausiere optional automatische Läufe oder aktiviere allgemeine Ergebnisbenachrichtigungen von macOS. |
| Activity | Öffne anstehende Prüfungen, Aufgaben, Ergebnisse und aktuelle lokale Nachweise von einer zentralen lokalen Seite aus. Prüfe alternativ eine ausgewählte Zusammenfassung zum Kopieren oder zum Erstellen eines Artifact- oder Chip-Entwurfs. |
| Device Link | Kopple Mac oder iPhone ausdrücklich, verfolge laufende Aktivitäten und exakt angebotene Diffs, vergleiche Entwürfe, teile abgeschlossenen gespeicherten Text bewusst und nutze begrenzte Lesezugriffe mit Zwischenspeicherung nur im Arbeitsspeicher. Coding Monitor, umfassender Lesemodus und Steuerungsrechte sind getrennt. |
| Menu bar, Scratchpad und Desktop Chip | Nutze Schnellzugriffe auf den Arbeitsbereich, sieh Modellstatus, lokale Nutzung und redigierte ausstehende Aktivitäten ein, bearbeite ausgewählten Scratchpad-Text, diktiere optional auf dem Gerät und nutze einen schwebenden Begleiter. |
| Stats | Tatsächliche Anfragen, vom Anbieter gemeldete Ein- und Ausgabe-Tokens (sofern verfügbar), Nutzung nach Verbindung, gleitende Summen für 24 Stunden und 7 Tage sowie ein optionales Anfragelimit der App mit dem Zeitpunkt der nächsten verfügbaren Anfrage. |
| Speicherung und Sicherungen | Miss die Speichernutzung nach Kategorien, prüfe die Bereinigung geeigneter älterer Leseergebnisse oder früherer Artifact-Zwischenstände und sichere oder stelle eine lokale Bibliothek wieder her. Keine automatische Löschung. |

**Tastenkombinationen im Alltag:** `⌘N` startet einen Chat, `⌘F` sucht Text in der
aktuellen Unterhaltung, `⌘G` und `⇧⌘G` springen zwischen den Treffern, `⌘K` öffnet
Befehle, `⌥⌘J` wechselt zwischen Chats und `⌥⌘F` durchsucht den gespeicherten
lokalen Arbeitsbereich über Chats, Artifacts, Chip-Unterhaltungen des aktuellen
Anbieters, MiniChips-Räume und Schedule. Nutze die Datei-Schaltfläche oder
`@file`, um Text, lokal extrahierten PDF-Text oder auf dem Gerät per OCR erkannten
Bildtext zu prüfen, bevor du eine Referenz einfügst. Nur der geprüfte Text wird
eingefügt; das Originaldokument/-Bild wird nie ohne ausdrückliche Zustimmung
hochgeladen. Unterstützte Cloud-Verbindungen mit API-Key bieten separat exakte
Bildvorschau und eine Prüfung vor einem einmaligen Upload. Binärdateien werden
normalisiert und nicht im Chatverlauf gespeichert. Nutze `@`, um geprüfte
Referenzen oder Teammitglieder auszuwählen, und `/` für Aktionen oder
Prompt-Vorlagen. Öffne **Saved prompts** (Lesezeichen-Symbol) in einem Chat oder
MiniChips, um eigene ausfüllbare Vorlagen zu erstellen und wiederzuverwenden,
prüfe den ausgefüllten Text und füge ihn ein, ohne ihn zu senden. In einem
Projekt-Chat öffnet das Notiz-Symbol ein Briefing für das Projekt; nutze die
Schaltfläche zur Kontextprüfung, um genau diese Revision explizit in eine lokale
Antwort aufzunehmen. Die Prüfung der Cloud-Anfrage verfügt über eine separate,
nicht standardmäßig aktivierte Option für das Briefing. Normale und verknüpfte
Anfragen enthalten das Briefing nicht automatisch.

Wähle und sortiere optionale Werkzeuge in **Settings → Sidebar** oder **More →
Customize sidebar**. Das normale More-Menü enthält nur versteckte Werkzeuge und
die Anpassungsaktion.

Öffne die Settings mit `⌘,`. **General** speichert dein bevorzugtes Tastenkürzel
zum Senden, optionale standardmäßige Antwortanweisungen, Textgröße, Lesebreite,
Startverhalten und automatisches Folgen der laufenden Antworten. **Local models**
enthält eine ausdrückliche Suche nach lokalen Loopback-Servern; **Cloud models**
verwaltet optionale API-Verbindungen; **Usage & limits** zeigt die tatsächlich
aufgezeichnete Nutzung und das optionale lokale Anfrage-Limit. **Privacy &
access** verlinkt direkt auf Plugin-Freigaben, gekoppelte Geräte und Schedules,
während **Data & backup** die Speicherorte der Bibliothek und Wiederherstellung
verwaltet. Das Menüleistenfenster bietet schnelle Aktionen für den Arbeitsbereich,
eine sichere Zusammenfassung des Modellstatus, Angaben zur letzten Nutzung,
direkte Modelleinstellungen, wenn Einrichtung oder erneute Verbindung nötig ist,
und Optionen zum Ein- und Ausblenden von Desktop Chip. Wähle eine eigene
Akzentfarbe in **Settings → Appearance**, oder importiere/exportiere eine auf
Daten und einen begrenzten Umfang beschränkte `.chiptheme`-Datei mit
Hell/Dunkel-Kontrastvorschau. Wähle in **Menu bar & Chip** das klassische
Pixel-Maskottchen, den vollständig dargestellten Plush Chip oder importiere bis zu
acht persönliche PNG/JPEG-Bilder in deine lokale Bibliothek. Vorhandene
Pixel-Auswahlen bleiben erhalten. Persönliche Bilder nutzen sanfte Bewegung und
Statusmarkierungen.

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="Original-Plush-Chip in Vollkörperform in zwölf Aktivitätsposen" />
  <br /><sub>Aktivitätszustände des Plush Chip aus dem nativen Renderer.</sub>
</p>

Organisiere **Sections → Projects → chats** in der Seitenleiste. Erstelle einen
Abschnitt und lege darin Projekte an oder verschiebe sie dorthin; Projekte ohne
Abschnitt bleiben im Bereich Sections. Einzelchats können einem Abschnitt direkt
zugeordnet sein. Angeheftete oder archivierte Chats werden bevorzugt angezeigt.
Das Entfernen eines Abschnitts löscht nie dessen Projekte, Unterhaltungen,
Entwürfe, Ordner-Links oder Berechtigungsregeln.

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats mit Beispiel-Anfragezahlen, Tokens und einem optionalen gleitenden Nutzungslimit" />
  <br /><sub>Stats im Dunkelmodus, mit simulierten Nutzungsdaten.</sub>
</p>

Stats enthält ein barrierefrei zugängliches Diagramm der Aktivität im gleitenden
Zeitraum für aufgezeichnete Versuche und abgeschlossene Ergebnisse, statt eines
geschätzten Kontingents des Anbieterkontos.

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="Natives Nutzungsdiagramm für einen gleitenden Zeitraum mit abgeschlossenen und anderen aufgezeichneten Versuchen" />
  <br /><sub>Tatsächliche native Nutzungsansicht mit simulierten aufgezeichneten Versuchen.</sub>
</p>

**Data &amp; backup → Optimize library storage** zeigt zur Auswahl geeignete
ältere Schedule-Ergebnisse und zwischenzeitliche Artifact-Versionen. Jede
Kategorie erfordert eine eigene Bestätigung; aktuelle Chats, Artifacts,
Projektdateien, Zugangsdaten und Sicherungen an anderen Orten werden durch diese
Funktion nicht gelöscht.

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="Native Speicher-Optimierungs-Review der Bibliothek mit den exakten geeigneten alten Schedule-Ergebnissen und Artifact-Revisions-Optionen" />
  <br /><sub>Tatsächliche lokale Speicher-Review mit temporären synthetischen Testdaten.</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="Durchsuchbare Chipmunk Settings mit Arbeitsbereich-, Modell-, Datenschutz- und Bibliothekskategorien" />
  <br /><sub>Settings: gängige Einstellungen sind an einem Ort verfügbar.</sub>
</p>

Details zu Bedienelementen, Shortcuts, einzelnen Funktionen und Grenzen findest du
im [Benutzerhandbuch zum Arbeitsbereich](../../../docs/User-guide.md#workspace).

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="Einheitliche lokale Arbeitsbereichssuche mit synthetischen Dokument- und Task-Ergebnissen" />
  <br /><sub>Die Suche im Arbeitsbereich erfolgt privat und nutzt keinen Modellaufruf.</sub>
</p>

**Persönliche Notizen von Chip:** optionale, vom Betreiber selbst verfasste lokale
Notizen zu seinen Präferenzen pro ausgewähltem Anbieter. Prüfe und bearbeite die
Notizen und nimm sie explizit in genau eine nächste Antwort auf dem Mac auf; kein
automatises Sammeln von Erinnerungen aus bestehenden Daten, kein
anbieterübergreifendes Teilen, keine Freigabe für entfernte Geräte.

### Team review in MiniChips

Nutze **Team review** im MiniChips-Raum, um mehrere unabhängige Beitragende zu
wählen und optional einen gesonderten Teilnehmer für die abschließende
Zusammenfassung. Jeder erhält dasselbe Briefing, ohne von früheren Berichten
beeinflusst zu werden; der Teilnehmer für die Zusammenfassung kombiniert dann die
abgeschlossenen Beiträge und identifiziert Meinungsverschiedenheiten oder
ausstehende Prüfungen. Prüfe die vorgesehenen Empfänger vor dem Senden, stoppe
oder setze unfertige Arbeit fort und speichere einen Aufgabenbericht mit Zuordnung
der Beiträge in Artifacts. Lokale HTTP-Verbindungen können explizit zwei oder drei
unabhängige Anfragen gleichzeitig ausführen; der kompatible Server kann sie in die
Warteschlange stellen. Apple Intelligence nutzt eine sequenzielle Ausführung. Eine
nur teilweise abgeschlossene Gruppe von Anfragen wird nie automatisch wiederholt;
unvollständige Berichte werden nicht zusammengefasst. Ein erneuter Versuch
überprüft die ursprünglich gewählte parallele Verbindung und das ursprüngliche
Profil.

Normale sequenzielle Übergaben und private Teammitgliedergespräche bleiben
verfügbar. Für strukturierte Teamprüfungen behält ein erneuter Versuch die
ursprünglichen Profile der Gesprächsschritte und Modelle. Wenn die Rolle, die
Anweisungen oder das tatsächlich ausgewählte Modell eines unfertigen Teammitglieds
sich geändert haben, stelle diese Einstellungen wieder her oder starte eine neue
Prüfung. Eine normale sequenzielle Übergabe kann aktuelle Profile/Modelle für noch
nicht abgeschlossene Arbeit nutzen. Prüfe daher die Zuordnung der Beiträge im
Bericht, bevor du Läufe vergleichst.
[MiniChips-Workflow-Guide](../../../docs/User-guide.md#minichips).

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="MiniChips-Teamraum mit drei gewählten Teammitgliedern, einem unabhängigen Review-Plan und einem Task-Entwurf" />
  <br /><sub>MiniChips-Review-Plan mit synthetischem Task-Text und lokalen Modell-Labels.</sub>
</p>

### Programmieren mit überprüfbaren Ergebnissen

Probiere **Code** (⌘6) aus einem neuen Chat. **Create practice project…** bietet
zwei kleine Python-Aufgaben. Wähle **Count pages**, prüfe jede Datei in einem
temporären Ordner und wähle dann **Review guided repair**. Elf Datensätze auf
Seiten à fünf sollten drei Seiten erfordern. Prüfe das Ergebnis des Ausgangstests,
um zu sehen, wo der ursprüngliche Code eine Seite unterschlägt.

Für deinen eigenen vertrauenswürdigen Ordner öffne **More → Code → Guided coding
task**.

1. Wähle das Projekt, relevante vorhandene Dateien und eine unterstützte
   benannte Prüfung.
2. Prüfe den genauen Befehl und genehmige den Ausgangstest.
3. Entwirf Änderungen oder erlaube dem lokalen Modell, Ersetzungen
   vorzuschlagen — nur mit deinen geprüften Momentaufnahmen des Quellcodes und dem
   tatsächlichen Auszug der Testausgabe.
4. Prüfe jeden Diff. Für geeignete Python-Vorschläge erlaubt **Test a
   copy…**, einen geschützten unittest im integrierten, eingeschränkten Worker auszuführen, bevor Dateien geändert werden. Du kannst zum Editor
   zurückkehren oder die Änderung ausdrücklich anwenden.
5. Genehmige den Kontrolllauf separat. Prüfe den tatsächlichen Exit-Status und ob der Runner ausgeführte Tests gemeldet hat. Null
   passende Tests oder eine unbestätigte Anzahl der gemeldeten Tests gilt nicht als bestätigte benannte Prüfung. Wenn sie fehlschlägt, stehen bis zu drei
   vom Betreiber kontrollierte Reparaturrunden bereit, sofern die vorliegenden Ergebnisse es rechtfertigen.

**Save checkpoint… → Minimal JSON** zeichnet Dateianzahlen und beobachtete
Ergebnisse auf, ohne Befehle, Pfade, Logs, Ziele oder Projekttext. **Preview
receipt…** zeigt dieselbe Zusammenfassung, die der iPhone-Companion offline lesen
kann. Der Export beschreibt einen vergangenen Lauf und erteilt keine Berechtigung
zum Ausführen, Bearbeiten oder Koppeln.

Code-spezifische Einstellungen erlauben, Textgröße, Syntaxfarben, die Spalte mit
den Zeilennummern und die Standard-Einrückung anzupassen, ohne die Projektdateien
zu ändern.

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="Native Code-Einstellungen mit Bedienelementen für Schriftgröße, Zeilennummern, Syntax und Einrückung" />
  <br /><sub>Native Code-Editor-Präferenzen, aufgenommen mit synthetischem Quellcode.</sub>
</p>

Der native Code-Arbeitsbereich enthält Tabs, Quelltext mit Syntaxhervorhebung und
einen Editor für die Arbeitskopie mit Zeilennummern, Suche, Einrückung und nativem
Rückgängigmachen und Wiederholen. Das Speichern der Arbeitskopie öffnet einen
exakten Diff; er ändert das Projekt nicht stillschweigend. Eine Guided coding task kann
eine ausdrücklich geprüfte, namentlich ausgewählte Prüfung oder eine geeignete isolierte Python-Prüfung verlangen, bevor sie eine Reparatur präsentiert.

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="Native Chipmunk-Code-Arbeitsbereich mit Guided task, Datei-Tabs, Quelltext mit Syntaxhervorhebung und ausdrücklichen Bedienelementen zur Prüfung" />
  <br /><sub>Tatsächlicher nativer Code-Arbeitsbereich, aufgenommen mit temporärem synthetischem Quellcode.</sub>
</p>

Code enthält außerdem die exklusive Erstellung einer geprüften Quellcode- oder
Textdatei unter einem vorhandenen Projektordner, Navigation zu erkannten Diagnosen
und journalgestützte Wiederherstellung und Rückgängig-Funktion für mehrere
Dateien, solange die gespeicherten Dateiversionen noch übereinstimmen.

Das Änderungsjournal unterstützt die Wiederherstellung exakter Versionen und das
Rückgängigmachen gespeicherter Änderungen. Zur Wiederherstellung einer Guided task speichert Chipmunk die geprüfte Konfiguration von Ziel, Pfad und Runner, Nachweise in
begrenztem Umfang und Datei-Fingerabdrücke; das Wiederherstellen einer Einrichtung
erfordert weiterhin eine erneute Prüfung des Quellcodes und einen Ausgangstest.
Keine frühere Genehmigung wird wiederverwendet. **Plan** fordert nur Vorschläge zu
geprüften Kandidaten mit ausdrücklicher Quellcodevorschau an. **Git history**
bietet schreibgeschützte lokale Commit-/Branch-Vergleiche und begrenzte kopierbare
Zusammenfassungen ohne Quellcode; **Working changes** unterstützt separat das
geprüfte Entfernen von Änderungen aus dem Git-Index sowie eine exakte
Rückgängig-Funktion für den gespeicherten Vorgang, ohne Dateien auf der Festplatte
zu verändern. **Project Search** erlaubt das Navigieren zu Text und Symbolen in
der exakten Version.

Nichts wird angewendet oder wiederholt, nur weil ein Modell es vorschlägt. Der Runner für Prüfungen nutzt ausschließlich unterstützte vordefinierte Befehle, keine beliebig vom
Modell generierten Shell-Befehle. Projekt-Skripte laufen mit den Berechtigungen
deines Kontos; führe Prüfungen nur in vertrauenswürdigen Projekten aus. Prüfe
Änderungen und Testergebnisse selbst.

Gradle- und Maven-Prüfungen erfordern ein kompatibles lokales JDK und einen
ausführbaren Runner oder einen unterstützten Projekt-Wrapper. Rust- und
Go-Prüfungen nutzen Offline-Abhängigkeitseinstellungen; pytest erfordert einen
installierten Runner und eine ausdrückliche Konfiguration des Stammverzeichnisses.
Die Vorgaben für .NET VSTest und reine Builds erfordern ein eindeutiges Manifest
im Stammverzeichnis und vorher wiederhergestellte Abhängigkeiten. Offline-Flags
sind keine Netzwerk-Sandbox; Build-Code und die Initialisierung von Wrappern
behalten die Berechtigungen des Mac-Kontos.

[Guide zum Coden mit realen Tasks](../../../docs/Coding-real-task-guide.md) ·
[Aktuelle Roadmap und Benchmark-Plan](../../../docs/ROADMAP-delivery-audit.md) ·
[Reproduzierbare
Coding-Vergleichs-Fixtures](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

Die aktuelle Implementierung fügt **Subagents** in Code für eine geführte Prüfung
ausdrücklich ausgewählter Momentaufnahmen des Quellcodes hinzu (bis zu sechs
Dateien, 48 KB). Wähle 2–6 verschiedene Reviewer-Rollen, prüfe den Quellcode und
die vorgeschlagene Aufrufzahl und genehmige dann die Prüfung mit begrenztem
Umfang. Jede Rolle erhält unabhängigen Kontext. Apple Intelligence läuft seriell;
wähle explizit eine Gruppe von zwei oder drei Beitragenden auf einer kompatiblen
lokalen HTTP-Route. Der Server kann Anfragen in die Warteschlange stellen. Die
optionale Zusammenfassung beginnt erst, wenn alle erforderlichen Beiträge
erfolgreich abgeschlossen sind. Stoppe die Prüfung oder speichere ihr Ergebnis mit
Zuordnung der Beiträge in Artifacts. Bis zu 24 Berichte mit begrenztem Umfang
werden lokal als Checkpoints gesichert, mit abgeschlossenen und unterbrochenen
Zuständen, Anzeigen, Umbenennen und Löschen und explizitem Artifact-Export, ohne
automatische Wiederholung. Subagents führen keine Tests aus, bearbeiten keine
Dateien, rufen keine Werkzeuge auf, senden keine Nachrichten und führen keine
externen Schreibvorgänge aus. Lokale Tests mit Testdaten und eine tatsächliche
Prüf- und Zusammenfassungsaufgabe mit Apple Intelligence auf dem Gerät
verifizierten die unabhängigen Aufrufe und die Übergabe an Artifacts. Befunde des
Modells erfordern weiterhin menschliche Verifizierung. Parallele Reviews bieten
separate Streams und dauerhaft gespeicherte Zwischenstände, keine automatische
Wiederholung und keine Geschwindigkeitsgarantie. Das ist keine autonome
Programmierung und kein Nachweis eines mit OpenCode oder Grok gleichwertigen
Funktionsumfangs.

## Modellauswahl

| Modellquelle | Einrichtung | Wo die Inferenz läuft |
| --- | --- | --- |
| Apple Intelligence | Wähle Apple Intelligence in der Modellauswahl, wenn verfügbar. | Apples On-Device-Systemmodell auf dem Mac |
| Kompatible lokale Modelle | Verbinde einen OpenAI-kompatiblen Loopback-Server (zum Beispiel oMLX, Ollama oder LM Studio) und wähle ein Modell. | Dein gewählter lokaler Server |
| OpenAI-/Anthropic-/Gemini-/Grok-API | Gib deinen eigenen API-Key an und prüfe jede vorgeschlagene Cloud-Anfrage. Speichere den Schlüssel optional im Schlüsselbund dieses Macs; stelle die Verbindung ausdrücklich neu her. | Der gewählte externe Anbieter; Gebühren können anfallen |

Die lokalen Abläufe mit oMLX/Qwen und Apple Intelligence auf dem Gerät wurden in Chipmunk geprüft. Die
Kompatibilität von Servern, Modellen und Werkzeugen hängt von der gewählten
Laufzeitumgebung ab; die Tabelle impliziert nicht, dass jedes Modell oder jede
Konfiguration geprüft wurde. Cloud-Anfragen sind optional, und es gibt keinen
automatischen Wechsel von lokaler Inferenz zu einer kostenpflichtigen Verbindung. Die optionalen Textverbindungen zu Gemini und Grok und der Speichern des API-Keys pro
Anbieter sind mit lokal simulierten Übertragungswegen geprüft, nicht mit echten kostenpflichtigen Konten. Chat-Abonnements gewähren nicht automatisch API-Zugriff.

**Apple-On-Device-Nutzung:** Apple dokumentiert [keine Inferenzgebühr pro
Anfrage](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)
für das lokale Modell, ohne veröffentlichtes festes Nachrichtenkontingent für die
Nutzung im Vordergrund. [Systembedingungen können die Arbeit
drosseln](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977). Für
Chipmunks integrierte Apple-Route ist kein separater API-Key erforderlich. Sie
erfordert macOS 26 oder neuer, einen kompatiblen Mac, aktiviertes Apple
Intelligence und verfügbare Sprachressourcen. Kontextgröße, Sprachunterstützung,
Modellverfügbarkeit, Systemressourcen und gleichzeitige Verarbeitung setzen
weiterhin Grenzen. Das ist kein unbegrenzter Kontext und keine garantierte
ununterbrochene Generierung, und Chipmunk nutzt nicht Apples Private Cloud
Compute-Route für diese Funktion.

[Modelle, Zugangsdaten und
Abrechnungsdetails](../../../docs/User-guide.md#model-choices)

Öffne **More → Stats** (oder `/stats`), um die von Chipmunk aufgezeichneten
Zähler, die tatsächliche Token-Nutzung, wenn ein Anbieter sie meldet, und ein
gleitendes Anfragelimit zu sehen, das du wählen kannst. Unbekannte
Anbieterkontingente oder Zeitpunkte zur Erneuerung der Kontingente bleiben
unbekannt; das App-Limit zu ändern verändert kein externes Abonnement, keine
Rechnung und kein Anbieterlimit.

## Plugins

Erweiterungen nutzen explizite Projektfreigaben und Service-Verbindungen. Geprüfte
Schreibvorgänge benötigen eine von der Suchberechtigung getrennte Freigabe und
werden jeweils einzeln genehmigt.

| Integration | Verfügbare Workflows |
| --- | --- |
| GitHub | Durchsuche Issues/PRs und prüfe Diffs; geprüfte Erstellung von Issues und Issue-/PR-Kommentare über eine autorisierte GitHub-CLI-Verbindung. |
| Gmail | Durchsuche Threads; prüfe und erstelle Entwürfe oder bestätige explizit eine E-Mail an genau einen Empfänger mit einem autorisierten, manuell bereitgestellten Token. |
| Slack | Durchsuche erlaubte Nachrichten; prüfe und veröffentliche eine eigenständige Nachricht in einen vorhandenen, nicht geteilten Kanal, dem du angehörst. |
| Linear | Durchsuche Issues; prüfe und erstelle ein Issue in einem autorisierten Team. |
| Sentry | Durchsuche Fehler in der verbundenen Organisation; prüfe und füge einen Issue-Kommentar in der verbundenen Organisation hinzu. |
| Context7 | Schlage Bibliotheksdokumentation und Beispiele nach. |
| Brave Search | Rufe Web-Trefferlinks und Snippets ab. |

Lies die [Servicetabelle und den
Verbindungs-Guide](../../../docs/User-guide.md#plugins), bevor du ein Konto
konfigurierst. Jeder Schreibvorgang erfordert eine explizite Freigabe auf
Projektebene, einen vorhandenen, vom Betreiber gestellten Token mit
Anbieterberechtigungen (oder den autorisierten GitHub-CLI-Login) und eine exakte,
einmalige Genehmigung. Chipmunk fordert nicht automatisch weitere Berechtigungen
an. Verbindungen mit reiner Suchfunktion bleiben schreibgeschützt; Brave und
Context7 haben keine Schreibaktionen. Massenversand, Slack-Direktnachrichten und
Nachrichten in geteilten Kanälen, beliebige schreibende API-Aufrufe, Einreichen
von PR-Reviews und andere undokumentierte Schreibvorgänge werden nicht
unterstützt. Die Prüfung mit echten Anbieterkonten bleibt separat.

Ein separater nativer **Plugins → On this Mac · Calendar & Reminders**-Adapter
unterstützt explizite OS-Autorisierung, begrenzte Prüfung des lokalen Kalenders
und einzeln genehmigte Erstellung von Terminen und Erinnerungen. Er bearbeitet oder löscht keine bestehenden Einträge und erstellt keine Einladungen. Ausgewählte Kalenderkonten können Daten mit externen Diensten synchronisieren; die Berechtigung des Betriebssystems und das
Verhalten mit echten Konten erfordern noch eine Qualifizierung. Lies den [nativen
Agenda-Guide](../../../docs/User-guide.md#native-calendar-and-reminders).

Für eigene Erweiterungen öffne **Plugins → Manage custom plugins…**, um einen
lokalen Loopback-HTTP-MCP-Server zu registrieren, seine bereitgestellten Werkzeuge
zu ermitteln, den vollständigen Deskriptor und die exakten JSON-Argumente zu
prüfen und einen Aufruf explizit zu genehmigen. Die lokale Protokollverbindung ist mit
einem temporären Echo-Server sowie mit Tests mit definierten Testdaten geprüft. Es
handelt sich weder um einen universellen Konnektor für entfernte Server noch um
einen automatischen Werkzeug-Runner. eigene Server müssen von ihrem Betreiber
gestartet werden, und ihre eigenen Aktionen können auf andere Dateien oder
Netzwerke zugreifen. Keine beliebigen Header, keine automatischen Werkzeugaufrufe.

## Daten, Datenschutz und Berechtigungen

- Lokale Verbindungen nutzen deinen gewählten Host und deine lokale Bibliothek.
  Cloud-Anfragen und Plugin-Suchen legen ihre Ziele ausdrücklich offen.
- Das Verlinken eines Projektordners gewährt keinen uneingeschränkten
  Modellzugriff. Prüfe Dateiinhalte oder ausgewählte Auszüge, bevor du sie
  einreichst.
- Device Link ist an eine lokale Adresse gebunden; jeder Fernzugriff erfordert deine eigene private
  Verbindung, einen übereinstimmenden Fingerabdruck und eine explizite
  Geräte-Freigabe.
- Geplante Aufgaben laufen nur, solange Chipmunk geöffnet und der zugehörige Mac verfügbar ist.
- Modellausgaben und Werkzeugergebnisse werden nicht als Genehmigung oder
  Nachweis einer abgeschlossenen Aktion behandelt.

### Ein Artifact zwischen Bibliotheken mitnehmen (Qualifizierung ausstehend)

Nutze das Optionsmenü eines Artifacts für **Export portable artifact…**.
Exportiere den aktuellen Titel, Typ und Text; nimm optional gespeicherte Versionen
oder kopierte Quellbelege auf. Die separate `.chipartifact`-Kopie ist nicht
verschlüsselt, prüfe daher die ausgewählten Felder und das Ziel. Wähle in
Artifacts **Transfer → Import portable artifact…**, prüfe die Vorschau und
importiere als neues, unverknüpftes Artifact. Vorhandene Artifacts werden nie
überschrieben, und die Kopie enthält keinen Projektzugriff, keine Pins, keine
lokalen Identitäten und keine Anbieter-Zugangsdaten. Der Export als Klartext
bleibt für gewöhnliche Editoren verfügbar.

Für eine verwandte Dokumentsammlung wähle **Transfer → Export artifact packet…**
und kreuze explizit 2–20 Artifacts an. Prüfe den aktuellen Text und nimm optional
gespeicherte Versionen, kopierte Quellnotizen und Beziehungen zwischen den
angekreuzten Dokumenten auf; alle drei zusätzlichen Optionen sind standardmäßig
aus. Das unverschlüsselte `.chippacket` (16-MB-Limit) enthält keine originalen
lokalen IDs, Tags, Pins, Projekt-Freigaben oder Zugangsdaten. **Transfer → Import
artifact packet…** zeigt eine Vorschau des Manifests und erstellt vollständig
neue, nicht abgelegte Artefakt-, Versions- und Quellenidentitäten in einer
einzelnen Transaktion. Nur die einbezogenen Beziehungen werden zwischen diesen
neuen Kopien neu zugeordnet. Diese Workflows warten auf die abschließende Prüfung des kombinierten Release-Kandidaten.

### Eine Bibliothek sichern und wiederherstellen

Nutze **Settings → Data & backup → Back up**, um eine unverschlüsselte
`.chipbackup`-Datei zu exportieren. Stelle sie in einer separaten Bibliothek
wieder her; wähle die Bibliothek beim Start und prüfe die pausierten
wiederhergestellten Zeitpläne, bevor du sie aktivierst. Halte Sicherungsdateien
privat und teile sie nie als gewöhnliche Bug-Report-Anhänge. [Anweisungen zu
Sicherung, Einspielen und
Wiederherstellung](../../../docs/User-guide.md#back-up-and-restore-a-library).

## Projektstatus

Chipmunk wird unabhängig entwickelt und ist derzeit als lokaler
Mac-Release-Kandidat geprüft. Die Implementierung enthält native Swift-Komponenten
und den erhaltenen ursprünglichen Node/web-Prototyp. Der letzte
Entwicklungsdurchgang enthält echte lokale Programmier-Testfälle mit tatsächlichen
Testausgaben und einen begrenzten Reparatur-Workflow. Daraus folgt weder eine
Überlegenheit gegenüber anderen Produkten noch eine Zusicherung universeller
Kompatibilität.

- [Release-Notes der 1.0.0-Vorschau](../../../docs/Release-notes-1.0.0.md)
- [Fortschritts- und Prüfprotokoll](../../../V1_PROGRESS.md)
- [Aktueller Umfang und ausstehende Qualifizierung](../../../docs/Mac-roadmap-status.md)
- [Prüfung der Roadmap-Umsetzung und Plan für Vergleichsbenchmarks](../../../docs/ROADMAP-delivery-audit.md)
- [Mac-Release- und Rollback-Guide](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Mac Link für ein
  einzelnes Element](../../../docs/Mac-Link.md)
- [Testnotizen zum originalen Node-Prototyp](../../../docs/User-guide.md#original-nodeweb-prototype)

Interoperabilität mit physischen Geräten, Prüfungen mit echten Anbietern und Konten, Barrierefreiheit und ein breiterer Vertrieb sind weiterhin offene
Qualifizierungsschritte. Für reproduzierbare Befunde nutze die
[Bug-Report-Vorlage](../../../.github/ISSUE_TEMPLATE/bug_report.md). Bereinige
Protokolle stets und nimm niemals Zugangsdaten, private Chats oder Kopplungscodes
auf.

## Warum ich Chipmunk gestartet habe

Die Idee zu Chipmunk entstand, als ich lokale Modelle auf meinem Mac Studio
betrieb und von meinem MacBook darauf zugriff. Der Ablauf erforderte eine separate
Konfiguration, einen Tunnel und eine CLI, und ich konnte dieselbe Unterhaltung
nicht zuverlässig auf dem iPhone fortsetzen. Ich wollte einen einzigen Ort für
alltägliche Fragen, persönliche Unterstützung und Projekte, ohne die Umgebung
jedes Mal neu einrichten zu müssen. Chipmunk ist mein Versuch, diese Werkzeuge in
einem einheitlichen Arbeitsbereich zusammenzuführen.

## Attribution der Entwicklung

Die Beiträge über Claude Code zu Chipmunk entstehen mit meinen lokal betriebenen
KI-Modellen. Claude Code dient dabei als Werkzeug für die Arbeit mit diesen
Modellen.

Donghui Kim bestimmt die Ausrichtung des Produkts. KI-Beiträge werden nur durch
die Angabe als Co-Autor gewürdigt, wenn Donghui dies ausdrücklich verlangt. Eine
Co-Autor-Angabe wird standardmäßig nicht hinzugefügt. Entwicklung und Überprüfung
sind im [Fortschrittsprotokoll](../../../V1_PROGRESS.md) dokumentiert.

## Lizenz

[MIT](../../../LICENSE)

<sub>Aus dem englischen Quell-Commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> übersetzt; die englischen Dokumente sind maßgeblich.</sub>
