import Foundation
import Darwin

/// Échec d'écriture des dates Finder, avec l'état réellement relu.
struct FinderWriteError: LocalizedError {
    let message: String
    let restored: Bool
    let readBack: FinderDates?
    var errorDescription: String? { message }
}

/// Lecture/écriture des dates Finder via Foundation, avec vérification sans cache.
struct FileDateService: Sendable {
    enum Outcome: Equatable {
        case unchanged(FinderDates)
        case applied(before: FinderDates, after: FinderDates)
    }

    /// Tolérance de vérification selon la granularité du volume (2 s pour FAT).
    func tolerance(for url: URL) -> TimeInterval {
        let values = try? url.resourceValues(forKeys: [.volumeTypeNameKey])
        if let type = values?.volumeTypeName?.lowercased(), type.contains("msdos") || type.contains("fat") {
            return 2
        }
        return 1
    }

    func read(_ url: URL) throws -> FinderDates {
        try FileIdentity.read(url).finderDates
    }

    func matches(_ dates: FinderDates, _ target: FinderDates, tolerance: TimeInterval) -> Bool {
        DateMath.sameInstant(dates.creation, target.creation, tolerance: tolerance)
            && DateMath.sameInstant(dates.modification, target.modification, tolerance: tolerance)
    }

    /// Applique les dates sélectionnées ; une date non sélectionnée (`nil`) est préservée.
    func apply(to url: URL, creation: Date?, modification: Date?, tolerance: TimeInterval? = nil) throws -> Outcome {
        let tol = tolerance ?? self.tolerance(for: url)
        let before = try read(url)
        let target = FinderDates(creation: creation ?? before.creation, modification: modification ?? before.modification)
        if matches(before, target, tolerance: tol) { return .unchanged(before) }
        do {
            let after = try write(target, to: url, tolerance: tol)
            return .applied(before: before, after: after)
        } catch {
            let restored = (try? write(before, to: url, tolerance: tol)) != nil
            let readBack = try? read(url)
            var message = ReDateError.text(for: error)
            message += restored ? " Dates d'origine restaurées." : " La restauration des dates d'origine a échoué."
            throw FinderWriteError(message: message, restored: restored, readBack: readBack)
        }
    }

    /// Écrit les deux dates puis relit. Ordre : modification puis création, car macOS
    /// avance la date de création si la modification devient antérieure.
    @discardableResult
    func write(_ target: FinderDates, to url: URL, tolerance: TimeInterval) throws -> FinderDates {
        let fm = FileManager.default
        for _ in 0..<2 {
            let current = try read(url)
            if !DateMath.sameInstant(current.modification, target.modification, tolerance: tolerance) {
                try fm.setAttributes([.modificationDate: target.modification], ofItemAtPath: url.path)
            }
            let afterModification = try read(url)
            if !DateMath.sameInstant(afterModification.creation, target.creation, tolerance: tolerance) {
                try fm.setAttributes([.creationDate: target.creation], ofItemAtPath: url.path)
            }
            let after = try read(url)
            if matches(after, target, tolerance: tolerance) { return after }
        }
        let after = try read(url)
        throw ReDateError.message(
            "Valeurs relues non conformes (création \(after.creation), modification \(after.modification)) : le volume a refusé ou normalisé ces dates."
        )
    }

    /// Recopie à la nanoseconde les horodatages d'origine non sélectionnés (`source` → `target`),
    /// pour qu'une date préservée le soit exactement et pas seulement à la précision d'un `Date`.
    /// Ordre : modification puis création (macOS avance la création si la modification lui devient antérieure).
    func copyExactTimes(from source: URL, to target: URL, creation: Bool, modification: Bool) throws {
        guard creation || modification else { return }
        var st = stat()
        let rc = source.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return lstat(path, &st)
        }
        guard rc == 0 else { throw ReDateError.posix(errno) }
        if modification { try setTime(st.st_mtimespec, attribute: ATTR_CMN_MODTIME, on: target) }
        if creation { try setTime(st.st_birthtimespec, attribute: ATTR_CMN_CRTIME, on: target) }
    }

    private func setTime(_ value: timespec, attribute: Int32, on url: URL) throws {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(bitPattern: attribute)
        var ts = value
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return setattrlist(path, &list, &ts, MemoryLayout<timespec>.size, UInt32(FSOPT_NOFOLLOW))
        }
        guard rc == 0 else { throw ReDateError.posix(errno) }
    }
}
