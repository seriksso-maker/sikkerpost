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

            Form {
                Picker("Leverandør", selection: $provider) {
                    ForEach(Provider.all) { Text($0.name).tag($0) }
                }
                .onChange(of: provider) { p in
                    imapHost = p.imapHost
                    smtpHost = p.smtpHost
                    smtpPort = p.smtpPort
                }
                Text(provider.note).font(.callout).foregroundStyle(.secondary)

                if provider.id == "gmail" {
                    GoogleSignInSection(name: name, email: email, error: $error, busy: $busy)
                }

                TextField("Navn (vises for mottakere)", text: $name)
                TextField("E-postadresse", text: $email)
                TextField("Brukernavn (vanligvis e-postadressen)", text: $username, prompt: Text(email))
                SecureField("App-passord", text: $password)

                if provider.id == "custom" || provider.id == "outlook" {
                    Section("Servere") {
                        Text("Finn serverne hos e-postleverandøren din, ofte under «IMAP» eller «e-postprogram». Bare krypterte tilkoblinger (SSL/TLS) er tillatt.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        TextField("IMAP-server (port 993, SSL)", text: $imapHost)
                        TextField("SMTP-server", text: $smtpHost)
                        Picker("SMTP-port", selection: $smtpPort) {
                            Text("465 (TLS)").tag(465)
                            Text("587 (STARTTLS)").tag(587)
                        }
                    }
                }

                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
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
            }
            .groupedFormIfAvailable()
            .frame(maxWidth: 520)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
