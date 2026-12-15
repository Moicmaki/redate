import Foundation
import AppKit
import Observation

struct AlertInfo: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var message: String
    var actionTitle: String?
    var action: AlertAction?

    enum AlertAction: Equatable { case chooseBackupFolder, revealRecovery }
}

/// Session unique : idle → scanning → configuring → processing → results. Aucune écriture depuis une vue.
@MainActor
@Observable
final class SessionViewModel {
    enum Phase: Equatable { case idle, scanning, configuring, processing, results }
    enum EngineStatus: Equatable {
        case unknown, checking
        case available(String)
        case unavailable(String)
        var isAvailable: Bool { if case .available = self { return true }; return false }
    }

    var phase: Phase = .idle
    var entries: [FileEntry] = []
    var rejected: [RejectedItem] = []
    var duplicateCount = 0
    var isReadingEmbedded = false
    var engine: EngineStatus = .unknown

    // Options de la feuille.
    var useCreation = true
    var useModification = true
    var sameDate = true
    var creationInput = DateInput(date: Date(), timeZone: .current)
    var modificationInput = DateInput(date: Date(), timeZone: .current)
    var includeEmbedded = false
    var keepBackup = true
    var backupRoot: URL = BackupService.defaultBackupRoot()
    private(set) var timeZone: TimeZone = .current

    // Traitement et résultats.
    var progress = BatchProgress(index: 0, total: 0, name: "")
    var stopRequested = false
    var results: [ProcessingResult] = []
    var backupSession: BackupSession?
    var lastOptions: DateOptions?

    var alert: AlertInfo?
    var pendingRecovery: [PendingTransaction] = []

    let processor: BatchProcessor
    private let selection = FileSelectionService()
    private var cancelFlag = CancellationFlag()
    private var readTask: Task<Void, Never>?
    private var quitHandler: (() -> Void)?

    init(processor: BatchProcessor = BatchProcessor()) {
        self.processor = processor
    }

    // MARK: Démarrage

    func onLaunch() {
        pendingRecovery = processor.backups.pending()
        if !pendingRecovery.isEmpty {
            let list = pendingRecovery.map { "• \(($0.originalPath as NSString).lastPathComponent) — copie de secours : \($0.rescuePath)" }.joined(separator: "\n")
            alert = AlertInfo(
                title: "Opération ReDate non terminée",
                message: "Une opération précédente a été interrompue. Aucun original n'a été restauré ni supprimé automatiquement. Vérifiez chaque fichier ; les copies de secours sont conservées :\n\(list)",
                actionTitle: "Afficher les copies de secours", action: .revealRecovery)
        }
        // Crochet réservé aux tests d'interface : apparence forcée pour les captures clair/sombre.
        switch ProcessInfo.processInfo.environment["REDATE_UITEST_APPEARANCE"] {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        if let paths = ProcessInfo.processInfo.environment["REDATE_UITEST_FILES"], !paths.isEmpty {
            select(paths.split(separator: "\n").map { URL(fileURLWithPath: String($0)) })
        }
    }

    func acknowledgeRecovery(reveal: Bool) {
        if reveal {
            let urls = pendingRecovery.map { URL(fileURLWithPath: $0.rescuePath) }.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        }
        processor.backups.dismiss(pendingRecovery.map(\.id))
        pendingRecovery = []
    }

    // MARK: Sélection

    var canAddFiles: Bool { phase == .idle || phase == .configuring }

    func chooseFiles() {
        guard canAddFiles else { return }
        let panel = NSOpenPanel()
        panel.title = "Choisir des fichiers"
        panel.prompt = "Choisir"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        if panel.runModal() == .OK { select(panel.urls) }
    }

    func chooseFolder() {
        guard canAddFiles else { return }
        let panel = NSOpenPanel()
        panel.title = "Choisir un dossier"
        panel.prompt = "Choisir"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.resolvesAliases = false
        if panel.runModal() == .OK { select(panel.urls) }
    }

    func select(_ urls: [URL]) {
        guard canAddFiles, !urls.isEmpty else { return }
        let wasIdle = phase == .idle
        if wasIdle { phase = .scanning }
        let existing = entries
        let service = selection
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { service.expand(urls, existing: existing) }.value
            if outcome.limitExceeded {
                alert = AlertInfo(title: "Lot trop volumineux",
                                  message: "La sélection dépasse \(FileSelectionService.maxFiles) fichiers. Divisez le lot puis recommencez : aucun fichier n'a été ajouté ni modifié.")
                if wasIdle { phase = .idle }
                return
            }
            entries += outcome.entries
            rejected += outcome.rejected
            duplicateCount += outcome.duplicateCount
            if wasIdle { openConfiguration() }
            startEmbeddedRead()
        }
    }

    private func openConfiguration() {
        timeZone = .current
        let now = Date()
        creationInput = DateInput(date: now, timeZone: timeZone)
        modificationInput = DateInput(date: now, timeZone: timeZone)
        phase = .configuring
    }

