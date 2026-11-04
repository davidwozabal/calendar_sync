import Foundation
import CryptoKit

/// Content fingerprints are used instead of modification timestamps or etags to decide
/// whether an event really changed: both Google and Exchange bump `updated`/`changeKey`
/// for things that do not matter to a copy (attendee responses, server-side HTML
/// normalisation, reminder firing) and they rewrite bodies on save.
public enum Fingerprint {
    public static func sha256(_ s: String) -> String {
        let digest = SHA256.hash(data: Data(s.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Normalises free text for comparison: trims, collapses whitespace, unifies quotes/dashes.
    public static func normalizeText(_ s: String?) -> String {
        guard var t = s else { return "" }
        t = HTMLText.normalizeWhitespace(t)
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "[\u{2018}\u{2019}]", with: "'", options: .regularExpression)
        t = t.replacingOccurrences(of: "[\u{201C}\u{201D}]", with: "\"", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Fingerprint of the fields that determine what a copy looks like.
    /// `includeAttendees` is used for origins (attendee lists can be copied into
    /// descriptions) and switched off for copies, which never carry attendees.
    public static func content(of e: SyncEvent, includeAttendees: Bool) -> String {
        var parts: [String] = []
        parts.append("title=" + normalizeText(e.title))
        parts.append("desc=" + normalizeText(e.description))
        parts.append("loc=" + normalizeText(e.location))
        parts.append("time=" + e.time.canonical)
        parts.append("avail=" + e.availability.rawValue)
        parts.append("sens=" + e.sensitivity.rawValue)
        parts.append("rem=" + e.reminderMinutes.sorted().map(String.init).joined(separator: ","))
        if includeAttendees {
            let names = e.attendees.map { normalizeText($0.displayText).lowercased() }.sorted()
            parts.append("att=" + names.joined(separator: ";"))
            parts.append("org=" + normalizeText(e.organizer?.displayText).lowercased())
            parts.append("link=" + (e.webLink ?? ""))
        }
        return sha256(parts.joined(separator: "\n"))
    }
}
