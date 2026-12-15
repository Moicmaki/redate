import XCTest

/// T01, T29 : interface de l'application compilée (lancement, fenêtre, parcours, clavier).
final class ReDateUITests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ReDateUI-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testLaunchWindowCloseAndReopen() throws {
        let app = Self.makeApp()
        app.launch()
        let window = app.windows["ReDate"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        XCTAssertTrue(window.staticTexts["Déposez vos fichiers ici"].exists)
        XCTAssertTrue(window.staticTexts["Images, vidéos et autres fichiers"].exists)
        XCTAssertTrue(window.buttons["Choisir des fichiers…"].exists)
        XCTAssertTrue(window.descendants(matching: .any)["Choisir un dossier…"].exists)
        XCTAssertTrue(window.staticTexts["Traitement local, sans connexion Internet."].exists)
        // Fermeture puis réouverture via le menu Fichier, sans dupliquer la fenêtre principale.
        window.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground, "l'application reste ouverte")
        app.menuBars.menuBarItems["Fichier"].click()
        app.menuItems["Fenêtre ReDate"].click()
        XCTAssertTrue(app.windows["ReDate"].waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["Fichier"].click()
        app.menuItems["Fenêtre ReDate"].click()
        XCTAssertEqual(app.windows.matching(identifier: "ReDate").count + app.windows.matching(NSPredicate(format: "title == 'ReDate'")).count > 0, true)
        XCTAssertEqual(app.windows.count, 1, "une seule fenêtre principale")
        // Réouverture « Dock » : événement reopen envoyé à l'application déjà lancée.
        app.windows["ReDate"].typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.windows["ReDate"].waitForNonExistence(timeout: 5))
        let appURL = ProcessInfo.processInfo.environment["REDATE_APP"].map { URL(fileURLWithPath: $0) } ?? Self.appURL
        let done = expectation(description: "reopen")
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in done.fulfill() }
        wait(for: [done], timeout: 10)
        XCTAssertTrue(app.windows["ReDate"].waitForExistence(timeout: 5), "fenêtre rouverte via le Dock")
        XCTAssertEqual(app.windows.count, 1)
        app.terminate()
    }

    /// Captures réelles de chaque écran (mode clair puis sombre), jointes au résultat de test.
    func testScreenshotsAllScreensLightAndDark() throws {
        let fixtures = Self.appURL.appendingPathComponent("Contents/PlugIns/ReDateTests.xctest/Contents/Resources/Fixtures")
        for (mode, appearance) in [("clair", "light"), ("sombre", "dark")] {
            let folder = tempDir.appendingPathComponent("Captures-\(mode)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var paths: [String] = []
            for name in ["photo_exif.jpg", "video.mov", "image.heic", "photo.dng", "anim_nue.gif"] {
                let dest = folder.appendingPathComponent(name)
                try FileManager.default.copyItem(at: fixtures.appendingPathComponent(name), to: dest)
                paths.append(dest.path)
            }
            // Accueil.
            let home = Self.makeApp()
            home.launchEnvironment["REDATE_UITEST_APPEARANCE"] = appearance
            home.launch()
            XCTAssertTrue(home.windows["ReDate"].waitForExistence(timeout: 10))
            capture(home, "1-accueil-\(mode)")
            home.terminate()

            let app = Self.makeApp()
            app.launchEnvironment["REDATE_UITEST_APPEARANCE"] = appearance
            app.launchEnvironment["REDATE_UITEST_FILES"] = paths.joined(separator: "\n")
            app.launch()
            let sheet = app.sheets.firstMatch
            XCTAssertTrue(sheet.waitForExistence(timeout: 15))
            XCTAssertTrue(sheet.buttons["Enregistrer"].waitForEnabled(timeout: 15))
            capture(app, "2-configuration-\(mode)")
            let embedded = sheet.checkBoxes["Harmoniser également les dates internes (EXIF, XMP, vidéo)"]
            embedded.click()
            sheet.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -600)
            capture(app, "3-configuration-interne-\(mode)")
            let backup = sheet.checkBoxes["Conserver une copie des originaux"]
            backup.click()
            sheet.buttons["Enregistrer"].click()
            XCTAssertTrue(sheet.buttons["Terminé"].waitForExistence(timeout: 30))
            capture(app, "4-resultat-\(mode)")
            sheet.buttons["Terminé"].click()
            app.terminate()

            // Traitement en cours (lot suffisant pour observer la progression).
            let batch = tempDir.appendingPathComponent("Lot-\(mode)", isDirectory: true)
            try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
            var batchPaths: [String] = []
            for i in 1...25 {
                let dest = batch.appendingPathComponent(String(format: "photo_%02d.jpg", i))
                try FileManager.default.copyItem(at: fixtures.appendingPathComponent("photo_exif.jpg"), to: dest)
                batchPaths.append(dest.path)
            }
            let run = Self.makeApp()
            run.launchEnvironment["REDATE_UITEST_APPEARANCE"] = appearance
            run.launchEnvironment["REDATE_UITEST_FILES"] = batchPaths.joined(separator: "\n")
            run.launch()
            let runSheet = run.sheets.firstMatch
            XCTAssertTrue(runSheet.waitForExistence(timeout: 15))
            XCTAssertTrue(runSheet.buttons.matching(identifier: "Enregistrer").firstMatch.waitForEnabled(timeout: 30))
            runSheet.checkBoxes.matching(identifier: "optionDatesInternes").firstMatch.click()
            runSheet.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -600)
            runSheet.checkBoxes.matching(identifier: "optionCopieOriginaux").firstMatch.click()
            runSheet.buttons.matching(identifier: "Enregistrer").firstMatch.click()
            XCTAssertTrue(runSheet.buttons.matching(identifier: "Arrêter").firstMatch.waitForExistence(timeout: 10))
            capture(run, "5-traitement-\(mode)")
            XCTAssertTrue(runSheet.buttons.matching(identifier: "Terminé").firstMatch.waitForExistence(timeout: 120))
            run.terminate()
        }
    }

    /// Demande une capture de la zone de la fenêtre (et de sa feuille) au script scripts/capture-screens.sh.
    func capture(_ app: XCUIApplication, _ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        var frame = app.windows.firstMatch.frame
        if app.sheets.firstMatch.exists { frame = frame.union(app.sheets.firstMatch.frame) }
        frame = frame.insetBy(dx: -24, dy: -24)
        // Le lanceur de tests est sandboxé : échange via son dossier temporaire.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Captures")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let done = dir.appendingPathComponent("\(name).done")
        try? FileManager.default.removeItem(at: done)
        let request = "\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))"
        try? request.write(to: dir.appendingPathComponent("\(name).request"), atomically: true, encoding: .utf8)
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: done.path) && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
    }

    /// Application testée : celle du projet, ou une autre build (ex. Release livrée) via TEST_RUNNER_REDATE_APP.
    static func makeApp() -> XCUIApplication {
        if let path = ProcessInfo.processInfo.environment["REDATE_APP"], !path.isEmpty {
            return XCUIApplication(url: URL(fileURLWithPath: path))
        }
        return XCUIApplication()
    }

    static var appURL: URL {
        Bundle(for: ReDateUITests.self).bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ReDate.app")
    }

    func exiftool(_ tag: String, _ url: URL) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [Self.appURL.appendingPathComponent("Contents/Resources/ExifTool/exiftool").path, "-config", "", "-api", "QuickTimeUTC=1", "-s3", "-\(tag)", url.path]
        p.environment = ["PATH": "/usr/bin:/bin", "TZ": TimeZone.current.identifier]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testEmbeddedFlowWithoutBackupCreatesNoExtraFiles() throws {
        let fixtures = Self.appURL.appendingPathComponent("Contents/PlugIns/ReDateTests.xctest/Contents/Resources/Fixtures")
        let folder = tempDir.appendingPathComponent("Médias", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let jpg = folder.appendingPathComponent("photo.jpg"), mp4 = folder.appendingPathComponent("clip.mp4")
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("photo_exif.jpg"), to: jpg)
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("video.mp4"), to: mp4)
        let app = Self.makeApp()
        app.launchEnvironment["REDATE_UITEST_FILES"] = jpg.path + "\n" + mp4.path
        app.launch()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 15))
        let time = sheet.textFields["Heure (Création et modification), format heures deux-points minutes deux-points secondes"]
        time.doubleClick()
        time.typeKey("a", modifierFlags: .command)
        time.typeText("08:09:10")
        let embedded = sheet.checkBoxes["Harmoniser également les dates internes (EXIF, XMP, vidéo)"]
        XCTAssertTrue(embedded.waitForEnabled(timeout: 15))
        embedded.click()
        let backup = sheet.checkBoxes["Conserver une copie des originaux"]
        XCTAssertTrue(backup.waitForExistence(timeout: 5))
        sheet.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -600)
        XCTAssertEqual(backup.value as? Int, 1, "cochée par défaut")
        backup.click()
        let warning = sheet.descendants(matching: .any).matching(identifier: "avertissementSansCopie").firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 5), "avertissement affiché")
        XCTAssertTrue(warning.label.contains("retour arrière ne sera pas possible") || (warning.value as? String ?? "").contains("retour arrière"))
        let save = sheet.buttons["Enregistrer"]
        XCTAssertTrue(save.waitForEnabled(timeout: 15))
        save.click()
        XCTAssertTrue(sheet.staticTexts["2 réussis · 0 partiel · 0 échec"].waitForExistence(timeout: 30))
        sheet.buttons["Terminé"].click()
        app.terminate()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["clip.mp4", "photo.jpg"], "aucun fichier de sortie supplémentaire")
        let exif = try exiftool("ExifIFD:DateTimeOriginal", jpg)
        XCTAssertTrue(exif.hasSuffix(" 08:09:10"), exif)
        XCTAssertTrue(try exiftool("XMP-xmp:CreateDate", jpg).contains(" 08:09:10"))
        XCTAssertTrue(try exiftool("QuickTime:CreateDate", mp4).contains(" 08:09:10"))
        XCTAssertTrue(try exiftool("Track1:MediaModifyDate", mp4).contains(" 08:09:10"))
        let comps = Calendar.current.dateComponents([.hour, .minute, .second], from: try jpg.resourceValues(forKeys: [.creationDateKey]).creationDate!)
        XCTAssertEqual([comps.hour, comps.minute, comps.second], [8, 9, 10])
    }

    func testMenus() throws {
        let app = Self.makeApp()
        app.launch()
        XCTAssertTrue(app.windows["ReDate"].waitForExistence(timeout: 10))
        let appMenu = app.menuBars.menuBarItems["ReDate"]
        appMenu.click()
        XCTAssertTrue(app.menuItems["À propos de ReDate"].exists)
        XCTAssertTrue(app.menuItems["Masquer ReDate"].exists)
        XCTAssertTrue(app.menuItems["Quitter ReDate"].exists)
        appMenu.typeKey(.escape, modifierFlags: [])
        app.menuBars.menuBarItems["Fichier"].click()
        XCTAssertTrue(app.menuItems["Ouvrir…"].exists)
        XCTAssertTrue(app.menuItems["Fermer"].exists)
        app.typeKey(.escape, modifierFlags: [])
        app.terminate()
    }

    func testFullFinderFlowInCompiledApp() throws {
        let fixtures = Bundle(for: ReDateUITests.self).resourceURL!
        _ = fixtures
        // Fichier de test créé ici (aucun fichier personnel).
        let file = tempDir.appendingPathComponent("test interface.txt")
        try Data("fichier de test UI".utf8).write(to: file)
        let app = Self.makeApp()
        app.launchEnvironment["REDATE_UITEST_FILES"] = file.path
        app.launch()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 15))
        XCTAssertTrue(sheet.staticTexts["Modifier les dates"].exists)
        XCTAssertTrue(sheet.checkBoxes["Date de création"].exists)
        XCTAssertTrue(sheet.checkBoxes["Date de modification"].exists)
        XCTAssertTrue(sheet.checkBoxes["Utiliser la même date"].exists)
        let timeField = sheet.textFields["Heure (Création et modification), format heures deux-points minutes deux-points secondes"]
        XCTAssertTrue(timeField.exists)
        timeField.doubleClick()
        timeField.typeKey("a", modifierFlags: .command)
        timeField.typeText("12:34:56")
        let save = sheet.buttons["Enregistrer"]
        XCTAssertTrue(save.waitForEnabled(timeout: 15))
        save.click()
        XCTAssertTrue(sheet.staticTexts["1 réussi · 0 partiel · 0 échec"].waitForExistence(timeout: 20))
        XCTAssertTrue(sheet.buttons["Copier le résumé"].exists)
        XCTAssertTrue(sheet.buttons["Afficher dans le Finder"].exists)
        sheet.buttons["Terminé"].click()
        XCTAssertTrue(app.windows["ReDate"].buttons["Choisir des fichiers…"].waitForExistence(timeout: 5))
        let values = try file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let comps = Calendar.current.dateComponents([.hour, .minute, .second], from: values.creationDate!)
        XCTAssertEqual([comps.hour, comps.minute, comps.second], [12, 34, 56])
        XCTAssertEqual(values.creationDate, values.contentModificationDate)
        app.terminate()
    }

    func testCancelLeavesFileUntouchedAndKeyboard() throws {
        let file = tempDir.appendingPathComponent("annuler.txt")
        try Data("x".utf8).write(to: file)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)
        let app = Self.makeApp()
        app.launchEnvironment["REDATE_UITEST_FILES"] = file.path
        app.launch()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 15))
        sheet.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5), "Échap = Annuler")
        let after = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(before[.creationDate] as? Date, after[.creationDate] as? Date)
        XCTAssertEqual(before[.modificationDate] as? Date, after[.modificationDate] as? Date)
        app.terminate()
    }

    /// ⌘Q quitte l'application même lorsque la feuille de configuration est ouverte (aucune écriture en cours).
    func testQuitWithConfigurationSheetOpen() throws {
        let file = tempDir.appendingPathComponent("quitter.txt")
        try Data("x".utf8).write(to: file)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)
        let app = Self.makeApp()
        app.launchEnvironment["REDATE_UITEST_FILES"] = file.path
        app.launch()
        XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 15))
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "⌘Q doit quitter ReDate avec la feuille ouverte")
        let after = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(before[.modificationDate] as? Date, after[.modificationDate] as? Date)
    }

    /// ⌘Q pendant une écriture interne : confirmation, arrêt propre, aucun fichier temporaire ni original abîmé.
    func testQuitDuringProcessingAsksAndStopsCleanly() throws {
        let fixtures = Self.appURL.appendingPathComponent("Contents/PlugIns/ReDateTests.xctest/Contents/Resources/Fixtures")
        let folder = tempDir.appendingPathComponent("Quitter-traitement", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var paths: [String] = []
        for i in 1...25 {
            let dest = folder.appendingPathComponent(String(format: "photo_%02d.jpg", i))
            try FileManager.default.copyItem(at: fixtures.appendingPathComponent("photo_exif.jpg"), to: dest)
            paths.append(dest.path)
        }
        let originalSize = try FileManager.default.attributesOfItem(atPath: paths[0])[.size] as? Int
        let app = Self.makeApp()
        app.launchEnvironment["REDATE_UITEST_FILES"] = paths.joined(separator: "\n")
        app.launch()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 15))
        XCTAssertTrue(sheet.buttons.matching(identifier: "Enregistrer").firstMatch.waitForEnabled(timeout: 30))
        sheet.checkBoxes.matching(identifier: "optionDatesInternes").firstMatch.click()
        sheet.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -600)
        sheet.checkBoxes.matching(identifier: "optionCopieOriginaux").firstMatch.click()
        sheet.buttons.matching(identifier: "Enregistrer").firstMatch.click()
        XCTAssertTrue(sheet.buttons.matching(identifier: "Arrêter").firstMatch.waitForExistence(timeout: 10))
        app.typeKey("q", modifierFlags: .command)
        let stop = app.dialogs.firstMatch.buttons["Arrêter et quitter"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "confirmation demandée pendant l'écriture")
        stop.click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 60), "arrêt propre puis fin de l'application")
        // Aucun fichier étranger dans le dossier ; chaque fichier est un JPEG lisible (traité ou intact).
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(names, paths.map { ($0 as NSString).lastPathComponent }.sorted())
        for path in paths {
            let size = try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int ?? 0
            XCTAssertGreaterThan(size, (originalSize ?? 1) / 2)
            XCTAssertEqual(try exiftool("FileType", URL(fileURLWithPath: path)), "JPEG")
        }
    }
}

extension XCUIElement {
    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if exists && isEnabled { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }
}
