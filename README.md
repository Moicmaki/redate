<div style="font-size: 14px; line-height: 1.6;">

# ReDate

**Utilitaire macOS** pour corriger les dates de fichiers — localement, sans compte et sans réseau.

ReDate modifie la **date de création** et la **date de modification** visibles dans le Finder. Sur demande, elle peut aussi harmoniser les **dates internes** des formats compatibles (EXIF, XMP, QuickTime). Tout le traitement reste sur votre Mac : aucune télémétrie, aucun envoi de métadonnées.

| | |
|---|---|
| **Version** | 1.0.0 |
| **Plateforme** | macOS 14+ · Apple Silicon (arm64) |
| **Interface** | SwiftUI, français · Liquid Glass sur macOS 26, repli système sur 14–15 |
| **Moteur** | ExifTool 13.68 embarqué (`/usr/bin/perl`) |

---

## À quoi ça sert

Quand des photos ou vidéos affichent une mauvaise date dans le Finder (import, copie, fuseau, appareil), ReDate permet de :

1. **Corriger les dates Finder** — création, modification, ou les deux
2. **Optionnellement aligner les métadonnées internes** — pour que les lecteurs photo / vidéo voient la même date
3. **Garder une trace** — sauvegarde des originaux avant écriture interne, restauration des dates Finder pendant la session

---

## Installation depuis les sources

**Prérequis :** macOS 14 ou plus, Mac Apple Silicon, Xcode.

1. Cloner ce dépôt
2. Ouvrir `ReDate.xcodeproj` dans Xcode
3. Schéma **ReDate** · configuration **Debug** · lancer avec ⌘R

Le projet peut être régénéré depuis `project.yml` avec [XcodeGen](https://github.com/yonaskolb/XcodeGen) si vous changez l’organisation des sources.

### Tests

```bash
xcodebuild -project ReDate.xcodeproj -scheme ReDate -configuration Debug \
  -destination 'platform=macOS,arch=arm64' test -only-testing:ReDateTests
```

---

## Utilisation

1. **Sélectionner** — déposez des fichiers ou un dossier, ou utilisez **Choisir des fichiers…** (⌘O) / **Choisir un dossier…** (⇧⌘O). Rien n’est écrit à cette étape.
2. **Vérifier** — chaque fichier affiche son type, ses dates actuelles et sa compatibilité interne. Vous pouvez retirer des éléments ou vider la liste.
3. **Choisir les dates** — cochez création et/ou modification ; une seule date commune ou deux dates distinctes ; **Maintenant** fige l’heure courante. Le fuseau est affiché.
4. **Dates internes (facultatif)** — cochez **Harmoniser également les dates internes**. L’aperçu indique les formats traités, ceux limités au Finder, et les champs ignorés. **Conserver une copie des originaux** est coché par défaut.
5. **Enregistrer** — suivez la progression (arrêt possible), puis le résultat fichier par fichier : afficher dans le Finder, ouvrir les sauvegardes, copier le résumé, restaurer les dates Finder seules, ou terminer.

**Annuler** (ou Échap) avant l’enregistrement ne modifie rien.

---

## Formats pris en charge

| Formats | Dates Finder | Dates internes |
|---|---|---|
| JPEG, JPG, TIFF, TIF | Oui | EXIF et XMP (création des champs EXIF standard s’ils manquent) |
| PNG | Oui | EXIF/XMP existants et `PNG:ModifyDate` si présent |
| HEIC, HEIF, WebP | Oui | EXIF/XMP existants |
| MP4, MOV, M4V | Oui | QuickTime (pistes / médias en UTC), plus Keys/XMP s’ils existent |
| GIF | Oui | XMP existant uniquement ; sinon Finder seul |
| RAW (DNG, CR2, CR3, NEF, ARW…) | Oui | Finder uniquement |
| AVI, MKV, WebM | Oui | Finder uniquement |
| Autres fichiers locaux réguliers | Oui, si le volume le permet | Finder uniquement |

**Écriture interne exclue** (Finder seul possible) : provenance signée C2PA/JUMBF, contenu qui ne correspond pas à l’extension.

**Refusés avec explication :** liens symboliques, alias, liens physiques multiples, paquets (`.app`, photothèques…), fichiers spéciaux, volumes réseau, placeholders iCloud non téléchargés, éléments hors volume lors d’un parcours de dossier.

Limite d’un lot : **1 000 fichiers**.

---

## Sauvegardes et restauration

### Sauvegarde persistante

Activée par défaut pour les écritures internes. Dossier typique :

`~/Documents/ReDate Sauvegardes/ReDate-AAAAMMJJ-HHmmss-<id>/`

Chaque original est copié (vérification SHA-256). Un `manifeste.json` conserve nom, chemins, dates Finder d’origine, empreinte et état. Un autre dossier peut être choisi via **Modifier…**.

### Copie de secours temporaire

Toujours créée pendant une écriture interne, même sans sauvegarde persistante :

`~/Library/Application Support/ReDate/Secours/<id>/`

Elle est retirée après vérification finale.

### Restauration

- **Finder seul, pendant la session** — bouton **Restaurer les dates** sur l’écran de résultat (vérifié ; refusé si le fichier a changé).
- **Dates internes** — récupérer l’original via le dossier de sauvegarde et `manifeste.json`, puis le remettre à la place.
- **Interruption** — au prochain lancement, ReDate signale l’opération inachevée et les copies de secours ; aucune restauration automatique.

Une opération **Finder seule** ne copie jamais le fichier.

---

## Limites

- Testé en réel sur **macOS 26.1** (Apple Silicon). macOS 14 et 15 sont supportés par le code (repli d’interface inclus) mais non validés sur machine.
- Les dates internes exigent `/usr/bin/perl`. S’il est absent, l’option interne est bloquée ; le mode Finder reste disponible.
- Tolérance de vérification : 1 s, ou 2 s sur FAT/exFAT. Une date impossible pour le volume échoue explicitement.
- Écriture interne : espace libre d’au moins **2 × taille du fichier + 16 Mo** (plus si la copie de secours est sur le même volume).
- L’écriture interne change l’empreinte globale, l’inode et le ctime — normal. Pixels et flux audio/vidéo sont vérifiés identiques.
- Ce n’est pas un outil de preuve de provenance : date d’accès, ctime et métadonnées propriétaires hors périmètre ne sont pas modifiés.

---

## Structure du projet

```
ReDate/           Application SwiftUI (modèles, services, vues)
ReDateTests/      Tests unitaires et fixtures
ReDateUITests/    Tests d’interface
ReDate.xcodeproj  Projet Xcode
project.yml       Définition XcodeGen (facultatif)
```

---

## Licences tierces

ExifTool est embarqué sous les termes Perl (Artistic / GPL). Détails : [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

---

## Auteur

**Rajohnson Mihajaniaina**

ReDate 1.0.0 — © 2026 Rajohnson Mihajaniaina. Tous droits réservés.

</div>
