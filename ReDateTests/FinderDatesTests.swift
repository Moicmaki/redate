import XCTest
@testable import ReDate

/// T03–T07, T15, T20 (restauration), T26, T27 : dates Finder seules.
final class FinderDatesTests: ReDateTestCase {
    let service = FileDateService()

    func testCreationOnlyKeepsModificationAndHash() async throws {
        let target = date("2021-02-03T04:05:06Z")
        for name in ["photo_exif.jpg", "video.mp4", "document.txt"] {
            let url = try fixture(name)
            let hash = try sha(url)
            let before = try service.read(url)
            let entry = try entry(url)
            let result = makeProcessor().processFinderOnly(entry, options: options(creation: target, modification: nil), partialReason: nil, ignored: [])
            XCTAssertEqual(result.status, .success, "\(name) : \(result.message)")
            let after = try statDates(url)
            XCTAssertEqual(after.birth, Int(target.timeIntervalSince1970), name)
            XCTAssertEqual(after.modification, Int(before.modification.timeIntervalSince1970), "modification inchangée (\(name))")
            XCTAssertEqual(try sha(url), hash, "contenu inchangé (\(name))")
        }
    }

    func testModificationOnlyKeepsCreationAndHash() throws {
        let target = date("2022-08-09T10:11:12Z")
        for name in ["photo_exif.jpg", "video.mov", "document.txt"] {
            let url = try fixture(name)
            let hash = try sha(url)
            let before = try service.read(url)
            let result = makeProcessor().processFinderOnly(try entry(url), options: options(creation: nil, modification: target), partialReason: nil, ignored: [])
            XCTAssertEqual(result.status, .success, result.message)
            let after = try statDates(url)
            XCTAssertEqual(after.modification, Int(target.timeIntervalSince1970))
            XCTAssertEqual(after.birth, Int(before.creation.timeIntervalSince1970), "création inchangée")
            XCTAssertEqual(try sha(url), hash)
        }
    }

    func testBothDatesCommonThenDistinctPersist() throws {
        let url = try fixture("image.png")
        let common = date("2020-01-01T12:00:00Z")
        XCTAssertEqual(makeProcessor().processFinderOnly(try entry(url), options: options(creation: common, modification: common), partialReason: nil, ignored: []).status, .success)
        var d = try statDates(url)
        XCTAssertEqual(d.birth, Int(common.timeIntervalSince1970))
        XCTAssertEqual(d.modification, Int(common.timeIntervalSince1970))
        let c = date("2019-05-05T05:05:05Z"), m = date("2023-06-06T06:06:06Z")
        XCTAssertEqual(makeProcessor().processFinderOnly(try entry(url), options: options(creation: c, modification: m), partialReason: nil, ignored: []).status, .success)
        // « Réouverture » : nouvelle URL, lecture par un outil indépendant, sans cache.
        let reopened = URL(fileURLWithPath: url.path)
        d = try statDates(reopened)
        XCTAssertEqual(d.birth, Int(c.timeIntervalSince1970))
        XCTAssertEqual(d.modification, Int(m.timeIntervalSince1970))
        let values = try reopened.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        XCTAssertEqual(values.creationDate, c)
        XCTAssertEqual(values.contentModificationDate, m)
    }

    func testModificationEarlierThanCreationAndCreationAfterModification() throws {
        let url = try fixture("document.txt")
        // Modification antérieure à la création existante : macOS avancerait la création ; elle doit être préservée.
        let creationBefore = try service.read(url).creation
        let early = creationBefore.addingTimeInterval(-86_400 * 365)
        let r1 = makeProcessor().processFinderOnly(try entry(url), options: options(creation: nil, modification: early), partialReason: nil, ignored: [])
        XCTAssertEqual(r1.status, .success, r1.message)
        XCTAssertEqual(try service.read(url).creation.timeIntervalSince1970, creationBefore.timeIntervalSince1970, accuracy: 0.001, "création non sélectionnée préservée")
        XCTAssertEqual(try service.read(url).modification.timeIntervalSince1970, early.timeIntervalSince1970, accuracy: 0.001)
        // Création postérieure à la modification : inhabituel mais permis.
        let late = date("2030-01-01T00:00:00Z")
        let r2 = makeProcessor().processFinderOnly(try entry(url), options: options(creation: late, modification: nil), partialReason: nil, ignored: [])
        XCTAssertEqual(r2.status, .success, r2.message)
        XCTAssertEqual(try service.read(url).creation, late)
        XCTAssertEqual(try service.read(url).modification.timeIntervalSince1970, early.timeIntervalSince1970, accuracy: 0.001)
    }

