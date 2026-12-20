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
| `ContentView.swift` | Vue racine | Orchestre la mise en page : `FavoritesBar` dans la barre de titre, puis par panneau `ShortcutBar` + `SidebarView` (260px) + zone centrale (`ColumnBrowserView`, `NASBrowserView` ou `AllAppsView`) selon le `BrowserMode`. |
| `SidebarView.swift` | Vue | Barre latérale : dossier utilisateur, favoris et raccourcis personnalisés, volumes montés et NAS découverts. Déposer un dossier sur le titre Favoris ou Raccourcis l'épingle. Icônes au trait, titres encadrés, bandes alternées, ordre configurable, masquage. Persistance `@AppStorage`. |
| `SidebarDropReceiver.swift` | Vue AppKit | Cibles natives de dépôt. Les en-têtes épinglent un dossier ; les lignes de dossiers restent des destinations de copie ou déplacement. |
| `NavigationPathOverlay.swift` | Vue AppKit | Registre indépendant pour chaque panneau. Dessine le cadre ambre des lignes sélectionnées et leurs liaisons, saisons incluses ; suit le défilement et ne capte aucun clic. |
| `SidebarVolumeEjector.swift` | Service | Éjection normale des volumes montés et partages SMB du NAS choisi. Les navigateurs libèrent les montages concernés ; la résolution des hôtes et l'éjection s'effectuent en fond. |
| `ColumnBrowserView.swift` | Vue | Navigation en colonnes style Finder. Pile dynamique de `BrowserColumn` (directory/preview). Historique avant/arrière, renommage, copier/coller, tri. **Barre du bas** (fil d'Ariane + statut + espace disque), **aperçu d'app** (`AppInfoColumnView`), **fiche média TMDB**, garde anti Zip-Slip à l'extraction, annulation des transferts, présentation des sheets (renommage TMDB, analyse disque, comparaison). |
| `AppFont.swift` | Style | Police de l'app : système (`Font.app(size:weight:design:)`, `AppFont.nsFont` pour les listes AppKit). Point unique pour changer la police de toute l'app. |
| `AppStyle.swift` | Style | Styles d'interface choisis dans Thème › Style : Cinémathèque, Salle de projection, Pellicule, Cabinet de noyer, Art déco. Palette (`preset`) + décors : texture des cartes (`StyleTexture` : velours, noyer, perforations), bordures (`StyleBorder` : laiton, filets dorés), titres de colonnes (`StyleColumnTitle` : plaque de laiton + rivets, éventail Art déco, serif), fiche (`StyleFicheBackground` : projecteur, étiquette crème, image de film ; `StylePosterFrame`). |
| `SidebarTree.swift` | Vue | Arbre de dossiers dépliable dans la barre latérale (comme le Finder) : volumes, raccourcis et partages NAS déjà montés. Flèche = déplier / replier ; clic sur le nom = ouverture dans les colonnes. Dossiers seulement, lus en fond ; dépliage mémorisé (`sidebar.expandedFolders`, `SidebarTreeStore`). La fenêtre s'agrandit vers le bas quand un dépliage ne tient plus et rétrécit à la hauteur juste nécessaire au repliage (`SidebarWindowHeightFitter`, actif 10 s après un dépliage, garde anti-boucle). Chaque panneau a son propre dépliage (`sidebarTreeScope` : préfixe « droite| » pour le panneau droit, reconnu par `showsSharedToolbarControls == false` car les deux panneaux sont créés en `.leading`). Mesure sur les lignes réelles de la table AppKit de la barre (`sidebarTable(near:)`), déclenchée aussi par `tree.expanded` : la taille de contenu de la `List` ne baisse jamais au repliage (elle remplit la hauteur visible). |
| `ColumnTableView.swift` | Vue | `NSViewRepresentable` wrappant `NSTableView`. Sélection, drag & drop, double-clic, menu contextuel (Annuler/Rétablir dynamiques), tri. **Navigation clavier** (←/→, espace = Quick Look via `QLPreviewPanel`, type-select, ⌘C/X/V, ⌘D, ⌥⌘V, ⌃⌘N, ⌘⌫, ⌘Z, ⌘⇧Z, ⌘⇧N, ⌘⇧., ⌘⇧G — dossiers à ressort pendant les drags (0,6 s)), cache du texte de détail. |
| `NASBrowserView.swift` | Vue | Navigateur de partages NAS : login, liste des shares, montage SMB, navigation dans les dossiers montés. Sans partage ouvert, rien à côté de la liste (pas de colonne vide). |
| `ShareListView.swift` | Vue | Liste des partages SMB d'un NAS avec pastille monté (verte) / non monté (rond vide, ligne atténuée) ; un clic monte le partage, un glissement classe la ligne (`ShareOrder`, ordre mémorisé par NAS dans `nasShares.order.<hôte>`, nouveaux partages à la fin). |
| `AllAppsView.swift` | Vue | Affichage de toutes les applications installées (grille). |
| `ShortcutBar.swift` | Vue | Barre de chaque panneau : navigation avant/arrière, tri, **champ de recherche globale Spotlight** (`SpotlightSearchField`), bouton du second panneau. `FavoritesBar` : raccourcis d'apps dans la barre de titre. |
| `NASSession.swift` | Service | Gestion de la connexion SMB : états (idle/loading/needsLogin/ready/error), liste des partages via `smbutil`, montage via `NetFSMountURLSync` sans dialogue (credentials passés en paramètres séparés). |
| `NASHostIdentity.swift` | Utilitaire | Normalisation des noms et alias Bonjour ; résolution DNS en arrière-plan, dans la famille IPv4/IPv6 de l’adresse cible. |
| `SMBMountInventory.swift` | Utilitaire | Lecture de la table des montages SMB (`getmntinfo_r_np`) ; identification par serveur, partage et compte, y compris les points de montage suffixés. |
| `NASCredentialStore.swift` | Service | Stockage des credentials NAS chiffrés (AES-256-GCM) via `EncryptedCredentialStore`, dans `~/Library/Application Support/MiniFinder/credentials.dat` — plus le Keychain, qui provoquait des prompts ACL à chaque rebuild (voir décision 4). Mapping host→nasName en UserDefaults (non sensible). Migration auto des anciennes entrées UserDefaults au premier `load`. |
| `NetworkDiscovery.swift` | Service | Découverte des NAS sur le réseau local via `NetServiceBrowser` (Bonjour `_smb._tcp.`). Résolution DNS/IP via `getaddrinfo`. |
| `FileTransferEngine.swift` | Service | Transfert de fichiers (copie/déplacement) avec progression et **annulation** (`TransferToken`). Calcul de la taille totale, copie par buffer, vitesse en B/s. Thread background. |
| `FileClipboard.swift` | Service | Presse-papiers de fichiers : copier/couper/coller des URLs avec mode (copy/cut). |
| `NavigationHistory.swift` | Service | Historique avant/arrière de navigation. Gestion des états `canBack`/`canForward`. |
| `NavNotifications.swift` | Utilitaire | Noms de notifications (`Notification.Name`) pour la communication entre vues (navigation, état). |
| `MatroskaInfo.swift` | Service | Résolution d'un MKV/WebM lue dans l'en-tête EBML (Segment › Tracks › TrackEntry › Video › PixelWidth/Height), sans dépendance. S'arrête au premier `Cluster` ou après 2 Mo. Testé par `MatroskaInfoTests` (dans `MiniFinderTests.swift` : les fichiers de test ne sont pas synchronisés automatiquement, un nouveau fichier n'est pas compilé). |
| `PosterService.swift` | Service | Posters vidéo (QuickLook + AVFoundation) **et fiche média TMDB enrichie** (synopsis, note, genres, casting → `TMDBMediaInfo`). `TMDBPosterService` (actor) : recherche + détail + crédits, cache mémoire. |
| `RowStripes.swift` | Vue | Bandes alternées : `RowStripes` (teinte et dessin AppKit des colonnes) et `stripeRow()` / `stripedRows()` (barre latérale SwiftUI). |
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
Les raccourcis personnalisés, l'ordre des éléments, les éléments masqués sont tous persistés dans `@AppStorage` (JSON strings dans UserDefaults).

