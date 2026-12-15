import XCTest
import Darwin
@testable import ReDate

/// T02, T14, T15, T16 : sélection, dossiers, doublons, liens, paquets, permissions.
final class SelectionTests: ReDateTestCase {
    let service = FileSelectionService()

    func testMultipleFilesNestedFolderAndDuplicates() throws {
        let folder = tempDir.appendingPathComponent("Dossier", isDirectory: true)
        let nested = folder.appendingPathComponent("Sous-dossier/Profond", isDirectory: true)
        let a = try fixture("photo_exif.jpg", in: folder)
        try fixture("video.mp4", in: nested)
        try fixture("document.txt", as: ".cache.txt", in: folder) // caché : ignoré en exploration
        let hiddenDir = folder.appendingPathComponent(".cache", isDirectory: true)
        try fixture("image.png", in: hiddenDir)
        let backupDir = folder.appendingPathComponent("ReDate-20261213-101010-abc123", isDirectory: true)
        try fixture("image.png", in: backupDir)
        let outcome = service.expand([a, folder, a])
        XCTAssertEqual(outcome.entries.map(\.name).sorted(), ["photo_exif.jpg", "video.mp4"])
        XCTAssertEqual(outcome.duplicateCount, 2)
        // Ajout ultérieur à une liste existante : toujours dédupliqué.
        let again = service.expand([folder], existing: outcome.entries)
        XCTAssertTrue(again.entries.isEmpty)
        XCTAssertEqual(again.duplicateCount, 2)
    }

    func testExplicitHiddenFileAllowed() throws {
        let hidden = try fixture("document.txt", as: ".secret.txt")
        XCTAssertEqual(service.expand([hidden]).entries.count, 1)
    }

    func testSymlinksAliasesHardLinksPackagesSpecialFiles() throws {
        let outside = tempDir.appendingPathComponent("Extérieur", isDirectory: true)
        let target = try fixture("photo_exif.jpg", in: outside)
        let folder = tempDir.appendingPathComponent("Sélection", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("lien.jpg"), withDestinationURL: target)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("lien-dossier"), withDestinationURL: outside)
        let hard = try fixture("document.txt", as: "original.txt", in: folder)
        try FileManager.default.linkItem(at: hard, to: outside.appendingPathComponent("lien-physique.txt"))
        let alias = folder.appendingPathComponent("alias.jpg")
        let bookmark = try target.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(bookmark, to: alias)
        let package = folder.appendingPathComponent("Outil.app/Contents", isDirectory: true)
        try fixture("image.png", in: package)
        XCTAssertEqual(mkfifo(folder.appendingPathComponent("tube").path, 0o644), 0)
        let regular = try fixture("video.mov", in: folder)
        let targetHash = try sha(target)

        let outcome = service.expand([folder])
        XCTAssertEqual(outcome.entries.map(\.url.lastPathComponent), [regular.lastPathComponent])
        let reasons = Dictionary(outcome.rejected.map { ($0.name, $0.reason) }, uniquingKeysWith: { a, _ in a })
        XCTAssertTrue(reasons["lien.jpg"]?.contains("Lien symbolique") == true)
        XCTAssertTrue(reasons["lien-dossier"]?.contains("Lien symbolique") == true)
        XCTAssertTrue(reasons["original.txt"]?.contains("liens physiques") == true)
        XCTAssertTrue(reasons["alias.jpg"]?.contains("Alias") == true)
        XCTAssertTrue(reasons["Outil.app"]?.contains("Paquet") == true)
        XCTAssertTrue(reasons["tube"]?.contains("spécial") == true)
        // Dépôt explicite d'un lien ou d'un paquet.
        XCTAssertTrue(service.expand([folder.appendingPathComponent("lien.jpg")]).entries.isEmpty)
        XCTAssertTrue(service.expand([folder.appendingPathComponent("Outil.app")]).entries.isEmpty)
        XCTAssertEqual(try sha(target), targetHash, "aucun fichier externe touché")
    }

    func testLockedReadOnlyAndMissing() throws {
        let locked = try fixture("document.txt", as: "verrouillé.txt")
        try runTool("/usr/bin/chflags", ["uchg", locked.path])
        let readOnly = try fixture("document.txt", as: "lecture-seule.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnly.path)
        let missing = tempDir.appendingPathComponent("absent.jpg")
        let outcome = service.expand([locked, readOnly, missing])
        XCTAssertEqual(outcome.entries.count, 2)
        XCTAssertTrue(outcome.entries[0].issue?.contains("verrouillé") == true)
        XCTAssertTrue(outcome.entries[1].issue?.contains("lecture seule") == true)
        XCTAssertTrue(outcome.rejected.first?.reason.contains("introuvable") == true)
    }

    func testLockedAndReadOnlyAreSkippedWithoutModification() async throws {
        let locked = try fixture("photo_exif.jpg", as: "verrouillé.jpg")
        try runTool("/usr/bin/chflags", ["uchg", locked.path])
        let readOnly = try fixture("photo_exif.jpg", as: "lecture-seule.jpg")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnly.path)
        let before = try [locked, readOnly].map { try FileIdentity.read($0) }
        let entries = service.expand([locked, readOnly]).entries
        let results = await makeProcessor().run(entries: entries, options: options(creation: date("2001-01-01T00:00:00Z"), modification: nil, embedded: true),
                                                session: nil, cancel: CancellationFlag()) { _ in }
        XCTAssertEqual(results.map(\.status), [.skipped, .skipped])
        let after = try [locked, readOnly].map { try FileIdentity.read($0) }
        XCTAssertEqual(after.map(\.finderDates), before.map(\.finderDates))
        XCTAssertEqual(after.map(\.statusChange), before.map(\.statusChange))
    }

    func testUnreadableFolderIsReportedAndBatchLimit() throws {
        let folder = tempDir.appendingPathComponent("Lot", isDirectory: true)
        for i in 0..<6 { try fixture("document.txt", as: "f\(i).txt", in: folder) }
        let limited = service.expand([folder], limit: 5)
        XCTAssertTrue(limited.limitExceeded, "dépassement signalé, jamais tronqué silencieusement")
        let locked = tempDir.appendingPathComponent("Fermé", isDirectory: true)
        try fixture("document.txt", in: locked.appendingPathComponent("Intérieur"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.appendingPathComponent("Intérieur").path)
        let outcome = service.expand([locked])
        XCTAssertTrue(outcome.rejected.contains { $0.reason.contains("non accessible") })
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.appendingPathComponent("Intérieur").path)
    }

    func testUnicodeNamesAreHandled() async throws {
        let url = try fixture("-Été l'an 2019 – 写真 ✓.jpg")
        let outcome = service.expand([url])
        XCTAssertEqual(outcome.entries.first?.name, "-Été l'an 2019 – 写真 ✓.jpg")
        let read = try await ExifToolService.bundled().readDates([url], timeZone: paris)
        XCTAssertEqual(read[url]?.fileType, "JPEG")
        XCTAssertEqual(read[url]?.tags["ExifIFD:DateTimeOriginal"], "2019:05:04 10:11:12")
    }
}
