import SwiftUI
import SwiftData
import SweepyCore

/// The parts of the inbox: emails you rescued from Deleting soon (shown only when there are
/// some), new (unread from the last 7 days), older unread mail, read mail from the last
/// 7 days, and older read mail.
enum InboxPart: String, CaseIterable, Identifiable {
    case rescued = "Rescued"
    case new = "New"
    case unread = "Unread"
    case week = "This week"
    case older = "Older"

    var id: String { rawValue }

    /// Where a read email goes, by its date: today and the 6 days before are "This week".
    static func forRead(_ date: Date, now: Date = Date()) -> InboxPart {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        if let weekStart = calendar.date(byAdding: .day, value: -6, to: today), date >= weekStart { return .week }
        return .older
    }
}

@MainActor
final class MailboxModel: ObservableObject {
    let mailbox: Mailbox
    @Published var threads: [ThreadSummary] = []
    @Published var selection: ThreadSummary.ID?
    @Published var search = ""
    @Published var isLoading = false
    @Published var error: String?
    @Published var nextPage: String?
    /// Inbox parts that are open. New starts open; the others start closed at every launch.
    @Published var openParts: Set<InboxPart> = [.new, .rescued]
    /// Conversations with an email you rescued from Deleting soon in the last 7 days
    /// (set by the view from the Log before each load).
    var rescued = Set<ThreadSummary.ID>()
    /// Rescued emails that are in the list only because of that (too old to be loaded otherwise).
    private var rescuedOnly = Set<ThreadSummary.ID>()
    private var loadedSearch = ""
    private var loadedOnce = false
    /// Next batch of the Unread part's own search (older unread inbox emails), if any.
    @Published var unreadNext: String?
    /// Emails that are in the list only because of that search (not loaded otherwise).
    private var unreadOnly = Set<ThreadSummary.ID>()

    /// Where this folder's last list is saved (see AppModel.listCacheFolder).
    private let cacheURL: URL?

    init(mailbox: Mailbox, cacheURL: URL? = nil) {
        self.mailbox = mailbox
        self.cacheURL = cacheURL
        // Show the saved list at once; the reload right after brings it up to date.
        if let cacheURL, let data = try? Data(contentsOf: cacheURL),
           let saved = try? JSONDecoder().decode([ThreadSummary].self, from: data) {
            threads = saved
        }
    }

