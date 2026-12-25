import Foundation
import SweepyCore

/// A folder in the sidebar: a Gmail system label (Inbox, Sent ...) or one of your labels.
struct Mailbox: Hashable, Identifiable {
    var labelId: String
    var name: String
    var icon: String
    /// Hex colour of a user label, if it has one.
    var color: String?
    var id: String { labelId }

    static let inbox = Mailbox(labelId: GmailLabel.inbox, name: "Inbox", icon: "tray")
    static let starred = Mailbox(labelId: GmailLabel.starred, name: "Starred", icon: "star")
    static let sent = Mailbox(labelId: GmailLabel.sent, name: "Sent", icon: "paperplane")
    static let spam = Mailbox(labelId: "SPAM", name: "Spam", icon: "xmark.bin")
    static let trash = Mailbox(labelId: GmailLabel.trash, name: "Trash", icon: "trash")

    var isInbox: Bool { labelId == GmailLabel.inbox }
    var isSpam: Bool { labelId == "SPAM" }
    var isTrash: Bool { labelId == GmailLabel.trash }
    var isSent: Bool { labelId == GmailLabel.sent }
    var isUserLabel: Bool { labelId.hasPrefix("Label_") }
}

/// One of your own Gmail labels.
struct UserLabel: Identifiable, Hashable {
    var id: String
    var name: String
    var color: String?
}

/// A saved draft in the Drafts list.
struct DraftSummary: Identifiable, Equatable {
    var id: String
    var messageId: String
    var threadId: String?
    var to: String
    var subject: String
    var snippet: String
    var date: Date
}

/// One row in a mail list (a conversation, like Gmail shows it).
struct ThreadSummary: Identifiable, Equatable, Codable {
    var id: String
    var fromName: String
    var fromAddress: String
    var fromHeader: String
    /// Recipients of the latest email (shown in Sent).
    var toHeader: String
    /// Labels on any email of the conversation.
    var labelIds: Set<String>
    var subject: String
    var snippet: String
    var date: Date
    var unread: Bool
    var starred: Bool
    var messageCount: Int
    var messageIDs: [String]
    /// Gmail's change marker for the conversation; a new value means something changed.
    var version: String = ""
}

/// One email, opened.
struct MessageDetail: Identifiable, Equatable {
    var id: String
    var threadId: String
    var fromHeader: String
    var fromName: String
    var fromAddress: String
    var to: String
    var cc: String
    var replyTo: String?
    var subject: String
    var date: Date
    var snippet: String
    var html: String?
    var plainText: String?
    var messageIDHeader: String?
    var references: String?
    var inReplyTo: String?
    var labelIds: Set<String>
}

/// Gmail operations for the app, and the `MailService` the cleaner uses.
@MainActor
final class GmailService: MailService {
    let api: GmailAPI
    /// Conversation details already loaded, with Gmail's version marker (kept in memory only).
    private var summaryCache: [String: (version: String, summary: ThreadSummary)] = [:]

    /// Opened conversations (memory only).
    private var messageCache: [String: (version: String, messages: [MessageDetail])] = [:]

    func clearCache() {
        summaryCache.removeAll()
        messageCache.removeAll()
    }

    init(api: GmailAPI) {
        self.api = api
    }

    // MARK: MailService (used by the cleaner)

    func ensureLabel(named name: String) async throws -> String {
        if let id = try await findLabel(named: name) { return id }
        do {
            let created: GLabel = try await api.call(.post, "labels", body: GLabel(
                id: nil, name: name, labelListVisibility: "labelShow", messageListVisibility: "show"))
            if let id = created.id { return id }
        } catch MailError.http(409, _) {
            // Created at the same moment elsewhere; look it up again below.
        }
        guard let id = try await findLabel(named: name) else { throw MailError.invalidResponse }
        return id
    }

    private func findLabel(named name: String) async throws -> String? {
        let list: GLabelList = try await api.call(.get, "labels")
        return list.labels?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id
    }

    func currentHistoryId() async throws -> String {
        try await profile().historyId
    }

