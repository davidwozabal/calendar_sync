import Foundation

/// Small, deterministic ISO 8601 helpers. Foundation's `ISO8601DateFormatter`
/// is picky about fractional seconds (Microsoft Graph emits seven digits), so parsing
/// is done by hand.
public enum ISO8601 {
    /// Formats an instant as "yyyy-MM-ddTHH:mm:ssZ".
    public static func string(_ date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02dZ", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    /// Formats an instant as a local wall-clock time without zone designator, e.g.
    /// "2026-11-04T09:30:00", in the given time zone (Graph's dateTimeTimeZone format).
    public static func localString(_ date: Date, in timeZone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    /// Parses "yyyy-MM-dd[THH:mm[:ss[.fraction]]][Z|±HH:mm|±HHmm|±HH]".
    /// A string without zone designator is interpreted in `defaultTimeZone`.
    public static func parse(_ input: String, defaultTimeZone: TimeZone = TimeZone(identifier: "UTC")!) -> Date? {
        let s = input.trimmingCharacters(in: .whitespaces)
        let scalars = Array(s.utf8)
        var i = 0

        func digits(_ n: Int) -> Int? {
            guard i + n <= scalars.count else { return nil }
            var v = 0
            for k in 0..<n {
                let c = scalars[i + k]
                guard c >= 48 && c <= 57 else { return nil }
                v = v * 10 + Int(c - 48)
            }
            i += n
            return v
        }
        func expect(_ ch: UInt8) -> Bool {
            guard i < scalars.count, scalars[i] == ch else { return false }
            i += 1
            return true
        }

        guard let y = digits(4), expect(45), let mo = digits(2), expect(45), let d = digits(2) else { return nil }
        var h = 0, mi = 0, sec = 0
        var nanos = 0
        if i < scalars.count, scalars[i] == 84 || scalars[i] == 32 { // 'T' or ' '
            i += 1
            guard let hh = digits(2), expect(58), let mm = digits(2) else { return nil }
            h = hh; mi = mm
            if expect(58) {
                guard let ss = digits(2) else { return nil }
                sec = ss
                if i < scalars.count, scalars[i] == 46 || scalars[i] == 44 { // '.' or ','
                    i += 1
                    var frac = 0
                    var scale = 100_000_000
                    var count = 0
                    while i < scalars.count, scalars[i] >= 48, scalars[i] <= 57 {
                        if count < 9 { frac += Int(scalars[i] - 48) * scale; scale /= 10 }
                        count += 1
                        i += 1
                    }
                    guard count > 0 else { return nil }
                    nanos = frac
                }
            }
        }

        var tz = defaultTimeZone
        if i < scalars.count {
            let c = scalars[i]
            if c == 90 { // 'Z'
                tz = TimeZone(identifier: "UTC")!
                i += 1
            } else if c == 43 || c == 45 { // '+' or '-'
                let sign = c == 43 ? 1 : -1
                i += 1
                guard let oh = digits(2) else { return nil }
                var om = 0
                if expect(58) {
                    guard let m = digits(2) else { return nil }
                    om = m
                } else if let m = digits(2) {
                    om = m
                }
                tz = TimeZone(secondsFromGMT: sign * (oh * 3600 + om * 60)) ?? tz
            } else {
                return nil
            }
        }
        guard i == scalars.count else { return nil }
        guard (1...12).contains(mo), (1...31).contains(d), (0...23).contains(h), (0...59).contains(mi), (0...60).contains(sec) else { return nil }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        var comps = DateComponents()
        comps.year = y; comps.month = mo; comps.day = d
        comps.hour = h; comps.minute = mi; comps.second = sec
        comps.nanosecond = nanos
        return cal.date(from: comps)
    }
}
