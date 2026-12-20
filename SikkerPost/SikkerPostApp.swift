import SwiftUI

@main
struct SikkerPostApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = MailStore()
    @StateObject private var updater = UpdateChecker()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(updater)
                .frame(minWidth: 720, minHeight: 500)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Se etter oppdateringer …") { Task { await updater.check(manual: true) } }
                    .disabled(updater.isChecking)
            }
            CommandGroup(replacing: .newItem) {
                Button("Ny e-post") { store.compose() }
                    .keyboardShortcut("n")
                    .disabled(store.account == nil)
                Button("Legg til konto …") { store.showAddAccount = true }
                    .disabled(store.account == nil)
            }
            CommandGroup(before: .toolbar) {
                PanelToggles(withShortcuts: true)
                Divider()
                DesignMenuItems(withShortcuts: true)
                Divider()
            }
            CommandGroup(replacing: .help) {
                Button("SentIQ Hjelp") { HelpWindow.show(.help) }
                    .keyboardShortcut("?", modifiers: .command)
                Button("Personvernerklæring") { HelpWindow.show(.privacy) }
                Divider()
                Button("Kontakt oss …") {
                    if let url = URL(string: "mailto:steinar@eriksson.no?subject=SentIQ") { NSWorkspace.shared.open(url) }
                }
            }
            CommandMenu("Post") {
                Toggle("Vis som samtaler", isOn: $store.threadsEnabled)
                Toggle("Åpne e-post i eget vindu", isOn: $store.openInWindow)
                Toggle("Last ned bilder automatisk i all e-post", isOn: Binding(
                    get: { store.imagesAlwaysAll },
                    set: { store.setImagesAlways($0) }))
                Button("Ikke last ned bilder automatisk fra noen") { store.resetImageChoices() }
                Divider()
                Button("Hent ny post") { Task { await store.refresh() } }
                    .keyboardShortcut("r")
                    .disabled(store.account == nil)
                Button("Planlagt sending …") { store.showScheduledList = true }
                    .disabled(store.account == nil)
                Divider()
                Button("AI-assistent …") { store.showAssistant = true }
                    .keyboardShortcut("k")
                    .disabled(store.account == nil)
            }
        }

        Settings {
            SettingsView()
                .environmentObject(store)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: MailStore
    @EnvironmentObject var updater: UpdateChecker
    @AppStorage(AppDesign.key) private var designRaw = AppDesign.ren.rawValue
    @State private var showSplash = true

    var body: some View {
        Group {
            if store.account == nil {
                AccountSetupView()
            } else {
                MailboxView()
            }
        }
        .id(designRaw)   // tegner alt på nytt med fargene til det nye utseendet
        .accentColor(Theme.accent)
        .tint(Theme.accent)
        .overlay {
            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .onTapGesture { withAnimation { showSplash = false } }
            }
        }
        .task {
            // Kort oppstartsbilde: e-posten hentes i bakgrunnen imens. Det forsvinner så snart lista er klar
            // (minst 0,5 s så det rekker å vises, høyst 1,1 s som før).
            try? await Task.sleep(nanoseconds: 500_000_000)
            for _ in 0..<6 where store.account != nil && store.messages.isEmpty {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            withAnimation(.easeOut(duration: 0.25)) { showSplash = false }
        }
        .onAppear { AppDesign.applyAppearance(designRaw) }
        .onChange(of: designRaw) { AppDesign.applyAppearance($0) }
        .task {
            updater.checkRename()
            await updater.check(manual: false)
        }
        .alert("Ny versjon av SentIQ", isPresented: $updater.showUpdatePrompt) {
            Button("Oppdater nå") { updater.installUpdate() }
            Button("Senere", role: .cancel) {}
        } message: {
            Text("En ny versjon er klar. SentIQ lukkes, oppdateres og åpnes igjen av seg selv. Det tar under ett minutt.")
        }
        .overlay(
            Color.clear.alert("Appen heter nå SentIQ", isPresented: $updater.showRenamePrompt) {
                Button("Start på nytt nå") { updater.finishRename() }
                Button("Senere", role: .cancel) {}
            } message: {
                Text("For å fullføre navnebyttet må appen startes på nytt én gang. Det tar noen sekunder, og kontoene, innstillingene og passordene dine beholdes.")
            }
            .allowsHitTesting(false)
        )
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
