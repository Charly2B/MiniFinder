# MiniFinder

Explorateur de fichiers pour macOS, écrit en SwiftUI : navigation en colonnes, deux panneaux côte à côte, accès direct aux NAS (SMB), renommage en lot et sauvegardes Time Machine.

Projet perso : je crée mes propres applications pour me simplifier la vie.

## Vidéo de présentation

https://github.com/user-attachments/assets/4829a6d3-d25b-4812-a4af-3e9d62515fda

Aussi sur YouTube : https://youtu.be/oE87mwVZvPg et sur Instagram : https://www.instagram.com/reel/DgCXoYQiIac/

## Ce que fait l'app

- **Deux panneaux côte à côte**, chacun avec sa barre latérale, ses colonnes et sa barre d'état ; une poignée règle leur largeur.
- **Navigation en colonnes** : titre et filtre par colonne, chemin cliquable, nombre d'éléments, sélection et espace libre.
- **Barre latérale réordonnable** : raccourcis, favoris, disques, NAS. En haut : apps favorites et recherche dans tout le Mac (Spotlight).
- **Aperçu** du fichier sélectionné. Pour un film ou un épisode : affiche, résumé, note, genres et distribution (base TMDB, clé personnelle à saisir).
- **Fiche des séries et des films** dans la colonne même : fichiers en haut, fiche posée en bas. La fiche se réduit si la liste s'allonge, la liste ne défile qu'en dernier recours. Un clic sur un épisode le sélectionne sans ouvrir de colonne en plus (double-clic = lecture). Série ou film reconnu d'après le contenu du dossier, pas son nom.
- **Saisons** dépliées dans la colonne de la série (clic sur « Saison 01 »), et bouton **Ranger par saison** quand des épisodes de plusieurs saisons sont en vrac : dossiers « Saison XX » créés, épisodes et sous-titres déplacés, ⌘Z annule.
- **Colonnes stables** : chaque panneau prend la largeur de son contenu ; seul le bord droit de la fenêtre bouge (il s'écarte quand une colonne s'ouvre, se resserre au retour en arrière), la colonne ouverte ne glisse plus et aucun vide ne reste.
- **Copie par glisser** d'un panneau à l'autre : progression, vitesse, temps restant, Pause / Reprendre / Stop, file d'attente. Le Mac ne se met pas en veille pendant la copie.
- **Conflits de noms** : Remplacer, Ignorer ou Garder les 2, avec tailles et dates, et « appliquer à tous les conflits ».
- **⌘Z** annule déplacement, copie, renommage et mise à la corbeille, même après relance de l'app (historique de 20 opérations sur 24 h).
- **Clic droit** complet, avec un ordre des commandes personnalisable.
- **Renommer en lot** : remplacer un texte, préfixe / suffixe, séquence numérotée, casse. Aperçu, et doublons signalés.
- **Renommage automatique des vidéos** via TMDB : « Titre (Année).ext », saison et épisode conservés pour les séries.
- **Analyse de l'espace disque** et **comparaison de deux dossiers** (manquants, en trop, différents).
- **NAS** détectés par Bonjour, montage SMB sans fenêtre système, identifiants demandés une seule fois et stockés chiffrés (AES-256-GCM) sur le Mac.
- **Clavier façon Mac** : flèches, espace pour l'aperçu rapide, ⌘C / ⌘X / ⌘V, ⌘D, ⌘⌫, ⌘⇧N, ⌘⇧., ⌘⇧G.
- **Time Machine** : les sauvegardes d'un disque Time Machine sont listées et se parcourent en lecture seule.

## Construire

Ouvrir `MiniFinder.xcodeproj` dans Xcode (macOS 26.2 ou plus récent), schéma **MiniFinder**.

```bash
xcodebuild test -project MiniFinder.xcodeproj -scheme MiniFinder -destination 'platform=macOS'
```

Architecture détaillée : [ARCHITECTURE.md](ARCHITECTURE.md).

## Contact

Une question, une idée ? ditel@wanadoo.fr
