import XCTest
@testable import ReDate

/// Mapping des tags, construction des arguments, parsing JSON, vérification, classification, compteurs.
final class PlannerTests: XCTestCase {
    let paris = TimeZone(identifier: "Europe/Paris")!
    let created = ISO8601DateFormatter().date(from: "2024-07-14T08:05:09Z")!
    let modified = ISO8601DateFormatter().date(from: "2024-12-01T09:00:00Z")!

    func keys(_ outcome: PlanOutcome) -> [String] { outcome.plan?.writes.map(\.key) ?? [] }

    func testJPEGWithoutEXIFCreatesStandardFields() {
        let meta = EmbeddedMetadata(fileType: "JPEG")
        let outcome = EmbeddedPlanner.plan(format: .jpeg, metadata: meta, creation: created, modification: nil, timeZone: paris)
        XCTAssertEqual(Set(keys(outcome)), ["ExifIFD:DateTimeOriginal", "ExifIFD:OffsetTimeOriginal", "ExifIFD:CreateDate", "ExifIFD:OffsetTimeDigitized"])
        XCTAssertTrue(outcome.plan!.writes.allSatisfy(\.added))
        let dto = outcome.plan!.writes.first { $0.key == "ExifIFD:DateTimeOriginal" }!
        XCTAssertEqual(dto.value, "2024:07:14 10:05:09")
        XCTAssertEqual(outcome.plan!.writes.first { $0.key == "ExifIFD:OffsetTimeOriginal" }!.value, "+02:00")
        XCTAssertFalse(keys(outcome).contains("IFD0:ModifyDate"), "modification non sélectionnée")
        XCTAssertTrue(outcome.plan!.ignored.contains { $0.hasPrefix("XMP-xmp:CreateDate") }, "XMP absent : non créé")
    }

    func testExistingFieldsAndSubSecondNormalisation() {
        let meta = EmbeddedMetadata(fileType: "JPEG", tags: [
            "ExifIFD:DateTimeOriginal": "2019:05:04 10:11:12", "ExifIFD:CreateDate": "2019:05:04 10:11:12",
            "IFD0:ModifyDate": "2019:05:05 08:00:00", "ExifIFD:SubSecTimeOriginal": "123", "ExifIFD:OffsetTime": "+02:00",
            "XMP-xmp:CreateDate": "2019:05:04 10:11:12+02:00", "XMP-photoshop:DateCreated": "2019:05:04 10:11:12+02:00",
        ])
        let outcome = EmbeddedPlanner.plan(format: .jpeg, metadata: meta, creation: created, modification: modified, timeZone: paris)
        let plan = outcome.plan!
        XCTAssertEqual(plan.writes.first { $0.key == "ExifIFD:SubSecTimeOriginal" }?.value, "0")
        XCTAssertNil(plan.writes.first { $0.key == "ExifIFD:SubSecTimeDigitized" }, "sous-seconde absente non ajoutée")
        XCTAssertEqual(plan.writes.first { $0.key == "IFD0:ModifyDate" }?.value, "2024:12:01 10:00:00")
        XCTAssertEqual(plan.writes.first { $0.key == "ExifIFD:OffsetTime" }?.value, "+01:00")
        XCTAssertEqual(plan.writes.first { $0.key == "XMP-photoshop:DateCreated" }?.value, "2024:07:14 10:05:09+02:00")
        XCTAssertNil(plan.writes.first { $0.key == "XMP-xmp:ModifyDate" }, "XMP absent non créé")
        XCTAssertFalse(plan.writes.contains { $0.key.contains("MetadataDate") || $0.key.contains("GPS") })
        XCTAssertEqual(Set(plan.writes.map(\.key)).count, plan.writes.count, "aucun doublon")
    }

    func testPNGModifyDateIsUTC() {
        let meta = EmbeddedMetadata(fileType: "PNG", tags: ["PNG:ModifyDate": "2017:06:07 08:09:10"])
        let plan = EmbeddedPlanner.plan(format: .png, metadata: meta, creation: nil, modification: modified, timeZone: paris).plan!
        XCTAssertEqual(plan.writes.map(\.key), ["PNG:ModifyDate"])
        XCTAssertEqual(plan.writes[0].value, "2024:12:01 09:00:00")
        XCTAssertEqual(plan.writes[0].encoding, .utcWallClock)
    }

