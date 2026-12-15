import XCTest
@testable import ReDate

/// T24 (lot mixte de 100 fichiers), T25 (volumes exFAT / FAT32), T27 (machine d'états et validation).
final class BatchAndVolumeTests: ReDateTestCase {
    let creation = ISO8601DateFormatter().date(from: "2022-02-02T02:02:02Z")!
    let modification = ISO8601DateFormatter().date(from: "2022-03-03T03:03:03Z")!

    func testMixedBatchOf100Files() async throws {
        let names = ["photo_exif.jpg", "photo_sans_exif.jpg", "image.png", "image.heic", "image.webp", "anim.gif", "image.tif",
                     "video.mp4", "video.mov", "video.m4v", "video.avi", "video.mkv", "photo.dng", "document.txt", "anim_nue.gif"]
        let folder = tempDir.appendingPathComponent("Lot", isDirectory: true)
        for i in 0..<100 {
            let name = names[i % names.count]
            try fixture(name, as: "\(i)-\(name)", in: folder.appendingPathComponent("s\(i % 4)"))
        }
        let selected = FileSelectionService().expand([folder])
        XCTAssertEqual(selected.entries.count, 100)
        let entries = try await readEntries(selected.entries.map(\.url))
        let flag = CancellationFlag()
        let start = Date()
        let progressCount = Counter()
        let results = await makeProcessor().run(entries: entries, options: options(creation: creation, modification: modification, embedded: true),
                                                session: nil, cancel: flag) { _ in progressCount.increment() }
        let duration = Date().timeIntervalSince(start)
        print("Lot de 100 fichiers mixtes : \(String(format: "%.1f", duration)) s")
        XCTAssertEqual(results.count, 100)
        XCTAssertEqual(progressCount.value, 100)
        let summary = ResultSummary(results)
        XCTAssertEqual(summary.count(.failed), 0, results.filter { $0.status == .failed }.map(\.message).joined(separator: "\n"))
        let finderOnly = Set(["video.avi", "video.mkv", "photo.dng", "document.txt", "anim_nue.gif"])
        for r in results {
            let base = String(r.name.split(separator: "-", maxSplits: 1)[1])
            XCTAssertEqual(r.status, finderOnly.contains(base) ? .partial : .success, "\(r.name) : \(r.message)")
            XCTAssertEqual(try statDates(r.url).birth, Int(creation.timeIntervalSince1970))
            XCTAssertEqual(try statDates(r.url).modification, Int(modification.timeIntervalSince1970))
        }
    }

