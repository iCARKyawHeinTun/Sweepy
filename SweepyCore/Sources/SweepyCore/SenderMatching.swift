import Foundation

/// What a block rule covers: one exact address, or a domain and its subdomains.
public enum RuleKind: String, Codable, Sendable {
    case address
    case domain
}

public struct BlockRule: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var kind: RuleKind
    /// Lowercased address ("news@shop.com") or domain ("shop.com").
    public var value: String
    public var createdAt: Date

    public init(id: UUID = UUID(), kind: RuleKind, value: String, createdAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.value = value.lowercased()
        self.createdAt = createdAt
    }

    /// Text shown in the log's "Matching rule" column.
    public var label: String {
        kind == .address ? "Address: \(value)" : "Domain: \(value)"
    }
}

// MARK: - Reading the real From address

public enum SenderParser {
    /// Extracts the real email address from a From header, ignoring the display name.
    /// `"shop.com" <evil@other.net>` gives `evil@other.net`.
    public static func address(fromHeader header: String) -> String? {
        var text = header.trimmingCharacters(in: .whitespacesAndNewlines)
        // The real address is inside the last <...>; a display name may contain fake ones.
        if let close = text.lastIndex(of: ">"),
           let open = text[..<close].lastIndex(of: "<") {
            text = String(text[text.index(after: open)..<close])
        } else {
            // Plain form, maybe with a comment: a@b.com (Name)
            text = text.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
            let tokens = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," })
            guard let token = tokens.first(where: { $0.contains("@") }) else { return nil }
            text = String(token)
        }
        return normalizedAddress(text)
    }

    /// Lowercases and validates an address; returns nil if it is not one.
    public static func normalizedAddress(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'<>"))
        if text.lowercased().hasPrefix("mailto:") { text = String(text.dropFirst(7)) }
        text = text.lowercased()
        guard let at = text.lastIndex(of: "@") else { return nil }
        let local = text[..<at]
        guard !local.isEmpty, !local.contains(" ") else { return nil }
        guard let domain = normalizedDomain(String(text[text.index(after: at)...])) else { return nil }
        return "\(local)@\(domain)"
    }

    /// Lowercases and validates a domain such as "Mail.Shop.com." -> "mail.shop.com".
    public static func normalizedDomain(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("*.") { text = String(text.dropFirst(2)) }
        if text.hasPrefix("@") { text = String(text.dropFirst()) }
        if text.hasSuffix(".") { text = String(text.dropLast()) }
        let labels = text.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        for label in labels {
            guard !label.isEmpty,
                  label.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        }
        return text
    }

    public static func domain(of address: String) -> String? {
        guard let at = address.lastIndex(of: "@") else { return nil }
        return String(address[address.index(after: at)...]).lowercased()
    }
}

// MARK: - Public email providers

public enum PublicProviders {
    static let domains: Set<String> = [
        "gmail.com", "googlemail.com",
        "outlook.com", "hotmail.com", "live.com", "msn.com", "passport.com",
        "icloud.com", "me.com", "mac.com",
        "yahoo.com", "ymail.com", "rocketmail.com", "aol.com", "aim.com",
        "proton.me", "protonmail.com", "protonmail.ch", "pm.me",
        "gmx.com", "gmx.net", "gmx.de", "gmx.at", "gmx.ch", "web.de", "t-online.de", "freenet.de",
        "mail.com", "email.com", "zoho.com", "zohomail.com", "yandex.com", "yandex.ru", "ya.ru",
        "mail.ru", "inbox.ru", "list.ru", "bk.ru", "hey.com", "fastmail.com", "fastmail.fm",
        "tutanota.com", "tutanota.de", "tuta.io", "tuta.com", "qq.com", "163.com", "126.com",
        "yeah.net", "sina.com", "naver.com", "daum.net", "hanmail.net", "rediffmail.com",
        "orange.fr", "wanadoo.fr", "free.fr", "laposte.net", "libero.it", "virgilio.it",
        "comcast.net", "verizon.net", "att.net", "sbcglobal.net", "btinternet.com", "sky.com",
        "seznam.cz", "wp.pl", "o2.pl", "interia.pl", "onet.pl", "bigpond.com", "optusnet.com.au",
    ]
    /// Providers with many country versions (yahoo.co.uk, hotmail.de, outlook.jp ...).
    static let brands: Set<String> = ["yahoo", "hotmail", "outlook", "live", "gmx", "aol", "yandex"]

