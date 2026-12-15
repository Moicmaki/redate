import Foundation
import Darwin

// MARK: - Annulation et exécution de processus

/// Drapeau d'annulation partagé entre l'interface et le traitement.
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func cancel() { lock.lock(); value = true; lock.unlock() }
}

struct ProcessOutput: Sendable {
    var status: Int32
    var stdout: Data
    var stderr: Data
    var timedOut = false
    var cancelled = false
    var truncated = false
    var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    var stderrText: String { String(decoding: stderr, as: UTF8.self) }
}

/// Exécute un exécutable avec des arguments structurés (jamais via un shell).
enum ProcessRunner {
    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private(set) var truncated = false
        let limit: Int
        init(limit: Int) { self.limit = limit }
        func append(_ chunk: Data) {
            lock.lock(); defer { lock.unlock() }
            let room = limit - data.count
            if room <= 0 { truncated = true; return }
            if chunk.count > room { data.append(chunk.prefix(room)); truncated = true } else { data.append(chunk) }
        }
        var value: Data { lock.lock(); defer { lock.unlock() }; return data }
    }

    static func run(_ executable: URL, _ arguments: [String], environment: [String: String],
                    timeout: TimeInterval, cancel: CancellationFlag? = nil,
                    outputLimit: Int = 64 << 20) async throws -> ProcessOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try runBlocking(executable, arguments, environment: environment,
                                                                   timeout: timeout, cancel: cancel, outputLimit: outputLimit))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func runBlocking(_ executable: URL, _ arguments: [String], environment: [String: String],
                            timeout: TimeInterval, cancel: CancellationFlag?, outputLimit: Int) throws -> ProcessOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice
        let outBuffer = Buffer(limit: outputLimit), errBuffer = Buffer(limit: 1 << 20)
        try process.run()
        // Lecture parallèle des deux tubes pour ne jamais bloquer le processus enfant.
        let group = DispatchGroup()
        for (pipe, buffer) in [(outPipe, outBuffer), (errPipe, errBuffer)] {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                let handle = pipe.fileHandleForReading
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                }
                group.leave()
            }
        }
        let start = Date()
        var timedOut = false, cancelled = false
        while process.isRunning {
            if cancel?.isCancelled == true { cancelled = true; terminate(process); break }
            if Date().timeIntervalSince(start) > timeout { timedOut = true; terminate(process); break }
            usleep(10_000)
        }
        process.waitUntilExit()
        group.wait()
        return ProcessOutput(status: process.terminationStatus, stdout: outBuffer.value, stderr: errBuffer.value,
                             timedOut: timedOut, cancelled: cancelled,
                             truncated: outBuffer.truncated || errBuffer.truncated)
    }

    /// Arrêt propre puis forcé ; attend toujours la terminaison effective.
    private static func terminate(_ process: Process) {
        process.terminate()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}

// MARK: - Catalogue des champs internes (liste blanche)

enum DateFamily: String, Sendable { case creation, modification }

enum TagEncoding: Sendable, Equatable {
    /// « yyyy:MM:dd HH:mm:ss » à l'heure locale du fuseau capturé (EXIF).
    case localWallClock
    /// « yyyy:MM:dd HH:mm:ss+hh:mm » (XMP, QuickTime avec QuickTimeUTC).
    case withOffset
    /// « yyyy:MM:dd HH:mm:ss » en UTC (PNG tIME, UTC selon la norme PNG).
    case utcWallClock
    /// « +hh:mm » (EXIF OffsetTime*).
    case offset
    /// Fraction de seconde normalisée à zéro (EXIF SubSecTime*).
    case subSecond
}

struct TagSpec: Sendable, Equatable {
    let family: MetadataFamily
    /// « Groupe:Nom » exact, ou « Track*:Nom » pour toutes les instances de pistes.
    let key: String
    let dateFamily: DateFamily
    let encoding: TagEncoding
    let offsetTag: String?
    let subSecTag: String?

