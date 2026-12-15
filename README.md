# ReDate 1.0.0

ReDate est une application macOS native (SwiftUI, français) qui modifie la **date de création** et la **date de modification** Finder de fichiers sélectionnés. Elle peut aussi, sur demande, harmoniser les **dates internes** compatibles (EXIF, XMP, QuickTime). Tout le traitement est local : pas de réseau, pas de compte, pas de télémétrie.

## Prérequis

- macOS 14 ou ultérieur
- Mac Apple Silicon (arm64)
- Xcode (pour compiler depuis les sources)

ExifTool 13.68 est embarqué dans l’application et exécuté via `/usr/bin/perl` (fourni par macOS). Homebrew n’est pas nécessaire.

## Compiler et lancer

1. Ouvrir `ReDate.xcodeproj` dans Xcode.
2. Sélectionner le schéma **ReDate**, configuration **Debug**.
3. Compiler et lancer (⌘R).

Le projet peut aussi être régénéré depuis `project.yml` avec [XcodeGen](https://github.com/yonaskolb/XcodeGen) si vous modifiez la structure des sources.

### Tests unitaires

```bash
xcodebuild -project ReDate.xcodeproj -scheme ReDate -configuration Debug \
  -destination 'platform=macOS,arch=arm64' test -only-testing:ReDateTests
```

## Utilisation

1. Déposer des fichiers ou un dossier, ou utiliser **Choisir des fichiers…** (⌘O) / **Choisir un dossier…** (⇧⌘O).
2. Vérifier la liste (type, dates actuelles, compatibilité interne).
3. Choisir les dates Finder (création et/ou modification).
4. Optionnel : cocher **Harmoniser également les dates internes** (une copie des originaux est proposée par défaut).
5. **Enregistrer**, puis consulter le résultat par fichier (affichage Finder, sauvegardes, restauration des dates Finder seules, etc.).

## Formats pris en charge

| Formats | Dates Finder | Dates internes (V1) |
|---|---|---|
| JPEG, JPG, TIFF, TIF | Oui | EXIF et XMP |
| PNG | Oui | EXIF/XMP existants et `PNG:ModifyDate` si présent |
| HEIC, HEIF, WebP | Oui | EXIF/XMP existants |
| MP4, MOV, M4V | Oui | QuickTime (+ Keys/XMP s’ils sont présents) |
| GIF | Oui | XMP existant uniquement ; sinon Finder seul |
| RAW (DNG, CR2, CR3, NEF, ARW…) | Oui | Finder uniquement |
| AVI, MKV, WebM | Oui | Finder uniquement |
| Autres fichiers locaux réguliers | Oui, si le volume le permet | Finder uniquement |

Sont refusés avec une explication : liens symboliques, alias, liens physiques multiples, paquets (`.app`, photothèques…), éléments réseau et placeholders iCloud non téléchargés. Un lot est limité à 1 000 fichiers.

## Sauvegardes

- **Sauvegarde persistante** (option interne, cochée par défaut) : `~/Documents/ReDate Sauvegardes/…` avec `manifeste.json`.
- **Copie de secours temporaire** pendant une écriture interne : `~/Library/Application Support/ReDate/Secours/…`.
- Une opération **Finder seule** ne copie jamais le fichier ; les dates d’origine restent restaurables pendant la session.

## Licences tierces

Voir [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) (ExifTool embarqué).
