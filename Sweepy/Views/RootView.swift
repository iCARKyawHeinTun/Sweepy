import AppKit
import SwiftData
import SwiftUI
import SweepyCore

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var auth: GoogleAuth
    @Query private var caught: [CaughtEntity]
    private var waiting: [CaughtEntity] { caught.filter(\.isWaiting) }
    @Query private var rules: [RuleEntity]

    var body: some View {
        Group {
            if auth.isSignedIn {
                NavigationSplitView {
                    sidebar
                } detail: {
                    VStack(spacing: 0) {
                        StatusBanner()
                        CaughtSummaryBar()
                        content
                    }
                }
            } else {
                SignInView()
            }
        }
        .overlay(alignment: .bottom) { ToastView() }
        .sheet(item: $model.compose) { context in
            ComposeSheet(context: context)
        }
    }

    /// The Labels group starts closed; Sweepy remembers if you open it.
    @AppStorage("labelsExpanded") private var labelsExpanded = false

    private var sidebar: some View {
        List(selection: $model.section) {
            Section("Mail") {
                ForEach(SidebarSection.mailFolders, id: \.self) { section in
                    Label(section.title, systemImage: section.icon).tag(section)
                }
            }
            if !model.labels.isEmpty {
                Section("Labels", isExpanded: $labelsExpanded) {
                    ForEach(model.labels) { label in
                        Label {
                            Text(label.name)
                        } icon: {
                            Image(systemName: "tag.fill")
                                .foregroundStyle(label.color.flatMap(Color.init(hex:)) ?? .secondary)
                        }
                        .tag(SidebarSection.mail(Mailbox(labelId: label.id, name: label.name, icon: "tag", color: label.color)))
                    }
                }
            }
            Section("Sweepy") {
                ForEach(SidebarSection.sweepy, id: \.self) { section in
                    Label(section.title, systemImage: section.icon)
                        .badge(badge(for: section))
                        .tag(section)
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        .safeAreaInset(edge: .top) { AccountMenu().padding(.horizontal, 10).padding(.top, 4) }
        .task { await model.refreshLabels() }
        .contextMenu {
            Button("Refresh labels") { Task { await model.refreshLabels() } }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                if model.dryRun {
                    Label("Dry run: nothing is changed", systemImage: "eye")
                        .foregroundStyle(.orange)
                }
                Text(model.statusLine)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
    }

    private func badge(for section: SidebarSection) -> Int {
        switch section {
        case .deletingSoon: return waiting.count
        case .blockList: return rules.count
        default: return 0
        }
    }

    @ViewBuilder private var content: some View {
        switch model.section {
        case .mail(let box): MailboxView(box: model.mailboxModel(for: box)).id(box.labelId)
        case .drafts: DraftsView()
        case .deletingSoon: DeletingSoonView()
        case .blockList: BlockListView()
        case .log: LogView()
        }
    }
}

/// "12 emails caught since Monday": what Sweepy did while you were away.
/// Stays until you review or close it, then returns only when something new is caught.
struct CaughtSummaryBar: View {
    @EnvironmentObject var model: AppModel
    @Query private var caught: [CaughtEntity]
    /// Settings > App: show this bar when something was caught (on by default).
    @AppStorage(CaughtSummaryBar.showKey) private var show = true
    static let showKey = "showCaughtSummary"

    private var fresh: [CaughtEntity] {
        caught.filter {
            $0.caughtAt > model.caughtSeenAt && [.pending, .waiting, .deleted].contains($0.status)
        }
    }

    var body: some View {
        let items = fresh
        let onCaughtScreen = model.section == .deletingSoon || model.section == .log
        if show && !items.isEmpty && !onCaughtScreen {
            let waiting = items.filter(\.isWaiting).count
            let trashed = items.count - waiting
            HStack(spacing: 10) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(items.count == 1 ? "1 email" : "\(items.count) emails") filtered \(Self.since(model.caughtSeenAt))")
                        .fontWeight(.semibold)
                    Text(detail(items, waiting: waiting, trashed: trashed))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button("Review") {
                    model.reviewSince = model.caughtSeenAt
                    model.section = waiting > 0 ? .deletingSoon : .log
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button {
                    model.markCaughtSeen()
                } label: {
                    Image(systemName: "xmark").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Hide until Sweepy filters something new")
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.1))
        }
    }

    /// "12 in Deleting soon, 2 moved to Trash · from Shop A, News B and 3 more"
    private func detail(_ items: [CaughtEntity], waiting: Int, trashed: Int) -> String {
        var parts: [String] = []
        if waiting > 0 { parts.append("\(waiting) in Deleting soon") }
        if trashed > 0 { parts.append("\(trashed) moved to Trash") }
        var counts: [String: Int] = [:]
        for item in items {
            counts[item.fromName.isEmpty ? item.fromAddress : item.fromName, default: 0] += 1
        }
        let senders = counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        var from = senders.prefix(2).joined(separator: ", ")
        if senders.count > 2 { from += " and \(senders.count - 2) more" }
        return parts.joined(separator: ", ") + " · from " + from
    }

    static func since(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return "since \(date.formatted(date: .omitted, time: .shortened))"
        }
        if calendar.isDateInYesterday(date) { return "since yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: .now).day, days < 7 {
            return "since \(date.formatted(.dateTime.weekday(.wide)))"
        }
        return "since \(date.formatted(.dateTime.day().month(.abbreviated)))"
    }
}

/// Shown above every screen when something needs attention.
struct StatusBanner: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        switch model.syncState {
        case .offline:
            banner("No internet connection. Sweepy will try again automatically.", icon: "wifi.slash", color: .gray)
        case .signInExpired:
            HStack {
                banner("Your Google sign-in expired.", icon: "person.crop.circle.badge.exclamationmark", color: .red)
                Button("Sign in again") { Task { await model.signIn() } }
                    .padding(.trailing)
            }
            .background(Color.red.opacity(0.12))
        case .rateLimited:
            banner("Gmail asked Sweepy to slow down. It will try again shortly.", icon: "tortoise", color: .orange)
        case .failed(let message):
            banner(message, icon: "exclamationmark.triangle", color: .orange)
        default:
            if model.dryRun {
                banner("Dry run is on: Sweepy shows what it would filter but changes nothing in Gmail. Turn it off in Settings (⌘,).",
                       icon: "eye", color: .orange)
            }
        }
    }

    private func banner(_ text: String, icon: String, color: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(color.opacity(0.12))
    }
}