    init(_ family: MetadataFamily, _ key: String, _ dateFamily: DateFamily, _ encoding: TagEncoding,
         offset: String? = nil, subSec: String? = nil) {
        self.family = family
        self.key = key
        self.dateFamily = dateFamily
        self.encoding = encoding
        self.offsetTag = offset
        self.subSecTag = subSec
    }

    var isPerTrack: Bool { key.hasPrefix("Track*:") }
    var tagName: String { String(key.split(separator: ":").last ?? "") }

    /// Instances existantes correspondant à ce champ dans les métadonnées lues.
    func existingKeys(in tags: [String: String]) -> [String] {
        if isPerTrack {
            return tags.keys.filter { k in
                let parts = k.split(separator: ":")
                guard parts.count == 2, parts[1] == tagName, parts[0].hasPrefix("Track") else { return false }
                return Int(parts[0].dropFirst(5)) != nil
            }.sorted { a, b in
                (Int(a.split(separator: ":")[0].dropFirst(5)) ?? 0) < (Int(b.split(separator: ":")[0].dropFirst(5)) ?? 0)
            }
        }
        return tags[key] != nil ? [key] : []
    }

    var readArgument: String { isPerTrack ? "-\(tagName)" : "-\(key)" }
}

enum TagCatalog {
    static let specs: [TagSpec] = [
        // EXIF
        TagSpec(.exif, "ExifIFD:DateTimeOriginal", .creation, .localWallClock,
                offset: "ExifIFD:OffsetTimeOriginal", subSec: "ExifIFD:SubSecTimeOriginal"),
        TagSpec(.exif, "ExifIFD:CreateDate", .creation, .localWallClock,
                offset: "ExifIFD:OffsetTimeDigitized", subSec: "ExifIFD:SubSecTimeDigitized"),
        TagSpec(.exif, "IFD0:ModifyDate", .modification, .localWallClock,
                offset: "ExifIFD:OffsetTime", subSec: "ExifIFD:SubSecTime"),
        // XMP
        TagSpec(.xmp, "XMP-xmp:CreateDate", .creation, .withOffset),
        TagSpec(.xmp, "XMP-exif:DateTimeOriginal", .creation, .withOffset),
        TagSpec(.xmp, "XMP-photoshop:DateCreated", .creation, .withOffset),
        TagSpec(.xmp, "XMP-xmp:ModifyDate", .modification, .withOffset),
        TagSpec(.xmp, "XMP-tiff:DateTime", .modification, .withOffset),
        // QuickTime
        TagSpec(.quickTime, "QuickTime:CreateDate", .creation, .withOffset),
        TagSpec(.quickTime, "Track*:TrackCreateDate", .creation, .withOffset),
        TagSpec(.quickTime, "Track*:MediaCreateDate", .creation, .withOffset),
        TagSpec(.quickTime, "Keys:CreationDate", .creation, .withOffset),
        TagSpec(.quickTime, "QuickTime:ModifyDate", .modification, .withOffset),
        TagSpec(.quickTime, "Track*:TrackModifyDate", .modification, .withOffset),
        TagSpec(.quickTime, "Track*:MediaModifyDate", .modification, .withOffset),
        // PNG
        TagSpec(.png, "PNG:ModifyDate", .modification, .utcWallClock),
    ]

    static let associatedTags: [String] = specs.flatMap { [$0.offsetTag, $0.subSecTag].compactMap { $0 } }

    static let provenanceTags = ["JUMBF:JUMDLabel", "JUMBF:JUMDType"]

    /// Arguments de lecture : uniquement les champs explicitement demandés.
    static var readArguments: [String] {
        var args: [String] = []
        for spec in specs where !args.contains(spec.readArgument) { args.append(spec.readArgument) }
        args += associatedTags.map { "-\($0)" }
        args += ["-File:FileType"] + provenanceTags.map { "-\($0)" }
        return args
    }

