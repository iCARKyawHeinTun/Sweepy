import SwiftData
import SwiftUI
import SweepyCore

// The "Deleting soon" and "Log" screens. Both work on plain copies (CaughtRecord), never on
// database objects directly: SwiftUI lists can crash when a row's database object changes.

extension CaughtRecord {
    var senderText: String { fromName.isEmpty ? fromAddress : "\(fromName) <\(fromAddress)>" }
    var senderName: String { fromName.isEmpty ? fromAddress : fromName }
    var statusTitle: String { status.title }

    func matches(_ search: String) -> Bool {
        let s = search.lowercased()
        return fromAddress.lowercased().contains(s) || fromName.lowercased().contains(s)
            || subject.lowercased().contains(s) || gist.lowercased().contains(s)
            || ruleText.lowercased().contains(s)
    }
}

/// A small coloured label, used for countdowns and statuses.
struct Pill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }
}

/// A clickable section header with a chevron, to fold a group open or closed.
struct FoldHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    let count: Int
    let expanded: Bool
    let toggle: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 12)
                    Text(title)
                    if let subtitle {
                        Text(subtitle).foregroundStyle(.secondary).fontWeight(.regular)
                    }
                    Text("\(count)").foregroundStyle(.secondary).fontWeight(.regular)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? "Hide these emails" : "Show these emails")
            trailing
        }
    }
}

/// Remembers which groups the user opened or closed; everything else uses the default.
struct FoldState {
    var overrides: [String: Bool] = [:]

    func isExpanded(_ id: String, default value: Bool) -> Bool { overrides[id] ?? value }

    mutating func toggle(_ id: String, default value: Bool) {
        overrides[id] = !isExpanded(id, default: value)
    }

    mutating func setAll(_ ids: [String], expanded: Bool) {
        for id in ids { overrides[id] = expanded }
    }
}

private struct RecordGroup: Identifiable {
    var id: String
    var title: String
    var subtitle: String?
    var items: [CaughtRecord]
}

/// "Expand all" and "Collapse all" buttons.
func foldButtons(ids: [String], set: @escaping ([String], Bool) -> Void) -> some View {
    HStack(spacing: 2) {
        Button { withAnimation(.easeInOut(duration: 0.15)) { set(ids, true) } } label: {
            Image(systemName: "chevron.down.2")
        }
        .help("Expand all")
        Button { withAnimation(.easeInOut(duration: 0.15)) { set(ids, false) } } label: {
            Image(systemName: "chevron.up.2")
        }
        .help("Collapse all")
    }
    .buttonStyle(.borderless)
    .disabled(ids.isEmpty)
}

// MARK: - Deleting soon

struct DeletingSoonView: View {
    @EnvironmentObject var model: AppModel
    @Query(sort: \CaughtEntity.enteredAt) private var all: [CaughtEntity]
    @State private var selection = Set<String>()
    @State private var search = ""
    /// Remembered, so the view you like stays chosen.
    @AppStorage("deletingSoonGrouping") private var grouping: Grouping = .day
    @State private var folds = FoldState()
    @State private var openMessages: [MessageDetail] = []
    private var timer: HoldTimer { model.holdTimer }