    func testNowFutureOldAndMidnight() throws {
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        for target in [now, date("2099-12-31T23:59:59Z"), date("1971-03-04T00:00:00Z"), date("2000-01-01T00:00:00Z")] {
            let url = try fixture("document.txt", as: "doc-\(Int(target.timeIntervalSince1970)).txt")
            let r = makeProcessor().processFinderOnly(try entry(url), options: options(creation: target, modification: target), partialReason: nil, ignored: [])
            XCTAssertEqual(r.status, .success, r.message)
            XCTAssertEqual(try statDates(url).birth, Int(target.timeIntervalSince1970))
            XCTAssertEqual(try statDates(url).modification, Int(target.timeIntervalSince1970))
        }
    }

    func testAlreadyConformIsUnchangedWithoutWrite() throws {
        let url = try fixture("document.txt")
        let current = try service.read(url)
        let ctimeBefore = try FileIdentity.read(url).statusChange
        Thread.sleep(forTimeInterval: 1.1)
        let r = makeProcessor().processFinderOnly(try entry(url), options: options(creation: current.creation, modification: current.modification), partialReason: nil, ignored: [])
        XCTAssertEqual(r.status, .unchanged)
        XCTAssertEqual(try FileIdentity.read(url).statusChange, ctimeBefore, "aucune écriture (ctime inchangé)")
    }

    func testCancelBeforeSaveChangesNothing() async throws {
        // T03 : sélection puis « Annuler » : attributs et SHA-256 inchangés.
        let url = try fixture("photo_exif.jpg")
        let hash = try sha(url)
        let identity = try FileIdentity.read(url)
        let model = await SessionViewModel(processor: makeProcessor())
        await model.select([url])
        try await waitUntil { await MainActor.run { model.phase == .configuring && !model.isReadingEmbedded } }
        await MainActor.run { model.finish() }
        XCTAssertEqual(try sha(url), hash)
        let after = try FileIdentity.read(url)
        XCTAssertEqual(after.finderDates, identity.finderDates)
        XCTAssertEqual(after.statusChange, identity.statusChange)
        let phase = await model.phase
        XCTAssertEqual(phase, .idle)
    }

    func testRestoreFinderDates() throws {
        let url = try fixture("video.mp4")
        let before = try service.read(url)
        let processor = makeProcessor()
        let r = processor.processFinderOnly(try entry(url), options: options(creation: date("2001-01-01T00:00:00Z"), modification: date("2002-01-01T00:00:00Z")), partialReason: nil, ignored: [])
        XCTAssertTrue(r.canRestoreDates)
        let restored = processor.restoreFinderDates(r)
        XCTAssertTrue(restored.restored, restored.message)
        assertSameDates(try service.read(url), before)
        XCTAssertFalse(restored.canRestoreDates)
    }

    func testRestoreRefusedIfFileChangedSince() throws {
        let url = try fixture("document.txt")
        let processor = makeProcessor()
        let r = processor.processFinderOnly(try entry(url), options: options(creation: nil, modification: date("2002-01-01T00:00:00Z")), partialReason: nil, ignored: [])
        try Data("modifié ailleurs".utf8).write(to: url)
        let restored = processor.restoreFinderDates(r)
        XCTAssertFalse(restored.restored)
        XCTAssertTrue(restored.message.contains("refusée"))
    }

    func testFileChangedSincePreviewIsNotTouched() throws {
        let url = try fixture("document.txt")
        let e = try entry(url)
        Thread.sleep(forTimeInterval: 0.05)
        try Data("changement externe".utf8).write(to: url)
        let changed = try FileIdentity.read(url)
        let r = makeProcessor().processFinderOnly(e, options: options(creation: date("2001-01-01T00:00:00Z"), modification: nil), partialReason: nil, ignored: [])
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.message.contains("changé depuis l'aperçu"))
        XCTAssertEqual(try FileIdentity.read(url).finderDates, changed.finderDates)
    }

    func testMissingFileFailsClearlyAndBatchContinues() async throws {
        let a = try fixture("document.txt", as: "a.txt")
        let b = try fixture("document.txt", as: "b.txt")
        let entries = [try entry(a), try entry(b)]
        try FileManager.default.removeItem(at: a)
        let results = await makeProcessor().run(entries: entries, options: options(creation: date("2001-01-01T00:00:00Z"), modification: nil),
                                                session: nil, cancel: CancellationFlag()) { _ in }
        XCTAssertEqual(results.map(\.status), [.failed, .success])
        XCTAssertTrue(results[0].message.contains("introuvable"))
    }

    func waitUntil(timeout: TimeInterval = 20, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("Délai dépassé")
    }
}
