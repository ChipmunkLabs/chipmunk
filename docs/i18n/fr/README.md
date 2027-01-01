<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Icône de l'app Chipmunk" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>Vos modèles. Votre espace de travail. Vos décisions.</strong></p>

<p align="center">Un espace de travail IA qui privilégie le local pour macOS, avec une app compagnon iPhone en développement.</p>

<p align="center">
  <a href="#démarrage-rapide">Démarrage rapide</a> ·
  <a href="#espace-de-travail">Fonctionnalités</a> ·
  <a href="#choix-des-modèles">Modèles</a> ·
  <a href="../../../docs/User-guide.md">Guide de l'utilisateur</a> ·
  <a href="#état-du-projet">État du projet</a> ·
  <a href="CONTRIBUTING.md">Contribuer</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <strong>Français</strong> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">Index</a></p>

Chipmunk réunit les conversations du quotidien, les assistants personnels,
les documents et le codage à approbation préalable dans une seule app native.
Utilisez un modèle sur votre Mac, gardez votre travail organisé en local et
continuez depuis un appareil appairé quand votre hôte est disponible. Vous
choisissez les fichiers, les comptes et les opérations auxquels l'assistant
peut accéder.

> **État du développement :** macOS 1.0.0 (100) est disponible en tant que
> New Year Preview sur GitHub, pour une évaluation par le propriétaire, dans
> le cadre de projets de confiance. Ce n'est pas une version de production
> notarisée ni destinée aux clients. L'app compagnon iPhone dispose d'une
> vérification sur simulateur et de builds non signés ; l'installation et
> l'appairage avec un appareil réel demandent encore une qualification.

## Démarrage rapide

### macOS

Vous avez déjà une app Mac compilée ? Ouvrez-la. Un profil neuf éligible
sélectionne automatiquement le modèle gratuit d'Apple sur l'appareil lorsqu'il
est disponible, sans serveur, sans clé d'API, sans compte ni repli cloud.
S'il n'est pas disponible, Chipmunk explique la raison et propose une
configuration explicite d'un serveur local ; la navigation dans les chats,
les artifacts et les fichiers du projet reste disponible sans modèle.

Compiler depuis les sources demande Xcode complet sélectionné et un Mac Apple
silicon pour le paquet local testé. La cible de déploiement minimale de l'app
est macOS 13.0 ; des fonctions individuelles ont des exigences de système, de
matériel ou de connexion.

Depuis la racine du dépôt :

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Pour compiler et vérifier le candidat local optimisé (y compris le worker
Python optionnel, séparément restreint) :

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

Le diagnostic de démarrage local ouvre un profil jetable contre un flux
loopback synthétique, y compris l'historique enregistré et les tokens
rapportés. Il n'interroge ni un modèle ni un compte de fournisseur réel.
Utilisez `bash Tools/qualify-local.sh --help` pour la mise en page native
opt-in et les fixtures de toolchain local.

Le runtime Python épinglé est téléchargé par l'étape de build explicite, pas
à l'usage de l'application. Un candidat bundlé ne demande pas d'installer
Python pour les vérifications isolées. L'app ordinaire peut aussi compiler
sans ce cache optionnel.

Commencez avec une bibliothèque jetable (quittez d'abord tout processus
Chipmunk existant) :

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Le mode temporaire sépare les données de l'app ; ce n'est **pas** un sandbox
système. La [vérification Python isolée](../../../docs/Isolated-Python.md)
optionnelle est un worker séparé restreint par App Sandbox, disponible
uniquement dans un build qui bundle le runtime vérifié. Elle exécute un
unittest synchrone explicitement revu dans une copie jetable. Elle n'écrit
jamais dans le projet original et ne retombe pas sur une vérification de
confiance ordinaire. Les autres exécutions du projet conservent les
permissions Mac normales.

Pour l'installation, le rollback et les systèmes pris en charge, lisez le
[guide des versions Mac](../../../docs/Mac-release.md). L'aperçu public est
fourni en ZIP avec sa somme de contrôle correspondante, pas en installeur
notarisé.

### Installer une version GitHub

