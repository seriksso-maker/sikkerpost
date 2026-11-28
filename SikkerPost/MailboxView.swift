import SwiftUI
import UniformTypeIdentifiers

/// Hovedvinduet: sidepanel med mapper til venstre, og til høyre søk og knapper øverst,
/// e-postlisten med stor overskrift og lesefeltet.
struct MailboxView: View {
    @EnvironmentObject var store: MailStore
    @State private var confirmSignOut = false
    @State private var keyMonitor = ListKeyMonitor()

    var body: some View {
        HSplitView {
            FolderPane(confirmSignOut: $confirmSignOut)
                .frame(minWidth: 190, idealWidth: 230, maxWidth: 320)
            VStack(spacing: 0) {
                TopBar()
                HSplitView {
                    MessageListPane()
                        .frame(minWidth: 280, idealWidth: 340, maxWidth: 520)
                    ReadingPane()
                        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Theme.canvas)
        }
        .navigationTitle(store.selectedFolder.displayName)
        .background(KeyboardShortcuts())
        .onChange(of: store.selectedUID) { uid in
            if let uid, store.selection.count <= 1 { Task { await store.open(uid: uid) } }
        }
        .task { if store.messages.isEmpty { await store.refresh() } }
        .onAppear { keyMonitor.start(store: store) }
        .onDisappear { keyMonitor.stop() }
        .sheet(isPresented: $store.showCompose) { ComposeView() }
        .sheet(isPresented: $store.showAssistant) { AssistantView() }
        .sheet(isPresented: $store.showAddAccount) {
            AccountSetupView(inSheet: true)
                .frame(width: 560, height: 620)
        }
        .alert("Noe gikk galt", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } })
        ) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .confirmationDialog("Fjerne \(store.account?.email ?? "kontoen") fra SMail?", isPresented: $confirmSignOut) {
            Button("Fjern kontoen", role: .destructive) { store.signOut() }
        } message: {
            Text(store.accounts.count > 1
                 ? "Passordet slettes fra nøkkelringen. E-posten på serveren og de andre kontoene dine berøres ikke."
                 : "Passordet slettes fra nøkkelringen. E-posten din på serveren berøres ikke.")
        }
    }
}

/// Piltast opp/ned for å bla i lista, og ⌘⌫ for å slette.
private struct KeyboardShortcuts: View {
    @EnvironmentObject var store: MailStore