    func remove(_ entry: FileEntry) {
        entries.removeAll { $0.id == entry.id }
    }

    func clearList() {
        entries.removeAll()
        rejected.removeAll()
        duplicateCount = 0
    }

    // MARK: Lecture des dates internes

    private func startEmbeddedRead() {
        guard entries.contains(where: { $0.embedded == .pending }) else { return }
        readTask?.cancel()
        isReadingEmbedded = true
        let service = processor.exifTool
        let tz = timeZone
        readTask = Task {
            if !engine.isAvailable {
                engine = .checking
                do { engine = .available(try await service.version()) } catch {
                    engine = .unavailable(ReDateError.text(for: error))
                }
            }
            guard engine.isAvailable else {
                for i in entries.indices where entries[i].embedded == .pending { entries[i].embedded = .engineUnavailable }
                isReadingEmbedded = false
                return
            }
            while !Task.isCancelled {
                let batch = Array(entries.filter { $0.embedded == .pending }.prefix(40))
                if batch.isEmpty { break }
                let urls = batch.map(\.url)
                let read: [URL: EmbeddedMetadata]
                do { read = try await service.readDates(urls, timeZone: tz) } catch {
                    for e in batch { update(e.id) { $0.embedded = .failed(ReDateError.text(for: error)) } }
                    continue
                }
                for e in batch {
                    update(e.id) { $0.embedded = read[e.url].map { .read($0) } ?? .failed("Lecture impossible.") }
                }
            }
            isReadingEmbedded = false
        }
    }

    private func update(_ id: UUID, _ change: (inout FileEntry) -> Void) {
        if let i = entries.firstIndex(where: { $0.id == id }) { change(&entries[i]) }
    }

    /// Relit les fichiers (dates Finder et internes) après un changement externe.
    func reloadEntries() {
        let urls = entries.map(\.url)
        entries.removeAll()
        rejected.removeAll()
        duplicateCount = 0
        select(urls)
    }

    // MARK: Validation

    var effectiveCreation: Date? {
        useCreation ? creationInput.resolvedDate(in: timeZone) : nil
    }

    var effectiveModification: Date? {
        guard useModification else { return nil }
        if useCreation && sameDate { return effectiveCreation }
        return modificationInput.resolvedDate(in: timeZone)
    }

    var showsModificationGroup: Bool { useModification && !(useCreation && sameDate) }

    var validEntries: [FileEntry] { entries.filter { $0.issue == nil } }

    /// Raison pour laquelle « Enregistrer » est désactivé (nil si possible).
    var saveBlocker: String? {
        if validEntries.isEmpty { return "Aucun fichier valide." }
        if !useCreation && !useModification { return "Aucune date sélectionnée." }
        if useCreation && effectiveCreation == nil { return "Date de création invalide." }
        if useModification && effectiveModification == nil { return "Date de modification invalide." }
        if isReadingEmbedded { return "Lecture des métadonnées en cours…" }
        if includeEmbedded && !engine.isAvailable { return "Moteur interne indisponible." }
        return nil
    }

    var canSave: Bool { saveBlocker == nil && phase == .configuring }

    var warnings: [String] {
        var list: [String] = []
        let now = Date()
        if let c = effectiveCreation, c > now { list.append("La date de création est dans le futur.") }
        if let m = effectiveModification, m > now, m != effectiveCreation { list.append("La date de modification est dans le futur.") }
        if let c = effectiveCreation, let m = effectiveModification, c > m {
            list.append("La création serait postérieure à la modification : inhabituel mais permis.")
        }
        return list
    }

    func plan(for entry: FileEntry) -> PlanOutcome {
        EmbeddedPlanner.plan(format: entry.format, metadata: entry.embedded.metadata, creation: effectiveCreation,
                             modification: effectiveModification, timeZone: timeZone)
    }

    struct Preview: Equatable {
        var files = 0
        var embedded = 0
        var finderOnly = 0
        var finderOnlyReasons: [String: Int] = [:]
        var ignoredFields: [String: Int] = [:]
        var compatibleFormats: Set<String> = []
    }

    var preview: Preview {
        var p = Preview()
        for entry in validEntries {
            p.files += 1
            guard includeEmbedded else { continue }
            switch plan(for: entry) {
            case .write(let plan):
                p.embedded += 1
                p.compatibleFormats.insert(entry.format.label)
                for field in plan.ignored { p.ignoredFields[field, default: 0] += 1 }
            case .notApplicable(let reason, let ignored):
                p.finderOnly += 1
                p.finderOnlyReasons[reason, default: 0] += 1
                for field in ignored { p.ignoredFields[field, default: 0] += 1 }
            }
        }
        if !includeEmbedded { p.finderOnly = p.files }
        return p
    }

    // MARK: Enregistrement