**9. Liste des partages via `smbutil`**
`NASSession` exécute `smbutil view -f -N //user:pass@host` pour valider le compte et lister les partages SMB disponibles. Une session macOS déjà ouverte peut être réutilisée sans secret avec `smbutil view -N //user@host`. Les montages existants sont identifiés via `SMBMountInventory`, par serveur, partage et compte. Un refus d’authentification ouvre le login ; une erreur réseau ou une liste vide affiche une erreur avec « Réessayer », sans effacer les identifiants.

**10. Sauvegardes Time Machine (`TimeMachineBackups`, dans `URLExtensions.swift`)**
Sur un disque Time Machine APFS, les sauvegardes sont des instantanés, pas des dossiers de la racine (`.previous` y porte le drapeau `hidden`, `backup_manifest.plist` reste seul visible). À la racine d'un tel disque (`/Volumes/X` avec manifeste), `ColumnTableView` affiche la liste de `tmutil listbackups -d`. macOS ne monte qu'une partie des instantanés sous `/Volumes/.timemachine` (racine, non inscriptible, avec des dossiers vides d'anciens instantanés) : les autres sont montés par `mount_apfs -o ro,nobrowse -s com.apple.TimeMachine.<nom> <device>` dans `~/Library/Caches/MiniFinder/TimeMachine/<nom>`, sans droits admin. Toujours en lecture seule. Le montage reste actif jusqu'au redémarrage ou à l'éjection, et les dossiers `.backup` n'ouvrent jamais de fiche média.

**11. Cartes flottantes**
`floatingCard` (`Theme.swift`) détache du fond la barre du haut, la barre du bas, la sidebar et son pied (« Taille des icônes », 26 pt comme la barre du bas), la liste des partages NAS et chaque colonne : rayon 10, reflet haut, liseré, ombre, 14 pt d'écart. Chaque colonne porte un titre (`displayName`) au-dessus du filtre.

**12. Dernière colonne toujours visible**
La largeur de la fenêtre à deux panneaux est pilotée par `BrowserWindowSizingView` (`ContentView`). **Axe central toujours au milieu** (demande du 09/12/2026) : les deux panneaux ont la même largeur (`widths(in:fraction: 0.5)`), la séparation ne se glisse plus. La fenêtre vaut `2 × max(besoin gauche, besoin droit) + séparation` (`centeredDesiredWidth`, plancher `minimumWindowWidth`) ; le panneau le moins rempli donne l'espace libre à sa dernière colonne. À l'ouverture (lancement, nouveau dossier racine, mode, partage NAS : `widthGeneration`), la fenêtre est calée sur ce besoin en restant à l'écran (`targetFrame`, plancher 1280 pt, plafond l'écran). 0,9 s après la dernière mesure (`scheduleFreeze`), on passe en mode navigation : **seul le bord droit bouge** (`growsRightOnly` → `rightwardFrame`). Il suit le contenu dans les deux sens : ouvrir une colonne l'agrandit jusqu'au bord de l'écran, revenir en arrière le resserre jusqu'au minimum, sans vide laissé. Le bord gauche de la fenêtre ne bouge jamais. Ouvrir une colonne d'un côté élargit les deux moitiés : le panneau droit se décale, les colonnes de gauche ne glissent jamais (calées à gauche). `fitWindow` (élargissement seul) n'agit que hors panneaux (`allowsWindowResize`). Mode NAS sans partage ouvert : rien n'est réservé à côté de la liste des partages (`BrowserPaneState.showsFiles`, `leftShowsFiles`/`rightShowsFiles` de `BrowserPaneLayout`, largeur de contenu 0) ; dès qu'un partage est ouvert, la colonne minimale est de nouveau garantie (le séparateur ne peut pas la masquer). Piège : le publieur de la recherche émet avant le changement de `query`, d'où `resetContentWidth(searchActive:)`. Rien ne bouge en plein écran. Pourquoi : avant, la séparation était répartie à proportion et la fenêtre se recentrait ; au clic sur un épisode, la colonne de la série glissait deux fois (le panneau voisin rétrécissait, puis la fenêtre s'élargissait en se décalant vers la gauche). Avec un partage figé, revenir en arrière laissait un grand vide à droite. **Dernière colonne étirée** : l'espace libre (`ColumnViewportPlan.trailingPadding`) est donné à la dernière colonne (`extra` de `renderedColumn`) au lieu d'un vide à sa droite. Ne pas le remettre en marge droite du `HStack`. **Barre du haut jamais plus large que le panneau** : le champ de recherche (`SpotlightSearchField`) rétrécit de 230 à 150 pt. Fixé à 230 pt, la barre faisait au moins 591 pt alors qu'un panneau seul en fait 562 (`minimumWidth`) : quand une vue SwiftUI dépasse sa fenêtre, `NSHostingView` la centre, d'où tout le panneau décalé de 14,5 pt après le masquage du second panneau (`testHidingAndShowingSecondPaneKeepsLeftPaneAndRestoresRightFolder`). Mesuré : borner la bande de colonnes ou le cadre du panneau ne change rien, la cause est la barre. Tout élément fixe ajouté à la barre doit rester sous ce minimum (ou rétrécir). Quand tout tient, `revealWholeColumns` recale la bande au début. Interdit : remettre une séparation glissable ou une répartition à la largeur du contenu (demande explicite de l'axe centré). Une fois l'écran rempli, l'aperçu prend la place restante (`previewWidth` : 340 pt minimum, 520 pt maximum, 340 pt pour une app) et `revealLastColumn` défile jusqu'au bout des colonnes, marge droite comprise. Piège : la largeur hors navigateur (`windowChromeWidth`) n'est mesurée que quand la mise en page est stable, sinon plusieurs changements rapprochés élargiraient la fenêtre plusieurs fois.

**13. Pas de tressautement au changement de dossier**
La largeur automatique d'une colonne n'est connue qu'après le listing (`onPreferredWidth`). Avant, la colonne s'affichait vide à 260 pt puis sautait à sa largeur, et la fenêtre se redimensionnait deux fois (réserve, puis largeur finale). Règle : `measuredWidths` (par chemin, en mémoire) garde la largeur mesurée de chaque dossier. Tant qu'un dossier n'est ni mesuré ni réglé à la main, sa colonne est invisible (`opacity 0`) et occupe la largeur de la colonne qu'elle remplace (`columnWidths[index]` conservé pour l'index suivant dans `truncateAfter`), et ni `reportContentWidth` ni `fitWindowAndReveal` ne partent sur le changement de colonnes : ils partent une seule fois, à l'arrivée de la mesure (`onChange(of: measuredWidths)`). Un dossier déjà visité s'affiche directement à sa largeur. À ne pas défaire : ne pas remettre `reportContentWidth()` sans condition dans `onChange(of: columns)`, ni rebrancher le calage sur `columnWidths`.