    var body: some View {
        ZStack {
            Button("") { store.selectAdjacent(1) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { store.selectAdjacent(-1) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("") { Task { await store.deleteCurrent() } }.keyboardShortcut(.delete, modifiers: .command)
            Button("") { Task { await store.toggleSeen(uids: store.actionUIDs) } }.keyboardShortcut("u", modifiers: [.command, .shift])
            Button("") { Task { await store.toggleFlagged(uids: store.actionUIDs) } }.keyboardShortcut("l", modifiers: [.command, .shift])
            Button("") { Task { await store.archiveCurrent() } }.keyboardShortcut("a", modifiers: [.command, .control])
            Button("") { Task { await store.moveCurrentToJunk() } }.keyboardShortcut("j", modifiers: [.command, .shift])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

// MARK: - Øverst: handlinger, søk og pilleknapper

struct TopBar: View {
    @EnvironmentObject var store: MailStore
    @FocusState private var searchFocused: Bool

    var body: some View {
        let targets = store.actionUIDs
        let none = targets.isEmpty
        HStack(spacing: 2) {
            ToolIcon(icon: "trash", help: "Slett (⌫)", disabled: none) { Task { await store.deleteCurrent() } }
            if store.folder(.archive) != nil && store.selectedFolder.kind != .archive {
                ToolIcon(icon: "archivebox", help: "Arkiver (⌃⌘A)", disabled: none) { Task { await store.archiveCurrent() } }
            }
            if store.canMoveToJunk {
                ToolIcon(icon: "xmark.bin", help: "Søppelpost (⇧⌘J)", disabled: none) { Task { await store.moveCurrentToJunk() } }
            }
            MoveMenuButton(uids: targets)
            ToolIcon(icon: store.anyUnread(targets) || none ? "envelope.open" : "envelope.badge",
                     help: store.anyUnread(targets) || none ? "Merk som lest (⇧⌘U)" : "Merk som ulest (⇧⌘U)",
                     disabled: none) { Task { await store.toggleSeen(uids: targets) } }
            ToolIcon(icon: store.anyUnflagged(targets) || none ? "star" : "star.slash",
                     help: store.anyUnflagged(targets) || none ? "Merk med stjerne (⇧⌘L)" : "Fjern stjerne (⇧⌘L)",
                     disabled: none) { Task { await store.toggleFlagged(uids: targets) } }
            ToolIcon(icon: "arrow.clockwise", help: "Hent ny post (⌘R)", disabled: store.isLoading) {
                Task { await store.refresh() }
            }
            if store.isLoading { ProgressView().controlSize(.small).padding(.leading, 4) }

            Spacer(minLength: 12)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundColor(Theme.neutralText)
                TextField("Søk", text: $store.searchText)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                if !store.searchText.isEmpty {
                    Button { store.searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(Theme.muted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.system(size: 14))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(width: 260)
            .background(Capsule().fill(Theme.field))
            .overlay(Capsule().stroke(searchFocused ? Theme.accent : Theme.line, lineWidth: searchFocused ? 1.5 : 1))
            .background(Button("") { searchFocused = true }.keyboardShortcut("f").opacity(0))

            PillButton(title: "Ny e-post", icon: "paperplane.fill", fill: Theme.accentSoft, tint: Theme.accent) {
                store.compose()
            }
            .help("Ny e-post (⌘N)")
            PillButton(title: "AI", icon: "sparkles", fill: Theme.mintSoft, tint: Theme.mint) {
                store.showAssistant = true
            }
            .help("AI-assistent (⌘K)")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Theme.canvas)
    }
}

/// Rund ikonknapp i toppfeltet.
struct ToolIcon: View {
    let icon: String
    let help: String
    var disabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundColor(disabled ? Theme.muted : Theme.neutralText)
                .frame(width: 32, height: 32)
                .background(Circle().fill(hovering && !disabled ? Theme.hover : Color.clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .onHover { hovering = $0 }
    }
}

/// Myk, avrundet knapp med farget bakgrunn («Ny e-post», «AI»).
struct PillButton: View {
    let title: String
    let icon: String
    let fill: Color
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(tint)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Capsule().fill(fill))
                .overlay(Capsule().stroke(tint.opacity(hovering ? 0.35 : 0), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// «Kryptert forbindelse til Gmail» nederst i sidepanelet.
struct SecureStatusPill: View {
    let host: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill").font(.system(size: 10))
            Text("Kryptert · \(Self.providerName(host))")
                .font(.system(size: 11.5))
        }
        .foregroundColor(Theme.good)
        .help("All kontakt med e-postserveren er kryptert (TLS). Passordet ligger i nøkkelringen.")
    }

    static func providerName(_ host: String) -> String {
        let h = host.lowercased()
        if h.contains("gmail") || h.contains("google") { return "Gmail" }
        if h.contains("me.com") || h.contains("icloud") { return "iCloud" }
        if h.contains("outlook") || h.contains("office365") { return "Outlook.com" }
        if h.contains("fastmail") { return "Fastmail" }
        return host.isEmpty ? "serveren" : host
    }
}

// MARK: - Sidepanel med mapper

struct FolderPane: View {
    @EnvironmentObject var store: MailStore
    @EnvironmentObject var updater: UpdateChecker
    @Binding var confirmSignOut: Bool

    private var mainFolders: [MailFolder] { store.folders.filter { $0.kind != .other } }
    private var otherFolders: [MailFolder] { store.folders.filter { $0.kind == .other } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            accountMenu
                .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(mainFolders) { row($0) }
                    if !otherFolders.isEmpty {
                        Text("Mapper")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(Theme.muted)
                            .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 4)
                        ForEach(otherFolders) { row($0) }
                    }
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 8) {
                if updater.availableBuild != nil {
                    Button { updater.showUpdatePrompt = true } label: {
                        Label("Ny versjon – oppdater", systemImage: "arrow.down.circle.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(Theme.mint)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(Theme.mintSoft))
                    }
                    .buttonStyle(.plain)
                    .help("En ny versjon av SMail er klar. Klikk for å oppdatere.")
                }
                SecureStatusPill(host: store.account?.imapHost ?? "")
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
        }
        .background(Theme.pane)
    }

    private func row(_ folder: MailFolder) -> some View {
        FolderRow(folder: folder,
                  selected: folder == store.selectedFolder,
                  count: folder.kind == .inbox ? store.inboxUnread : (store.unreadCounts[folder.path] ?? 0)) {
            Task { await store.select(folder: folder) }
        }
        .modifier(FolderDropTarget(folder: folder))
    }

    private var accountMenu: some View {
        Menu {
            Section("Kontoer") {
                ForEach(store.accounts, id: \.email) { a in
                    Button {
                        Task { await store.switchAccount(to: a) }
                    } label: {
                        if a.email == store.account?.email {
                            Label(a.email, systemImage: "checkmark")
                        } else if let n = store.otherInboxUnread[a.email], n > 0 {
                            Text("\(a.email)  (\(n) uleste)")
                        } else {
                            Text(a.email)
                        }
                    }
                }
            }
            Button("Legg til konto …") { store.showAddAccount = true }
            Divider()
            Button("Ikke last ned bilder automatisk lenger") { store.resetImageChoices() }
                .disabled(!store.imagesAlwaysAll && store.imagesSenders.isEmpty && store.imagesDomains.isEmpty)
            Divider()
            Button("Fjern \(store.account?.email ?? "kontoen") …", role: .destructive) { confirmSignOut = true }
        } label: {
            HStack(spacing: 9) {
                SenderAvatar(name: store.account?.displayName.isEmpty == false
                                ? store.account!.displayName : (store.account?.email ?? "?"),
                             size: 28)
                Text(store.account?.email ?? "")
                    .font(.system(size: 13.5))
                    .foregroundColor(Theme.neutralText)
                    .lineLimit(1)
                if store.otherInboxUnread.values.contains(where: { $0 > 0 }) {
                    Circle().fill(Theme.accent).frame(width: 7, height: 7)
                        .help("Uleste e-poster i en annen konto")
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Theme.neutralText)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Bytt konto eller legg til en ny")
    }
}

private struct FolderRow: View {
    let folder: MailFolder
    let selected: Bool
    let count: Int
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? folder.icon + ".fill" : folder.icon)
                    .font(.system(size: 15))
                    .frame(width: 22)
                    .foregroundColor(Theme.folderColor(folder.kind))
                Text(folder.displayName)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Theme.neutralText)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.canvas))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.line))
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 14.5))
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Theme.selection : (hovering ? Theme.hover : Color.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - E-postliste

struct MessageListPane: View {
    @EnvironmentObject var store: MailStore

    private var unreadInFolder: Int {
        store.selectedFolder.kind == .inbox ? store.inboxUnread : (store.unreadCounts[store.selectedFolder.path] ?? 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.selectedFolder.displayName)
                        .font(.system(size: 34, weight: .heavy))
                        .lineLimit(1)
                    Text(unreadInFolder == 0 ? "Ingen uleste" : (unreadInFolder == 1 ? "1 ulest" : "\(unreadInFolder) uleste"))
                        .font(.system(size: 13))
                        .foregroundColor(Theme.neutralText)
                }
                Spacer()
                Picker("", selection: $store.unreadOnly) {
                    Text("Alle").tag(false)
                    Text("Uleste").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(.horizontal, 22).padding(.top, 6).padding(.bottom, 10)

            AIFilterBanner()
            let groups = DateGroup.group(store.visibleMessages)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groups, id: \.title) { group in
                            Text(group.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Theme.muted)
                                .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 4)
                            ForEach(group.messages) { msg in
                                MessageRow(message: msg,
                                           assessment: store.assessment(for: msg),
                                           showRecipient: store.showsRecipients,
                                           selected: store.selection.contains(msg.uid))
                                    .id(msg.uid)
                                    .onTapGesture(count: 2) {
                                        store.selection = [msg.uid]
                                        store.selectedUID = msg.uid
                                        MessageWindows.open(uid: msg.uid, subject: msg.subject,
                                                            folder: store.selectedFolder, store: store)
                                    }
                                    .onTapGesture {
                                        store.click(msg.uid)
                                        if store.openInWindow, store.selection.count == 1 {
                                            MessageWindows.open(uid: msg.uid, subject: msg.subject,
                                                                folder: store.selectedFolder, store: store)
                                        }
                                    }
                                    .contextMenu { MessageContextMenu(uids: store.targets(forRow: msg.uid)) }
                                    .onDrag {
                                        NSItemProvider(object: MailStore.encodeDrag(
                                            folder: store.selectedFolder,
                                            uids: store.targets(forRow: msg.uid)) as NSString)
                                    }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: store.selectedUID) { uid in
                    if let uid { proxy.scrollTo(uid) }
                }
            }
            .overlay {
                if store.isLoading && store.messages.isEmpty {
                    ProgressView("Henter post …")
                } else if store.messages.isEmpty {
                    Text("Ingen e-post i denne mappen").foregroundColor(.secondary)
                } else if store.visibleMessages.isEmpty {
                    Text("Ingen treff").foregroundColor(.secondary)
                }
            }
        }
        .background(Theme.canvas)
    }
}