    /// Saves the list (not search results) for the next start.
    private func saveList() {
        guard let cacheURL, loadedSearch.isEmpty, search.isEmpty,
              let data = try? JSONEncoder().encode(Array(threads.prefix(200))) else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: cacheURL, options: .atomic)
        }
    }

    var selected: ThreadSummary? { threads.first { $0.id == selection } }

    /// Settings key: split the inbox into New, This week and Older (on by default).
    static let splitKey = "splitInbox"

    /// The inbox is split into parts if that setting is on, except while searching.
    var usesParts: Bool {
        let split = UserDefaults.standard.object(forKey: Self.splitKey) as? Bool ?? true
        return split && mailbox.isInbox && search.isEmpty
    }

    /// Emails you opened stay in New until the list reloads (on refresh, new mail, or coming
    /// back to the folder); the one still open stays until you pick another.
    private var keptNew = Set<ThreadSummary.ID>()

    func part(for thread: ThreadSummary) -> InboxPart {
        if rescued.contains(thread.id) { return .rescued }
        let byDate = InboxPart.forRead(thread.date)
        guard thread.unread || keptNew.contains(thread.id) else { return byDate }
        // Unread: New if it arrived this week, else the Unread part (so "Load more" never
        // fills New with old emails).
        return byDate == .week ? .new : .unread
    }

    /// Call when an email is marked as read because you opened it.
    func keepInNew(_ id: ThreadSummary.ID) { keptNew.insert(id) }

    /// False for an email inside a closed part.
    func isShown(_ thread: ThreadSummary) -> Bool {
        !usesParts || openParts.contains(part(for: thread))
    }

    func togglePart(_ part: InboxPart) {
        if openParts.contains(part) { openParts.remove(part) } else { openParts.insert(part) }
    }

    private var loadTask: Task<Void, Never>?

    /// Loads the folder. The loading runs on its own, so leaving the folder does not cancel it,
    /// and two reloads at the same time share one request.
    private var loadingSearch: String?

    func reload(_ gmail: GmailService) async {
        if let loadTask {
            if loadingSearch == search { return await loadTask.value }
            await loadTask.value // a different search: let the old one finish, then load again
        }
        let task = Task { await self.load(gmail) }
        loadTask = task
        loadingSearch = search
        await task.value
        if loadingSearch == search { loadTask = nil; loadingSearch = nil }
    }

    private func load(_ gmail: GmailService) async {
        isLoading = true
        defer { isLoading = false }
        do {
            if !loadedOnce { gmail.rememberSummaries(threads, labelId: mailbox.labelId) }
            let page = try await gmail.threads(in: mailbox, search: search, pageToken: nil)
            if loadedOnce, search == loadedSearch, nextPage != nil || threads.count > page.threads.count,
               let oldest = page.threads.last?.date {
                // A refresh (not a new search): update the newest emails, and keep the older ones
                // you loaded with "Load more" instead of dropping them.
                let fresh = Set(page.threads.map(\.id))
                let older = threads.filter { !fresh.contains($0.id) && $0.date < oldest }
                threads = page.threads + older
                if older.isEmpty { nextPage = page.next }
            } else if !loadedOnce, usesParts {
                // First load after start: keep the saved Unread emails until Unread's own search
                // below has checked them, so that part doesn't vanish and come back.
                let fresh = Set(page.threads.map(\.id))
                let keep = threads.filter {
                    !fresh.contains($0.id)
                        && (($0.unread && InboxPart.forRead($0.date) == .older) || rescued.contains($0.id))
                }
                threads = page.threads + keep
                unreadOnly = Set(keep.map(\.id))
                nextPage = page.next
            } else {
                threads = page.threads
                nextPage = page.next
            }
            loadedSearch = search
            loadedOnce = true // the saved list from the last start is replaced the first time
            // Read emails leave New now, except the one still open.
            keptNew = keptNew.filter { $0 == selection }
            error = nil
            if usesParts {
                try await loadUnread(gmail)
                try await loadRescued(gmail)
            }
            if let selection, !threads.contains(where: { $0.id == selection }) { self.selection = nil }
            saveList()
        } catch where error.isCancellation {
            // Not a problem: the list simply was not refreshed this time.
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    func loadMore(_ gmail: GmailService) async {
        guard let nextPage, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await gmail.threads(in: mailbox, search: loadedSearch, pageToken: nextPage)
            let known = Set(threads.map(\.id))
            threads += page.threads.filter { !known.contains($0.id) }
            unreadOnly.subtract(page.threads.map(\.id)) // now loaded the normal way too
            threads.sort { $0.date > $1.date }
            self.nextPage = page.next
        } catch where error.isCancellation {
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    /// The Unread part asks Gmail for its own emails (unread, in the inbox, from before this
    /// week), so it is complete whether or not you used "Load more".
    private static func unreadQuery(now: Date = Date()) -> String {
        let calendar = Calendar.current
        let weekStart = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) ?? now
        return "is:unread before:\(Int(weekStart.timeIntervalSince1970))"
    }

    private func loadUnread(_ gmail: GmailService) async throws {
        let page = try await gmail.threads(in: mailbox, search: Self.unreadQuery(), pageToken: nil)
        let found = Set(page.threads.map(\.id))
        // Drop the ones that were only here for Unread and are no longer unread (except the open one).
        threads.removeAll { unreadOnly.contains($0.id) && !found.contains($0.id) && $0.id != selection }
        unreadOnly = unreadOnly.filter { found.contains($0) || $0 == selection }
        merge(page.threads)
        unreadNext = page.next
    }

    /// Adds rescued emails that are not in the list yet (an old email can be rescued), and
    /// drops the ones that were only here for Rescued once their 7 days are over.
    private func loadRescued(_ gmail: GmailService) async throws {
        threads.removeAll { rescuedOnly.contains($0.id) && !rescued.contains($0.id) && $0.id != selection }
        rescuedOnly = rescuedOnly.filter { rescued.contains($0) || $0 == selection }
        let known = Set(threads.map(\.id))
        for id in rescued.subtracting(known).prefix(50) {
            // Nil if it left the inbox since (archived or moved to Trash).
            if let summary = try await gmail.inboxSummary(id: id) {
                threads.append(summary)
                rescuedOnly.insert(id)
            }
        }
        threads.sort { $0.date > $1.date }
    }

    func loadMoreUnread(_ gmail: GmailService) async {
        guard let token = unreadNext, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await gmail.threads(in: mailbox, search: Self.unreadQuery(), pageToken: token)
            merge(page.threads)
            unreadNext = page.next
        } catch where error.isCancellation {
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    /// Adds Unread emails to the list in date order; ones already in it are updated.
    private func merge(_ found: [ThreadSummary]) {
        for thread in found {
            if let index = threads.firstIndex(where: { $0.id == thread.id }) {
                threads[index] = thread
            } else {
                threads.append(thread)
                unreadOnly.insert(thread.id)
            }
        }
        threads.sort { $0.date > $1.date }
    }

    func update(_ id: String, _ change: (inout ThreadSummary) -> Void) {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        change(&threads[index])
        saveList()
    }

    /// Takes an email out of the list. If it was open, the next one opens
    /// (the one below it, or the one above if it was the last), like Apple Mail.
    func remove(_ id: String) {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        threads.remove(at: index)
        saveList()
        guard selection == id else { return }
        // The next shown email below, else the nearest one above; never one in a closed part.
        let below = threads[index...].first(where: isShown)
        let above = threads[..<index].last(where: isShown)
        selection = (below ?? above)?.id
    }
}

/// A mail folder: Inbox, Starred, Sent, Spam, Trash, or one of your labels.
struct MailboxView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var box: MailboxModel
    @State private var blockTarget: ThreadSummary?
    @State private var openMessages: [MessageDetail] = []
    @State private var newLabelFor: ThreadSummary?
    /// Watched so the list redraws as soon as the setting changes.
    @AppStorage(MailboxModel.splitKey) private var splitInbox = true
    /// Emails rescued from Deleting soon, for the inbox's Rescued part.
    @Query(filter: #Predicate<CaughtEntity> { $0.statusRaw == "rescued" }) private var rescuedRecords: [CaughtEntity]

    /// Conversations with an email rescued in the last 7 days.
    private var recentlyRescued: Set<String> {
        guard mailbox.isInbox else { return [] }
        let since = Date().addingTimeInterval(-7 * 86_400)
        return Set(rescuedRecords.filter { $0.statusChangedAt > since }.map(\.threadId))
    }

    init(box: MailboxModel) {
        self.box = box
    }

    private var mailbox: Mailbox { box.mailbox }

    var body: some View {
        HSplitView {
            list
                .frame(minWidth: 300, idealWidth: 360, maxWidth: 520)
            detail
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $box.search, placement: .toolbar, prompt: "Search \(mailbox.name)")
        .onSubmit(of: .search) { Task { await reload() } }
        .onChange(of: box.search) { _, newValue in
            if newValue.isEmpty { Task { await reload() } }
        }
        .task { await reload() }
        .onChange(of: model.mailRevision) { _, _ in Task { await reload() } }
        .onChange(of: model.lastCheck) { _, _ in Task { await reload() } }
        .toolbar { toolbar }
        .navigationTitle(mailbox.name)
        .sheet(item: $blockTarget) { thread in
            BlockSheet(fromHeader: thread.fromHeader, displayName: thread.fromName, messageIDs: thread.messageIDs)
        }
        .sheet(item: $newLabelFor) { thread in
            NewLabelSheet { label in
                Task { await setLabel(label.id, on: thread, to: true) }
            }
        }
    }

    // MARK: List

    /// Hides conversations whose emails were all just moved by Sweepy.
    private var visibleThreads: [ThreadSummary] {
        let hidden = model.hiddenMessageIDs
        guard mailbox.isInbox, !hidden.isEmpty else { return box.threads }
        return box.threads.filter { !$0.messageIDs.allSatisfy(hidden.contains) }
    }

    private func reload() async {
        box.rescued = recentlyRescued
        await box.reload(model.gmail)
        if mailbox.isInbox && box.error == nil { model.hiddenMessageIDs.removeAll() }
        prefetchTop()
    }

    /// The emails you are most likely to open next: the open one's neighbours first
    /// (the one below opens after a delete), then the top of the list, New first.
    private func prefetchTop() {
        guard box.search.isEmpty else { return }
        let shown = visibleThreads.filter(box.isShown)
        var picks: [ThreadSummary] = []
        if let id = box.selection, let index = shown.firstIndex(where: { $0.id == id }) {
            if index + 1 < shown.count { picks.append(shown[index + 1]) }
            if index > 0 { picks.append(shown[index - 1]) }
        }
        let newFirst = shown.filter { box.part(for: $0) == .new } + shown.filter { box.part(for: $0) != .new }
        for thread in newFirst where picks.count < 20 && !picks.contains(where: { $0.id == thread.id }) {
            picks.append(thread)
        }
        model.gmail.prefetch(picks, includeTrash: mailbox.isTrash)
    }

    private var list: some View {
        VStack(spacing: 0) {
            if mailbox.isInbox {
                // Always visible, unlike toolbar buttons that macOS hides in "»" when space runs out.
                HStack {
                    Picker("Inbox view", selection: $splitInbox) {
                        Text("Split").tag(true)
                        Text("One list").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("Split: New, This week and Older. One list: all emails, newest first.")
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                Divider()
            }
            mailList
        }
    }

    private var mailList: some View {
        List(selection: $box.selection) {
            if mailbox.isSpam || mailbox.isTrash {
                Text(mailbox.isSpam
                     ? "Gmail deletes spam by itself after 30 days. Sweepy's rules never touch this folder."
                     : "Gmail deletes emails in Trash by itself after about 30 days. Sweepy never deletes permanently.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = box.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if box.usesParts {
                ForEach(InboxPart.allCases) { part in
                    let items = visibleThreads.filter { box.part(for: $0) == part }
                    // New is always shown, so "0" makes clear that nothing is unread.
                    if !items.isEmpty || part == .new {
                        Section {
                            if box.openParts.contains(part) {
                                ForEach(items) { row($0) }
                                if part == .unread, box.unreadNext != nil {
                                    Button("Load more unread") { Task { await box.loadMoreUnread(model.gmail) } }
                                        .frame(maxWidth: .infinity)
                                        .selectionDisabled()
                                }
                                if items.isEmpty {
                                    Text("No new emails.")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .padding(.vertical, 4)
                                        .selectionDisabled()
                                }
                            }
                        } header: {
                            FoldHeader(title: part.rawValue, count: items.count,
                                       expanded: box.openParts.contains(part),
                                       toggle: { withAnimation(.easeInOut(duration: 0.15)) { box.togglePart(part) } }) {
                                if let unread = unreadText(items) {
                                    Text(unread)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .font(.callout.weight(.semibold))
                            .padding(.vertical, 2)
                        }
                    }
                }
            } else {
                ForEach(visibleThreads) { row($0) }
            }
            if box.nextPage != nil {
                Button("Load more") { Task { await box.loadMore(model.gmail) } }
                    .frame(maxWidth: .infinity)
            }
        }
        .overlay {
            if box.isLoading && box.threads.isEmpty {
                ProgressView()
            } else if !box.isLoading && visibleThreads.isEmpty && box.error == nil {
                ContentUnavailableView(box.search.isEmpty ? "\(mailbox.name) is empty" : "No results",
                                       systemImage: mailbox.icon)
            }
        }
    }

    private func row(_ thread: ThreadSummary) -> some View {
        ThreadRow(thread: thread, showRecipient: mailbox.isSent,
                  labels: model.labels.filter { thread.labelIds.contains($0.id) && $0.id != mailbox.labelId })
            .tag(thread.id)
            .contextMenu { contextMenu(for: thread) }
    }

    private func unreadText(_ items: [ThreadSummary]) -> String? {
        let unread = items.filter(\.unread).count
        return unread == 0 ? nil : "\(unread) unread"
    }

    @ViewBuilder
    private func contextMenu(for thread: ThreadSummary) -> some View {
        if !mailbox.isSent {
            Button("Block \(thread.fromAddress)…") { blockTarget = thread }
            Button("Copy Sender Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(thread.fromAddress, forType: .string)
                model.show("Copied \(thread.fromAddress)")
            }
            Divider()
        }
        if mailbox.isSpam {
            Button("Not spam") { Task { await notSpam(thread) } }
        } else if mailbox.isTrash {
            Button("Move to Inbox") { Task { await restore(thread) } }
        } else {
            if mailbox.isInbox { Button("Archive") { Task { await archive(thread) } } }
            Button(thread.starred ? "Remove star" : "Star") { Task { await toggleStar(thread) } }
            labelMenu(for: thread)
            if !mailbox.isSent { Button("Report spam") { Task { await reportSpam(thread) } } }
        }
        if !mailbox.isTrash {
            Button("Move to Trash") { Task { await delete(thread) } }
        }
    }

    /// Ticks for each of your labels; choosing one adds or removes it on the conversation.
    private func labelMenu(for thread: ThreadSummary) -> some View {
        Menu("Label") {
            ForEach(model.labels) { label in
                // A Toggle shows the standard Mac tick next to labels the email has.
                Toggle(label.name, isOn: Binding(
                    get: { thread.labelIds.contains(label.id) },
                    set: { on in Task { await setLabel(label.id, on: thread, to: on) } }))
            }
            if !model.labels.isEmpty { Divider() }
            Button("New label…") { newLabelFor = thread }
        }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let thread = box.selected {
            ThreadReader(thread: thread, messages: $openMessages, includeTrash: mailbox.isTrash,
                         onBlock: { blockTarget = thread },
                         onReply: { model.compose = .reply($0) },
                         onClose: { box.selection = nil },
                         labels: model.labels.filter { thread.labelIds.contains($0.id) },
                         onRemoveLabel: { id in Task { await setLabel(id, on: thread, to: false) } })
                .id(thread.id)
                .task(id: thread.id) {
                    prefetchTop()
                    if thread.unread {
                        box.keepInNew(thread.id)
                        try? await model.gmail.markRead(thread.messageIDs)
                        box.update(thread.id) { $0.unread = false }
                    }
                }
        } else {
            NothingSelectedView(count: visibleThreads.count, folder: mailbox.name)
        }
    }

    // MARK: Toolbar and actions

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button { model.compose = .new } label: {
                Label("New email", systemImage: "square.and.pencil")
            }
            .help("New email (⌘N)")

            Button { Task { await reload() } } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .help("Refresh (⇧⌘R)")
            .keyboardShortcut("r", modifiers: [.command, .shift])

            Button {
                if let message = openMessages.last { model.compose = .reply(message) }
            } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
            .help("Reply (⌘R)")
            .keyboardShortcut("r", modifiers: .command)
            .disabled(openMessages.isEmpty)

            if mailbox.isSpam {
                Button { if let t = box.selected { Task { await notSpam(t) } } } label: {
                    Label("Not spam", systemImage: "tray.and.arrow.down")
                }
                .help("Not spam: move back to the inbox (⇧⌘J)")
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .disabled(box.selected == nil)
            } else if mailbox.isTrash {
                Button { if let t = box.selected { Task { await restore(t) } } } label: {
                    Label("Move to Inbox", systemImage: "tray.and.arrow.up")
                }
                .help("Move back to the inbox")
                .disabled(box.selected == nil)
            } else {
                if mailbox.isInbox {
                    Button { if let t = box.selected { Task { await archive(t) } } } label: {
                        Label("Archive", systemImage: "archivebox")
                    }
                    .help("Archive (⌘E)")
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(box.selected == nil)
                }
                if !mailbox.isSent {
                    Button { if let t = box.selected { Task { await reportSpam(t) } } } label: {
                        Label("Report spam", systemImage: "xmark.octagon")
                    }
                    .help("Report spam (⇧⌘J)")
                    .keyboardShortcut("j", modifiers: [.command, .shift])
                    .disabled(box.selected == nil)
                }
            }

            if !mailbox.isTrash {
                Button { if let t = box.selected { Task { await delete(t) } } } label: {
                    Label("Delete", systemImage: "trash")
                }
                .help("Move to Trash (⌘⌫)")
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(box.selected == nil)
            }

            if !mailbox.isSent {
                Button { if let t = box.selected { blockTarget = t } } label: {
                    Label("Block", systemImage: "hand.raised")
                }
                .help("Block this sender (⇧⌘B)")
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(box.selected == nil)
            }

            if !mailbox.isSpam && !mailbox.isTrash {
                if let thread = box.selected {
                    labelMenu(for: thread)
                        .help("Add or remove labels")
                } else {
                    Button {} label: { Label("Label", systemImage: "tag") }.disabled(true)
                }

                Button { if let t = box.selected { Task { await toggleStar(t) } } } label: {
                    Label("Star", systemImage: box.selected?.starred == true ? "star.fill" : "star")
                }
                .help("Star (⇧⌘L)")
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(box.selected == nil)
            }
        }
    }

    /// Runs a Gmail change, removes the row if it left this folder, and offers Undo.
    private func perform(_ thread: ThreadSummary, done: String, leavesFolder: Bool,
                         action: () async throws -> Void, undo: (() async throws -> Void)? = nil) async {
        do {
            try await action()
            if leavesFolder { box.remove(thread.id) } else { await reload() }
            if let undo {
                model.show(done) {
                    Task {
                        do {
                            try await undo()
                            model.show("Undone")
                        } catch {
                            model.show("Undo failed: \(AppModel.describe(error))")
                        }
                        await reload()
                    }
                }
            } else {
                model.show(done)
            }
        } catch {
            model.show("Failed: \(AppModel.describe(error))")
        }
    }

    private func archive(_ thread: ThreadSummary) async {
        await perform(thread, done: "Archived", leavesFolder: true,
                      action: { try await model.gmail.archive(threadMessageIDs: thread.messageIDs) },
                      undo: { try await model.gmail.modify(ids: thread.messageIDs, add: [GmailLabel.inbox], remove: []) })
    }

    private func delete(_ thread: ThreadSummary) async {
        await perform(thread, done: "Moved to Trash", leavesFolder: true,
                      action: { try await model.gmail.trash(messageIDs: thread.messageIDs) },
                      undo: {
                          try await model.gmail.untrash(messageIDs: thread.messageIDs)
                          // Gmail takes the Inbox label away when an email goes to Trash, and
                          // "untrash" does not give it back: without this the email would land
                          // in All Mail instead of the inbox.
                          let restore = thread.labelIds.intersection([GmailLabel.inbox])
                          if !restore.isEmpty {
                              try await model.gmail.modify(ids: thread.messageIDs, add: Array(restore), remove: [])
                          }
                      })
    }

    private func restore(_ thread: ThreadSummary) async {
        await perform(thread, done: "Moved to Inbox", leavesFolder: true,
                      action: { try await model.gmail.untrash(messageIDs: thread.messageIDs) })
    }

    private func reportSpam(_ thread: ThreadSummary) async {
        await perform(thread, done: "Reported as spam", leavesFolder: true,
                      action: { try await model.gmail.reportSpam(messageIDs: thread.messageIDs) },
                      undo: { try await model.gmail.notSpam(messageIDs: thread.messageIDs) })
    }

    private func notSpam(_ thread: ThreadSummary) async {
        await perform(thread, done: "Moved to Inbox (not spam)", leavesFolder: true,
                      action: { try await model.gmail.notSpam(messageIDs: thread.messageIDs) },
                      undo: { try await model.gmail.reportSpam(messageIDs: thread.messageIDs) })
    }

    private func setLabel(_ labelId: String, on thread: ThreadSummary, to on: Bool) async {
        let name = model.labels.first { $0.id == labelId }?.name ?? "label"
        do {
            try await model.gmail.modifyThread(thread.id, add: on ? [labelId] : [], remove: on ? [] : [labelId])
            box.update(thread.id) { if on { $0.labelIds.insert(labelId) } else { $0.labelIds.remove(labelId) } }
            if !on && mailbox.labelId == labelId { box.remove(thread.id) }
            model.show(on ? "Added label \(name)" : "Removed label \(name)")
        } catch {
            model.show("Label failed: \(AppModel.describe(error))")
        }
    }

    private func toggleStar(_ thread: ThreadSummary) async {
        do {
            try await model.gmail.setStar(!thread.starred, messageIDs: thread.messageIDs)
            box.update(thread.id) { $0.starred.toggle() }
            if thread.starred && mailbox.labelId == GmailLabel.starred { box.remove(thread.id) }
        } catch {
            model.show("Star failed: \(AppModel.describe(error))")
        }
    }
}

/// A label shown as a small coloured tag, with an optional × to remove it.
struct LabelTag: View {
    let label: UserLabel
    var large = false
    var onRemove: (() -> Void)?

    var body: some View {
        let tint = label.color.flatMap(Color.init(hex:)) ?? .secondary
        HStack(spacing: 3) {
            Text(label.name).lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                }
                .buttonStyle(.plain)
                .help("Remove the label \(label.name)")
            }
        }
        .font((large ? Font.caption : .caption2).weight(.medium))
        .padding(.horizontal, large ? 8 : 6)
        .padding(.vertical, large ? 2 : 1)
        .foregroundStyle(tint)
        .background(tint.opacity(0.15), in: Capsule())
        .help(onRemove == nil ? "Label: \(label.name)" : "")
    }
}

struct ThreadRow: View {
    let thread: ThreadSummary
    var showRecipient = false
    /// Your labels on this conversation, shown as small tags.
    var labels: [UserLabel] = []

    private var name: String {
        guard showRecipient else { return thread.fromName }
        let first = thread.toHeader.split(separator: ",").first.map(String.init) ?? thread.toHeader
        return "To: " + GmailService.displayName(first)
    }

    private var avatarName: String {
        showRecipient ? String(name.dropFirst(4)) : thread.fromName
    }

    private var labelTags: some View {
        HStack(spacing: 4) {
            ForEach(labels.prefix(3)) { label in
                LabelTag(label: label)
            }
            if labels.count > 3 {
                Text("+\(labels.count - 3)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help(labels.dropFirst(3).map(\.name).joined(separator: ", "))
            }
        }
        .padding(.top, 1)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SenderAvatar(name: avatarName, address: showRecipient ? avatarName : thread.fromAddress, size: 32)
                .overlay(alignment: .topLeading) {
                    if thread.unread {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(.background, lineWidth: 2))
                            .offset(x: -3, y: -2)
                            .accessibilityLabel("Unread")
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.body.weight(thread.unread ? .bold : .medium))
                        .lineLimit(1)
                    if thread.messageCount > 1 {
                        Text("\(thread.messageCount)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                    Spacer(minLength: 4)
                    if thread.starred {
                        Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption2)
                    }
                    Text(Self.format(thread.date))
                        .font(.caption)
                        .foregroundStyle(thread.unread ? Color.accentColor : .secondary)
                        .monospacedDigit()
                }
                Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                    .font(.callout.weight(thread.unread ? .semibold : .regular))
                    .foregroundStyle(thread.unread ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.85)))
                    .lineLimit(1)
                Text(thread.snippet)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if !labels.isEmpty { labelTags }
            }
        }
        .padding(.vertical, 6)
    }

    static func format(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(date: .numeric, time: .omitted)
    }
}

