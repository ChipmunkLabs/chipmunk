<p align="center"><a href="README.md">README</a> · <a href="../../../README.md">English</a> · <a href="../README.md">Index</a></p>

# Beitragen zu Chipmunk

Danke für dein Interesse an Chipmunk — einem KI-Arbeitsbereich für macOS mit
Local-first-Ansatz und einer iPhone-Companion-App in Entwicklung. Dieser
Guide erklärt, wie man ein lokales Build einrichtet, die Prüfungen des
Projekts ausführt und eine Änderung von einer Idee bis zu einem gemergten
Pull Request bringt.

Chipmunk wird unabhängig entwickelt und seine macOS-App ist als öffentliche
Vorschau zur Evaluation vertrauenswürdiger Projekte verfügbar, nicht als
qualifizierte Produktionsversion. Neue Beitragende sollten mit einem
Codebasis in aktiver Evolution rechnen und kleine, gut verifizierte
Änderungen größeren Rewrites vorziehen.

## Möglichkeiten beizutragen

- **Melde ein reproduzierbares Problem** mit der [Bug-Report-Vorlage](../../../.github/ISSUE_TEMPLATE/bug_report.md).
- **Schlage eine Funktion oder Verbesserung vor** in einem Issue, das
  Motivation, erwartetes Verhalten und deine Verifizierung beschreibt.
- **Verbessere die Dokumentation** in `docs/`, dem [Benutzerhandbuch](../../../docs/User-guide.md)
  oder dem [README](README.md).
- **Fixe oder implementiere Code** in der nativen App, dem gemeinsamen Kern,
  dem iPhone-Companion oder dem bewahrten Node/web-Prototyp.

Kontrolliere vor dem Start einer substanziellen Arbeit vorhandene Issues, um
Duplikate zu vermeiden, und sieh dir den [aktuellen Umfang und die
ausstehende Qualifizierung](../../../docs/Mac-roadmap-status.md) und die
[Fortschritts- und Verifizierungsaufzeichnung](../../../V1_PROGRESS.md) an,
damit deine Änderung die aktuelle Roadmap trifft statt ein Bereich, der sich
bewegt hat.

## Voraussetzungen

Das getestete Entwicklungs-Setup für die macOS-App ist:

- Ein **Apple-silicon-Mac** mit **vollständig ausgewähltem Xcode** (die
  Swift-Toolchain, der Simulator und `xcodebuild` kommen von Xcode, nicht
  nur von den Command Line Tools).
- **macOS 13.0** als minimales Deployment-Ziel der App. Einzelne Funktionen
  haben höhere OS-, Hardware- oder Verbindungsanforderungen — zum Beispiel
  erfordert Apple Intelligence einen qualifizierten Mac mit macOS 26 oder
  neuer.
- **Node.js 20 oder neuer** zum Ausführen oder Testen des originalen
  Node/web-Prototyps.
- **Python 3** nur für optionale Werkzeuge, wie den Abruf der isolierten
  Python-Runtime und die Build-Input-Manifest-Skripte.

