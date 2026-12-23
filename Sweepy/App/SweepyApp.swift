import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Show button hints after 0.3 s instead of the system's slow default.
        // Only Sweepy is affected; other apps keep their own timing.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 300])
        Appearance.saved.apply()
    }

    /// Closing the window keeps Sweepy running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct SweepyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var accounts = Accounts()

    var body: some Scene {
        Window("Sweepy", id: "main") {
            AccountWindow()
                .environmentObject(accounts)
                .frame(minWidth: 900, minHeight: 560)
                .onAppear { accounts.startAll() }
        }
        .commands { SweepyCommands(accounts: accounts) }

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(accounts)
                .onAppear { accounts.startAll() }
        } label: {
            Image(nsImage: MenuBarIcon.image(paused: accounts.all.allSatisfy(\.paused)))
                .onAppear { accounts.startAll() }
        }

        Settings {
            SettingsView()
                .environmentObject(accounts)
                .environmentObject(accounts.current)
                .environmentObject(accounts.current.auth)
                .id(accounts.current.id)
        }
    }
}

/// The main window, showing the account picked in the account menu.
struct AccountWindow: View {
    @EnvironmentObject var accounts: Accounts

    var body: some View {
        let model = accounts.current
        RootView()
            .environmentObject(model)
            .environmentObject(model.auth)
            .modelContainer(model.store.container)
            .id(model.id)
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var accounts: Accounts
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ForEach(accounts.all) { model in
            Text(accounts.all.count > 1 ? "\(model.accountEmail ?? "New account"): \(model.statusLine)" : model.statusLine)
            if model.dryRun { Text("Dry run is on") }
        }
        Divider()
        Button("Check now") { for model in accounts.all { Task { await model.checkNow() } } }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(!accounts.all.contains { $0.auth.isSignedIn })
        Toggle("Pause auto-cleaning", isOn: Binding(
            get: { accounts.all.allSatisfy(\.paused) },
            set: { on in for model in accounts.all { model.paused = on } }))
        Divider()
        Button("Open Sweepy") { accounts.current.openMainWindow(openWindow) }
            .keyboardShortcut("o")
        Divider()
        Button("Quit Sweepy") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

struct SweepyCommands: Commands {
    @ObservedObject var accounts: Accounts
    @AppStorage(MailboxModel.splitKey) private var splitInbox = true

    var body: some Commands {
        let model = accounts.current
        CommandGroup(replacing: .newItem) {
            Button("New Email") { model.compose = .new }
                .keyboardShortcut("n", modifiers: .command)
        }
        CommandMenu("Mailbox") {
            Button("Check Now") { Task { await model.checkNow() } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Toggle("Pause Auto-cleaning", isOn: Binding(get: { model.paused }, set: { model.paused = $0 }))
            Toggle("Dry Run", isOn: Binding(get: { model.dryRun }, set: { model.dryRun = $0 }))
            Toggle("Split Inbox (New, This Week, Older)", isOn: $splitInbox)
            Divider()
            ForEach(Array((SidebarSection.mailFolders + SidebarSection.sweepy).enumerated()), id: \.element) { index, section in
                Button(section.title) { model.section = section }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
        }
        CommandMenu("Account") {
            ForEach(Array(accounts.all.enumerated()), id: \.element.id) { index, other in
                Toggle(other.accountEmail ?? "New account", isOn: Binding(
                    get: { other === accounts.current }, set: { _ in accounts.select(other) }))
                    .keyboardShortcut(index < 9 ? KeyEquivalent(Character(String(index + 1))) : "0",
                                      modifiers: [.command, .control])
            }
            Divider()
            Button("Add Gmail Account…") { accounts.addAccount() }
        }
    }
}
