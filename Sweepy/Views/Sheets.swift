import SwiftUI
import SweepyCore

// MARK: - Compose (new email, reply, draft)

enum ComposeContext: Identifiable {
    case new
    case reply(MessageDetail)
    case draft(DraftSummary)

    var id: String {
        switch self {
        case .new: return "new"
        case .reply(let message): return "reply-\(message.id)"
        case .draft(let draft): return "draft-\(draft.id)"
        }
    }
}

struct ComposeSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let context: ComposeContext

    @State private var to = ""
    @State private var cc = ""
    @State private var subject = ""
    @State private var text = ""
    @State private var draftID: String?
    @State private var threadID: String?
    @State private var inReplyTo: String?
    @State private var references: String?
    @State private var saved = ""
    @State private var loading = false
    @State private var busy = false
    @State private var error: String?
    @State private var askToClose = false

    private var snapshot: String { [to, cc, subject, text].joined(separator: "\u{1}") }
    private var hasChanges: Bool { snapshot != saved }

    private var title: String {
        switch context {
        case .new: return "New email"
        case .reply: return "Reply"
        case .draft: return "Draft"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.title2.bold())
                Spacer()
                if draftID != nil && !hasChanges {
                    Text("Draft saved").font(.caption).foregroundStyle(.secondary)
                }
            }
            if loading {
                ProgressView("Opening draft…").frame(maxWidth: .infinity, minHeight: 300)
            } else {
                Form {
                    TextField("To", text: $to, prompt: Text("name@example.com, another@example.com"))
                    TextField("Cc", text: $cc)
                    TextField("Subject", text: $subject)
                }
                TextEditor(text: $text)
                    .font(.body)
                    .frame(minHeight: 260)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button(role: .destructive) { Task { await discard() } } label: {
                    Label("Discard", systemImage: "trash")
                }
                .help(draftID == nil ? "Close without saving" : "Delete this draft")
                Spacer()
                Button("Close") { close() }
                    .keyboardShortcut(.cancelAction)
                Button("Save draft") { Task { await saveDraft() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(busy || !hasChanges)
                Button(busy ? "Sending…" : "Send") { Task { await send() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || to.trimmingCharacters(in: .whitespaces).isEmpty)
                    .help("Send (⌘Return)")
            }
        }
        .padding(20)
        .frame(width: 620)
        .interactiveDismissDisabled(hasChanges)
        .confirmationDialog("Save this email as a draft?", isPresented: $askToClose) {
            Button("Save draft") { Task { if await saveDraft() { dismiss() } } }
            Button("Don't save", role: .destructive) { dismiss() }
            Button("Keep writing", role: .cancel) {}
        } message: {
            Text("You can finish it later from Drafts, here or in Gmail.")
        }
        .task { await prepare() }
    }

    private func prepare() async {
        switch context {
        case .new:
            break
        case .reply(let original):
            to = original.replyTo ?? original.fromHeader
            subject = MIME.replySubject(original.subject)
            let quoted = (original.plainText ?? original.snippet)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { "> \($0)" }.joined(separator: "\n")
            text = "\n\nOn \(original.date.formatted(date: .abbreviated, time: .shortened)), \(original.fromName) wrote:\n" + quoted
            threadID = original.threadId
            inReplyTo = original.messageIDHeader
            references = original.references
        case .draft(let summary):
            loading = true
            defer { loading = false }
            do {
                let draft = try await model.gmail.draft(id: summary.id)
                draftID = summary.id
                to = draft.to
                cc = draft.cc
                subject = draft.subject == "(no subject)" ? "" : draft.subject
                text = draft.plainText ?? MIME.plainText(fromHTML: draft.html ?? "")
                threadID = summary.threadId
                inReplyTo = draft.inReplyTo
                references = draft.references
            } catch {
                self.error = "Could not open the draft: \(AppModel.describe(error))"
            }
        }
        saved = snapshot
    }

    private var raw: String {
        MIME.composeRaw(to: to, cc: cc, subject: subject, body: text, inReplyTo: inReplyTo, references: references)
    }

    @discardableResult
    private func saveDraft() async -> Bool {
        busy = true
        defer { busy = false }
        do {
            draftID = try await model.gmail.saveDraft(id: draftID, raw: raw, threadId: threadID)
            saved = snapshot
            error = nil
            model.draftsChanged()
            return true
        } catch {
            self.error = "Not saved: \(AppModel.describe(error))"
            return false
        }
    }

    private func send() async {
        busy = true
        defer { busy = false }
        do {
            if let draftID {
                // Update the draft first so exactly what you see is sent, then send it.
                _ = try await model.gmail.saveDraft(id: draftID, raw: raw, threadId: threadID)
                try await model.gmail.sendDraft(id: draftID)
            } else {
                try await model.gmail.send(raw: raw, threadId: threadID)
            }
            model.draftsChanged()
            model.show("Sent")
            dismiss()
        } catch {
            self.error = "Not sent: \(AppModel.describe(error))"
        }
    }

    private func discard() async {
        if let draftID {
            do {
                try await model.gmail.deleteDraft(id: draftID)
                model.draftsChanged()
                model.show("Draft discarded")
            } catch {
                self.error = "Could not discard: \(AppModel.describe(error))"
                return
            }
        }
        dismiss()
    }

    private func close() {
        if hasChanges { askToClose = true } else { dismiss() }
    }
}

// MARK: - Drafts

