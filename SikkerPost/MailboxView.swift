import SwiftUI

struct MailboxView: View {
    @EnvironmentObject var store: MailStore
    @State private var confirmSignOut = false

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Text(store.unreadCount > 0 ? "Innboks · \(store.unreadCount)" : "Innboks")
                        .fontWeight(.semibold)
                        .foregroundColor(Theme.accentText)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.accentSoft))
                    Spacer()
                    if store.isLoading && !store.messages.isEmpty {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                Divider()

                List(store.filteredMessages, selection: $store.selectedUID) { msg in
                    MessageRow(message: msg, assessment: store.assessment(for: msg)).tag(msg.uid)
                }
                .overlay {
                    if store.isLoading && store.messages.isEmpty {
                        ProgressView("Henter post …")
                    } else if store.messages.isEmpty {
                        Text("Innboksen er tom").foregroundColor(.secondary)
                    } else if store.filteredMessages.isEmpty {
                        Text("Ingen treff").foregroundColor(.secondary)
                    }
                }
            }
            .frame(minWidth: 300, idealWidth: 360, maxWidth: 520)

            Group {
                if store.isLoadingMessage {
                    ProgressView()
                } else if let m = store.currentMessage {
                    MessageDetailView(message: m, assessment: store.assessment(for: m))
                        .id(m.messageID + "\(store.selectedUID ?? 0)")
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.shield")
                            .font(.system(size: 36))
                            .foregroundColor(Theme.accent)
                        Text("Velg en e-post").foregroundColor(.secondary)
                    }
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
        }
        .navigationTitle("SikkerPost")
        .searchable(text: $store.searchText, prompt: "Søk i e-post")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                SecureStatusPill(host: store.account?.imapHost ?? "")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { Task { await store.refresh() } } label: {
                    Label("Hent post", systemImage: "arrow.clockwise")
                }
                .help("Hent ny post")
                .disabled(store.isLoading)
                Button { store.reply() } label: {
                    Label("Svar", systemImage: "arrowshape.turn.up.left")
                }
                .help("Svar")
                .disabled(store.currentMessage == nil)
                Button { Task { await store.moveCurrentToJunk() } } label: {
                    Label("Søppelpost", systemImage: "xmark.bin")
                }
                .help("Flytt til søppelpost")
                .disabled(store.currentMessage == nil)
                Button { store.compose() } label: {
                    Label("Ny e-post", systemImage: "square.and.pencil")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                Menu {
                    Text(store.account?.email ?? "")
                    Button("Logg ut og slett passord", role: .destructive) { confirmSignOut = true }
                } label: {
                    Label("Konto", systemImage: "person.crop.circle")
                }
            }
        }
        .onChange(of: store.selectedUID) { uid in
            if let uid { Task { await store.open(uid: uid) } }
        }
        .task { if store.messages.isEmpty { await store.refresh() } }
        .sheet(isPresented: $store.showCompose) { ComposeView() }
        .alert("Noe gikk galt", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } })
        ) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .confirmationDialog("Logge ut?", isPresented: $confirmSignOut) {
            Button("Logg ut", role: .destructive) { store.signOut() }
        } message: {
            Text("Passordet slettes fra nøkkelringen. E-posten din på serveren berøres ikke.")
        }
    }
}

/// «Kryptert forbindelse til Gmail» øverst i vinduet.
struct SecureStatusPill: View {
    let host: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Theme.good).frame(width: 7, height: 7)
            Text("Kryptert forbindelse til \(Self.providerName(host))")
                .font(.caption.weight(.medium))
        }
        .foregroundColor(Theme.accentText)
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(Capsule().fill(Theme.accentSoft))
        .help("All kontakt med e-postserveren er kryptert (TLS). Passordet ligger i nøkkelringen.")
    }

    static func providerName(_ host: String) -> String {
        let h = host.lowercased()
        if h.contains("gmail") || h.contains("google") { return "Gmail" }
        if h.contains("me.com") || h.contains("icloud") { return "iCloud" }
        if h.contains("outlook") || h.contains("office365") { return "Outlook" }
        if h.contains("fastmail") { return "Fastmail" }
        return host.isEmpty ? "serveren" : host
    }
}

