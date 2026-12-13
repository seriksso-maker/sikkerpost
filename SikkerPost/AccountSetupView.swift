import SwiftUI

struct AccountSetupView: View {
    @EnvironmentObject var store: MailStore
    /// true når skjemaet åpnes for å legge til en konto nummer to (eller flere).
    var inSheet = false
    /// Når skjemaet vises fra Innstillinger: lukker arket der.
    var onDone: (() -> Void)? = nil

    @State private var provider = Provider.all[0]
    @State private var name = ""
    @State private var email = ""
    @State private var username = ""
    @State private var password = ""
    @State private var imapHost = Provider.all[0].imapHost
    @State private var smtpHost = Provider.all[0].smtpHost
    @State private var smtpPort = Provider.all[0].smtpPort
    @State private var busy = false
    @State private var error: String?
    @State private var lastGuess = ""
    @State private var lastGuessSMTP = ""

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Image(systemName: inSheet ? "person.crop.circle.badge.plus" : "checkmark.shield")
                    .font(.system(size: 44)).foregroundColor(Theme.accent)
                Text(inSheet ? "Legg til konto" : "MailPulse").font(.largeTitle.bold())
                HStack(spacing: 16) {
                    CheckLine(text: "Kryptert tilkobling", color: Theme.good)
                    CheckLine(text: "Passord i nøkkelringen", color: Theme.good)
                    CheckLine(text: "Ingen sporing", color: Theme.good)
                }
                .padding(.top, 4)
            }
            .padding(.top, 28).padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    field("Leverandør") {
                        Picker("", selection: $provider) {
                            ForEach(Provider.all) { Text($0.name).tag($0) }
                        }
                        .labelsHidden()
                        .onChange(of: provider) { p in
                            imapHost = p.imapHost
                            smtpHost = p.smtpHost
                            smtpPort = p.smtpPort
                            guessServers()
                        }
                    }
                    Text(provider.note).font(.callout).foregroundColor(Theme.neutralText)
                        .fixedSize(horizontal: false, vertical: true)

                    if provider.id == "gmail" {
                        GoogleSignInSection(name: name, email: email, error: $error, busy: $busy)
                    }

                    field("Navn") { TextField("Vises for mottakere", text: $name) }
                    field("E-postadresse") {
                        TextField("navn@eksempel.no", text: $email)
                            .onChange(of: email) { _ in guessServers() }
                    }
                    field("Brukernavn") { TextField("Vanligvis e-postadressen", text: $username) }
                    field(provider.id == "custom" || provider.id == "domeneshop" ? "Passord" : "App-passord") {
                        SecureField("", text: $password)
                    }

                    Text("Servere").font(.headline).padding(.top, 6)
                    Text("Finn serverne hos e-postleverandøren din, ofte under «IMAP» eller «e-postprogram». Bare krypterte tilkoblinger er tillatt.")
                        .font(.callout).foregroundColor(Theme.neutralText)
                        .fixedSize(horizontal: false, vertical: true)
                    field("Innkommende (IMAP)") {
                        HStack {
                            TextField("imap.eksempel.no", text: $imapHost)
                            Text("port 993 (SSL)").font(.caption).foregroundColor(Theme.neutralText).fixedSize()
                        }
                    }
                    field("Utgående (SMTP)") { TextField("smtp.eksempel.no", text: $smtpHost) }
                    field("SMTP-port") {
                        Picker("", selection: $smtpPort) {
                            Text("465 (SSL/TLS)").tag(465)
                            Text("587 (STARTTLS)").tag(587)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }

                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundColor(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }

                    HStack {
                        if inSheet {
                            Button("Avbryt") { if let onDone { onDone() } else { store.showAddAccount = false } }
                                .keyboardShortcut(.cancelAction)
                                .disabled(busy)
                        }
                        Spacer()
                        if busy { ProgressView().controlSize(.small) }
                        Button("Koble til") { Task { await connect() } }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                            .disabled(busy || email.isEmpty || password.isEmpty || imapHost.isEmpty || smtpHost.isEmpty)
                    }
                    .padding(.top, 6)
                    Text("MailPulse tester både innkommende og utgående server før kontoen lagres.")
                        .font(.caption).foregroundColor(Theme.neutralText)
                }
                .textFieldStyle(.roundedBorder)
                .padding(24)
            }
            .frame(maxWidth: 560)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func field<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).frame(width: 140, alignment: .leading).foregroundColor(Theme.neutralText)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 13))
    }

    /// «Annen»: foreslår imap./smtp. + domenet i adressen hvis feltene er tomme eller forrige forslag.
    private func guessServers() {
        guard provider.id == "custom" else { return }
        let domain = email.split(separator: "@").last.map { String($0).lowercased().trimmingCharacters(in: .whitespaces) } ?? ""
        guard domain.contains("."), !domain.contains(" ") else { return }
        if imapHost.isEmpty || imapHost.hasPrefix("imap.") && imapHost != "imap." + domain && lastGuess == imapHost {
            imapHost = "imap." + domain
        }
        if smtpHost.isEmpty || smtpHost.hasPrefix("smtp.") && smtpHost != "smtp." + domain && lastGuessSMTP == smtpHost {
            smtpHost = "smtp." + domain
            smtpPort = 587
        }
        lastGuess = imapHost
        lastGuessSMTP = smtpHost
    }

    private func connect() async {
        busy = true
        error = nil
        defer { busy = false }
        let trimmedEmail = email.trimmingCharacters(in: .whitespaces)
        guard SMTPClient.isSafeAddress(trimmedEmail) else {
            error = "Skriv inn en gyldig e-postadresse."
            return
        }
        let user = username.trimmingCharacters(in: .whitespaces)
        let account = Account(
            email: trimmedEmail,
            displayName: name.trimmingCharacters(in: .whitespaces),
            username: user.isEmpty ? trimmedEmail : user,
            imapHost: imapHost.trimmingCharacters(in: .whitespaces),
            imapPort: 993,
            smtpHost: smtpHost.trimmingCharacters(in: .whitespaces),
            smtpPort: smtpPort)
        // Google viser app-passord med mellomrom ("abcd efgh ijkl mnop"); de skal bort.
        let pw = provider.id == "gmail" ? password.replacingOccurrences(of: " ", with: "") : password
        do {
            try await store.addAccount(account, password: pw)
            password = ""
        } catch {
            self.error = error.localizedDescription
        }
    }
}

extension View {
    /// Gruppert skjema på macOS 13+, vanlig skjema med luft rundt på eldre versjoner.
    @ViewBuilder func groupedFormIfAvailable() -> some View {
        if #available(macOS 13.0, *) {
            self.formStyle(.grouped)
        } else {
            self.padding(24)
        }
    }
}
