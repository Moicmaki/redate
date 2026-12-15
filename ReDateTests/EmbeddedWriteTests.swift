import XCTest
@testable import ReDate

/// T09–T14, T17, T23, T26, T28, T30 : écriture interne réelle avec l'ExifTool embarqué.
final class EmbeddedWriteTests: ReDateTestCase {
    let creation = ISO8601DateFormatter().date(from: "2023-04-05T06:07:08Z")!     // 08:07:08 à Paris
    let modification = ISO8601DateFormatter().date(from: "2024-01-02T03:04:05Z")! // 04:04:05 à Paris

    func testEngineIsBundledAndRunsWithSystemPerlOnly() async throws {
        let service = ExifToolService.bundled()
        let version = try await service.version()
        XCTAssertEqual(version, "13.68")
        XCTAssertEqual(service.perlURL.path, "/usr/bin/perl")
        XCTAssertTrue(service.scriptURL!.path.hasPrefix(Bundle.main.bundlePath), "moteur dans le paquet de l'application")
        XCTAssertEqual(service.environment(paris)["PATH"], "/usr/bin:/bin", "aucune dépendance Homebrew")
        let lib = service.scriptURL!.deletingLastPathComponent().appendingPathComponent("lib/Image/ExifTool.pm")
        XCTAssertTrue(FileManager.default.fileExists(atPath: lib.path))
    }

