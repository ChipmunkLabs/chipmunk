# Contribuer à Chipmunk

<p align="center"><a href="README.md">README</a> · <a href="../../../CONTRIBUTING.md">English</a> · <a href="../../../CONTRIBUTING.ko.md">한국어</a> · <a href="../../../CONTRIBUTING.zh-CN.md">简体中文</a> · <a href="../zh-TW/CONTRIBUTING.md">繁體中文</a> · <a href="../es/CONTRIBUTING.md">Español</a> · <strong>Français</strong> · <a href="../de/CONTRIBUTING.md">Deutsch</a> · <a href="../hi/CONTRIBUTING.md">हिन्दी</a> · <a href="../ar/CONTRIBUTING.md">العربية</a> · <a href="../bn/CONTRIBUTING.md">বাংলা</a> · <a href="../pt-BR/CONTRIBUTING.md">Português (Brasil)</a> · <a href="../id/CONTRIBUTING.md">Bahasa Indonesia</a> · <a href="../ur/CONTRIBUTING.md">اردو</a> · <a href="../ru/CONTRIBUTING.md">Русский</a> · <a href="../ja/CONTRIBUTING.md">日本語</a> · <a href="../pcm/CONTRIBUTING.md">Nigerian Pidgin</a> · <a href="../ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="../README.md">Toutes les langues</a></p>

Merci de votre intérêt pour Chipmunk — un espace de travail IA qui
privilégie le local pour macOS, avec une application complémentaire pour iPhone en
développement. Ce guide explique comment préparer une compilation locale, lancer
les vérifications du projet, et faire passer une idée jusqu'à une pull request fusionnée.

Chipmunk est développé indépendamment et son app macOS est disponible en
tant qu'aperçu public pour l'évaluation de projets de confiance, pas une
version de production validée. Attendez-vous à une base de code en pleine évolution : privilégiez les petits changements bien vérifiés plutôt que les grandes réécritures.

## Façons de contribuer

- **Signalez un problème reproductible** avec le [modèle de rapport de
  bug](../../../.github/ISSUE_TEMPLATE/bug_report.md).
- **Proposez une fonctionnalité ou une amélioration** dans une issue
  décrivant la motivation, le comportement attendu et comment vous le
  vérifieriez.