    func testQuickTimeAllTrackInstances() {
        let meta = EmbeddedMetadata(fileType: "MP4", tags: [
            "QuickTime:CreateDate": "x", "QuickTime:ModifyDate": "x",
            "Track1:TrackCreateDate": "x", "Track2:TrackCreateDate": "x", "Track10:TrackCreateDate": "x",
            "Track1:MediaModifyDate": "x", "Track2:MediaModifyDate": "x", "Keys:CreationDate": "x",
        ])
        let plan = EmbeddedPlanner.plan(format: .mp4, metadata: meta, creation: created, modification: modified, timeZone: paris).plan!
        let k = plan.writes.map(\.key)
        XCTAssertEqual(k.filter { $0.hasSuffix(":TrackCreateDate") }, ["Track1:TrackCreateDate", "Track2:TrackCreateDate", "Track10:TrackCreateDate"])
        XCTAssertTrue(k.contains("Track2:MediaModifyDate"))
        XCTAssertTrue(k.contains("Keys:CreationDate"))
        XCTAssertEqual(plan.writes.first { $0.key == "QuickTime:CreateDate" }?.value, "2024:07:14 10:05:09+02:00")
        // Modification seule : aucune date de création touchée.
        let modOnly = EmbeddedPlanner.plan(format: .mov, metadata: meta, creation: nil, modification: modified, timeZone: paris).plan!
        XCTAssertFalse(modOnly.writes.contains { $0.key.contains("Create") || $0.key.contains("Creation") })
    }

    func testQuickTimeRangeLimit() {
        let meta = EmbeddedMetadata(fileType: "MOV", tags: ["QuickTime:CreateDate": "x"])
        let old = ISO8601DateFormatter().date(from: "1850-01-01T00:00:00Z")!
        let outcome = EmbeddedPlanner.plan(format: .mov, metadata: meta, creation: old, modification: nil, timeZone: paris)
        guard case .notApplicable(_, let ignored) = outcome else { return XCTFail("hors plage") }
        XCTAssertTrue(ignored.contains { $0.contains("1904–2040") })
    }

    func testNotApplicableCases() {
        let any = EmbeddedMetadata(fileType: "JPEG", tags: ["ExifIFD:DateTimeOriginal": "x"])
        for format in [MediaFormat.raw, .avi, .mkv, .webm, .other] {
            guard case .notApplicable = EmbeddedPlanner.plan(format: format, metadata: any, creation: created, modification: nil, timeZone: paris) else {
                return XCTFail("\(format) doit être Finder uniquement")
            }
        }
        let provenance = EmbeddedMetadata(fileType: "JPEG", tags: [:], provenanceDetected: true)
        guard case .notApplicable(let r1, _) = EmbeddedPlanner.plan(format: .jpeg, metadata: provenance, creation: created, modification: nil, timeZone: paris) else { return XCTFail() }
        XCTAssertTrue(r1.contains("C2PA"))
        let mismatch = EmbeddedMetadata(fileType: "PNG")
        guard case .notApplicable(let r2, _) = EmbeddedPlanner.plan(format: .jpeg, metadata: mismatch, creation: created, modification: nil, timeZone: paris) else { return XCTFail() }
        XCTAssertTrue(r2.contains("PNG"))
        let gifNoXMP = EmbeddedMetadata(fileType: "GIF")
        guard case .notApplicable = EmbeddedPlanner.plan(format: .gif, metadata: gifNoXMP, creation: created, modification: modified, timeZone: paris) else { return XCTFail() }
        guard case .notApplicable = EmbeddedPlanner.plan(format: .jpeg, metadata: nil, creation: created, modification: nil, timeZone: paris) else { return XCTFail() }
    }

    func testVerifyDetectsMismatches() {
        let writes = [
            TagWrite(key: "ExifIFD:DateTimeOriginal", value: "2024:07:14 10:05:09", encoding: .localWallClock, added: false, expected: created),
            TagWrite(key: "XMP-xmp:CreateDate", value: "2024:07:14 10:05:09+02:00", encoding: .withOffset, added: false, expected: created),
            TagWrite(key: "ExifIFD:SubSecTimeOriginal", value: "0", encoding: .subSecond, added: false, expected: created),
        ]
        let good = ["ExifIFD:DateTimeOriginal": "2024:07:14 10:05:09", "XMP-xmp:CreateDate": "2024:07:14 08:05:09Z", "ExifIFD:SubSecTimeOriginal": "0"]
        XCTAssertEqual(EmbeddedPlanner.verify(writes, readBack: good, timeZone: paris), [])
        var bad = good
        bad["XMP-xmp:CreateDate"] = "2024:07:14 10:05:09+01:00"
        bad.removeValue(forKey: "ExifIFD:DateTimeOriginal")
        XCTAssertEqual(EmbeddedPlanner.verify(writes, readBack: bad, timeZone: paris).count, 2)
    }

    func testIntegrityChecker() {
        let plan = EmbeddedPlan(writes: [TagWrite(key: "ExifIFD:DateTimeOriginal", value: "", encoding: .localWallClock, added: false, expected: created)])
        let before = ["ExifIFD:DateTimeOriginal": "a", "IFD0:Orientation": "6", "GPS:GPSLatitude": "48", "Composite:X": "1", "IFD0:StripOffsets": "10"]
        var after = before
        after["ExifIFD:DateTimeOriginal"] = "b"
        after["Composite:X"] = "2"
        after["IFD0:StripOffsets"] = "30"
        XCTAssertEqual(IntegrityChecker.differences(before: before, after: after, plan: plan), [])
        after["IFD0:Orientation"] = "1"
        after.removeValue(forKey: "GPS:GPSLatitude")
        after["XMP-dc:Title"] = "nouveau"
        let diffs = IntegrityChecker.differences(before: before, after: after, plan: plan)
        XCTAssertEqual(diffs.sorted(), ["GPS:GPSLatitude supprimé", "IFD0:Orientation modifié", "XMP-dc:Title ajouté"])
        XCTAssertFalse(IntegrityChecker.isStructural("ExifIFD:OffsetTimeOriginal"))
    }

