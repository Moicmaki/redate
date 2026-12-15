import Foundation
import Darwin

struct BatchProgress: Sendable, Equatable {
    let index: Int
    let total: Int
    let name: String
}

/// Points d'injection de pannes pour les tests (aucun effet en usage normal).
struct FaultInjection: @unchecked Sendable {
    /// Appelé juste avant le remplacement de l'original.
    var beforeCommit: ((URL) throws -> Void)?
    /// Appelé juste après le remplacement, avant la vérification finale.
    var afterCommit: ((URL) throws -> Void)?
    /// Remplace la mesure d'espace disque disponible.
    var availableCapacity: ((URL) -> Int64?)?
    /// Appelé après la préparation de la copie de travail.
    var afterWorkingCopy: ((URL) throws -> Void)?
}

/// Orchestration séquentielle : un fichier en écriture à la fois, transactions indépendantes.
final class BatchProcessor: @unchecked Sendable {
    let exifTool: ExifToolService
    let dates: FileDateService
    let backups: BackupService
    var faults = FaultInjection()
    private let fm = FileManager.default
    static let spaceMargin: Int64 = 16 << 20

    init(exifTool: ExifToolService = .bundled(), dates: FileDateService = FileDateService(),
         backups: BackupService = BackupService()) {
        self.exifTool = exifTool
        self.dates = dates
        self.backups = backups
    }

    func run(entries: [FileEntry], options: DateOptions, session: BackupSession?, cancel: CancellationFlag,
             progress: @escaping @Sendable (BatchProgress) async -> Void) async -> [ProcessingResult] {
        var results: [ProcessingResult] = []
        for (index, entry) in entries.enumerated() {
            if cancel.isCancelled {
                results.append(ProcessingResult(id: entry.id, url: entry.url, status: .cancelled,
                                                message: "Non traité : arrêt demandé avant ce fichier."))
                continue
            }
            await progress(BatchProgress(index: index + 1, total: entries.count, name: entry.name))
            results.append(await process(entry, options: options, session: session, cancel: cancel))
        }
        return results
    }

    func process(_ entry: FileEntry, options: DateOptions, session: BackupSession?, cancel: CancellationFlag) async -> ProcessingResult {
        if let issue = entry.issue {
            return ProcessingResult(id: entry.id, url: entry.url, status: .skipped, message: issue)
        }
        guard options.hasSelection else {
            return ProcessingResult(id: entry.id, url: entry.url, status: .skipped, message: "Aucune date sélectionnée.")
        }
        guard options.includeEmbedded else {
            return processFinderOnly(entry, options: options, partialReason: nil, ignored: [])
        }
        let outcome = EmbeddedPlanner.plan(format: entry.format, metadata: entry.embedded.metadata,
                                           creation: options.creationDate, modification: options.modificationDate,
                                           timeZone: options.timeZone)
        switch outcome {
        case .notApplicable(let reason, let ignored):
            return processFinderOnly(entry, options: options, partialReason: reason, ignored: ignored)
        case .write(let plan):
            return await processEmbedded(entry, plan: plan, options: options, session: session, cancel: cancel)
        }
    }

    // MARK: Finder seul (chemin rapide, aucune copie)

    func processFinderOnly(_ entry: FileEntry, options: DateOptions, partialReason: String?, ignored: [String]) -> ProcessingResult {
        var result = ProcessingResult(id: entry.id, url: entry.url, status: .failed, message: "")
        result.ignoredFields = ignored
        let current: FileIdentity
        do { current = try FileIdentity.read(entry.url) } catch {
            result.message = ReDateError.text(for: error)
            return result
        }
        guard current.sameContent(as: entry.identity) else {
            result.message = "Le fichier a changé depuis l'aperçu : aucune modification. Relisez-le avant d'enregistrer."
            return result
        }
        result.finderBefore = current.finderDates
        do {
            switch try dates.apply(to: entry.url, creation: options.creationDate, modification: options.modificationDate) {
            case .unchanged(let d):
                result.status = .unchanged
                result.finderAfter = d
                result.message = "Dates déjà conformes : aucune écriture."
                if let partialReason { result.message += " Dates internes : \(partialReason)" }
            case .applied(let before, let after):
                result.finderAfter = after
                if let partialReason {
                    result.status = .partial
                    result.message = "Partiel — Finder uniquement : \(partialReason)"
                } else {
                    result.status = .success
                    result.message = "Dates Finder modifiées et vérifiées."
                }
                if let identity = try? FileIdentity.read(entry.url) {
                    result.restorePoint = FinderRestorePoint(before: before, after: after, identityAfter: identity)
                }
            }
        } catch let error as FinderWriteError {
            result.message = error.message
            result.finderAfter = error.readBack
        } catch {
            result.message = ReDateError.text(for: error)
        }
        return result
    }

