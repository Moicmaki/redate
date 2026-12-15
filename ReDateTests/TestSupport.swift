import XCTest
import CryptoKit
import AVFoundation
import ImageIO
import CoreGraphics
@testable import ReDate

final class FixtureToken {}

/// Base commune : chaque test travaille dans un répertoire temporaire propre, sur des copies de fixtures.
class ReDateTestCase: XCTestCase {
    var tempDir: URL!
    var supportDir: URL!
    let paris = TimeZone(identifier: "Europe/Paris")!

    static var fixturesDirectory: URL {
        Bundle(for: FixtureToken.self).resourceURL!.appendingPathComponent("Fixtures", isDirectory: true)
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReDateTests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        supportDir = tempDir.appendingPathComponent("Support", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            _ = try? runTool("/usr/bin/chflags", ["-R", "nouchg", tempDir.path])
            _ = try? runTool("/bin/chmod", ["-RN", tempDir.path])
            _ = try? runTool("/bin/chmod", ["-R", "u+rwx", tempDir.path])
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    /// Copie une fixture dans le répertoire de test (jamais de fichier personnel).
    @discardableResult
    func fixture(_ name: String, as newName: String? = nil, in folder: URL? = nil) throws -> URL {
        let dir = folder ?? tempDir!
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let destination = dir.appendingPathComponent(newName ?? name)
        try FileManager.default.copyItem(at: Self.fixturesDirectory.appendingPathComponent(name), to: destination)
        return destination
    }

    func sha(_ url: URL) throws -> String { try BackupService.sha256(of: url) }

    /// Égalité de dates Finder à la microseconde près (Foundation écrit les dates en µs).
    func assertSameDates(_ a: FinderDates, _ b: FinderDates, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.creation.timeIntervalSince1970, b.creation.timeIntervalSince1970, accuracy: 0.001, "création", file: file, line: line)
        XCTAssertEqual(a.modification.timeIntervalSince1970, b.modification.timeIntervalSince1970, accuracy: 0.001, "modification", file: file, line: line)
    }

    func date(_ iso: String) -> Date {
        let f = ISO8601DateFormatter()
        return f.date(from: iso)!
    }

    func makeProcessor(exifTool: ExifToolService = .bundled()) -> BatchProcessor {
        BatchProcessor(exifTool: exifTool, dates: FileDateService(), backups: BackupService(supportDirectory: supportDir))
    }

    func entry(_ url: URL) throws -> FileEntry {
        FileEntry(url: url, identity: try FileIdentity.read(url))
    }

    /// Entrées avec dates internes lues (comme à l'ouverture de la feuille).
    func readEntries(_ urls: [URL], tz: TimeZone? = nil) async throws -> [FileEntry] {
        let zone = tz ?? paris
        var entries = try urls.map { try entry($0) }
        let toRead = entries.filter { $0.format.supportsEmbedded }.map(\.url)
        let read = try await ExifToolService.bundled().readDates(toRead, timeZone: zone)
        for i in entries.indices where entries[i].format.supportsEmbedded {
            entries[i].embedded = read[entries[i].url].map { .read($0) } ?? .failed("?")
        }
        return entries
    }

    func options(creation: Date?, modification: Date?, embedded: Bool = false, keepBackup: Bool = false,
                 tz: TimeZone? = nil) -> DateOptions {
        DateOptions(creationDate: creation, modificationDate: modification, timeZone: tz ?? paris,
                    includeEmbedded: embedded, keepBackup: keepBackup, backupRoot: tempDir.appendingPathComponent("Sauvegardes"))
    }

    // MARK: Outils indépendants de l'application

    @discardableResult
    func runTool(_ path: String, _ args: [String], env: [String: String]? = nil) throws -> (status: Int32, out: String, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let env { p.environment = env }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
    }

    /// Lecture indépendante (processus ExifTool séparé) d'un champ.
    func independentTag(_ url: URL, _ tag: String, tz: String = "Europe/Paris") throws -> String? {
        let script = Bundle.main.url(forResource: "exiftool", withExtension: nil, subdirectory: "ExifTool")!.path
        let r = try runTool("/usr/bin/perl", [script, "-config", "", "-api", "QuickTimeUTC=1", "-s3", "-\(tag)", url.path],
                            env: ["PATH": "/usr/bin:/bin", "TZ": tz])
        let v = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    /// Dates Finder lues par /usr/bin/stat (secondes epoch : naissance, modification).
    func statDates(_ url: URL) throws -> (birth: Int, modification: Int) {
        let r = try runTool("/usr/bin/stat", ["-f", "%B %m", url.path])
        let parts = r.out.split(separator: " ").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return (parts[0], parts[1])
    }

    /// Pixels décodés rendus en RGBA 8 bits (décodage indépendant).
    func decodedPixels(_ url: URL) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        var all = Data()
        for i in 0..<CGImageSourceGetCount(source) {
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, i, nil))
            let w = image.width, h = image.height
            var buffer = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = try XCTUnwrap(CGContext(data: &buffer, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            all.append(contentsOf: buffer)
        }
        return all
    }

    /// Empreinte des échantillons encodés de chaque piste (lecture « passthrough », sans décodage).
    func streamHashes(_ url: URL) async throws -> [String] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.load(.tracks)
        var hashes: [String] = []
        for track in tracks {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            XCTAssertTrue(reader.startReading())
            var hasher = SHA256()
            var samples = 0
            while let buffer = output.copyNextSampleBuffer() {
                if let block = CMSampleBufferGetDataBuffer(buffer) {
                    let length = CMBlockBufferGetDataLength(block)
                    var bytes = [UInt8](repeating: 0, count: length)
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes)
                    hasher.update(data: bytes)
                    samples += 1
                }
            }
            XCTAssertEqual(reader.status, .completed)
            hashes.append("\(track.mediaType.rawValue):\(samples):" + hasher.finalize().map { String(format: "%02x", $0) }.joined())
        }
        return hashes
    }
}

/// Compteur partagé pour les callbacks de progression.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func increment() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}
