import XCTest
@testable import ReDate

/// T18–T22 : pannes simulées, sauvegardes, annulation, reprise, modifications concurrentes.
final class TransactionTests: ReDateTestCase {
    let creation = ISO8601DateFormatter().date(from: "2023-04-05T06:07:08Z")!
    struct Simulated: Error {}

    func embeddedEntry(_ name: String, as newName: String? = nil, in folder: URL? = nil) async throws -> FileEntry {
        let url = try fixture(name, as: newName, in: folder)
        return try await readEntries([url])[0]
    }

    func testDiskFullSimulatedNoCommit() async throws {
        let entry = try await embeddedEntry("photo_exif.jpg")
        let hash = try sha(entry.url)
        let processor = makeProcessor()
        processor.faults.availableCapacity = { _ in 1024 }
        let r = await processor.process(entry, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.message.contains("Espace disque insuffisant"), r.message)
        XCTAssertTrue(r.canRetryFinderOnly)
        XCTAssertEqual(try sha(entry.url), hash)
    }

    func testCommitFailureKeepsOriginal() async throws {
        let entry = try await embeddedEntry("video.mp4")
        let hash = try sha(entry.url)
        let finder = try FileDateService().read(entry.url)
        let processor = makeProcessor()
        processor.faults.beforeCommit = { _ in throw ReDateError.posix(EIO) }
        let r = await processor.process(entry, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.message.contains("Original intact"), r.message)
        XCTAssertEqual(try sha(entry.url), hash)
        XCTAssertEqual(try FileDateService().read(entry.url), finder)
        XCTAssertTrue(processor.backups.pending().isEmpty, "transaction terminée retirée de l'index")
    }

    func testVerificationFailureAfterCommitRestoresOriginal() async throws {
        let entry = try await embeddedEntry("photo_exif.jpg")
        let hash = try sha(entry.url)
        let finder = try FileDateService().read(entry.url)
        let processor = makeProcessor()
        processor.faults.afterCommit = { _ in throw Simulated() }
        let r = await processor.process(entry, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.message.contains("original restauré et vérifié"), r.message)
        XCTAssertEqual(try sha(entry.url), hash, "original restauré à l'identique")
        assertSameDates(try FileDateService().read(entry.url), finder)
        XCTAssertTrue(r.canRetryFinderOnly)
    }

