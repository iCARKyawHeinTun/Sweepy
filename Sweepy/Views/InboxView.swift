import SwiftUI
import SweepyCore

@MainActor
final class MailboxModel: ObservableObject {
    let mailbox: Mailbox
    @Published var threads: [ThreadSummary] = []
    @Published var selection: ThreadSummary.ID?
    @Published var search = ""
    @Published var isLoading = false
    @Published var error: String?
    @Published var nextPage: String?
    private var loadedSearch = ""

    init(mailbox: Mailbox) {
        self.mailbox = mailbox
    }

    var selected: ThreadSummary? { threads.first { $0.id == selection } }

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
            let page = try await gmail.threads(in: mailbox, search: search, pageToken: nil)
            threads = page.threads
            nextPage = page.next
            loadedSearch = search
            error = nil
            if let selection, !threads.contains(where: { $0.id == selection }) { self.selection = nil }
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
            self.nextPage = page.next
        } catch where error.isCancellation {
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    func update(_ id: String, _ change: (inout ThreadSummary) -> Void) {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        change(&threads[index])
    }

    /// Takes an email out of the list. If it was open, the next one opens
    /// (the one below it, or the one above if it was the last), like Apple Mail.
    func remove(_ id: String) {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        threads.remove(at: index)
        guard selection == id else { return }
        if threads.isEmpty {
            selection = nil
        } else {
            selection = threads[min(index, threads.count - 1)].id
        }
    }
}

/// A mail folder: Inbox, Starred, Sent, Spam, Trash, or one of your labels.
struct MailboxView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var box: MailboxModel
    @State private var blockTarget: ThreadSummary?
    @State private var openMessages: [MessageDetail] = []
    @State private var newLabelFor: ThreadSummary?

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
            BlockSheet(fromHeader: thread.fromHeader, displayName: thread.fromName)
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
        await box.reload(model.gmail)
        if mailbox.isInbox && box.error == nil { model.hiddenMessageIDs.removeAll() }
    }

    private var list: some View {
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
            ForEach(visibleThreads) { thread in
                ThreadRow(thread: thread, showRecipient: mailbox.isSent)
                    .tag(thread.id)
                    .contextMenu { contextMenu(for: thread) }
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

    @ViewBuilder
    private func contextMenu(for thread: ThreadSummary) -> some View {
        if !mailbox.isSent {
            Button("Block \(thread.fromAddress)…") { blockTarget = thread }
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
                let on = thread.labelIds.contains(label.id)
                Button {
                    Task { await setLabel(label.id, on: thread, to: !on) }
                } label: {
                    if on { Label(label.name, systemImage: "checkmark") } else { Text(label.name) }
                }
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
                         onReply: { model.compose = .reply($0) })
                .id(thread.id)
                .task(id: thread.id) {
                    if thread.unread {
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

struct ThreadRow: View {
    let thread: ThreadSummary
    var showRecipient = false

    private var name: String {
        guard showRecipient else { return thread.fromName }
        let first = thread.toHeader.split(separator: ",").first.map(String.init) ?? thread.toHeader
        return "To: " + GmailService.displayName(first)
    }

    private var avatarName: String {
        showRecipient ? String(name.dropFirst(4)) : thread.fromName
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
            HStack(spacing: 18) {
                shortcut("⌘⌫", "Trash")
                shortcut("⌘E", "Archive")
                shortcut("⇧⌘B", "Block sender")
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }

    private func shortcut(_ keys: String, _ action: String) -> some View {
        HStack(spacing: 6) {
            Text(keys)
                .font(.caption.monospaced().weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            Text(action).font(.caption).foregroundStyle(.secondary)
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