    func profile() async throws -> GProfile {
        try await api.call(.get, "profile")
    }

    func inboxAdditions(since historyId: String) async throws -> (ids: [String], historyId: String) {
        var ids: [String] = []
        var pageToken: String?
        var latest = historyId
        repeat {
            var query = [
                URLQueryItem(name: "startHistoryId", value: historyId),
                URLQueryItem(name: "historyTypes", value: "messageAdded"),
                URLQueryItem(name: "labelId", value: GmailLabel.inbox),
                URLQueryItem(name: "maxResults", value: "500"),
            ]
            if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let page: GHistoryList
            do {
                page = try await api.call(.get, "history", query: query)
            } catch MailError.notFound {
                // Gmail keeps history for a limited time; older positions need a full scan.
                throw MailError.historyExpired
            }
            for record in page.history ?? [] {
                for added in record.messagesAdded ?? [] { ids.append(added.message.id) }
            }
            if let id = page.historyId { latest = id }
            pageToken = page.nextPageToken
        } while pageToken != nil
        return (ids, latest)
    }

    func listMessageIDs(query: String?, labelIds: [String]) async throws -> [String] {
        try await listMessageIDs(query: query, labelIds: labelIds, limit: nil)
    }

    func listMessageIDs(query: String?, labelIds: [String], limit: Int?) async throws -> [String] {
        var ids: [String] = []
        var pageToken: String?
        repeat {
            var items = [URLQueryItem(name: "maxResults", value: String(min(limit ?? 500, 500)))]
            if let query { items.append(URLQueryItem(name: "q", value: query)) }
            items += labelIds.map { URLQueryItem(name: "labelIds", value: $0) }
            if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let page: GMessageList = try await api.call(.get, "messages", query: items)
            ids += page.messages?.map(\.id) ?? []
            pageToken = page.nextPageToken
            if let limit, ids.count >= limit { break }
        } while pageToken != nil
        return ids
    }

    func metadata(id: String) async throws -> MessageMeta {
        let message: GMessage = try await api.call(.get, "messages/\(id)", query: [
            URLQueryItem(name: "format", value: "metadata"),
            URLQueryItem(name: "metadataHeaders", value: "From"),
            URLQueryItem(name: "metadataHeaders", value: "Subject"),
        ])
        return MessageMeta(id: message.id, threadId: message.threadId,
                           labelIds: Set(message.labelIds ?? []),
                           fromHeader: message.header("From") ?? "",
                           subject: message.header("Subject") ?? "(no subject)",
                           snippet: message.snippet ?? "", internalDate: message.date)
    }

    func labels(id: String) async throws -> Set<String>? {
        do {
            let message: GMessage = try await api.call(.get, "messages/\(id)", query: [
                URLQueryItem(name: "format", value: "minimal"),
            ])
            return Set(message.labelIds ?? [])
        } catch MailError.notFound {
            return nil
        }
    }

    func modify(ids: [String], add: [String], remove: [String]) async throws {
        struct One: Encodable { var addLabelIds: [String]; var removeLabelIds: [String] }
        struct Many: Encodable { var ids: [String]; var addLabelIds: [String]; var removeLabelIds: [String] }
        if ids.count == 1 {
            let _: GEmpty = try await api.call(.post, "messages/\(ids[0])/modify",
                                               body: One(addLabelIds: add, removeLabelIds: remove))
        } else if !ids.isEmpty {
            // batchModify still acts on each message, never on whole threads.
            for start in stride(from: 0, to: ids.count, by: 1000) {
                let chunk = Array(ids[start..<min(start + 1000, ids.count)])
                let _: GEmpty = try await api.call(.post, "messages/batchModify",
                                                   body: Many(ids: chunk, addLabelIds: add, removeLabelIds: remove))
            }
        }
    }

    func trash(id: String) async throws {
        // messages.trash moves to Trash; Sweepy never calls the permanent delete endpoint.
        let _: GEmpty = try await api.call(.post, "messages/\(id)/trash")
    }

    // MARK: Inbox