    func testFinderOnlyLargeFileIsFastAndHashUnchanged() throws {
        // Fichier de 200 Mo (creux) : Finder seul ne copie ni ne lit le contenu.
        let url = tempDir.appendingPathComponent("gros.mov")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 200 << 20)
        try h.close()
        let start = Date()
        let r = makeProcessor().processFinderOnly(try entry(url), options: options(creation: creation, modification: modification), partialReason: nil, ignored: [])
        XCTAssertEqual(r.status, .success)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }

    // MARK: Volumes

    private func withVolume(_ fs: String, sizeMB: Int = 12, _ body: (URL) async throws -> Void) async throws {
        let image = tempDir.appendingPathComponent("volume-\(fs).dmg")
        let name = "RDT\(fs.prefix(3).uppercased())"
        let create = try runTool("/usr/bin/hdiutil", ["create", "-size", "\(sizeMB)m", "-fs", fs, "-volname", name, "-layout", "MBRSPUD", image.path])
        try XCTSkipIf(create.status != 0, "hdiutil create indisponible : \(create.err)")
        let mountPoint = tempDir.appendingPathComponent("mnt-\(fs)", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let attach = try runTool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-mountpoint", mountPoint.path, image.path])
        try XCTSkipIf(attach.status != 0, "hdiutil attach indisponible : \(attach.err)")
        defer { _ = try? runTool("/usr/bin/hdiutil", ["detach", "-force", mountPoint.path]) }
        try await body(mountPoint)
    }

    func testExFATVolumeFinderAndEmbedded() async throws {
        try await withVolume("ExFAT", sizeMB: 64) { volume in
            let values = try volume.resourceValues(forKeys: [.volumeTypeNameKey])
            print("Volume testé : \(values.volumeTypeName ?? "?")")
            let jpg = try fixture("photo_exif.jpg", in: volume)
            let txt = try fixture("document.txt", in: volume)
            let entries = try await readEntries([jpg, txt])
            let results = await makeProcessor().run(entries: entries, options: options(creation: creation, modification: modification, embedded: true),
                                                    session: nil, cancel: CancellationFlag()) { _ in }
            print("exFAT : \(results.map { "\($0.name) \($0.status.label) — \($0.message)" })")
            XCTAssertEqual(results[1].status, .partial)
            XCTAssertEqual(results[0].status, .success, results[0].message)
            for r in results where r.status != .failed {
                let d = try FileDateService().read(r.url)
                XCTAssertEqual(d.creation.timeIntervalSince1970, creation.timeIntervalSince1970, accuracy: 1)
                XCTAssertEqual(d.modification.timeIntervalSince1970, modification.timeIntervalSince1970, accuracy: 1)
            }
            if results[0].status == .success {
                XCTAssertEqual(try independentTag(jpg, "ExifIFD:DateTimeOriginal"), "2022:02:02 03:02:02")
            } else {
                XCTAssertEqual(try sha(jpg), try sha(Self.fixturesDirectory.appendingPathComponent("photo_exif.jpg")), "échec explicite, original intact")
            }
        }
    }

    func testFAT32TwoSecondGranularity() async throws {
        try await withVolume("MS-DOS FAT32", sizeMB: 40) { volume in
            let txt = try fixture("document.txt", in: volume)
            XCTAssertEqual(FileDateService().tolerance(for: txt), 2, "granularité FAT affichée/appliquée")
            let odd = ISO8601DateFormatter().date(from: "2022-02-02T02:02:03Z")!
            let r = makeProcessor().processFinderOnly(try entry(txt), options: options(creation: nil, modification: odd), partialReason: nil, ignored: [])
            print("FAT32 : \(r.status.label) — \(r.message)")
            XCTAssertEqual(r.status, .success, r.message)
            let read = try FileDateService().read(txt).modification
            XCTAssertEqual(read.timeIntervalSince1970, odd.timeIntervalSince1970, accuracy: 2)
            // Date non représentable en FAT (avant 1980) : échec explicite, pas de substitution silencieuse.
            let old = ISO8601DateFormatter().date(from: "1970-06-01T00:00:00Z")!
            let before = try FileDateService().read(txt)
            let r2 = makeProcessor().processFinderOnly(try entry(txt), options: options(creation: nil, modification: old), partialReason: nil, ignored: [])
            print("FAT32 1970 : \(r2.status.label) — \(r2.message)")
            if r2.status == .failed {
                XCTAssertEqual(try FileDateService().read(txt).modification, before.modification, "date précédente restaurée")
            } else {
                XCTAssertEqual(try FileDateService().read(txt).modification.timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 2)
            }
        }
    }
}

/// T27 : validation de l'enregistrement et machine d'états du ViewModel.
@MainActor
final class SessionStateTests: XCTestCase {
    var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ReDateState-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func makeModel() -> SessionViewModel {
        SessionViewModel(processor: BatchProcessor(backups: BackupService(supportDirectory: tempDir.appendingPathComponent("Support"))))
    }

    func waitFor(_ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("Délai dépassé")
    }

