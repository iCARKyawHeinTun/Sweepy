import AppKit
import Foundation
import SweepyCore

enum MIME {
    /// Turns Gmail's message JSON into something the reader can show.
    static func detail(_ message: GMessage) -> MessageDetail {
        var html: String?
        var plain: String?
        if let payload = message.payload { collectBodies(payload, html: &html, plain: &plain) }
        let from = message.header("From") ?? ""
        return MessageDetail(
            id: message.id, threadId: message.threadId, fromHeader: from,
            fromName: GmailService.displayName(from),
            fromAddress: SenderParser.address(fromHeader: from) ?? from,
            to: message.header("To") ?? "", cc: message.header("Cc") ?? "",
            replyTo: message.header("Reply-To"),
            subject: message.header("Subject") ?? "(no subject)", date: message.date,
            snippet: GistCleaner.clean(message.snippet ?? ""), html: html, plainText: plain,
            messageIDHeader: message.header("Message-ID") ?? message.header("Message-Id"),
            references: message.header("References"), inReplyTo: message.header("In-Reply-To"),
            labelIds: Set(message.labelIds ?? []))
    }

    private static func collectBodies(_ part: GPart, html: inout String?, plain: inout String?) {
        let type = (part.mimeType ?? "").lowercased()
        let isAttachment = !(part.filename ?? "").isEmpty
        if !isAttachment, let data = part.body?.data, let text = decodeBase64URL(data) {
            if type == "text/html", html == nil { html = text }
            if type == "text/plain", plain == nil { plain = text }
        }
        for child in part.parts ?? [] { collectBodies(child, html: &html, plain: &plain) }
    }

    struct InlineImage {
        var contentID: String
        var mimeType: String
        var data: String?
        var attachmentID: String?
    }

    /// Image parts that carry a Content-ID, so the HTML can show them as "cid:…".
    /// Very large ones (over 5 MB) are skipped.
    static func inlineImageParts(_ part: GPart) -> [InlineImage] {
        var found: [InlineImage] = []
        let type = (part.mimeType ?? "").lowercased()
        if type.hasPrefix("image/"), (part.body?.size ?? 0) < 5_000_000,
           let header = part.headers?.first(where: { $0.name.caseInsensitiveCompare("Content-ID") == .orderedSame }) {
            let id = header.value.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            if !id.isEmpty {
                found.append(InlineImage(contentID: id, mimeType: type,
                                         data: part.body?.data, attachmentID: part.body?.attachmentId))
            }
        }
        for child in part.parts ?? [] { found += inlineImageParts(child) }
        return found
    }

    static func decodeBase64URL(_ text: String) -> String? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    // MARK: Reply

    /// Builds the raw email (RFC 2822) for a plain-text reply, base64url-encoded for Gmail.
    static func replyRaw(to: String, cc: String, subject: String, body: String, original: MessageDetail) -> String {
        composeRaw(to: to, cc: cc, subject: subject, body: body,
                   inReplyTo: original.messageIDHeader, references: original.references)
    }

    /// Builds a plain-text email (RFC 2822), base64url-encoded for Gmail.
    /// `inReplyTo` and `references` keep a reply in its conversation.
    static func composeRaw(to: String, cc: String, subject: String, body: String,
                           inReplyTo: String?, references: String?) -> String {
        func clean(_ value: String) -> String {
            // No line breaks in headers, so nothing can be injected.
            value.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        }
        var headers = [
            "To: \(clean(to))",
            "Subject: \(encodeHeader(clean(subject)))",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=\"UTF-8\"",
            "Content-Transfer-Encoding: base64",
        ]
        if !cc.trimmingCharacters(in: .whitespaces).isEmpty { headers.insert("Cc: \(clean(cc))", at: 1) }
        if to.trimmingCharacters(in: .whitespaces).isEmpty { headers.removeFirst() }
        if let id = inReplyTo {
            headers.append("In-Reply-To: \(clean(id))")
            let refs = [references, id].compactMap { $0 }.joined(separator: " ")
            headers.append("References: \(clean(refs))")
        }
        let encodedBody = Data(body.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        let raw = headers.joined(separator: "\r\n") + "\r\n\r\n" + encodedBody + "\r\n"
        return GoogleAuth.base64URL(Data(raw.utf8))
    }

    /// Rough plain text from HTML (for drafts written elsewhere with formatting).
    /// Works offline on purpose: nothing in the HTML is downloaded.
    static func plainText(fromHTML html: String) -> String {
        var text = html.replacingOccurrences(of: #"(?is)<(script|style)[^>]*>.*?</\1>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)<br\s*/?>|</(p|div|li|tr|h[1-6])>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        text = GistCleaner.decodeEntities(text).replacingOccurrences(of: "\u{00A0}", with: " ")
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func replySubject(_ subject: String) -> String {
        subject.lowercased().hasPrefix("re:") ? subject : "Re: \(subject)"
    }

    private static func encodeHeader(_ value: String) -> String {
        if value.allSatisfy({ $0.isASCII }) { return value }
        return "=?UTF-8?B?\(Data(value.utf8).base64EncodedString())?="
    }

    // MARK: Showing an email safely

    /// Wraps an email for the reader. External images (and all other remote content) are
    /// blocked by a Content Security Policy unless the user clicks "Load images".
    /// Scripts are also switched off in the web view itself.
    static func readerHTML(for message: MessageDetail, loadRemoteImages: Bool) -> String {
        let images = loadRemoteImages ? "img-src data: https: http:;" : "img-src data:;"
        let policy = "default-src 'none'; \(images) style-src 'unsafe-inline'; font-src data:;"
        let head = """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <style>
          :root { color-scheme: \(message.html == nil ? "light dark" : "light"); }
          body { font: 14px -apple-system, sans-serif; margin: 16px; word-wrap: break-word; }
          \(message.html == nil ? "" : "html { background: #fff; color: #000; }")
          pre { white-space: pre-wrap; font: 14px -apple-system, sans-serif; }
          img { max-width: 100%; }
          /* Keep the shape when a picture is narrowed, but respect a height the email
             sets on its own: small logos often have only a height. */
          img[width], img:not([height]) { height: auto; }
        </style></head><body>
        """
        let content: String
        if let html = message.html {
            // Links like "//cdn.example.com/logo.png" leave out https; the page has no
            // web address of its own, so fill it in or the picture can't load.
            content = html.replacingOccurrences(of: #"(?i)(src\s*=\s*["']?)//"#, with: "$1https://",
                                                options: .regularExpression)
        } else {
            let text = (message.plainText ?? message.snippet)
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            content = "<pre>\(text)</pre>"
        }
        return head + content + "</body></html>"
    }

    /// True if the email's HTML refers to remote images (so the "Load images" bar is useful).
    static func hasRemoteImages(_ message: MessageDetail) -> Bool {
        guard let html = message.html else { return false }
        // src, srcset or background pointing to the web, or a CSS url(...) that does.
        let pattern = #"(?i)((src|srcset|background)\s*=\s*["']?\s*(https?:)?//)|(url\(\s*["']?\s*(https?:)?//)"#
        return html.range(of: pattern, options: .regularExpression) != nil
    }
}
