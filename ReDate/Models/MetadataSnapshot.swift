import Foundation
import Darwin

/// Dates Finder (instants absolus).
struct FinderDates: Equatable, Sendable, Codable {
    var creation: Date
    var modification: Date
}

/// Identité et attributs d'un fichier lus sans cache (`lstat`).
struct FileIdentity: Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let modification: Date
    let creation: Date
    let statusChange: Date
    let linkCount: UInt16
    let flags: UInt32
    let mode: UInt16
    let ownerID: UInt32

    var isRegularFile: Bool { (mode & S_IFMT) == S_IFREG }
    var isDirectory: Bool { (mode & S_IFMT) == S_IFDIR }
    var isSymbolicLink: Bool { (mode & S_IFMT) == S_IFLNK }
    var isLocked: Bool { flags & UInt32(UF_IMMUTABLE) != 0 || flags & UInt32(SF_IMMUTABLE) != 0 }
    /// Fichier « dataless » (placeholder cloud non téléchargé).
    var isDataless: Bool { flags & 0x4000_0000 != 0 }
    var finderDates: FinderDates { FinderDates(creation: creation, modification: modification) }

    /// Même fichier et même contenu apparent (taille et date de modification).
    func sameContent(as other: FileIdentity) -> Bool {
        device == other.device && inode == other.inode && size == other.size && modification == other.modification
    }

    static func read(_ url: URL) throws -> FileIdentity {
        var st = stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return lstat(path, &st)
        }
        guard rc == 0 else { throw ReDateError.posix(errno) }
        return FileIdentity(
            device: st.st_dev,
            inode: st.st_ino,
            size: st.st_size,
            modification: Date(timespec: st.st_mtimespec),
            creation: Date(timespec: st.st_birthtimespec),
            statusChange: Date(timespec: st.st_ctimespec),
            linkCount: st.st_nlink,
            flags: st.st_flags,
            mode: st.st_mode,
            ownerID: st.st_uid
        )
    }
}

extension Date {
    init(timespec ts: timespec) {
        self.init(timeIntervalSince1970: TimeInterval(ts.tv_sec) + TimeInterval(ts.tv_nsec) / 1_000_000_000)
    }
}

/// Dates internes lues par ExifTool (uniquement les champs demandés).
struct EmbeddedMetadata: Sendable, Equatable {
    /// Valeur `File:FileType` (format réel détecté).
    var fileType: String?
    /// Champs `Groupe:Nom` → valeur affichée par ExifTool.
    var tags: [String: String]
    /// Provenance signée (C2PA/JUMBF) détectée.
    var provenanceDetected: Bool
    /// Erreur de lecture signalée par ExifTool.
    var readError: String?

    init(fileType: String? = nil, tags: [String: String] = [:], provenanceDetected: Bool = false, readError: String? = nil) {
        self.fileType = fileType
        self.tags = tags
        self.provenanceDetected = provenanceDetected
        self.readError = readError
    }

    /// Champs de date effectivement présents, triés pour l'affichage.
    var dateTags: [(key: String, value: String)] {
        tags.filter { TagCatalog.isDateKey($0.key) }
            .sorted { $0.key < $1.key }
            .map { (key: $0.key, value: $0.value) }
    }
}

/// Photographie d'un fichier à un instant donné.
struct MetadataSnapshot: Sendable, Equatable {
    var identity: FileIdentity
    var embedded: EmbeddedMetadata?
    var finder: FinderDates { identity.finderDates }
}

/// Erreurs explicites de ReDate (messages en français).
enum ReDateError: LocalizedError, Equatable {
    case posix(Int32)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .posix(let code): return ReDateError.describe(posix: code)
        }
    }

    static func describe(posix code: Int32) -> String {
        switch code {
        case ENOENT: return "Fichier introuvable (déplacé ou supprimé)."
        case EACCES, EPERM: return "Permission refusée par macOS."
        case ENOSPC: return "Espace disque insuffisant."
        case EROFS: return "Volume en lecture seule."
        case EBUSY: return "Fichier occupé par un autre processus."
        case EDQUOT: return "Quota disque dépassé."
        default: return "Erreur système \(code) : \(String(cString: strerror(code)))."
        }
    }

    /// Message compréhensible à partir de n'importe quelle erreur.
    static func text(for error: Error) -> String {
        if let e = error as? ReDateError { return e.errorDescription ?? "Erreur inconnue." }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain { return describe(posix: Int32(ns.code)) }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
            return describe(posix: Int32(underlying.code))
        }
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return describe(posix: ENOENT)
            case NSFileWriteNoPermissionError, NSFileReadNoPermissionError: return describe(posix: EACCES)
            case NSFileWriteOutOfSpaceError: return describe(posix: ENOSPC)
            case NSFileWriteVolumeReadOnlyError: return describe(posix: EROFS)
            default: break
            }
        }
        return ns.localizedDescription
    }
}
