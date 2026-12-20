import SwiftUI
import UniformTypeIdentifiers
import AppKit

/// Høyreklikkmeny på en e-post (eller alle valgte).
struct MessageContextMenu: View {
    @EnvironmentObject var store: MailStore
    let uids: [UInt32]

    var body: some View {
        let many = uids.count > 1
        if many { Text("\(uids.count) e-poster valgt") }
        // Begge valgene vises alltid, så «Merk som lest» er lett å finne også når e-posten er lest.
        Button("Merk som lest") { Task { await store.setSeen(true, uids: uids) } }
        Button("Merk som ulest") { Task { await store.setSeen(false, uids: uids) } }
        Button(store.anyUnflagged(uids) ? "Merk med stjerne" : "Fjern stjerne") {
            Task { await store.toggleFlagged(uids: uids) }
        }
        PriorityMenuItems(uids: uids)
        ReminderMenuItems(uids: uids)
        Divider()
        if !many, let m = store.message(uids[0]) {
            Button("Svar") { reply(m.uid) { store.reply() } }
            Button("Svar alle") { reply(m.uid) { store.replyAll() } }
            Button("Videresend") { reply(m.uid) { store.forward() } }
            Divider()
            Button("Åpne i eget vindu") {
                MessageWindows.open(uid: m.uid, subject: m.subject, folder: store.selectedFolder, store: store)
            }
            Button("Kopier avsenderens adresse") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(MIME.address(from: m.from), forType: .string)
            }
            Button("Lag regel for avsenderen …") { store.ruleDraft = store.newRule(from: m) }
            Divider()
        }
        if !store.unified {
            Menu("Flytt til") {
                ForEach(store.folders.filter { $0 != store.selectedFolder }) { f in
                    Button(f.displayName) { Task { await store.move(uids: uids, to: f) } }
                }
            }
        }
        if store.folder(.archive) != nil && store.selectedFolder.kind != .archive {
            Button("Arkiver") { Task { await store.archive(uids: uids) } }
        }
        SnoozeMenuItems(uids: uids)
        CategoryMenuItems(uids: uids)
        if store.canMoveToJunk {
            Button("Søppelpost") { Task { await store.moveToJunk(uids: uids) } }
        } else if store.selectedFolder.kind == .junk && !store.unified {
            Button("Ikke spam") { Task { await store.notSpam(uids: uids) } }
        }
        if store.selectedFolder.kind != .trash {
            Divider()
            Button("Slett") { Task { await store.delete(uids: uids) } }
        }
    }

    /// Åpner e-posten (om den ikke alt er åpen) og starter svar/videresending.
    private func reply(_ uid: UInt32, _ start: @escaping () -> Void) {
        Task {
            if store.selectedUID != uid || store.currentMessage == nil {
                store.selection = [uid]
                store.selectedUID = uid
                await store.open(uid: uid)
            }
            start()
        }
    }
}

/// «Flytt»-knapp med liste over mapper, i verktøylinja.
struct MoveMenuButton: View {
    @EnvironmentObject var store: MailStore
    let uids: [UInt32]

    var body: some View {
        Menu {
            ForEach(store.folders.filter { $0 != store.selectedFolder }) { f in
                Button(f.displayName) { Task { await store.move(uids: uids, to: f) } }
            }
        } label: {
            Image(systemName: "folder")
                .font(.system(size: 14))
                .foregroundColor(uids.isEmpty ? Theme.muted : Theme.neutralText)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 32, height: 32)
        .disabled(uids.isEmpty || store.unified)
        .help(store.unified ? "Velg en konto for å flytte til andre mapper" : "Flytt til en annen mappe (eller dra e-postene til mappen)")
    }
}

/// Mappene tar imot e-poster som dras fra lista.
struct FolderDropTarget: ViewModifier {
    @EnvironmentObject var store: MailStore
    let folder: MailFolder
    /// false for mapper i en annen konto enn den som vises: e-post kan ikke dras mellom kontoer.
    var enabled = true
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 4).stroke(Theme.accent, lineWidth: targeted && enabled ? 2 : 0))
            .onDrop(of: [UTType.plainText], isTargeted: $targeted) { providers in
                guard enabled, folder != store.selectedFolder, let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    guard let text = object as? NSString else { return }
                    let payload = text as String
                    DispatchQueue.main.async {
                        Task { await store.handleDrop(payload, on: folder) }
                    }
                }
                return true
            }
    }
}