    /// Restaure les dates d'une opération Finder seule si le fichier n'a pas changé depuis.
    func restoreFinderDates(_ result: ProcessingResult) -> ProcessingResult {
        var updated = result
        guard let point = result.restorePoint, !result.restored else { return result }
        guard let current = try? FileIdentity.read(result.url), current.sameContent(as: point.identityAfter),
              current.creation == point.identityAfter.creation else {
            updated.message = "Restauration refusée : le fichier a été remplacé ou modifié depuis l'opération."
            return updated
        }
        do {
            let tol = dates.tolerance(for: result.url)
            let after = try dates.write(point.before, to: result.url, tolerance: tol)
            updated.finderAfter = after
            updated.restored = true
            updated.message = "Dates d'origine restaurées et vérifiées."
        } catch {
            updated.message = "Restauration impossible : \(ReDateError.text(for: error))"
        }
        return updated
    }

    // MARK: Écriture interne (transaction par fichier)

    private struct Abort: Error {
        let message: String
        var cancelled = false
        var retryFinder = true
    }

    func processEmbedded(_ entry: FileEntry, plan: EmbeddedPlan, options: DateOptions, session: BackupSession?,
                         cancel: CancellationFlag) async -> ProcessingResult {
        let url = entry.url
        let tz = options.timeZone
        var result = ProcessingResult(id: entry.id, url: url, status: .failed, message: "")
        result.ignoredFields = plan.ignored

        // 1. Contrôles préalables.
        let original: FileIdentity
        do { original = try FileIdentity.read(url) } catch {
            result.message = ReDateError.text(for: error)
            return result
        }
        result.finderBefore = original.finderDates
        guard original.sameContent(as: entry.identity) else {
            result.message = "Le fichier a changé depuis l'aperçu : aucune modification. Relisez-le avant d'enregistrer."
            return result
        }
        let finalDates = FinderDates(creation: options.creationDate ?? original.creation,
                                     modification: options.modificationDate ?? original.modification)
        let parent = url.deletingLastPathComponent()
        guard original.ownerID == getuid() else {
            result.message = "Écriture interne refusée : le fichier appartient à un autre utilisateur. Aucune modification."
            result.canRetryFinderOnly = true
            return result
        }
        guard access(parent.path, W_OK) == 0 else {
            result.message = "Écriture interne impossible : le dossier parent n'autorise pas le remplacement sûr. Aucune modification."
            result.canRetryFinderOnly = true
            return result
        }
        let attributes: FileAttributeSnapshot
        do { attributes = try FileAttributeSnapshot.read(url) } catch {
            result.message = "Attributs du fichier illisibles : \(ReDateError.text(for: error)) Aucune modification."
            result.canRetryFinderOnly = true
            return result
        }
        let rescueFolder = (options.keepBackup ? session?.folder : nil) ?? backups.rescueRoot
        if let problem = spaceProblem(size: original.size, original: url, rescueFolder: rescueFolder) {
            result.message = problem
            result.canRetryFinderOnly = true
            return result
        }

        // 2. Copie de secours (ou sauvegarde persistante vérifiée) avant toute écriture.
        let transactionID = UUID()
        let rescueURL: URL, rescueSHA: String
        do {
            if options.keepBackup, let session {
                (rescueURL, rescueSHA) = try backups.backup(url, finder: original.finderDates, session: session)
                result.backupURL = rescueURL
            } else {
                (rescueURL, rescueSHA) = try backups.rescueCopy(url, transaction: transactionID)
            }
        } catch {
            backups.removeRescue(transaction: transactionID)
            result.message = "Sauvegarde impossible (\(ReDateError.text(for: error))) : aucune modification."
            result.canRetryFinderOnly = true
            return result
        }
        let keepRescueOnSuccess = result.backupURL != nil
        var pending = PendingTransaction(id: transactionID, originalPath: url.path, rescuePath: rescueURL.path,
                                         workDirectoryPath: nil, startedAt: Date(), stage: "préparation")
        do { try backups.register(pending) } catch {
            cleanupRescue(keep: keepRescueOnSuccess, transaction: transactionID, session: session, backupPath: rescueURL.path, state: "non utilisée")
            result.message = "État de transaction impossible à enregistrer : aucune modification."
            result.canRetryFinderOnly = true
            return result
        }

        var workDir: URL?
        var committed: FileIdentity?
        do {
            // 3. Copie de travail privée sur le même volume.
            let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
            workDir = dir
            pending.workDirectoryPath = dir.path
            try? backups.register(pending)
            let work = dir.appendingPathComponent(url.lastPathComponent)
            try copyPreservingAttributes(from: url, to: work)
            let workIdentity = try FileIdentity.read(work)
            guard workIdentity.size == original.size, workIdentity.inode != original.inode || workIdentity.device != original.device else {
                throw Abort(message: "Copie de travail invalide.")
            }
            try? writeTransactionState(pending, in: dir)
            try faults.afterWorkingCopy?(work)

            // 4. Écriture ciblée et vérifications sur la copie de travail.
            let allBefore = try await exifTool.readAll(work, timeZone: tz, cancel: cancel)
            let mediaBefore = await MediaInspector.characteristics(of: work, format: entry.format)
            if cancel.isCancelled { throw Abort(message: "Arrêté avant l'écriture : original intact.", cancelled: true) }
            _ = try await exifTool.write(plan.writes, to: work, timeZone: tz, cancel: cancel)
            guard let readBack = try await exifTool.readDates([work], timeZone: tz, cancel: cancel)[work] else {
                throw Abort(message: "Relecture des métadonnées impossible.")
            }
            let mismatches = EmbeddedPlanner.verify(plan.writes, readBack: readBack.tags, timeZone: tz)
            guard mismatches.isEmpty else { throw Abort(message: "Valeurs relues non conformes : \(mismatches.joined(separator: " ; ")).") }
            let allAfter = try await exifTool.readAll(work, timeZone: tz, cancel: cancel)
            let diffs = IntegrityChecker.differences(before: allBefore, after: allAfter, plan: plan)
            guard diffs.isEmpty else { throw Abort(message: "Contrôle d'intégrité : métadonnées non ciblées altérées (\(diffs.prefix(5).joined(separator: ", "))).") }
            let mediaAfter = await MediaInspector.characteristics(of: work, format: entry.format)
            guard mediaAfter == mediaBefore, mediaAfter["erreur"] == nil else {
                throw Abort(message: "Contrôle d'intégrité : caractéristiques média différentes après écriture.")
            }

            // 5. Attributs système et dates Finder de la copie.
            try restoreAttributes(attributes, from: url, to: work)
            try dates.write(finalDates, to: work, tolerance: dates.tolerance(for: work))
            try dates.copyExactTimes(from: url, to: work, creation: options.creationDate == nil, modification: options.modificationDate == nil)

            // 6. Commit atomique, si l'original n'a pas changé.
            if cancel.isCancelled { throw Abort(message: "Arrêté avant l'enregistrement : original intact.", cancelled: true) }
            let now = try FileIdentity.read(url)
            guard now.sameContent(as: original) else {
                throw Abort(message: "Le fichier a été modifié par un autre logiciel pendant la préparation : non écrasé. Relisez-le.", retryFinder: false)
            }
            let workBeforeCommit = try FileIdentity.read(work)
            pending.stage = "remplacement"
            try backups.register(pending)
            try writeTransactionState(pending, in: dir)
            try faults.beforeCommit?(url)
            try commit(work, over: url)
            committed = workBeforeCommit

            // 7. Vérification finale au chemin d'origine.
            pending.stage = "vérification"
            try? backups.register(pending)
            try faults.afterCommit?(url)
            let tol = dates.tolerance(for: url)
            let finalRead = try dates.write(finalDates, to: url, tolerance: tol)
            guard let finalTags = try await exifTool.readDates([url], timeZone: tz)[url] else {
                throw Abort(message: "Relecture finale impossible.")
            }
            let finalMismatches = EmbeddedPlanner.verify(plan.writes, readBack: finalTags.tags, timeZone: tz)
            guard finalMismatches.isEmpty else { throw Abort(message: "Vérification finale non conforme : \(finalMismatches.joined(separator: " ; ")).") }
            let finalMedia = await MediaInspector.characteristics(of: url, format: entry.format)
            guard finalMedia == mediaBefore else { throw Abort(message: "Vérification finale : caractéristiques média différentes.") }
            let finalAttributes = try FileAttributeSnapshot.read(url)
            guard finalAttributes == attributes else { throw Abort(message: "Vérification finale : attributs système non conservés.") }
            let finalDatesRead = try dates.read(url)
            guard dates.matches(finalDatesRead, finalDates, tolerance: tol) else { throw Abort(message: "Vérification finale des dates Finder non conforme.") }

            // 8. Succès : nettoyage limité aux fichiers temporaires de l'opération.
            result.status = .success
            result.finderAfter = finalRead
            result.embeddedTags = plan.writes.map {
                VerifiedTag(key: $0.key, before: entry.embedded.metadata?.tags[$0.key], after: finalTags.tags[$0.key] ?? $0.value, added: $0.added)
            }
            result.message = "Dates Finder et \(plan.writes.count) champ(s) interne(s) modifiés et vérifiés."
            if let dir = workDir { try? fm.removeItem(at: dir) }
            cleanupRescue(keep: keepRescueOnSuccess, transaction: transactionID, session: session, backupPath: rescueURL.path, state: "modifié")
            backups.complete(transactionID)
            return result
        } catch {
            let abort = error as? Abort
            let cancelled = abort?.cancelled == true || error is CancellationError
            let reason = abort?.message ?? (cancelled ? "Arrêté avant l'enregistrement : original intact." : ReDateError.text(for: error))
            if let dir = workDir { try? fm.removeItem(at: dir) }
            if let committed {
                // L'original a été remplacé : restauration depuis la copie de secours.
                let restoration = rollback(url: url, rescueURL: rescueURL, rescueSHA: rescueSHA, committed: committed,
                                           originalDates: original.finderDates)
                if restoration.ok {
                    result.message = "Échec après enregistrement (\(reason)) : original restauré et vérifié."
                    result.canRetryFinderOnly = true
                    result.finderAfter = try? dates.read(url)
                    cleanupRescue(keep: keepRescueOnSuccess, transaction: transactionID, session: session, backupPath: rescueURL.path, state: "restauré")
                    backups.complete(transactionID)
                } else {
                    result.message = "Échec (\(reason)) et restauration impossible (\(restoration.message)). Copie de secours conservée : \(rescueURL.path)"
                    result.rescueURL = rescueURL
                    if let session { backups.updateManifest(session, backupPath: rescueURL.path, state: "échec — récupération manuelle") }
                    pending.stage = "échec de restauration"
                    try? backups.register(pending)
                }
                return result
            }
            result.status = cancelled ? .cancelled : .failed
            result.message = cancelled ? reason : "\(reason) Original intact."
            result.canRetryFinderOnly = !cancelled && (abort?.retryFinder ?? true)
            result.finderAfter = try? dates.read(url)
            cleanupRescue(keep: keepRescueOnSuccess, transaction: transactionID, session: session, backupPath: rescueURL.path,
                          state: cancelled ? "non modifié (arrêt)" : "non modifié (échec)")
            backups.complete(transactionID)
            return result
        }
    }