    /// One page of a folder's conversations, newest first.
    /// Remembers conversations from a list saved at the last start, so the first refresh only
    /// fetches the ones that changed since (Gmail's change marker tells which).
    func rememberSummaries(_ threads: [ThreadSummary], labelId: String) {
        for thread in threads where !thread.version.isEmpty {
            let key = labelId + "|" + thread.id
            if summaryCache[key] == nil { summaryCache[key] = (thread.version, thread) }
        }
    }

    func threads(in mailbox: Mailbox, search: String, pageToken: String?) async throws -> (threads: [ThreadSummary], next: String?) {
        var query = [
            URLQueryItem(name: "labelIds", value: mailbox.labelId),
            URLQueryItem(name: "maxResults", value: "50"),
        ]
        if mailbox.isSpam || mailbox.isTrash {
            query.append(URLQueryItem(name: "includeSpamTrash", value: "true"))
        }
        let trimmed = search.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { query.append(URLQueryItem(name: "q", value: trimmed)) }
        if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        let list: GThreadList = try await api.call(.get, "threads", query: query)
        let refs = list.threads ?? []

        // Reuse what we already know about conversations that did not change since last time.
        var summaries: [String: ThreadSummary] = [:]
        var toFetch: [GThreadRef] = []
        for ref in refs {
            if let cached = summaryCache[mailbox.labelId + "|" + ref.id], let version = ref.historyId, cached.version == version {
                summaries[ref.id] = cached.summary
            } else {
                toFetch.append(ref)
            }
        }

        // Fetch the rest a few at a time to stay well under Gmail's rate limits.
        for start in stride(from: 0, to: toFetch.count, by: 10) {
            let chunk = toFetch[start..<min(start + 10, toFetch.count)]
            try await withThrowingTaskGroup(of: ThreadSummary?.self) { group in
                for ref in chunk {
                    group.addTask { try await self.threadSummary(id: ref.id, labelId: mailbox.labelId) }
                }
                for try await summary in group {
                    if let summary { summaries[summary.id] = summary }
                }
            }
            for ref in chunk {
                if let summary = summaries[ref.id], let version = ref.historyId {
                    summaryCache[mailbox.labelId + "|" + ref.id] = (version, summary)
                }
            }
        }
        if summaryCache.count > 2000 { summaryCache.removeAll() }
        return (refs.compactMap { ref in
            guard var summary = summaries[ref.id] else { return nil }
            summary.version = ref.historyId ?? ""
            return summary
        }, list.nextPageToken)
    }

    private func threadSummary(id: String, labelId: String) async throws -> ThreadSummary? {
        let thread: GThread
        do {
            thread = try await api.call(.get, "threads/\(id)", query: [
                URLQueryItem(name: "format", value: "metadata"),
                URLQueryItem(name: "metadataHeaders", value: "From"),
                URLQueryItem(name: "metadataHeaders", value: "Subject"),
                URLQueryItem(name: "metadataHeaders", value: "To"),
            ])
        } catch MailError.notFound {
            return nil
        }
        // Only the messages in this folder (a caught message leaves the others alone).
        let all = thread.messages ?? []
        let inFolder = all.filter { $0.labelIds?.contains(labelId) == true }
        let messages = inFolder.isEmpty ? all : inFolder
        guard let last = messages.last else { return nil }
        let fromHeader = last.header("From") ?? ""
        return ThreadSummary(
            id: thread.id,
            fromName: Self.displayName(fromHeader),
            fromAddress: SenderParser.address(fromHeader: fromHeader) ?? fromHeader,
            fromHeader: fromHeader,
            toHeader: last.header("To") ?? "",
            labelIds: Set(all.flatMap { $0.labelIds ?? [] }),
            subject: messages.first?.header("Subject") ?? "(no subject)",
            snippet: GistCleaner.clean(last.snippet ?? ""),
            date: last.date,
            unread: messages.contains { $0.labelIds?.contains(GmailLabel.unread) == true },
            starred: messages.contains { $0.labelIds?.contains(GmailLabel.starred) == true },
            messageCount: messages.count,
            messageIDs: messages.map(\.id))
    }