struct DraftsView: View {
    @EnvironmentObject var model: AppModel
    @State private var drafts: [DraftSummary] = []
    @State private var loading = false
    @State private var error: String?
    @State private var search = ""

    private var shown: [DraftSummary] {
        let s = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return drafts }
        return drafts.filter { "\($0.to) \($0.subject) \($0.snippet)".lowercased().contains(s) }
    }

    var body: some View {
        List {
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            ForEach(shown) { draft in
                Button { model.compose = .draft(draft) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(draft.to.isEmpty ? "(no recipient)" : "To: " + GmailService.displayName(draft.to))
                                .fontWeight(.semibold).lineLimit(1)
                            Spacer()
                            Text(ThreadRow.format(draft.date)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(draft.subject).lineLimit(1)
                        if !draft.snippet.isEmpty {
                            Text(draft.snippet).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Open") { model.compose = .draft(draft) }
                    Button("Discard draft", role: .destructive) { Task { await discard(draft) } }
                }
            }
        }
        .overlay {
            if loading && drafts.isEmpty {
                ProgressView()
            } else if !loading && drafts.isEmpty && error == nil {
                ContentUnavailableView("No drafts", systemImage: "doc.text",
                                       description: Text("Emails you save without sending appear here, also the ones saved on your phone."))
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search drafts")
        .toolbar {
            ToolbarItemGroup {
                Button { model.compose = .new } label: { Label("New email", systemImage: "square.and.pencil") }
                    .help("New email (⌘N)")
                Button { Task { await reload() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help("Refresh (⇧⌘R)")
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }
        .navigationTitle("Drafts")
        .task { await reload() }
        .onChange(of: model.draftsRevision) { _, _ in Task { await reload() } }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        do {
            drafts = try await model.gmail.drafts()
            error = nil
        } catch where error.isCancellation {
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    private func discard(_ draft: DraftSummary) async {
        do {
            try await model.gmail.deleteDraft(id: draft.id)
            drafts.removeAll { $0.id == draft.id }
            model.show("Draft discarded")
        } catch {
            model.show("Could not discard: \(AppModel.describe(error))")
        }
    }
}

// MARK: - Block

struct BlockSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let fromHeader: String
    let displayName: String

    enum Scope: Hashable { case address, domain }

    @State private var preview: AppModel.BlockPreview?
    @State private var loadError: String?
    @State private var scope: Scope = .address
    @State private var moveExisting = false
    @State private var confirmedReply = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Block \(displayName)").font(.title2.bold())

            if let loadError {
                Label(loadError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
            } else if let preview {
                form(preview)
            } else {
                ProgressView("Checking your inbox and sent mail…")
                    .frame(maxWidth: .infinity)
                HStack { Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
        .padding(20)
        .frame(width: 500)
        .task {
            do {
                preview = try await model.blockPreview(fromHeader: fromHeader)
            } catch where error.isCancellation {
            } catch {
                loadError = AppModel.describe(error)
            }
        }
    }

    @ViewBuilder
    private func form(_ p: AppModel.BlockPreview) -> some View {
        let matches = scope == .domain ? p.domainMatches : p.addressMatches
        let replied = scope == .domain ? p.repliedToDomain : p.repliedToAddress

        VStack(alignment: .leading, spacing: 6) {
            Text("What should be blocked?").font(.headline)
            Picker("", selection: $scope) {
                Text("Only this address: \(p.address)").tag(Scope.address)
                if let domain = p.domain {
                    Text("The whole domain: \(domain) (and its subdomains)").tag(Scope.domain)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if p.domain == nil, let domain = SenderParser.domain(of: p.address) {
                Text("\(domain) is a public email provider, so only this one address can be blocked.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }

        VStack(alignment: .leading, spacing: 6) {
            Text("Emails already in your inbox").font(.headline)
            if matches.isEmpty {
                Text("None from this sender (starred emails are never moved).").foregroundStyle(.secondary)
            } else {
                Picker("", selection: $moveExisting) {
                    Text("Leave them in the inbox").tag(false)
                    Text("Move them to Deleting soon too (\(matches.count) \(matches.count == 1 ? "email" : "emails"))").tag(true)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text("\(matches.count) \(matches.count == 1 ? "email" : "emails") from this sender \(matches.count == 1 ? "is" : "are") in your inbox now. Starred emails are not counted and never moved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }

        if replied {
            VStack(alignment: .leading, spacing: 6) {
                Label("You have replied to this sender before.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.headline)
                Text(model.filtersTrash
                     ? "They may be a real contact. Their future emails will go straight to Trash."
                     : "They may be a real contact. Their future emails will leave your inbox and move to Trash after \(model.holdDays) days.")
                    .font(.callout)
                Toggle("I understand, block anyway", isOn: $confirmedReply)
            }
            .padding(10)
            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
        }

        if model.dryRun {
            Text("Dry run is on: the block is saved, but Gmail is not changed.")
                .font(.caption).foregroundStyle(.orange)
        }

        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Block") {
                let rule = scope == .domain && p.domain != nil
                    ? BlockRule(kind: .domain, value: p.domain!)
                    : BlockRule(kind: .address, value: p.address)
                let request = BlockRequest(rule: rule, displayName: displayName.isEmpty ? p.address : displayName,
                                           moveExisting: moveExisting ? matches : [])
                dismiss()
                Task { await model.block(request) }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .disabled(replied && !confirmedReply)
        }
    }
}