struct ToastView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    /// A dark bar in both modes, so it stands out from the white or grey window.
    private var barColor: Color { Color(white: scheme == .dark ? 0.32 : 0.16) }

    var body: some View {
        if let toast = model.toast {
            HStack(spacing: 12) {
                Text(toast.text)
                    .foregroundStyle(.white)
                if let undo = toast.undo {
                    Button("Undo") {
                        model.toast = nil
                        undo()
                    }
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color(red: 0.55, green: 0.75, blue: 1.0))
                    .keyboardShortcut("z", modifiers: .command)
                }
                Button {
                    model.toast = nil
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help("Close")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(barColor, in: Capsule())
            .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
            .padding(.bottom, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// Top of the sidebar: which Gmail account is shown, switch, or add one.
struct AccountMenu: View {
    @EnvironmentObject var accounts: Accounts

    var body: some View {
        let email = accounts.current.accountEmail ?? "New account"
        HStack(spacing: 8) {
            SenderAvatar(name: "", address: email, size: 22)
            Menu {
                ForEach(Array(accounts.all.enumerated()), id: \.element.id) { index, model in
                    Button {
                        accounts.select(model)
                    } label: {
                        if model === accounts.current {
                            Label(model.accountEmail ?? "New account", systemImage: "checkmark")
                        } else {
                            Text(model.accountEmail ?? "New account")
                        }
                    }
                }
                Divider()
                Button("Add Gmail account…") { accounts.addAccount() }
            } label: {
                Text(email)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .menuStyle(.borderlessButton)
        }
        .help("Switch Gmail account (⌃⌘1, ⌃⌘2, …) or add one")
    }
}

struct SignInView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var auth: GoogleAuth
    @EnvironmentObject var accounts: Accounts

    /// True when this screen adds a further account (others are already in Sweepy).
    private var isAdding: Bool { accounts.all.count > 1 && model.accountEmail == nil }

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Sweepy").font(.largeTitle.bold())
            Text(isAdding
                 ? "Add another Gmail account.\nIn your browser, pick the Google account to add. It gets its own inbox, block list, Deleting soon and log; your other accounts are not changed."
                 : "Sign in with Google to connect your Gmail.\nYour browser opens Google's own page; Sweepy never sees your password.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if !auth.isConfigured {
                Text("This copy of Sweepy is missing its Google sign-in setup, so sign-in is not possible. Please install Sweepy again.")
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            if model.isSigningIn {
                ProgressView("Waiting for your browser…")
                Button("Cancel") { model.cancelSignIn() }
            } else {
                Button("Sign in with Google") { Task { await model.signIn() } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!auth.isConfigured)
                if isAdding {
                    Button("Cancel") { accounts.cancelAdding(model) }
                } else if accounts.all.count > 1 {
                    // A signed-out account: other accounts are still there.
                    AccountMenu().fixedSize()
                }
            }
            if let error = model.signInError {
                Text(error).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension Color {
    /// Reads Gmail's label colours, such as "#fb4c2f".
    init?(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}
