import Foundation

/// Converts HTML bodies (as emitted by Exchange/Outlook and Google) into plain text
/// in a deterministic way, so that descriptions can be compared and copied without
/// depending on WebKit.
public enum HTMLText {
    public static func plainText(fromHTML html: String) -> String {
        var s = html
        // Drop head/style/script blocks entirely.
        for tag in ["head", "style", "script", "title"] {
            s = s.replacingOccurrences(of: "(?is)<\(tag)\\b[^>]*>.*?</\(tag)>", with: "", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "(?is)<!--.*?-->", with: "", options: .regularExpression)
        // In HTML, literal line breaks are just whitespace.
        s = s.replacingOccurrences(of: "[\\r\\n\\t]+", with: " ", options: .regularExpression)
        // Explicit line breaks keep their count (two <br> make a blank line).
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        // Block boundaries become a marker; runs of markers collapse into one newline.
        let marker = "\u{1}"
        s = s.replacingOccurrences(of: "(?i)<li\\b[^>]*>", with: marker + "• ", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(p|div|li|tr|h[1-6]|blockquote|pre|table|ul|ol|section|article|header|footer)\\s*>", with: marker, options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<(p|div|tr|h[1-6]|blockquote|pre|hr|table|ul|ol|section|article|header|footer)\\b[^>]*>", with: marker, options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</t[dh]\\s*>", with: "\t", options: .regularExpression)
        // Remaining tags.
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "[ \\t]*\\x{1}([ \\t]*\\x{1})*[ \\t]*", with: "\n", options: .regularExpression)
        s = decodeEntities(s)
        return normalizeWhitespace(s)
    }

    /// Collapses runs of spaces/tabs, trims each line, limits blank lines to one.
    public static func normalizeWhitespace(_ text: String) -> String {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines: [String] = []
        var blank = false
        for raw in unified.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.replacingOccurrences(of: "[ \\t\\x{00A0}\\x{2007}\\x{202F}]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if !blank && !lines.isEmpty { lines.append("") }
                blank = true
            } else {
                lines.append(line)
                blank = false
            }
        }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// Returns true when the text looks like an HTML document or fragment.
    public static func looksLikeHTML(_ text: String) -> Bool {
        text.range(of: "(?is)<(html|body|div|p|br|span|table|a|b|i|ul|ol|li|h[1-6])\\b[^>]*/?>", options: .regularExpression) != nil
    }

    /// Escapes text for inclusion in an HTML body, turning newlines into <br>.
    public static func html(fromPlainText text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: "&", with: "&amp;")
        s = s.replacingOccurrences(of: "<", with: "&lt;")
        s = s.replacingOccurrences(of: ">", with: "&gt;")
        s = s.replacingOccurrences(of: "\"", with: "&quot;")
        s = s.replacingOccurrences(of: "\n", with: "<br>\n")
        return s
    }

    static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "ndash": "–", "mdash": "—", "hellip": "…", "copy": "©", "reg": "®", "trade": "™",
        "laquo": "«", "raquo": "»", "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’",
        "euro": "€", "pound": "£", "yen": "¥", "deg": "°", "middot": "·", "bull": "•",
        "auml": "ä", "ouml": "ö", "uuml": "ü", "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß",
        "eacute": "é", "egrave": "è", "agrave": "à", "aacute": "á", "ccedil": "ç", "ntilde": "ñ",
    ]

    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "&", let semi = text[idx...].firstIndex(of: ";"), text.distance(from: idx, to: semi) <= 10 {
                let body = String(text[text.index(after: idx)..<semi])
                var replacement: String?
                if body.hasPrefix("#x") || body.hasPrefix("#X") {
                    if let v = UInt32(body.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { replacement = String(Character(u)) }
                } else if body.hasPrefix("#") {
                    if let v = UInt32(body.dropFirst(1)), let u = Unicode.Scalar(v) { replacement = String(Character(u)) }
                } else {
                    replacement = namedEntities[body]
                }
                if let r = replacement {
                    out += r
                    idx = text.index(after: semi)
                    continue
                }
            }
            out.append(ch)
            idx = text.index(after: idx)
        }
        return out
    }
}
