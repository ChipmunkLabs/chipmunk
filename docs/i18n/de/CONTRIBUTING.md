# Beitragen zu Chipmunk

<p align="center"><a href="README.md">README</a> · <a href="../../../CONTRIBUTING.md">English</a> · <a href="../../../CONTRIBUTING.ko.md">한국어</a> · <a href="../../../CONTRIBUTING.zh-CN.md">简体中文</a> · <a href="../zh-TW/CONTRIBUTING.md">繁體中文</a> · <a href="../es/CONTRIBUTING.md">Español</a> · <a href="../fr/CONTRIBUTING.md">Français</a> · <strong>Deutsch</strong> · <a href="../hi/CONTRIBUTING.md">हिन्दी</a> · <a href="../ar/CONTRIBUTING.md">العربية</a> · <a href="../bn/CONTRIBUTING.md">বাংলা</a> · <a href="../pt-BR/CONTRIBUTING.md">Português (Brasil)</a> · <a href="../id/CONTRIBUTING.md">Bahasa Indonesia</a> · <a href="../ur/CONTRIBUTING.md">اردو</a> · <a href="../ru/CONTRIBUTING.md">Русский</a> · <a href="../ja/CONTRIBUTING.md">日本語</a> · <a href="../pcm/CONTRIBUTING.md">Nigerian Pidgin</a> · <a href="../ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="../README.md">Alle Sprachen</a></p>

Vielen Dank für dein Interesse an Chipmunk — einem lokal ausgerichteten
KI-Arbeitsbereich für macOS mit einer Begleit-App für das iPhone in Entwicklung.
Diese Anleitung erklärt, wie du einen lokalen Build einrichtest, die Prüfungen des
Projekts ausführst und eine Änderung von der Idee bis zum zusammengeführten Pull
Request begleitest.

Chipmunk wird unabhängig entwickelt und seine macOS-App ist als öffentliche
Vorschau für die Erprobung in vertrauenswürdigen Projekten verfügbar, nicht als
qualifizierte Produktionsversion. Neue Beitragende sollten mit einer sich aktiv
weiterentwickelnden Codebasis rechnen und kleine, gut verifizierte Änderungen
größeren Neufassungen vorziehen.

## Möglichkeiten beizutragen

- **Melde ein reproduzierbares Problem** mit der [Bug-Report-Vorlage](../../../.github/ISSUE_TEMPLATE/bug_report.md).
- **Schlage eine Funktion oder Verbesserung vor** in einem Issue, das
  Motivation, erwartetes Verhalten und deine Verifizierung beschreibt.
- **Verbessere die Dokumentation** in `docs/`, dem [Benutzerhandbuch](../../../docs/User-guide.md)
  oder dem [README](README.md).
- **Korrigiere oder implementiere Code** in der nativen App, dem gemeinsamen Kern,
  dem iPhone-Companion oder dem erhaltenen Node/web-Prototyp.

Prüfe vor umfangreicheren Änderungen vorhandene Issues, um Duplikate zu vermeiden,
und sieh dir den [aktuellen Umfang und die ausstehende
Qualifizierung](../../../docs/Mac-roadmap-status.md) und das [Fortschritts- und
Prüfprotokoll](../../../V1_PROGRESS.md) an, damit deine Änderung zur aktuellen
Roadmap passt und nicht einen bereits veränderten Bereich betrifft.

## Voraussetzungen

Das getestete Entwicklungs-Setup für die macOS-App ist:

- Ein **Mac mit Apple silicon** mit **vollständigem Xcode als aktiver Entwicklerumgebung** (die
  Swift-Toolchain, der Simulator und `xcodebuild` kommen von Xcode, nicht
  nur von den Command Line Tools).
- **macOS 13.0** als minimales Deployment-Ziel der App. Einzelne Funktionen
  haben höhere Anforderungen an Betriebssystem, Hardware oder Verbindung — zum Beispiel
  erfordert Apple Intelligence einen kompatiblen Mac mit macOS 26 oder
  neuer.
- **Node.js 20 oder neuer** zum Ausführen oder Testen des originalen
  Node/web-Prototyps.
- **Python 3** nur für optionale Werkzeuge, wie den Abruf der isolierten
  Python-Runtime und die Skripte für Build-Eingabemanifeste.