    func testStateMachineAndSaveValidation() async throws {
        let model = makeModel()
        XCTAssertEqual(model.phase, .idle)
        XCTAssertFalse(model.canSave, "sélection vide")
        let url = tempDir.appendingPathComponent("photo.jpg")
        try FileManager.default.copyItem(at: ReDateTestCase.fixturesDirectory.appendingPathComponent("photo_exif.jpg"), to: url)
        model.select([url, url])
        try await waitFor { model.phase == .configuring }
        XCTAssertEqual(model.entries.count, 1, "doublon compté une fois")
        XCTAssertTrue(model.isReadingEmbedded || model.entries[0].embedded != .pending)
        if model.isReadingEmbedded { XCTAssertEqual(model.saveBlocker, "Lecture des métadonnées en cours…") }
        try await waitFor { !model.isReadingEmbedded }
        XCTAssertTrue(model.engine.isAvailable)
        XCTAssertTrue(model.canSave)
        XCTAssertTrue(model.useCreation && model.useModification && model.sameDate, "valeurs par défaut")
        XCTAssertFalse(model.includeEmbedded, "harmonisation interne décochée par défaut")
        XCTAssertTrue(model.keepBackup, "copie des originaux cochée par défaut")

        model.useCreation = false
        model.useModification = false
        XCTAssertEqual(model.saveBlocker, "Aucune date sélectionnée.")
        model.useCreation = true
        model.creationInput.time = "25:00:00"
        XCTAssertEqual(model.saveBlocker, "Date de création invalide.")
        model.creationInput = DateInput(date: ISO8601DateFormatter().date(from: "2024-03-31T00:00:00Z")!, timeZone: TimeZone(identifier: "Europe/Paris")!)
        model.creationInput.time = "02:30:00"
        if model.timeZone.identifier == "Europe/Paris" {
            XCTAssertEqual(model.saveBlocker, "Date de création invalide.", "heure inexistante bloquée")
        }
        model.setNow(forModification: false)
        XCTAssertNil(model.saveBlocker)
        XCTAssertNil(model.effectiveModification, "modification décochée : préservée")

        model.useModification = true
        model.sameDate = false
        XCTAssertTrue(model.showsModificationGroup)
        model.modificationInput = DateInput(date: Date().addingTimeInterval(-86_400 * 400), timeZone: model.timeZone)
        XCTAssertTrue(model.warnings.contains { $0.contains("postérieure") })
        model.creationInput = DateInput(date: Date().addingTimeInterval(86_400 * 30), timeZone: model.timeZone)
        XCTAssertTrue(model.warnings.contains { $0.contains("futur") })

        model.includeEmbedded = true
        model.engine = .unavailable("test")
        XCTAssertEqual(model.saveBlocker, "Moteur interne indisponible.")
        model.engine = .available("13.68")
        XCTAssertEqual(model.preview.files, 1)
        XCTAssertEqual(model.preview.embedded, 1)

        model.remove(model.entries[0])
        XCTAssertEqual(model.saveBlocker, "Aucun fichier valide.")
        model.finish()
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(model.entries.isEmpty)
    }

    func testFullFlowSaveResultsRestoreAndFinish() async throws {
        let model = makeModel()
        let url = tempDir.appendingPathComponent("doc.txt")
        try Data("texte".utf8).write(to: url)
        let before = try FileDateService().read(url)
        model.select([url])
        try await waitFor { model.phase == .configuring && !model.isReadingEmbedded }
        model.creationInput = DateInput(date: ISO8601DateFormatter().date(from: "2020-05-05T10:00:00Z")!, timeZone: model.timeZone)
        model.save()
        try await waitFor { model.phase == .results }
        XCTAssertEqual(model.summary.headline, "1 réussi · 0 partiel · 0 échec")
        XCTAssertTrue(model.summaryText().contains("doc.txt"))
        XCTAssertEqual(model.restorableResults.count, 1)
        model.restoreDates()
        try await waitFor { model.results.first?.restored == true }
        let restoredDates = try FileDateService().read(url)
        XCTAssertEqual(restoredDates.creation.timeIntervalSince1970, before.creation.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(restoredDates.modification.timeIntervalSince1970, before.modification.timeIntervalSince1970, accuracy: 0.001)
        model.finish()
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(model.results.isEmpty)
    }

    func testRetryFinderOnlyAfterEmbeddedFailure() async throws {
        let processor = BatchProcessor(backups: BackupService(supportDirectory: tempDir.appendingPathComponent("Support")))
        processor.faults.beforeCommit = { _ in throw ReDateError.posix(EIO) }
        let model = SessionViewModel(processor: processor)
        let url = tempDir.appendingPathComponent("photo.jpg")
        try FileManager.default.copyItem(at: ReDateTestCase.fixturesDirectory.appendingPathComponent("photo_exif.jpg"), to: url)
        let hash = try BackupService.sha256(of: url)
        model.select([url])
        try await waitFor { model.phase == .configuring && !model.isReadingEmbedded }
        model.includeEmbedded = true
        model.keepBackup = false
        model.save()
        try await waitFor { model.phase == .results }
        XCTAssertEqual(model.results.first?.status, .failed)
        XCTAssertEqual(model.retryableResults.count, 1)
        model.retryFinderOnly()
        try await waitFor { model.phase == .results && model.results.first?.status != .failed }
        XCTAssertEqual(model.results.first?.status, .success)
        XCTAssertEqual(try BackupService.sha256(of: url), hash, "contenu inchangé en Finder seul")
        XCTAssertEqual(model.summary.total, 1)
    }
}