    // MARK: Utilitaires de transaction

    private func cleanupRescue(keep: Bool, transaction: UUID, session: BackupSession?, backupPath: String, state: String) {
        if keep, let session {
            backups.updateManifest(session, backupPath: backupPath, state: state)
        } else {
            backups.removeRescue(transaction: transaction)
        }
    }

    private func spaceProblem(size: Int64, original: URL, rescueFolder: URL) -> String? {
        func capacity(_ url: URL) -> Int64? {
            if let injected = faults.availableCapacity { return injected(url) }
            let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
            return values?.volumeAvailableCapacity.map(Int64.init)
        }
        try? fm.createDirectory(at: rescueFolder, withIntermediateDirectories: true)
        let sameVolume = (try? FileIdentity.read(rescueFolder).device) == (try? FileIdentity.read(original).device)
        // Copie de travail + fichier temporaire du moteur sur le volume de l'original ; secours ailleurs ou au même endroit.
        let localNeed = size * 2 + Self.spaceMargin + (sameVolume ? size : 0)
        guard let local = capacity(original.deletingLastPathComponent()) else { return nil }
        if local < localNeed {
            return "Espace disque insuffisant pour une écriture interne sûre (\(ByteCountFormatter.string(fromByteCount: localNeed, countStyle: .file)) nécessaires) : aucune modification."
        }
        if !sameVolume, let rescue = capacity(rescueFolder), rescue < size + Self.spaceMargin {
            return "Espace insuffisant pour la copie de secours : aucune modification."
        }
        return nil
    }