struct MessageRow: View {
    let message: MessageSummary
    let assessment: SafetyAssessment

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SenderAvatar(name: MIME.displayName(from: message.from),
                         suspicious: assessment.level == .suspicious)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    if !message.seen {
                        Circle().fill(Theme.accent).frame(width: 7, height: 7)
                    }
                    Text(MIME.displayName(from: message.from))
                        .fontWeight(message.seen ? .regular : .semibold)
                        .lineLimit(1)
                    Spacer()
                    if let d = message.date {
                        Text(Self.format(d)).font(.caption).foregroundColor(.secondary)
                    }
                }
                Text(message.subject)
                    .fontWeight(message.seen ? .regular : .semibold)
                    .lineLimit(1)
                    .foregroundColor(message.seen ? .secondary : .primary)
                TrustTag(assessment: assessment)
            }
        }
        .padding(.vertical, 5)
    }

    static func format(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) {
            return d.formatted(date: .omitted, time: .shortened)
        }
        if Calendar.current.isDateInYesterday(d) { return "I går" }
        return d.formatted(date: .abbreviated, time: .omitted)
    }
}

struct MessageDetailView: View {
    @EnvironmentObject var store: MailStore
    let message: MessageBody
    let assessment: SafetyAssessment
    @State private var plainTextOnly: Bool

    init(message: MessageBody, assessment: SafetyAssessment) {
        self.message = message
        self.assessment = assessment
        // Mistenkelig e-post vises som ren tekst først, så ingenting kan lure deg visuelt.
        _plainTextOnly = State(initialValue: assessment.level == .suspicious)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if assessment.level == .suspicious {
                WarningBanner(assessment: assessment,
                              onJunk: { Task { await store.moveCurrentToJunk() } },
                              onTrust: { store.trustSender(of: message) })
            }

            VStack(alignment: .leading, spacing: 0) {
                header
                Divider()
                content
                Divider()
                footer
            }
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
        }
        .padding(20)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            SenderAvatar(name: MIME.displayName(from: message.from),
                         suspicious: assessment.level == .suspicious, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(message.subject.isEmpty ? "(uten emne)" : message.subject)
                    .font(.title3.bold())
                    .textSelection(.enabled)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(MIME.displayName(from: message.from)).fontWeight(.semibold)
                    Text("<\(MIME.address(from: message.from))>")
                        .foregroundColor(Theme.neutralText)
                        .textSelection(.enabled)
                    Spacer()
                    if let d = message.date {
                        Text(d.formatted(date: .abbreviated, time: .shortened))
                            .foregroundColor(Theme.neutralText)
                    }
                }
                .lineLimit(1)
                Text("Til: \(message.to)" + (message.cc.isEmpty ? "" : "   Kopi: \(message.cc)"))
                    .font(.caption)
                    .foregroundColor(Theme.neutralText)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
        .padding(16)
    }

    @ViewBuilder private var content: some View {
        if let html = message.html, !plainTextOnly {
            SafeHTMLView(html: html)
        } else {
            ScrollView {
                Text(message.plainText ?? HTMLText.strip(message.html ?? ""))
                    .font(.body)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: 640, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
    }

    private var footer: some View {
        let blocked = Safety.blockedRemoteContent(in: message.html)
        return VStack(alignment: .leading, spacing: 8) {
            if !message.attachments.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "paperclip")
                    Text(message.attachments.map(\.filename).joined(separator: ", ")).lineLimit(2)
                }
                .font(.callout)
                .foregroundColor(Theme.neutralText)
                .help("Vedlegg åpnes ikke automatisk. (Lagring av vedlegg kommer i neste versjon.)")
            }
            HStack(spacing: 18) {
                CheckLine(text: "Hentet kryptert", color: Theme.good)
                CheckLine(text: blocked > 0 ? "\(blocked) eksterne bilder blokkert" : "Ingen sporing funnet",
                          color: Theme.good)
                CheckLine(text: assessment.authText,
                          color: assessment.auth == .pass ? Theme.good : (assessment.auth == .fail ? Theme.warn : Theme.muted))
                Spacer()
                if message.html != nil {
                    Toggle("Vis som ren tekst", isOn: $plainTextOnly)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.caption)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Theme.canvas)
    }
}

/// Oransje boks som forklarer hvorfor en e-post ser mistenkelig ut.
struct WarningBanner: View {
    let assessment: SafetyAssessment
    let onJunk: () -> Void
    let onTrust: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Vær forsiktig med denne e-posten", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(assessment.reasons, id: \.self) { reason in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                        Text(reason).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("Ikke klikk på lenker eller oppgi passord før du er sikker. Lenker åpnes aldri uten at du ser hvor de går.")
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            HStack(spacing: 8) {
                Button("Flytt til søppelpost", action: onJunk)
                Button("Jeg stoler på avsenderen", action: onTrust)
                    .buttonStyle(.borderless)
            }
        }
        .foregroundColor(Theme.warnText)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.warnSoft))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.warnBorder))
    }
}
