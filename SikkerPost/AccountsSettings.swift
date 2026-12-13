import SwiftUI

/// Innstillinger → Kontoer: se, legge til, endre navn på og fjerne e-postkontoer.
struct AccountsSettings: View {
    @EnvironmentObject var store: MailStore
    @State private var selected: String?
    @State private var confirmRemove: String?
    @State private var adding = false

    private var selectedIndex: Int? { store.accounts.firstIndex { $0.email == selected } }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 6) {
                List(selection: $selected) {
                    ForEach(store.accounts, id: \.email) { a in
                        HStack(spacing: 8) {
                            SenderAvatar(name: a.label, size: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(a.label).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                Text(a.email).font(.system(size: 11)).foregroundColor(Theme.neutralText).lineLimit(1)
                            }
                        }
                        .tag(a.email)
                    }
                    .onMove { store.moveAccounts(fromOffsets: $0, toOffset: $1) }
                }
                .frame(width: 200, height: 362)
                Text("Dra kontoene for å endre rekkefølgen.")
                    .font(.system(size: 10.5)).foregroundColor(Theme.muted)
                    .frame(width: 200, alignment: .leading)
                HStack {
                    Button { adding = true } label: { Image(systemName: "plus") }
                        .help("Legg til konto")
                    Button { confirmRemove = selected } label: { Image(systemName: "minus") }
                        .disabled(selected == nil)
                        .help("Fjern kontoen")
                    Spacer()
                    Button { if let e = selected { store.moveAccount(email: e, by: -1) } } label: { Image(systemName: "chevron.up") }
                        .disabled(selectedIndex == nil || selectedIndex == 0)
                        .help("Flytt kontoen opp")
                    Button { if let e = selected { store.moveAccount(email: e, by: 1) } } label: { Image(systemName: "chevron.down") }
                        .disabled(selectedIndex == nil || selectedIndex == store.accounts.count - 1)
                        .help("Flytt kontoen ned")
                }
                .buttonStyle(.borderless)
            }
            if let email = selected, let a = store.accounts.first(where: { $0.email == email }) {
                AccountDetail(account: a, onRemove: { confirmRemove = email })
                    .id(email)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(store.accounts.isEmpty ? "Du har ingen kontoer ennå." : "Velg en konto for å se eller endre den.")
                        .font(.callout).foregroundColor(Theme.neutralText)
                    Button("Legg til konto …") { adding = true }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .frame(height: 500)
        .onAppear { if selected == nil { selected = store.account?.email ?? store.accounts.first?.email } }
        .sheet(isPresented: $adding) {
            AccountSetupView(inSheet: true, onDone: { adding = false })
                .environmentObject(store)
                .frame(width: 560, height: 620)
        }
        .onChange(of: store.accounts.count) { _ in
            adding = false
            if let s = selected, !store.accounts.contains(where: { $0.email == s }) { selected = store.accounts.first?.email }
        }
        .confirmationDialog("Fjerne \(confirmRemove ?? "kontoen") fra MailPulse?",
                            isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } })) {
            Button("Fjern kontoen", role: .destructive) {
                if let e = confirmRemove { store.removeAccount(email: e) }
                confirmRemove = nil
            }
            Button("Avbryt", role: .cancel) { confirmRemove = nil }
        } message: {
            Text("Passordet eller Google-innloggingen slettes fra nøkkelringen. E-posten på serveren berøres ikke, og du kan legge til kontoen igjen senere.")
        }
    }
}

private struct AccountDetail: View {
    @EnvironmentObject var store: MailStore
    let account: Account
    let onRemove: () -> Void

    @State private var name = ""
    @State private var email = ""
    @State private var username = ""
    @State private var password = ""
    @State private var imapHost = ""
    @State private var smtpHost = ""
    @State private var smtpPort = 465
    @State private var busy = false
    @State private var status: String?
    @State private var error: String?

    private var edited: Account {
        var a = account
        a.displayName = name.trimmingCharacters(in: .whitespaces)
        a.email = email.trimmingCharacters(in: .whitespaces)
        let u = username.trimmingCharacters(in: .whitespaces)
        a.username = u.isEmpty ? a.email : u
        a.imapHost = imapHost.trimmingCharacters(in: .whitespaces)
        a.smtpHost = smtpHost.trimmingCharacters(in: .whitespaces)
        a.smtpPort = smtpPort
        return a
    }

