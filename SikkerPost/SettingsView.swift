import SwiftUI

/// SentIQ → Innstillinger … (⌘,)
struct SettingsView: View {
    @EnvironmentObject var store: MailStore
    @AppStorage(Panels.folders) private var showFolders = true
    @AppStorage(Panels.list) private var showList = true
    @AppStorage(Panels.reader) private var showReader = true
    @AppStorage(Panels.contact) private var showContact = true
    @AppStorage(AppDesign.key) private var design = AppDesign.ren.rawValue
    @AppStorage(PreviewLines.key) private var previewLines = PreviewLines.standard
    @AppStorage(AppDesign.iconRowKey) private var iconRow = true
    @AppStorage(MailStore.categoriesKey) private var categories = true
    @AppStorage(Panels.overview) private var showOverview = true
    @AppStorage(Triage.badgesKey) private var priorityBadges = true
    @AppStorage(AIDraftSettings.key) private var aiDraft = true
    @AppStorage(AIDraftSettings.actionsKey) private var aiActions = true
    @AppStorage(OverviewPanel.confidenceKey) private var showConfidence = true
    @AppStorage(OverviewPanel.spamGaugeKey) private var showSpamGauge = true

    @AppStorage(SettingsTab.key) private var tab = SettingsTab.general

    var body: some View {
        TabView(selection: $tab) {
            general
                .tabItem { Label("Generelt", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            AccountsSettings()
                .tabItem { Label("Kontoer", systemImage: "person.crop.circle") }
                .tag(SettingsTab.accounts)
            SignatureSettings()
                .tabItem { Label("Signatur", systemImage: "signature") }
                .tag(SettingsTab.signature)
            SendingSettings()
                .tabItem { Label("Varsler og sending", systemImage: "bell") }
                .tag(SettingsTab.sending)
            SpamSettings()
                .tabItem { Label("Spam", systemImage: "xmark.bin") }
                .tag(SettingsTab.spam)
            RulesSettings()
                .tabItem { Label("Regler", systemImage: "arrow.triangle.branch") }
                .tag(SettingsTab.rules)
            TemplateSettings()
                .tabItem { Label("Maler", systemImage: "text.badge.plus") }
                .tag(SettingsTab.templates)
            AddressBookSettings()
                .tabItem { Label("Adressebok", systemImage: "person.2") }
                .tag(SettingsTab.addressBook)
            EncryptionSettings()
                .tabItem { Label("Kryptering", systemImage: "lock") }
                .tag(SettingsTab.encryption)
        }
        .frame(width: 740)
    }

    private var general: some View {
        Form {
            Section {
                Picker("Utseende", selection: $design) {
                    ForEach(AppDesign.allCases) { d in Text(d.title).tag(d.rawValue) }
                }
                .pickerStyle(.radioGroup)
                Toggle("Vis ikonrad (store knapper under søkefeltet)", isOn: $iconRow)
            } header: {
                Text("Utseende").font(.headline)
            } footer: {
                Text("«Mørk modus», «Natt kompakt» og «Glød» er alltid mørke. De andre følger lys eller mørk modus på Mac-en.")
                    .font(.caption).foregroundColor(Theme.neutralText)
            }

            Section {
                Toggle("Kontoer og mapper (venstre kolonne)", isOn: $showFolders)
                Toggle("E-postliste", isOn: $showList)
                Toggle("Lesefelt", isOn: $showReader)
                    .disabled(!showList)
                    .help("Lista eller lesefeltet må alltid vises.")
                Toggle("Avsenderpanel (høyre kolonne)", isOn: $showContact)
                Toggle("Oversikt (AI-dashbord helt til høyre)", isOn: $showOverview)
                Button("Vis alle kolonnene") {
                    showFolders = true; showList = true; showReader = true; showContact = true; showOverview = true
                }
            } header: {
                Text("Kolonner").font(.headline)
            } footer: {
                Text("Du kan også bruke ⌥⌘1–4 og ⌥⌘6, eller knappene øverst til høyre i hovedvinduet.")
                    .font(.caption).foregroundColor(Theme.neutralText)
            }

            Section {
                Picker("Forhåndsvisning i lista", selection: $previewLines) {
                    ForEach(0...PreviewLines.max, id: \.self) { n in Text(PreviewLines.title(n)).tag(n) }
                }
                .fixedSize()
                .help("Hvor mange linjer av teksten i hver e-post som vises under emnet i innboksen.")
                Toggle("Vis e-post som samtaler (tråder)", isOn: $store.threadsEnabled)
                Toggle("Sorter innboksen i kategorier (Viktig, Nyhetsbrev, Kvitteringer …)", isOn: $categories)
                Toggle("Åpne e-post i eget vindu ved klikk", isOn: $store.openInWindow)
                Toggle("Last ned bilder automatisk i all e-post", isOn: Binding(
                    get: { store.imagesAlwaysAll },
                    set: { store.setImagesAlways($0) }))
            } header: {
                Text("Lesing").font(.headline)
            }

            Section {
                Toggle("Vis prioritet (P1 Høy, P2 Middels, P3 Lav) i lista", isOn: $priorityBadges)
                Toggle("Vis AI-utkast til svar under e-post", isOn: $aiDraft)
                Toggle("Vis foreslåtte handlinger (kalender, påminnelse, utsett)", isOn: $aiActions)
                Toggle("Vis AI-tillit i oversikten", isOn: $showConfidence)
                Toggle("Vis spammåler (speedometer) i oversikten", isOn: $showSpamGauge)
            } header: {
                Text("AI-hjelp").font(.headline)
            } footer: {
                Text("Prioritet, utkast og handlinger lages på Mac-en. «Lag på nytt» i utkastet bruker Apple Intelligence eller Claude hvis det er valgt i AI-assistenten. Høyreklikk en e-post for å sette prioritet selv.")
                    .font(.caption).foregroundColor(Theme.neutralText)
            }

            Section {
                HStack(spacing: 12) {
                    Button("SentIQ Hjelp") { HelpWindow.show(.help) }
                    Button("Personvernerklæring") { HelpWindow.show(.privacy) }
                }
            } header: {
                Text("Hjelp og personvern").font(.headline)
            } footer: {
                Text("SentIQ sender ingenting til oss. E-posten går rett mellom Mac-en og e-postleverandøren din.")
                    .font(.caption).foregroundColor(Theme.neutralText)
            }
        }
        .groupedFormIfAvailable()
        .padding(.vertical, 8)
        .onChange(of: categories) { _ in store.objectWillChange.send() }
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
                Text("SentIQ holder kontakten med serveren mens appen er åpen, og får beskjed med en gang ny e-post kommer. Varslene viser avsender og emne. Du kan styre dem videre i Systeminnstillinger → Varslinger.")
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
                Text("Planlagt e-post og utsatt e-post håndteres av SentIQ, så appen må være åpen på tidspunktet. Var den lukket, skjer det straks du åpner den igjen. Utsatt e-post ligger i mappen «Utsatt» på serveren imens.")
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

/// Det lokale spamfilteret: av/på, hvor strengt, og hva det har lært.
struct SpamSettings: View {
    @EnvironmentObject var store: MailStore
    @ObservedObject private var filter = SpamFilter.shared
    @State private var checking = false
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                Toggle("Flytt spam automatisk til søppelpost", isOn: $filter.autoMove)
                Picker("Hvor strengt", selection: $filter.strength) {
                    ForEach(SpamFilter.Strength.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)
                Text("Filteret kjører på Macen din, og ingen e-post sendes noe sted. Det lærer av deg: flytter du noe til søppelpost, lærer det at det er spam. Trykker du «Ikke spam», lærer det det motsatte. Avsendere du har skrevet til eller godkjent, blir aldri flyttet.")
                    .font(.caption).foregroundColor(Theme.neutralText)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(checking ? "Sjekker …" : "Sjekk innboksene nå") {
                        checking = true
                        Task {
                            await store.checkInboxesForSpam()
                            checking = false
                        }
                    }
                    .disabled(checking)
                    Text(status).font(.caption).foregroundColor(Theme.neutralText)
                }
            } header: {
                Text("Spamfilter").font(.headline)
            }

            Section {
                if filter.log.isEmpty {
                    Text("Ingenting er flyttet siden appen startet.")
                        .font(.caption).foregroundColor(Theme.neutralText)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(filter.log) { e in
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(e.subject).lineLimit(1)
                                        Text(MIME.displayName(from: e.from) + " · " + e.reason)
                                            .font(.caption).foregroundColor(Theme.neutralText).lineLimit(2)
                                    }
                                    Spacer()
                                    Button("Ikke spam") { Task { await store.undoSpam([e]) } }
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 180)
                }
            } header: {
                Text("Flyttet av filteret").font(.headline)
            }

            if !filter.blockedSenders.isEmpty {
                Section {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(filter.blockedSenders.sorted(), id: \.self) { a in
                                HStack {
                                    Text(a).lineLimit(1)
                                    Spacer()
                                    Button("Fjern") { filter.unblock(a) }.buttonStyle(.link)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 120)
                } header: {
                    Text("Avsendere du har merket som spam").font(.headline)
                }
            }

            Section {
                Button("Glem alt filteret har lært …") { confirmReset = true }
            }
        }
        .groupedFormIfAvailable()
        .padding(.vertical, 8)
        .alert("Glemme alt spamfilteret har lært?", isPresented: $confirmReset) {
            Button("Glem", role: .destructive) { filter.reset() }
            Button("Avbryt", role: .cancel) {}
        } message: {
            Text("Neste gang appen starter, lærer det på nytt av søppelpost og innboksen din.")
        }
    }

    private var status: String {
        if filter.isTrained {
            return "Har lært av \(filter.spamCount) spam og \(filter.hamCount) vanlige e-poster."
        }
        return "Lærer fortsatt (\(filter.spamCount) spam, \(filter.hamCount) vanlige). Til da flyttes bare tydelig forfalsket e-post og avsendere du har merket."
    }
}