    private func copyPreservingAttributes(from source: URL, to destination: URL) throws {
        let flags = copyfile_flags_t(COPYFILE_ACL | COPYFILE_STAT | COPYFILE_XATTR | COPYFILE_DATA | COPYFILE_EXCL | COPYFILE_CLONE)
        let rc = source.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst in copyfile(src!, dst!, nil, flags) }
        }
        guard rc == 0 else { throw ReDateError.posix(errno) }
    }

    /// Recopie les attributs système de l'original sur la copie et vérifie leur conservation.
    private func restoreAttributes(_ expected: FileAttributeSnapshot, from original: URL, to work: URL) throws {
        if (try? FileAttributeSnapshot.read(work)) == expected { return }
        let flags = copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR)
        let rc = original.withUnsafeFileSystemRepresentation { src in
            work.withUnsafeFileSystemRepresentation { dst in copyfile(src!, dst!, nil, flags) }
        }
        guard rc == 0 else { throw ReDateError.posix(errno) }
        if chmod(work.path, mode_t(expected.mode)) != 0 { throw ReDateError.posix(errno) }
        guard (try? FileAttributeSnapshot.read(work)) == expected else {
            throw Abort(message: "Attributs système (ACL, attributs étendus, permissions) impossibles à conserver.")
        }
    }

    /// Remplacement atomique sur le même volume, coordonné avec les autres processus.
    private func commit(_ work: URL, over original: URL) throws {
        var coordinationError: NSError?
        var replaceError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: original, options: .forReplacing, error: &coordinationError) { target in
            do {
                _ = try fm.replaceItemAt(target, withItemAt: work, backupItemName: nil, options: [.usingNewMetadataOnly])
            } catch {
                replaceError = error
            }
        }
        if let error = coordinationError ?? replaceError { throw error }
    }

    private func writeTransactionState(_ transaction: PendingTransaction, in directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(transaction).write(to: directory.appendingPathComponent("transaction-redate.json"), options: .atomic)
    }

    /// Restaure l'original depuis la copie de secours, sans écraser une modification concurrente.
    private func rollback(url: URL, rescueURL: URL, rescueSHA: String, committed: FileIdentity,
                          originalDates: FinderDates) -> (ok: Bool, message: String) {
        if let current = try? FileIdentity.read(url),
           !(current.device == committed.device && current.inode == committed.inode && current.size == committed.size) {
            return (false, "le fichier a été modifié par un autre processus")
        }
        do {
            let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
            defer { try? fm.removeItem(at: dir) }
            let temp = dir.appendingPathComponent(url.lastPathComponent)
            try copyPreservingAttributes(from: rescueURL, to: temp)
            if fm.fileExists(atPath: url.path) {
                try commit(temp, over: url)
            } else {
                try fm.moveItem(at: temp, to: url)
            }
            try dates.write(originalDates, to: url, tolerance: dates.tolerance(for: url))
            guard try BackupService.sha256(of: url) == rescueSHA else { return (false, "empreinte différente après restauration") }
            return (true, "")
        } catch {
            return (false, ReDateError.text(for: error))
        }
    }
}
