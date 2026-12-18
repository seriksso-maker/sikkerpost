import SwiftUI
import UniformTypeIdentifiers

/// Skrive ny e-post: Send-knapp øverst, felt for mottakere og emne, og selve teksten under.
struct ComposeView: View {
    @EnvironmentObject var store: MailStore
    /// Følger utkastet (det ligger utenfor MailStore, se DraftModel).
    @ObservedObject private var draftModel = DraftModel.shared
    @State private var sending = false
    @State private var error: String?
    @State private var autosave: Task<Void, Never>?
    @State private var confirmDiscard = false
    @State private var pickTime = false
    @State private var showQuote = false
    @StateObject private var richText = RichTextController()

    private var canSend: Bool {
        !sending && !store.draft.to.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { Task { await send() } } label: {
                    Label("Send", systemImage: "paperplane.fill")
                        .lineLimit(1)
                        .fixedSize()
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 5).fill(canSend ? Theme.accent : Theme.muted))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
                .help("Send (⌘↩). Du har noen sekunder på å angre.")

                SendLaterMenu(onPick: { date in Task { await schedule(date) } },
                              onCustom: { pickTime = true })
                    .disabled(!canSend)

                Button { store.draft.attachments += OutgoingAttachment.pick() } label: {
                    Label("Legg ved", systemImage: "paperclip")
                        .lineLimit(1)
                        .fixedSize()
                        .font(.system(size: 13))
                        .foregroundColor(Theme.neutralText)
                }
                .buttonStyle(.plain)
                .help("Legg ved filer (eller dra filer inn i vinduet)")

                TemplateMenu(recipient: store.draft.to, currentText: store.draft.body) { text in
                    richText.insertText(text)
                }

                SMIMEToggles()

                if sending { ProgressView().controlSize(.small) }
                Spacer()
                if let status = store.draftStatus {
                    Text(status)
                        .layoutPriority(-1)
                        .font(.system(size: 11.5))
                        .foregroundColor(Theme.neutralText)
                        .lineLimit(1)
                        .help(status)
                }
                CheckLine(text: "Sendes kryptert", color: Theme.good)
                    .fixedSize()
                Button("Forkast") { discard() }
                    .fixedSize()
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.ribbon)
            Divider()

            if store.accounts.count > 1 {
                FieldRow(label: "Fra") {
                    Picker("", selection: Binding(
                        get: { store.draft.fromEmail ?? store.account?.email ?? "" },
                        set: { new in
                            let old = store.draft.fromEmail ?? store.account?.email
                            store.draft.fromEmail = new
                            store.swapSignature(from: old, to: new)
                        })) {
                        ForEach(store.accounts, id: \.email) { a in
                            Text(a.email).tag(a.email)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help("Kontoen e-posten sendes fra. Svar sendes fra kontoen e-posten kom til.")
                }
            }
            FieldRow(label: "Til") {
                RecipientField(text: $store.draft.to, placeholder: "Skriv navn eller adresse …")
            }
            FieldRow(label: "Kopi") {
                RecipientField(text: $store.draft.cc)
            }
            FieldRow(label: "Emne") {
                TextField("", text: $store.draft.subject, prompt: Text("Legg til et emne"))
            }

            if !store.draft.attachments.isEmpty {
                AttachmentChips(files: $store.draft.attachments)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                Divider()
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.system(size: 12.5))
                    .foregroundColor(Theme.warnText)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warnSoft)
            }

            FormatBar(controller: richText)
            Divider()
            RichTextEditor(text: $store.draft.rich, controller: richText)
                .frame(minHeight: 220)

            if let quote = store.draft.quoteHTML {
                QuotedSection(html: quote, expanded: $showQuote) {
                    store.draft.quoteHTML = nil
                    store.draft.quoteText = nil
                }
            }
        }
        .background(Theme.canvas)
        .frame(minWidth: 560, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        .onReceive(NotificationCenter.default.publisher(for: ComposeWindow.requestClose)) { _ in discard() }
        .onChange(of: store.draft.subject) { ComposeWindow.setTitle($0) }
        .onChange(of: store.draft) { d in scheduleAutosave(d) }
        .onDisappear { autosave?.cancel() }
        .confirmationDialog("Vil du ta vare på utkastet?", isPresented: $confirmDiscard) {
            Button("Lagre i Utkast") {
                autosave?.cancel()
                let d = store.draft
                Task { await store.saveDraft(d) }
                store.showCompose = false
            }
            Button("Slett utkastet", role: .destructive) {
                autosave?.cancel()
                let id = store.draft.id
                Task { await store.deleteServerDraft(id) }
                store.showCompose = false
            }
            Button("Fortsett å skrive", role: .cancel) {}
        } message: {
            Text("Lagrer du det, ligger det i Utkast-mappen og kan åpnes igjen derfra.")
        }
        .sheet(isPresented: $pickTime) {
            LaterPickerSheet(title: "Send senere", actionTitle: "Planlegg") { date in
                Task { await schedule(date) }
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, let file = try? OutgoingAttachment.from(url: url) else { return }
                    DispatchQueue.main.async { store.draft.attachments.append(file) }
                }
            }
            return true
        }
    }

    /// Lagrer utkastet på serveren når du har tatt en liten pause i skrivingen.
    private func scheduleAutosave(_ d: MailStore.OutgoingDraft) {
        autosave?.cancel()
        guard store.hasContent(d) else { return }
        // Store vedlegg lastes opp sjeldnere.
        let big = d.attachments.reduce(0) { $0 + $1.data.count } > 2_000_000
        autosave = Task {
            try? await Task.sleep(nanoseconds: big ? 30_000_000_000 : 4_000_000_000)
            guard !Task.isCancelled else { return }
            await store.saveDraft(d)
        }
    }

    private func discard() {
        if store.hasContent(store.draft) || store.draftRefs[store.draft.id] != nil {
            confirmDiscard = true
        } else {
            autosave?.cancel()
            store.showCompose = false
        }
    }

    private func schedule(_ date: Date) async {
        autosave?.cancel()
        sending = true
        error = nil
        defer { sending = false }
        do {
            try await store.scheduleSend(store.draft, at: date)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func send() async {
        autosave?.cancel()
        sending = true
        error = nil
        defer { sending = false }
        do {
            try await store.send()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct FieldRow<Field: View>: View {
    let label: String
    @ViewBuilder let field: () -> Field

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Text(label)
                    .font(.system(size: 12.5))
                    .foregroundColor(Theme.neutralText)
                    .frame(width: 44, alignment: .leading)
                field()
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider().padding(.leading, 14)
        }
    }
}

/// Sitatet (eller den videresendte e-posten) under teksten din. Vises trygt, uten bilder fra nettet.
private struct QuotedSection: View {
    let html: String
    @Binding var expanded: Bool
    let onRemove: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Button {
                    expanded.toggle()
                } label: {
                    Label(expanded ? "Skjul original-e-posten" : "Vis original-e-posten",
                          systemImage: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.neutralText)
                }
                .buttonStyle(.plain)
                .help("Original-e-posten sendes med formatering under teksten din")
                Text("sendes med under teksten din")
                    .font(.system(size: 11.5))
                    .foregroundColor(Theme.neutralText.opacity(0.8))
                Spacer()
                Button("Ikke ta med", action: onRemove)
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.neutralText)
                    .help("Send uten original-e-posten")
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            if expanded {
                SafeHTMLView(html: html)
                    .frame(height: 240)
            }
        }
    }
}
