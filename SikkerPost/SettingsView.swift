import SwiftUI

/// MailPulse → Innstillinger … (⌘,)
struct SettingsView: View {
    @EnvironmentObject var store: MailStore
    @AppStorage(Panels.folders) private var showFolders = true
    @AppStorage(Panels.list) private var showList = true
    @AppStorage(Panels.reader) private var showReader = true
    @AppStorage(Panels.contact) private var showContact = true

    var body: some View {
        TabView {
            general
                .tabItem { Label("Generelt", systemImage: "gearshape") }
            SignatureSettings()
                .tabItem { Label("Signatur", systemImage: "signature") }
            SendingSettings()
                .tabItem { Label("Varsler og sending", systemImage: "bell") }
        }
        .frame(width: 500)
    }

    private var general: some View {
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
        .padding(.vertical, 8)
        .onChange(of: showList) { on in
            if !on { showReader = true }   // ellers blir vinduet tomt
        }
    }
}

/// Én signatur per konto.
struct SignatureSettings: View {
    @EnvironmentObject var store: MailStore
    @State private var email = ""
    @State private var text = ""
    @State private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.accounts.count > 1 {
                Picker("Konto", selection: $email) {
                    ForEach(store.accounts, id: \.email) { a in Text(a.email).tag(a.email) }
                }
                .frame(maxWidth: 360)
            } else {
                Text(email).foregroundColor(Theme.neutralText)
            }
            TextEditor(text: $text)
                .font(.system(size: 13))
                .frame(height: 140)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.line))
            HStack {
                Text("Settes inn nederst i nye e-poster, svar og videresendinger fra denne kontoen.")
                    .font(.caption).foregroundColor(Theme.neutralText)
                Spacer()
                if saved { Text("Lagret").font(.caption).foregroundColor(Theme.good) }
                Button("Lagre") {
                    store.setSignature(text, for: email)
                    saved = true
                }
                .disabled(email.isEmpty)
            }
        }
        .padding(20)
        .onAppear {
            if email.isEmpty { email = store.account?.email ?? store.accounts.first?.email ?? "" }
            load()
        }
        .onChange(of: email) { _ in load() }
        .onChange(of: text) { _ in saved = false }
    }

    private func load() {
        text = store.accounts.first { $0.email == email }?.signature ?? ""
        DispatchQueue.main.async { saved = false }
    }
}

/// Varsler, angrefrist og planlagt sending.
struct SendingSettings: View {
    @AppStorage("notify.v1") private var notify = true
    @AppStorage("undoSend.v1") private var undoSeconds = 10

    var body: some View {
        Form {
            Section {
                Toggle("Varsle når det kommer ny e-post", isOn: $notify)
                    .onChange(of: notify) { on in if on { Notifier.requestPermission() } }
                Text("MailPulse holder kontakten med serveren mens appen er åpen, og får beskjed med en gang ny e-post kommer. Varslene viser avsender og emne. Du kan styre dem videre i Systeminnstillinger → Varslinger.")
                    .font(.caption).foregroundColor(Theme.neutralText)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Varsler").font(.headline)
            }
            Section {
                Picker("Angre sending", selection: $undoSeconds) {
                    Text("Av").tag(0)
                    Text("5 sekunder").tag(5)
                    Text("10 sekunder").tag(10)
                    Text("20 sekunder").tag(20)
                    Text("30 sekunder").tag(30)
                }
                .frame(maxWidth: 300)
                Text("Etter at du trykker Send, venter e-posten så lenge før den sendes. Trykk «Angre» nederst i vinduet for å hente den tilbake.")
                    .font(.caption).foregroundColor(Theme.neutralText)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Sending").font(.headline)
            }
            Section {
                Text("Planlagt e-post og utsatt e-post håndteres av MailPulse, så appen må være åpen på tidspunktet. Var den lukket, skjer det straks du åpner den igjen. Utsatt e-post ligger i mappen «Utsatt» på serveren imens.")
                    .font(.caption).foregroundColor(Theme.neutralText)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Planlagt og utsatt").font(.headline)
            }
        }
        .groupedFormIfAvailable()
        .padding(.vertical, 8)
    }
}
