import Foundation

/// Options validées d'une opération.
struct DateOptions: Sendable, Equatable {
    var creationDate: Date?
    var modificationDate: Date?
    var timeZone: TimeZone
    var includeEmbedded: Bool
    var keepBackup: Bool
    var backupRoot: URL?

    var hasSelection: Bool { creationDate != nil || modificationDate != nil }
}

/// Heure « murale » locale saisie par l'utilisateur.
struct WallClock: Equatable, Sendable {
    var year: Int
    var month: Int
    var day: Int
    var hour: Int
    var minute: Int
    var second: Int

    init(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) {
        (self.year, self.month, self.day, self.hour, self.minute, self.second) = (year, month, day, hour, minute, second)
    }

    init(date: Date, timeZone: TimeZone) {
        let c = DateMath.calendar(timeZone).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        self.init(year: c.year ?? 1, month: c.month ?? 1, day: c.day ?? 1, hour: c.hour ?? 0, minute: c.minute ?? 0, second: c.second ?? 0)
    }

    /// Analyse une heure « HH:mm:ss » (ou « HH:mm », secondes à 0).
    static func parseTime(_ text: String) -> (hour: Int, minute: Int, second: Int)? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let numbers = parts.map { part -> Int? in
            guard (1...2).contains(part.count), part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(part)
        }
        guard numbers.allSatisfy({ $0 != nil }) else { return nil }
        let h = numbers[0]!, m = numbers[1]!, s = parts.count == 3 ? numbers[2]! : 0
        guard (0...23).contains(h), (0...59).contains(m), (0...59).contains(s) else { return nil }
        return (h, m, s)
    }
}

/// Résultat de la conversion d'une heure locale en instant.
enum WallClockResolution: Equatable, Sendable {
    case valid(Date)
    /// Heure répétée (passage à l'heure d'hiver) : deux instants possibles.
    case ambiguous(earlier: Date, later: Date)
    /// Heure inexistante (passage à l'heure d'été).
    case nonexistent
    case invalid
}

enum DateMath {
    static let utc = TimeZone(identifier: "UTC")!

    static func calendar(_ tz: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal
    }

