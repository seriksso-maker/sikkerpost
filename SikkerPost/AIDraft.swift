import SwiftUI

// «AI-utkast til svar» under en åpen e-post: et ferdig svarforslag du kan rette i,
// og så sende, lagre som utkast, kopiere eller lage på nytt.
// Lages på Mac-en med en gang (enkelt forslag). «Lag på nytt» bruker Apple Intelligence
// eller Claude hvis det er valgt i AI-assistenten (Claude spør først om lov).

enum AIDraftSettings {
    static let key = "aiDraft.v1"
    static let actionsKey = "aiActions.v1"

    static var enabled: Bool { (UserDefaults.standard.object(forKey: key) as? Bool) ?? true }
}

extension MailStore {
    /// Er dette en e-post det er naturlig å svare på? (Ikke nyhetsbrev, varsler eller «ikke svar»-adresser.)
    func likelyNeedsReply(_ m: MessageBody) -> Bool {
        let from = MIME.address(from: m.replyTo.isEmpty ? m.from : m.replyTo).lowercased()
        if from.isEmpty || myAddresses.contains(from) || AddressBook.isNoReply(from) { return false }
        if selectedFolder.kind == .sent || selectedFolder.kind == .drafts || selectedFolder.kind == .junk, !unified { return false }
        guard let s = summary(matching: m) else { return true }
        if s.isBulk { return false }
        let c = category(of: s)
        return c == .important || c == .other || c == .bill
    }
}

struct AIDraftPanel: View {
    @EnvironmentObject var store: MailStore
    let message: MessageBody

    @State private var text = ""
    @State private var variants: [String] = []
    @State private var index = 0
    @State private var generatedAt: Date?
    @State private var byAI = false
    @State private var busy = false
    @State private var sending = false
    @State private var error: String?
    @State private var sent = false
    @State private var hidden = false
    @State private var askConsent = false
    @AppStorage("ai.claudeContentConsent.v1") private var claudeConsent = false
    @AppStorage("aiDraft.expanded.v1") private var expanded = true

    private var engine: AIEngine? { AIPlanner.resolve(AIPlanner.chosenEngine) }
    private var sender: String { message.replyTo.isEmpty ? message.from : message.replyTo }

    var body: some View {
        Group {
            if hidden {
                EmptyView()
            } else if sent {
                Label("Svaret er sendt.", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12.5))
                    .foregroundColor(Theme.good)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
            } else {
                panel
            }
        }
        .onAppear { reset() }
        .onChange(of: message.messageID) { _ in reset() }
        .alert("Sende e-posten til Claude?", isPresented: $askConsent) {
            Button("Send til Claude") { claudeConsent = true; generateWithAI() }
            Button("Avbryt", role: .cancel) {}
        } message: {
            Text("For å lage et svar sendes avsender, emne og teksten i denne ene e-posten til Claude (Anthropic). Du blir ikke spurt igjen.")
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        Image(systemName: "sparkles").font(.system(size: 12))
                        Text("AI-utkast til svar").font(.system(size: 13, weight: .semibold))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? "Legg sammen" : "Vis utkastet")
                if !expanded {
                    Text(firstLine).font(.system(size: 11.5)).foregroundColor(Theme.neutralText).lineLimit(1)
                } else if let generatedAt {
                    Text("· laget \(generatedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 10.5)).foregroundColor(Theme.neutralText)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button { regenerate() } label: {
                    Label("Lag på nytt", systemImage: "arrow.clockwise").font(.system(size: 11.5))
                }
                .buttonStyle(.borderless)
                .disabled(busy)
                .help(engine == nil ? "Vis et annet forslag" : "Lag et nytt svar med \(engine == .claude ? "Claude" : "Apple Intelligence")")
                Button { hidden = true } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundColor(Theme.neutralText)
                }
                .buttonStyle(.borderless)
                .help("Skjul utkastet for denne e-posten")
            }
            .foregroundColor(Theme.accent)

            if expanded { editor }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.accent.opacity(0.45)))
    }

    private var firstLine: String {
        let lines: [String] = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.first { !$0.isEmpty && !$0.hasSuffix("!") && !$0.hasSuffix(",") } ?? ""
    }

    @ViewBuilder private var editor: some View {
            TextEditor(text: $text)
                .font(.system(size: 13))
                .frame(minHeight: 80, idealHeight: 120, maxHeight: 150)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundColor(Theme.warnText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button { send() } label: {
                    Label("Send", systemImage: "paperplane.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(canSend ? Theme.accent : Theme.muted))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help("Send svaret til \(MIME.displayName(from: sender))")
                smallButton("Lagre utkast", icon: "square.and.arrow.down") { saveDraft() }
                smallButton("Rediger", icon: "square.and.pencil") { edit() }
                smallButton("Kopier", icon: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    store.showToast("Kopiert")
                }
                if sending { ProgressView().controlSize(.small) }
                Spacer()
                Text(byAI ? "Laget av AI. Les før du sender." : "Enkelt forslag laget på Mac-en")
                    .font(.system(size: 10.5)).foregroundColor(Theme.neutralText)
                    .lineLimit(1)
            }
    }

    private func smallButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var canSend: Bool {
        !sending && !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Lage forslag

    private func reset() {
        error = nil
        sent = false
        hidden = false
        byAI = false
        index = 0
        let body = message.plainText ?? HTMLText.strip(message.html ?? "")
        variants = LocalReplies.suggestions(for: body, sender: sender)
        text = variants.first ?? ""
        generatedAt = Date()
    }

    private func regenerate() {
        guard let engine else {
            guard !variants.isEmpty else { return }
            index = (index + 1) % variants.count
            text = variants[index]
            generatedAt = Date()
            return
        }
        if engine == .claude && !claudeConsent { askConsent = true; return }
        generateWithAI()
    }

    private func generateWithAI() {
        guard let engine else { return }
        busy = true
        error = nil
        let id = message.messageID
        Task {
            do {
                let result = try await AIPlanner.generate(.reply, for: message, engine: engine)
                if id == message.messageID {
                    text = result
                    byAI = true
                    generatedAt = Date()
                }
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }

    // MARK: Handlinger

    private func send() {
        sending = true
        error = nil
        Task {
            do {
                try await store.sendQuickReply(to: message, text: text)
                Insights.bump(.aiDrafts)
                sent = true
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }

    private func saveDraft() {
        var d = store.makeReply(to: message, all: false)
        d.body = text + d.body
        Task {
            await store.saveDraft(d)
            Insights.bump(.aiDrafts)
            store.showToast("Lagret i Utkast")
        }
    }

    private func edit() {
        store.reply(to: message)
        store.draft.body = text + store.draft.body
        Insights.bump(.aiDrafts)
    }
}