    func testConcurrentModificationAfterCommitIsNotOverwritten() async throws {
        let entry = try await embeddedEntry("photo_exif.jpg")
        let processor = makeProcessor()
        processor.faults.afterCommit = { url in
            let h = try FileHandle(forWritingTo: url)
            try h.seekToEnd(); try h.write(contentsOf: Data("ajout externe".utf8)); try h.close()
            throw Simulated()
        }
        let r = await processor.process(entry, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .failed)
        XCTAssertNotNil(r.rescueURL)
        XCTAssertTrue(r.message.contains("Copie de secours conservée"), r.message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: r.rescueURL!.path), "secours jamais supprimé")
        XCTAssertEqual(try sha(r.rescueURL!), try sha(Self.fixturesDirectory.appendingPathComponent("photo_exif.jpg")))
        XCTAssertTrue(try String(decoding: Data(contentsOf: entry.url), as: UTF8.self).hasSuffix("ajout externe"), "modification concurrente conservée")
        XCTAssertEqual(processor.backups.pending().count, 1, "récupération manuelle signalée au prochain lancement")
    }

    func testFileModifiedSincePreviewAndDuringPreparation() async throws {
        // Depuis l'aperçu.
        let a = try await embeddedEntry("photo_exif.jpg", as: "a.jpg")
        try Data("remplacé".utf8).write(to: a.url)
        let changedHash = try sha(a.url)
        var r = await makeProcessor().process(a, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.message.contains("changé depuis l'aperçu"))
        XCTAssertEqual(try sha(a.url), changedHash)
        // Pendant la préparation (après la copie de travail).
        let b = try await embeddedEntry("photo_exif.jpg", as: "b.jpg")
        let processor = makeProcessor()
        processor.faults.afterWorkingCopy = { _ in
            let h = try FileHandle(forWritingTo: b.url)
            try h.seekToEnd(); try h.write(contentsOf: Data([0])); try h.close()
        }
        r = await processor.process(b, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.message.contains("autre logiciel"), r.message)
        XCTAssertFalse(r.canRetryFinderOnly)
        XCTAssertEqual(try independentTag(b.url, "ExifIFD:DateTimeOriginal"), "2019:05:04 10:11:12", "non écrasé")
    }

    func testBackupOnWithNameCollisionsAndManifest() async throws {
        let one = try await embeddedEntry("photo_exif.jpg", as: "photo.jpg", in: tempDir.appendingPathComponent("A"))
        let two = try await embeddedEntry("photo_sans_exif.jpg", as: "photo.jpg", in: tempDir.appendingPathComponent("B"))
        let originals = [try sha(one.url), try sha(two.url)]
        let processor = makeProcessor()
        let root = tempDir.appendingPathComponent("Sauvegardes")
        let session = try processor.backups.createSession(in: root)
        XCTAssertTrue(FileSelectionService.isReDateGenerated(session.folder.lastPathComponent))
        let results = await processor.run(entries: [one, two], options: options(creation: creation, modification: nil, embedded: true, keepBackup: true),
                                          session: session, cancel: CancellationFlag()) { _ in }
        XCTAssertEqual(results.map(\.status), [.success, .success], results.map(\.message).joined())
        let backups = results.compactMap(\.backupURL)
        XCTAssertEqual(backups.map(\.lastPathComponent), ["photo.jpg", "photo (2).jpg"])
        XCTAssertEqual(try backups.map { try sha($0) }, originals, "sauvegardes intactes")
        let manifest = try processor.backups.readManifest(session)
        XCTAssertEqual(manifest.entries.map(\.state), ["modifié", "modifié"])
        XCTAssertEqual(manifest.entries.map(\.sha256), originals)
        XCTAssertEqual(manifest.entries[0].originalPath, one.url.path)
        // Une seconde session ne réutilise jamais un dossier existant.
        let other = try processor.backups.createSession(in: root)
        XCTAssertNotEqual(other.folder, session.folder)
    }

    func testBackupOffLeavesNoRescue() async throws {
        let entry = try await embeddedEntry("image.png")
        let processor = makeProcessor()
        let r = await processor.process(entry, options: options(creation: creation, modification: nil, embedded: true, keepBackup: false), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .success, r.message)
        XCTAssertNil(r.backupURL)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: processor.backups.rescueRoot.path)) ?? [], [])
        XCTAssertTrue(processor.backups.pending().isEmpty)
    }

    func testBackupFolderUnavailableBlocksBeforeWriting() async throws {
        let blocked = tempDir.appendingPathComponent("Interdit", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blocked.path)
        XCTAssertThrowsError(try makeProcessor().backups.createSession(in: blocked.appendingPathComponent("Sous")))
        // Le ViewModel refuse d'écrire et propose un autre emplacement.
        let url = try fixture("photo_exif.jpg")
        let hash = try sha(url)
        let model = await SessionViewModel(processor: makeProcessor())
        await model.select([url])
        try await waitFor { await MainActor.run { model.phase == .configuring && !model.isReadingEmbedded } }
        await MainActor.run {
            model.includeEmbedded = true
            model.keepBackup = true
            model.backupRoot = blocked.appendingPathComponent("Sous")
            model.save()
        }
        let alert = await model.alert
        XCTAssertEqual(alert?.action, .chooseBackupFolder)
        let phase = await model.phase
        XCTAssertEqual(phase, .configuring)
        XCTAssertEqual(try sha(url), hash)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: blocked.path)
    }

    func testTransactionStateRecordedBeforeCommitAndDetectedAfterInterruption() async throws {
        let entry = try await embeddedEntry("photo_exif.jpg")
        let processor = makeProcessor()
        var observed: [PendingTransaction] = []
        processor.faults.beforeCommit = { _ in
            observed = processor.backups.pending()
            // Simule une interruption juste avant le commit : un nouveau lancement voit la transaction.
            let relaunch = BackupService(supportDirectory: self.supportDir)
            XCTAssertEqual(relaunch.pending().count, 1)
            XCTAssertTrue(FileManager.default.fileExists(atPath: relaunch.pending()[0].rescuePath))
            throw Simulated()
        }
        _ = await processor.process(entry, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(observed.first?.stage, "remplacement")
        XCTAssertEqual(observed.first?.originalPath, entry.url.path)

        // Index laissé par un arrêt brutal : signalé au lancement, rien n'est restauré ni supprimé automatiquement.
        let rescue = try fixture("document.txt", as: "secours.txt")
        let original = try fixture("document.txt", as: "original.txt")
        let originalHash = try sha(original)
        try BackupService(supportDirectory: supportDir).register(PendingTransaction(id: UUID(), originalPath: original.path, rescuePath: rescue.path,
                                                                                   workDirectoryPath: nil, startedAt: Date(), stage: "remplacement"))
        let model = await SessionViewModel(processor: makeProcessor())
        await MainActor.run { model.onLaunch() }
        let alert = await model.alert
        XCTAssertEqual(alert?.title, "Opération ReDate non terminée")
        XCTAssertEqual(try sha(original), originalHash)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rescue.path))
        await MainActor.run { model.acknowledgeRecovery(reveal: false) }
        XCTAssertTrue(BackupService(supportDirectory: supportDir).pending().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rescue.path), "copie de secours jamais supprimée automatiquement")
    }

    func testStopBeforeAndDuringProcessingCountersAreExact() async throws {
        var entries: [FileEntry] = []
        for i in 0..<5 { entries.append(try entry(try fixture("document.txt", as: "f\(i).txt"))) }
        let flag = CancellationFlag()
        let results = await makeProcessor().run(entries: entries, options: options(creation: creation, modification: nil), session: nil, cancel: flag) { p in
            if p.index == 2 { flag.cancel() }
        }
        XCTAssertEqual(results.count, 5, "les compteurs totalisent le nombre de fichiers")
        XCTAssertEqual(results.map(\.status), [.success, .success, .cancelled, .cancelled, .cancelled])
        // Le fichier en cours (n° 2) est terminé proprement avant l'arrêt.
        XCTAssertEqual(try statDates(entries[1].url).birth, Int(creation.timeIntervalSince1970))
        XCTAssertNotEqual(try statDates(entries[2].url).birth, Int(creation.timeIntervalSince1970))
    }

    func testStopDuringEmbeddedTransactionLeavesOriginalIntact() async throws {
        let entry = try await embeddedEntry("video.mov")
        let hash = try sha(entry.url)
        let processor = makeProcessor()
        let flag = CancellationFlag()
        processor.faults.afterWorkingCopy = { _ in flag.cancel() }
        let r = await processor.process(entry, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: flag)
        XCTAssertEqual(r.status, .cancelled)
        XCTAssertTrue(r.message.contains("original intact"), r.message)
        XCTAssertEqual(try sha(entry.url), hash)
        XCTAssertTrue(processor.backups.pending().isEmpty)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: processor.backups.rescueRoot.path)) ?? [], [])
    }

    func testProcessRunnerCancelsLongProcess() async throws {
        let flag = CancellationFlag()
        let start = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { flag.cancel() }
        let out = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sleep"), ["30"], environment: [:], timeout: 60, cancel: flag)
        XCTAssertTrue(out.cancelled)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        let timed = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sleep"), ["30"], environment: [:], timeout: 0.3)
        XCTAssertTrue(timed.timedOut)
        // Sortie volumineuse lue sans bloquer, taille limitée.
        let big = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/perl"), ["-e", "print 'x' x 5000000; print STDERR 'y' x 300000"],
                                              environment: [:], timeout: 30, outputLimit: 1_000_000)
        XCTAssertEqual(big.status, 0)
        XCTAssertEqual(big.stdout.count, 1_000_000)
        XCTAssertTrue(big.truncated)
        XCTAssertEqual(big.stderr.count, 300_000)
    }

    func waitFor(timeout: TimeInterval = 20, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("Délai dépassé")
    }
}