    private var hasChanges: Bool { edited != account || !password.isEmpty }
    private var onlyName: Bool {
        var a = edited
        a.displayName = account.displayName
        return a == account && password.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                group("Konto") {
                    row("Navn") { TextField("Vises for mottakere", text: $name) }
                    row("E-postadresse") { TextField("", text: $email).disabled(account.usesGoogle) }
                    if !account.usesGoogle {
                        row("Brukernavn") { TextField("Vanligvis e-postadressen", text: $username) }
                        row("Passord") { SecureField("La stå tomt for å beholde det lagrede", text: $password) }
                    } else {
                        row("Innlogging") {
                            HStack {
                                Text("Logg inn med Google").foregroundColor(Theme.neutralText)
                                Spacer()
                                Button("Logg inn på nytt") { Task { await reGoogle() } }.disabled(busy)
                            }
                        }
                    }
                }
                group("Innkommende e-post (IMAP)") {
                    row("Server") { TextField("imap.eksempel.no", text: $imapHost).disabled(account.usesGoogle) }
                    row("Port") { Text("993 (SSL/TLS, kryptert)").foregroundColor(Theme.neutralText) }
                }
                group("Utgående e-post (SMTP)") {
                    row("Server") { TextField("smtp.eksempel.no", text: $smtpHost).disabled(account.usesGoogle) }
                    row("Port") {
                        Picker("", selection: $smtpPort) {
                            Text("465 (SSL/TLS)").tag(465)
                            Text("587 (STARTTLS)").tag(587)
                        }
                        .labelsHidden()
                        .fixedSize()
                        .disabled(account.usesGoogle)
                    }
                }

                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(Theme.warnText).font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if let status {
                    Label(status, systemImage: "checkmark.circle.fill")
                        .foregroundColor(Theme.good).font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button("Test tilkobling") { Task { await test() } }
                        .disabled(busy)
                    if busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Angre endringer") { load() }
                        .disabled(!hasChanges || busy)
                    Button("Lagre") { Task { await save() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!hasChanges || busy)
                }
                Divider()
                HStack {
                    Text("Signaturen endrer du under fanen Signatur.")
                        .font(.caption).foregroundColor(Theme.neutralText)
                    Spacer()
                    Button("Fjern kontoen …", role: .destructive, action: onRemove)
                        .fixedSize()
                }
            }
            .padding(.trailing, 4)
        }
        .frame(maxWidth: .infinity)
        .onAppear(perform: load)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.neutralText)
            VStack(alignment: .leading, spacing: 8) { content() }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).frame(width: 100, alignment: .leading).foregroundColor(Theme.neutralText)
            content().textFieldStyle(.roundedBorder).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12.5))
    }

    private func load() {
        name = account.displayName
        email = account.email
        username = account.username == account.email ? "" : account.username
        password = ""
        imapHost = account.imapHost
        smtpHost = account.smtpHost
        smtpPort = account.smtpPort
        error = nil
        status = nil
    }

    private func test() async {
        busy = true; error = nil; status = nil
        defer { busy = false }
        do {
            let pw = password.isEmpty ? try Keychain.password(for: account.email) : password
            try await store.testAccount(edited, password: pw)
            status = "Tilkoblingen virker, både for innkommende og utgående e-post."
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        let a = edited
        guard SMTPClient.isSafeAddress(a.email) else { error = "Skriv inn en gyldig e-postadresse."; return }
        guard !a.imapHost.isEmpty, !a.smtpHost.isEmpty else { error = "Fyll inn begge serverne."; return }
        if onlyName {
            store.setDisplayName(a.displayName, for: account.email)
            status = "Lagret."
            return
        }
        busy = true; error = nil; status = nil
        defer { busy = false }
        do {
            try await store.updateAccount(old: account, new: a,
                                          password: password.isEmpty ? nil : cleanedPassword)
            password = ""
            status = "Lagret. Tilkoblingen ble testet og virker."
        } catch {
            self.error = "Ble ikke lagret: " + error.localizedDescription
        }
    }

    /// Google viser app-passord med mellomrom («abcd efgh ijkl mnop»); de skal bort.
    private var cleanedPassword: String {
        a_isGmail ? password.replacingOccurrences(of: " ", with: "") : password
    }
    private var a_isGmail: Bool { imapHost.lowercased().contains("gmail") }

    private func reGoogle() async {
        busy = true; error = nil; status = nil
        defer { busy = false }
        do {
            try await store.addGoogleAccount(displayName: name, hint: account.email)
            status = "Du er logget inn med Google på nytt."
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct LabeledRow: View {
    let label: String
    let value: String
    init(_ label: String, _ value: String) { self.label = label; self.value = value }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundColor(Theme.neutralText).frame(width: 130, alignment: .leading)
            Text(value).textSelection(.enabled).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12.5))
    }
}
