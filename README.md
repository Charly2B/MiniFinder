# MiniFinder

Explorateur de fichiers pour macOS, écrit en SwiftUI : navigation en colonnes, deux panneaux côte à côte, 5 styles d'interface, fiches des séries et films, accès direct aux NAS (SMB), renommage en lot et sauvegardes Time Machine.

Projet perso : je crée mes propres applications pour me simplifier la vie.

> [!IMPORTANT]
> **Vous avez essayé MiniFinder ? J’aimerais savoir ce que vous en pensez !**
>
> **[Donner mon avis](https://github.com/Charly2B/MiniFinder/issues/new?title=Avis%20sur%20MiniFinder%20%E2%80%94%20)** · Dites-moi ce qui vous plaît, ce qui vous gêne ou ce qui vous manque.
>
> **[Signaler un bug](https://github.com/Charly2B/MiniFinder/issues/new?title=Bug%20%E2%80%94%20)** · Indiquez vos versions de macOS et de MiniFinder, les étapes à suivre et ce qui s’est passé.
>
> **Merci de prendre le temps de me faire part de vos retours ! Ils m’aident à améliorer MiniFinder.**

## Télécharger MiniFinder 1.1

[Dernière version et installateur DMG](https://github.com/Charly2B/MiniFinder/releases/latest) — macOS 26.2 ou ultérieur, Mac à puce Apple.

## Vidéo de présentation

https://github.com/user-attachments/assets/5da81ee4-7ff4-4b98-9a1a-23af34165a1e

Aussi sur YouTube : https://youtu.be/htKH6WkX6-A et sur Instagram : https://www.instagram.com/reel/Dg0GkMOCDX0/

Première version de la vidéo (novembre 2026) : https://youtu.be/oE87mwVZvPg

## Ce que fait l'app

- **Deux panneaux de même largeur**, chacun avec sa barre latérale, ses colonnes et sa barre d'état : l'axe reste toujours au milieu. Un bouton ou **⌥⌘2** masque le second panneau, et la fenêtre se resserre.
- **Navigation en colonnes** : titre et filtre par colonne, chemin cliquable, nombre d'éléments, sélection et espace libre. Les cadres et liaisons ambre montrent le chemin sélectionné dans chaque panneau, jusqu'à la saison et à l'épisode. Une ligne sur deux est légèrement teintée (teinte adaptée au fond).
- **Barre latérale réordonnable** : dossier utilisateur, raccourcis, favoris, disques et NAS. Glisser un dossier sur le titre **Favoris** ou **Raccourcis** l'ajoute à la liste dans les deux panneaux. Boutons d'éjection pour les volumes, images disque et NAS montés. **Apps favorites dans la barre de titre**, sur toute la largeur de la fenêtre, et recherche dans tout le Mac (Spotlight).
- **5 styles d'interface** : Cinémathèque, Salle de projection, Pellicule, Cabinet de noyer, Art déco (textures, bordures et titres propres à chacun, boutons en laiton gravé).
- **Aperçu** du fichier sélectionné. Pour un film ou un épisode : affiche, résumé, note, genres et distribution (base TMDB, clé personnelle à saisir).
- **Infos de l'épisode** dans la fiche : date d'ajout, taille, et résolution lue directement dans le fichier (en-tête des MKV), même sur un NAS.
- **Fiche des séries et des films** dans la colonne même : fichiers en haut, fiche posée en bas. La fiche se réduit si la liste s'allonge, la liste ne défile qu'en dernier recours. Un clic sur un épisode le sélectionne sans ouvrir de colonne en plus (double-clic = lecture). Série ou film reconnu d'après le contenu du dossier, pas son nom.
- **Saisons** dépliées dans la colonne de la série (clic sur « Saison 01 »), et bouton **Ranger par saison** quand des épisodes de plusieurs saisons sont en vrac : dossiers « Saison XX » créés, épisodes et sous-titres déplacés, ⌘Z annule.
- **Colonnes stables** : la fenêtre prend la largeur du contenu ; seul le bord droit bouge (il s'écarte quand une colonne s'ouvre, se resserre au retour en arrière), la colonne ouverte ne glisse plus et aucun vide ne reste.
- **Copie par glisser** d'un panneau à l'autre ou vers un dossier de la barre latérale : progression, vitesse, temps restant, Pause / Reprendre / Stop, file d'attente. Surveillance des dossiers locaux pour afficher les nouveaux fichiers. Le Mac ne se met pas en veille pendant la copie.
- **Conflits de noms** : Remplacer, Ignorer ou Garder les 2, avec tailles et dates, et « appliquer à tous les conflits ».
- **⌘Z** annule déplacement, copie, renommage et mise à la corbeille, même après relance de l'app (historique de 20 opérations sur 24 h).
- **Clic droit** complet, avec un ordre des commandes personnalisable et **Ouvrir avec** pour choisir l'application du fichier.
- **Aller à un chemin** (⌘⇧G) : ouvrir directement un dossier ou retrouver un fichier en saisissant son chemin.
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
