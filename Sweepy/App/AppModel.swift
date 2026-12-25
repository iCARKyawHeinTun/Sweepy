import AppKit
import Network
import ServiceManagement
import SwiftUI
import SweepyCore

enum SidebarSection: Hashable {
    case mail(Mailbox)
    case drafts
    case deletingSoon
    case blockList
    case log

    static let inbox = SidebarSection.mail(.inbox)
    /// The folders shown under "Mail" (labels are added from Gmail).
    static let mailFolders: [SidebarSection] = [.mail(.inbox), .mail(.starred), .mail(.sent), .drafts, .mail(.spam), .mail(.trash)]
    static let sweepy: [SidebarSection] = [.deletingSoon, .blockList, .log]

    var title: String {
        switch self {
        case .mail(let box): return box.name
        case .drafts: return "Drafts"
        case .deletingSoon: return "Deleting soon"
        case .blockList: return "Block list"
        case .log: return "Log"
        }
    }

    var icon: String {
        switch self {
        case .mail(let box): return box.icon
        case .drafts: return "doc.text"
        case .deletingSoon: return "clock.badge.exclamationmark"
        case .blockList: return "hand.raised"
        case .log: return "list.bullet.rectangle"
        }
    }
}

enum SyncState: Equatable {
    case idle
    case checking
    case offline
    case signInExpired
    case rateLimited
    case failed(String)
}

struct Toast: Identifiable {
    let id = UUID()
    var text: String
    var undo: (() -> Void)?
}

/// What the Block dialog decided.
struct BlockRequest {
    var rule: BlockRule
    var displayName: String
    var moveExisting: [MessageMeta]
}

/// Everything for one Gmail account: its sign-in, database, cleaner and folders.
/// Each account has its own AppModel; `Accounts` holds them all.
@MainActor
final class AppModel: ObservableObject, Identifiable {
    /// "main" for the first account (it keeps the original database), otherwise a UUID.
    let id: String
    let store: SwiftDataStore
    let auth: GoogleAuth
    let api: GmailAPI
    let gmail: GmailService
    let cleaner: Cleaner

    @Published var section: SidebarSection = .inbox
    /// When you last looked at what Sweepy caught; newer catches are summed up in a bar.
    @Published private(set) var caughtSeenAt: Date = .distantPast
    /// Set by the bar's Review button: Deleting soon then shows only emails caught after this.
    @Published var reviewSince: Date?
    /// Your Gmail labels, shown in the sidebar.
    @Published private(set) var labels: [UserLabel] = []
    /// The compose window to show (new email, reply or draft).
    @Published var compose: ComposeContext?
    /// Increases when drafts change, so the Drafts list reloads.
    @Published private(set) var draftsRevision = 0
    /// Each folder's list stays in memory while Sweepy runs, so switching folders is instant.
    private var mailboxModels: [String: MailboxModel] = [:]
    /// State of the Gmail filters that mirror the block list.
    @Published private(set) var filterState: FilterState = .unknown
    private var filterSyncTask: Task<Void, Never>?
    private var filterSyncAgain = false
    private var lastFilterSync: Date?
    private var prefetched = false
    @Published private(set) var syncState: SyncState = .idle
    @Published private(set) var lastCheck: Date?
    @Published private(set) var lastReport: CycleReport?
    @Published private(set) var accountEmail: String?
    @Published var toast: Toast?
    @Published var signInError: String?
    @Published var isSigningIn = false
    /// Increases whenever Sweepy changed mail, so the inbox reloads.
    @Published private(set) var mailRevision = 0
    /// Emails Sweepy just moved out of the inbox; hidden from the list right away,
    /// before Gmail's updated list arrives.
    @Published var hiddenMessageIDs = Set<String>()
    @Published var dryRun: Bool {
        didSet { setDryRun(dryRun) }
    }
    @Published var paused: Bool {
        didSet {
            store.settings.paused = paused
            store.persist()
        }
    }
    @Published var alwaysLoadImages: Bool {
        didSet {
            store.settings.alwaysLoadImages = alwaysLoadImages
            store.persist()
        }
    }
    /// Gmail filters send blocked mail straight to Trash (works with Sweepy closed),
    /// instead of to "Deleting soon" (waits, needs Sweepy to move it to Trash).
    @Published var filtersTrash: Bool {
        didSet {
            guard store.settings.filtersTrash != filtersTrash else { return }
            store.settings.filtersTrash = filtersTrash
            store.persist()
            requestFilterSync()
        }
    }
    @Published private(set) var trustedImageSenders: Set<String>
    /// Days an email waits in "Deleting soon" (3, 7, 14 or 30).
    @Published private(set) var holdDays: Int
    static let holdChoices = [3, 7, 14, 30]
    @Published private(set) var startsAtLogin = SMAppService.mainApp.status == .enabled