    /// Écrit les deux familles et vérifie : statut, tags relus indépendamment, dates Finder, pixels/flux.
    func runFullWrite(_ name: String, expectTags: [String: String], file: StaticString = #filePath, line: UInt = #line) async throws -> ProcessingResult {
        let url = try fixture(name)
        let pixelsBefore = MediaFormat(url: url).isImage ? try decodedPixels(url) : nil
        let streamsBefore = MediaFormat(url: url).isVideo ? try await streamHashes(url) : nil
        let entry = try await readEntries([url])[0]
        let result = await makeProcessor().process(entry, options: options(creation: creation, modification: modification, embedded: true),
                                                   session: nil, cancel: CancellationFlag())
        XCTAssertEqual(result.status, .success, "\(name) : \(result.message)", file: file, line: line)
        for (tag, expected) in expectTags {
            XCTAssertEqual(try independentTag(url, tag), expected, "\(name) \(tag)", file: file, line: line)
        }
        let finder = try statDates(url)
        XCTAssertEqual(finder.birth, Int(creation.timeIntervalSince1970), file: file, line: line)
        XCTAssertEqual(finder.modification, Int(modification.timeIntervalSince1970), file: file, line: line)
        if let pixelsBefore { XCTAssertEqual(try decodedPixels(url), pixelsBefore, "pixels identiques (\(name))", file: file, line: line) }
        if let streamsBefore {
            let after = try await streamHashes(url)
            XCTAssertEqual(after, streamsBefore, "flux encodés identiques (\(name))", file: file, line: line)
        }
        let fixtureNames = Set(try FileManager.default.contentsOfDirectory(atPath: Self.fixturesDirectory.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: tempDir.path).filter { !fixtureNames.contains($0) && $0 != "Support" }
        XCTAssertEqual(leftovers, [], "aucun fichier temporaire laissé", file: file, line: line)
        let rescue = supportDir.appendingPathComponent("Secours")
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: rescue.path)) ?? [], [], "secours supprimé après succès", file: file, line: line)
        return result
    }

    func testJPEGFullEXIFAndXMP() async throws {
        let r = try await runFullWrite("photo_exif.jpg", expectTags: [
            "ExifIFD:DateTimeOriginal": "2023:04:05 08:07:08", "ExifIFD:CreateDate": "2023:04:05 08:07:08",
            "IFD0:ModifyDate": "2024:01:02 04:04:05", "ExifIFD:OffsetTimeOriginal": "+02:00", "ExifIFD:OffsetTime": "+01:00",
            "ExifIFD:SubSecTimeOriginal": "0", "XMP-xmp:CreateDate": "2023:04:05 08:07:08+02:00",
            "XMP-xmp:ModifyDate": "2024:01:02 04:04:05+01:00", "XMP-photoshop:DateCreated": "2023:04:05 08:07:08+02:00",
            "XMP-exif:DateTimeOriginal": "2023:04:05 08:07:08+02:00",
            // Champs non ciblés préservés.
            "XMP-xmp:MetadataDate": "2019:05:06 09:00:00+02:00", "GPS:GPSDateStamp": "2019:05:04", "IFD0:Orientation": "Rotate 90 CW",
            "IFD0:Make": "ReDateTest", "IFD0:Copyright": "Domaine public (fixture)", "XMP-dc:Title": "Fixture ReDate",
        ])
        XCTAssertTrue(r.embeddedTags.count >= 10)
    }

    func testJPEGAndTIFFWithoutEXIFGetFieldsAdded() async throws {
        let r = try await runFullWrite("photo_sans_exif.jpg", expectTags: [
            "ExifIFD:DateTimeOriginal": "2023:04:05 08:07:08", "ExifIFD:CreateDate": "2023:04:05 08:07:08",
            "IFD0:ModifyDate": "2024:01:02 04:04:05", "ExifIFD:OffsetTimeOriginal": "+02:00",
        ])
        XCTAssertTrue(r.embeddedTags.allSatisfy(\.added))
        _ = try await runFullWrite("image_sans_exif.tiff", expectTags: ["ExifIFD:DateTimeOriginal": "2023:04:05 08:07:08", "IFD0:ModifyDate": "2024:01:02 04:04:05"])
        _ = try await runFullWrite("image.tif", expectTags: ["ExifIFD:CreateDate": "2023:04:05 08:07:08", "IFD0:Orientation": "Horizontal (normal)"])
    }

    func testPNG() async throws {
        let r = try await runFullWrite("image.png", expectTags: [
            "ExifIFD:DateTimeOriginal": "2023:04:05 08:07:08", "XMP-xmp:CreateDate": "2023:04:05 08:07:08+02:00",
            "PNG:ModifyDate": "2024:01:02 03:04:05", // UTC
        ])
        XCTAssertTrue(r.ignoredFields.contains { $0.hasPrefix("IFD0:ModifyDate") }, "champ absent signalé")
    }

    func testHEICHEIFWebP() async throws {
        for name in ["image.heic", "image.heif", "image.webp"] {
            _ = try await runFullWrite(name, expectTags: [
                "ExifIFD:DateTimeOriginal": "2023:04:05 08:07:08", "ExifIFD:CreateDate": "2023:04:05 08:07:08",
                "IFD0:ModifyDate": "2024:01:02 04:04:05",
            ])
        }
        XCTAssertEqual(try independentTag(tempDir.appendingPathComponent("image.webp"), "XMP-xmp:CreateDate"), "2023:04:05 08:07:08+02:00")
    }

    func testGIFWithXMPAndWithout() async throws {
        _ = try await runFullWrite("anim.gif", expectTags: [
            "XMP-xmp:CreateDate": "2023:04:05 08:07:08+02:00", "XMP-xmp:ModifyDate": "2024:01:02 04:04:05+01:00",
        ])
        let url = try fixture("anim_nue.gif")
        let hash = try sha(url)
        let entry = try await readEntries([url])[0]
        let r = await makeProcessor().process(entry, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .partial)
        XCTAssertTrue(r.message.contains("Finder uniquement"))
        XCTAssertEqual(try sha(url), hash, "contenu inchangé")
    }

    func testQuickTimeMP4MOVM4VUTCAndAllTracks() async throws {
        for name in ["video.mp4", "video.mov", "video.m4v", "video_multipistes.mp4"] {
            var expected = [
                "QuickTime:CreateDate": "2023:04:05 08:07:08+02:00", "QuickTime:ModifyDate": "2024:01:02 04:04:05+01:00",
                "Track1:TrackCreateDate": "2023:04:05 08:07:08+02:00", "Track1:MediaModifyDate": "2024:01:02 04:04:05+01:00",
                "Track2:TrackModifyDate": "2024:01:02 04:04:05+01:00",
            ]
            if name == "video_multipistes.mp4" { expected["Track3:MediaCreateDate"] = "2023:04:05 08:07:08+02:00" }
            if name == "video.mov" {
                expected["Keys:CreationDate"] = "2023:04:05 08:07:08+02:00"
                expected["XMP-xmp:CreateDate"] = "2023:04:05 08:07:08+02:00"
            }
            _ = try await runFullWrite(name, expectTags: expected)
            // Valeur stockée en UTC (lecture sans conversion).
            let raw = try runTool("/usr/bin/perl", [Bundle.main.url(forResource: "exiftool", withExtension: nil, subdirectory: "ExifTool")!.path,
                                                     "-config", "", "-s3", "-QuickTime:CreateDate", tempDir.appendingPathComponent(name).path],
                                  env: ["PATH": "/usr/bin:/bin", "TZ": "America/New_York"])
            XCTAssertEqual(raw.out.trimmingCharacters(in: .whitespacesAndNewlines), "2023:04:05 06:07:08", "UTC (\(name))")
        }
    }

    func testFinderOnlyFormatsArePartialWhenEmbeddedRequested() async throws {
        for name in ["photo.dng", "photo.cr2", "video.avi", "video.mkv", "video.webm", "document.txt"] {
            let url = try fixture(name)
            let hash = try sha(url)
            let entry = try entry(url)
            let r = await makeProcessor().process(entry, options: options(creation: creation, modification: modification, embedded: true), session: nil, cancel: CancellationFlag())
            XCTAssertEqual(r.status, .partial, name)
            XCTAssertTrue(r.message.hasPrefix("Partiel — Finder uniquement"), r.message)
            XCTAssertEqual(try sha(url), hash, "contenu binaire inchangé (\(name))")
            XCTAssertEqual(try statDates(url).birth, Int(creation.timeIntervalSince1970))
        }
    }

    func testCreationOnlyModificationOnlyAndBoth() async throws {
        // Création interne seule : dates de modification internes et Finder préservées.
        let a = try fixture("photo_exif.jpg", as: "creation.jpg")
        let aFinder = try FileDateService().read(a)
        var entry = try await readEntries([a])[0]
        var r = await makeProcessor().process(entry, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .success, r.message)
        XCTAssertEqual(try independentTag(a, "ExifIFD:DateTimeOriginal"), "2023:04:05 08:07:08")
        XCTAssertEqual(try independentTag(a, "IFD0:ModifyDate"), "2019:05:05 08:00:00")
        XCTAssertEqual(try independentTag(a, "ExifIFD:SubSecTime"), "45", "sous-seconde du champ non sélectionné préservée")
        XCTAssertEqual(try independentTag(a, "ExifIFD:OffsetTime"), "+02:00")
        XCTAssertEqual(try FileDateService().read(a).modification, aFinder.modification, "modification Finder restaurée")

        // Modification interne seule.
        let b = try fixture("video.mov", as: "modification.mov")
        let bFinder = try FileDateService().read(b)
        entry = try await readEntries([b])[0]
        r = await makeProcessor().process(entry, options: options(creation: nil, modification: modification, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .success, r.message)
        XCTAssertEqual(try independentTag(b, "QuickTime:ModifyDate"), "2024:01:02 04:04:05+01:00")
        XCTAssertEqual(try independentTag(b, "QuickTime:CreateDate"), "2015:07:08 11:10:11+02:00")
        XCTAssertEqual(try independentTag(b, "Keys:CreationDate"), "2015:07:08 11:10:11+02:00")
        XCTAssertEqual(try FileDateService().read(b).creation, bFinder.creation, "création Finder restaurée")
    }

    func testUnicodeDashNameEmbeddedWrite() async throws {
        _ = try await runFullWrite("-Été l'an 2019 – 写真 ✓.jpg", expectTags: ["ExifIFD:DateTimeOriginal": "2023:04:05 08:07:08"])
    }

    func testProvenanceSignedFileIsExcluded() async throws {
        let url = try fixture("photo_c2pa.jpg")
        let hash = try sha(url)
        let entry = try await readEntries([url])[0]
        XCTAssertTrue(entry.embedded.metadata?.provenanceDetected == true)
        let r = await makeProcessor().process(entry, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .partial)
        XCTAssertTrue(r.message.contains("C2PA"))
        XCTAssertEqual(try sha(url), hash, "aucune écriture interne")
    }

    func testExtensionMismatchIsFinderOnly() async throws {
        let url = try fixture("image.png", as: "faux.jpg")
        let hash = try sha(url)
        let entry = try await readEntries([url])[0]
        let r = await makeProcessor().process(entry, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .partial)
        XCTAssertTrue(r.message.contains("PNG"))
        XCTAssertEqual(try sha(url), hash)
    }

    func testAttributesXattrsFinderTagsACLResourceForkPreserved() async throws {
        let url = try fixture("photo_exif.jpg")
        let tagsXattr = "com.apple.metadata:_kMDItemUserTags"
        let plist = try PropertyListSerialization.data(fromPropertyList: ["Rouge\n6", "Projet"], format: .binary, options: 0)
        XCTAssertEqual(setxattr(url.path, tagsXattr, (plist as NSData).bytes, plist.count, 0, 0), 0)
        let fork = Data("ressource".utf8)
        XCTAssertEqual(setxattr(url.path, "com.apple.ResourceFork", (fork as NSData).bytes, fork.count, 0, 0), 0)
        XCTAssertEqual(setxattr(url.path, "fr.redate.test", "valeur", 6, 0, 0), 0)
        try runTool("/bin/chmod", ["+a", "everyone allow readattr", url.path])
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        let before = try FileAttributeSnapshot.read(url)
        XCTAssertFalse(before.acl.isEmpty)
        let entry = try await readEntries([url])[0]
        let r = await makeProcessor().process(entry, options: options(creation: creation, modification: modification, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .success, r.message)
        let after = try FileAttributeSnapshot.read(url)
        XCTAssertEqual(after.xattrs[tagsXattr], plist)
        XCTAssertEqual(after.xattrs["com.apple.ResourceFork"], fork)
        XCTAssertEqual(after.xattrs["fr.redate.test"], Data("valeur".utf8))
        XCTAssertEqual(after.mode, 0o640)
        XCTAssertEqual(after.acl, before.acl)
        try runTool("/bin/chmod", ["-a", "everyone allow readattr", url.path])
        // Profil ICC, orientation et GPS conservés.
        XCTAssertEqual(try independentTag(url, "ICC_Profile:ProfileDescription"), try independentTag(Self.fixturesDirectory.appendingPathComponent("photo_exif.jpg"), "ICC_Profile:ProfileDescription"))
        XCTAssertEqual(try independentTag(url, "GPS:GPSLatitude"), try independentTag(Self.fixturesDirectory.appendingPathComponent("photo_exif.jpg"), "GPS:GPSLatitude"))
    }

    func testEngineMissingKeepsFinderAvailable() async throws {
        let missing = ExifToolService(perlURL: URL(fileURLWithPath: "/nonexistent/perl"), scriptURL: ExifToolService.bundled().scriptURL)
        do { _ = try await missing.version(); XCTFail("doit échouer") } catch {
            XCTAssertTrue(ReDateError.text(for: error).contains("Perl"))
        }
        let noScript = ExifToolService(perlURL: URL(fileURLWithPath: "/usr/bin/perl"), scriptURL: nil)
        do { _ = try await noScript.version(); XCTFail("doit échouer") } catch {
            XCTAssertTrue(ReDateError.text(for: error).contains("absent"))
        }
        // Finder seul reste disponible.
        let url = try fixture("photo_exif.jpg")
        let r = makeProcessor(exifTool: missing).processFinderOnly(try entry(url), options: options(creation: creation, modification: nil), partialReason: nil, ignored: [])
        XCTAssertEqual(r.status, .success)
    }

    func testLyingEngineIsCaughtByVerification() async throws {
        // Moteur factice qui annonce un succès sans rien écrire : aucune réussite interne fictive.
        let fake = tempDir.appendingPathComponent("faux-moteur")
        try FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
        let realScript = ExifToolService.bundled().scriptURL!.path
        let script = fake.appendingPathComponent("exiftool")
        try """
        my $real = '\(realScript)';
        if (grep { $_ eq '-overwrite_original_in_place' } @ARGV) { print "    1 image files updated\\n"; exit 0; }
        exec('/usr/bin/perl', $real, @ARGV);
        """.write(to: script, atomically: true, encoding: .utf8)
        let liar = ExifToolService(perlURL: URL(fileURLWithPath: "/usr/bin/perl"), scriptURL: script)
        let url = try fixture("photo_exif.jpg")
        let hash = try sha(url)
        let finder = try FileDateService().read(url)
        let entry = try await readEntries([url])[0]
        let r = await makeProcessor(exifTool: liar).process(entry, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.message.contains("non conformes"), r.message)
        XCTAssertTrue(r.canRetryFinderOnly)
        XCTAssertEqual(try sha(url), hash, "original intact")
        XCTAssertEqual(try FileDateService().read(url), finder, "Finder non appliqué silencieusement")
    }

    func testFailingEngineProcessError() async throws {
        let fake = tempDir.appendingPathComponent("moteur-erreur")
        try FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
        let script = fake.appendingPathComponent("exiftool")
        let realScript = ExifToolService.bundled().scriptURL!.path
        try """
        my $real = '\(realScript)';
        if (grep { $_ eq '-overwrite_original_in_place' } @ARGV) { print STDERR "Error: simulated failure\\n"; exit 1; }
        exec('/usr/bin/perl', $real, @ARGV);
        """.write(to: script, atomically: true, encoding: .utf8)
        let broken = ExifToolService(perlURL: URL(fileURLWithPath: "/usr/bin/perl"), scriptURL: script)
        let url = try fixture("video.mp4")
        let hash = try sha(url)
        let entry = try await readEntries([url])[0]
        let r = await makeProcessor(exifTool: broken).process(entry, options: options(creation: creation, modification: nil, embedded: true), session: nil, cancel: CancellationFlag())
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.message.contains("refusé"), r.message)
        XCTAssertEqual(try sha(url), hash)
    }
}
