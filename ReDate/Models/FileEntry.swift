import Foundation

/// Familles de métadonnées internes gérées par ReDate.
enum MetadataFamily: String, Sendable, CaseIterable {
    case exif = "EXIF"
    case xmp = "XMP"
    case quickTime = "QuickTime"
    case png = "PNG"
}

/// Format déduit de l'extension (filtrage de l'interface). Le format réel est
/// contrôlé par lecture du fichier avant toute écriture interne.
enum MediaFormat: String, Sendable, CaseIterable {
    case jpeg, tiff, png, heic, heif, webp, gif, mp4, mov, m4v, raw, avi, mkv, webm, other

    static let rawExtensions: Set<String> = [
        "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf", "rw2",
        "pef", "srw", "raw", "rwl", "3fr", "erf", "kdc", "mrw", "x3f", "iiq", "mos", "mef"
    ]

    init(url: URL) {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg", "jpe": self = .jpeg
        case "tif", "tiff": self = .tiff
        case "png": self = .png
        case "heic": self = .heic
        case "heif", "hif": self = .heif
        case "webp": self = .webp
        case "gif": self = .gif
        case "mp4": self = .mp4
        case "mov", "qt": self = .mov
        case "m4v": self = .m4v
        case "avi": self = .avi
        case "mkv": self = .mkv
        case "webm": self = .webm
        default: self = MediaFormat.rawExtensions.contains(ext) ? .raw : .other
        }
    }

    var label: String {
        switch self {
        case .jpeg: return "Image JPEG"
        case .tiff: return "Image TIFF"
        case .png: return "Image PNG"
        case .heic: return "Image HEIC"
        case .heif: return "Image HEIF"
        case .webp: return "Image WebP"
        case .gif: return "Image GIF"
        case .mp4: return "Vidéo MP4"
        case .mov: return "Vidéo MOV"
        case .m4v: return "Vidéo M4V"
        case .raw: return "Image RAW"
        case .avi: return "Vidéo AVI"
        case .mkv: return "Vidéo MKV"
        case .webm: return "Vidéo WebM"
        case .other: return "Fichier"
        }
    }

    /// Familles internes validées par les tests de recette pour ce format.
    var families: [MetadataFamily] {
        switch self {
        case .jpeg, .tiff, .heic, .heif, .webp: return [.exif, .xmp]
        case .png: return [.exif, .xmp, .png]
        case .gif: return [.xmp]
        case .mp4, .mov, .m4v: return [.quickTime, .xmp]
        case .raw, .avi, .mkv, .webm, .other: return []
        }
    }

    var supportsEmbedded: Bool { !families.isEmpty }

    /// Sur JPEG/TIFF validés, les champs EXIF standard absents peuvent être créés.
    var createsMissingEXIF: Bool { self == .jpeg || self == .tiff }

    /// Valeurs `File:FileType` d'ExifTool acceptées pour ce format.
    var acceptedFileTypes: Set<String> {
        switch self {
        case .jpeg: return ["JPEG"]
        case .tiff: return ["TIFF"]
        case .png: return ["PNG"]
        case .heic, .heif: return ["HEIC", "HEIF"]
        case .webp: return ["WEBP"]
        case .gif: return ["GIF"]
        case .mp4, .mov, .m4v: return ["MP4", "MOV", "M4V"]
        default: return []
        }
    }

    /// Le type réel lu par ExifTool correspond-il à ce format ?
    /// (WebP est décrit, par ex. « Extended WEBP (lossless) ».)
    func matchesFileType(_ type: String) -> Bool {
        if self == .webp { return type.uppercased().contains("WEBP") }
        return acceptedFileTypes.contains(type)
    }

    var finderOnlyReason: String {
        switch self {
        case .raw: return "RAW : Finder uniquement en V1 (formats propriétaires préservés)"
        case .avi, .mkv, .webm: return "\(label) : Finder uniquement (écriture interne non prise en charge pour ce conteneur)"
        default: return "Aucune date interne prise en charge pour ce type : Finder uniquement"
        }
    }

    var isVideo: Bool { [.mp4, .mov, .m4v, .avi, .mkv, .webm].contains(self) }
    var isImage: Bool { [.jpeg, .tiff, .png, .heic, .heif, .webp, .gif, .raw].contains(self) }
}

/// État de lecture des dates internes d'un fichier.
enum EmbeddedReadState: Sendable, Equatable {
    case notApplicable
    case pending
    case read(EmbeddedMetadata)
    case failed(String)
    case engineUnavailable

    var metadata: EmbeddedMetadata? {
        if case .read(let m) = self { return m }
        return nil
    }
}

/// Fichier retenu dans la session.
struct FileEntry: Identifiable, Sendable, Equatable {
    let id: UUID
    let url: URL
    let format: MediaFormat
    var identity: FileIdentity
    var embedded: EmbeddedReadState
    /// Problème bloquant connu avant écriture (lecture seule, verrouillé…).
    var issue: String?

    init(url: URL, identity: FileIdentity, issue: String? = nil) {
        self.id = UUID()
        self.url = url
        self.format = MediaFormat(url: url)
        self.identity = identity
        self.embedded = format.supportsEmbedded ? .pending : .notApplicable
        self.issue = issue
    }

    var name: String { url.lastPathComponent }
    var finderDates: FinderDates { identity.finderDates }
    var snapshot: MetadataSnapshot { MetadataSnapshot(identity: identity, embedded: embedded.metadata) }
}

/// Élément écarté lors de la sélection, avec sa raison.
struct RejectedItem: Identifiable, Sendable, Equatable {
    let id = UUID()
    let url: URL
    let reason: String
    var name: String { url.lastPathComponent }
}