/// «I dag», «I går», «Denne uken» osv.
struct DateGroup {
    let title: String
    let messages: [MessageSummary]

    static func group(_ list: [MessageSummary]) -> [DateGroup] {
        let cal = Calendar.current
        var order: [String] = []
        var buckets: [String: [MessageSummary]] = [:]
        for m in list {
            let title: String
            if let d = m.date {
                if cal.isDateInToday(d) { title = "I dag" }
                else if cal.isDateInYesterday(d) { title = "I går" }
                else if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { title = "Denne uken" }
                else if cal.isDate(d, equalTo: Date(), toGranularity: .month) { title = "Denne måneden" }
                else { title = "Eldre" }
            } else {
                title = "Uten dato"
            }
            if buckets[title] == nil { order.append(title) }
            buckets[title, default: []].append(m)
        }
        return order.map { DateGroup(title: $0, messages: buckets[$0] ?? []) }
    }
}

struct MessageRow: View {
    let message: MessageSummary
    let assessment: SafetyAssessment
    var showRecipient = false
    var selected = false
    @State private var hovering = false

    private var person: String {
        showRecipient ? "Til: " + MIME.displayName(from: message.to) : MIME.displayName(from: message.from)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SenderAvatar(name: person, suspicious: assessment.level == .suspicious, size: 42)
                .overlay(alignment: .topLeading) {
                    if !message.seen {
                        Circle().fill(Theme.accent)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Theme.canvas, lineWidth: 2))
                            .offset(x: -2, y: -2)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(person)
                        .font(.system(size: 14.5, weight: message.seen ? .semibold : .bold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if message.flagged {
                        Image(systemName: "star.fill")
                            .font(.system(size: 11))
                            .foregroundColor(Theme.folderColor(.flagged))
                            .help("Merket med stjerne")
                    }
                    if let d = message.date {
                        Text(Self.format(d))
                            .font(.system(size: 12))
                            .foregroundColor(message.seen ? Theme.neutralText : Theme.accent)
                            .fixedSize()
                    }
                }
                HStack(spacing: 4) {
                    if assessment.level == .suspicious {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(Theme.warn)
                            .help("Mistenkelig avsender")
                    }
                    Text(message.subject)
                        .font(.system(size: 13.5, weight: message.seen ? .regular : .bold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !message.preview.isEmpty {
                    Text(message.preview)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.neutralText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Theme.selection : (hovering ? Theme.hover : Color.clear)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    static func format(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) {
            return d.formatted(date: .omitted, time: .shortened)
        }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 {
            return d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        return d.formatted(date: .numeric, time: .omitted)
    }
}

// MARK: - Lesefelt

struct ReadingPane: View {
    @EnvironmentObject var store: MailStore

    var body: some View {
        Group {
            if store.selection.count > 1 {
                MultiSelectionView(uids: store.actionUIDs)
            } else if store.isLoadingMessage {
                ProgressView()
            } else if let m = store.currentMessage {
                MessageDetailView(message: m, assessment: store.assessment(for: m))
                    .id(m.messageID + "\(store.selectedUID ?? 0)")
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "envelope.open")
                        .font(.system(size: 40, weight: .light))
                        .foregroundColor(Theme.muted)
                    Text("Velg en e-post for å lese den")
                        .foregroundColor(Theme.neutralText)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }
}

struct MessageDetailView: View {
    @EnvironmentObject var store: MailStore
    let message: MessageBody
    let assessment: SafetyAssessment
    /// Satt når e-posten vises i eget vindu.
    var windowUID: UInt32?
    var windowFolder: MailFolder?
    var closeWindow: (() -> Void)?
    @State private var plainTextOnly: Bool

    init(message: MessageBody, assessment: SafetyAssessment,
         windowUID: UInt32? = nil, windowFolder: MailFolder? = nil, closeWindow: (() -> Void)? = nil) {
        self.message = message
        self.assessment = assessment
        self.windowUID = windowUID
        self.windowFolder = windowFolder
        self.closeWindow = closeWindow
        // Mistenkelig e-post vises som ren tekst først, så ingenting kan lure deg visuelt.
        _plainTextOnly = State(initialValue: assessment.level == .suspicious)
    }

    private var imagesAllowed: Bool { store.imagesAllowed(for: message) }

    private var inWindow: Bool { windowUID != nil }

    /// Svar/videresend åpner skrivevinduet over hovedvinduet.
    private func compose(_ action: () -> Void) {
        action()
        if inWindow { MessageWindows.focusMain() }
    }

    private func move(to kind: MailFolder.Kind) {
        if let uid = windowUID, let folder = windowFolder {
            Task {
                if await store.move(uid: uid, from: folder, to: kind) { closeWindow?() }
                else if store.errorMessage != nil { MessageWindows.focusMain() }
            }
        } else if kind == .junk {
            Task { await store.moveCurrentToJunk() }
        } else if kind == .trash {
            Task { await store.deleteCurrent() }
        }
    }

    private var showImagesBanner: Bool {
        !plainTextOnly && message.html != nil && !imagesAllowed
            && Safety.blockedRemoteContent(in: message.html) > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(message.subject.isEmpty ? "(uten emne)" : message.subject)
                .font(.system(size: 22, weight: .bold))
                .textSelection(.enabled)
                .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 10)

            if assessment.level == .suspicious {
                WarningBanner(assessment: assessment,
                              onJunk: { move(to: .junk) },
                              onTrust: { store.trustSender(of: message) })
                    .padding(.horizontal, 20).padding(.bottom, 10)
            }

            if showImagesBanner {
                RemoteImagesBanner(message: message,
                                   suspicious: assessment.level == .suspicious)
                    .padding(.horizontal, 20).padding(.bottom, 10)
            }

            header
            EmailAIBar(message: message, onReply: { text in
                compose {
                    store.reply(to: message)
                    store.draft.body = text + store.draft.body
                }
            })
            .padding(.horizontal, 20).padding(.top, 10)
            if !message.attachments.isEmpty { attachments }
            Divider().padding(.top, 10)
            content
            footer
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            SenderAvatar(name: MIME.displayName(from: message.from),
                         suspicious: assessment.level == .suspicious, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(MIME.displayName(from: message.from)).fontWeight(.semibold)
                    Text("<\(MIME.address(from: message.from))>")
                        .foregroundColor(Theme.neutralText)
                        .textSelection(.enabled)
                        .lineLimit(1)
                    if assessment.level != .suspicious && assessment.level != .unknown {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 11))
                            .foregroundColor(Theme.good)
                            .help(assessment.label)
                    }
                }
                Text("Til: \(message.to)" + (message.cc.isEmpty ? "" : "    Kopi: \(message.cc)"))
                    .font(.system(size: 12))
                    .foregroundColor(Theme.neutralText)
                    .lineLimit(2)
                    .textSelection(.enabled)
                if let d = message.date {
                    Text(d.formatted(date: .complete, time: .shortened))
                        .font(.system(size: 12))
                        .foregroundColor(Theme.neutralText)
                }
            }
            Spacer()
            HStack(spacing: 2) {
                IconButton(icon: "arrowshape.turn.up.left", help: "Svar") { compose { store.reply(to: message) } }
                IconButton(icon: "arrowshape.turn.up.left.2", help: "Svar alle") { compose { store.replyAll(to: message) } }
                IconButton(icon: "arrowshape.turn.up.right", help: "Videresend") { compose { store.forward(message) } }
                if inWindow {
                    IconButton(icon: "trash", help: "Slett") { move(to: .trash) }
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private var attachments: some View {
        HStack(spacing: 8) {
            ForEach(message.attachments, id: \.self) { a in
                HStack(spacing: 6) {
                    Image(systemName: "doc").foregroundColor(Theme.accent)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(a.filename).font(.system(size: 12)).lineLimit(1)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(a.size), countStyle: .file))
                            .font(.system(size: 10.5)).foregroundColor(Theme.neutralText)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 4).stroke(Theme.line))
                .help("Vedlegg åpnes ikke automatisk. (Lagring av vedlegg kommer i neste versjon.)")
            }
            Spacer()
        }
        .padding(.horizontal, 20).padding(.top, 10)
    }

    @ViewBuilder private var content: some View {
        if let html = message.html, !plainTextOnly {
            SafeHTMLView(html: html, allowRemoteImages: imagesAllowed)
                .id(imagesAllowed)
        } else {
            ScrollView {
                Text(message.plainText ?? HTMLText.strip(message.html ?? ""))
                    .font(.system(size: 13.5))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: 700, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
        }
    }

    private var footer: some View {
        let blocked = Safety.blockedRemoteContent(in: message.html)
        let imagesText = blocked == 0 ? "Ingen sporing funnet"
            : (imagesAllowed ? "Bilder lastet ned" : "\(blocked) eksterne bilder blokkert")
        return HStack(spacing: 16) {
            CheckLine(text: "Hentet kryptert", color: Theme.good)
            CheckLine(text: imagesText, color: imagesAllowed && blocked > 0 ? Theme.muted : Theme.good)
            CheckLine(text: assessment.authText,
                      color: assessment.auth == .pass ? Theme.good : (assessment.auth == .fail ? Theme.warn : Theme.muted))
            Spacer()
            if message.html != nil {
                Toggle("Ren tekst", isOn: $plainTextOnly)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 6)
        .background(Theme.ribbon)
    }
}

private struct IconButton: View {
    let icon: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .foregroundColor(Theme.accent)
                .frame(width: 30, height: 26)
                .background(RoundedRectangle(cornerRadius: 4).fill(hovering ? Theme.hover : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHover { hovering = $0 }
    }
}

/// Gul informasjonslinje som forklarer hvorfor en e-post ser mistenkelig ut.
struct WarningBanner: View {
    let assessment: SafetyAssessment
    let onJunk: () -> Void
    let onTrust: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(Theme.warn)
            VStack(alignment: .leading, spacing: 4) {
                Text("Vær forsiktig. Denne e-posten kan være svindel.")
                    .fontWeight(.semibold)
                ForEach(assessment.reasons, id: \.self) { reason in
                    Text("• " + reason).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 14) {
                    Button("Flytt til søppelpost", action: onJunk)
                    Button("Jeg stoler på avsenderen", action: onTrust)
                }
                .buttonStyle(.link)
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12.5))
        .foregroundColor(Theme.warnText)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.warnSoft))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.warnBorder))
    }
}