- **Améliorez la documentation** dans `docs/`, le [guide de l'utilisateur](../../../docs/User-guide.md)
  ou le [README](README.md).
- **Corrigez ou implémentez du code** dans l'app native, le noyau partagé,
  l'application complémentaire pour iPhone ou le prototype Node/web préservé.

Avant de commencer un travail substantiel, vérifiez les issues existantes
pour éviter les doublons et consultez la [portée actuelle et la
validation restante](../../../docs/Mac-roadmap-status.md) et le [registre de progression
et de vérification](../../../V1_PROGRESS.md) pour que votre changement vise
la feuille de route actuelle plutôt qu'un domaine qui a évolué.

## Prérequis

La configuration de développement testée pour l'app macOS est :

- Un **Mac Apple silicon** avec **Xcode complet sélectionné** (la chaîne d’outils
  Swift, le simulateur et `xcodebuild` viennent de Xcode, pas des Command
  Line Tools seules).
- **macOS 13.0** comme cible de déploiement minimale de l'app. Des fonctions
  individuelles ont des exigences système, matérielles ou de connexion plus
  élevées — par exemple, Apple Intelligence nécessite un Mac compatible sous
  macOS 26 ou plus tard.
- **Node.js 20 ou plus récent** pour exécuter ou tester le prototype
  Node/web d'origine.
- **Python 3** uniquement pour les outils optionnels, comme le téléchargement de l’environnement d’exécution Python isolé et les scripts du manifeste des
  entrées de build.

Les compilations de l’application pour Windows et Linux ne font pas partie de la
configuration vérifiée actuelle. Le noyau partagé (voir la [Présentation de
l'architecture](#présentation-de-larchitecture)) est organisé pour qu'un
futur noyau partagé C++ ou Rust puisse se situer à côté ou remplacer le
noyau Swift actuel sans toucher à l'interface.

## Installation locale

Clonez le dépôt de l'organisation et compilez depuis la racine du dépôt :

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

Puis lancez l'app :

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Un nouveau profil répondant aux critères sélectionne automatiquement le modèle gratuit d'Apple
sur l'appareil lorsqu'il est disponible, sans serveur, clé d’API, compte ni basculement automatique vers le cloud. Pour commencer avec une bibliothèque jetable plutôt que la
vôtre (quittez d'abord tout processus Chipmunk existant) :

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

Le mode temporaire sépare les données de l'app ; ce n'est pas un sandbox
système.

## Commandes de build, d'exécution et de test

Toutes les commandes ci-dessous s'exécutent depuis la racine du dépôt.

### App macOS native

```bash
# Compilez le paquet Swift et lancez les tests unitaires. Ignorer les
# fixtures de comparaison de design correspond aux commandes documentées
# dans le guide de l'utilisateur et le guide des versions.
swift build
swift test --skip ZZDesignCompareTests

# Le passage de qualification local utilisé avant le travail de version.
# Ajoutez --help pour la mise en page native et les fixtures de toolchain opt-in.
bash Tools/qualify-local.sh

# Compilez le bundle .app avec une signature ad-hoc et ouvrez-le.
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Certains cas de streaming dans `ChatViewModelOrchestrationTests` sont
sensibles au timing : dans une exécution de vérification pour ce guide, ils
ont signalé des échecs « time out waiting » sous l'exécution parallèle par
défaut des tests, alors que les 58 cas de la même suite ont réussi avec
`swift test --no-parallel --filter ChatViewModelOrchestrationTests`. Si vous
voyez une série d’échecs par dépassement de délai dans cette suite, relancez-la en série
avant de les traiter comme des régressions.

Le candidat de version optimisé implique des étapes optionnelles
supplémentaires : le téléchargement de l’environnement d’exécution Python, dont la version est fixée (`python3
Tools/IsolatedRunner/prepare-runtime.py --fetch`), la compilation avec
`make-app.sh release --candidate`, et les vérifications de
`Tools/verify-candidate.sh`. Elles dépendent de la plateforme et de la
chaîne d’outils ; le [démarrage rapide du README](README.md#démarrage-rapide)
et le [guide des versions Mac](../../../docs/Mac-release.md) documentent la
séquence complète.

### App compagnon iPhone (facultatif)

L'application complémentaire est un projet Xcode séparé. Compilez-la non signée et lancez
ses tests sur simulateur :

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# Remplacez le nom d'appareil et le système du simulateur installé si nécessaire.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

Voir [Phone/README.md](../../../Phone/README.md) pour les détails.
L'installation physique, la signature et l'appairage avec des appareils réels
restent des étapes séparées approuvées par le propriétaire.

### Prototype Node/web (facultatif)

Le prototype d'origine est archivé sous `Legacy/prototype/` et encore testé depuis là :

```bash
cd Legacy/prototype
npm start   # lance l'hôte loopback (node src/host.js)
npm test    # lance node --test tests/
```

Les notes de test du prototype sont dans le [guide de l'utilisateur](../../../docs/User-guide.md#original-nodeweb-prototype).

### Intégration continue

Il n'y a pas de CI payant dans ce dépôt : la vérification s'exécute
localement, et les flux de travail qui entraîneraient des frais de runners GitHub
hébergés payants sont évités. Lancez les vérifications pertinentes sur votre
machine et indiquez celles qui ont réussi.

## Présentation de l'architecture

- **`Sources/ChipmunkCore/`** — la logique indépendante de la plateforme : les modèles, le catalogue de modèles locaux, le stockage des sessions et les contrats
  d'inférence. Aujourd'hui une cible de bibliothèque SwiftUI ; conçue pour
  qu'un noyau partagé (C++ ou Rust, décision encore ouverte) puisse se situer
  à côté ou le remplacer sans toucher à l'interface.
- **`Sources/ChipmunkApp/`** — l'interface macOS SwiftUI uniquement, plus les
  ressources de l'app.
- **`tests/ChipmunkCoreTests/`** et **`tests/ChipmunkAppTests/`** — les tests
  unitaires de la logique du noyau et de l'orchestration du view-model à
  travers le vrai `ChatViewModel`, `SessionStoring` et `OMLXClient`.
- **`Phone/`** — le projet Xcode de l'application complémentaire pour iPhone avec ses propres
  tests de contrat et données de test visuelles sous `Phone/Tests/`.
- **`Legacy/prototype/`** (`src/`, `public/`, `tests/*.test.js`, `package.json`) —
  le prototype Node/web Stage-0 d'origine, archivé délibérément. Ses fichiers et
  son comportement éclairent la migration ; ne les supprimez ni ne les
  remplacez sans discuter du plan.
- **`Tools/`** — scripts de build, de signature, de qualification et de
  vérification (shell et Python), dont `make-app.sh`, `qualify-local.sh` et
  `verify-candidate.sh`.
- **`docs/`** — guides et registres : le [guide de l'utilisateur](../../../docs/User-guide.md),
  [versions et rollback](../../../docs/Mac-release.md), [état de la feuille
  de route](../../../docs/Mac-roadmap-status.md), [Python
  isolé](../../../docs/Isolated-Python.md), et plus.
- **`.github/ISSUE_TEMPLATE/`** — le [modèle de rapport de
  bug](../../../.github/ISSUE_TEMPLATE/bug_report.md).

Le paquet est compilé avec Swift Package Manager (pas un `.xcodeproj` fait
main) pour que l'app compile de façon autonome avec `swift build` et
`swift test`.

## Conventions de codage

- **Des changements modestes et faciles à relire.** Un changement significatif par
  pull request, avec des entrées et des critères d'acceptation clairs.
  Faites des commits fréquents sur la branche de fonctionnalité plutôt qu'un
  seul gros commit.
- **Gardez l’interface propre à chaque plateforme séparée de la logique partagée.** La
  logique nouvelle qui ne dépend pas de SwiftUI appartient à `ChipmunkCore` ;
  gardez `ChipmunkApp` concentré sur l'interface.
- **Respectez le style du code existant.** Les fichiers Swift utilisent la
  nomenclature et l'organisation existantes de leur domaine ; le prototype
  Node garde son style de module ECMAScript simple. Les messages de commit
  sont des résumés impératifs courts, par exemple « Fix workspace
  navigation » ou « Add the Chip local chat prototype ».
- **Ajoutez ou mettez à jour les tests avec les changements de
  comportement.** Les tests du noyau et du view-model sont sous `tests/` ;
  l'app compagnon a ses propres tests sous `Phone/Tests/`. Testez via le
  workflow utilisateur normal quand c'est pratique.
- **Gardez les données hors du dépôt.** Ne committez jamais de
  transcriptions de sessions, de données de chat personnelles, de secrets,
  de fichiers de modèles ou de sauvegardes de bibliothèque. Le répertoire
  `/data/` d'exécution, `.build/` et `node_modules/` sont ignorés par Git.
- **Assainissez les preuves.** Dans les issues et commentaires, retirez les
  noms, chemins, adresses électroniques, informations de compte,
  identifiants, codes d'appairage et détails privés du dépôt. Utilisez un
  texte inventé et un projet jetable quand possible.
- **Rapportez honnêtement.** N'affirmez pas qu'un test, un build ou une
  vérification a passé tant qu'il ne s'est pas exécuté et n'a pas passé ;
  nommez les vérifications que vous avez réellement lancées et celles qui
  restent non vérifiées.

## Flux de travail de branches et de pull requests

Tous les changements atteignent `main` par des pull requests : le ruleset
**Protect Main** du dépôt exige un PR pour chaque changement sur la branche
par défaut et bloque la suppression de branches et les force push là-bas.

1. **Ouvrez ou trouvez une issue.** Les rapports de bug utilisent le
   [modèle de rapport de bug](../../../.github/ISSUE_TEMPLATE/bug_report.md) ;
   les propositions de fonctionnalité peuvent être des issues simples
   décrivant la motivation, le comportement attendu et la vérification.
2. **Créez une branche clairement nommée** à partir de `main`, comme
   `local-chat`, `session-menu` ou `fix-streaming`. Ne travaillez jamais
   directement sur `main`.
3. **Faites des commits petits et significatifs**, en inspectant chaque diff
   stagé et en lançant localement les vérifications pertinentes (`swift
   test`, `npm test`, ou les scripts d'outils que vous avez touchés).
4. **Ouvrez un pull request** contre `main` décrivant le changement, la
   vérification que vous avez lancée et les limites restantes. Référencez
   l'issue avec un mot-clé de fermeture comme `Fixes #123` quand le PR la
   résout entièrement ; l'issue ne se ferme que quand la référence atterrit
   sur la branche par défaut.
5. **Revue.** Le propriétaire révise et fusionne les PRs dans `main`. Les
   pushes vers une branche approuvée après le premier sont ordinaires ; les
   force push demandent une approbation explicite. Continuez à répondre aux
   retours de revue dans les fils pertinents.

## Signalement de sécurité et de confidentialité

Chipmunk garde les données personnelles en local : aucun identifiant,
transcription ou code d'appairage n'appartient aux issues publiques, aux
commits ou aux fixtures de test. Pour d'éventuels problèmes de sécurité ou
de confidentialité, contactez le propriétaire en privé (comme le suggère le
[modèle de rapport de bug](../../../.github/ISSUE_TEMPLATE/bug_report.md))
plutôt que d'ouvrir une issue entièrement publique avec les détails.

## Contributions IA

Les outils IA peuvent aider au développement. Quand vous contribuez avec un
assistant IA :

- **Vérifiez tout ce que l'assistant affirme.** Lancez le build, les tests
  et le workflow utilisateur, et rapportez les résultats réels dans la
  description du PR.
- **Gardez les changements faciles à relire.** Demandez des morceaux petits avec
  des entrées et critères d'acceptation clairs plutôt qu'une seule grande
  génération.
- **Attribution.** Les contributions d’IA sont reconnues par une mention de coauteur uniquement quand le mainteneur le demande explicitement ; les
  contributeurs ne devraient pas ajouter de crédit de co-auteur par défaut.
  Voir la section [Attribution du
  développement](README.md#attribution-du-développement) du README
  pour la déclaration complète.

## Licence

En contribuant, vous acceptez que vos contributions soient sous la [Licence
MIT](../../../LICENSE), la même licence que le projet.

## La suite

- [README](README.md) — fonctions, démarrage rapide, choix des
  modèles et confidentialité.
- [Guide de l'utilisateur](../../../docs/User-guide.md) — l'usage quotidien,
  y compris le prototype d'origine.
- [État de la feuille de route Mac](../../../docs/Mac-roadmap-status.md) —
  la portée actuelle et la validation restante.
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — le registre de développement
  et de vérification.
- [Notes de version](../../../docs/Release-notes-1.0.0.md) — la portée de
  l'aperçu 1.0.0.

<sub>Traduit depuis le commit source anglais <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> ; les documents anglais font foi.</sub>
