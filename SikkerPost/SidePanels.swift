import SwiftUI

// MARK: - Søk på serveren og hurtigsvar

extension MailStore {
    /// Søker på serveren i mappen som vises, også i e-post som ikke er lastet inn ennå.
    /// Lista viser bare treffene til du trykker «Vis alle».
    func serverSearch(_ text: String, key: String = "TEXT", label: String? = nil) async {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        let folder = selectedFolder
        var found: [UInt32] = []
        let ok = await withClient { client in
            found = try await client.searchUIDs(folder.path, terms: [IMAPClient.SearchTerm(key: key, value: q)])
        }
        guard ok, folder == selectedFolder else { return }
        searchText = ""
        unreadOnly = false
        selectedUID = nil
        currentMessage = nil
        aiFilter = AIFilter(folder: folder.path, uids: Set(found), label: label ?? "Søk: \(q)")
        if found.isEmpty {
            messages = []
        } else {
            await refresh()
        }
    }

    /// Sender et kort svar rett fra lesefeltet, uten å åpne skrivevinduet.
    func sendQuickReply(to m: MessageBody, text: String, attachments: [OutgoingAttachment] = []) async throws {
        var d = makeReply(to: m, all: false)
        d.body = text + d.body
        d.attachments = attachments
        try await queueSend(d)
    }
}

// MARK: - Svarfelt under e-posten

struct QuickReplyBox: View {
    @EnvironmentObject var store: MailStore
    let message: MessageBody

    @State private var open = false
    @State private var text = ""
    @State private var sending = false
    @State private var error: String?
    @State private var sent = false
    @State private var files: [OutgoingAttachment] = []