/// Lesefeltet når flere e-poster er valgt.
struct MultiSelectionView: View {
    @EnvironmentObject var store: MailStore
    let uids: [UInt32]

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "tray.full")
                .font(.system(size: 40, weight: .light))
                .foregroundColor(Theme.muted)
            Text("\(uids.count) e-poster valgt")
                .font(.system(size: 17, weight: .semibold))
            HStack(spacing: 8) {
                Button(store.anyUnread(uids) ? "Merk som lest" : "Merk som ulest") {
                    Task { await store.toggleSeen(uids: uids) }
                }
                Button(store.anyUnflagged(uids) ? "Stjerne" : "Fjern stjerne") {
                    Task { await store.toggleFlagged(uids: uids) }
                }
                if store.folder(.archive) != nil && store.selectedFolder.kind != .archive {
                    Button("Arkiver") { Task { await store.archive(uids: uids) } }
                }
                if store.selectedFolder.kind != .trash {
                    Button("Slett") { Task { await store.delete(uids: uids) } }
                }
            }
            Text("Tips: ⌘-klikk velger flere, ⇧-klikk velger et område og ⌘A velger alle. Du kan også dra e-postene til en mappe.")
                .font(.system(size: 12))
                .foregroundColor(Theme.neutralText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .padding()
    }
}

/// AI-knapper over en åpen e-post: oppsummer, foreslå svar, oversett.
struct EmailAIBar: View {
    let message: MessageBody
    let onReply: (String) -> Void

    @State private var busy: AITextTask?
    @State private var resultTask: AITextTask?
    @State private var resultText = ""
    @State private var errorText: String?
    @State private var pending: AITextTask?
    @State private var askConsent = false
    /// Svarforslag laget på Mac-en (uten AI-motor).
    @State private var localReplies: [String] = []
    @AppStorage("ai.claudeContentConsent.v1") private var claudeConsent = false

