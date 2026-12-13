import SwiftUI

/// Innstillinger → Kontoer: se, legge til, endre navn på og fjerne e-postkontoer.
struct AccountsSettings: View {
    @EnvironmentObject var store: MailStore
    @State private var selected: String?
    @State private var confirmRemove: String?
    @State private var adding = false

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
                }
                .frame(width: 220, height: 280)
                HStack {
                    Button { adding = true } label: { Image(systemName: "plus") }
                        .help("Legg til konto")
                    Button { confirmRemove = selected } label: { Image(systemName: "minus") }
                        .disabled(selected == nil)
                        .help("Fjern kontoen")
                    Spacer()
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

    var body: some View {
        Form {
            TextField("Navn (vises for mottakere)", text: $name)
                .onSubmit { store.setDisplayName(name, for: account.email) }
            LabeledRow("E-post", account.email)
            LabeledRow("Innlogging", account.usesGoogle ? "Logg inn med Google" : "Passord / app-passord")
            LabeledRow("Innkommende (IMAP)", "\(account.imapHost):\(account.imapPort)")
            LabeledRow("Utgående (SMTP)", "\(account.smtpHost):\(account.smtpPort)")
            HStack {
                Button("Lagre navn") { store.setDisplayName(name, for: account.email) }
                    .disabled(name == account.displayName)
                Spacer()
                Button("Fjern kontoen …", role: .destructive, action: onRemove)
            }
            Text("Signaturen endrer du under fanen Signatur. Vil du endre passord eller server, fjern kontoen og legg den til på nytt.")
                .font(.caption).foregroundColor(Theme.neutralText).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { name = account.displayName }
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
