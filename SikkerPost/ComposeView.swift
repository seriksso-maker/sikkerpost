import SwiftUI
import UniformTypeIdentifiers

/// Skrive ny e-post: Send-knapp øverst, felt for mottakere og emne, og selve teksten under.
struct ComposeView: View {
    @EnvironmentObject var store: MailStore
    @State private var sending = false
    @State private var error: String?

    private var canSend: Bool {
        !sending && !store.draft.to.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { Task { await send() } } label: {
                    Label("Send", systemImage: "paperplane.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 5).fill(canSend ? Theme.accent : Theme.muted))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
                .help("Send (⌘↩)")

                Button { store.draft.attachments += OutgoingAttachment.pick() } label: {
                    Label("Legg ved", systemImage: "paperclip")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.neutralText)
                }
                .buttonStyle(.plain)
                .help("Legg ved filer (eller dra filer inn i vinduet)")

                if sending { ProgressView().controlSize(.small) }
                Spacer()
                CheckLine(text: "Sendes kryptert", color: Theme.good)
                Button("Forkast") { store.showCompose = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.ribbon)
            Divider()

            if store.accounts.count > 1 {
                FieldRow(label: "Fra") {
                    Picker("", selection: Binding(
                        get: { store.draft.fromEmail ?? store.account?.email ?? "" },
                        set: { store.draft.fromEmail = $0 })) {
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
                TextField("", text: $store.draft.to, prompt: Text("navn@eksempel.no, …"))
            }
            FieldRow(label: "Kopi") {
                TextField("", text: $store.draft.cc)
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

            TextEditor(text: $store.draft.body)
                .font(.system(size: 13.5))
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(minHeight: 280)
        }
        .background(Theme.canvas)
        .frame(minWidth: 640, minHeight: 480)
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

    private func send() async {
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
            HStack(spacing: 10) {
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