    /// Asked after sign-in: is this Gmail address already one of the other accounts?
    var isEmailTaken: ((String) -> Bool)?
    private var wakeObserver: NSObjectProtocol?
    private var pollTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private let pathMonitor = NWPathMonitor()
    private var isOnline = true
    private var started = false

    static let checkInterval: UInt64 = 60

    nonisolated static let mainID = "main"

    init(id: String = AppModel.mainID) {
        self.id = id
        let store: SwiftDataStore
        do {
            store = try SwiftDataStore(url: Self.storeURL(for: id))
        } catch {
            NSLog("Sweepy: database could not open (\(error)); using a temporary one.")
            store = try! SwiftDataStore(inMemory: true)
        }
        self.store = store
        auth = GoogleAuth(keychainAccount: id == Self.mainID ? "google-tokens" : "google-tokens-\(id)")
        api = GmailAPI(auth: auth)
        gmail = GmailService(api: api)
        cleaner = Cleaner(mail: gmail, store: store)
        dryRun = store.settings.dryRun
        paused = store.settings.paused
        accountEmail = store.settings.accountEmail
        alwaysLoadImages = store.settings.alwaysLoadImages
        trustedImageSenders = Set(store.settings.trustedImageSenders)
        filtersTrash = store.settings.filtersTrash
        holdDays = Self.holdChoices.contains(store.settings.holdDays) ? store.settings.holdDays : 7
        cleaner.timer = HoldTimer(holdDays: holdDays)
        if let seen = UserDefaults.standard.object(forKey: caughtSeenKey) as? Date {
            caughtSeenAt = seen
        } else {
            markCaughtSeen() // first start: nothing counts as new yet
        }
    }

    private var caughtSeenKey: String { "caughtSeenAt.\(id)" }

    /// Hides the "caught since" bar until Sweepy catches something new.
    func markCaughtSeen() {
        caughtSeenAt = Date()
        UserDefaults.standard.set(caughtSeenAt, forKey: caughtSeenKey)
    }

    /// The database file for an added account; nil for the first account (the original file).
    static func storeURL(for id: String) -> URL? {
        guard id != mainID else { return nil }
        let folder = URL.applicationSupportDirectory.appending(path: "Accounts", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "\(id).store")
    }