    static func isDateKey(_ key: String) -> Bool {
        specs.contains { !$0.existingKeys(in: [key: ""]).isEmpty }
    }
}

// MARK: - Service ExifTool

/// Rapport d'une écriture ExifTool.
struct ExifToolWriteReport: Sendable {
    let output: ProcessOutput
    let warnings: [String]
}

/// Encapsule l'ExifTool embarqué (script + lib) exécuté par `/usr/bin/perl`.
struct ExifToolService: Sendable {
    let perlURL: URL
    let scriptURL: URL?
    var timeout: TimeInterval = 600

    static func bundled(_ bundle: Bundle = .main) -> ExifToolService {
        ExifToolService(perlURL: URL(fileURLWithPath: "/usr/bin/perl"),
                        scriptURL: bundle.url(forResource: "exiftool", withExtension: nil, subdirectory: "ExifTool"))
    }

    /// Environnement contrôlé : pas de configuration utilisateur, fuseau explicite.
    func environment(_ tz: TimeZone) -> [String: String] {
        ["PATH": "/usr/bin:/bin", "TZ": tz.identifier, "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]
    }

    /// Arguments communs : `-config ""` toujours en premier, QuickTime en UTC.
    func baseArguments() throws -> [String] {
        guard let script = scriptURL, FileManager.default.fileExists(atPath: script.path) else {
            throw ReDateError.message("Le moteur interne ExifTool est absent de l'application.")
        }
        guard FileManager.default.isExecutableFile(atPath: perlURL.path) else {
            throw ReDateError.message("L'interpréteur Perl système (\(perlURL.path)) est introuvable sur ce Mac : seules les dates Finder sont disponibles.")
        }
        return [script.path, "-config", "", "-api", "QuickTimeUTC=1"]
    }

    /// Vérifie la disponibilité du moteur (`-ver`).
    func version() async throws -> String {
        let args = try baseArguments() + ["-ver"]
        let out = try await ProcessRunner.run(perlURL, args, environment: environment(.current), timeout: 30)
        let text = out.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard out.status == 0, Double(text) != nil else {
            throw ReDateError.message("Le moteur interne ExifTool ne répond pas correctement (code \(out.status)).")
        }
        return text
    }

    func readArguments(for urls: [URL]) throws -> [String] {
        try baseArguments() + ["-j", "-a", "-G1", "-s"] + TagCatalog.readArguments + urls.map(\.path)
    }

    /// Lit les dates internes pertinentes de plusieurs fichiers (une seule invocation).
    func readDates(_ urls: [URL], timeZone: TimeZone, cancel: CancellationFlag? = nil) async throws -> [URL: EmbeddedMetadata] {
        guard !urls.isEmpty else { return [:] }
        let out = try await ProcessRunner.run(perlURL, try readArguments(for: urls), environment: environment(timeZone),
                                              timeout: timeout, cancel: cancel)
        if out.cancelled { throw CancellationError() }
        if out.timedOut { throw ReDateError.message("Lecture des métadonnées interrompue : délai dépassé.") }
        let records = try Self.parseJSON(out.stdout)
        var byPath: [String: [String: String]] = [:]
        for r in records { if let p = r["SourceFile"] { byPath[p] = r } }
        var result: [URL: EmbeddedMetadata] = [:]
        for url in urls {
            guard let record = byPath[url.path] else {
                result[url] = EmbeddedMetadata(readError: "Métadonnées illisibles par le moteur interne.")
                continue
            }
            result[url] = Self.metadata(from: record)
        }
        return result
    }

    static func metadata(from record: [String: String]) -> EmbeddedMetadata {
        var tags: [String: String] = [:]
        for (k, v) in record where k != "SourceFile" && !k.hasPrefix("File:") && !k.hasPrefix("JUMBF:") && !k.hasPrefix("ExifTool:") {
            tags[k] = v
        }
        let provenance = record.keys.contains { $0.hasPrefix("JUMBF:") }
        var error = record["ExifTool:Error"]
        if error != nil { error = "Erreur du moteur interne : \(error!)" }
        return EmbeddedMetadata(fileType: record["File:FileType"], tags: tags, provenanceDetected: provenance, readError: error)
    }

    /// Lit l'ensemble des métadonnées (contrôle d'intégrité des champs non ciblés).
    func readAll(_ url: URL, timeZone: TimeZone, cancel: CancellationFlag? = nil) async throws -> [String: String] {
        let args = try baseArguments() + ["-j", "-a", "-G1", "-s", url.path]
        let out = try await ProcessRunner.run(perlURL, args, environment: environment(timeZone), timeout: timeout, cancel: cancel)
        if out.cancelled { throw CancellationError() }
        if out.timedOut { throw ReDateError.message("Lecture des métadonnées interrompue : délai dépassé.") }
        guard let record = try Self.parseJSON(out.stdout).first else {
            throw ReDateError.message("Métadonnées illisibles par le moteur interne.")
        }
        return record
    }

    func writeArguments(_ writes: [TagWrite], to url: URL) throws -> [String] {
        // -overwrite_original_in_place : uniquement sur la copie de travail ReDate ; conserve
        // l'inode de la copie, donc ses attributs étendus. Aucune option de suppression globale.
        try baseArguments() + ["-overwrite_original_in_place"] + writes.map { "-\($0.key)=\($0.value)" } + [url.path]
    }

    /// Écrit les champs du plan sur la copie de travail.
    func write(_ writes: [TagWrite], to url: URL, timeZone: TimeZone, cancel: CancellationFlag?) async throws -> ExifToolWriteReport {
        let out = try await ProcessRunner.run(perlURL, try writeArguments(writes, to: url), environment: environment(timeZone),
                                              timeout: timeout, cancel: cancel)
        if out.cancelled { throw CancellationError() }
        if out.timedOut { throw ReDateError.message("Écriture interne interrompue : délai dépassé (\(Int(timeout)) s).") }
        let stderr = out.stderrText
        let lines = stderr.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        let errors = lines.filter { $0.hasPrefix("Error") }
        let warnings = lines.filter { $0.hasPrefix("Warning") }
        guard out.status == 0, errors.isEmpty else {
            let detail = (errors + warnings).first ?? "code \(out.status)"
            throw ReDateError.message("Le moteur interne a refusé l'écriture : \(Self.sanitize(detail, path: url.path))")
        }
        guard warnings.isEmpty else {
            throw ReDateError.message("Écriture interne annulée (avertissement bloquant) : \(Self.sanitize(warnings[0], path: url.path))")
        }
        guard out.stdoutText.contains("1 image files updated") else {
            throw ReDateError.message("Le moteur interne n'a modifié aucun champ.")
        }
        return ExifToolWriteReport(output: out, warnings: warnings)
    }

    static func sanitize(_ line: String, path: String) -> String {
        line.replacingOccurrences(of: " - \(path)", with: "").replacingOccurrences(of: path, with: "fichier")
    }

    /// Analyse la sortie JSON d'ExifTool ; toutes les valeurs sont converties en texte.
    static func parseJSON(_ data: Data) throws -> [[String: String]] {
        let trimmed = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [] }
        guard let array = try JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [[String: Any]] else {
            throw ReDateError.message("Réponse du moteur interne illisible.")
        }
        return array.map { dict in dict.mapValues(stringValue) }
    }

    static func stringValue(_ value: Any) -> String {
        switch value {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        case let a as [Any]: return a.map(stringValue).joined(separator: ", ")
        case let d as [String: Any]:
            return d.keys.sorted().map { "\($0)=\(stringValue(d[$0]!))" }.joined(separator: "; ")
        default: return String(describing: value)
        }
    }
}