Builds der Anwendung für Windows und Linux sind nicht Teil des aktuellen
verifizierten Setups. Der gemeinsame Kern (siehe [Überblick über die
Architektur](#überblick-über-die-architektur)) ist so organisiert, dass künftig
ein gemeinsamer Kern in C++ oder Rust neben dem aktuellen Swift-Kern bestehen oder
ihn ersetzen kann, ohne die UI zu berühren.

## Lokale Einrichtung

Klone das Organisations-Repository und baue vom Stammverzeichnis des Repositorys
aus:

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

Dann starte die App:

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Ein neues Profil auf einem unterstützten Gerät wählt automatisch Apples
kostenloses On-Device-Modell, wenn es verfügbar ist, ohne Server, API-Key, Konto
oder Cloud-Fallback. Um mit einer temporären Testbibliothek statt deiner echten zu
starten (beende zuerst jeden vorhandenen Chipmunk-Prozess):

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

Der temporäre Modus trennt App-Daten; er ist keine Sandbox des Betriebssystems.

## Build-, Run- und Test-Befehle

Alle Befehle unten laufen vom Stammverzeichnis des Repositorys aus.

### Native macOS-App

```bash
# Kompiliere das Swift-Paket und führe die Unit-Tests aus. Die
# Testfälle zum Designvergleich zu überspringen entspricht den dokumentierten
# Befehlen im Benutzerhandbuch und im Release-Guide.
swift build
swift test --skip ZZDesignCompareTests

# Der lokale Prüfablauf vor der Release-Arbeit.
# Füge --help für optionale Testfälle für Layout und Toolchain hinzu.
bash Tools/qualify-local.sh

# Erstelle das .app-Bundle mit ad-hoc-Signierung und öffne es.
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Einige Streaming-Fälle in `ChatViewModelOrchestrationTests` sind timingabhängig:
in einem Verifizierungslauf für diesen Guide meldeten sie Fehler mit „time out
waiting“ unter der Standard-Parallelausführung der Tests, während dieselbe Suite
alle 58 Testfälle mit `swift test --no-parallel --filter
ChatViewModelOrchestrationTests` bestand. Wenn du eine Häufung von Timeout-Fehlern
in dieser Suite siehst, führe sie erneut seriell aus, bevor du sie als
Regressionen behandelst.

Der optimierte Release-Kandidat erfordert zusätzliche optionale Schritte: den
Abruf der Python-Laufzeit in der festgelegten Version (`python3
Tools/IsolatedRunner/prepare-runtime.py --fetch`), den Build mit `make-app.sh
release --candidate` und die `Tools/verify-candidate.sh`-Prüfungen. Diese sind
plattform- und toolchain-abhängig; der
[README-Schnellstart](README.md#schnellstart) und der
[Mac-Release-Guide](../../../docs/Mac-release.md) dokumentieren die vollständige
Sequenz.

### iPhone-Companion (optional)

Die Begleit-App ist ein separates Xcode-Projekt. Baue sie ohne Signierung und
führe ihre Simulator-Tests aus:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# Ersetze bei Bedarf den Gerätenamen und das OS eines installierten Simulators.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

Lies [Phone/README.md](../../../Phone/README.md) für Details. Installation auf
einem echten Gerät, Signierung und Kopplung mit echten Geräten bleiben separate,
vom Betreiber freigegebene Schritte.

### Node/web-Prototyp (optional)

Der ursprüngliche Prototyp ist unter `Legacy/prototype/` archiviert und wird weiterhin dort getestet:

```bash
cd Legacy/prototype
npm start   # startet den Loopback-Host (node src/host.js)
npm test    # führt node --test tests/ aus
```

Testnotizen zum Prototyp stehen im
[Benutzerhandbuch](../../../docs/User-guide.md#original-nodeweb-prototype).

### Continuous Integration

In diesem Repository gibt es keine kostenpflichtige CI: die Überprüfung läuft
lokal, und Workflows, die Kosten für von GitHub bereitgestellte Runner verursachen
würden, werden vermieden. Führe die relevanten Prüfungen auf deinem Rechner aus
und melde, welche erfolgreich waren.

## Überblick über die Architektur

- **`Sources/ChipmunkCore/`** — plattformunabhängige Logik: Modelle, der
  lokale Modellkatalog, der Sitzungsspeicher und Schnittstellen zur Inferenz. Heute ein SwiftUI-Bibliotheksziel; konstruiert so, dass ein gemeinsamer Kern
  (C++ oder Rust, noch eine offene Entscheidung) daneben bestehen oder den aktuellen Kern ersetzen kann, ohne die UI zu berühren.
- **`Sources/ChipmunkApp/`** — nur die SwiftUI-macOS-Oberfläche, plus
  App-Ressourcen.
- **`tests/ChipmunkCoreTests/`** und **`tests/ChipmunkAppTests/`** —
  Unit-Tests für die Kernlogik und die Koordination des ViewModels über das
  reale `ChatViewModel`, `SessionStoring` und `OMLXClient`.
- **`Phone/`** — das iPhone-Companion-Xcode-Projekt mit seinen eigenen
  Vertrags- und visuellen Tests mit Testdaten unter `Phone/Tests/`.
- **`Legacy/prototype/`** (`src/`, `public/`, `tests/*.test.js`, `package.json`) —
  der originale Stage-0-Node/web-Prototyp, bewusst archiviert. Seine Dateien und sein Verhalten dienen als Grundlage für die Migration; lösche oder ersetze sie nicht, ohne den Plan zu besprechen.
- **`Tools/`** — Build-, Signierungs-, Qualifizierungs- und Prüfskripte (Shell und Python), einschließlich `make-app.sh`,
  `qualify-local.sh` und `verify-candidate.sh`.
- **`docs/`** — Guides und Aufzeichnungen: das [Benutzerhandbuch](../../../docs/User-guide.md),
  [Release und Rollback](../../../docs/Mac-release.md),
  [Roadmap-Status](../../../docs/Mac-roadmap-status.md), [isoliertes
  Python](../../../docs/Isolated-Python.md) und mehr.
- **`.github/ISSUE_TEMPLATE/`** — die [Bug-Report-Vorlage](../../../.github/ISSUE_TEMPLATE/bug_report.md).

Das Paket wird mit Swift Package Manager gebaut (nicht mit einem von Hand
erstellten `.xcodeproj`), damit die App ohne grafische Oberfläche mit `swift
build` und `swift test` gebaut werden kann.

## Coding-Konventionen

- **Kleine, überprüfbare Änderungen.** Eine sinnvolle Änderung pro Pull
  Request, mit klaren Eingaben und Akzeptanzkriterien. Führe auf dem Feature-Branch regelmäßig Commits durch, statt einen großen Commit zu produzieren.
- **Halte die Plattform-UI getrennt von der gemeinsamen Logik.** Neue Logik,
  die nicht von SwiftUI abhängt, gehört in `ChipmunkCore`; halte
  `ChipmunkApp` auf die Oberfläche fokussiert.
- **Halte dich an den bestehenden Stil.** Swift-Dateien nutzen die vorhandene
  Benennung und Organisation ihres Bereichs; der Node-Prototyp behält seinen
  schlichten ECMAScript-Modulstil. Commit-Nachrichten fassen Änderungen knapp im Imperativ zusammen, zum Beispiel „Fix workspace navigation“
  oder „Add the Chip local chat prototype“.
- **Ergänze oder aktualisiere Tests bei Verhaltensänderungen.** Kern-
  und View-Model-Tests liegen unter `tests/`; der Companion hat eigene Tests
  unter `Phone/Tests/`. Teste über den normalen Benutzungsablauf, wenn möglich.
- **Halte Daten aus dem Repository fern.** Committe niemals
  Sitzungsprotokolle, persönliche Chat-Daten, Geheimnisse wie Zugangsschlüssel, Modelldateien oder
  Bibliothek-Sicherungen. Das Laufzeitverzeichnis `/data/`, `.build/` und
  `node_modules/` werden von Git ignoriert.
- **Bereinige Nachweise.** In Issues und Kommentaren entferne Namen, Pfade,
  E-Mail-Adressen, Kontoinformationen, Zugangsdaten, Kopplungscodes und
  private Repository-Details. Nutze erfundene Texte und ein temporäres Testprojekt,
  wann immer möglich.
- **Berichte ehrlich.** Behaupte nicht, ein Test, Build oder eine Prüfung sei erfolgreich gewesen, wenn die Durchführung und der Erfolg nicht tatsächlich bestätigt wurden; nenne die Prüfungen,
  die du tatsächlich ausgeführt hast, und solche, die noch nicht geprüft wurden.

## Branch- und Pull-Request-Workflow

Alle Änderungen erreichen `main` über Pull Requests: das Regelwerk **Protect
Main** des Repositorys erfordert einen PR für jede Änderung am Standardbranch und
verhindert das Löschen des Branchs und Force-Pushes dort.

1. **Öffne oder finde ein Issue.** Bug Reports nutzen die
   [Bug-Report-Vorlage](../../../.github/ISSUE_TEMPLATE/bug_report.md);
   Funktionsvorschläge können einfache Issues sein, die Motivation,
   erwartetes Verhalten und Verifizierung beschreiben.
2. **Erstelle einen klar benannten Branch** ab `main`, wie `local-chat`,
   `session-menu` oder `fix-streaming`. Arbeite nie direkt auf `main`.
3. **Mache kleine, sinnvolle Commits**, prüfe dabei jeden zur Übernahme vorgemerkten Diff und
   führe lokale relevante Prüfungen aus (`swift test`, `npm test` oder die
   Tool-Skripte, die du angefasst hast).
4. **Öffne einen Pull Request** gegen `main`, der die Änderung, die
   ausgeführte Verifizierung und alle verbleibenden Grenzen beschreibt.
   Referenziere das Issue mit einem Schlüsselwort zum Schließen wie `Fixes #123`, wenn
   der PR es vollständig löst; das Issue wird erst geschlossen, wenn die Referenz den Standardbranch erreicht.
5. **Review.** Der Betreiber prüft PRs und führt sie mit `main` zusammen. Weitere Pushes auf einen bereits genehmigten Branch sind Routine; Force-Pushes
   erfordern eine explizite Genehmigung. Antworte weiterhin auf
   Review-Feedback in den relevanten Threads.

## Meldungen zu Sicherheit und Datenschutz

Chipmunk hält persönliche Daten lokal: keine Zugangsdaten, Transkripte oder
Kopplungscodes gehören in öffentliche Issues, Commits oder Test-Fixtures. Für
mögliche Sicherheits- oder Datenschutzprobleme kontaktiere den Betreiber privat
(wie die [Bug-Report-Vorlage](../../../.github/ISSUE_TEMPLATE/bug_report.md)
vorschlägt), statt ein vollständig öffentliches Issue mit den Details zu öffnen.

## KI-Beiträge

KI-Werkzeuge können beim Entwickeln helfen. Wenn du mit einem KI-Assistenten
beiträgst:

- **Verifiziere alles, was der Assistent behauptet.** Führe den Build, die Tests und den normalen Benutzungsablauf aus und melde tatsächliche Ergebnisse in der
  PR-Beschreibung.
- **Halte Änderungen überschaubar und prüfbar.** Bitte den Assistenten um kleine Änderungen mit klaren Eingaben und Akzeptanzkriterien statt einer großen, auf einmal erzeugten Änderung.
- **Attribution.** KI-Beiträge werden nur durch die Angabe als Co-Autor gewürdigt,
  wenn der Maintainer es explizit verlangt; Beitragende sollten
  Co-Autoren nicht standardmäßig hinzufügen. Siehe den Abschnitt
  [Attribution der Entwicklung](README.md#attribution-der-entwicklung)
  des README für die vollständige Erklärung.

## Lizenz

Indem du beiträgst, erklärst du dich damit einverstanden, dass deine Beiträge
unter der [MIT-Lizenz](../../../LICENSE) stehen, also derselben Lizenz wie das
Projekt.

## Wie geht es weiter

- [README](README.md) — Funktionen, Schnellstart, Modellauswahl und
  Datenschutz.
- [Benutzerhandbuch](../../../docs/User-guide.md) — alltägliche Nutzung,
  einschließlich des originalen Prototyps.
- [Mac-Roadmap-Status](../../../docs/Mac-roadmap-status.md) — aktueller
  Umfang und ausstehende Qualifizierung.
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — das Entwicklungs- und Prüfprotokoll.
- [Release-Notes](../../../docs/Release-notes-1.0.0.md) — der Umfang der
  1.0.0-Vorschau.

<sub>Aus dem englischen Quell-Commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> übersetzt; die englischen Dokumente sind maßgeblich.</sub>