    /// One email selected: it opens on the right, without changing anything in Gmail.
    private var opened: CaughtRecord? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return waiting.first { $0.messageId == id }
    }

    /// By day: open. By sender: closed, so each sender is one line.
    private var openByDefault: Bool { grouping != .sender }

    private func key(_ group: RecordGroup) -> String { "\(grouping.rawValue)|\(group.id)" }

    enum Grouping: String, CaseIterable, Identifiable {
        case recent = "Recently filtered"
        case day = "By day"
        case sender = "By sender"
        var id: String { rawValue }
    }

    private var waiting: [CaughtRecord] { all.filter(\.isWaiting).map(\.record) }

    /// From the "caught since" bar: show only the emails caught after this.
    @State private var onlySince: Date?

    private var shown: [CaughtRecord] {
        let s = search.trimmingCharacters(in: .whitespaces)
        var list = s.isEmpty ? waiting : waiting.filter { $0.matches(s) }
        if let onlySince { list = list.filter { $0.caughtAt > onlySince } }
        return list
    }

    private var groups: [RecordGroup] {
        let now = Date()
        switch grouping {
        case .day:
            let real = shown.filter { $0.status != .preview }
            let previews = shown.filter { $0.status == .preview }
            let byDays = Dictionary(grouping: real) { timer.daysLeft(enteredAt: $0.enteredAt, now: now) }
            var result = byDays.keys.sorted().map { days in
                RecordGroup(id: "d\(days)", title: Self.dayTitle(days), subtitle: nil,
                            items: byDays[days]!.sorted { $0.enteredAt < $1.enteredAt })
            }
            if !previews.isEmpty {
                result.append(RecordGroup(id: "preview", title: "Dry run: would be filtered",
                                          subtitle: "Nothing was changed in Gmail", items: previews))
            }
            return result
        case .recent:
            // Newest first, in the Log's date sections: Today, Yesterday, Earlier this week ...
            var result: [RecordGroup] = []
            for record in shown.sorted(by: { $0.caughtAt > $1.caughtAt }) {
                let title = LogView.period(of: record.caughtAt, now: now)
                if result.last?.title == title {
                    result[result.count - 1].items.append(record)
                } else {
                    result.append(RecordGroup(id: "r" + title, title: title, subtitle: nil, items: [record]))
                }
            }
            return result
        case .sender:
            return Dictionary(grouping: shown, by: \.fromAddress).map { address, items in
                RecordGroup(id: address, title: items[0].senderName,
                            subtitle: items[0].fromName.isEmpty ? nil : address,
                            items: items.sorted { $0.enteredAt < $1.enteredAt })
            }
            .sorted { ($0.items.count, $1.title) > ($1.items.count, $0.title) }
        }
    }

    static func dayTitle(_ days: Int) -> String {
        switch days {
        case ...0: return "Moving to Trash at the next check"
        case 1: return "Moves to Trash within a day"
        default: return "Moves to Trash in \(days) days"
        }
    }

    var body: some View {
        HSplitView {
            listPane
                .frame(minWidth: 380, idealWidth: 460, maxWidth: opened == nil ? .infinity : 620)
            if let record = opened {
                readerPane(record)
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search waiting emails")
        .toolbar {
            ToolbarItem {
                Button { Task { await model.rescue(Array(selection)); selection = [] } } label: {
                    Label("Rescue", systemImage: "arrow.uturn.backward")
                }
                .help("Move the selected emails back to the inbox")
                .disabled(selection.isEmpty)
            }
        }
        .navigationTitle("Deleting soon")
        .onAppear {
            // Opening this screen counts as having looked at what was caught.
            onlySince = model.reviewSince
            model.reviewSince = nil
            model.markCaughtSeen()
        }
    }

    /// The email as it arrived, with a bar saying when it moves to Trash and a Rescue button.
    /// Reading it here does not mark it as read in Gmail.
    private func readerPane(_ record: CaughtRecord) -> some View {
        let summary = ThreadSummary(id: record.threadId, fromName: record.fromName,
                                    fromAddress: record.fromAddress, fromHeader: record.fromAddress,
                                    toHeader: "", labelIds: [], subject: record.subject,
                                    snippet: record.gist, date: record.receivedAt, unread: false,
                                    starred: false, messageCount: 1, messageIDs: [record.messageId])
        let deadline = timer.deadline(enteredAt: record.enteredAt)
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "clock")
                if record.status == .preview {
                    Text("Dry run: this email would be filtered. Nothing was changed in Gmail.")
                } else if deadline > Date() {
                    Text("Waiting in Deleting soon. Moves to Trash \(deadline, style: .relative) from now.")
                } else {
                    Text("Waiting in Deleting soon. Moves to Trash at the next check.")
                }
                Spacer()
                if record.status != .preview {
                    Button {
                        Task { await model.rescue([record.messageId]); selection = [] }
                    } label: {
                        Label("Rescue", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .help("Move back to the inbox; it will never be filtered again")
                }
            }
            .font(.callout)
            .lineLimit(2)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.12))
            Divider()
            ThreadReader(thread: summary, messages: $openMessages,
                         onBlock: nil,
                         onReply: { model.compose = .reply($0) },
                         onClose: { selection = [] },
                         onlyMessageID: record.messageId)
                .id(record.messageId)
        }
    }

    private var listPane: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let onlySince {
                HStack {
                    Text("Showing \(shown.count == 1 ? "1 email" : "\(shown.count) emails") filtered \(CaughtSummaryBar.since(onlySince))")
                    Spacer()
                    Button("Show all") { self.onlySince = nil }
                }
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.1))
                Divider()
            }
            List(selection: $selection) {
                ForEach(groups) { group in
                    Section {
                        if folds.isExpanded(key(group), default: openByDefault) {
                        ForEach(group.items) { record in
                            DeletingRow(record: record,
                                        daysLeft: timer.daysLeft(enteredAt: record.enteredAt, now: Date()),
                                        deadline: timer.deadline(enteredAt: record.enteredAt),
                                        showSender: grouping != .sender) {
                                Task { await model.rescue([record.messageId]) }
                            }
                            .tag(record.messageId)
                        }
                        }
                    } header: {
                        groupHeader(group)
                    }
                }
            }
            .contextMenu(forSelectionType: String.self) { ids in
                Button(ids.count == 1 ? "Rescue" : "Rescue \(ids.count) emails") {
                    Task { await model.rescue(Array(ids)) }
                }
            }
            .overlay {
                if waiting.isEmpty {
                    ContentUnavailableView("Nothing is waiting", systemImage: "clock",
                                           description: Text("Emails from blocked senders wait here for \(model.holdDays) days, then move to Gmail's Trash. Rescue puts one back in the inbox."))
                } else if shown.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
    }

    private var header: some View {
        let real = waiting.filter { $0.status != .preview }
        let previews = waiting.count - real.count
        let next = real.map { timer.deadline(enteredAt: $0.enteredAt) }.min()
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(real.count == 1 ? "1 email waiting" : "\(real.count) emails waiting")
                    .font(.headline)
                Group {
                    if let next, next > Date() {
                        Text("Next one moves to Trash \(next, style: .relative) from now")
                    } else if next != nil {
                        Text("Some are due and move at the next check")
                    } else {
                        Text("They move to Gmail's Trash \(model.holdDays) days after being filtered")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if previews > 0 {
                    Text("\(previews) more would be filtered (dry run)")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            // Own row, so the three choices always have room and never cover the buttons.
            HStack(spacing: 12) {
                Picker("Group", selection: $grouping) {
                    ForEach(Grouping.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                foldButtons(ids: groups.map(key)) { folds.setAll($0, expanded: $1) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func groupHeader(_ group: RecordGroup) -> some View {
        let id = key(group)
        let open = folds.isExpanded(id, default: openByDefault)
        return FoldHeader(title: group.title, subtitle: group.subtitle, count: group.items.count,
                          expanded: open, toggle: { withAnimation(.easeInOut(duration: 0.15)) { folds.toggle(id, default: openByDefault) } }) {
            if grouping == .sender {
                Button("Rescue all") { Task { await model.rescue(group.items.map(\.messageId)) } }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }
}

private struct DeletingRow: View {
    let record: CaughtRecord
    let daysLeft: Int
    let deadline: Date
    let showSender: Bool
    let onRescue: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            badge.frame(width: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if showSender {
                    HStack(spacing: 6) {
                        Text(record.senderName).fontWeight(.semibold).lineLimit(1)
                        if !record.fromName.isEmpty {
                            Text(record.fromAddress).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                Text(record.subject).lineLimit(1)
                if !record.gist.isEmpty {
                    Text(record.gist).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 4) {
                Text("Filtered \(record.caughtAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                Button(action: onRescue) { Label("Rescue", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(.bordered)
                    .tint(.accentColor)
                    .controlSize(.small)
                    .help("Move back to the inbox; it will never be filtered again")
            }
        }
        .padding(.vertical, 4)
        .help(record.status == .preview ? "Dry run: not changed in Gmail"
              : "Moves to Trash on \(deadline.formatted(date: .abbreviated, time: .shortened))")
    }

    @ViewBuilder private var badge: some View {
        if record.status == .preview {
            Pill(text: "Preview", color: .orange)
        } else if daysLeft <= 1 {
            Pill(text: daysLeft == 0 ? "Due" : "< 1 day", color: .red)
        } else {
            Pill(text: "\(daysLeft) days", color: daysLeft <= 3 ? .orange : .secondary)
        }
    }
}

// MARK: - Log

struct LogView: View {
    @EnvironmentObject var model: AppModel
    @Query(sort: \CaughtEntity.caughtAt, order: .reverse) private var entries: [CaughtEntity]
    @State private var search = ""
    @State private var filter: LogFilter = .all
    @State private var folds = FoldState()

    /// Today and Yesterday open; older periods closed.
    private func openByDefault(_ title: String) -> Bool { title == "Today" || title == "Yesterday" }

    enum LogFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case waiting = "Waiting"
        case rescued = "Rescued"
        case deleted = "Deleted"
        case preview = "Preview"
        var id: String { rawValue }

        func includes(_ status: CatchStatus) -> Bool {
            switch self {
            case .all: return true
            case .waiting: return status == .waiting || status == .pending
            case .rescued: return status == .rescued
            case .deleted: return status == .deleted
            case .preview: return status == .preview
            }
        }
    }

    private var records: [CaughtRecord] { entries.map(\.record) }

    private var filtered: [CaughtRecord] {
        let s = search.trimmingCharacters(in: .whitespaces)
        return records.filter { filter.includes($0.status) && (s.isEmpty || $0.matches(s)) }
    }

    /// Newest first, in date sections: Today, Yesterday, Earlier this week, Earlier this month, then months.
    private var sections: [RecordGroup] {
        var result: [RecordGroup] = []
        for record in filtered {
            let title = Self.period(of: record.caughtAt)
            if result.last?.title == title {
                result[result.count - 1].items.append(record)
            } else {
                result.append(RecordGroup(id: title, title: title, subtitle: nil, items: [record]))
            }
        }
        return result
    }

    static func period(of date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return "Earlier this week" }
        if calendar.isDate(date, equalTo: now, toGranularity: .month) { return "Earlier this month" }
        return date.formatted(.dateTime.month(.wide).year())
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            List {
                ForEach(sections) { section in
                    let open = folds.isExpanded(section.id, default: openByDefault(section.title))
                    Section {
                        if open {
                            ForEach(section.items) { LogRow(record: $0) }
                        }
                    } header: {
                        FoldHeader(title: section.title, count: section.items.count, expanded: open,
                                   toggle: { withAnimation(.easeInOut(duration: 0.15)) {
                                       folds.toggle(section.id, default: openByDefault(section.title))
                                   } }) { EmptyView() }
                    }
                }
            }
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView("The log is empty", systemImage: "list.bullet.rectangle",
                                           description: Text("Every email Sweepy filters is listed here, and stays listed after it is deleted."))
                } else if filtered.isEmpty {
                    ContentUnavailableView("No entries", systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text("Nothing matches this filter or search."))
                }
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search log")
        .toolbar {
            ToolbarItem {
                Button { exportCSV() } label: { Label("Export CSV", systemImage: "square.and.arrow.up") }
                    .help("Save the entries shown as a CSV file (⇧⌘E)")
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(filtered.isEmpty)
            }
        }
        .navigationTitle("Log")
        .onAppear {
            model.reviewSince = nil
            model.markCaughtSeen()
        }
    }

    private var header: some View {
        HStack {
            Picker("Show", selection: $filter) {
                ForEach(LogFilter.allCases) { option in
                    let count = records.filter { option.includes($0.status) }.count
                    if option != .preview || count > 0 {
                        Text("\(option.rawValue) \(count)").tag(option)
                    }
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            foldButtons(ids: sections.map(\.id)) { folds.setAll($0, expanded: $1) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Sweepy log \(Date().formatted(.iso8601.year().month().day())).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try CSVExport.csv(for: filtered).write(to: url, atomically: true, encoding: .utf8)
            model.show("Exported \(filtered.count) entries")
        } catch {
            model.show("Export failed: \(error.localizedDescription)")
        }
    }
}

private struct LogRow: View {
    let record: CaughtRecord

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Pill(text: record.status.title, color: color).frame(width: 72, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(record.senderName).fontWeight(.semibold).lineLimit(1)
                    if !record.fromName.isEmpty {
                        Text(record.fromAddress).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Text(record.subject).lineLimit(1)
                if !record.gist.isEmpty {
                    Text(record.gist).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Text("Received \(record.receivedAt.formatted(date: .abbreviated, time: .shortened))  ·  Filtered \(record.caughtAt.formatted(date: .abbreviated, time: .shortened))  ·  \(record.ruleText)")
                    .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .textSelection(.enabled)
    }

    private var color: Color {
        switch record.status {
        case .waiting, .pending: return .blue
        case .rescued: return .green
        case .deleted: return .secondary
        case .preview: return .orange
        }
    }
}