    /// One inbox conversation, for the list; nil if it is no longer in the inbox.
    func inboxSummary(id: String) async throws -> ThreadSummary? {
        guard let summary = try await threadSummary(id: id, labelId: GmailLabel.inbox),
              summary.labelIds.contains(GmailLabel.inbox) else { return nil }
        return summary
    }

    /// The emails of a conversation, with their bodies. Trashed ones only when looking at Trash.
    /// Reuses an already opened conversation when Gmail's change marker (`version`) is the same.
    func messages(inThread id: String, version: String = "", includeTrash: Bool = false) async throws -> [MessageDetail] {
        let key = "\(id)|\(includeTrash)"
        if !version.isEmpty, let cached = messageCache[key], cached.version == version {
            return cached.messages
        }
        // Already being fetched (for example by prefetch): wait for that instead of asking twice.
        if let running = inFlight[key], running.version == version {
            return try await running.task.value
        }
        let task = Task { try await self.fetchMessages(inThread: id, version: version, includeTrash: includeTrash) }
        inFlight[key] = (version, task)
        defer { if inFlight[key]?.version == version { inFlight[key] = nil } }
        return try await task.value
    }

    private var inFlight: [String: (version: String, task: Task<[MessageDetail], Error>)] = [:]
    private var prefetchTask: Task<Void, Never>?

    /// Fetches conversations before they are opened, like Gmail in the browser, so they open
    /// at once. Kept in memory only. A new call replaces the previous one.
    func prefetch(_ threads: [ThreadSummary], includeTrash: Bool = false) {
        prefetchTask?.cancel()
        let wanted = threads.filter { thread in
            guard !thread.version.isEmpty else { return false }
            return messageCache["\(thread.id)|\(includeTrash)"]?.version != thread.version
        }
        guard !wanted.isEmpty else { return }
        prefetchTask = Task {
            // A few at a time, so opening an email yourself is never stuck behind them.
            for start in stride(from: 0, to: wanted.count, by: 4) {
                if Task.isCancelled { return }
                let chunk = wanted[start..<min(start + 4, wanted.count)]
                await withTaskGroup(of: Void.self) { group in
                    for thread in chunk {
                        group.addTask { @MainActor in
                            _ = try? await self.messages(inThread: thread.id, version: thread.version,
                                                         includeTrash: includeTrash)
                        }
                    }
                }
            }
        }
    }

    private func fetchMessages(inThread id: String, version: String, includeTrash: Bool) async throws -> [MessageDetail] {
        let key = "\(id)|\(includeTrash)"
        let thread: GThread = try await api.call(.get, "threads/\(id)", query: [
            URLQueryItem(name: "format", value: "full"),
        ])
        var messages: [MessageDetail] = []
        for message in (thread.messages ?? []) where includeTrash || !(message.labelIds ?? []).contains(GmailLabel.trash) {
            var detail = MIME.detail(message)
            await embedInlineImages(of: message, into: &detail)
            messages.append(detail)
        }
        if !version.isEmpty {
            if messageCache.count > 200 { messageCache.removeAll() }
            messageCache[key] = (version, messages)
        }
        return messages
    }

    /// Pictures stored inside the email (such as icons in a signature) are referred to
    /// as "cid:…". They come from Gmail like the rest of the email, so they are put
    /// straight into the page and show without "Load images".
    private func embedInlineImages(of message: GMessage, into detail: inout MessageDetail) async {
        guard var html = detail.html, html.range(of: "cid:", options: .caseInsensitive) != nil,
              let payload = message.payload else { return }
        for part in MIME.inlineImageParts(payload) {
            guard html.contains("cid:\(part.contentID)") else { continue }
            var data = part.data
            if data == nil, let attachmentID = part.attachmentID {
                let attachment: GBody? = try? await api.call(
                    .get, "messages/\(message.id)/attachments/\(attachmentID)")
                data = attachment?.data
            }
            guard let data else { continue }
            let base64 = data.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            html = html.replacingOccurrences(of: "cid:\(part.contentID)",
                                             with: "data:\(part.mimeType);base64,\(base64)")
        }
        detail.html = html
    }

