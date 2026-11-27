import SwiftUI

struct MailboxView: View {
    @EnvironmentObject var store: MailStore
    @State private var confirmSignOut = false

    var body: some View {
        HSplitView {
            List(store.messages, selection: $store.selectedUID) { msg in
                MessageRow(message: msg).tag(msg.uid)
            }
            .overlay {
                if store.isLoading && store.messages.isEmpty {
                    ProgressView("Henter post …")
                } else if store.messages.isEmpty {
                    Text("Innboksen er tom").foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 280, idealWidth: 340, maxWidth: 500)

            Group {
                if store.isLoadingMessage {
                    ProgressView()
                } else if let m = store.currentMessage {
                    MessageDetailView(message: m)
                } else {
                    Text("Velg en e-post").foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Innboks")
        .toolbar {
            ToolbarItemGroup {
                Button { Task { await store.refresh() } } label: {
                    Label("Hent post", systemImage: "arrow.clockwise")
                }
                .disabled(store.isLoading)
                Button { store.reply() } label: {
                    Label("Svar", systemImage: "arrowshape.turn.up.left")
                }
                .disabled(store.currentMessage == nil)
                Button { store.compose() } label: {
                    Label("Ny e-post", systemImage: "square.and.pencil")
                }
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

struct MessageRow: View {
    let message: MessageSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                if !message.seen {
                    Circle().fill(.tint).frame(width: 7, height: 7)
                }
                Text(MIME.displayName(from: message.from))
                    .fontWeight(message.seen ? .regular : .semibold)
                    .lineLimit(1)
                Spacer()
                if let d = message.date {
                    Text(Self.format(d)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(message.subject).lineLimit(1).foregroundStyle(message.seen ? .secondary : .primary)
        }
        .padding(.vertical, 3)
    }

    static func format(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) {
            return d.formatted(date: .omitted, time: .shortened)
        }
        return d.formatted(date: .abbreviated, time: .omitted)
    }
}

struct MessageDetailView: View {
    let message: MessageBody
    @State private var plainTextOnly = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(message.subject.isEmpty ? "(uten emne)" : message.subject).font(.title2.bold())
                    .textSelection(.enabled)
                HeaderLine(label: "Fra", value: message.from)
                HeaderLine(label: "Til", value: message.to)
                if !message.cc.isEmpty { HeaderLine(label: "Kopi", value: message.cc) }
                if let d = message.date {
                    HeaderLine(label: "Dato", value: d.formatted(date: .long, time: .shortened))
                }
                if !message.attachments.isEmpty {
                    HStack {
                        Image(systemName: "paperclip")
                        Text(message.attachments.map(\.filename).joined(separator: ", "))
                            .lineLimit(2)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    .help("Vedlegg åpnes ikke automatisk. (Lagring av vedlegg kommer i neste versjon.)")
                }
                if message.html != nil {
                    HStack {
                        Label("Eksterne bilder og sporing er blokkert", systemImage: "eye.slash")
                            .font(.caption).foregroundStyle(.green)
                        Spacer()
                        Toggle("Vis som ren tekst", isOn: $plainTextOnly).toggleStyle(.switch).controlSize(.small)
                    }
                }
            }
            .padding()
            Divider()

            if let html = message.html, !plainTextOnly {
                SafeHTMLView(html: html)
            } else {
                ScrollView {
                    Text(message.plainText ?? HTMLText.strip(message.html ?? ""))
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
            }
        }
    }
}

private struct HeaderLine: View {
    let label: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label + ":").foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
            Text(value).textSelection(.enabled).lineLimit(2)
        }
        .font(.callout)
    }
}
