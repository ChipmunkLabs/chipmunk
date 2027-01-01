<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Icône de l'app Chipmunk" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>Vos modèles. Votre espace de travail. Vos décisions.</strong></p>

<p align="center">Un espace de travail d’IA pour macOS, axé sur l’exécution locale, avec une application complémentaire pour iPhone en développement.</p>

<p align="center">
  <a href="#démarrage-rapide">Démarrage rapide</a> ·
  <a href="#espace-de-travail">Fonctionnalités</a> ·
  <a href="#choix-des-modèles">Modèles</a> ·
  <a href="../../../docs/User-guide.md">Guide de l'utilisateur</a> ·
  <a href="#état-du-projet">État du projet</a> ·
  <a href="CONTRIBUTING.md">Contribuer</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <strong>Français</strong> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">Toutes les langues</a></p>

Chipmunk réunit les conversations du quotidien, les assistants personnels,
les documents et le développement de code avec approbation préalable dans une seule app native.
Utilisez un modèle sur votre Mac, organisez votre travail en local et
reprenez votre travail depuis un appareil jumelé lorsque l’ordinateur hôte est disponible. Vous
choisissez les fichiers, les comptes et les opérations auxquels l'assistant
peut accéder.

> **État du développement :** la version macOS 1.0.0 (100) de Chipmunk est disponible en tant que
> New Year Preview sur GitHub, pour une évaluation par le propriétaire, dans
> le cadre de projets de confiance. Ce n’est pas une version de production validée pour des clients ni notarisée. L’application complémentaire pour iPhone a été vérifiée sur simulateur et via des compilations non signées ; l'installation et
> l'appairage avec un appareil réel demandent encore une validation.

## Démarrage rapide

### macOS

L’application Mac est déjà compilée ? Ouvrez-la. Un nouveau profil répondant aux critères
sélectionne automatiquement le modèle gratuit d'Apple sur l'appareil lorsqu'il
est disponible, sans serveur, clé d’API, compte ni basculement automatique vers le cloud.
S'il n'est pas disponible, Chipmunk explique la raison et vous propose de configurer explicitement un serveur local ; vous pouvez continuer à consulter vos conversations, vos artefacts et vos fichiers de projet sans modèle.

Pour compiler le paquet local testé à partir des sources, il faut avoir sélectionné la version complète de Xcode et disposer d’un Mac doté d’une puce Apple. La cible de déploiement minimale de l'app
est macOS 13.0 ; certaines fonctionnalités ont des exigences supplémentaires en matière de système, de matériel ou de connexion.

Depuis la racine du dépôt :

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Pour compiler et vérifier la version candidate locale optimisée (y compris le processus Python facultatif, soumis à des restrictions distinctes) :

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

Le diagnostic de démarrage local ouvre un profil éphémère avec un flux de données synthétique sur l’interface de bouclage (loopback), comprenant l’historique enregistré et les jetons déclarés. Il n'interroge ni un modèle ni un compte de fournisseur réel.
Utilisez `bash Tools/qualify-local.sh --help` pour activer les tests facultatifs de présentation native et de la chaîne d’outils locale.

L’environnement d’exécution Python, dont la version est fixée, est téléchargé à l’étape de compilation explicite et non lors de l’utilisation de l’application. Une version candidate empaquetée ne demande pas d'installer
Python pour les vérifications isolées. L’application standard peut également être compilée
sans ce cache optionnel.

Commencez avec une bibliothèque jetable (quittez d'abord tout processus
Chipmunk existant) :

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Le mode temporaire sépare les données de l'app ; ce n'est **pas** un sandbox
système. La [vérification Python isolée](../../../docs/Isolated-Python.md)
optionnelle est un processus distinct soumis aux restrictions d’App Sandbox, disponible
uniquement dans une compilation intégrant l’environnement d’exécution vérifié. Elle exécute un test unitaire synchrone (unittest) explicitement examiné dans une copie jetable. Elle n'écrit
jamais dans le projet original et ne bascule jamais vers une vérification ordinaire de confiance. Les autres exécutions du projet conservent les autorisations habituelles du Mac.

Pour l'installation, le rollback et les systèmes pris en charge, lisez le
[guide des versions Mac](../../../docs/Mac-release.md). L'aperçu public est
fourni en ZIP avec sa somme de contrôle correspondante, pas en programme d’installation
notarisé.

