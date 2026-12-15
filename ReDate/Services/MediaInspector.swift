import Foundation
import ImageIO
import AVFoundation
import CryptoKit
import Darwin

/// Caractéristiques média comparées avant/après une écriture interne (ImageIO / AVFoundation).
enum MediaInspector {
    /// Nombre maximal de pixels pour lequel l'identité des pixels décodés est contrôlée.
    static let pixelCheckLimit = 120_000_000

    static func characteristics(of url: URL, format: MediaFormat) async -> [String: String] {
        if format.isVideo { return await videoCharacteristics(url) }
        return imageCharacteristics(url)
    }

    static func imageCharacteristics(_ url: URL) -> [String: String] {
        var result: [String: String] = [:]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            result["erreur"] = "image illisible"
            return result
        }
        let count = CGImageSourceGetCount(source)
        result["images"] = "\(count)"
        result["type"] = (CGImageSourceGetType(source) as String?) ?? "?"
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            result["largeur"] = "\(props[kCGImagePropertyPixelWidth] ?? "?")"
            result["hauteur"] = "\(props[kCGImagePropertyPixelHeight] ?? "?")"
            result["profondeur"] = "\(props[kCGImagePropertyDepth] ?? "?")"
            result["profilICC"] = "\(props[kCGImagePropertyProfileName] ?? "aucun")"
            result["orientation"] = "\(props[kCGImagePropertyOrientation] ?? "aucune")"
        }
        if let hash = pixelHash(source: source) { result["pixels"] = hash }
        return result
    }

    /// Empreinte SHA-256 des pixels décodés de chaque image (sans gestion de couleur ni orientation).
    static func pixelHash(source: CGImageSource) -> String? {
        var hasher = SHA256()
        for index in 0..<CGImageSourceGetCount(source) {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            guard image.width * image.height <= pixelCheckLimit else { return nil }
            guard let data = image.dataProvider?.data as Data? else { return nil }
            hasher.update(data: Data("\(image.width)x\(image.height)x\(image.bitsPerPixel)".utf8))
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func videoCharacteristics(_ url: URL) async -> [String: String] {
        var result: [String: String] = [:]
        let asset = AVURLAsset(url: url)
        do {
            let (duration, tracks) = try await asset.load(.duration, .tracks)
            result["durée"] = String(format: "%.3f", duration.seconds)
            result["pistes"] = "\(tracks.count)"
            for (i, track) in tracks.enumerated() {
                let (formats, range, size) = try await track.load(.formatDescriptions, .timeRange, .naturalSize)
                let codecs = formats.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) }.joined(separator: ",")
                result["piste\(i)"] = "\(track.mediaType.rawValue) \(codecs) \(String(format: "%.3f", range.duration.seconds)) \(Int(size.width))x\(Int(size.height))"
            }
        } catch {
            result["erreur"] = "vidéo illisible"
        }
        return result
    }

    static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [UInt8((code >> 24) & 0xff), UInt8((code >> 16) & 0xff), UInt8((code >> 8) & 0xff), UInt8(code & 0xff)]
        return String(bytes: bytes, encoding: .ascii) ?? "\(code)"
    }
}

/// Attributs système à préserver : permissions, ACL, attributs étendus (Finder tags, resource fork…).
struct FileAttributeSnapshot: Equatable {
    var mode: UInt16
    var acl: String
    var xattrs: [String: Data]

    /// Attributs volatils sans lien avec le contenu.
    static let volatileXattrs: Set<String> = ["com.apple.lastuseddate#PS"]

    static func read(_ url: URL) throws -> FileAttributeSnapshot {
        let identity = try FileIdentity.read(url)
        return FileAttributeSnapshot(mode: identity.mode & 0o7777, acl: aclText(url), xattrs: try xattrs(url))
    }

    static func aclText(_ url: URL) -> String {
        guard let acl = acl_get_file(url.path, ACL_TYPE_EXTENDED) else { return "" }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        guard let text = acl_to_text(acl, nil) else { return "" }
        defer { acl_free(UnsafeMutableRawPointer(text)) }
        return String(cString: text)
    }

    static func xattrs(_ url: URL) throws -> [String: Data] {
        let path = url.path
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { throw ReDateError.posix(errno) }
        if size == 0 { return [:] }
        var names = [CChar](repeating: 0, count: size)
        guard listxattr(path, &names, size, XATTR_NOFOLLOW) == size else { throw ReDateError.posix(errno) }
        var result: [String: Data] = [:]
        let joined = names.split(separator: 0, omittingEmptySubsequences: true)
        for raw in joined {
            let name = String(decoding: raw.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if volatileXattrs.contains(name) { continue }
            let length = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard length >= 0 else { throw ReDateError.posix(errno) }
            var buffer = [UInt8](repeating: 0, count: length)
            let read = length == 0 ? 0 : getxattr(path, name, &buffer, length, 0, XATTR_NOFOLLOW)
            guard read == length else { throw ReDateError.posix(errno) }
            result[name] = Data(buffer)
        }
        return result
    }
}