    func save() {
        guard canSave else { return }
        let options = DateOptions(creationDate: effectiveCreation, modificationDate: effectiveModification, timeZone: timeZone,
                                  includeEmbedded: includeEmbedded, keepBackup: includeEmbedded && keepBackup,
                                  backupRoot: backupRoot)
        backupSession = nil
        if options.includeEmbedded && options.keepBackup && validEntries.contains(where: { plan(for: $0).plan != nil }) {
            do {
                backupSession = try processor.backups.createSession(in: backupRoot)
            } catch {
                alert = AlertInfo(title: "Sauvegarde impossible",
                                  message: "Le dossier de sauvegarde « \(backupRoot.path) » n'est pas accessible (\(ReDateError.text(for: error))). Aucun fichier n'a été modifié. Choisissez un emplacement accessible.",
                                  actionTitle: "Choisir un emplacement…", action: .chooseBackupFolder)
                return
            }
        }
        run(entries, options: options, mergeInto: nil)
    }

    private func run(_ list: [FileEntry], options: DateOptions, mergeInto previous: [ProcessingResult]?) {
        lastOptions = options
        cancelFlag = CancellationFlag()
        stopRequested = false
        progress = BatchProgress(index: 0, total: list.count, name: "")
        phase = .processing
        let flag = cancelFlag
        let processor = self.processor
        let session = backupSession
        Task {
            let newResults = await processor.run(entries: list, options: options, session: session, cancel: flag) { p in
                await MainActor.run { self.progress = p }
            }
            if var merged = previous {
                for r in newResults { if let i = merged.firstIndex(where: { $0.id == r.id }) { merged[i] = r } }
                results = merged
            } else {
                results = newResults
            }
            phase = .results
            if let quit = quitHandler { quitHandler = nil; quit() }
        }
    }

    func requestStop() {
        stopRequested = true
        cancelFlag.cancel()
    }

    /// Arrêt propre demandé par « Quitter » pendant un traitement.
    func stopAndQuit(_ completion: @escaping () -> Void) {
        quitHandler = completion
        requestStop()
    }

    // MARK: Résultats

    var summary: ResultSummary { ResultSummary(results) }

    var retryableResults: [ProcessingResult] { results.filter(\.canRetryFinderOnly) }

    func retryFinderOnly() {
        guard var options = lastOptions else { return }
        options.includeEmbedded = false
        options.keepBackup = false
        let ids = Set(retryableResults.map(\.id))
        var list: [FileEntry] = []
        for entry in entries where ids.contains(entry.id) {
            var refreshed = entry
            if let identity = try? FileIdentity.read(entry.url) { refreshed.identity = identity }
            list.append(refreshed)
        }
        run(list, options: options, mergeInto: results)
    }

    var restorableResults: [ProcessingResult] { results.filter(\.canRestoreDates) }

    func restoreDates() {
        let targets = restorableResults
        let processor = self.processor
        Task {
            let restored = await Task.detached { targets.map { processor.restoreFinderDates($0) } }.value
            for r in restored { if let i = results.firstIndex(where: { $0.id == r.id }) { results[i] = r } }
        }
    }

    func reveal(_ ids: Set<UUID>) {
        let chosen = results.filter { ids.isEmpty || ids.contains($0.id) }
        let urls = chosen.map(\.url).filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    var backupURLs: [URL] {
        results.compactMap { $0.backupURL ?? $0.rescueURL }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func revealBackups() {
        if !backupURLs.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(backupURLs) }
        else if let folder = backupSession?.folder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
    }

    func summaryText() -> String {
        let s = summary
        var lines = ["ReDate — \(s.headline)" + (s.secondary.isEmpty ? "" : " · \(s.secondary)")]
        for r in results {
            lines.append("[\(r.status.label)] \(r.name) — \(r.message)")
        }
        return lines.joined(separator: "\n")
    }

    func copySummary() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(summaryText(), forType: .string)
    }

    /// « Terminé » ou « Annuler » : retour à l'accueil, sélection effacée (sauvegardes conservées).
    func finish() {
        readTask?.cancel()
        readTask = nil
        entries.removeAll()
        rejected.removeAll()
        duplicateCount = 0
        results.removeAll()
        backupSession = nil
        lastOptions = nil
        includeEmbedded = false
        isReadingEmbedded = false
        phase = .idle
    }

    func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.title = "Dossier des sauvegardes"
        panel.prompt = "Choisir"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { backupRoot = url }
    }

    func handleAlertAction(_ action: AlertInfo.AlertAction?) {
        switch action {
        case .chooseBackupFolder: chooseBackupFolder()
        case .revealRecovery: acknowledgeRecovery(reveal: true)
        case nil: break
        }
    }

    func dismissAlert(_ alert: AlertInfo) {
        if alert.action == .revealRecovery { acknowledgeRecovery(reveal: false) }
    }

    func setNow(forModification: Bool) {
        let now = Date()
        if forModification {
            modificationInput = DateInput(date: now, timeZone: timeZone)
        } else {
            creationInput = DateInput(date: now, timeZone: timeZone)
        }
    }
}
