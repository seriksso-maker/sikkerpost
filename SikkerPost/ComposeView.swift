import SwiftUI

struct ComposeView: View {
    @EnvironmentObject var store: MailStore
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Til", text: $store.draft.to, prompt: Text("navn@eksempel.no, …"))
                TextField("Kopi", text: $store.draft.cc)
                TextField("Emne", text: $store.draft.subject)
            }
            .padding([.horizontal, .top])

            TextEditor(text: $store.draft.body)
                .font(.body)
                .padding(8)
                .frame(minHeight: 280)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.red).padding(.horizontal)
            }

            HStack {
                Label("Sendes kryptert til serveren", systemImage: "lock.fill")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if sending { ProgressView().controlSize(.small) }
                Button("Avbryt") { store.showCompose = false }
                    .keyboardShortcut(.cancelAction)
                Button("Send") { Task { await send() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(sending || store.draft.to.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding()
        }
        .frame(minWidth: 600, minHeight: 460)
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