    /// Stops the timer and the wake and network watchers (when the account is removed).
    func stop() {
        pollTask?.cancel()
        pollTask = nil
        pathMonitor.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    /// Removes Sweepy's Gmail filters (so Gmail stops hiding mail no one cleans up),
    /// signs out and stops. The caller deletes the database.
    func removeFromSweepy() async {
        if auth.isSignedIn, !dryRun, auth.canManageFilters,
           let label = try? await cleaner.deletingSoonLabelID(),
           let filters = try? await gmail.sweepyFilters(labelId: label) {
            for filter in filters { try? await gmail.deleteFilter(id: filter.id) }
        }
        stop()
        clearListCache()
        await auth.signOut()
    }

    // MARK: Start, timer, wake, network

    func start() {
        guard !started else { return }
        started = true

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                // Give Wi-Fi a moment to reconnect after waking.
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                await self?.automaticCheck()
            }
        }

        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let online = path.status == .satisfied
                let cameBack = online && !self.isOnline
                self.isOnline = online
                if !online { self.syncState = .offline }
                if cameBack { await self.automaticCheck() }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "Sweepy.network"))

        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.automaticCheck()
                try? await Task.sleep(nanoseconds: Self.checkInterval * 1_000_000_000)
            }
        }
    }

    private func automaticCheck() async {
        guard !paused else { return }
        await checkNow()
    }

    /// "Check now": runs the fixed rules once. Never runs twice at the same time.
    func checkNow() async {
        guard auth.isSignedIn, syncState != .checking else { return }
        guard isOnline else {
            syncState = .offline
            return
        }
        syncState = .checking
        do {
            if accountEmail == nil { try await loadAccount() }
            if labels.isEmpty { await refreshLabels() }
            prefetchFolders()
            if lastFilterSync.map({ Date().timeIntervalSince($0) > 15 * 60 }) ?? true { requestFilterSync() }
            let report = try await cleaner.runCycle(dryRun: dryRun)
            lastReport = report
            lastCheck = Date()
            syncState = .idle
            if report.caught + report.trashed + report.rescued + report.adopted > 0 { mailRevision += 1 }
        } catch {
            handle(error)
        }
    }

    func handle(_ error: Error) {
        if error.isCancellation {
            if syncState == .checking { syncState = .idle }
            return
        }
        switch error {
        case MailError.signInExpired, AuthError.signInExpired:
            syncState = .signInExpired
        case MailError.offline:
            syncState = .offline
        case MailError.rateLimited:
            syncState = .rateLimited
        case let error as URLError where error.code == .cancelled:
            syncState = .idle
        default:
            syncState = .failed(Self.describe(error))
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case MailError.http(let code, let message): return "Gmail error \(code): \(message)"
        case MailError.notFound: return "That email no longer exists."
        case MailError.offline: return "No internet connection."
        case MailError.rateLimited: return "Gmail asked Sweepy to slow down. It will try again shortly."
        case MailError.signInExpired, AuthError.signInExpired: return "Your Google sign-in expired."
        default: return error.localizedDescription
        }
    }

    // MARK: Account

    func signIn() async {
        isSigningIn = true
        signInError = nil
        defer { isSigningIn = false }
        do {
            try await auth.signIn()
            let profile = try await gmail.profile()
            if isEmailTaken?(profile.emailAddress) == true {
                // Same Gmail account twice would clean it twice: undo this sign-in only.
                // (clear, not signOut: revoking would also sign out the existing entry.)
                auth.clear()
                gmail.clearCache()
                signInError = "\(profile.emailAddress) is already in Sweepy. Switch to it with the account menu at the top of the sidebar, or sign in with a different Google account."
                return
            }
            let previous = store.settings.accountEmail
            try await loadAccount()
            if previous != nil && previous != accountEmail {
                // Another Gmail account: its message IDs are different, start the history fresh.
                store.historyId = nil
                cleaner.reset()
                clearListCache()
                mailboxModels = [:]
            }
            syncState = .idle
            mailRevision += 1
            lastFilterSync = nil
            await checkNow()
        } catch AuthError.cancelled {
            // User cancelled.
        } catch {
            signInError = Self.describe(error)
        }
    }

    func cancelSignIn() {
        auth.cancelSignIn()
    }

    func signOut() async {
        await auth.signOut()
        gmail.clearCache()
        clearListCache()
        mailboxModels = [:]
        prefetched = false
        cleaner.reset()
        syncState = .idle
    }

    private func loadAccount() async throws {
        let profile = try await gmail.profile()
        accountEmail = profile.emailAddress
        store.settings.accountEmail = profile.emailAddress
        store.persist()
    }

    // MARK: Labels and drafts

    func refreshLabels() async {
        if let fresh = try? await gmail.userLabels() { labels = fresh }
    }

    func createLabel(named name: String) async throws -> UserLabel {
        let label = try await gmail.createLabel(named: name)
        await refreshLabels()
        return label
    }

    func mailboxModel(for mailbox: Mailbox) -> MailboxModel {
        if let existing = mailboxModels[mailbox.labelId] { return existing }
        let file = mailbox.labelId.replacingOccurrences(of: "/", with: "_") + ".json"
        let created = MailboxModel(mailbox: mailbox, cacheURL: listCacheFolder.appending(path: file))
        mailboxModels[mailbox.labelId] = created
        return created
    }

    /// Each folder's last list is kept on this Mac, so a folder shows at once when Sweepy
    /// opens and is then refreshed from Gmail. Only the list (sender, subject, preview).
    var listCacheFolder: URL {
        URL.cachesDirectory.appending(path: "Lists/\(id)", directoryHint: .isDirectory)
    }

    func clearListCache() {
        try? FileManager.default.removeItem(at: listCacheFolder)
    }

    /// Loads the main folders quietly once after start, so the first visit is instant too.
    private func prefetchFolders() {
        guard !prefetched else { return }
        prefetched = true
        Task {
            for box in [Mailbox.inbox, .starred, .sent, .spam] {
                let folder = mailboxModel(for: box)
                if folder.threads.isEmpty { await folder.reload(gmail) }
            }
        }
    }

    // MARK: Gmail filters

    enum FilterState: Equatable {
        case unknown
        case syncing
        /// Dry run is on: filters would change Gmail, so none are made.
        case pausedForDryRun
        /// The sign-in does not include the filter permission yet.
        case needsPermission
        case inStep(Int)
        case failed(String)

        var text: String {
            switch self {
            case .unknown: return "Gmail filters: not checked yet"
            case .syncing: return "Gmail filters: updating…"
            case .pausedForDryRun: return "Gmail filters are off while dry run is on"
            case .needsPermission: return "Gmail filters need one more permission: sign in again"
            case .inStep(let count): return "Gmail filters: \(count) active, in step with your block list"
            case .failed(let message): return "Gmail filters could not be updated: \(message)"
            }
        }
    }

    /// Makes Gmail's filters match the block list. Several requests close together run once.
    func requestFilterSync() {
        if filterSyncTask != nil {
            filterSyncAgain = true
            return
        }
        filterSyncTask = Task {
            repeat {
                filterSyncAgain = false
                await syncFilters()
            } while filterSyncAgain
            filterSyncTask = nil
        }
    }

    private func syncFilters() async {
        guard auth.isSignedIn else { return }
        if dryRun {
            filterState = .pausedForDryRun
            return
        }
        guard auth.canManageFilters else {
            filterState = .needsPermission
            return
        }
        filterState = .syncing
        do {
            let label = try await cleaner.deletingSoonLabelID()
            let existing = try await gmail.sweepyFilters(labelId: label)
            let rules = store.rules
            let plan = FilterPlanner.plan(rules: rules, existing: existing, trash: filtersTrash)
            // New filters first, then remove old ones: if Gmail refuses a new one,
            // the old filter is still there and nothing slips through.
            for from in plan.create { try await gmail.createFilter(from: from, labelId: label, trash: filtersTrash) }
            for id in plan.delete { try await gmail.deleteFilter(id: id) }
            lastFilterSync = Date()
            filterState = .inStep(rules.count)
        } catch MailError.http(403, _) {
            filterState = .needsPermission
        } catch where error.isCancellation {
            filterState = .unknown
        } catch {
            filterState = .failed(Self.describe(error))
        }
    }

    func draftsChanged() {
        draftsRevision += 1
        mailRevision += 1
    }

    // MARK: Settings

    private func setDryRun(_ on: Bool) {
        guard store.settings.dryRun != on else { return }
        store.settings.dryRun = on
        store.persist()
        requestFilterSync()
        if !on {
            cleaner.leaveDryRun()
            // Previews are replaced by the real catch on the next check.
            Task { await checkNow() }
        }
    }

    func setStartsAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            show("Could not change \"Start at login\": \(error.localizedDescription)")
        }
        startsAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Waiting time

    var holdTimer: HoldTimer { HoldTimer(holdDays: holdDays) }

    /// How many waiting emails would be due right away with a shorter waiting time.
    func dueCount(ifHoldDays days: Int) -> Int {
        let timer = HoldTimer(holdDays: days)
        let now = Date()
        return store.records(with: .waiting).filter { timer.isDue(enteredAt: $0.enteredAt, now: now) }.count
    }

    func setHoldDays(_ days: Int) {
        guard Self.holdChoices.contains(days), days != holdDays else { return }
        holdDays = days
        cleaner.timer = HoldTimer(holdDays: days)
        store.settings.holdDays = days
        store.persist()
        show("Emails now wait \(Self.holdText(days)) before moving to Trash")
    }

    static func holdText(_ days: Int) -> String {
        days == 30 ? "30 days (about a month)" : "\(days) days"
    }

    // MARK: External images

    func shouldLoadImages(from address: String) -> Bool {
        alwaysLoadImages || trustedImageSenders.contains(address.lowercased())
    }

    func setImagesAlwaysLoad(_ on: Bool, for address: String) {
        if on { trustedImageSenders.insert(address.lowercased()) } else { trustedImageSenders.remove(address.lowercased()) }
        store.settings.trustedImageSenders = trustedImageSenders.sorted()
        store.persist()
    }

    func clearTrustedImageSenders() {
        trustedImageSenders = []
        store.settings.trustedImageSenders = []
        store.persist()
    }

    // MARK: Toasts

    func show(_ text: String, undo: (() -> Void)? = nil) {
        toast = Toast(text: text, undo: undo)
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    // MARK: Blocking

    /// Information the Block dialog shows before the user decides.
    struct BlockPreview {
        var address: String
        var domain: String?
        var addressMatches: [MessageMeta]
        var domainMatches: [MessageMeta]
        var repliedToAddress: Bool
        var repliedToDomain: Bool
    }

    /// `step` is told which step is running (1 search, 2 check senders, 3 sent mail), how far
    /// along it all is (0 to 1), and for step 2 the count ("40 of 200"), for the Block window.
    /// `including`: the emails you are blocking from; they count even if you rescued them before.
    func blockPreview(fromHeader: String, including: Set<String> = [],
                      step: @escaping (Int, Double, String?) -> Void = { _, _, _ in }) async throws -> BlockPreview {
        guard let address = SenderParser.address(fromHeader: fromHeader) else {
            throw MailError.http(0, "This email has no readable sender address.")
        }
        let domainValue = SenderParser.domain(of: address)
        let domain = domainValue.flatMap { PublicProviders.contains($0) ? nil : $0 }

        // Everything at once: one inbox search (domain covers the address), and the sent-mail checks.
        async let sentToAddress = gmail.hasSentMail(to: address)
        async let sentToDomain: Bool = domain == nil ? false : gmail.hasSentMail(to: domain!)
        let searchRule = domain.map { BlockRule(kind: .domain, value: $0, createdAt: .distantPast) }
            ?? BlockRule(kind: .address, value: address, createdAt: .distantPast)
        // Fetching ahead would compete with these checks for Gmail's attention: stop it.
        gmail.prefetch([])
        step(1, 0.05, nil)
        let domainMatches = try await cleaner.inboxMatches(for: searchRule, including: including) { done, total in
            guard total > 0 else { return }
            step(2, 0.1 + 0.8 * Double(done) / Double(total), "\(done) of \(total)")
        }
        step(3, 0.95, nil)
        let addressMatcher = SenderMatcher(rules: [BlockRule(kind: .address, value: address)])
        let addressMatches = domainMatches.filter { addressMatcher.match(fromHeader: $0.fromHeader) != nil }
        let repliedToAddress = try await sentToAddress
        let repliedToDomain = try await sentToDomain
        return BlockPreview(address: address, domain: domain, addressMatches: addressMatches,
                            domainMatches: domain == nil ? [] : domainMatches, repliedToAddress: repliedToAddress,
                            repliedToDomain: repliedToDomain)
    }

    func block(_ request: BlockRequest) async {
        let rule = store.existingRule(kind: request.rule.kind, value: request.rule.value) ?? request.rule
        store.addRules([rule])
        requestFilterSync()
        var moved: [String] = []
        do {
            if !request.moveExisting.isEmpty {
                if !dryRun { hiddenMessageIDs.formUnion(request.moveExisting.map(\.id)) }
                try await cleaner.catch(request.moveExisting.map { ($0, rule) }, dryRun: dryRun)
                moved = request.moveExisting.map(\.id)
                mailRevision += 1
            }
        } catch {
            hiddenMessageIDs.subtract(request.moveExisting.map(\.id))
            handle(error)
        }
        let blockedAt = Date()
        let name = request.rule.kind == .domain ? request.rule.value : request.displayName
        let detail = moved.isEmpty ? "" : (dryRun ? " (dry run: \(moved.count) would move)" : ", \(moved.count) moved")
        show("Blocked \(name)\(detail)") { [weak self] in
            Task { await self?.undoBlock(rule: rule, moved: moved, since: blockedAt) }
        }
    }

    /// Undo: removes the rule and puts back every email it moved.
    func undoBlock(rule: BlockRule, moved: [String], since: Date) async {
        store.removeRule(id: rule.id)
        requestFilterSync()
        let caughtSince = store.waitingRecords(ruleID: rule.id)
            .filter { $0.caughtAt >= since.addingTimeInterval(-5) }.map(\.messageId)
        do {
            try await cleaner.undoCatch(Array(Set(moved + caughtSince)))
            show("Unblocked \(rule.value)")
        } catch {
            handle(error)
            show("Undo could not reach Gmail. The sender is unblocked; use Rescue for the emails.")
        }
        mailRevision += 1
    }

    /// Adds pasted rules. They apply to mail arriving from now on.
    func addPastedRules(_ text: String) -> String {
        let parsed = RuleInputParser.parse(text)
        let added = store.addRules(parsed.rules.map { BlockRule(kind: $0.kind, value: $0.value) })
        if !added.isEmpty { requestFilterSync() }
        var parts = ["Added \(added.count) of \(parsed.rules.count)."]
        if added.count < parsed.rules.count { parts.append("\(parsed.rules.count - added.count) were already blocked.") }
        if !parsed.publicDomains.isEmpty {
            parts.append("Skipped public providers (block single addresses instead): \(parsed.publicDomains.joined(separator: ", ")).")
        }
        if !parsed.invalid.isEmpty { parts.append("Not understood: \(parsed.invalid.joined(separator: ", ")).") }
        return parts.joined(separator: " ")
    }

    func unblock(_ rule: BlockRule, returnWaiting: Bool) async {
        let waiting = store.waitingRecords(ruleID: rule.id).map(\.messageId)
        store.removeRule(id: rule.id)
        requestFilterSync()
        if returnWaiting && !waiting.isEmpty {
            do {
                try await cleaner.rescue(waiting)
                mailRevision += 1
            } catch {
                handle(error)
            }
        }
        show("Unblocked \(rule.value)")
    }

    func rescue(_ ids: [String]) async {
        do {
            try await cleaner.rescue(ids)
            mailRevision += 1
            show(ids.count == 1 ? "Rescued. It is back in the inbox." : "Rescued \(ids.count) emails.")
        } catch {
            handle(error)
            show("Rescue failed: \(Self.describe(error))")
        }
    }

    // MARK: Open / quit

    func openMainWindow(_ openWindow: OpenWindowAction) {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    var statusLine: String {
        switch syncState {
        case .checking: return "Checking…"
        case .offline: return "No internet. Will retry."
        case .signInExpired: return "Sign-in expired"
        case .rateLimited: return "Gmail is busy. Will retry."
        case .failed(let message): return message
        case .idle:
            if !auth.isSignedIn { return "Not signed in" }
            if paused { return "Auto-cleaning paused" }
            guard let lastCheck else { return "Not checked yet" }
            return "Checked \(lastCheck.formatted(date: .omitted, time: .shortened))"
        }
    }
}

extension Error {
    /// True when work was stopped on purpose (a screen closed), which is not a real error.
    var isCancellation: Bool {
        if self is CancellationError { return true }
        if let url = self as? URLError, url.code == .cancelled { return true }
        return false
    }
}
