import Foundation

/// Écriture explicite d'un champ interne.
struct TagWrite: Sendable, Equatable {
    let key: String
    let value: String
    let encoding: TagEncoding
    /// Champ absent avant l'opération (créé, JPEG/TIFF uniquement).
    let added: Bool
    /// Instant attendu (contrôle à la relecture).
    let expected: Date
}

struct EmbeddedPlan: Sendable, Equatable {
    var writes: [TagWrite] = []
    /// Champs non modifiés et raison (affichés avant/après).
    var ignored: [String] = []
    var createsEXIF: Bool { writes.contains { $0.added } }
}

enum PlanOutcome: Sendable, Equatable {
    case write(EmbeddedPlan)
    case notApplicable(reason: String, ignored: [String])

    var plan: EmbeddedPlan? {
        if case .write(let p) = self { return p }
        return nil
    }
}

/// Construit le plan d'écriture d'un fichier selon son type réel et la liste blanche.
enum EmbeddedPlanner {
    /// Plage représentable des dates QuickTime 32 bits (secondes depuis 1904, UTC).
    static let quickTimeRange: ClosedRange<Date> = {
        let start = Date(timeIntervalSince1970: -2_082_844_800) // 1904-01-01T00:00:00Z
        return start...start.addingTimeInterval(TimeInterval(UInt32.max))
    }()

    static func plan(format: MediaFormat, metadata: EmbeddedMetadata?, creation: Date?, modification: Date?,
                     timeZone tz: TimeZone) -> PlanOutcome {
        guard format.supportsEmbedded else { return .notApplicable(reason: format.finderOnlyReason, ignored: []) }
        guard let metadata else {
            return .notApplicable(reason: "Dates internes non lues.", ignored: [])
        }
        if let error = metadata.readError { return .notApplicable(reason: error, ignored: []) }
        guard let type = metadata.fileType, format.matchesFileType(type) else {
            let found = metadata.fileType ?? "inconnu"
            return .notApplicable(reason: "Le contenu réel (\(found)) ne correspond pas à l'extension : Finder uniquement.", ignored: [])
        }
        if metadata.provenanceDetected {
            return .notApplicable(reason: "Provenance signée (C2PA/JUMBF) détectée : écriture interne exclue en V1.", ignored: [])
        }
        var plan = EmbeddedPlan()
        var writtenKeys = Set<String>()
        func add(_ key: String, _ value: String, _ encoding: TagEncoding, added: Bool, expected: Date) {
            guard !writtenKeys.contains(key) else { return }
            writtenKeys.insert(key)
            plan.writes.append(TagWrite(key: key, value: value, encoding: encoding, added: added, expected: expected))
        }
        for spec in TagCatalog.specs where format.families.contains(spec.family) {
            let date: Date?
            switch spec.dateFamily {
            case .creation: date = creation
            case .modification: date = modification
            }
            guard let date else { continue }
            if spec.family == .quickTime && !quickTimeRange.contains(date) {
                plan.ignored.append("\(spec.key) : date hors de la plage QuickTime (1904–2040), non modifié.")
                continue
            }
            var keys = spec.existingKeys(in: metadata.tags)
            var added = false
            if keys.isEmpty {
                if spec.family == .exif && format.createsMissingEXIF {
                    keys = [spec.key]
                    added = true
                } else {
                    plan.ignored.append("\(spec.key) : absent, non créé.")
                    continue
                }
            }
            for key in keys {
                add(key, encode(date, spec.encoding, tz), spec.encoding, added: added, expected: date)
            }
            if let offsetTag = spec.offsetTag, metadata.tags[offsetTag] != nil || format.createsMissingEXIF {
                add(offsetTag, encode(date, .offset, tz), .offset, added: metadata.tags[offsetTag] == nil, expected: date)
            }
            if let subSecTag = spec.subSecTag, metadata.tags[subSecTag] != nil {
                add(subSecTag, "0", .subSecond, added: false, expected: date)
            }
        }
        if plan.writes.isEmpty {
            return .notApplicable(reason: "Aucun champ interne compatible présent dans ce fichier.", ignored: plan.ignored)
        }
        return .write(plan)
    }

    static func encode(_ date: Date, _ encoding: TagEncoding, _ tz: TimeZone) -> String {
        switch encoding {
        case .localWallClock: return DateMath.exifString(date, in: tz)
        case .withOffset: return DateMath.offsetDateString(date, in: tz)
        case .utcWallClock: return DateMath.exifString(date, in: DateMath.utc)
        case .offset: return DateMath.offsetString(for: date, in: tz)
        case .subSecond: return "0"
        }
    }

    /// Vérifie les valeurs relues ; renvoie la liste des écarts (vide si conforme).
    static func verify(_ writes: [TagWrite], readBack tags: [String: String], timeZone tz: TimeZone) -> [String] {
        var problems: [String] = []
        for w in writes {
            guard let value = tags[w.key]?.trimmingCharacters(in: .whitespaces) else {
                problems.append("\(w.key) absent après écriture")
                continue
            }
            let ok: Bool
            switch w.encoding {
            case .localWallClock, .utcWallClock, .offset:
                ok = value == w.value
            case .subSecond:
                ok = Int(value) == 0
            case .withOffset:
                if let read = DateMath.parseExifTool(value, defaultTimeZone: tz) {
                    ok = DateMath.sameInstant(read, w.expected, tolerance: 1)
                } else {
                    ok = false
                }
            }
            if !ok { problems.append("\(w.key) relu « \(value) » au lieu de « \(w.value) »") }
        }
        return problems
    }
}

/// Compare les métadonnées complètes avant/après pour détecter toute modification non ciblée.
enum IntegrityChecker {
    /// Groupes dérivés ou propres au système de fichiers, non pertinents pour l'intégrité du contenu.
    static let ignoredGroups: Set<String> = ["SourceFile", "System", "ExifTool", "Composite"]
    /// Champs EXIF obligatoires qu'ExifTool ajoute lorsqu'il crée un bloc EXIF (JPEG/TIFF).
    static let exifCreationGroups: Set<String> = ["IFD0", "ExifIFD"]

    static func isStructural(_ key: String) -> Bool {
        let name = key.split(separator: ":").last.map(String.init) ?? key
        if name.hasPrefix("OffsetTime") { return false }
        return name.hasSuffix("Offset") || name.hasSuffix("Offsets") || name.hasSuffix("ByteCounts")
            || name == "XMPToolkit"
    }

    static func differences(before: [String: String], after: [String: String], plan: EmbeddedPlan) -> [String] {
        let targeted = Set(plan.writes.map(\.key))
        var problems: [String] = []
        for key in Set(before.keys).union(after.keys).sorted() {
            let group = key.split(separator: ":").first.map(String.init) ?? key
            if ignoredGroups.contains(group) || targeted.contains(key) || isStructural(key) { continue }
            let b = before[key], a = after[key]
            if b == a { continue }
            if b == nil, plan.createsEXIF, exifCreationGroups.contains(group) || key == "File:ExifByteOrder" { continue }
            if b == nil {
                problems.append("\(key) ajouté")
            } else if a == nil {
                problems.append("\(key) supprimé")
            } else {
                problems.append("\(key) modifié")
            }
        }
        return problems
    }
}