Téléchargez le ZIP de l'aperçu actuel et sa somme SHA-256 correspondante
depuis la [page officielle des GitHub Releases](https://github.com/ChipmunkLabs/chipmunk/releases).
Le paquet Mac testé est Apple silicon (arm64) ; macOS 13.0 est sa cible de
déploiement, pas une garantie que chaque fonction marche sur ce système.
Apple Intelligence demande un Mac éligible sous macOS 26 ou plus tard.
Préférez une version **signée avec un Developer ID et notarisée par Apple**.

Sur un Mac, vérifiez l'archive contre la somme de contrôle de la même version
(par exemple, dans le Terminal dans Téléchargements, exécutez
`shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`, en remplaçant l'exemple par le
nom du fichier de somme téléchargé). N'installez pas si les valeurs
diffèrent. Double-cliquez sur le ZIP vérifié pour l'extraire, puis déplacez
le bundle `Chipmunk.app` entier vers Applications. Si vous remplacez un build
plus ancien, quittez Chipmunk, sauvegardez votre bibliothèque et conservez
une copie de l'app précédente avant d'ouvrir la nouvelle.

Un aperçu local ou communautaire clairement étiqueté peut être signé ad-hoc
plutôt que notarisé par Apple. macOS peut avertir qu'il ne parvient pas à
vérifier le développeur. Une somme de contrôle correspondante vérifie le
téléchargement contre la somme publiée ; elle n'établit pas à elle seule la
confiance dans son éditeur.

Seulement si vous faites confiance à la source et avez vérifié le
téléchargement, essayez d'ouvrir l'app, puis suivez les [instructions
d'autorisation par app
d'Apple](https://support.apple.com/en-us/102445) dans **System Settings →
Privacy & Security → Open Anyway** si cette option est disponible. C'est
facultatif, non nécessaire pour les builds notarisés, et ne rend pas l'app
digne de confiance d'Apple. Ne désactivez pas Gatekeeper et ne contournez pas
un avertissement de malware. En cas de doute, compilez depuis les sources ou
attendez une version notarisée.

Settings → Help & shortcuts inclut un bouton optionnel **Check for updates**.
Il vérifie la dernière version stable publique sur GitHub uniquement quand
vous cliquez, ne télécharge ni n'exécute jamais une mise à jour, et n'utilise
pas vos identifiants GitHub. Les versions d'aperçu/pré-release ne font pas
partie de cette vérification de version stable ; consultez la page Releases
manuellement pour les aperçus. Les versions publiques restent séparées des
candidats de revue locale. Les mainteneurs peuvent utiliser le [guide de
signature des versions](../../../docs/Release-signing.md) pour le build
notarisé par Apple séparé et le workflow GitHub protégé optionnel.

### App compagnon iPhone

Ouvrez [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) dans
Xcode. Pour les tests sur simulateur et un build iOS générique non signé,
suivez le [guide de l'app compagnon iPhone](../../../Phone/README.md).
L'installation réelle sur iPhone, la signature et l'appairage avec des
appareils privés restent des étapes séparées approuvées par le propriétaire.

## Espace de travail

Consultez la [revue des fonctions et versions du bureau
natif](../../../docs/Desktop-product-research.md) pour les références de
design et les aperçus d'interface synthétiques, et le [sprint produit
intégré](../../../docs/Sustained-product-sprint.md) pour des captures
natives plus récentes et la portée de vérification.

| Fonction | Ce que vous pouvez faire |
| --- | --- |
| Chat | Diffuse les réponses, choisit le contexte local exact, branche depuis un tour enregistré, met des signets sur les messages, change de chat au clavier, ouvre des fenêtres de référence en lecture seule, récupère les brouillons et groupe les Projects dans des Sections. |
| Chip | Un assistant personnel avec des modes chat, coaching, quiz et brainstorming. Les fils enregistrés restent séparés par fournisseur. |
| MiniChips | Travaillez avec des coéquipiers nommés dans des salons partagés ou en messages directs. Revue indépendante en séquence ou lots parallèles bornés explicites sur une API locale compatible, puis synthèse et enregistrement de rapports de tâche attribuables. |
| Code | Recherchez dans les fichiers/symboles indexés, inspectez les commits Git locaux et les diffs exacts, construisez un plan source multi-fichiers explicite et revu, récupérez la configuration d'une Guided coding task, prévisualisez les éditions et approuvez des exécutions de vérification nommées avec une vraie sortie et des preuves de test observées. |
| Code Review | Inspectez les diffs locaux et de pull requests GitHub, comparez les révisions, prenez des notes au niveau de la ligne et demandez une revue par le modèle local. |
| Artifacts | Édition native séparée source/aperçu, Find et plan local, révisions de texte sélectionné revues, filtres projet/étiquette et liens entre artifacts liés, notes citant la source et revue des citations, progression de checklist, édition bornée de tableaux Markdown/CSV, historique des versions et du texte, PDF de style impression, exports portables d'un seul artifact ou paquets multi-artifacts vérifiés. |
| Schedule | Créez des routines personnelles revues avec sources locales, fuseaux horaires et heures calmes, inspectez la boîte de réception, mettez en pause optionnellement les exécutions automatiques ou activez des notifications de résultats macOS génériques. |
| Activity | Ouvrez depuis une seule page locale les destinations d'attente de revue, de tâches, de résultats et de reçus locaux récents, ou passez en revue un résumé sélectionné pour une copie, un brouillon d'Artifact ou de Chip. |
| Device Link | Appairez explicitement un Mac ou un iPhone, parcourez l'activité en direct et les diffs exacts offerts, comparez les brouillons, partagez explicitement un texte complété enregistré, et utilisez des lectures en cache bornées en mémoire seule. Coding Monitor, les concessions en lecture seule complète et de contrôle sont séparés. |
| Menu bar, Scratchpad et Desktop Chip | Ouvrez les raccourcis de l'espace de travail, voyez l'état du modèle, l'usage local et l'activité en attente masquée, éditez le texte sélectionné du Scratchpad, dictez optionnellement sur l'appareil et utilisez un compagnon flottant. |
| Stats | Requêtes réelles, tokens d'entrée/sortie rapportés par le fournisseur quand disponibles, usage par route, totaux glissants 24 heures/7 jours et un plafond optionnel de requêtes au niveau de l'app avec l'horodatage du prochain créneau. |
| Stockage et sauvegardes | Mesurez le stockage catégorisé, prévisualisez le nettoyage des anciens résultats de lecture éligibles ou des versions intermédiaires d'Artifacts, et sauvegardez ou restaurez une bibliothèque locale. Aucune suppression automatique. |

**Raccourcis du quotidien :** `⌘N` démarre un chat, `⌘F` cherche du texte
dans la conversation actuelle, `⌘G` et `⇧⌘G` naviguent entre les
correspondances, `⌘K` ouvre les commandes, `⌥⌘J` change de chat, et `⌥⌘F`
recherche dans l'espace de travail local enregistré à travers les chats, les
artifacts, les conversations Chip du fournisseur actuel, les salons MiniChips
et le schedule. Utilisez le bouton fichier ou `@file` pour prévisualiser du
texte, du texte PDF extrait en local ou l'OCR d'image sur l'appareil avant
d'insérer une référence. Seul le texte revu est inséré ; le document/image
original n'est jamais importé implicitement. Les routes cloud à clé prises en
charge offrent séparément l'aperçu exact de l'image et la revue d'import
unique. Les binaires sont normalisés et non conservés dans l'historique du
chat. Utilisez `@` pour sélectionner des références ou des coéquipiers revus,
et `/` pour les actions ou les modèles de prompt. Ouvrez **Saved prompts**
(icône de signet) dans un chat ou MiniChips pour créer et réutiliser vos
propres workflows de remplissage, prévisualisez le texte rempli et insérez-le
sans l'envoyer. Dans un chat de projet, l'icône de note ouvre un brief par
projet ; utilisez le bouton de revue du contexte pour inclure explicitement
cette révision exacte dans une réponse locale. La revue cloud a une commande
de brief séparée, non cochée. Les envois ordinaires et liés ne l'incluent pas
automatiquement.

Choisissez et réordonnez les outils optionnels dans **Settings → Sidebar** ou
**More → Customize sidebar**. Le menu More normal ne contient que les outils
masqués et l'action de personnalisation.

Ouvrez les Settings avec `⌘,`. **General** enregistre votre raccourci d'envoi
préféré, les instructions de réponse par défaut optionnelles, la taille du
texte, la largeur de lecture, le comportement de lancement et le suivi des
réponses en direct. **Local models** inclut un chercheur explicite de
catalogue de serveurs en loopback seul ; **Cloud models** gère les routes
d'API optionnelles ; **Usage & limits** affiche l'usage réel enregistré et le
plafond de requêtes local optionnel. **Privacy & access** lie directement les
concessions de plugins, les appareils appairés et les schedules, tandis que
**Data & backup** gère les emplacements de bibliothèque et la récupération.
Le panneau de la Menu bar offre des actions rapides de l'espace de travail,
un résumé sûr de l'état du modèle, l'usage récent, les réglages directs du
modèle quand une configuration ou une reconnexion est nécessaire, et les
contrôles d'affichage/masquage du Desktop Chip. Choisissez une couleur
d'accent personnalisée dans **Settings → Appearance**, ou importez/exportez un
fichier `.chiptheme` borné, données seules, avec aperçu de contraste
clair/sombre. Dans **Menu bar & Chip**, sélectionnez la mascotte Pixel
classique, le Plush Chip empli, ou importez jusqu'à huit images personnelles
PNG/JPEG dans votre bibliothèque locale. Les sélections Pixel existantes sont
conservées. Les images personnelles utilisent un mouvement doux et des
marqueurs d'état.

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="Plush Chip d'origine en corps complet, dans douze poses d'activité" />
  <br /><sub>Les états d'activité du Plush Chip depuis le rendu natif.</sub>
</p>

Organisez **Sections → Projects → chats** dans la barre latérale. Créez une
section, puis créez ou déplacez des projets vers elle ; les projets sans
section restent dans la zone Sections. Les chats autonomes peuvent appartenir
directement à une section. Les chats épinglés ou archivés ont la priorité
d'affichage. Supprimer une section ne supprime jamais ses projets, ses
conversations, ses brouillons, ses liens de dossier ni sa politique
d'autorisations.

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats affichant des compteurs de requêtes d'exemple, des tokens et une limite d'usage glissante optionnelle" />
  <br /><sub>Stats en mode sombre, avec un usage d'exemple synthétique.</sub>
</p>

Stats inclut un graphique d'activité glissant accessible pour les tentatives
enregistrées et les résultats complétés, plutôt qu'un quota de compte
fournisseur déduit.

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="Graphique natif d'activité d'usage glissant montrant les tentatives complétées et les autres tentatives enregistrées" />
  <br /><sub>Activité d'usage native réelle avec des tentatives enregistrées synthétiques.</sub>
</p>

**Data &amp; backup → Optimize library storage** prévisualise les anciens
résultats de schedule éligibles et les révisions intermédiaires d'artifacts.
Chaque catégorie a une confirmation séparée ; les chats actuels, artifacts,
fichiers de projet, identifiants et sauvegardes ailleurs ne sont pas
supprimés par cette fonction.

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="Revue native d'optimisation du stockage de la bibliothèque avec les anciens résultats de schedule éligibles exacts et les options de révision d'artifacts" />
  <br /><sub>Revue de stockage local réelle avec des enregistrements synthétiques jetables.</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="Chipmunk Settings avec recherche et des catégories espace de travail, modèles, confidentialité et bibliothèque" />
  <br /><sub>Settings : les préférences courantes sont disponibles en un seul endroit.</sub>
</p>

Consultez le [guide de l'utilisateur de l'espace de
travail](../../../docs/User-guide.md#workspace) pour les commandes,
raccourcis, fonctions individuelles et limites.

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="Recherche unifiée dans l'espace de travail local avec des résultats de documents et de tâches synthétiques" />
  <br /><sub>La recherche dans l'espace de travail fonctionne en privé et n'utilise aucun appel de modèle.</sub>
</p>

**Notes personnelles de Chip :** préférences locales optionnelles, écrites
par le propriétaire, par fournisseur sélectionné. Passez en revue/éditez les
notes et incluez-les explicitement dans une prochaine réponse Mac ; aucune
mine de mémoire automatique, aucun partage entre fournisseurs, aucune
concession d'appareil distant.

### Team review de MiniChips

Utilisez **Team review** dans le salon MiniChips pour choisir plusieurs
contributeurs indépendants et, optionnellement, un synthétiseur final
séparé. Chacun reçoit le même brief sans être influencé par les rapports
précédents ; le synthétiseur combine ensuite les contributions complétées et
identifie le désaccord ou la vérification restante. Revoyez le plan de
destinataires avant l'envoi, arrêtez ou reprenez le travail inachevé, et
enregistrez un rapport de tâche attribuable dans Artifacts. Les routes HTTP
locales peuvent exécuter explicitement deux ou trois requêtes indépendantes à
la fois ; le serveur compatible peut les mettre en file. Apple Intelligence
utilise l'exécution sérielle. Un lot partiel ne se relance ni ne synthétise
jamais des rapports incomplets automatiquement. Une nouvelle tentative
vérifie la route parallèle et le profil d'origine.

Les passations séquentielles ordinaires et les conversations privées avec les
coéquipiers restent disponibles. Pour les team reviews structurées, la
nouvelle tentative préserve les profils de tour et les modèles d'origine. Si
le rôle, les instructions ou le modèle résolu d'un coéquipier inachevé a
changé, rétablissez ces choix ou lancez une nouvelle revue. La passation
séquentielle ordinaire peut utiliser les profils/modèles actuels pour le
travail inachevé, alors inspectez l'attribution du rapport avant de comparer
les exécutions. [Guide du workflow MiniChips](../../../docs/User-guide.md#minichips).

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="Salon d'équipe MiniChips avec trois coéquipiers sélectionnés, un plan de revue indépendant et une tâche de brouillon" />
  <br /><sub>Plan de revue MiniChips avec texte de tâche synthétique et étiquettes du modèle local.</sub>
</p>

### Codage avec preuves

Essayez **Code** (⌘6) depuis un nouveau chat. **Create practice project…**
propose deux petits défis Python. Choisissez **Count pages**, passez en revue
chaque fichier dans un dossier temporaire, puis choisissez **Review guided
repair**. Onze enregistrements sur des pages de cinq devraient nécessiter
trois pages. Inspectez la référence pour voir où le code d'origine en perd un.

Pour votre propre dossier de confiance, ouvrez **More → Code → Guided coding
task**.

1. Choisissez le projet, les fichiers existants pertinents et une
   vérification nommée prise en charge.
2. Revoyez la commande exacte et approuvez une exécution de référence.
3. Rédigez les changements ou laissez le modèle local proposer des
   remplacements en utilisant uniquement vos instantanés source revus et
   l'extrait réel de sortie de test.
4. Revoyez chaque diff. Pour les propositions Python éligibles, **Test a
   copy…** vous permet d'exécuter un unittest protégé dans le worker
   restreint bundlé avant d'écrire. Vous pouvez revenir à l'éditeur ou
   appliquer explicitement l'édition.
5. Approuvez séparément l'exécution de vérification. Inspectez le vrai
   statut de sortie et si le runner a rapporté des tests exécutés. Zéro test
   correspondant ou un compte de sortie non confirmé n'est pas une
   vérification nommée vérifiée. Si elle échoue, jusqu'à trois rounds de
   réparation contrôlés par le propriétaire sont disponibles quand les
   preuves le soutiennent.

**Save checkpoint… → Minimal JSON** enregistre les comptes de fichiers et les
résultats observés sans commandes, chemins, logs, objectifs ni texte du
projet. **Preview receipt…** affiche le même résumé que l'app compagnon iPhone
peut lire hors ligne. L'export décrit une exécution passée et ne porte aucune
autorité pour exécuter, éditer ou appairer.

Les réglages spécifiques à Code permettent d'ajuster la taille de police, les
couleurs de syntaxe, la marge des numéros de ligne et l'indentation par
défaut sans changer les octets du projet.

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="Réglages natifs de Code avec les commandes de taille de police, de marge, de syntaxe et d'indentation" />
  <br /><sub>Préférences de l'éditeur Code natif, capturées avec une source synthétique.</sub>
</p>

L'espace de travail Code natif inclut des onglets, une source colorée par
syntaxe et un éditeur de copie de travail avec numéros de ligne, Find,
indentation et undo/redo natifs. Enregistrer la copie de travail ouvre un
diff exact ; il ne change pas le projet en silence. Une Guided task peut
demander une vérification nommée revue explicitement ou une observation
Python isolée éligible avant de présenter une réparation.

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="Espace de travail Chipmunk Code natif montrant une Guided task, des onglets de fichiers, une source colorée par syntaxe et des commandes de revue explicites" />
  <br /><sub>Espace de travail Code natif réel, capturé avec une source synthétique jetable.</sub>
</p>

Code inclut aussi la création exclusive d'un fichier source/texte revu sous
un dossier de projet existant, la navigation de diagnostics reconnue, et la
récupération/undo multi-fichiers fondée sur un journal, tant que les versions
enregistrées des fichiers correspondent encore.

Le journal d'édition prend en charge la récupération de versions exactes et
l'undo des éditions enregistrées. La récupération d'une Guided task
enregistre la configuration objectif/chemin/runner inspectée, les reçus bornés
et les empreintes de fichiers ; rétablir une configuration demande toujours
une nouvelle revue source et une référence. Aucune approbation précédente
n'est réutilisée. **Plan** ne demande que des candidats revus avec aperçu
source explicite. **Git history** offre des comparaisons commit/branche
locales en lecture seule et des résumés de copie bornés sans source ;
**Working changes** prend en charge séparément un unstage index-seul revu et
un undo enregistré exact sans changer les fichiers sur le disque. **Project
Search** donne une navigation texte/symboles par version exacte.

Rien ne s'applique ni ne se relance simplement parce qu'un modèle le
suggère. Le runner de vérifications utilise des presets de commandes pris en
charge, pas des commandes shell générées au hasard par le modèle. Les scripts
du projet s'exécutent avec les permissions de votre compte ; lancez les
vérifications uniquement dans des projets de confiance. Passez vous-même en
revue les changements et les résultats de tests.

Les vérifications Gradle et Maven demandent un JDK local compatible et un
runner exécutable ou un wrapper de projet pris en charge. Les vérifications
Rust et Go utilisent des réglages de dépendances hors ligne ; pytest demande
un runner installé et une configuration de racine explicite. Les presets
.NET VSTest et build-only demandent un manifeste de racine sans ambiguïté et
des dépendances préalablement restaurées. Les drapeaux hors ligne ne sont pas
un sandbox réseau ; le code buildé et le bootstrap du wrapper conservent les
permissions du compte Mac.

[Guide du codage sur tâches réelles](../../../docs/Coding-real-task-guide.md) ·
[Feuille de route actuelle et plan de benchmark](../../../docs/ROADMAP-delivery-audit.md) · [Fixtures de comparaison de codage reproductibles](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

L'implémentation actuelle ajoute des **Subagents** dans Code pour une revue
guidée d'instantanés source sélectionnés explicitement (jusqu'à six
fichiers, 48 KB). Choisissez 2–6 rôles de relecteur différents, inspectez les
sources et le compte d'appels proposé, puis approuvez la revue bornée. Chaque
rôle reçoit un contexte indépendant. Apple Intelligence s'exécute en série ;
choisissez explicitement une vague de deux ou trois contributeurs sur une
route HTTP locale compatible. Le serveur peut mettre les requêtes en file. La
synthèse optionnelle ne s'exécute qu'après la réussite de tous les
contributeurs requis. Arrêtez la revue ou enregistrez son résultat attribué
dans Artifacts. Jusqu'à 24 rapports bornés sont conservés localement en
points de contrôle avec des états complété et interrompu,
inspection/renommage/suppression et export explicite vers un Artifact, jamais
de rejeu automatique. Les Subagents n'exécutent pas de tests, n'éditent pas
de fichiers, n'invoquent pas d'outils, n'envoient pas de messages ni
n'effectuent d'écritures externes. Les tests de fixtures locaux et une vraie
tâche de relecteur/synthèse sur l'appareil Apple ont vérifié les appels
indépendants et la passation d'artifacts. Les résultats du modèle demandent
encore une vérification humaine. Les revues parallèles offrent des flux
séparés et des points de contrôle partiels durables, pas une nouvelle
tentative automatique ni une garantie de vitesse. Ce n'est pas du codage
autonome ni une preuve de parité avec OpenCode/Grok.

## Choix des modèles

| Origine du modèle | Configuration | Où l'inférence s'exécute |
| --- | --- | --- |
| Apple Intelligence | Sélectionnez Apple Intelligence dans le sélecteur de modèles quand il est disponible. | Le modèle système d'Apple sur l'appareil, sur le Mac |
| Modèles locaux compatibles | Connectez un serveur compatible OpenAI en loopback (par exemple oMLX, Ollama ou LM Studio) et choisissez un modèle. | Votre serveur local sélectionné |
| API OpenAI / Anthropic / Gemini / Grok | Fournissez votre propre clé d'API et passez en revue chaque requête cloud proposée. Optionnellement, mémorisez la clé sur ce Mac dans le Keychain ; reconnectez-vous explicitement. | Le fournisseur externe sélectionné ; des frais peuvent s'appliquer |

Chipmunk a des workflows vérifiés avec oMLX/Qwen local et sur l'appareil
Apple. La compatibilité serveur, modèle et outils dépend du runtime
sélectionné ; le tableau n'implique pas que chaque modèle ou configuration a
été qualifié. Les requêtes cloud sont optionnelles, et il n'y a pas de
bascule automatique de l'inférence locale vers une route payante. Les routes
texte optionnelles Gemini et Grok et le workflow de clé mémorisée par
fournisseur sont vérifiés via des transports synthétiques locaux, pas des
comptes payants en direct. Les abonnements chat ne confèrent pas
automatiquement l'accès à l'API.

**Usage Apple sur l'appareil :** Apple documente [aucun frais d'inférence par
requête](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)
pour le modèle local, sans quota fixe publié de messages au premier plan.
[Les conditions système peuvent limiter le débit](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977).
Aucune clé d'API séparée n'est requise pour la route Apple intégrée de
Chipmunk. Elle exige macOS 26 ou plus tard, un Mac éligible, Apple
Intelligence activé et ses ressources linguistiques prêtes. La taille de
contexte, la prise en charge des langues, la disponibilité du modèle, les
ressources système et la concurrence imposent encore des limites. Ce n'est
pas un contexte illimité ni une génération ininterrompue garantie, et
Chipmunk n'utilise pas la route Private Cloud Compute d'Apple pour cette
fonction.

[Configuration des modèles, identifiants et détails de
facturation](../../../docs/User-guide.md#model-choices)

Ouvrez **More → Stats** (ou `/stats`) pour voir les comptes enregistrés par
Chipmunk, l'usage réel de tokens quand un fournisseur le rapporte, et une
limite de requêtes glissante que vous pouvez choisir. Les quotas de
fournisseur inconnus ou les moments de renouvellement restent inconnus ;
changer le plafond de l'app ne change ni un abonnement externe, ni une
facture, ni une limite de fournisseur.

## Plugins

Les extensions utilisent des concessions de projet explicites et des
connexions de service. Les écritures revues ont une permission séparée des
recherches et sont des décisions à usage unique.

| Intégration | Workflows disponibles |
| --- | --- |
| GitHub | Recherchez les issues/PRs et passez en revue les diffs ; création d'issue revue et commentaires d'issue/PR via une connexion GitHub CLI autorisée. |
| Gmail | Recherchez les fils ; révisez et créez des brouillons, ou confirmez explicitement un courriel à un seul destinataire avec un token manuel autorisé. |
| Slack | Recherchez les messages autorisés ; passez en revue et publiez un message autonome dans un canal existant et non partagé auquel vous appartenez. |
| Linear | Recherchez les issues ; révisez et créez une issue dans une équipe autorisée. |
| Sentry | Recherchez les erreurs de l'organisation ; passez en revue et ajoutez un commentaire d'issue dans l'organisation connectée. |
| Context7 | Consultez la documentation et les exemples de bibliothèques. |
| Brave Search | Récupérez les liens et extraits de résultats web. |

Lisez le [tableau des services et le guide de
connexion](../../../docs/User-guide.md#plugins) avant de configurer un
compte. Chaque écriture demande une concession explicite au niveau du
projet, un token existant fourni par le propriétaire avec les permissions du
fournisseur (ou la connexion GitHub CLI autorisée), et une approbation exacte
à usage unique. Chipmunk ne demande pas automatiquement des permissions plus
larges. Les connexions en recherche seule restent en lecture seule ; Brave et
Context7 n'ont aucune action d'écriture. Les envois groupés, les posts Slack
en DM/canal partagé, les mutations d'API arbitraires, la soumission de revue
de PR et les autres écritures non documentées ne sont pas pris en charge. La
qualification des comptes de fournisseurs en direct reste séparée.

Un adaptateur natif séparé **Plugins → On this Mac · Calendar & Reminders**
prend en charge l'autorisation explicite du système, la revue bornée de
l'agenda local et la création d'événements/rappels approuvés individuellement.
Il n'édite ni ne supprime les éléments existants et ne crée pas
d'invitations. Les comptes de calendrier sélectionnés peuvent se
synchroniser en externe ; la permission système et le comportement du compte
en direct demandent encore une qualification. Consultez le [guide de l'agenda
natif](../../../docs/User-guide.md#native-calendar-and-reminders).

Pour vos propres extensions, ouvrez **Plugins → Manage custom plugins…**
pour enregistrer un serveur MCP HTTP loopback local, découvrir ses outils
annoncés, inspecter le descripteur complet et les arguments JSON exacts, et
approuver explicitement un appel. La voie du protocole local est vérifiée
avec un serveur echo jetable ainsi que par des tests de fixtures. Ce n'est
pas un connecteur distant générique ni un runner d'outils automatique ; les
serveurs personnalisés doivent être démarrés par leur propriétaire, et leurs
propres actions peuvent accéder à d'autres fichiers ou réseaux. Aucun
en-tête arbitraire, aucun appel d'outil automatique.

## Données, confidentialité et autorisations

- Les routes locales utilisent votre hôte sélectionné et votre bibliothèque
  locale. Les requêtes cloud et les recherches de plugins divulguent
  explicitement leurs destinations.
- Lier un dossier de projet ne donne pas un accès modèle illimité. Passez en
  revue le contenu des fichiers ou les extraits sélectionnés avant de les
  soumettre.
- Device Link se lie localement ; tout accès distant demande votre propre
  connexion privée, une empreinte appariée et une concession d'appareil
  explicite.
- Le travail planifié ne s'exécute que pendant que Chipmunk est ouvert et
  que son Mac est disponible.
- La sortie du modèle et les résultats des outils ne sont pas traités comme
  une autorisation ni comme la preuve d'une action complétée.

### Transporter un artifact entre bibliothèques (qualification en attente)

Utilisez le menu d'options d'un artifact pour **Export portable
artifact…**. Exportez le titre, le type et le texte actuels ; incluez
optionnellement des versions enregistrées ou des preuves source copiées. La
copie `.chipartifact` séparée n'est pas chiffrée, alors passez en revue les
champs sélectionnés et la destination. Dans Artifacts, sélectionnez
**Transfer → Import portable artifact…**, passez en revue l'aperçu et
importez comme un artifact neuf, non lié. Les artifacts existants ne sont
jamais écrasés, et la copie n'inclut ni accès projet, ni épingles, ni
identités locales, ni identifiants de fournisseur. L'export en texte brut
reste disponible pour les éditeurs ordinaires.

Pour une collection de documents liés, choisissez **Transfer → Export
artifact packet…** et cochez explicitement 2–20 artifacts. Revoyez le texte
actuel et incluez optionnellement des versions enregistrées, des notes
source copiées et les relations entre les documents cochés ; les trois
options supplémentaires sont désactivées par défaut. Le `.chippacket` non
chiffré (limite de 16 MB) ne contient aucun ID local d'origine, étiquette,
épingle, concession de projet ni identifiant. **Transfer → Import artifact
packet…** prévisualise le manifeste et crée des identités d'artifact, de
révision et de source entièrement neuves et non classées dans une seule
transaction. Seules les relations incluses sont remappées entre ces
nouvelles copies. Ces workflows attendent la qualification finale du
candidat combiné.

### Sauvegarder et restaurer une bibliothèque

Utilisez **Settings → Data & backup → Back up** pour exporter un fichier
`.chipbackup` non chiffré. Restaurez-le dans une bibliothèque séparée ;
choisissez la bibliothèque au lancement et passez en revue les schedules
restaurés en pause avant de les activer. Gardez les sauvegardes privées et
ne les partagez jamais comme pièces jointes ordinaires de rapport de bug.
[Instructions de sauvegarde, de restauration et de
récupération](../../../docs/User-guide.md#back-up-and-restore-a-library).

## État du projet

Chipmunk est développé indépendamment et actuellement qualifié comme candidat
Mac local. L'implémentation inclut des composants natifs Swift et le
prototype Node/web d'origine préservé. Le dernier cycle de développement
inclut de vraies fixtures de codage local avec une vraie sortie de test et
un workflow de réparation borné. Aucune prétention de supériorité produit ni
de compatibilité universelle n'est implicite.

- [Notes de version de l'aperçu 1.0.0](../../../docs/Release-notes-1.0.0.md)
- [Registre de progression et de vérification](../../../V1_PROGRESS.md)
- [Portée actuelle et qualification restante](../../../docs/Mac-roadmap-status.md)
- [Audit de livraison de la feuille de route et plan de benchmark
  concurrentiel](../../../docs/ROADMAP-delivery-audit.md)
- [Guide des versions et du rollback Mac](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Mac Link d'un seul
  élément](../../../docs/Mac-Link.md)
- [Notes de test du prototype Node d'origine](../../../docs/User-guide.md#original-nodeweb-prototype)

La compatibilité avec les appareils physiques, les vérifications de
fournisseurs/comptes en direct, l'accessibilité et une distribution plus
large restent des étapes de qualification ouvertes. Pour des résultats
reproductibles, utilisez le [modèle de rapport de
bug](../../../.github/ISSUE_TEMPLATE/bug_report.md). Gardez les logs assainis
et n'incluez jamais d'identifiants, de chats privés ou de codes d'appairage.

## Pourquoi j'ai commencé Chipmunk

J'ai commencé Chipmunk après avoir exécuté des modèles locaux sur mon Mac
Studio et me connectés à eux depuis mon MacBook. Le workflow demandait une
configuration séparée, un tunnel et une CLI, et je ne pouvais pas reprendre
la même conversation de façon fiable sur mon téléphone. Je voulais un seul
endroit pour les questions ordinaires, l'assistance personnelle et les
projets, sans reconstruire cette configuration à chaque fois. Chipmunk est ma
tentative de faire en sorte que ces outils se sentent comme un seul espace
de travail.

## Attribution du développement

Les contributions de Claude Code à Chipmunk sont faites avec mes modèles IA
hébergés localement. Claude Code est l'outil utilisé pour travailler avec ces
modèles.

Donghui Kim définit la direction produit. Les contributions IA sont reconnues
par un crédit de co-auteur uniquement quand Donghui le demande explicitement.
Le crédit de co-auteur n'est pas ajouté par défaut. Le développement et la
vérification sont documentés dans le [registre de
progression](../../../V1_PROGRESS.md).

## Licence

[MIT](../../../LICENSE)

<sub>Traduit depuis le commit source anglais <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> ; les documents anglais font foi.</sub>