/// The reading pane before an email is picked.
struct NothingSelectedView: View {
    let count: Int
    let folder: String

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 72, height: 72)
                .opacity(0.9)
            Text(count == 0 ? "Nothing here" : "\(count) \(count == 1 ? "conversation" : "conversations") in \(folder)")
                .font(.title3.weight(.semibold))
            Text("Select an email to read it.")
                .foregroundStyle(.secondary)
            HStack(spacing: 22) {
                shortcut("⌘⌫", "Trash")
                shortcut("⌘E", "Archive")
                shortcut("⇧⌘B", "Block sender")
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }

    /// A key shown like a keyboard key, with what it does next to it.
    private func shortcut(_ keys: String, _ action: String) -> some View {
        HStack(spacing: 8) {
            Text(keys)
                .font(.callout.monospaced().weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.2)))
            Text(action)
                .font(.body)
                .foregroundStyle(.primary)
        }
    }
}

struct NewLabelSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var onCreated: (UserLabel) -> Void
    @State private var name = ""
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New label").font(.title2.bold())
            TextField("Label name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
            Text("Use a slash for a sub-label, for example \"Trips/2027\".")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    Task {
                        saving = true
                        defer { saving = false }
                        do {
                            let label = try await model.createLabel(named: name.trimmingCharacters(in: .whitespaces))
                            onCreated(label)
                            dismiss()
                        } catch {
                            self.error = AppModel.describe(error)
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
    }
}
