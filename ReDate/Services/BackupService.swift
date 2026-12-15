import Foundation
import CryptoKit
import Darwin

/// Dossier de sauvegarde d'une opération : `ReDate-YYYYMMDD-HHmmss-<id>`.
struct BackupSession: Sendable, Equatable {
    let folder: URL
    let manifestURL: URL
}

struct ManifestEntry: Codable, Equatable {
    var name: String
    var originalPath: String
    var backupPath: String
    var originalCreationDate: Date
    var originalModificationDate: Date
    var sha256: String
    var state: String
}

struct BackupManifest: Codable, Equatable {
    var application = "ReDate"
    var version = 1
    var createdAt: Date
    var entries: [ManifestEntry]
}

/// Transaction interne en cours (index local minimal pour la reprise après interruption).
struct PendingTransaction: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let originalPath: String
    let rescuePath: String
    var workDirectoryPath: String?
    let startedAt: Date
    var stage: String
}

/// Sauvegardes persistantes, copies de secours et index de reprise.
final class BackupService: @unchecked Sendable {
    let supportDirectory: URL
    private let lock = NSLock()
    private let fm = FileManager.default

    init(supportDirectory: URL? = nil) {
        if let supportDirectory {
            self.supportDirectory = supportDirectory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.supportDirectory = base.appendingPathComponent("ReDate", isDirectory: true)
        }
    }

    static func defaultBackupRoot() -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents")
        return documents.appendingPathComponent("ReDate Sauvegardes", isDirectory: true)
    }

    var rescueRoot: URL { supportDirectory.appendingPathComponent("Secours", isDirectory: true) }
    var indexURL: URL { supportDirectory.appendingPathComponent("transactions-en-cours.json") }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    // MARK: Sauvegardes persistantes

    /// Crée le dossier de sauvegarde de l'opération ; échoue explicitement s'il n'est pas accessible.
    func createSession(in root: URL, now: Date = Date()) throws -> BackupSession {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        var folder: URL
        repeat {
            let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6).lowercased()
            folder = root.appendingPathComponent("ReDate-\(f.string(from: now))-\(id)", isDirectory: true)
        } while fm.fileExists(atPath: folder.path)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let session = BackupSession(folder: folder, manifestURL: folder.appendingPathComponent("manifeste.json"))
        try writeManifest(BackupManifest(createdAt: now, entries: []), session: session)
        return session
    }

    func readManifest(_ session: BackupSession) throws -> BackupManifest {
        try Self.decoder().decode(BackupManifest.self, from: Data(contentsOf: session.manifestURL))
    }

    private func writeManifest(_ manifest: BackupManifest, session: BackupSession) throws {
        try Self.encoder().encode(manifest).write(to: session.manifestURL, options: .atomic)
    }

    /// Copie vérifiée (SHA-256) de l'original dans la sauvegarde, sans jamais écraser.
    func backup(_ url: URL, finder: FinderDates, session: BackupSession) throws -> (url: URL, sha256: String) {
        lock.lock(); defer { lock.unlock() }
        let destination = uniqueURL(for: url.lastPathComponent, in: session.folder)
        let sha = try verifiedCopy(from: url, to: destination)
        var manifest = try readManifest(session)
        manifest.entries.append(ManifestEntry(name: url.lastPathComponent, originalPath: url.path,
                                              backupPath: destination.path,
                                              originalCreationDate: finder.creation,
                                              originalModificationDate: finder.modification,
                                              sha256: sha, state: "sauvegardé"))
        try writeManifest(manifest, session: session)
        return (destination, sha)
    }

    func updateManifest(_ session: BackupSession, backupPath: String, state: String) {
        lock.lock(); defer { lock.unlock() }
        guard var manifest = try? readManifest(session) else { return }
        for i in manifest.entries.indices where manifest.entries[i].backupPath == backupPath {
            manifest.entries[i].state = state
        }
        try? writeManifest(manifest, session: session)
    }

    func uniqueURL(for name: String, in folder: URL) -> URL {
        var candidate = folder.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            let numbered = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
            candidate = folder.appendingPathComponent(numbered)
            n += 1
        }
        return candidate
    }

    // MARK: Copies de secours (transaction en cours)

    func rescueCopy(_ url: URL, transaction id: UUID) throws -> (url: URL, sha256: String) {
        let folder = rescueRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(url.lastPathComponent)
        return (destination, try verifiedCopy(from: url, to: destination))
    }

    /// Supprime une copie de secours, uniquement si elle se trouve dans le dossier de secours de ReDate.
    func removeRescue(transaction id: UUID) {
        let folder = rescueRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        guard folder.standardizedFileURL.path.hasPrefix(rescueRoot.standardizedFileURL.path + "/") else { return }
        try? fm.removeItem(at: folder)
    }

    /// Copie disque à disque (clonage APFS si possible) avec attributs, puis contrôle SHA-256.
    func verifiedCopy(from source: URL, to destination: URL) throws -> String {
        let flags = copyfile_flags_t(COPYFILE_ACL | COPYFILE_STAT | COPYFILE_XATTR | COPYFILE_DATA | COPYFILE_EXCL)
        let rc = source.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst in
                copyfile(src!, dst!, nil, flags)
            }
        }
        guard rc == 0 else { throw ReDateError.posix(errno) }
        let original = try Self.sha256(of: source)
        let copy = try Self.sha256(of: destination)
        guard original == copy else {
            try? fm.removeItem(at: destination)
            throw ReDateError.message("La copie de sauvegarde ne correspond pas à l'original.")
        }
        return copy
    }

    /// Empreinte SHA-256 calculée par blocs (jamais le fichier entier en mémoire).
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try autoreleasepool { try handle.read(upToCount: 4 << 20) } ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Index de reprise

    func pending() -> [PendingTransaction] {
        lock.lock(); defer { lock.unlock() }
        return loadIndex()
    }

    func register(_ transaction: PendingTransaction) throws {
        lock.lock(); defer { lock.unlock() }
        var list = loadIndex().filter { $0.id != transaction.id }
        list.append(transaction)
        try saveIndex(list)
    }

    func complete(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        let list = loadIndex().filter { $0.id != id }
        try? saveIndex(list)
    }

    func dismiss(_ ids: [UUID]) {
        lock.lock(); defer { lock.unlock() }
        let list = loadIndex().filter { !ids.contains($0.id) }
        try? saveIndex(list)
    }

    private func loadIndex() -> [PendingTransaction] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        return (try? Self.decoder().decode([PendingTransaction].self, from: data)) ?? []
    }

    private func saveIndex(_ list: [PendingTransaction]) throws {
        try fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        if list.isEmpty {
            try? fm.removeItem(at: indexURL)
        } else {
            try Self.encoder().encode(list).write(to: indexURL, options: .atomic)
        }
    }
}
