# Notices tierces — ReDate 1.0.0

## ExifTool 13.68 (embarqué)

- Auteur : Phil Harvey. Copyright 2003-2026, Phil Harvey.
- Licence : « This is free software; you can redistribute it and/or modify it under the same terms as Perl itself (either the Perl Artistic License or GPL). »
- Source : distribution officielle complète `Image-ExifTool-13.68.tar.gz`. L'URL du site exiftool.org renvoyait une erreur 404 ; l'archive a été obtenue sur le miroir officiel SourceForge du projet. Somme SHA-256 vérifiée : `5924f8d1c12f1ac2327eaa0fc59516506d3ae14fdaf5e691b025a0946c2453ef`, conforme à la somme publiée.
- Contenu embarqué, sans modification : le script `exiftool` et le dossier `lib`, dans `ReDate.app/Contents/Resources/ExifTool/`.
- Texte complet de la notice : `ReDate.app/Contents/Resources/ExifTool-README.txt` (copie du `README` de la distribution, sections « LICENSE » et « DISTRIBUTION FILES »).
- Exécution : `/usr/bin/perl` de macOS, via `Foundation.Process`, sans shell et avec la configuration utilisateur désactivée (`-config ""`).

## Outils de développement (non embarqués)

Ces outils servent uniquement à générer le projet, les fixtures de test et les comparaisons de recette. Ils ne sont ni livrés ni requis à l'exécution :
- xcodegen ;
- FFmpeg ;
- graphify.

## Composants Apple

Les frameworks système suivants sont fournis par macOS et ne sont pas redistribués :
- SwiftUI, AppKit, Foundation ;
- ImageIO, AVFoundation, CryptoKit.
