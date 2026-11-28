import SwiftUI

/// Vinduet der du skriver til AI-assistenten. Viser alltid planen før noe endres.
struct AssistantView: View {
    @EnvironmentObject var store: MailStore
    @Environment(\.dismiss) private var dismiss

    enum Phase {
        case idle
        case thinking
        case preview(reply: String, actions: [PreparedAction])
        case running
        case done(String)
        case failed(String)
    }

    @State private var request = ""
    @State private var phase: Phase = .idle
    @State private var showSettings = false
    @AppStorage("assistantEngine.v1") private var engineRaw = AIEngine.automatic.rawValue
    @State private var apiKey = ""
    @State private var keySaved = AIPlanner.hasClaudeKey

    private var engine: AIEngine { AIEngine(rawValue: engineRaw) ?? .automatic }
    private var activeEngine: AIEngine? { _ = keySaved; return AIPlanner.resolve(engine) }

    private let examples = [
        "Sett alle e-poster i Arkiv som ulest",
        "Merk alle e-poster i innboksen som lest",
        "Flytt alle e-poster fra nyhetsbrev@ i innboksen til Arkiv",
        "Vis uleste e-poster fra Ola"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            inputRow
            content
            Spacer(minLength: 0)
            if showSettings { settings }
            footer
        }
        .padding(20)
        .frame(width: 560)
        .frame(minHeight: 360)
        .background(Theme.canvas)
    }

    // MARK: - Deler

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("AI-assistent").font(.system(size: 17, weight: .semibold))
                Text(engineLine).font(.system(size: 12)).foregroundColor(Theme.neutralText)
            }
            Spacer()
            Button { showSettings.toggle() } label: {
                Label("Innstillinger", systemImage: "gearshape")
            }
            .buttonStyle(.borderless)
        }
    }

    private var engineLine: String {
        switch activeEngine {
        case .apple: return "Bruker Apple Intelligence. Alt skjer på Macen din."
        case .claude: return "Bruker Claude. Bare det du skriver og mappenavnene sendes."
        default: return "Ikke klar ennå. Åpne «Innstillinger» for å velge AI."
        }
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField("Skriv hva du vil gjøre …", text: $request)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 14))
                .onSubmit(makePlan)
                .disabled(isBusy)
            Button("Lag plan", action: makePlan)
                .keyboardShortcut(.defaultAction)
                .disabled(request.trimmingCharacters(in: .whitespaces).isEmpty || isBusy || activeEngine == nil)
        }
    }

    private var isBusy: Bool {
        switch phase {
        case .thinking, .running: return true
        default: return false
        }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .idle:
            VStack(alignment: .leading, spacing: 6) {
                Text("Eksempler").font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.neutralText)
                ForEach(examples, id: \.self) { ex in
                    Button { request = ex } label: {
                        Text("«\(ex)»").font(.system(size: 13)).foregroundColor(Theme.accentText)
                    }
                    .buttonStyle(.plain)
                }
                Text("Du får alltid se hva som skal skje, og hvor mange e-poster det gjelder, før noe endres.")
                    .font(.system(size: 12)).foregroundColor(Theme.neutralText)
                    .padding(.top, 6)
            }
        case .thinking:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Tenker …") }
        case .running:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Utfører …") }
        case .preview(let reply, let actions):
            previewView(reply: reply, actions: actions)
        case .done(let text):
            Label(text, systemImage: "checkmark.circle.fill").foregroundColor(Theme.good)
        case .failed(let text):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(Theme.warn)
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.warnSoft))
        }
    }

    private func previewView(reply: String, actions: [PreparedAction]) -> some View {
        let changes = actions.filter { $0.isChange }
        let count = changes.reduce(0) { $0 + $1.uids.count }
        let deletesForGood = changes.contains { $0.action.action == "delete" && $0.target == nil && !$0.uids.isEmpty }
        return VStack(alignment: .leading, spacing: 10) {
            if !reply.isEmpty { Text(reply).font(.system(size: 13)) }
            if actions.isEmpty {
                Text("Det er ingenting å gjøre.").foregroundColor(Theme.neutralText)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(actions) { a in
                        Label(a.description, systemImage: icon(for: a.action.action))
                            .font(.system(size: 13))
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))
            }
            if deletesForGood {
                Label("E-poster i «Slettede elementer» blir borte for godt og kan ikke hentes tilbake.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.warnText)
            }
            HStack {
                Button("Avbryt") { phase = .idle }
                Spacer()
                if !actions.isEmpty {
                    Button(buttonTitle(count: count, hasChanges: !changes.isEmpty)) { run(actions) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!changes.isEmpty && count == 0 && !actions.contains { !$0.isChange })
                }
            }
        }
    }

    private func buttonTitle(count: Int, hasChanges: Bool) -> String {
        if !hasChanges { return "Vis" }
        return count == 1 ? "Utfør (1 e-post)" : "Utfør (\(count) e-poster)"
    }

    private func icon(for action: String) -> String {
        switch action {
        case "mark_read": return "envelope.open"
        case "mark_unread": return "envelope.badge"
        case "flag", "unflag": return "star"
        case "move": return "folder"
        case "delete": return "trash"
        default: return "eye"
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Picker("AI", selection: $engineRaw) {
                ForEach(AIEngine.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 380)

            Text(AIPlanner.appleStatusText)
                .font(.system(size: 12)).foregroundColor(Theme.neutralText)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text("Claude API-nøkkel").font(.system(size: 12, weight: .semibold))
                HStack {
                    SecureField(keySaved ? "Lagret i nøkkelringen" : "sk-ant-…", text: $apiKey)
                        .textFieldStyle(.roundedBorder)
                    Button("Lagre") { saveKey() }
                        .disabled(apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                    if keySaved {
                        Button("Fjern") {
                            Keychain.deletePassword(for: AIPlanner.apiKeyAccount)
                            keySaved = false
                        }
                    }
                }
                Text("Lag en nøkkel på console.anthropic.com. Den lagres trygt i nøkkelringen på Macen. Claude koster litt per bruk, Apple Intelligence er gratis.")
                    .font(.system(size: 11)).foregroundColor(Theme.neutralText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        HStack {
            Image(systemName: "lock.shield").foregroundColor(Theme.neutralText)
            Text("AI-en ser aldri innholdet i e-postene dine.")
                .font(.system(size: 11)).foregroundColor(Theme.neutralText)
            Spacer()
            Button("Lukk") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - Handlinger

    @MainActor private func saveKey() {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try Keychain.savePassword(key, for: AIPlanner.apiKeyAccount)
            apiKey = ""
            keySaved = true
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    @MainActor private func makePlan() {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isBusy else { return }
        guard let engine = activeEngine else {
            showSettings = true
            phase = .failed("Velg en AI under «Innstillinger» først.")
            return
        }
        phase = .thinking
        Task {
            do {
                let plan = try await AIPlanner.plan(for: text, folders: store.folders, engine: engine)
                let prepared = try await store.prepare(plan)
                phase = .preview(reply: plan.reply, actions: prepared)
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    @MainActor private func run(_ actions: [PreparedAction]) {
        phase = .running
        Task {
            do {
                let message = try await store.execute(actions)
                phase = .done(message)
                if !actions.contains(where: { $0.isChange }) { dismiss() }
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }
}
