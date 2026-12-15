import Foundation
import Darwin

struct SelectionOutcome: Sendable {
    var entries: [FileEntry] = []
    var rejected: [RejectedItem] = []
    var duplicateCount = 0
    var limitExceeded = false
}

/// Sélection, exploration contrôlée des dossiers, déduplication et validation.
struct FileSelectionService: Sendable {
    static let maxFiles = 1000

    private struct FileKey: Hashable { let device: Int32; let inode: UInt64 }

    private static let keys: [URLResourceKey] = [
        .isSymbolicLinkKey, .isAliasFileKey, .isDirectoryKey, .isPackageKey, .isRegularFileKey,
        .volumeIsLocalKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .isHiddenKey
    ]

    /// Dossiers générés par ReDate (sauvegardes) ignorés lors de l'exploration.
    static func isReDateGenerated(_ name: String) -> Bool {
        if name.hasPrefix(".ReDate") { return true }
        return name.range(of: #"^ReDate-\d{8}-\d{6}-[0-9A-Za-z]+$"#, options: .regularExpression) != nil
    }

    func expand(_ urls: [URL], existing: [FileEntry] = [], limit: Int = FileSelectionService.maxFiles) -> SelectionOutcome {
        var outcome = SelectionOutcome()
        var seen = Set(existing.map { FileKey(device: $0.identity.device, inode: $0.identity.inode) })
        let existingCount = existing.count

        func add(_ url: URL, values: URLResourceValues?) {
            guard !outcome.limitExceeded else { return }
            let identity: FileIdentity
            do { identity = try FileIdentity.read(url) } catch {
                outcome.rejected.append(RejectedItem(url: url, reason: ReDateError.text(for: error)))
                return
            }
            if identity.isSymbolicLink {
                outcome.rejected.append(RejectedItem(url: url, reason: "Lien symbolique ignoré (non suivi)."))
                return
            }
            guard identity.isRegularFile else {
                outcome.rejected.append(RejectedItem(url: url, reason: "Fichier spécial ignoré."))
                return
            }
            if values?.isAliasFile == true {
                outcome.rejected.append(RejectedItem(url: url, reason: "Alias Finder ignoré (non résolu)."))
                return
            }
            if values?.volumeIsLocal == false {
                outcome.rejected.append(RejectedItem(url: url, reason: "Élément distant (volume réseau) ignoré."))
                return
            }
            let cloudNotDownloaded = values?.isUbiquitousItem == true
                && values?.ubiquitousItemDownloadingStatus != URLUbiquitousItemDownloadingStatus.current
            if cloudNotDownloaded || identity.isDataless {
                outcome.rejected.append(RejectedItem(url: url, reason: "Fichier iCloud non téléchargé : aucun téléchargement automatique."))
                return
            }
            let key = FileKey(device: identity.device, inode: identity.inode)
            guard !seen.contains(key) else {
                outcome.duplicateCount += 1
                return
            }
            seen.insert(key)
            if identity.linkCount > 1 {
                outcome.rejected.append(RejectedItem(url: url, reason: "Plusieurs liens physiques vers ce fichier : exclu par sécurité."))
                return
            }
            guard existingCount + outcome.entries.count < limit else {
                outcome.limitExceeded = true
                return
            }
            var issue: String?
            if identity.isLocked {
                issue = "Fichier verrouillé dans le Finder : ignoré."
            } else if access(url.path, R_OK) != 0 {
                issue = "Lecture non autorisée : ignoré."
            } else if access(url.path, W_OK) != 0 {
                issue = "Fichier en lecture seule ou permission refusée : ignoré."
            }
            outcome.entries.append(FileEntry(url: url, identity: identity, issue: issue))
        }

        func scan(folder: URL, rootDevice: Int32) {
            var errors: [RejectedItem] = []
            guard let enumerator = FileManager.default.enumerator(
                at: folder,
                includingPropertiesForKeys: Self.keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, error in
                    errors.append(RejectedItem(url: url, reason: "Dossier non accessible : \(ReDateError.text(for: error))"))
                    return true
                }
            ) else {
                outcome.rejected.append(RejectedItem(url: folder, reason: "Dossier non accessible."))
                return
            }
            for case let item as URL in enumerator {
                if outcome.limitExceeded { break }
                let values = try? item.resourceValues(forKeys: Set(Self.keys))
                let name = item.lastPathComponent
                if values?.isSymbolicLink == true {
                    outcome.rejected.append(RejectedItem(url: item, reason: "Lien symbolique ignoré (non suivi)."))
                    continue
                }
                if values?.isDirectory == true {
                    if Self.isReDateGenerated(name) {
                        enumerator.skipDescendants()
                    } else if values?.isPackage == true {
                        enumerator.skipDescendants()
                        outcome.rejected.append(RejectedItem(url: item, reason: "Paquet ou bundle ignoré (contenu non parcouru)."))
                    } else if let id = try? FileIdentity.read(item), id.device != rootDevice {
                        enumerator.skipDescendants()
                        outcome.rejected.append(RejectedItem(url: item, reason: "Point de montage d'un autre volume : non exploré."))
                    }
                    continue
                }
                add(item, values: values)
            }
            outcome.rejected.append(contentsOf: errors)
        }

        for raw in urls {
            guard !outcome.limitExceeded else { break }
            guard raw.isFileURL else {
                outcome.rejected.append(RejectedItem(url: raw, reason: "Élément non local ignoré."))
                continue
            }
            let url = raw.standardizedFileURL
            let values = try? url.resourceValues(forKeys: Set(Self.keys))
            guard let identity = try? FileIdentity.read(url) else {
                outcome.rejected.append(RejectedItem(url: url, reason: ReDateError.describe(posix: ENOENT)))
                continue
            }
            if identity.isSymbolicLink {
                outcome.rejected.append(RejectedItem(url: url, reason: "Lien symbolique ignoré (non suivi)."))
            } else if identity.isDirectory {
                if values?.isPackage == true {
                    outcome.rejected.append(RejectedItem(url: url, reason: "Paquet ou bundle ignoré (contenu non parcouru)."))
                } else {
                    scan(folder: url, rootDevice: identity.device)
                }
            } else {
                add(url, values: values)
            }
        }
        return outcome
    }
}