**14. Fiche d'un dossier série / film sous ses fichiers**
Un dossier de série ou de film (`SeasonFolders.isMediaFolder` : d'après son **contenu direct**, pas son nom — dossiers de saison, épisodes « S01E02 » en vrac, ou 1 à 2 vidéos ; un conteneur comme « Series-2021 » ou « Films-4K » n'en est pas un) n'ouvre plus de colonne d'aperçu : sa fiche (affiche, note, année, genres, résumé, distribution, dates) s'affiche dans la même colonne, **posée en bas** (fichiers en haut ; **la liste descend jusqu'à la fiche** : l'espace libre sous les fichiers appartient à la liste, pour le clic droit « Coller » et le dépôt de fichiers. La fiche mesure sa variante affichée (`onHeight` → `cardHeight`) et la liste prend tout le reste. Piège : la fiche occupe toute la hauteur proposée, il faut mesurer la variante elle-même, pas son cadre. Test : `testEmptySpaceBelowEpisodesBelongsToTheList`) (`MediaFolderLayout` + `MediaFolderCard`, dans `ColumnBrowserView.swift`). Les dossiers concernés sont mémorisés par chemin dans `mediaFolders`, remplis par la sonde d'ouverture (`.directoryWithPreview`) ou, pour une chaîne restaurée, par `detectMediaFolder` (jamais pour la racine du panneau : « Films-4K » a un nom « média »). Règle de hauteur : la liste prend la hauteur réelle de ses lignes (`onContentHeight` de `ColumnTableView`, `rect(ofRow:)` + marges) ; la fiche reçoit le reste et `ViewThatFits` choisit la plus complète de ses 4 variantes qui tient (affiche 210 → 165 → 120 → 84 pt, résumé et distribution réduits puis retirés). La liste ne défile qu'en dernier recours, quand même la variante minimale (112 pt) ne laisse pas la place à toutes les lignes. Largeur minimale de la colonne : 400 pt. Cliquer un épisode ou le film ne fait que le sélectionner : pas de colonne d'aperçu, sa fiche est déjà sous la liste (`applyProbeResult`, cas `.previewable` : vidéo d'un dossier de `mediaFolders`) ; double-clic = lecture. Hors dossier de série/film, l'aperçu s'ouvre comme avant. Piège : `MediaFolderLayout` garde la même structure avec ou sans fiche ; un `if/else` autour du contenu recréerait la table AppKit (rechargement, clignotement) à l'arrivée de la hauteur.

**14f. Infos de l'épisode choisi dans la fiche (demande du 11/12/2026)**
Sans colonne d'aperçu pour les vidéos d'un dossier média, rien ne montrait leur date d'ajout ni leur taille. Épisode ou film choisi : la fiche affiche ses infos (nom, Ajouté, Taille, Résolution, Modifié) à la place des dates du dossier, dans toutes ses variantes (affiche et résumé rétrécissent). « Ajouté » = `addedToDirectoryDate`, sinon date de création : sur un NAS SMB macOS ne connaît pas la date d'ajout, la création sur le NAS marque l'arrivée du fichier. Résolution : MKV/WebM lus dans leur en-tête EBML (`MatroskaInfo`, AVFoundation ne lit pas ce format ; 2 Mo max, ~0,05 s sur le NAS), sinon AVFoundation, sinon repère du nom (« 2160p », « 4K »). La sélection vient de `selectedByColumn[index]` (`MediaFolderLayout.selected` → `MediaFolderCard.selected`, `itemRows`, `resolution(of:)`). Le dossier lui-même affiche aussi « Ajouté » quand le volume le fournit.

**14g. Bandes alternées, titres encadrés et icônes au trait**
Bandes alternées (demande du 11/12/2026, d'après #212222 / #2B2C2C) : une ligne sur deux voilée de la couleur de texte lisible sur le fond à 5 % (`RowStripes`), donc adaptée à chaque thème ; colonnes de fichiers : `KeyAwareTableView.drawBackground`, bandes prolongées sous la dernière ligne. Barre latérale : chaque section de la `List` est UNE ligne (un VStack), la table AppKit ne voit donc qu'un bloc par section (premier essai raté : une bande par section entière) ; d'où `.stripeRow()` sur chaque entrée et sous-dossier + `.stripedRows()` sur la section, parité repartant sous chaque titre ; NAS (une ligne de liste par NAS) : parité par le rang. Liste des partages d'un NAS (`ShareListView`) : `listRowBackground` une ligne sur deux, traits de séparation retirés, pas de bandes sous la dernière ligne. Titres de section en bandeau encadré pleine largeur, couleur d'accent du style (`framedHeader`, variante « A » choisie). Icônes : pictos SF Symbols au trait d'une seule teinte #9FB4CF (`lineIcon`, `folderSymbol` d'après le nom, `volumeSymbol` d'après le nom sans lecture disque, `Favorite.lineSymbol`, NAS `server.rack`) à la place des icônes colorées / personnalisées, demande explicite : ne pas les remettre. Le menu « Choisir une icône… » a disparu ; `FolderIconStore.swift` (icônes personnalisées, `SmartSidebarIcon`, `FolderIconPicker`) a été retiré du projet, ainsi que `Favorite.systemImage` / `iconColor` / `iconColor2` (choix anciens restés dans UserDefaults, inutilisés).

**14b. Pas de défilement après un clic, pas d'ascenseur horizontal**
Après un clic dans une colonne (`revealAnchorIndex`), la bande de colonnes ne défile pas tant que tout tient ou que la fenêtre peut encore s'agrandir vers la droite (`windowCanGrowRight`, seulement si la fenêtre est gérée : `pane.growsWindow` ou `allowsWindowResize`) ; elle s'agrandit, puis le calage est relancé (`onChange(of: available)`). Le défilement n'a lieu qu'au bord de l'écran. L'ascenseur horizontal est masqué (`.scrollIndicators(.hidden)`). Au dépliage d'une saison, la largeur auto ne compte que les lignes du dossier de la série (pas les épisodes, tronqués au milieu) et la liste occupe toute la largeur de la colonne (`applyColumnSizing`) : déplier n'élargit ni la colonne ni la fenêtre. À ne pas défaire : remettre un défilement systématique ou un redimensionnement de fenêtre qui suit le contenu fait de nouveau glisser la colonne ouverte.

**14c. Pièges corrigés (tests de scénarios)**
1. L'ancienne détection par le nom (`isMediaDirectory` : année, « films »…) prenait « Series-2021 » pour une série : fausse fiche, et chaque série du conteneur se dépliait au lieu de s'ouvrir. D'où `SeasonFolders.isMediaFolder` (contenu) et le dépliage réservé aux dossiers de saison.
2. Les dossiers dépliés sont repérés par `Coordinator.expansionKey` (`standardizedFileURL.path`) : un même dossier peut s'écrire `/var/…` ou `/private/var/…`, et la comparaison brute ne trouvait pas les épisodes chargés.
Garde-fous : `ColumnScenarioTests` (dans `DualPaneTests.swift`) rejoue dans une fenêtre hors écran les parcours réels — conteneur, série en saisons, dépliage/repli, épisode, retour/avance, série en vrac, film, dossier vide, changement de racine, panneau droit, mode NAS — et vérifie à chaque étape que la colonne s'ouvre, qu'elle est visible (contre-épreuve faite : une colonne forcée invisible fait échouer le test), qu'aucun vide ne reste et que la colonne cliquée ne glisse pas.

**14d. Afficher / masquer le second panneau**
Icône seule (`rectangle.split.2x1`) à droite de la recherche dans la barre du haut (`ShortcutBar.secondPaneButton`), raccourci ⌥⌘2 (`ContentView`). État partagé et mémorisé : `@AppStorage(ContentView.showsSecondPaneKey)` (« panes.showsSecond »). Masqué : le panneau droit n'est plus dans la vue, le panneau gauche prend toute la largeur et la fenêtre se cale sur lui (`desiredWidth = leftNeed`, minimum `leftMinimumWidth`, bord gauche fixe). Le panneau gauche garde sa place dans la pile (`if showsSecondPane` autour du séparateur et du panneau droit seulement) : il n'est pas recréé. Réaffiché : le panneau droit revient sur le même dossier (chaîne de navigation mémorisée). Test : `testHidingAndShowingSecondPaneKeepsLeftPaneAndRestoresRightFolder`.

**14e. Favoris dans la barre de titre (demande du 11/12/2026)**
Avant, les favoris étaient dans la barre du panneau gauche et passaient dans » dès que ses colonnes étaient étroites. Ils sont maintenant dans `FavoritesBar` (`ShortcutBar.swift`), en haut de `ContentView`, sur toute la largeur de la fenêtre : la vraie barre de titre est masquée (`.windowStyle(.hiddenTitleBar)`, `MiniFinderApp`), la rangée commence après les boutons de fenêtre (`ContentView.windowButtonsWidth` = 84 pt) et fait `titleBarHeight` = 52 pt. `WindowDragArea` : son fond déplace la fenêtre (`mouseDownCanMoveWindow`) et le double-clic suit le réglage Système (`AppleActionOnDoubleClick`). Il pose aussi une barre d'outils vide (`NSToolbar`, style unifié) qui centre les boutons de fenêtre sur 52 pt, avec un identifiant **unique par fenêtre** et seulement si `fullSizeContentView`. Piège mesuré : un `.toolbar` SwiftUI crée des NSToolbar d'identifiant commun (""), que macOS synchronise entre fenêtres ; redimensionner une fenêtre relançait la mise en page de l'autre, qui se redimensionnait (`testContainerExpandsItsOwnWindowWhenSidebarSizingRaisesTheMinimum`). Les clics des favoris passent sous cette barre (`testFavoritesUnderHiddenTitleBarReceiveMouseClicks`).

**Largeur d'ouverture** : la fenêtre s'ouvre assez large pour tous les favoris (`ContentView.favoritesWidth(count:)` = 84 + 46 (bouton étoile, `FavoritesBar.toggleWidth`) + n × 46 (`FavoritesBar.step`) + 40 (« + ») + 14, appliqué à `desiredWidth`), largeur normale sans favori. Ce n'est pas un minimum : resserrée à la main, `favoritesStrip` n'affiche que ce qui tient et le reste passe dans `overflowMenu` (bouton `chevron.right.2`). Pas de `Spacer` dans la rangée : son espacement de 6 pt, absent de la formule, faisait passer le dernier favori dans ». Interdit : remettre les favoris dans la barre d'un panneau. Le champ de recherche rétrécit de 230 à 150 pt (voir l'axe centré).

**Afficher / masquer les favoris (19/12/2026)** : Bouton étoile à gauche des favoris (et menu Présentation, ⇧⌘B) : affiche / masque les favoris et le « + », mémorisé (`FavoritesBar.showsFavoritesKey`) ; le bouton et la barre restent toujours, sinon plus moyen de les faire revenir ni de place pour les boutons de fenêtre. Masqués : ils ne comptent plus dans la largeur d'ouverture et le dépôt d'apps est coupé (ajout invisible). Test : `testStarButtonHidesAndRestoresFavorites`.

**14f. Styles d'interface et boutons en laiton gravé**
Thème › Style propose 5 styles (`AppStyle`, `ThemeStore.apply(style:)`, clé `theme.style`) ; un simple préréglage de couleurs désactive les décors (`activeStyle` = nil quand `serifTitles` est faux). Boutons de la barre du haut en laiton gravé dans tous les styles (`BrassPlate`, `BrassButtonStyle`, `brassEngraved()` dans `Theme.swift` : dégradé métallique, arête claire, enfoncement à l'appui, version allumée pour le second panneau). Règles :
- Les textures (velours, noyer, pellicule) sont peintes SOUS les listes : le fond AppKit des listes devient alors transparent (`listsDrawBackground`).
- Tout décor posé au-dessus des colonnes est `allowsHitTesting(false)` ; un décor cliquable par-dessus une liste AppKit lui vole ses clics (clic droit « Coller »). Test : `testEveryStyleKeepsColumnsVisibleAndListClickable` rejoue ouverture et clic dans chaque style (variable `MINIFINDER_STYLE_SNAPSHOTS` = dossier où écrire une image de chaque style).
- Pellicule : colonnes en retrait de 18 pt (`columnInset`) pour laisser voir les perforations ; uniquement sur les colonnes de fichiers (`perforates: true`, désactivé par défaut : la couleur de colonne sert aussi au fond de la fenêtre, aux partages NAS et à la recherche).
- Piège rencontré (résolu par le partage 60 / 40, 14g) : la fiche restait sur une variante réduite quand son résumé arrive après la première mesure (la place proposée dépend de sa hauteur précédente). Les tentatives de correction (pile à priorités, superposition, mise en page sur mesure) faisaient toutes poser par SwiftUI un calque au-dessus de la liste, qui interceptait ses clics : non corrigé, ne pas les retenter sans ce test.

**14g. Partage fixe 60 % fichiers / 40 % fiche**
Dans une colonne de série ou de film, la liste a une hauteur fixe de 60 % (`MediaFolderLayout.filesShare`) et défile au-delà ; la fiche reçoit toujours les 40 % du bas et y choisit sa variante (affiche jusqu'à 270 pt). Plus aucune mesure de la fiche : cela règle la fiche bloquée en variante réduite. Le fond des colonnes (`ThemeSurfaceBackground`) n'est pas cliquable. Note de test : `hitTest` dans la fenêtre hors écran signale un calque SwiftUI au-dessus de la liste dans certains styles, alors que le clic droit « Coller » marche dans l'app ; le test par style ne contrôle donc plus ce point.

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
La rangée des favoris (barre de titre) utilise des boutons d'application de 36 × 36 px. Les volumes SMB identifiés par `SMBMountInventory` sont exclus de la section Volumes : seuls les volumes locaux y apparaissent; les partages NAS restent accessibles via la section NAS.

**Tri étendu**
`SortStore` gère aussi « Aucun » (ordre naturel), la catégorie d’application, la date de dernière ouverture (Spotlight `kMDItemLastUsedDate`) et la date d’ajout (`addedToDirectoryDate`). Les attributs Spotlight ne sont interrogés que pour les tris qui en ont besoin.

**Montages Time Machine (cycle de vie)**
`TimeMachineBackups` ne monte plus les instantanés lors du listage : `tmutil listbackups` fournit les noms, et un instantané n'est monté (`mount_apfs -o ro,nobrowse`) qu'à l'ouverture réelle de la sauvegarde. Les montages créés par MiniFinder sont suivis dans un registre et démontés sans forcer (`diskutil unmount`) à la sortie de la navigation Time Machine et à la fermeture de l'app. Au lancement, les points de montage résiduels du cache (`~/Library/Caches/MiniFinder/TimeMachine`) sont vérifiés (`statfs` → `com.apple.TimeMachine.*`) puis démontés ; seuls ceux créés par MiniFinder sont concernés. Le volume principal de sauvegarde et les montages d'autres applications ne sont jamais démontés, et aucune sauvegarde n'est supprimée.

**Rafraîchissement des colonnes source**
`FileSystemMutation` identifie les répertoires source et cible ; `applyFileSystemMutation` recharge les colonnes concernées, avec un second passage différé d'une seconde pour les montages SMB dont le cache peut renvoyer brièvement l'état antérieur. Les colonnes devenues invalides (dossier déplacé) sont fermées.
Surveillance du dossier affiché (`ColumnTableView.updateDirectoryWatch`, `DispatchSource` sur le dossier, rechargement 0,25 s après le dernier événement) : un fichier déposé par une autre app apparaît sans ressortir du dossier, et le compteur « N éléments » suit (notification `.directoryContentsChanged` → `recomputeItemCount`). Active sur tout volume **local**, disques externes de `/Volumes` compris (USB, NVMe), d'après `volumeIsLocal` ; coupée sur les montages réseau (SMB), où le refresh reste manuel. Interdit : revenir à un test sur le chemin « /Volumes » — il excluait aussi les disques USB/NVMe (bug du 12/12/2026 : fichier invisible jusqu'à ressortir du dossier).

**Sémantique du glisser**
Le glisser interne (marqueur de pasteboard MiniFinder) est un déplacement par défaut, même inter-volumes : le moteur copie, valide, puis retire la source. ⌥ = copie ; glisser externe (Finder) ou source non modifiable = copie.

### Teinte fixe, sans verre (migration `theme.designVersion` 6)

Demande du 09/12/2026 : garder la teinte gris-bleu de la fenêtre inactive (#456169) même au premier plan. Cause : « Fond Glass » (`glassEffect`) laisse passer le fond d'écran en couleurs vives quand la fenêtre est active, et devient gris neutre quand elle ne l'est pas. `ThemeStore.init` (version 6) coupe le verre et met #456169 sur barre d'outils, sidebar, en-tête NAS et colonnes, une seule fois. Mesuré : même couleur active et inactive (#4B6068). Interdit : remettre le verre par défaut. Piège : `defaults write tt.MiniFinder …` depuis le shell n'atteint pas les réglages lus par l'app (vue séparée sur ce macOS) ; passer par l'app (migration ou réglages Thème). Le sélecteur de couleur (NSColorPanel) se masque quand l'app n'est pas active : inutilisable en arrière-plan.

### Police : Avenir Next essayé (09/12/2026), retour au système (15/12/2026)
Retour à la police système partout à la demande de l'utilisateur (15/12/2026) ; `AppFont` est gardé comme point unique. Paragraphe ci-dessous = historique de l'essai.

Choix de l'utilisateur (maquette B) : Avenir Next UltraLight pour tout le texte (barre du haut, sidebar, listes, fiche, barres du bas, feuilles), titres de colonnes Art déco gardés en Didot (`StyleColumnTitle`). Règle : toujours `.font(.app(size:…))`, jamais `.system(size:…)` ; la police par défaut de la fenêtre est posée dans `MiniFinderApp` (`.font(.app(size: 13))`). Listes AppKit : `tf.font = AppFont.nsFont(size: 13)` et la mesure des largeurs (`measureText`) utilise la même police, sinon les colonnes seraient mal dimensionnées. Titre de fiche Art déco : Avenir Next (`ficheTitleFont`). Le choix « Système » de la police de la sidebar reste la police système.
