import AppKit
import SwiftData
import SwiftUI
import SweepyCore

// MARK: - Block list

struct BlockListView: View {
    @EnvironmentObject var model: AppModel
    @Query(sort: \RuleEntity.value) private var rules: [RuleEntity]
    @State private var search = ""
    @State private var showAdd = false
    @State private var unblockTarget: BlockRule?
    @State private var unblockWaitingCount = 0

    private var filtered: [BlockRule] {
        let s = search.trimmingCharacters(in: .whitespaces).lowercased()
        let all = rules.map(\.rule)
        return s.isEmpty ? all : all.filter { $0.value.contains(s) }
    }

    var body: some View {
        Table(filtered) {
            TableColumn("Blocked") { Text($0.value).textSelection(.enabled) }
            TableColumn("Type") { Text($0.kind == .domain ? "Domain and subdomains" : "Address") }
                .width(170)
            TableColumn("Added") { Text($0.createdAt.formatted(date: .abbreviated, time: .omitted)) }
                .width(110)
            TableColumn("") { rule in
                Button("Unblock") { askUnblock(rule) }
            }
            .width(80)
        }
        .safeAreaInset(edge: .top, spacing: 0) { FilterStatusBar() }
        .searchable(text: $search, placement: .toolbar, prompt: "Search block list")
        .overlay {
            if rules.isEmpty {
                ContentUnavailableView("No blocked senders",
                                       systemImage: "hand.raised",
                                       description: Text("Use Block on an email, or + Add to paste addresses and domains."))
            }
        }
        .toolbar {
            ToolbarItem {
                Button { showAdd = true } label: { Label("Add", systemImage: "plus") }
                    .help("Add addresses or domains (⇧⌘A)")
                    .keyboardShortcut("a", modifiers: [.command, .shift])
            }
        }
        .sheet(isPresented: $showAdd) { AddRulesSheet() }
        .confirmationDialog("Unblock \(unblockTarget?.value ?? "")?",
                            isPresented: Binding(get: { unblockTarget != nil }, set: { if !$0 { unblockTarget = nil } }),
                            presenting: unblockTarget) { rule in
            if unblockWaitingCount > 0 {
                Button("Unblock and move \(unblockWaitingCount) back to Inbox") {
                    Task { await model.unblock(rule, returnWaiting: true) }
                }
                Button("Unblock, let them finish waiting") {
                    Task { await model.unblock(rule, returnWaiting: false) }
                }
            } else {
                Button("Unblock") { Task { await model.unblock(rule, returnWaiting: false) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(unblockWaitingCount > 0
                 ? "\(unblockWaitingCount) \(unblockWaitingCount == 1 ? "email" : "emails") from this sender \(unblockWaitingCount == 1 ? "is" : "are") waiting in Deleting soon."
                 : "New emails from this sender will stay in your inbox.")
        }
        .navigationTitle("Block list")
    }

    private func askUnblock(_ rule: BlockRule) {
        unblockWaitingCount = model.store.waitingRecords(ruleID: rule.id).count
        unblockTarget = rule
    }
}

struct AddRulesSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add to block list").font(.title2.bold())
            Text("Paste addresses or domains, one per line (commas work too).\nExamples: news@shop.com, shop.com, @shop.com. A domain also blocks its subdomains.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(minHeight: 180)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
            Text("New rules apply to emails that arrive from now on.")
                .font(.caption).foregroundStyle(.secondary)
            if let result { Text(result).font(.callout) }
            HStack {
                Spacer()
                Button(result == nil ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    result = model.addPastedRules(text)
                    text = ""
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var auth: GoogleAuth
    @EnvironmentObject var accounts: Accounts
    @State private var confirmRemove = false
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Appearance.key) private var appearance: Appearance = .system
    @AppStorage(BlockSheet.showPlanKey) private var showBlockPlan = true
    @AppStorage(CaughtSummaryBar.showKey) private var showCaughtSummary = true
    @AppStorage(MailboxModel.splitKey) private var splitInbox = true

    var body: some View {
        Form {
            Section("Cleaning") {
                Toggle("Dry run (show what would be filtered, change nothing)", isOn: $model.dryRun)
                Toggle("Pause auto-cleaning", isOn: $model.paused)
                HoldPicker()
                Text("While Sweepy is open, it checks for new mail every minute. Filtered emails wait in \"Deleting soon\" for the time above, then move to Gmail's Trash, which Gmail empties after 30 days. A new waiting time also applies to emails already waiting.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Gmail filters") {
                Text(model.filterState.text)
                if model.filterState == .needsPermission {
                    Button("Sign in again to allow filters") { Task { await model.signIn() } }
                } else {
                    Button("Update filters now") { model.requestFilterSync() }
                        .disabled(model.dryRun)
                }
                Picker("When blocked mail arrives", selection: $model.filtersTrash) {
                    Text("Wait in Deleting soon, then Trash").tag(false)
                    Text("Go straight to Trash").tag(true)
                }
                .pickerStyle(.radioGroup)
                Text(model.filtersTrash
                     ? "Gmail moves blocked mail to Trash as soon as it arrives, also while Sweepy is closed, and empties Trash after 30 days. There is no waiting time and no Rescue: to restore an email, open Trash and choose Move to Inbox. When Sweepy is open, it adds these emails to the Log and restores any that were filtered by mistake."
                     : "Gmail moves blocked mail out of the inbox as soon as it arrives, also while Sweepy is closed. The move to Trash after the waiting time happens while Sweepy is open; until then, the emails stay under the \"Deleting soon\" label.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("For each blocked sender, Sweepy keeps one filter in your Gmail. Unblocking removes it. Filters are off while dry run is on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Privacy") {
                Picker("External images in emails", selection: $model.alwaysLoadImages) {
                    Text("Ask each time").tag(false)
                    Text("Always load").tag(true)
                }
                LabeledContent("Senders whose images always load") {
                    HStack {
                        Text("\(model.trustedImageSenders.count)")
                        Button("Clear") { model.clearTrustedImageSenders() }
                            .disabled(model.trustedImageSenders.isEmpty)
                    }
                }
                Text("External images can tell the sender that you opened the email, and when. \"Ask each time\" blocks them until you choose \"Load images\" or \"Always for this sender\".")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("App") {
                Picker("Inbox", selection: $splitInbox) {
                    Text("Split: New, This week, Older").tag(true)
                    Text("One list").tag(false)
                }
                Picker("Appearance", selection: $appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: appearance) { _, new in new.apply() }
                Toggle("Show what was filtered when you open Sweepy", isOn: $showCaughtSummary)
                Toggle("Show \"What Sweepy will do\" when blocking", isOn: $showBlockPlan)
                Toggle("Start Sweepy at login", isOn: Binding(get: { model.startsAtLogin },
                                                              set: { model.setStartsAtLogin($0) }))
                Text("Closing the window keeps Sweepy running in the menu bar. Use Quit from the menu bar icon to stop it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Account") {
                if auth.isSignedIn {
                    LabeledContent("Signed in as", value: model.accountEmail ?? "…")
                    Button("Sign out") { Task { await model.signOut() } }
                } else {
                    Text("Not signed in")
                }
                if accounts.canAddOrRemove {
                    Button("Remove this account from Sweepy…", role: .destructive) { confirmRemove = true }
                }
                Button("Add another Gmail account…") {
                    accounts.addAccount()
                    // The sign-in screen is in the main window.
                    accounts.current.openMainWindow(openWindow)
                }
                Text("These settings are for \(model.accountEmail ?? "this account") only. Each account has its own block list, Deleting soon, log and settings, and all accounts are cleaned in the background. Switch accounts at the top of the sidebar.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Remove \(model.accountEmail ?? "this account") from Sweepy?",
                            isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) {
                let removed = model
                Task { await accounts.remove(removed) }
            }
        } message: {
            Text("Its block list, log, settings and Gmail filters are removed from Sweepy. Emails in Gmail are not changed; those under \"Deleting soon\" stay there and are no longer moved to Trash.")
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding()
    }
}


/// One line above the block list: are Gmail filters in step?
struct FilterStatusBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(model.filterState.text).lineLimit(2)
            Spacer()
            if model.filterState == .needsPermission {
                Button("Sign in again") { Task { await model.signIn() } }
            } else if case .failed = model.filterState {
                Button("Try again") { model.requestFilterSync() }
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(color.opacity(0.1))
        .onAppear { if model.filterState == .unknown { model.requestFilterSync() } }
    }

    private var icon: String {
        switch model.filterState {
        case .inStep: return "checkmark.circle.fill"
        case .syncing, .unknown: return "arrow.triangle.2.circlepath"
        default: return "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch model.filterState {
        case .inStep: return .green
        case .syncing, .unknown: return .secondary
        default: return .orange
        }
    }
}

/// Settings row: how long caught emails wait, with a warning before shortening it.
struct HoldPicker: View {
    @EnvironmentObject var model: AppModel
    @State private var pending: Int?
    @State private var pendingDue = 0

    var body: some View {
        Picker("Wait before moving to Trash", selection: Binding(get: { model.holdDays }, set: choose)) {
            ForEach(AppModel.holdChoices, id: \.self) { days in
                Text(days == 30 ? "30 days (a month)" : "\(days) days").tag(days)
            }
        }
        .confirmationDialog("Shorten the waiting time to \(pending ?? 0) days?",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("Shorten, move \(pendingDue) to Trash", role: .destructive) {
                if let pending { model.setHoldDays(pending) }
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text("\(pendingDue) \(pendingDue == 1 ? "email has" : "emails have") already waited longer than that and will move to Gmail's Trash at the next check. You can still get them back from Trash for about 30 days.")
        }
    }

    private func choose(_ days: Int) {
        let due = days < model.holdDays ? model.dueCount(ifHoldDays: days) : 0
        if due > 0 {
            pendingDue = due
            pending = days
        } else {
            model.setHoldDays(days)
        }
    }
}
