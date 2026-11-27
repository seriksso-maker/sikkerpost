import SwiftUI

@main
struct SikkerPostApp: App {
    @StateObject private var store = MailStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .frame(minWidth: 1000, minHeight: 600)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Ny e-post") { store.showCompose = true }
                    .keyboardShortcut("n")
                    .disabled(store.account == nil)
            }
            CommandMenu("Post") {
                Button("Hent ny post") { Task { await store.refresh() } }
                    .keyboardShortcut("r")
                    .disabled(store.account == nil)
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: MailStore

    var body: some View {
        Group {
            if store.account == nil {
                AccountSetupView()
            } else {
                MailboxView()
            }
        }
        .accentColor(Theme.accent)
        .tint(Theme.accent)
    }
}
