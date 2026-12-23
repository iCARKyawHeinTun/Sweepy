import Combine
import Foundation
import SwiftUI

/// All Gmail accounts in Sweepy. Every account keeps being cleaned in the background;
/// the window shows one of them at a time (`current`).
@MainActor
final class Accounts: ObservableObject {
    @Published private(set) var all: [AppModel] = []
    @Published private(set) var current: AppModel
    private var watchers: [String: AnyCancellable] = [:]

    private static let listKey = "accountIDs"
    private static let currentKey = "currentAccountID"

    init() {
        let defaults = UserDefaults.standard
        var ids = defaults.stringArray(forKey: Self.listKey) ?? [AppModel.mainID]
        if ids.isEmpty { ids = [AppModel.mainID] }
        let models = ids.map { AppModel(id: $0) }
        // An added account that never finished signing in is dropped at launch.
        var kept = models.filter { $0.id == AppModel.mainID || $0.auth.isSignedIn || $0.accountEmail != nil }
        if kept.isEmpty { kept = [models[0]] }
        let currentID = defaults.string(forKey: Self.currentKey)
        current = kept.first { $0.id == currentID } ?? kept[0]
        all = kept
        for model in kept { attach(model) }
        save()
    }

    /// Starts background cleaning for every account (safe to call more than once).
    func startAll() {
        for model in all { model.start() }
    }

    func select(_ model: AppModel) {
        guard all.contains(where: { $0 === model }) else { return }
        current = model
        save()
    }

    /// Adds an empty account and shows its sign-in screen.
    func addAccount() {
        // Reuse an unfinished one instead of piling them up.
        if let unfinished = all.first(where: { !$0.auth.isSignedIn && $0.accountEmail == nil && $0.id != AppModel.mainID }) {
            select(unfinished)
            return
        }
        let model = AppModel(id: UUID().uuidString)
        attach(model)
        all.append(model)
        current = model
        save()
        model.start()
    }

    /// Leaves the sign-in screen of an account that was never signed in.
    func cancelAdding(_ model: AppModel) {
        guard model.accountEmail == nil, all.count > 1 else { return }
        drop(model)
    }

    /// Removes an account: its Gmail filters, its sign-in and its data on this Mac.
    /// Its mail in Gmail is not touched.
    func remove(_ model: AppModel) async {
        guard all.count > 1 else { return }
        await model.removeFromSweepy()
        drop(model)
    }

    var canAddOrRemove: Bool { all.count > 1 }

    // MARK: Private

    private func drop(_ model: AppModel) {
        model.stop()
        all.removeAll { $0 === model }
        watchers[model.id] = nil
        if current === model { current = all[0] }
        save()
        if model.id != AppModel.mainID, let url = AppModel.storeURL(for: model.id) {
            // SwiftData keeps the database in three files.
            for suffix in ["", "-shm", "-wal"] {
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + suffix))
            }
        }
        if model.id == AppModel.mainID { model.store.eraseAll() }
        model.auth.clear()
    }

    private func attach(_ model: AppModel) {
        model.isEmailTaken = { [weak self, weak model] email in
            guard let self else { return false }
            return self.all.contains { $0 !== model && $0.accountEmail?.lowercased() == email.lowercased() }
        }
        // Redraw the account menu when an address or status changes.
        // Only these few, so the whole app does not redraw on every small change.
        watchers[model.id] = Publishers.Merge4(
            model.$accountEmail.map { _ in () },
            model.$syncState.map { _ in () },
            model.$paused.map { _ in () },
            model.$lastCheck.map { _ in () }
        )
        .dropFirst(4)
        .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private func save() {
        UserDefaults.standard.set(all.map(\.id), forKey: Self.listKey)
        UserDefaults.standard.set(current.id, forKey: Self.currentKey)
    }
}
