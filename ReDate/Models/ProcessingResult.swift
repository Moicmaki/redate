import Foundation

enum ProcessingStatus: String, Sendable, CaseIterable {
    case success, partial, unchanged, failed, skipped, cancelled

    var label: String {
        switch self {
        case .success: return "Réussi"
        case .partial: return "Partiel"
        case .unchanged: return "Inchangé"
        case .failed: return "Échec"
        case .skipped: return "Ignoré"
        case .cancelled: return "Non traité"
        }
    }

    var symbol: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .partial: return "circle.lefthalf.filled"
        case .unchanged: return "equal.circle"
        case .failed: return "xmark.octagon.fill"
        case .skipped: return "minus.circle"
        case .cancelled: return "pause.circle"
        }
    }

    func counted(_ n: Int) -> String {
        let plural = n > 1
        switch self {
        case .success: return "\(n) réussi" + (plural ? "s" : "")
        case .partial: return "\(n) partiel" + (plural ? "s" : "")
        case .unchanged: return "\(n) inchangé" + (plural ? "s" : "")
        case .failed: return "\(n) échec" + (plural ? "s" : "")
        case .skipped: return "\(n) ignoré" + (plural ? "s" : "")
        case .cancelled: return "\(n) non traité" + (plural ? "s" : "")
        }
    }
}

/// Champ interne écrit puis relu.
struct VerifiedTag: Sendable, Equatable {
    let key: String
    let before: String?
    let after: String
    let added: Bool
}

/// Point de restauration d'une opération Finder seule (en mémoire, session courante).
struct FinderRestorePoint: Sendable, Equatable {
    let before: FinderDates
    let after: FinderDates
    let identityAfter: FileIdentity
}

struct ProcessingResult: Identifiable, Sendable, Equatable {
    let id: UUID
    let url: URL
    var status: ProcessingStatus
    var message: String
    var finderBefore: FinderDates?
    var finderAfter: FinderDates?
    var embeddedTags: [VerifiedTag] = []
    var ignoredFields: [String] = []
    var warnings: [String] = []
    /// Sauvegarde persistante demandée.
    var backupURL: URL?
    /// Copie de secours conservée pour une récupération manuelle.
    var rescueURL: URL?
    var restorePoint: FinderRestorePoint?
    /// L'écriture interne a échoué, l'original est intact : Finder seul peut être relancé.
    var canRetryFinderOnly = false
    var restored = false

    init(id: UUID, url: URL, status: ProcessingStatus, message: String) {
        self.id = id
        self.url = url
        self.status = status
        self.message = message
    }

    var name: String { url.lastPathComponent }
    var canRestoreDates: Bool { restorePoint != nil && !restored && (status == .success || status == .partial) }
}

/// Compteurs d'un lot (totalisent toujours le nombre de fichiers retenus).
struct ResultSummary: Equatable {
    var counts: [ProcessingStatus: Int]
    var total: Int

    init(_ results: [ProcessingResult]) {
        var c: [ProcessingStatus: Int] = [:]
        for r in results { c[r.status, default: 0] += 1 }
        counts = c
        total = results.count
    }

    func count(_ s: ProcessingStatus) -> Int { counts[s] ?? 0 }

    /// « 16 réussis · 1 partiel · 1 échec »
    var headline: String {
        [ProcessingStatus.success, .partial, .failed].map { $0.counted(count($0)) }.joined(separator: " · ")
    }

    /// « 2 inchangés · 1 ignoré · 3 non traités » (seulement les catégories non vides).
    var secondary: String {
        [ProcessingStatus.unchanged, .skipped, .cancelled].filter { count($0) > 0 }.map { $0.counted(count($0)) }.joined(separator: " · ")
    }
}
