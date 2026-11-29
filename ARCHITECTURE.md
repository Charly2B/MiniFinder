# ARCHITECTURE.md — MiniFinder

> Généré automatiquement. À mettre à jour après chaque modification architecturale importante.

---

## Vue d'ensemble

MiniFinder est un gestionnaire de fichiers macOS SwiftUI avec navigation en colonnes (style Finder), support NAS/SMB et découverte réseau Bonjour. L'application permet de naviguer dans le système de fichiers local et les partages réseau, de transférer des fichiers avec barre de progression, de personnaliser le thème et les raccourcis de la barre latérale, et d'afficher les affiches (posters) des fichiers vidéo. Elle intègre aussi une recherche globale Spotlight, des fiches média enrichies (TMDB), un aperçu d'application, la navigation clavier façon Finder, un renommage média intelligent, une analyse d'espace disque et une comparaison de dossiers.

**Pile technologique :** Swift / SwiftUI · `NetFSMountURLSync` (montage SMB sans dialogue) · `smbutil` CLI (liste des partages) · Bonjour / NetService (découverte NAS) · Stockage chiffré AES-256-GCM (credentials, fichiers) · NSPasteboard (copier/couper/coller fichiers) · QuickLook (incl. `QLPreviewPanel`) · AVFoundation (thumbnails) · TMDB API (fiche média) · `mdfind` (recherche Spotlight)

---

## Liste des fichiers et leur rôle

