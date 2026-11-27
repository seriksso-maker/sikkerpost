import SwiftUI

@main
struct SikkerPostApp: App {
    @StateObject private var store = MailStore()
    @StateObject private var updater = UpdateChecker()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(updater)
                .frame(minWidth: 1000, minHeight: 600)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Se etter oppdateringer …") { Task { await updater.check(manual: true) } }
                    .disabled(updater.isChecking)
            }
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
    @EnvironmentObject var updater: UpdateChecker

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
        .task { await updater.check(manual: false) }
        .alert("Ny versjon av SikkerPost", isPresented: $updater.showUpdatePrompt) {
            Button("Oppdater nå") { updater.installUpdate() }
            Button("Senere", role: .cancel) {}
        } message: {
            Text("En ny versjon er klar. SikkerPost lukkes, oppdateres og åpnes igjen av seg selv. Det tar under ett minutt.")
        }
        .background(
            Color.clear.alert("Oppdatering", isPresented: Binding(
                get: { updater.message != nil },
                set: { if !$0 { updater.message = nil } })
            ) {
                Button("OK") { updater.message = nil }
            } message: {
                Text(updater.message ?? "")
            }
        )
    }
}