/// Blå informasjonslinje: bilder er ikke lastet ned, med valg for å laste dem ned.
struct RemoteImagesBanner: View {
    @EnvironmentObject var store: MailStore
    let message: MessageBody
    let suspicious: Bool

    private var address: String { MIME.address(from: message.from).lowercased() }
    private var domain: String { Safety.domain(of: address) }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo")
                .foregroundColor(Theme.neutralText)
            Text("Bilder er ikke lastet ned")
                .foregroundColor(Theme.neutralText)
                .lineLimit(1)
                .help("Bildene ligger på nettet. Hvis de hentes, får avsenderen vite at du har åpnet e-posten.")
            Spacer(minLength: 8)
            Button("Last ned") { store.allowImagesOnce(message) }
                .buttonStyle(.link)
                .font(.system(size: 12, weight: .semibold))
            if !suspicious {
                Menu {
                    Button("Last ned bilder i all e-post") { store.allowImagesEverywhere() }
                    if !address.isEmpty {
                        Button("Alltid fra \(address)") { store.allowImages(fromSenderOf: message) }
                    }
                    if !domain.isEmpty {
                        Button("Alltid fra @\(domain)") { store.allowImages(fromDomainOf: message) }
                    }
                } label: {
                    Text("Flere valg").font(.system(size: 12, weight: .semibold))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accentSoft))
    }
}
