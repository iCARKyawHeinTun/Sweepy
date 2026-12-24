import Foundation

public enum GistCleaner {
    public static let maxLength = 200

    /// Turns Gmail's preview text into a clean one-line gist of at most 200 characters.
    public static func clean(_ snippet: String) -> String {
        var text = decodeEntities(snippet)
        // Invisible characters that newsletters use to pad the preview.
        let invisible: Set<Unicode.Scalar> = [
            "\u{200B}", "\u{200C}", "\u{200D}", "\u{200E}", "\u{200F}", "\u{034F}", "\u{00AD}",
            "\u{FEFF}", "\u{2060}", "\u{2061}", "\u{2062}", "\u{2063}", "\u{2064}", "\u{180E}",
        ]
        text = String(String.UnicodeScalarView(text.unicodeScalars.filter { !invisible.contains($0) }))
        text = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespaces)
        return truncate(text, to: maxLength)
    }

    static func truncate(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        var cut = String(text.prefix(limit - 1))
        // Prefer ending at a word break if one is close.
        if let space = cut.lastIndex(of: " "), cut.distance(from: space, to: cut.endIndex) < 40 {
            cut = String(cut[..<space])
        }
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }

    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
            "ndash": "–", "mdash": "—", "hellip": "…", "rsquo": "’", "lsquo": "‘",
            "rdquo": "”", "ldquo": "“", "zwnj": "\u{200C}", "zwj": "\u{200D}", "shy": "\u{00AD}",
            "copy": "©", "reg": "®", "trade": "™", "euro": "€",
        ]
        var out = ""
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "&", let semi = text[i...].prefix(12).firstIndex(of: ";") {
                let name = String(text[text.index(after: i)..<semi])
                var replacement: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) }
                } else if name.hasPrefix("#") {
                    replacement = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String($0) }
                } else {
                    replacement = named[name.lowercased()]
                }
                if let replacement {
                    out += replacement
                    i = text.index(after: semi)
                    continue
                }
            }
            out.append(text[i])
            i = text.index(after: i)
        }
        return out
    }
}

public enum CSVExport {
    public static let header = ["Date received", "Date filtered", "Sender", "Subject", "Gist", "Matching rule", "Status"]

    public static func csv(for records: [CaughtRecord]) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withSpaceBetweenDateAndTime]
        formatter.timeZone = .current
        var lines = [header.map(field).joined(separator: ",")]
        for r in records {
            let sender = r.fromName.isEmpty ? r.fromAddress : "\(r.fromName) <\(r.fromAddress)>"
            let row = [formatter.string(from: r.receivedAt), formatter.string(from: r.caughtAt),
                       sender, r.subject, r.gist, r.ruleText, r.status.title]
            lines.append(row.map(field).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Quotes a value when needed, and stops spreadsheets from running it as a formula.
    public static func field(_ value: String) -> String {
        var v = value
        if let first = v.first, "=+-@\t\r".contains(first) { v = "'" + v }
        if v.contains(where: { ",\"\n\r".contains($0) }) {
            v = "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return v
    }
}
