import XCTest
@testable import ReDate

/// T07, T08 : conversions, fuseaux, heures d'été/hiver, heures inexistantes et ambiguës.
final class DateMathTests: XCTestCase {
    let paris = TimeZone(identifier: "Europe/Paris")!
    let newYork = TimeZone(identifier: "America/New_York")!
    let kolkata = TimeZone(identifier: "Asia/Kolkata")!
    let chatham = TimeZone(identifier: "Pacific/Chatham")!

    func iso(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func testParseTime() {
        XCTAssertEqual(WallClock.parseTime("14:05:30")?.hour, 14)
        XCTAssertEqual(WallClock.parseTime("00:00:00")?.second, 0)
        XCTAssertEqual(WallClock.parseTime("9:05")?.second, 0)
        XCTAssertEqual(WallClock.parseTime("23:59:59")?.second, 59)
        XCTAssertNil(WallClock.parseTime("24:00:00"))
        XCTAssertNil(WallClock.parseTime("12:60:00"))
        XCTAssertNil(WallClock.parseTime("12:00:61"))
        XCTAssertNil(WallClock.parseTime("12h00"))
        XCTAssertNil(WallClock.parseTime("１２:00:00"), "chiffres non ASCII refusés")
        XCTAssertNil(WallClock.parseTime(""))
    }

    func testValidSummerAndWinterTimesParis() {
        XCTAssertEqual(DateMath.resolve(WallClock(year: 2024, month: 7, day: 14, hour: 10, minute: 0, second: 0), in: paris),
                       .valid(iso("2024-07-14T08:00:00Z")))
        XCTAssertEqual(DateMath.resolve(WallClock(year: 2024, month: 1, day: 14, hour: 10, minute: 0, second: 0), in: paris),
                       .valid(iso("2024-01-14T09:00:00Z")))
    }

    func testNonexistentSpringForward() {
        XCTAssertEqual(DateMath.resolve(WallClock(year: 2024, month: 3, day: 31, hour: 2, minute: 30, second: 0), in: paris), .nonexistent)
        XCTAssertEqual(DateMath.resolve(WallClock(year: 2024, month: 3, day: 10, hour: 2, minute: 30, second: 0), in: newYork), .nonexistent)
        // Juste avant et après le saut : valides, sans glissement.
        XCTAssertEqual(DateMath.resolve(WallClock(year: 2024, month: 3, day: 31, hour: 1, minute: 59, second: 59), in: paris),
                       .valid(iso("2024-03-31T00:59:59Z")))
        XCTAssertEqual(DateMath.resolve(WallClock(year: 2024, month: 3, day: 31, hour: 3, minute: 0, second: 0), in: paris),
                       .valid(iso("2024-03-31T01:00:00Z")))
    }

    func testAmbiguousFallBack() {
        let r = DateMath.resolve(WallClock(year: 2024, month: 10, day: 27, hour: 2, minute: 30, second: 0), in: paris)
        XCTAssertEqual(r, .ambiguous(earlier: iso("2024-10-27T00:30:00Z"), later: iso("2024-10-27T01:30:00Z")))
        let ny = DateMath.resolve(WallClock(year: 2024, month: 11, day: 3, hour: 1, minute: 15, second: 0), in: newYork)
        XCTAssertEqual(ny, .ambiguous(earlier: iso("2024-11-03T05:15:00Z"), later: iso("2024-11-03T06:15:00Z")))
        var input = DateInput(date: iso("2024-10-27T00:30:00Z"), timeZone: paris)
        XCTAssertEqual(input.time, "02:30:00")
        XCTAssertEqual(input.resolvedDate(in: paris), iso("2024-10-27T00:30:00Z"))
        input.useLaterOffset = true
        XCTAssertEqual(input.resolvedDate(in: paris), iso("2024-10-27T01:30:00Z"))
    }

    func testNegativeAndPositiveZonesAndOffsets() {
        let d = iso("2024-06-01T12:00:00Z")
        XCTAssertEqual(DateMath.offsetString(for: d, in: newYork), "-04:00")
        XCTAssertEqual(DateMath.offsetString(for: d, in: paris), "+02:00")
        XCTAssertEqual(DateMath.offsetString(for: d, in: kolkata), "+05:30")
        XCTAssertEqual(DateMath.offsetString(for: d, in: chatham), "+12:45")
        XCTAssertEqual(DateMath.offsetString(for: d, in: DateMath.utc), "+00:00")
        XCTAssertEqual(DateMath.exifString(d, in: newYork), "2024:06:01 08:00:00")
        XCTAssertEqual(DateMath.offsetDateString(d, in: kolkata), "2024:06:01 17:30:00+05:30")
        XCTAssertEqual(DateMath.resolve(WallClock(year: 2024, month: 6, day: 1, hour: 17, minute: 30, second: 0), in: kolkata), .valid(d))
    }

    func testMidnightOldAndFutureDates() {
        XCTAssertEqual(DateMath.resolve(WallClock(year: 2000, month: 1, day: 1, hour: 0, minute: 0, second: 0), in: paris),
                       .valid(iso("1999-12-31T23:00:00Z")))
        let old = DateMath.resolve(WallClock(year: 1850, month: 6, day: 1, hour: 12, minute: 0, second: 0), in: DateMath.utc)
        XCTAssertEqual(old, .valid(iso("1850-06-01T12:00:00Z")))
        XCTAssertEqual(DateMath.resolve(WallClock(year: 2100, month: 12, day: 31, hour: 23, minute: 59, second: 59), in: DateMath.utc),
                       .valid(iso("2100-12-31T23:59:59Z")))
        XCTAssertEqual(DateMath.resolve(WallClock(year: 2024, month: 2, day: 30, hour: 0, minute: 0, second: 0), in: paris), .invalid)
        XCTAssertEqual(DateMath.resolve(WallClock(year: 2024, month: 2, day: 29, hour: 0, minute: 0, second: 0), in: DateMath.utc),
                       .valid(iso("2024-02-29T00:00:00Z")))
    }

    func testRoundTripNoHourSlip() {
        // Chaque heure de l'année 2024 à Paris : conversion aller-retour sans glissement.
        var date = iso("2024-01-01T00:00:00Z")
        for _ in 0..<(366 * 24) {
            let wc = WallClock(date: date, timeZone: paris)
            switch DateMath.resolve(wc, in: paris) {
            case .valid(let d): XCTAssertEqual(d, date)
            case .ambiguous(let a, let b): XCTAssertTrue(a == date || b == date)
            default: XCTFail("\(wc) devrait exister")
            }
            date.addTimeInterval(3600)
        }
    }

    func testParseExifToolStrings() {
        XCTAssertEqual(DateMath.parseExifTool("2024:01:01 10:00:00+01:00", defaultTimeZone: paris), iso("2024-01-01T09:00:00Z"))
        XCTAssertEqual(DateMath.parseExifTool("2024:01:01 10:00:00Z", defaultTimeZone: paris), iso("2024-01-01T10:00:00Z"))
        XCTAssertEqual(DateMath.parseExifTool("2024:01:01 10:00:00-0500", defaultTimeZone: paris), iso("2024-01-01T15:00:00Z"))
        XCTAssertEqual(DateMath.parseExifTool("2024:01:01 10:00:00", defaultTimeZone: paris), iso("2024-01-01T09:00:00Z"))
        XCTAssertEqual(DateMath.parseExifTool("2024:01:01 10:00:00.500+01:00", defaultTimeZone: paris)?.timeIntervalSince(iso("2024-01-01T09:00:00Z")), 0.5)
        XCTAssertNil(DateMath.parseExifTool("0000:00:00 00:00:00", defaultTimeZone: paris))
        XCTAssertNil(DateMath.parseExifTool("n'importe quoi", defaultTimeZone: paris))
    }

    func testDisplayFrenchWithSeconds() {
        XCTAssertEqual(DateMath.display(iso("2024-07-14T08:05:09Z"), in: paris), "14 juil. 2024 10:05:09")
        XCTAssertEqual(DateMath.zoneDescription(paris, at: iso("2024-07-14T08:05:09Z")), "Europe/Paris (UTC+02:00)")
    }
}