    // MARK: Labels

    /// Your own labels, sorted by name (Sweepy's "Deleting soon" is left out: it has its own screen).
    func userLabels() async throws -> [UserLabel] {
        let list: GLabelList = try await api.call(.get, "labels")
        return (list.labels ?? [])
            .filter { $0.type == "user" && $0.name.caseInsensitiveCompare(GmailLabel.deletingSoonName) != .orderedSame }
            .compactMap { label in label.id.map { UserLabel(id: $0, name: label.name, color: label.color?.backgroundColor) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func createLabel(named name: String) async throws -> UserLabel {
        let created: GLabel = try await api.call(.post, "labels", body: GLabel(
            id: nil, name: name, labelListVisibility: "labelShow", messageListVisibility: "show"))
        guard let id = created.id else { throw MailError.invalidResponse }
        return UserLabel(id: id, name: created.name, color: nil)
    }

    /// Adds or removes labels on a whole conversation, like Gmail does for labels.
    func modifyThread(_ id: String, add: [String], remove: [String]) async throws {
        struct Body: Encodable { var addLabelIds: [String]; var removeLabelIds: [String] }
        let _: GEmpty = try await api.call(.post, "threads/\(id)/modify", body: Body(addLabelIds: add, removeLabelIds: remove))
    }

    // MARK: Gmail filters

    /// Filters Sweepy made: they add the "Deleting soon" label and skip the inbox,
    /// and some also move the email to Trash.
    func sweepyFilters(labelId: String) async throws -> [SweepyFilter] {
        let list: GFilterList = try await api.call(.get, "settings/filters")
        return (list.filter ?? []).compactMap { filter in
            let added = Set(filter.action?.addLabelIds ?? [])
            guard let id = filter.id, let from = filter.criteria?.from,
                  added == [labelId] || added == [labelId, GmailLabel.trash],
                  filter.action?.removeLabelIds == [GmailLabel.inbox] else { return nil }
            return SweepyFilter(id: id, from: from, trashes: added.contains(GmailLabel.trash))
        }
    }

    /// `trash`: also move the email to Trash (Gmail's "Delete it"); Gmail removes it after 30 days.
    func createFilter(from: String, labelId: String, trash: Bool) async throws {
        let filter = GFilter(id: nil, criteria: .init(from: from),
                             action: .init(addLabelIds: trash ? [labelId, GmailLabel.trash] : [labelId],
                                           removeLabelIds: [GmailLabel.inbox]))
        do {
            let _: GFilter = try await api.call(.post, "settings/filters", body: filter, repeatable: false)
        } catch MailError.http(400, let message) where message.lowercased().contains("exists") {
            // Gmail already has this exact filter.
        }
    }

    func deleteFilter(id: String) async throws {
        do {
            let _: GEmpty = try await api.call(.delete, "settings/filters/\(id)")
        } catch MailError.notFound {
            // Already gone.
        }
    }

    // MARK: Spam

    func reportSpam(messageIDs ids: [String]) async throws {
        try await modify(ids: ids, add: ["SPAM"], remove: [GmailLabel.inbox])
    }

    func notSpam(messageIDs ids: [String]) async throws {
        try await modify(ids: ids, add: [GmailLabel.inbox], remove: ["SPAM"])
    }

    // MARK: Drafts

    func drafts() async throws -> [DraftSummary] {
        let list: GDraftList = try await api.call(.get, "drafts", query: [URLQueryItem(name: "maxResults", value: "100")])
        let ids = (list.drafts ?? []).compactMap(\.id)
        var found: [String: DraftSummary] = [:]
        for start in stride(from: 0, to: ids.count, by: 10) {
            let chunk = ids[start..<min(start + 10, ids.count)]
            try await withThrowingTaskGroup(of: DraftSummary?.self) { group in
                for id in chunk {
                    group.addTask {
                        let draft: GDraft
                        do {
                            draft = try await self.api.call(.get, "drafts/\(id)", query: [
                                URLQueryItem(name: "format", value: "metadata"),
                            ])
                        } catch MailError.notFound { return nil }
                        guard let message = draft.message else { return nil }
                        return DraftSummary(id: id, messageId: message.id, threadId: message.threadId,
                                            to: message.header("To") ?? "",
                                            subject: message.header("Subject") ?? "(no subject)",
                                            snippet: GistCleaner.clean(message.snippet ?? ""), date: message.date)
                    }
                }
                for try await draft in group { if let draft { found[draft.id] = draft } }
            }
        }
        return ids.compactMap { found[$0] }.sorted { $0.date > $1.date }
    }

    /// A draft with its full text, for editing.
    func draft(id: String) async throws -> MessageDetail {
        let draft: GDraft = try await api.call(.get, "drafts/\(id)", query: [URLQueryItem(name: "format", value: "full")])
        guard let message = draft.message else { throw MailError.invalidResponse }
        return MIME.detail(message)
    }

    /// Saves a draft (new or existing) and returns its ID.
    func saveDraft(id: String?, raw: String, threadId: String?) async throws -> String {
        let body = GDraftWrite(id: id, message: .init(raw: raw, threadId: threadId))
        let saved: GDraft
        if let id {
            saved = try await api.call(.put, "drafts/\(id)", body: body)
        } else {
            saved = try await api.call(.post, "drafts", body: body, repeatable: false)
        }
        guard let newID = saved.id ?? id else { throw MailError.invalidResponse }
        return newID
    }

    /// Sends a draft and returns the id of the sent email.
    @discardableResult
    func sendDraft(id: String) async throws -> String {
        struct Body: Encodable { var id: String }
        let sent: GMessage = try await api.call(.post, "drafts/send", body: Body(id: id), repeatable: false)
        return sent.id
    }

    /// Discards a draft (drafts have no Trash in Gmail).
    func deleteDraft(id: String) async throws {
        let _: GEmpty = try await api.call(.delete, "drafts/\(id)")
    }

    // MARK: Actions on a conversation (inbox buttons)

    func archive(threadMessageIDs ids: [String]) async throws {
        try await modify(ids: ids, add: [], remove: [GmailLabel.inbox])
    }

    func markRead(_ ids: [String]) async throws {
        try await modify(ids: ids, add: [], remove: [GmailLabel.unread])
    }

    func setStar(_ starred: Bool, messageIDs ids: [String]) async throws {
        if starred, let last = ids.last {
            try await modify(ids: [last], add: [GmailLabel.starred], remove: [])
        } else {
            try await modify(ids: ids, add: [], remove: [GmailLabel.starred])
        }
    }

    /// "Delete" in the inbox: moves the conversation's inbox emails to Trash.
    func trash(messageIDs ids: [String]) async throws {
        for id in ids { try await trash(id: id) }
    }

    func untrash(messageIDs ids: [String]) async throws {
        for id in ids { try await untrash(id: id) }
    }

    func untrash(id: String) async throws {
        let _: GEmpty = try await api.call(.post, "messages/\(id)/untrash")
    }

    /// True if the user has ever sent an email to this address or domain.
    func hasSentMail(to target: String) async throws -> Bool {
        let ids = try await listMessageIDs(query: "in:sent to:\(target)", labelIds: [], limit: 1)
        return !ids.isEmpty
    }

    /// Sends an email and returns the id of the sent email.
    @discardableResult
    func send(raw: String, threadId: String?) async throws -> String {
        struct Send: Encodable { var raw: String; var threadId: String? }
        let sent: GMessage = try await api.call(.post, "messages/send",
                                                body: Send(raw: raw, threadId: threadId), repeatable: false)
        return sent.id
    }

    nonisolated static func displayName(_ fromHeader: String) -> String {
        let name = Cleaner.displayName(fromHeader: fromHeader)
        if !name.isEmpty { return name }
        return SenderParser.address(fromHeader: fromHeader) ?? fromHeader
    }
}