### Installer une version GitHub

Téléchargez le ZIP de l'aperçu actuel et sa somme SHA-256 correspondante
depuis la [page officielle des GitHub Releases](https://github.com/ChipmunkLabs/chipmunk/releases).
Le paquet Mac testé cible les puces Apple (arm64) ; macOS 13.0 est sa cible de
déploiement, pas une garantie que chaque fonction marche sur ce système.
Apple Intelligence nécessite un Mac compatible sous macOS 26 ou plus tard.
Préférez une version **signée avec un Developer ID et notarisée par Apple**.

Sur un Mac, comparez l’empreinte de l’archive à la somme de contrôle de la même version
(par exemple, dans le Terminal dans Téléchargements, exécutez
`shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`, en remplaçant l'exemple par le
nom du fichier de somme téléchargé). N'installez pas si les valeurs
diffèrent. Double-cliquez sur le ZIP vérifié pour l'extraire, puis déplacez
le paquet `Chipmunk.app` entier vers Applications. Si vous remplacez un build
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
facultatif, non nécessaire pour les builds notarisés, et ne signifie pas qu’Apple reconnaît l’application comme fiable. Ne désactivez pas Gatekeeper et ne contournez pas
une alerte de logiciel malveillant. En cas de doute, compilez depuis les sources ou
attendez une version notarisée.

Settings → Help & shortcuts inclut un bouton optionnel **Check for updates**.
Il vérifie la dernière version stable publique sur GitHub uniquement quand
vous cliquez, ne télécharge ni n'exécute jamais une mise à jour, et n'utilise
pas vos identifiants GitHub. Les versions d’aperçu ou préliminaires ne font pas
partie de cette vérification de version stable ; consultez la page Releases
manuellement pour les aperçus. Les versions publiques restent séparées des
candidats de revue locale. Les mainteneurs peuvent utiliser le [guide de
signature des versions](../../../docs/Release-signing.md) pour la compilation distincte notarisée par Apple et le flux de travail GitHub protégé facultatif.

### App compagnon iPhone

Ouvrez [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) dans
Xcode. Pour les tests sur simulateur et un build iOS générique non signé,
suivez le [guide de l'application complémentaire pour iPhone](../../../Phone/README.md).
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
| Chat | Recevez les réponses en continu, sélectionnez précisément le contexte local, créez une branche de conversation à partir d’un tour enregistré, ajoutez des signets aux messages, changez de conversation au clavier, ouvrez des fenêtres de référence en lecture seule, récupérez les brouillons et regroupez les Projects dans les Sections. |
| Chip | Un assistant personnel avec des modes chat, coaching, quiz et brainstorming. Les fils enregistrés restent séparés par fournisseur. |
| MiniChips | Travaillez avec des coéquipiers nommés dans des salons partagés ou en messages directs. Effectuez des relectures indépendantes successives ou lancez explicitement des lots parallèles limités via une API locale compatible, puis réalisez la synthèse et enregistrez les rapports de tâche avec l’identité de leurs auteurs. |
| Code | Recherchez dans les fichiers/symboles indexés, inspectez les commits Git locaux et les diffs exacts, élaborez un plan explicite de modification de plusieurs fichiers source après relecture, récupérez la configuration d'une Guided coding task, prévisualisez les modifications et approuvez l’exécution de vérifications identifiées par leur nom, avec leurs codes de sortie réels et les résultats de test observés. |
| Code Review | Inspectez les diffs locaux et de pull requests GitHub, comparez les révisions, prenez des notes au niveau de la ligne et demandez une revue par le modèle local. |
| Artifacts | Édition native avec affichage côte à côte de la source et de l’aperçu, recherche intégrée (Find) et plan local, modifications de texte sélectionné, soumises à relecture, filtres projet/étiquette et liens entre artifacts liés, notes citant la source et revue des citations, suivi des listes de contrôle, édition bornée de tableaux Markdown/CSV, historique des versions et du texte, PDF dans un format adapté à l’impression, exportations portables d’un artefact ou lots vérifiés de plusieurs artefacts. |
| Schedule | Créez des routines personnelles revues avec sources locales, fuseaux horaires et heures calmes, inspectez la boîte de réception, mettez en pause optionnellement les exécutions automatiques ou activez des notifications de résultats macOS génériques. |
| Activity | Ouvrez depuis une seule page locale les éléments correspondant aux relectures en attente, tâches, résultats et justificatifs locaux récents, ou passez en revue un résumé sélectionné à copier ou à utiliser pour un brouillon d’Artifact ou de Chip. |
| Device Link | Appairez explicitement un Mac ou un iPhone, parcourez l'activité en direct et les diffs exacts offerts, comparez les brouillons, partagez explicitement un texte complété enregistré, et utilisez des lectures en cache limitées, conservées uniquement en mémoire. Coding Monitor, les autorisations d’accès complet en lecture seule et celles de contrôle sont distinctes. |
| Menu bar, Scratchpad et Desktop Chip | Ouvrez les raccourcis de l'espace de travail, voyez l'état du modèle, l'usage local et l’activité en attente expurgée des données sensibles, éditez le texte sélectionné du Scratchpad, dictez si vous le souhaitez sur l’appareil et profitez d’un compagnon flottant. |
| Stats | Requêtes réelles, jetons d'entrée/sortie rapportés par le fournisseur quand disponibles, usage par route, totaux glissants 24 heures/7 jours et un plafond facultatif de requêtes dans l’application avec l’heure du prochain créneau disponible. |
| Stockage et sauvegardes | Mesurez le stockage catégorisé, prévisualisez le nettoyage des anciens résultats de lecture éligibles ou des versions intermédiaires d'Artifacts, et sauvegardez ou restaurez une bibliothèque locale. Aucune suppression automatique. |

**Raccourcis du quotidien :** `⌘N` démarre un chat, `⌘F` cherche du texte
dans la conversation actuelle, `⌘G` et `⇧⌘G` naviguent entre les
correspondances, `⌘K` ouvre les commandes, `⌥⌘J` change de chat, et `⌥⌘F`
recherche dans l'espace de travail local enregistré à travers les chats, les artefacts, les conversations Chip du fournisseur actuel, les salons MiniChips
et les tâches planifiées. Utilisez le bouton fichier ou `@file` pour prévisualiser du
texte, du texte PDF extrait en local ou l'OCR d'image sur l'appareil avant
d'insérer une référence. Seul le texte revu est inséré ; le document/image
original n’est jamais envoyé implicitement. Les connexions cloud compatibles avec clé d’API offrent séparément l'aperçu exact de l'image et l’autorisation d’un envoi unique après examen. Les binaires sont normalisés et non conservés dans l'historique du
chat. Utilisez `@` pour sélectionner des références ou des coéquipiers revus,
et `/` pour les actions ou les modèles de prompt. Ouvrez **Saved prompts**
(icône de signet) dans un chat ou MiniChips pour créer et réutiliser vos
propres modèles de travail réutilisables à compléter, prévisualisez le texte rempli et insérez-le
sans l'envoyer. Dans un chat de projet, l'icône de note ouvre une note de cadrage propre au projet ; utilisez le bouton de revue du contexte pour inclure explicitement
cette révision exacte dans une réponse locale. La revue cloud a une case distincte, décochée par défaut, pour inclure cette note. Les envois ordinaires et liés ne l'incluent pas
automatiquement.

Choisissez et réordonnez les outils optionnels dans **Settings → Sidebar** ou
**More → Customize sidebar**. Le menu More normal ne contient que les outils
masqués et l'action de personnalisation.

Ouvrez les Settings avec `⌘,`. **General** enregistre votre raccourci d'envoi
préféré, les instructions de réponse par défaut optionnelles, la taille du
texte, la largeur de lecture, le comportement de lancement et le suivi des
réponses en direct. **Local models** inclut un outil de découverte des catalogues, à activer explicitement et limité aux serveurs de bouclage (loopback) ; **Cloud models** gère les routes
d'API optionnelles ; **Usage & limits** affiche l'usage réel enregistré et le
plafond de requêtes local optionnel. **Privacy & access** donne un accès direct aux autorisations des plugins, aux appareils jumelés et aux tâches planifiées, tandis que
**Data & backup** gère les emplacements de bibliothèque et la récupération.
Le panneau de la Menu bar offre des actions rapides de l'espace de travail,
un résumé sûr de l'état du modèle, l'usage récent, les réglages directs du
modèle quand une configuration ou une reconnexion est nécessaire, et les
contrôles d'affichage/masquage du Desktop Chip. Choisissez une couleur
d'accent personnalisée dans **Settings → Appearance**, ou importez/exportez un
fichier `.chiptheme` borné, données seules, avec aperçu de contraste
clair/sombre. Dans **Menu bar & Chip**, sélectionnez la mascotte Pixel
classique, le Plush Chip visible en entier, ou importez jusqu'à huit images personnelles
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
enregistrées et les résultats complétés, plutôt qu'une estimation du quota du compte chez le fournisseur.

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="Graphique natif d'activité d'usage glissant montrant les tentatives complétées et les autres tentatives enregistrées" />
  <br /><sub>Activité d'usage native réelle avec des tentatives enregistrées synthétiques.</sub>
</p>

**Data &amp; backup → Optimize library storage** prévisualise les anciens
résultats de tâches planifiées éligibles et les révisions intermédiaires d’artefacts.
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
notes et incluez-les explicitement dans une prochaine réponse Mac ; aucune collecte automatique de données en mémoire, aucun partage entre fournisseurs, aucune autorisation accordée à un appareil distant.

### Team review de MiniChips

Utilisez **Team review** dans le salon MiniChips pour choisir plusieurs
contributeurs indépendants et, optionnellement, un participant distinct chargé de la synthèse finale. Chacun reçoit le même brief sans être influencé par les rapports
précédents ; ce participant réunit ensuite les contributions terminées et
signale les désaccords ou les vérifications encore nécessaires. Revoyez le plan de
destinataires avant l'envoi, arrêtez ou reprenez le travail inachevé, et
enregistrez un rapport de tâche attribuable dans Artifacts. Les routes HTTP
locales peuvent exécuter explicitement deux ou trois requêtes indépendantes à
la fois ; le serveur compatible peut les mettre en attente. Apple Intelligence
utilise l'exécution sérielle. Un lot partiel n’est jamais relancé automatiquement et les rapports incomplets ne font jamais l’objet d’une synthèse automatique. Une nouvelle tentative
vérifie la route parallèle et le profil d'origine.

Les transmissions séquentielles habituelles et les conversations privées avec les
coéquipiers restent disponibles. Pour les relectures d’équipe structurées, la
nouvelle tentative préserve les profils de chaque tour et les modèles d'origine. Si
le rôle, les instructions ou le modèle finalement sélectionné d'un coéquipier dont le travail n’est pas terminé a
changé, rétablissez ces choix ou lancez une nouvelle revue. La transmission séquentielle habituelle peut utiliser les profils/modèles actuels pour le
travail inachevé, alors inspectez l'attribution du rapport avant de comparer
les exécutions. [Guide du flux de travail MiniChips](../../../docs/User-guide.md#minichips).

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="Salon d'équipe MiniChips avec trois coéquipiers sélectionnés, un plan de revue indépendant et une tâche de brouillon" />
  <br /><sub>Plan de revue MiniChips avec texte de tâche synthétique et étiquettes du modèle local.</sub>
</p>

### Codage avec preuves

Essayez **Code** (⌘6) depuis un nouveau chat. **Create practice project…**
propose deux petits défis Python. Choisissez **Count pages**, passez en revue
chaque fichier dans un dossier temporaire, puis choisissez **Review guided
repair**. Onze enregistrements sur des pages de cinq devraient nécessiter
trois pages. Examinez l’exécution de référence pour repérer ce que le code d’origine omet.

Pour votre propre dossier de confiance, ouvrez **More → Code → Guided coding
task**.

1. Choisissez le projet, les fichiers existants pertinents et une vérification compatible, identifiée par son nom.
2. Revoyez la commande exacte et approuvez une exécution de référence.
3. Rédigez les changements ou laissez le modèle local proposer des
   remplacements en utilisant uniquement vos instantanés de code source relus et un extrait des résultats de test réels.
4. Revoyez chaque diff. Pour les propositions Python éligibles, **Test a
   copy…** vous permet d'exécuter un test unitaire protégé (unittest) dans le processus restreint intégré, avant toute écriture. Vous pouvez revenir à l'éditeur ou
   appliquer explicitement l'édition.
5. Approuvez séparément l'exécution de vérification. Inspectez le code de sortie réel et si l’exécuteur a indiqué que des tests ont bien été exécutés. Une vérification par nom n’est considérée comme validée que si des tests correspondants ont été réellement exécutés et que leur nombre est confirmé dans la sortie. Si elle échoue, jusqu'à trois cycles de correction contrôlés par le propriétaire sont disponibles lorsque les résultats des tests le justifient.

**Save checkpoint… → Minimal JSON** enregistre le nombre de fichiers et les
résultats observés sans commandes, chemins, journaux, objectifs ni texte du
projet. **Preview receipt…** affiche le même résumé que l'application complémentaire pour iPhone
peut lire hors ligne. L'export décrit une exécution passée et ne confère aucune autorisation d’exécution, de modification ou de jumelage.

Les réglages spécifiques à Code permettent d'ajuster la taille de police, les couleurs de la coloration syntaxique, la marge des numéros de ligne et l'indentation par
défaut sans changer les octets du projet.

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="Réglages natifs de Code avec les commandes de taille de police, de marge, de syntaxe et d'indentation" />
  <br /><sub>Préférences de l'éditeur Code natif, capturées avec du code source synthétique.</sub>
</p>

L'espace de travail Code natif inclut des onglets, du code source avec coloration syntaxique et un éditeur de copie de travail avec numéros de ligne, Find,
indentation et fonctions natives d’annulation et de rétablissement. Enregistrer la copie de travail ouvre un
diff exact ; il ne modifie pas le projet sans autorisation. Une Guided task peut
demander une vérification identifiée par son nom revue explicitement ou une observation isolée de Python répondant aux critères avant de présenter une réparation.

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="Espace de travail Chipmunk Code natif montrant une Guided task, des onglets de fichiers, une source colorée par syntaxe et des commandes de revue explicites" />
  <br /><sub>Espace de travail Code natif réel, capturé avec du code source synthétique et jetable.</sub>
</p>

Code inclut aussi la création exclusive d'un fichier source ou texte relu sous
un dossier de projet existant, la navigation à partir de diagnostics reconnus, et la
récupération et annulation des modifications de plusieurs fichiers à l’aide d’un journal, tant que les versions
enregistrées des fichiers correspondent encore.

Le journal d'édition prend en charge la récupération de versions exactes et
l’annulation des modifications enregistrées. La récupération d'une Guided task
enregistre les paramètres d’objectif, de chemin et d’exécuteur examinés, les justificatifs à portée limitée et les empreintes de fichiers ; rétablir une configuration demande toujours
une nouvelle relecture du code source et une nouvelle exécution de référence. Aucune approbation précédente
n'est réutilisée. **Plan** ne demande que des candidats revus avec aperçu
source explicite. **Git history** offre des comparaisons commit/branche
locales en lecture seule et des résumés de taille limitée à copier, sans code source ;
**Working changes** prend en charge séparément une opération de retrait de l’index (unstage) après relecture, limitée à cet index et
l’annulation exacte des modifications enregistrées sans changer les fichiers sur le disque. **Project
Search** permet de naviguer dans le texte ou les symboles d’une version exacte.

Rien ne s'applique ni ne se relance simplement parce qu'un modèle le
suggère. L’exécuteur des vérifications utilise des commandes prédéfinies prises en charge, pas des commandes shell arbitraires générées par le modèle. Les scripts
du projet s'exécutent avec les permissions de votre compte ; lancez les
vérifications uniquement dans des projets de confiance. Passez vous-même en
revue les changements et les résultats de tests.

Les vérifications Gradle et Maven demandent un JDK local compatible et un
runner exécutable ou un wrapper de projet pris en charge. Les vérifications
Rust et Go utilisent des réglages de dépendances hors ligne ; pytest demande
un runner installé et une configuration de racine explicite. Les commandes prédéfinies
.NET VSTest et build-only demandent un manifeste de racine sans ambiguïté et
des dépendances préalablement restaurées. Les options hors ligne ne sont pas
un sandbox réseau ; le code de compilation et l’initialisation du script d’enveloppe conservent les
permissions du compte Mac.

[Guide du codage sur tâches réelles](../../../docs/Coding-real-task-guide.md) ·
[Feuille de route actuelle et plan de benchmark](../../../docs/ROADMAP-delivery-audit.md) · [Fixtures de comparaison de codage reproductibles](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

L'implémentation actuelle ajoute des **Subagents** dans Code pour une revue
guidée d'instantanés source sélectionnés explicitement (jusqu'à six
fichiers, 48 KB). Choisissez 2–6 rôles de relecture différents, inspectez les
sources et le nombre d’appels proposé, puis approuvez la revue bornée. Chaque
rôle reçoit un contexte indépendant. Apple Intelligence s'exécute en série ;
choisissez explicitement un lot de deux ou trois contributeurs sur une
route HTTP locale compatible. Le serveur peut placer les requêtes en file d’attente. La
synthèse optionnelle ne s'exécute qu'après la réussite de tous les
contributeurs requis. Arrêtez la revue ou enregistrez son résultat attribué
dans Artifacts. Jusqu’à 24 rapports à portée définie sont conservés localement sous forme de points de contrôle, dans un état « terminé » ou « interrompu ». Il est possible de les consulter, de les renommer, de les supprimer et de les exporter explicitement vers un Artifact, mais jamais de les réexécuter automatiquement. Les Subagents n'exécutent pas de tests, n'éditent pas
de fichiers, n'invoquent pas d'outils, n'envoient pas de messages ni
n'effectuent d'écritures externes. Les tests locaux avec des jeux de données de référence et une tâche réelle de relecture et de synthèse sur l'appareil Apple ont vérifié les appels
indépendants et la passation d’artefacts. Les résultats du modèle demandent
encore une vérification humaine. Les revues parallèles offrent des flux
séparés et des points de contrôle partiels durables, pas une nouvelle
tentative automatique ni une garantie de vitesse. Ce n'est pas du codage
autonome ni une preuve d’équivalence avec OpenCode/Grok.

## Choix des modèles

| Origine du modèle | Configuration | Où l'inférence s'exécute |
| --- | --- | --- |
| Apple Intelligence | Sélectionnez Apple Intelligence dans le sélecteur de modèles quand il est disponible. | Le modèle système d'Apple sur l'appareil, sur le Mac |
| Modèles locaux compatibles | Connectez un serveur compatible OpenAI en loopback (par exemple oMLX, Ollama ou LM Studio) et choisissez un modèle. | Votre serveur local sélectionné |
| API OpenAI / Anthropic / Gemini / Grok | Fournissez votre propre clé d'API et passez en revue chaque requête cloud proposée. Optionnellement, mémorisez la clé sur ce Mac dans le Keychain ; reconnectez-vous explicitement. | Le fournisseur externe sélectionné ; des frais peuvent s'appliquer |

Chipmunk a des flux de travail vérifiés avec oMLX/Qwen local et sur l'appareil
Apple. La compatibilité du serveur, des modèles et des outils dépend de l’environnement d’exécution
sélectionné ; le tableau n'implique pas que chaque modèle ou configuration a
été validé. Les requêtes cloud sont optionnelles, et il n'y a pas de
bascule automatique de l'inférence locale vers une route payante. Les routes
texte optionnelles Gemini et Grok et le flux de travail de clé mémorisée par
fournisseur sont vérifiés via des transports synthétiques locaux, pas des
comptes payants réels. Les abonnements chat ne confèrent pas
automatiquement l'accès à l'API.

**Usage Apple sur l'appareil :** Apple documente [l’absence de frais d’inférence par requête](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)
pour le modèle local, sans quota fixe publié de messages au premier plan.
[Les conditions système peuvent limiter le débit](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977).
Aucune clé d'API séparée n'est requise pour la route Apple intégrée de
Chipmunk. Elle exige macOS 26 ou plus tard, un Mac éligible, Apple
Intelligence activé et ses ressources linguistiques prêtes. La taille de
contexte, la prise en charge des langues, la disponibilité du modèle, les ressources système et l’exécution simultanée imposent encore des limites. Ce n'est
pas un contexte illimité ni une génération ininterrompue garantie, et
Chipmunk n'utilise pas la route Private Cloud Compute d'Apple pour cette
fonction.

[Configuration des modèles, identifiants et détails de
facturation](../../../docs/User-guide.md#model-choices)

Ouvrez **More → Stats** (ou `/stats`) pour voir les décomptes enregistrés par
Chipmunk, l'usage réel de jetons quand un fournisseur le rapporte, et une limite de requêtes sur une période glissante que vous pouvez choisir. Les quotas de
fournisseur inconnus ou les moments de renouvellement restent inconnus ;
changer le plafond de l’application ne change ni un abonnement externe, ni une
facture, ni une limite de fournisseur.

## Plugins

Les extensions nécessitent des autorisations de projet explicites et des
connexions de service. Les opérations d’écriture soumises à relecture ont une autorisation distincte de celle des recherches et sont des décisions à usage unique.

| Intégration | Workflows disponibles |
| --- | --- |
| GitHub | Recherchez les issues/PRs et passez en revue les diffs ; création d'issue revue et commentaires d'issue/PR via une connexion GitHub CLI autorisée. |
| Gmail | Recherchez les fils ; révisez et créez des brouillons, ou confirmez explicitement un courriel à un seul destinataire avec un jeton manuel autorisé. |
| Slack | Recherchez les messages autorisés ; passez en revue et publiez un message autonome dans un canal existant et non partagé auquel vous appartenez. |
| Linear | Recherchez les issues ; révisez et créez une issue dans une équipe autorisée. |
| Sentry | Recherchez les erreurs de l'organisation ; passez en revue et ajoutez un commentaire d'issue dans l'organisation connectée. |
| Context7 | Consultez la documentation et les exemples de bibliothèques. |
| Brave Search | Récupérez les liens et extraits de résultats web. |

Lisez le [tableau des services et le guide de
connexion](../../../docs/User-guide.md#plugins) avant de configurer un
compte. Chaque opération d’écriture demande une autorisation explicite au niveau du projet, un jeton existant fourni par le propriétaire avec les permissions du
fournisseur (ou la connexion GitHub CLI autorisée), et une approbation exacte
à usage unique. Chipmunk ne demande pas automatiquement des permissions plus
larges. Les connexions en recherche seule restent en lecture seule ; Brave et
Context7 n'ont aucune action d'écriture. Les envois groupés, les posts Slack
en DM/canal partagé, les modifications arbitraires via une API, l’envoi de relectures de PR et les autres opérations d’écriture non documentées ne sont pas prises en charge. La validation avec des comptes de fournisseurs réels reste séparée.

Un adaptateur natif séparé **Plugins → On this Mac · Calendar & Reminders**
prend en charge l'autorisation explicite du système, la revue bornée de
l'agenda local et la création d'événements/rappels approuvés individuellement.
Il n'édite ni ne supprime les éléments existants et ne crée pas
d'invitations. Les comptes de calendrier sélectionnés peuvent se
synchroniser en externe ; l’autorisation du système et le comportement avec un compte réel demandent encore une validation. Consultez le [guide de l'agenda
natif](../../../docs/User-guide.md#native-calendar-and-reminders).

Pour vos propres extensions, ouvrez **Plugins → Manage custom plugins…**
pour enregistrer un serveur MCP HTTP loopback local, découvrir ses outils
annoncés, inspecter le descripteur complet et les arguments JSON exacts, et
approuver explicitement un appel. La voie du protocole local est vérifiée
avec un serveur d’écho éphémère ainsi que par des tests sur des jeux de données de référence. Ce n'est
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
  connexion privée, une empreinte correspondante et une autorisation explicite accordée à l’appareil.
- Le travail planifié ne s'exécute que pendant que Chipmunk est ouvert et
  que son Mac est disponible.
- La sortie du modèle et les résultats des outils ne constituent pas une autorisation ni la preuve qu’une action a été menée à bien.

### Transporter un artifact entre bibliothèques (qualification en attente)

Utilisez le menu d'options d'un artefact pour **Export portable
artifact…**. Exportez le titre, le type et le texte actuels ; incluez
optionnellement des versions enregistrées ou des preuves source copiées. La
copie `.chipartifact` séparée n'est pas chiffrée, alors passez en revue les
champs sélectionnés et la destination. Dans Artifacts, sélectionnez
**Transfer → Import portable artifact…**, passez en revue l'aperçu et
importez comme un artefact neuf, non lié. Les artefacts existants ne sont
jamais écrasés, et la copie n'inclut ni accès projet, ni éléments épinglés, ni
identités locales, ni identifiants de fournisseur. L'export en texte brut
reste disponible pour les éditeurs ordinaires.

Pour une collection de documents liés, choisissez **Transfer → Export
artifact packet…** et cochez explicitement 2–20 artefacts. Revoyez le texte
actuel et incluez optionnellement des versions enregistrées, des notes
source copiées et les relations entre les documents cochés ; les trois
options supplémentaires sont désactivées par défaut. Le `.chippacket` non
chiffré (limite de 16 MB) ne contient aucun identifiant local d'origine, étiquette,
épingle, autorisation de projet ni identifiant. **Transfer → Import artifact
packet…** prévisualise le manifeste et crée de nouveaux identifiants non classés pour les artefacts, leurs révisions et leurs sources dans une seule
transaction. Seules les relations incluses sont réattribuées entre ces
nouvelles copies. Ces flux de travail attendent la validation finale de la version candidate combinée.

### Sauvegarder et restaurer une bibliothèque

Utilisez **Settings → Data & backup → Back up** pour exporter un fichier
`.chipbackup` non chiffré. Restaurez-le dans une bibliothèque séparée ;
choisissez la bibliothèque au lancement et passez en revue les tâches planifiées restaurées et mises en pause avant de les activer. Gardez les sauvegardes privées et
ne les partagez jamais comme pièces jointes ordinaires de rapport de bug.
[Instructions de sauvegarde, de restauration et de
récupération](../../../docs/User-guide.md#back-up-and-restore-a-library).

## État du projet

Chipmunk est développé indépendamment et actuellement validé comme candidat
Mac local. L'implémentation inclut des composants natifs Swift et le
prototype Node/web d'origine préservé. Le dernier cycle de développement
inclut de véritables jeux de tests de développement local avec des résultats de test réels et
un flux de travail de réparation borné. Cela ne constitue ni une affirmation de supériorité sur d’autres produits, ni une garantie de compatibilité universelle.

- [Notes de version de l'aperçu 1.0.0](../../../docs/Release-notes-1.0.0.md)
- [Registre de progression et de vérification](../../../V1_PROGRESS.md)
- [Portée actuelle et validation restante](../../../docs/Mac-roadmap-status.md)
- [Audit de livraison de la feuille de route et plan de benchmark
  concurrentiel](../../../docs/ROADMAP-delivery-audit.md)
- [Guide des versions et du rollback Mac](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Mac Link d'un seul
  élément](../../../docs/Mac-Link.md)
- [Notes de test du prototype Node d'origine](../../../docs/User-guide.md#original-nodeweb-prototype)

La compatibilité avec les appareils physiques, les vérifications avec des fournisseurs et des comptes réels, l'accessibilité et une distribution plus
large restent à valider. Pour des résultats
reproductibles, utilisez le [modèle de rapport de
bug](../../../.github/ISSUE_TEMPLATE/bug_report.md). Veillez à expurger les journaux de toute donnée sensible
et n'incluez jamais d'identifiants, de chats privés ou de codes d'appairage.

## Pourquoi j'ai commencé Chipmunk

J'ai commencé Chipmunk après avoir exécuté des modèles locaux sur mon Mac
Studio et m’y être connecté depuis mon MacBook. Le flux de travail demandait une
configuration séparée, un tunnel et une CLI, et je ne pouvais pas reprendre
la même conversation de façon fiable sur mon téléphone. Je voulais un seul
endroit pour les questions du quotidien, l'assistance personnelle et les
projets, sans reconstruire cette configuration à chaque fois. Avec Chipmunk, j’essaie de réunir ces outils en un seul espace de travail.

## Attribution du développement

Les contributions de Claude Code à Chipmunk sont faites avec mes modèles IA
hébergés localement. Claude Code est l'outil utilisé pour travailler avec ces
modèles.

Donghui Kim définit l’orientation du produit. Les contributions d’IA sont reconnues
par une mention de coauteur uniquement quand Donghui le demande explicitement.
La mention de coauteur n’est pas ajoutée par défaut. Le développement et la
vérification sont documentés dans le [registre de
progression](../../../V1_PROGRESS.md).

## Licence

[MIT](../../../LICENSE)

<sub>Traduit depuis le commit source anglais <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> ; les documents anglais font foi.</sub>