    private var engine: AIEngine? { AIPlanner.resolve(AIPlanner.chosenEngine) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles").foregroundColor(Theme.accent).font(.system(size: 12))
                ForEach(AITextTask.allCases) { task in
                    Button { start(task) } label: {
                        Label(task.title, systemImage: task.icon).font(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                    .disabled(busy != nil)
                    .padding(.horizontal, 4)
                }
                if busy != nil { ProgressView().controlSize(.small) }
                Spacer()
                Text(engineNote)
                    .font(.system(size: 10.5))
                    .foregroundColor(Theme.neutralText)
            }
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.warnText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let task = resultTask {
                VStack(alignment: .leading, spacing: 8) {
                    Text(task.title).font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.neutralText)
                    ScrollView {
                        Text(resultText)
                            .font(.system(size: 13))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220)
                    if task == .reply && localReplies.count > 1 {
                        HStack(spacing: 6) {
                            Text("Andre forslag:").font(.system(size: 11)).foregroundColor(Theme.neutralText)
                            ForEach(Array(localReplies.enumerated()), id: \.offset) { i, r in
                                Button("\(i + 1)") { resultText = r }
                                    .font(.system(size: 11))
                                    .disabled(resultText == r)
                            }
                        }
                    }
                    HStack {
                        if task == .reply {
                            Button("Bruk i svar") { onReply(resultText) }
                        }
                        Button("Kopier") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(resultText, forType: .string)
                        }
                        Spacer()
                        Text(engine == nil ? "Enkelt forslag laget på Mac-en." : "Laget av AI. Sjekk før du bruker det.")
                            .font(.system(size: 10.5)).foregroundColor(Theme.neutralText)
                        Button("Lukk") { resultTask = nil }
                    }
                    .font(.system(size: 12))
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.accentSoft))
            }
        }
        .alert("Sende e-posten til Claude?", isPresented: $askConsent) {
            Button("Send til Claude") {
                claudeConsent = true
                if let t = pending { run(t) }
            }
            Button("Avbryt", role: .cancel) { pending = nil }
        } message: {
            Text("For å gjøre dette sendes avsender, emne og teksten i denne ene e-posten til Claude (Anthropic). Ingen andre e-poster sendes. Du blir ikke spurt igjen. Vil du at alt skal bli på Macen, velg Apple Intelligence i AI-assistenten.")
        }
    }

    private var engineNote: String {
        switch engine {
        case .apple: return "På Macen"
        case .claude: return "Sendes til Claude"
        default: return "Enkel, på Macen"
        }
    }

    @MainActor private func start(_ task: AITextTask) {
        guard let engine else {
            runLocal(task)
            return
        }
        if engine == .claude && !claudeConsent {
            pending = task
            askConsent = true
            return
        }
        run(task)
    }

    /// Uten Apple Intelligence eller Claude: enkel hjelp som lages på Mac-en.
    @MainActor private func runLocal(_ task: AITextTask) {
        errorText = nil
        let text = message.plainText ?? HTMLText.strip(message.html ?? "")
        switch task {
        case .summarize:
            resultText = LocalSummarizer.summarize(text)
            localReplies = []
            resultTask = task
        case .reply:
            localReplies = LocalReplies.suggestions(for: text, sender: message.replyTo.isEmpty ? message.from : message.replyTo)
            resultText = localReplies.first ?? ""
            resultTask = task
        case .translate:
            errorText = "Oversetting krever Apple Intelligence (macOS 26) eller Claude. Velg under AI-assistent → Innstillinger."
        }
    }

    @MainActor private func run(_ task: AITextTask) {
        guard let engine else { return }
        busy = task
        errorText = nil
        Task {
            do {
                resultText = try await AIPlanner.generate(task, for: message, engine: engine)
                resultTask = task
            } catch {
                errorText = error.localizedDescription
            }
            busy = nil
        }
    }
}

/// Stripe over lista når den bare viser treff fra AI-assistenten.
struct AIFilterBanner: View {
    @EnvironmentObject var store: MailStore

    var body: some View {
        if let f = store.aiFilter, f.folder == store.selectedFolder.path {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundColor(Theme.accent)
                Text("\(f.label) · \(f.uids.count) treff")
                    .lineLimit(1)
                Spacer()
                Button("Vis alle") {
                    store.aiFilter = nil
                    Task { await store.refresh() }
                }
                .buttonStyle(.borderless)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(Theme.accentSoft)
            Divider()
        }
    }
}

/// Valget om bilder fra internett, nederst i e-postkortet. Alltid synlig når e-posten har slike bilder.
struct ImagesChoiceMenu: View {
    @EnvironmentObject var store: MailStore
    let message: MessageBody
    let title: String
    let allowed: Bool
    let suspicious: Bool

    private var address: String { MIME.address(from: message.from).lowercased() }
    private var domain: String { Safety.domain(of: address) }

    var body: some View {
        Menu {
            if allowed {
                if store.imagesAlwaysAll {
                    Button("Ikke last ned bilder automatisk lenger") { store.setImagesAlways(false) }
                } else {
                    Button("Ikke last ned bilder fra denne avsenderen") { store.blockImages(for: message) }
                }
            } else {
                Button("Last ned bilder i denne e-posten") { store.allowImagesOnce(message) }
                if !suspicious {
                    if !address.isEmpty {
                        Button("Alltid fra \(address)") { store.allowImages(fromSenderOf: message) }
                    }
                    if !domain.isEmpty {
                        Button("Alltid fra @\(domain)") { store.allowImages(fromDomainOf: message) }
                    }
                    Button("Last ned bilder i all e-post") { store.setImagesAlways(true) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: allowed ? "photo.fill" : "photo")
                Text(title)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 12))
            .foregroundColor(allowed ? Theme.neutralText : Theme.good)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Velg om bilder fra internett skal lastes ned. Når de lastes ned, kan avsenderen se at du har åpnet e-posten.")
    }
}