Builds der Anwendung für Windows und Linux sind nicht Teil des aktuellen
verifizierten Setups. Der gemeinsame Kern (siehe [Überblick über die
Architektur](#überblick-über-die-architektur)) ist so organisiert, dass ein
zukünftiger gemeinsamer C++- oder Rust-Kern neben ihm sitzen oder ihn
ersetzen kann, ohne die UI zu berühren.

## Lokale Einrichtung

Klone das Organisations-Repository und baue von der Repository-Wurzel aus:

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

Ein frisches qualifiziertes Profil wählt automatisch Apples kostenloses
On-Device-Modell, wenn es verfügbar ist, ohne Server, API-Key, Konto oder
Cloud-Fallback. Um mit einer Einweg-Bibliothek statt deiner echten zu
starten (beende zuerst jeden vorhandenen Chipmunk-Prozess):

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

Der temporäre Modus trennt App-Daten; er ist kein OS-Sandbox.

## Build-, Run- und Test-Befehle

Alle Befehle unten laufen von der Repository-Wurzel aus.

### Native macOS-App

```bash
# Kompiliere das Swift-Paket und führe die Unit-Tests aus. Die
# Design-Vergleichs-Fixtures zu überspringen entspricht den dokumentierten
# Befehlen im Benutzerhandbuch und im Release-Guide.
swift build
swift test --skip ZZDesignCompareTests

# Der lokale Qualifizierungslauf vor der Release-Arbeit.
# Füge --help für opt-in native Anordnung und Toolchain-Fixtures hinzu.
bash Tools/qualify-local.sh

# Baue das .app-Bundle mit ad-hoc-Signierung und öffne es.
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Einige Streaming-Fälle in `ChatViewModelOrchestrationTests` sind
timing-sensitiv: in einem Verifizierungslauf für diesen Guide meldeten sie
„time out waiting"-Fehlschläge unter der Standard-Parallelausführung der
Tests, während dieselbe Suite alle 58 ihrer Fälle mit
`swift test --no-parallel --filter ChatViewModelOrchestrationTests`
bestand. Wenn du einen Cluster von Timeout-Fehlschlägen in dieser Suite
siehst, führe sie erneut seriell aus, bevor du sie als Regressionen
behandelst.

Der optimierte Release-Kandidat erfordert zusätzliche optionale Schritte:
den Abruf der gepinnten Python-Runtime (`python3
Tools/IsolatedRunner/prepare-runtime.py --fetch`), den Build mit
`make-app.sh release --candidate` und die `Tools/verify-candidate.sh`-Prüfungen.
Diese sind plattform- und toolchain-abhängig; der
[README-Schnellstart](README.md#schnellstart) und der
[Mac-Release-Guide](../../../docs/Mac-release.md) dokumentieren die
vollständige Sequenz.

### iPhone-Companion (optional)

Der Companion ist ein separates Xcode-Projekt. Kompiliere ihn unsigniert und
führe seine Simulator-Tests aus:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# Ersetze bei Bedarf den Gerätenamen und das OS eines installierten Simulators.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

Lies [Phone/README.md](../../../Phone/README.md) für Details. Physische
Installation, Signierung und Kopplung mit echten Geräten bleiben separate,
vom Betreiber freigegebene Schritte.

### Node/web-Prototyp (optional)

Der originale Prototyp ist bewahrt und wird weiterhin getestet:

```bash
npm start   # startet den Loopback-Host (node src/host.js)
npm test    # fährt node --test tests/ aus
```

Testnotizen zum Prototyp stehen im [Benutzerhandbuch](../../../docs/User-guide.md#original-nodeweb-prototype).

### Continuous Integration

In diesem Repository gibt es keine kostenpflichtige CI: die Verifizierung
läuft lokal, und Workflows, die kostenpflichtige GitHub-hosted-Runner-Gebühren
auslösen würden, werden vermieden. Führe die relevanten Prüfungen auf deinem
Rechner aus und melde, welche bestanden.

## Überblick über die Architektur

- **`Sources/ChipmunkCore/`** — plattformunabhängige Logik: Modelle, der
  lokale Modellkatalog, der Session-Store und die Inferenz-Verträge. Heute
  ein SwiftUI-Bibliothek-Target; konstruiert so, dass ein gemeinsamer Kern
  (C++ oder Rust, noch eine offene Entscheidung) daneben sitzen oder ihn
  ersetzen kann, ohne die UI zu berühren.
- **`Sources/ChipmunkApp/`** — nur die SwiftUI-macOS-Oberfläche, plus
  App-Ressourcen.
- **`tests/ChipmunkCoreTests/`** und **`tests/ChipmunkAppTests/`** —
  Unit-Tests für die Kern-Logik und die View-Model-Orchestrierung über das
  reale `ChatViewModel`, `SessionStoring` und `OMLXClient`.
- **`Phone/`** — das iPhone-Companion-Xcode-Projekt mit seinen eigenen
  Vertrags- und visuellen Fixture-Tests unter `Phone/Tests/`.
- **`src/`, `public/`, `tests/*.test.js`** — der originale Stage-0-Node/web-Prototyp,
  bewusst bewahrt. Seine Dateien und sein Verhalten informieren die
  Migration; lösche oder ersetze sie nicht, ohne den Plan zu besprechen.
- **`Tools/`** — Build-, Signierungs-, Qualifizierungs- und
  Verifizierungs-Skripte (Shell und Python), einschließlich `make-app.sh`,
  `qualify-local.sh` und `verify-candidate.sh`.
- **`docs/`** — Guides und Aufzeichnungen: das [Benutzerhandbuch](../../../docs/User-guide.md),
  [Release und Rollback](../../../docs/Mac-release.md),
  [Roadmap-Status](../../../docs/Mac-roadmap-status.md), [isoliertes
  Python](../../../docs/Isolated-Python.md) und mehr.
- **`.github/ISSUE_TEMPLATE/`** — die [Bug-Report-Vorlage](../../../.github/ISSUE_TEMPLATE/bug_report.md).

Das Paket wird mit Swift Package Manager gebaut (nicht einem handgemachten
`.xcodeproj`), damit die App headless mit `swift build` und `swift test`
baut.

## Coding-Konventionen

- **Kleine, reviewbare Änderungen.** Eine sinnvolle Änderung pro Pull
  Request, mit klaren Eingaben und Akzeptanzkriterien. Committe häufig auf
  dem Feature-Branch, statt einen großen Commit zu produzieren.
- **Halte die Plattform-UI getrennt von der gemeinsamen Logik.** Neue Logik,
  die nicht von SwiftUI abhängt, gehört in `ChipmunkCore`; halte
  `ChipmunkApp` auf die Oberfläche fokussiert.
- **Folg dem umgebenden Stil.** Swift-Dateien nutzen die vorhandene
  Benennung und Organisation ihres Bereichs; der Node-Prototyp behält seinen
  schlichten ECMAScript-Modulstil. Commit-Messages sind kurze, im Imperativ
  gehaltene Kurzzusammenfassungen, zum Beispiel „Fix workspace navigation"
  oder „Add the Chip local chat prototype".
- **Füge Tests mit Verhaltensänderungen hinzu oder aktualisiere sie.** Kern-
  und View-Model-Tests liegen unter `tests/`; der Companion hat eigene Tests
  unter `Phone/Tests/`. Teste über den normalen User-Workflow, wenn
  praktikabel.
- **Halte Daten aus dem Repository fern.** Committe nie
  Session-Transkripte, persönliche Chat-Daten, Secrets, Modelldateien oder
  Bibliothek-Sicherungen. Das Runtime-`/data/`-Verzeichnis, `.build/` und
  `node_modules/` sind Git-ignored.
- **Säubere Belege.** In Issues und Kommentaren entferne Namen, Pfade,
  E-Mail-Adressen, Konto-Informationen, Zugangsdaten, Kopplungscodes und
  private Repository-Details. Nutze erfundene Texte und ein Einweg-Projekt,
  wann immer möglich.
- **Melde ehrlich.** Behaupte nicht, ein Test, Build oder eine Verifizierung
  habe bestanden, solange er nicht lief und bestand; nenne die Prüfungen,
  die du tatsächlich ausgeführt hast, und jene, die unverifiziert bleiben.

## Branch- und Pull-Request-Workflow

Alle Änderungen erreichen `main` über Pull Requests: der Ruleset **Protect
Main** des Repositorys erfordert einen PR für jede Änderung am Default-Branch
und blockiert Branch-Löschung und Force-Pushes dort.

1. **Öffne oder finde ein Issue.** Bug Reports nutzen die
   [Bug-Report-Vorlage](../../../.github/ISSUE_TEMPLATE/bug_report.md);
   Funktionsvorschläge können einfache Issues sein, die Motivation,
   erwartetes Verhalten und Verifizierung beschreiben.
2. **Erstelle einen klar benannten Branch** ab `main`, wie `local-chat`,
   `session-menu` oder `fix-streaming`. Arbeite nie direkt auf `main`.
3. **Mache kleine, sinnvolle Commits**, inspectiere jeden gestagten Diff und
   führe lokale relevante Prüfungen aus (`swift test`, `npm test` oder die
   Tool-Skripte, die du angefasst hast).
4. **Öffne einen Pull Request** gegen `main`, der die Änderung, die
   ausgeführte Verifizierung und alle verbleibenden Grenzen beschreibt.
   Referenziere das Issue mit einem Closing-Keyword wie `Fixes #123`, wenn
   der PR es vollständig löst; das Issue schließt sich erst, wenn die
   Referenz auf dem Default-Branch landet.
5. **Review.** Der Betreiber reviewed und mergt PRs nach `main`. Pushes auf
   einen freigegebenen Branch nach dem ersten sind routine; Force-Pushes
   erfordern eine explizite Genehmigung. Antworte weiterhin auf
   Review-Feedback in den relevanten Threads.

## Meldungen zu Sicherheit und Datenschutz

Chipmunk hält persönliche Daten lokal: keine Zugangsdaten, Transkripte oder
Kopplungscodes gehören in öffentliche Issues, Commits oder Test-Fixtures.
Für mögliche Sicherheits- oder Datenschutzprobleme kontaktiere den Betreiber
privat (wie die [Bug-Report-Vorlage](../../../.github/ISSUE_TEMPLATE/bug_report.md)
vorschlägt), statt ein vollständig öffentliches Issue mit den Details zu
öffnen.

## KI-Beiträge

KI-Werkzeuge können beim Entwickeln helfen. Wenn du mit einem
KI-Assistenten beiträgst:

- **Verifiziere alles, was der Assistent behauptet.** Führe den Build, die
  Tests und den User-Workflow aus und melde tatsächliche Ergebnisse in der
  PR-Beschreibung.
- **Halte Änderungen reviewbar.** Bitte um kleine Stücke mit klaren Eingaben
  und Akzeptanzkriterien statt einer großen Generierung.
- **Attribution.** KI-Beiträge werden nur durch Co-Autor-Credit anerkannt,
  wenn der Maintainer es explizit verlangt; Beitragende sollten
  Co-Autor-Credit nicht standardmäßig hinzufügen. Siehe die Section
  [Attribution der Entwicklung](README.md#attribution-der-entwicklung)
  des README für die vollständige Erklärung.

## Lizenz

Mit dem Beitragen stimmst du zu, dass deine Beiträge unter der
[MIT-Lizenz](../../../LICENSE) stehen, dieselbe Lizenz wie das Projekt.

## Wie geht es weiter

- [README](README.md) — Funktionen, Schnellstart, Modellauswahl und
  Datenschutz.
- [Benutzerhandbuch](../../../docs/User-guide.md) — alltägliche Nutzung,
  einschließlich des originalen Prototyps.
- [Mac-Roadmap-Status](../../../docs/Mac-roadmap-status.md) — aktueller
  Umfang und ausstehende Qualifizierung.
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — die Entwicklungs- und
  Verifizierungsaufzeichnung.
- [Release-Notes](../../../docs/Release-notes-1.0.0.md) — der Umfang der
  1.0.0-Vorschau.

<sub>Aus dem englischen Quell-Commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> übersetzt; die englischen Dokumente sind maßgeblich.</sub>