| Fichier | Type | Rôle |
|---|---|---|
| `MiniFinderApp.swift` | `@main App` | Point d'entrée. `WindowGroup` → `ContentView`. |
| `ContentView.swift` | Vue racine | Orchestre la mise en page : `ShortcutBar` + `SidebarView` (260px) + zone centrale (`ColumnBrowserView`, `NASBrowserView` ou `AllAppsView`) selon le `BrowserMode`. |
| `SidebarView.swift` | Vue | Barre latérale : favoris système, raccourcis personnalisés (drag & drop), volumes montés, NAS découverts. Icônes personnalisables, ordre configurable, masquage. Persistance `@AppStorage`. |
| `ColumnBrowserView.swift` | Vue | Navigation en colonnes style Finder. Pile dynamique de `BrowserColumn` (directory/preview). Historique avant/arrière, renommage, copier/coller, tri. **Barre du bas** (fil d'Ariane + statut + espace disque), **aperçu d'app** (`AppInfoColumnView`), **fiche média TMDB**, garde anti Zip-Slip à l'extraction, annulation des transferts, présentation des sheets (renommage TMDB, analyse disque, comparaison). |
| `ColumnTableView.swift` | Vue | `NSViewRepresentable` wrappant `NSTableView`. Sélection, drag & drop, double-clic, menu contextuel (Annuler/Rétablir dynamiques), tri. **Navigation clavier** (←/→, espace = Quick Look via `QLPreviewPanel`, type-select, ⌘C/X/V, ⌘D, ⌥⌘V, ⌃⌘N, ⌘⌫, ⌘Z, ⌘⇧Z, ⌘⇧N, ⌘⇧., ⌘⇧G — dossiers à ressort pendant les drags (0,6 s)), cache du texte de détail. |
| `NASBrowserView.swift` | Vue | Navigateur de partages NAS : login, liste des shares, montage SMB, navigation dans les dossiers montés. Sans partage ouvert, rien à côté de la liste (pas de colonne vide). |
| `ShareListView.swift` | Vue | Liste des partages SMB d'un NAS avec pastille monté (verte) / non monté (rond vide, ligne atténuée) ; un clic monte le partage, un glissement classe la ligne (`ShareOrder`, ordre mémorisé par NAS dans `nasShares.order.<hôte>`, nouveaux partages à la fin). |
| `AllAppsView.swift` | Vue | Affichage de toutes les applications installées (grille). |
| `ShortcutBar.swift` | Vue | Barre supérieure : navigation avant/arrière, **champ de recherche globale Spotlight** (`SpotlightSearchField`), raccourcis d'apps, tri. |
| `NASSession.swift` | Service | Gestion de la connexion SMB : états (idle/loading/needsLogin/ready/error), liste des partages via `smbutil`, montage via `NetFSMountURLSync` sans dialogue (credentials passés en paramètres séparés). |
| `NASHostIdentity.swift` | Utilitaire | Normalisation des noms et alias Bonjour ; résolution DNS en arrière-plan, dans la famille IPv4/IPv6 de l’adresse cible. |
| `SMBMountInventory.swift` | Utilitaire | Lecture de la table des montages SMB (`getmntinfo_r_np`) ; identification par serveur, partage et compte, y compris les points de montage suffixés. |
| `NASCredentialStore.swift` | Service | Stockage des credentials NAS chiffrés (AES-256-GCM) via `EncryptedCredentialStore`, dans `~/Library/Application Support/MiniFinder/credentials.dat` — plus le Keychain, qui provoquait des prompts ACL à chaque rebuild (voir décision 4). Mapping host→nasName en UserDefaults (non sensible). Migration auto des anciennes entrées UserDefaults au premier `load`. |
| `NetworkDiscovery.swift` | Service | Découverte des NAS sur le réseau local via `NetServiceBrowser` (Bonjour `_smb._tcp.`). Résolution DNS/IP via `getaddrinfo`. |
| `FileTransferEngine.swift` | Service | Transfert de fichiers (copie/déplacement) avec progression et **annulation** (`TransferToken`). Calcul de la taille totale, copie par buffer, vitesse en B/s. Thread background. |
| `FileClipboard.swift` | Service | Presse-papiers de fichiers : copier/couper/coller des URLs avec mode (copy/cut). |
| `NavigationHistory.swift` | Service | Historique avant/arrière de navigation. Gestion des états `canBack`/`canForward`. |
| `NavNotifications.swift` | Utilitaire | Noms de notifications (`Notification.Name`) pour la communication entre vues (navigation, état). |
| `PosterService.swift` | Service | Posters vidéo (QuickLook + AVFoundation) **et fiche média TMDB enrichie** (synopsis, note, genres, casting → `TMDBMediaInfo`). `TMDBPosterService` (actor) : recherche + détail + crédits, cache mémoire. |
| `FolderIconStore.swift` | Service | Icônes personnalisées pour les dossiers de la sidebar. Persistance UserDefaults. |
| `SortStore.swift` | Service | Préférences de tri globales (nom/taille/date, ascendant/descendant, dossiers en premier) partagées par toutes les colonnes. Persistance UserDefaults. |
| `SidebarDropReceiver.swift` | Vue | Drop target pour ajouter des dossiers personnalisés à la sidebar via drag & drop. |
| `Theme.swift` | Service | `ThemeStore` (`ObservableObject`) : couleurs de fond, texte, séparateurs. Configurable par l'utilisateur. |
| `URLExtensions.swift` | Utilitaire | Extensions `URL` (normalisation, `isApplication`, `isVideoFile`) + `TimeMachineBackups` + utilitaires testables : `ArchivePathSafety` (anti Zip-Slip), `FileNaming`, `DiskUsage`, `FolderComparator`, `MediaRenamer`. |
| `SpotlightSearch.swift` | Vue + Service | Recherche globale `mdfind` sur tout le Mac : `SpotlightSearchStore` (debounce, annulation), `SpotlightSearchField` (barre d'outils), `SearchResultsView` (résultats à plat). |
| `MediaRenameView.swift` | Vue | Renommage média intelligent via TMDB → `Titre (Année).ext` (films) ou `Titre (Année) - S01E01.ext` (séries : saison/épisode préservés via `MediaRenamer.episodeTag`), avec aperçu et confirmation. |
| `DiskUsageView.swift` | Vue | Analyse d'espace disque : enfants triés par taille, barres proportionnelles, navigation par niveau. |
| `FolderCompareView.swift` | Vue | Comparaison récursive de deux dossiers : manquants / en trop / différents (par taille). |
| `MiniFinderTests/` | Tests | Tests unitaires des fonctions pures (parsing, tri, couleurs, sécurité d'extraction, nommage, comparaison). |

---

## Flux de données

### 1. Navigation locale (ColumnBrowser)

```
ContentView (mode: .filesystem)
  └─ ColumnBrowserView(rootURL:)
        └─ columns: [BrowserColumn]  ← pile dynamique
              │
              ├─ .directory(url) → ColumnTableView(url:)
              │     ├─ NSTableView (FileManager.contentsOfDirectory)
              │     └─ dossier série/film → fiche dessous (MediaFolderLayout + MediaFolderCard),
              │           saisons dépliées dans la colonne, bouton « Ranger par saison »
              │           ├─ Clic fichier → ajoute .preview(url)
              │           └─ Clic dossier → ajoute .directory(url)
              │
              └─ .preview(url) → QuickLook preview / poster vidéo
```

### 2. Découverte et montage NAS

```
SidebarView
  └─ NetworkDiscovery (NetServiceBrowser, _smb._tcp.)
        → DiscoveredNAS[]: name, hostName, ipAddress
              │
              ▼ (clic sur un NAS)
ContentView (mode: .nasShares(host:))
  └─ NASBrowserView(host:)
        └─ NASSession.load()
              ├─ NASCredentialStore.load(nasName:)  ← fichier chiffré
              │     ├─ credentials trouvés → smbutil view -f -N
              │     │     → [MountedShare]: nom + monté?
              │     └─ credentials absents → needsLogin
              │
              └─ Montage : NetFSMountURLSync (sans dialogue)
                    └─ share.mountURL = /Volumes/share
                          → ColumnBrowserView(rootURL: mountURL)
```

### 3. Transfert de fichiers

```
Copier (⌘C) / Couper (⌘X)
  └─ FileClipboard.copy/cut(urls:)
        │
Coller (⌘V)
  └─ FileTransferEngine.transfer(items:, mode:, into: targetDir)
        ├─ totalSize = récursif FileManager
        ├─ Thread background : copie buffer par buffer
        │     └─ FileTransferProgress.update(fraction:, bytesPerSecond:)
        └─ mode == .cut → supprime les originaux après copie
```

---

## Décisions techniques importantes

**1. Navigation en colonnes dynamiques**
`ColumnBrowserView` maintient une pile `[BrowserColumn]` qui s'agrandit à chaque navigation. Chaque colonne est soit `.directory(URL)` soit `.preview(URL)`. L'historique avant/arrière est géré par `forwardStack`.

**2. `NSTableView` wrappé dans `NSViewRepresentable`**
`ColumnTableView` utilise `NSTableView` (AppKit) plutôt qu'une `List` SwiftUI pour les performances avec des milliers de fichiers et le support natif du drag & drop, du tri par colonne et du menu contextuel. La largeur de colonne est calculée sur le contenu (`reportPreferredWidth`) tant que l'utilisateur n'a pas fixée la sienne : une poignée invisible à cheval sur le bord droit de chaque colonne et l'espace suivant (mise à l'échelle du curseur ↔) permet de la fixer ; ces largeurs manuelles sont persistées par dossier dans UserDefaults (`manualColumnWidths`).

**3. Montage SMB via `NetFSMountURLSync`**
`NASSession` monte sans interface, identifiants passés en paramètres séparés (ni dialogue système, ni mot de passe dans une ligne de commande).

**4. Credentials dans un fichier chiffré local**
`NASCredentialStore` + `EncryptedCredentialStore` : stockage chiffré AES-256-GCM dans `~/Library/Application Support/MiniFinder/credentials.dat` (clé dérivée du contexte machine + compte, mode 600). Relevant le Keychain macOS pour cause de prompts ACL à chaque rebuild Xcode (signature du binaire change → ACL invalidé). Mapping host→nasName en UserDefaults (non sensible). Les credentials ne sont écrits qu'**après** un login réussi ; un fichier illisible (corrompu, changement d'environnement) est archivé en `.corrupt-*` au lieu d'être écrasé (les 3 sauvegardes les plus récentes sont conservées, les plus anciennes purgées). Migration automatique depuis l'ancien format UserDefaults au premier `load`.

**4b. Credential TMDB dans le Keychain**
Idem pour `TMDBSettings` dans `PosterService.swift` : clé/token TMDB stocké via `KeychainSecret` (helper local, même pattern `kSecClassGenericPassword` + `kSecUseDataProtectionKeychain`). Service `MiniFinder`, account `tmdb.credential`. Migration auto depuis l'ancien `UserDefaults` key `tmdb.credential`. La vue `PosterSettingsView` n'utilise plus `@AppStorage` — elle binde un `@State` synchronisé avec `TMDBSettings.credential` (lui-même Keychain-backed) via `.onChange`.

**5. Découverte Bonjour (`_smb._tcp.`)**
`NetworkDiscovery` utilise `NetServiceBrowser` pour découvrir les NAS sur le réseau local. La résolution IP passe par `getaddrinfo` (résolution mDNS `.local` incluse).

**6. Transfert fichier avec progression et sémantique Finder**
`FileTransferEngine` calcule la taille totale récursivement, puis copie par buffer sur un thread background. La vitesse est lissée exponentiellement. Au drag & drop, le mode copie/déplacement suit les conventions macOS : ⌥ = copie, ⌘ = déplacement, sinon déplacement sur le même volume et copie vers un autre volume. Les liens symboliques sont recréés tels quels (seuls les répertoires parents sont résolus). Les fichiers cachés sont copiés/comptés pour que le mode « couper » ne perde rien. Chaque destination finalisée est remontée via `DestinationRecorder` pour alimenter `UndoStore` : ⌘Z annule déplacements, copies, renommages et mises à la corbeille ; ⌘⇧Z (et le menu contextuel « Annuler/Rétablir », dont le label reprend la dernière opération) rejoue l'opération annulée. Les archives extraites et les suppressions définitives restent irréversibles. Les extractions d'archives affichent une progression réelle (entrées extraites / total, issue de `listArchiveEntries` ; indéterminée pour gz/bz2/xz). `SleepBlocker` (compteur imbriqué, ProcessInfo.beginActivity) empêche la veille du Mac pendant un transfert, une extraction, une duplication ou une compression. Les opérations lourdes passent par `TransferQueue` (file FIFO, une seule à la fois, Pause/Reprendre via `TransferToken` réécrit — arrêt propre entre deux blocs du fichier courant), et le panneau de progression affiche la file d'attente retirable ainsi que « Temps restant » en permanence (`FileTransferProgress.remainingSeconds` : octets restants / vitesse, sinon extrapolation du temps écoulé pour l'extraction ; « — » sans pourcentage, donc en compression). Avant un collage/dépôt, `planTransfer` détecte les homonymes dans la cible et ouvre une feuille de conflit « Remplacer / Ignorer / Garder les 2 » (+ « Appliquer à tous les conflits », tailles/dates/récence) ; sans conflit, l'uniquification silencieuse historique est conservée.

**7. Thème configurable**
`ThemeStore` (`ObservableObject`) injecté via `.environmentObject`. Couleurs de fond par index de colonne, texte sidebar, séparateurs. Persistance `@AppStorage`.

**8. Sidebar persistée**
Les raccourcis personnalisés, l'ordre des éléments, les éléments masqués et les icônes personnalisées sont tous persistés dans `@AppStorage` (JSON strings dans UserDefaults).

**9. Liste des partages via `smbutil`**
`NASSession` exécute `smbutil view -f -N //user:pass@host` pour valider le compte et lister les partages SMB disponibles. Une session macOS déjà ouverte peut être réutilisée sans secret avec `smbutil view -N //user@host`. Les montages existants sont identifiés via `SMBMountInventory`, par serveur, partage et compte. Un refus d’authentification ouvre le login ; une erreur réseau ou une liste vide affiche une erreur avec « Réessayer », sans effacer les identifiants.

**10. Sauvegardes Time Machine (`TimeMachineBackups`, dans `URLExtensions.swift`)**
Sur un disque Time Machine APFS, les sauvegardes sont des instantanés, pas des dossiers de la racine (`.previous` y porte le drapeau `hidden`, `backup_manifest.plist` reste seul visible). À la racine d'un tel disque (`/Volumes/X` avec manifeste), `ColumnTableView` affiche la liste de `tmutil listbackups -d`. macOS ne monte qu'une partie des instantanés sous `/Volumes/.timemachine` (racine, non inscriptible, avec des dossiers vides d'anciens instantanés) : les autres sont montés par `mount_apfs -o ro,nobrowse -s com.apple.TimeMachine.<nom> <device>` dans `~/Library/Caches/MiniFinder/TimeMachine/<nom>`, sans droits admin. Toujours en lecture seule. Le montage reste actif jusqu'au redémarrage ou à l'éjection, et les dossiers `.backup` n'ouvrent jamais de fiche média.

**11. Cartes flottantes**
`floatingCard` (`Theme.swift`) détache du fond la barre du haut, la barre du bas, la sidebar et son pied (« Taille des icônes », 26 pt comme la barre du bas), la liste des partages NAS et chaque colonne : rayon 10, reflet haut, liseré, ombre, 14 pt d'écart. Chaque colonne porte un titre (`displayName`) au-dessus du filtre.

**12. Dernière colonne toujours visible**
La largeur de la fenêtre à deux panneaux est pilotée par `BrowserWindowSizingView` (`ContentView`). **Chaque panneau prend la largeur de son contenu** (`desiredWidth(contentWidth:mode:)`) : le gauche via `frozenLeft` (resynchronisé à chaque changement de son contenu, ou fixé en glissant la séparation), le droit prend le reste. À l'ouverture (lancement, nouveau dossier racine, mode, partage NAS : `widthGeneration`), la fenêtre est calée sur ce besoin en restant à l'écran (`targetFrame`, plancher 1280 pt, plafond l'écran). 0,9 s après la dernière mesure (`scheduleFreeze`), on passe en mode navigation : **seul le bord droit bouge** (`growsRightOnly` → `rightwardFrame`). Il suit le contenu dans les deux sens : ouvrir une colonne l'agrandit jusqu'au bord de l'écran, revenir en arrière le resserre jusqu'au minimum, sans vide laissé. Le bord gauche de la fenêtre ne bouge jamais. Un changement dans le panneau gauche décale le panneau droit, jamais l'inverse. `fitWindow` (élargissement seul) n'agit que hors panneaux (`allowsWindowResize`). Mode NAS sans partage ouvert : rien n'est réservé à côté de la liste des partages (`BrowserPaneState.showsFiles`, `leftShowsFiles`/`rightShowsFiles` de `BrowserPaneLayout`, largeur de contenu 0) ; dès qu'un partage est ouvert, la colonne minimale est de nouveau garantie (le séparateur ne peut pas la masquer). Piège : le publieur de la recherche émet avant le changement de `query`, d'où `resetContentWidth(searchActive:)`. Rien ne bouge en plein écran. Pourquoi : avant, la séparation était répartie à proportion et la fenêtre se recentrait ; au clic sur un épisode, la colonne de la série glissait deux fois (le panneau voisin rétrécissait, puis la fenêtre s'élargissait en se décalant vers la gauche). Avec un partage figé, revenir en arrière laissait un grand vide à droite. Pourquoi : avant, fenêtre et séparation suivaient chaque colonne ouverte ; au clic sur un épisode, la colonne de la série glissait deux fois (le panneau voisin rétrécissait, puis la fenêtre s'élargissait en se décalant vers la gauche). Une fois l'écran rempli, l'aperçu prend la place restante (`previewWidth` : 340 pt minimum, 520 pt maximum, 340 pt pour une app) et `revealLastColumn` défile jusqu'au bout des colonnes, marge droite comprise. Piège : la largeur hors navigateur (`windowChromeWidth`) n'est mesurée que quand la mise en page est stable, sinon plusieurs changements rapprochés élargiraient la fenêtre plusieurs fois.

**13. Pas de tressautement au changement de dossier**
La largeur automatique d'une colonne n'est connue qu'après le listing (`onPreferredWidth`). Avant, la colonne s'affichait vide à 260 pt puis sautait à sa largeur, et la fenêtre se redimensionnait deux fois (réserve, puis largeur finale). Règle : `measuredWidths` (par chemin, en mémoire) garde la largeur mesurée de chaque dossier. Tant qu'un dossier n'est ni mesuré ni réglé à la main, sa colonne est invisible (`opacity 0`) et occupe la largeur de la colonne qu'elle remplace (`columnWidths[index]` conservé pour l'index suivant dans `truncateAfter`), et ni `reportContentWidth` ni `fitWindowAndReveal` ne partent sur le changement de colonnes : ils partent une seule fois, à l'arrivée de la mesure (`onChange(of: measuredWidths)`). Un dossier déjà visité s'affiche directement à sa largeur. À ne pas défaire : ne pas remettre `reportContentWidth()` sans condition dans `onChange(of: columns)`, ni rebrancher le calage sur `columnWidths`.

**14. Fiche d'un dossier série / film sous ses fichiers**
Un dossier de série ou de film (`SeasonFolders.isMediaFolder` : d'après son **contenu direct**, pas son nom — dossiers de saison, épisodes « S01E02 » en vrac, ou 1 à 2 vidéos ; un conteneur comme « Series-2021 » ou « Films-4K » n'en est pas un) n'ouvre plus de colonne d'aperçu : sa fiche (affiche, note, année, genres, résumé, distribution, dates) s'affiche dans la même colonne, **posée en bas** (l'espace libre reste entre les fichiers en haut et la fiche ; `frame(alignment: .bottom)`, le trait de séparation suit la fiche) (`MediaFolderLayout` + `MediaFolderCard`, dans `ColumnBrowserView.swift`). Les dossiers concernés sont mémorisés par chemin dans `mediaFolders`, remplis par la sonde d'ouverture (`.directoryWithPreview`) ou, pour une chaîne restaurée, par `detectMediaFolder` (jamais pour la racine du panneau : « Films-4K » a un nom « média »). Règle de hauteur : la liste prend la hauteur réelle de ses lignes (`onContentHeight` de `ColumnTableView`, `rect(ofRow:)` + marges) ; la fiche reçoit le reste et `ViewThatFits` choisit la plus complète de ses 4 variantes qui tient (affiche 210 → 165 → 120 → 84 pt, résumé et distribution réduits puis retirés). La liste ne défile qu'en dernier recours, quand même la variante minimale (112 pt) ne laisse pas la place à toutes les lignes. Largeur minimale de la colonne : 400 pt. Cliquer un épisode ou le film ne fait que le sélectionner : pas de colonne d'aperçu, sa fiche est déjà sous la liste (`applyProbeResult`, cas `.previewable` : vidéo d'un dossier de `mediaFolders`) ; double-clic = lecture. Hors dossier de série/film, l'aperçu s'ouvre comme avant. Piège : `MediaFolderLayout` garde la même structure avec ou sans fiche ; un `if/else` autour du contenu recréerait la table AppKit (rechargement, clignotement) à l'arrivée de la hauteur.

**14b. Pas de défilement après un clic, pas d'ascenseur horizontal**
Après un clic dans une colonne (`revealAnchorIndex`), la bande de colonnes ne défile pas tant que tout tient ou que la fenêtre peut encore s'agrandir vers la droite (`windowCanGrowRight`, seulement si la fenêtre est gérée : `pane.growsWindow` ou `allowsWindowResize`) ; elle s'agrandit, puis le calage est relancé (`onChange(of: available)`). Le défilement n'a lieu qu'au bord de l'écran. L'ascenseur horizontal est masqué (`.scrollIndicators(.hidden)`). Au dépliage d'une saison, la largeur auto ne compte que les lignes du dossier de la série (pas les épisodes, tronqués au milieu) et la liste occupe toute la largeur de la colonne (`applyColumnSizing`) : déplier n'élargit ni la colonne ni la fenêtre. À ne pas défaire : remettre un défilement systématique ou un redimensionnement de fenêtre qui suit le contenu fait de nouveau glisser la colonne ouverte.

**14c. Pièges corrigés (tests de scénarios)**
1. L'ancienne détection par le nom (`isMediaDirectory` : année, « films »…) prenait « Series-2021 » pour une série : fausse fiche, et chaque série du conteneur se dépliait au lieu de s'ouvrir. D'où `SeasonFolders.isMediaFolder` (contenu) et le dépliage réservé aux dossiers de saison.
2. Les dossiers dépliés sont repérés par `Coordinator.expansionKey` (`standardizedFileURL.path`) : un même dossier peut s'écrire `/var/…` ou `/private/var/…`, et la comparaison brute ne trouvait pas les épisodes chargés.
Garde-fous : `ColumnScenarioTests` (dans `DualPaneTests.swift`) rejoue dans une fenêtre hors écran les parcours réels — conteneur, série en saisons, dépliage/repli, épisode, retour/avance, série en vrac, film, dossier vide, changement de racine, panneau droit, mode NAS — et vérifie à chaque étape que la colonne s'ouvre, qu'elle est visible (contre-épreuve faite : une colonne forcée invisible fait échouer le test), qu'aucun vide ne reste et que la colonne cliquée ne glisse pas.

**15. Sélection d'une colonne : rafraîchir le Binding du Coordinator**
Un `Binding` SwiftUI fige sa valeur à la mise à jour de la vue qui le reçoit. Le Coordinator de `ColumnTableView` gardait celui de `makeCoordinator` : il rendait toujours la sélection d'origine (celle restaurée au lancement) et `synchronizeSelectionFromBinding` resurlignait cette ancienne ligne à chaque mise à jour, alors que la colonne de droite montrait la nouvelle série. Règle : `updateNSView` appelle `refreshSelectionBinding($selection)` avant toute synchronisation. À ne pas retirer.

**16. Saisons : dépliées dans la colonne de la série, rangement sur demande**
Dans un dossier média, un clic sur un dossier de saison (`SeasonFolders.isSeasonFolder` : « Saison 01 », « Season 2 », « S03 » ; tout autre sous-dossier s'ouvre en colonne) le déplie sous sa ligne, dans la même colonne, au lieu d'ouvrir une colonne (`expandsSubfolders` de `ColumnTableView` : `singleClick` → `toggleExpansion`, contenus dans `childrenByFolder`, épisodes décalés et flèche `chevron.right/down` dans la cellule). La sélection d'une saison n'appelle pas `onOpen` ; un épisode ne fait que se sélectionner (pas de colonne d'aperçu). Un dossier « Saison XX » n'a jamais de fiche (`SeasonFolders.isSeasonFolder` exclu de la sonde et de `detectMediaFolder`). Rangement : la fiche affiche « Ranger par saison (N saisons) » seulement si au moins 2 saisons existent (vidéos en vrac + dossiers de saison) avec au moins une vidéo en vrac (`SeasonFolders.plan`, dans `URLExtensions.swift`). Saison lue dans le nom (`MediaRenamer.episodeTag` : `S01E02`, `1x02`) ; les sous-titres et fichiers portant un numéro d'épisode suivent. Confirmation `NSAlert`, création des dossiers « Saison %02d » manquants (un dossier « Season 1 » existant est réutilisé), déplacements sans jamais écraser (un fichier déjà présent reste en vrac et est signalé), une seule `UndoOperation` `.move` (⌘Z remet les fichiers ; les dossiers créés restent, vides). Rien n'est supprimé.

---

## Logique métier clé

**Pile de colonnes**
Le clic sur un dossier ajoute `.directory(url)` à la pile et vide `forwardStack`. Le clic "retour" dépile et pousse dans `forwardStack`. Le clic "avance" fait l'inverse. `selectedByColumn[index]` mémorise la sélection de chaque colonne.

**Montage SMB**
1. `NASCredentialStore.load(nasName:)` → credentials du fichier chiffré
2. `smbutil view -f -N //user:pass@host` → validation du compte et liste des partages (ou réutilisation d’une session macOS existante avec `view -N`)
3. `NetFSMountURLSync` → montage sous `/Volumes/share`
4. `MountedShare.mountURL` pointe vers le point de montage
5. Vérification du montage SMB réel via `SMBMountInventory`, y compris si macOS a suffixé son chemin sous `/Volumes`

**Transfert avec unicité**
`uniqueDestination(url:)` ajoute un suffixe numéroté si le fichier de destination existe déjà (ex: `fichier (2).txt`).

**Posters vidéo**
`PosterService` utilise `QLThumbnailGenerator` puis `AVAssetImageGenerator` en fallback pour extraire une frame vidéo. Cache mémoire par chemin de fichier.

**Découverte NAS**
`NetworkDiscovery` browse `_smb._tcp.` en continu. Chaque service découvert est résolu en IP. Les doublons sont éliminés par nom. La résolution passe par `getaddrinfo` qui gère le mDNS `.local`.

**Lot 5 — Renommage en lot, recherches sauvegardées et étagère**
`BatchRenameView` propose quatre transformations génériques avec aperçu direct, détection des doublons et une seule `UndoOperation` de type `rename`; `MediaRenameView` reste dédié au renommage TMDB. `SavedSearchStore` persiste des critères nom/extension/date en JSON dans `UserDefaults`; la colonne active les applique sans indexer le contenu. `ShelfStore` persiste uniquement les chemins des références déposées dans l'étagère; « Copier ici » repasse par `planTransfer` et `TransferQueue`, donc conflits, progression, anti-veille et undo restent identiques aux transferts normaux.

**Sidebar : sections réordonnables et volumes visibles**
Les sections Favoris, Raccourcis et Volumes ont un ordre persistant (`sidebar.sectionOrder`) modifiable par glisser-déposer de leur en-tête. Les volumes actuellement montés sont affichés systématiquement; le sélecteur « Gérer… » n'est plus présenté. Les icônes des favoris utilisent une taille fixe réduite de 18 px.

**Corrections visuelles**
La barre haute « Mes favoris » utilise des boutons d'application de 36 × 36 px. Les volumes SMB identifiés par `SMBMountInventory` sont exclus de la section Volumes : seuls les volumes locaux y apparaissent; les partages NAS restent accessibles via la section NAS.

**Tri étendu**
`SortStore` gère aussi « Aucun » (ordre naturel), la catégorie d’application, la date de dernière ouverture (Spotlight `kMDItemLastUsedDate`) et la date d’ajout (`addedToDirectoryDate`). Les attributs Spotlight ne sont interrogés que pour les tris qui en ont besoin.

**Montages Time Machine (cycle de vie)**
`TimeMachineBackups` ne monte plus les instantanés lors du listage : `tmutil listbackups` fournit les noms, et un instantané n'est monté (`mount_apfs -o ro,nobrowse`) qu'à l'ouverture réelle de la sauvegarde. Les montages créés par MiniFinder sont suivis dans un registre et démontés sans forcer (`diskutil unmount`) à la sortie de la navigation Time Machine et à la fermeture de l'app. Au lancement, les points de montage résiduels du cache (`~/Library/Caches/MiniFinder/TimeMachine`) sont vérifiés (`statfs` → `com.apple.TimeMachine.*`) puis démontés ; seuls ceux créés par MiniFinder sont concernés. Le volume principal de sauvegarde et les montages d'autres applications ne sont jamais démontés, et aucune sauvegarde n'est supprimée.

**Rafraîchissement des colonnes source**
`FileSystemMutation` identifie les répertoires source et cible ; `applyFileSystemMutation` recharge les colonnes concernées, avec un second passage différé d'une seconde pour les montages SMB dont le cache peut renvoyer brièvement l'état antérieur. Les colonnes devenues invalides (dossier déplacé) sont fermées.

**Sémantique du glisser**
Le glisser interne (marqueur de pasteboard MiniFinder) est un déplacement par défaut, même inter-volumes : le moteur copie, valide, puis retire la source. ⌥ = copie ; glisser externe (Finder) ou source non modifiable = copie.