    private var name: String { MIME.displayName(from: message.replyTo.isEmpty ? message.from : message.replyTo) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if open {
                HStack(spacing: 6) {
                    Text("Til:").foregroundColor(Theme.neutralText)
                    Text(name).fontWeight(.semibold).lineLimit(1)
                    Spacer()
                    Button {
                        store.reply(to: message)
                        store.draft.body = text + store.draft.body
                        store.draft.attachments = files
                        text = ""
                        files = []
                        open = false
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .foregroundColor(Theme.neutralText)
                    }
                    .buttonStyle(.plain)
                    .help("Åpne i stort skrivevindu (med kopi, emne og mer)")
                }
                .font(.system(size: 13))
                Divider()
                TextEditor(text: $text)
                    .font(.system(size: 13.5))
                    .frame(height: 110)
                if !files.isEmpty {
                    AttachmentChips(files: $files)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.warnText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Button { send() } label: {
                        Label("Send", systemImage: "paperplane.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 5)
                                .fill(canSend ? Theme.accent : Theme.muted))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Send (⌘↩)")
                    Button { files += OutgoingAttachment.pick() } label: {
                        Image(systemName: "paperclip").foregroundColor(Theme.neutralText)
                    }
                    .buttonStyle(.plain)
                    .help("Legg ved filer")
                    TemplateMenu(recipient: message.replyTo.isEmpty ? message.from : message.replyTo,
                                 currentText: text) { t in
                        text = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? t : text + "\n" + t
                    }
                    if sending { ProgressView().controlSize(.small) }
                    Spacer()
                    CheckLine(text: "Sendes kryptert", color: Theme.good)
                    Button {
                        text = ""
                        files = []
                        error = nil
                        open = false
                    } label: {
                        Image(systemName: "trash").foregroundColor(Theme.neutralText)
                    }
                    .buttonStyle(.plain)
                    .help("Forkast svaret")
                }
            } else {
                if !sent {
                    QuickReplyChips(recipient: message.replyTo.isEmpty ? message.from : message.replyTo) { t in
                        text = t
                        open = true
                    }
                }
                Button { open = true; sent = false } label: {
                    HStack(spacing: 8) {
                        Image(systemName: sent ? "checkmark.circle.fill" : "arrowshape.turn.up.left")
                            .foregroundColor(sent ? Theme.good : Theme.neutralText)
                        Text(sent ? "Svaret er sendt. Klikk for å skrive et nytt." : "Svar til \(name) …")
                            .foregroundColor(Theme.neutralText)
                            .lineLimit(1)
                        Spacer()
                    }
                    .font(.system(size: 13))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, open ? 12 : 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(open ? Theme.accent.opacity(0.6) : Theme.line))
    }

    private var canSend: Bool {
        !sending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        sending = true
        error = nil
        Task {
            do {
                try await store.sendQuickReply(to: message, text: text, attachments: files)
                text = ""
                files = []
                open = false
                sent = true
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }
}

// MARK: - Kontaktpanel til høyre

struct ContactPanel: View {
    @EnvironmentObject var store: MailStore
    let message: MessageBody

    private var name: String { MIME.displayName(from: message.from) }
    private var address: String { MIME.address(from: message.from).lowercased() }

    private var earlier: [MessageSummary] {
        store.messages.filter {
            $0.uid != store.selectedUID && MIME.address(from: $0.from).lowercased() == address
        }
    }

    var body: some View {
        let assessment = store.assessment(for: message)
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 6) {
                    SenderAvatar(name: name, suspicious: assessment.level == .suspicious, size: 64)
                    Text(name)
                        .font(.system(size: 16, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(address)
                        .font(.system(size: 12.5))
                        .foregroundColor(Theme.accent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                .padding(.top, 16)

                HStack(spacing: 8) {
                    SmallPanelButton(title: "Skriv", icon: "square.and.pencil") {
                        store.compose()
                        store.draft.to = address
                    }
                    .help("Ny e-post til \(address)")
                    SmallPanelButton(title: "Alle fra", icon: "magnifyingglass") {
                        Task { await store.serverSearch(address, key: "FROM", label: "Fra \(name)") }
                    }
                    .help("Vis alle e-poster fra \(address) i denne mappen")
                }

                panelCard {
                    Text("Sikkerhet")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Theme.neutralText)
                    infoLine(icon: assessment.level == .suspicious ? "exclamationmark.triangle.fill" : "checkmark.seal.fill",
                             text: assessment.label,
                             color: assessment.level == .suspicious ? Theme.warn
                                : (assessment.level == .unknown ? Theme.neutralText : Theme.good))
                    infoLine(icon: assessment.auth == .pass ? "lock.fill" : "lock.open",
                             text: assessment.authText,
                             color: assessment.auth == .pass ? Theme.good
                                : (assessment.auth == .fail ? Theme.warn : Theme.neutralText))
                    if store.trustedSenders.contains(address) {
                        infoLine(icon: "hand.thumbsup.fill", text: "Du har godkjent avsenderen", color: Theme.good)
                    } else if store.knownSenders.contains(address) {
                        infoLine(icon: "arrow.uturn.right", text: "Du har sendt e-post hit før", color: Theme.good)
                    } else if assessment.level != .suspicious {
                        Button("Stol på avsenderen") { store.trustSender(of: message) }
                            .buttonStyle(.link)
                            .font(.system(size: 12))
                    }
                }

                if !earlier.isEmpty {
                    panelCard {
                        Text("Tidligere e-poster")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(Theme.neutralText)
                        ForEach(earlier.prefix(6)) { m in
                            Button { store.selectedUID = m.uid } label: {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(m.subject.isEmpty ? "(uten emne)" : m.subject)
                                        .foregroundColor(Theme.accent)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    if let d = m.date {
                                        Text(MessageRow.format(d))
                                            .foregroundColor(Theme.neutralText)
                                            .fixedSize()
                                    }
                                }
                                .font(.system(size: 12.5))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                        if earlier.count > 6 {
                            Button("Vis alle (\(earlier.count))") {
                                Task { await store.serverSearch(address, key: "FROM", label: "Fra \(name)") }
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 12))
                        }
                    }
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.pane)
    }

    private func infoLine(icon: String, text: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon).font(.system(size: 11)).foregroundColor(color).frame(width: 14)
            Text(text).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func panelCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) { content() }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
    }
}

private struct SmallPanelButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Theme.accent)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(Theme.accentSoft))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Vedlegg som skal sendes

/// Små «brikker» med filnavn og størrelse, og et kryss for å fjerne vedlegget.
struct AttachmentChips: View {
    @Binding var files: [OutgoingAttachment]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(files) { f in
                    HStack(spacing: 5) {
                        Image(systemName: "doc").foregroundColor(Theme.accent)
                        Text(f.filename).lineLimit(1)
                        Text(OutgoingAttachment.sizeText(f.data.count)).foregroundColor(Theme.neutralText)
                        Button { files.removeAll { $0.id == f.id } } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(Theme.muted)
                        }
                        .buttonStyle(.plain)
                        .help("Fjern vedlegget")
                    }
                    .font(.system(size: 12))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.accentSoft))
                }
            }
        }
    }
}