    func testArgumentsAreStructuredAndSafe() throws {
        let service = ExifToolService.bundled()
        let url = URL(fileURLWithPath: "/tmp/-Été l'an \"2019\" – 写真.jpg")
        let read = try service.readArguments(for: [url])
        XCTAssertEqual(Array(read[1...2]), ["-config", ""], "-config vide en premier")
        XCTAssertEqual(read.last, url.path, "chemin absolu, argument séparé")
        let writes = [TagWrite(key: "ExifIFD:DateTimeOriginal", value: "2024:07:14 10:05:09", encoding: .localWallClock, added: false, expected: created)]
        let write = try service.writeArguments(writes, to: url)
        XCTAssertEqual(Array(write[1...2]), ["-config", ""])
        XCTAssertTrue(write.contains("-ExifIFD:DateTimeOriginal=2024:07:14 10:05:09"))
        XCTAssertTrue(write.contains("-overwrite_original_in_place"))
        for forbidden in ["-all=", "-m", "-overwrite_original", "-AllDates", "-q"] {
            XCTAssertFalse(write.contains(forbidden), forbidden)
        }
        XCTAssertFalse(write.contains { $0.contains("*") }, "aucun wildcard d'écriture")
        XCTAssertEqual(write.last, url.path)
        XCTAssertTrue(TagCatalog.readArguments.contains("-TrackCreateDate"))
    }

    func testJSONParsing() throws {
        let json = #"[{"SourceFile":"/a.jpg","ExifIFD:SubSecTime":45,"IFD0:XResolution":72.5,"XMP-dc:Subject":["a","b"],"File:FileType":"JPEG","JUMBF:JUMDLabel":"c2pa"}]"#
        let records = try ExifToolService.parseJSON(Data(json.utf8))
        XCTAssertEqual(records[0]["ExifIFD:SubSecTime"], "45")
        XCTAssertEqual(records[0]["IFD0:XResolution"], "72.5")
        XCTAssertEqual(records[0]["XMP-dc:Subject"], "a, b")
        let meta = ExifToolService.metadata(from: records[0])
        XCTAssertEqual(meta.fileType, "JPEG")
        XCTAssertTrue(meta.provenanceDetected)
        XCTAssertNil(meta.tags["File:FileType"])
        XCTAssertEqual(try ExifToolService.parseJSON(Data()).count, 0)
        XCTAssertThrowsError(try ExifToolService.parseJSON(Data("pas du json".utf8)))
    }

    func testFormatClassificationByExtension() {
        XCTAssertEqual(MediaFormat(url: URL(fileURLWithPath: "/a.JPG")), .jpeg)
        XCTAssertEqual(MediaFormat(url: URL(fileURLWithPath: "/a.tif")), .tiff)
        XCTAssertEqual(MediaFormat(url: URL(fileURLWithPath: "/a.CR3")), .raw)
        XCTAssertEqual(MediaFormat(url: URL(fileURLWithPath: "/a.webm")), .webm)
        XCTAssertEqual(MediaFormat(url: URL(fileURLWithPath: "/a")), .other)
        XCTAssertTrue(MediaFormat.jpeg.createsMissingEXIF)
        XCTAssertFalse(MediaFormat.png.createsMissingEXIF)
    }

    func testErrorClassification() {
        XCTAssertEqual(ReDateError.text(for: ReDateError.posix(ENOENT)), "Fichier introuvable (déplacé ou supprimé).")
        XCTAssertEqual(ReDateError.text(for: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))), "Espace disque insuffisant.")
        XCTAssertEqual(ReDateError.text(for: CocoaError(.fileWriteNoPermission)), "Permission refusée par macOS.")
    }

    func testSummaryCountsAndFrenchPlurals() {
        let url = URL(fileURLWithPath: "/x")
        var results = (0..<16).map { _ in ProcessingResult(id: UUID(), url: url, status: .success, message: "") }
        results.append(ProcessingResult(id: UUID(), url: url, status: .partial, message: ""))
        results.append(ProcessingResult(id: UUID(), url: url, status: .failed, message: ""))
        results.append(ProcessingResult(id: UUID(), url: url, status: .cancelled, message: ""))
        let s = ResultSummary(results)
        XCTAssertEqual(s.headline, "16 réussis · 1 partiel · 1 échec")
        XCTAssertEqual(s.secondary, "1 non traité")
        XCTAssertEqual(ProcessingStatus.allCases.map { s.count($0) }.reduce(0, +), s.total)
    }
}