    /// Convertit une heure locale en instant sans arrondi silencieux.
    static func resolve(_ wc: WallClock, in tz: TimeZone) -> WallClockResolution {
        guard wc.year >= 1, (1...12).contains(wc.month), (1...31).contains(wc.day),
              (0...23).contains(wc.hour), (0...59).contains(wc.minute), (0...59).contains(wc.second) else { return .invalid }
        let utcCal = calendar(utc)
        let comps = DateComponents(year: wc.year, month: wc.month, day: wc.day, hour: wc.hour, minute: wc.minute, second: wc.second)
        guard let base = utcCal.date(from: comps) else { return .invalid }
        let back = utcCal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: base)
        guard back.year == wc.year, back.month == wc.month, back.day == wc.day, back.hour == wc.hour,
              back.minute == wc.minute, back.second == wc.second else { return .invalid }
        var offsets = Set<Int>()
        for d in -2...2 { offsets.insert(tz.secondsFromGMT(for: base.addingTimeInterval(TimeInterval(d) * 86_400))) }
        let candidates = Set(offsets.compactMap { off -> Date? in
            let instant = base.addingTimeInterval(-TimeInterval(off))
            return tz.secondsFromGMT(for: instant) == off ? instant : nil
        }).sorted()
        switch candidates.count {
        case 0: return .nonexistent
        case 1: return .valid(candidates[0])
        default: return .ambiguous(earlier: candidates.first!, later: candidates.last!)
        }
    }

    /// « +02:00 », « -05:00 », « +00:00 ».
    static func offsetString(seconds: Int) -> String {
        let sign = seconds < 0 ? "-" : "+"
        let a = abs(seconds)
        return String(format: "%@%02d:%02d", sign, a / 3600, (a % 3600) / 60)
    }

    static func offsetString(for date: Date, in tz: TimeZone) -> String {
        offsetString(seconds: tz.secondsFromGMT(for: date))
    }

    /// Chaîne EXIF locale « yyyy:MM:dd HH:mm:ss ».
    static func exifString(_ date: Date, in tz: TimeZone) -> String {
        let w = WallClock(date: date, timeZone: tz)
        return String(format: "%04d:%02d:%02d %02d:%02d:%02d", w.year, w.month, w.day, w.hour, w.minute, w.second)
    }

    /// Chaîne avec offset « yyyy:MM:dd HH:mm:ss+hh:mm ».
    static func offsetDateString(_ date: Date, in tz: TimeZone) -> String {
        exifString(date, in: tz) + offsetString(for: date, in: tz)
    }

    /// Analyse une date affichée par ExifTool. Sans offset, la date est interprétée dans `tz`.
    static func parseExifTool(_ text: String, defaultTimeZone tz: TimeZone) -> Date? {
        let s = text.trimmingCharacters(in: .whitespaces)
        let pattern = #"^(\d{4}):(\d{2}):(\d{2})[ T](\d{2}):(\d{2}):(\d{2})(\.\d+)?(Z|[+-]\d{2}:?\d{2})?$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        func group(_ i: Int) -> String? {
            guard let r = Range(m.range(at: i), in: s) else { return nil }
            return String(s[r])
        }
        guard let y = Int(group(1)!), let mo = Int(group(2)!), let d = Int(group(3)!),
              let h = Int(group(4)!), let mi = Int(group(5)!), let se = Int(group(6)!), y > 0 else { return nil }
        var fraction = 0.0
        if let f = group(7) { fraction = Double("0" + f) ?? 0 }
        let wc = WallClock(year: y, month: mo, day: d, hour: h, minute: mi, second: se)
        if let off = group(8) {
            var seconds = 0
            if off != "Z" {
                let digits = off.dropFirst().replacingOccurrences(of: ":", with: "")
                guard digits.count == 4, let hh = Int(digits.prefix(2)), let mm = Int(digits.suffix(2)) else { return nil }
                seconds = (hh * 3600 + mm * 60) * (off.hasPrefix("-") ? -1 : 1)
            }
            guard case .valid(let base) = resolve(wc, in: utc) else { return nil }
            return base.addingTimeInterval(-TimeInterval(seconds) + fraction)
        }
        switch resolve(wc, in: tz) {
        case .valid(let date): return date.addingTimeInterval(fraction)
        case .ambiguous(let earlier, _): return earlier.addingTimeInterval(fraction)
        default: return nil
        }
    }

    /// Affichage localisé en français avec secondes.
    static func display(_ date: Date, in tz: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.calendar = calendar(tz)
        f.timeZone = tz
        f.dateFormat = "d MMM yyyy HH:mm:ss"
        return f.string(from: date)
    }

    /// « Europe/Paris (UTC+01:00) » pour l'instant donné.
    static func zoneDescription(_ tz: TimeZone, at date: Date) -> String {
        "\(tz.identifier) (UTC\(offsetString(for: date, in: tz)))"
    }

    static func sameInstant(_ a: Date, _ b: Date, tolerance: TimeInterval) -> Bool {
        abs(a.timeIntervalSince(b)) < tolerance
    }
}

/// Saisie d'une date/heure dans la feuille de configuration.
struct DateInput: Equatable {
    /// Jour choisi (seuls année/mois/jour sont utilisés, dans le fuseau capturé).
    var day: Date
    /// Heure saisie « HH:mm:ss ».
    var time: String
    /// En cas d'heure ambiguë : `false` = premier instant (heure d'été), `true` = second.
    var useLaterOffset = false

    init(date: Date, timeZone: TimeZone) {
        day = date
        let w = WallClock(date: date, timeZone: timeZone)
        time = String(format: "%02d:%02d:%02d", w.hour, w.minute, w.second)
    }

    func wallClock(in tz: TimeZone) -> WallClock? {
        guard let t = WallClock.parseTime(time) else { return nil }
        let d = WallClock(date: day, timeZone: tz)
        return WallClock(year: d.year, month: d.month, day: d.day, hour: t.hour, minute: t.minute, second: t.second)
    }

    func resolution(in tz: TimeZone) -> WallClockResolution {
        guard let wc = wallClock(in: tz) else { return .invalid }
        return DateMath.resolve(wc, in: tz)
    }

    func resolvedDate(in tz: TimeZone) -> Date? {
        switch resolution(in: tz) {
        case .valid(let d): return d
        case .ambiguous(let a, let b): return useLaterOffset ? b : a
        case .nonexistent, .invalid: return nil
        }
    }
}
