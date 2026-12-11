import SwiftUI

/// MailPulse → Innstillinger … (⌘,)
struct SettingsView: View {
    @EnvironmentObject var store: MailStore
    @AppStorage(Panels.folders) private var showFolders = true
    @AppStorage(Panels.list) private var showList = true
    @AppStorage(Panels.reader) private var showReader = true
    @AppStorage(Panels.contact) private var showContact = true

    var body: some View {
        Form {
            Section {
                Toggle("Kontoer og mapper (venstre kolonne)", isOn: $showFolders)
                Toggle("E-postliste", isOn: $showList)
                Toggle("Lesefelt", isOn: $showReader)
                    .disabled(!showList)
                    .help("Lista eller lesefeltet må alltid vises.")
                Toggle("Avsenderpanel (høyre kolonne)", isOn: $showContact)
                Button("Vis alle kolonnene") {
                    showFolders = true; showList = true; showReader = true; showContact = true
                }
            } header: {
                Text("Kolonner").font(.headline)
            } footer: {
                Text("Du kan også bruke ⌥⌘1–4 eller knappen øverst til høyre i hovedvinduet.")
                    .font(.caption).foregroundColor(Theme.neutralText)
            }

            Section {
                Toggle("Vis e-post som samtaler (tråder)", isOn: $store.threadsEnabled)
                Toggle("Åpne e-post i eget vindu ved klikk", isOn: $store.openInWindow)
                Toggle("Last ned bilder automatisk i all e-post", isOn: Binding(
                    get: { store.imagesAlwaysAll },
                    set: { store.setImagesAlways($0) }))
            } header: {
                Text("Lesing").font(.headline)
            }
        }
        .groupedFormIfAvailable()
        .frame(width: 460)
        .onChange(of: showList) { on in
            if !on { showReader = true }   // ellers blir vinduet tomt
        }
    }
}