    /// True if many unrelated people share this domain, so blocking it would be too broad.
    public static func contains(_ domain: String) -> Bool {
        let d = domain.lowercased()
        if domains.contains(d) { return true }
        if let first = d.split(separator: ".").first, brands.contains(String(first)) { return true }
        return false
    }
}

// MARK: - Matching

public struct SenderMatcher: Sendable {
    private var addresses: [String: BlockRule] = [:]
    private var domains: [String: BlockRule] = [:]

    public init(rules: [BlockRule]) {
        for rule in rules {
            switch rule.kind {
            case .address: addresses[rule.value.lowercased()] = rule
            case .domain: domains[rule.value.lowercased()] = rule
            }
        }
    }

    /// The rule that catches this address, or nil. An address rule wins over a domain rule.
    /// A domain rule covers subdomains (mail.shop.com) but not lookalikes (myshop.com).
    public func match(address: String) -> BlockRule? {
        let a = address.lowercased()
        if let rule = addresses[a] { return rule }
        guard var domain = SenderParser.domain(of: a) else { return nil }
        while true {
            if let rule = domains[domain] { return rule }
            // Walk up one whole label: mail.shop.com -> shop.com -> com
            guard let dot = domain.firstIndex(of: ".") else { return nil }
            domain = String(domain[domain.index(after: dot)...])
        }
    }

    public func match(fromHeader: String) -> BlockRule? {
        guard let address = SenderParser.address(fromHeader: fromHeader) else { return nil }
        return match(address: address)
    }
}

// MARK: - Pasting many entries into the block list

public struct PastedRules: Equatable, Sendable {
    public var rules: [(kind: RuleKind, value: String)]
    /// Entries that are not an address or domain.
    public var invalid: [String]
    /// Domains of public providers, refused because they would block strangers.
    public var publicDomains: [String]

    public static func == (a: PastedRules, b: PastedRules) -> Bool {
        a.rules.map { "\($0.kind):\($0.value)" } == b.rules.map { "\($0.kind):\($0.value)" }
            && a.invalid == b.invalid && a.publicDomains == b.publicDomains
    }
}

public enum RuleInputParser {
    /// Reads pasted text: one entry per line, or separated by commas, semicolons or spaces.
    /// "news@shop.com", "Shop <news@shop.com>", "shop.com", "@shop.com" and "*.shop.com" all work.
    public static func parse(_ text: String) -> PastedRules {
        var result = PastedRules(rules: [], invalid: [], publicDomains: [])
        var seen = Set<String>()
        let pieces = text.split(whereSeparator: { "\n\r,;".contains($0) })
        for piece in pieces {
            let trimmed = piece.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let tokens: [String]
            if trimmed.contains("<") {
                tokens = [trimmed]
            } else {
                tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            }
            for token in tokens {
                let entry: (RuleKind, String)?
                if token.hasPrefix("@") || token.hasPrefix("*.") || !token.contains("@") {
                    entry = SenderParser.normalizedDomain(token).map { (.domain, $0) }
                } else if token.contains("<") {
                    entry = SenderParser.address(fromHeader: token).map { (.address, $0) }
                } else {
                    entry = SenderParser.normalizedAddress(token).map { (.address, $0) }
                }
                guard let (kind, value) = entry else {
                    result.invalid.append(token)
                    continue
                }
                if kind == .domain && PublicProviders.contains(value) {
                    result.publicDomains.append(value)
                    continue
                }
                let key = "\(kind.rawValue):\(value)"
                if seen.insert(key).inserted { result.rules.append((kind, value)) }
            }
        }
        return result
    }
}
