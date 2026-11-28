import SwiftUI
import UniformTypeIdentifiers

/// Hovedvinduet: verktøylinje øverst, mapper til venstre, e-postliste i midten og lesefelt til høyre.
struct MailboxView: View {
    @EnvironmentObject var store: MailStore
    @State private var confirmSignOut = false
    @State private var keyMonitor = ListKeyMonitor()

    var body: some View {
        VStack(spacing: 0) {
            RibbonBar(confirmSignOut: $confirmSignOut)
            Divider()
            HSplitView {
                FolderPane()
                    .frame(minWidth: 170, idealWidth: 210, maxWidth: 300)
                MessageListPane()
                    .frame(minWidth: 300, idealWidth: 380, maxWidth: 560)
                ReadingPane()
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.canvas)
        .navigationTitle(store.selectedFolder.displayName)
        .searchable(text: $store.searchText, prompt: "Søk")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                SecureStatusPill(host: store.account?.imapHost ?? "")
            }
        }
        .background(KeyboardShortcuts())
        .onChange(of: store.selectedUID) { uid in
            if let uid, store.selection.count <= 1 { Task { await store.open(uid: uid) } }
        }
        .task { if store.messages.isEmpty { await store.refresh() } }
        .onAppear { keyMonitor.start(store: store) }
        .onDisappear { keyMonitor.stop() }
        .sheet(isPresented: $store.showCompose) { ComposeView() }
        .sheet(isPresented: $store.showAssistant) { AssistantView() }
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

// MARK: - Verktøylinje

struct RibbonBar: View {
    @EnvironmentObject var store: MailStore
    @EnvironmentObject var updater: UpdateChecker
    @Binding var confirmSignOut: Bool

    var body: some View {
        HStack(spacing: 4) {
            Button { store.compose() } label: {
                Label("Ny e-post", systemImage: "square.and.pencil")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Theme.accent))
            }
            .buttonStyle(.plain)
            .help("Ny e-post (⌘N)")
            .padding(.trailing, 8)

            RibbonDivider()
            RibbonButton(title: "Slett", icon: "trash", disabled: store.actionUIDs.isEmpty) {
                Task { await store.deleteCurrent() }
            }
            if store.canArchive {
                RibbonButton(title: "Arkiver", icon: "archivebox", disabled: store.actionUIDs.isEmpty) {
                    Task { await store.archiveCurrent() }
                }
            }
            if store.canMoveToJunk {
                RibbonButton(title: "Søppelpost", icon: "xmark.bin", disabled: store.actionUIDs.isEmpty) {
                    Task { await store.moveCurrentToJunk() }
                }
            }
            MoveMenuButton(uids: store.actionUIDs)
            RibbonDivider()
            let targets = store.actionUIDs
            RibbonButton(title: store.anyUnread(targets) || targets.isEmpty ? "Merk lest" : "Merk ulest",
                         icon: store.anyUnread(targets) || targets.isEmpty ? "envelope.open" : "envelope.badge",
                         disabled: targets.isEmpty) {
                Task { await store.toggleSeen(uids: targets) }
            }
            RibbonButton(title: store.anyUnflagged(targets) || targets.isEmpty ? "Stjerne" : "Fjern stjerne",
                         icon: store.anyUnflagged(targets) || targets.isEmpty ? "star" : "star.slash",
                         disabled: targets.isEmpty) {
                Task { await store.toggleFlagged(uids: targets) }
            }
            RibbonDivider()
            RibbonButton(title: "Svar", icon: "arrowshape.turn.up.left", disabled: store.currentMessage == nil) {
                store.reply()
            }
            RibbonButton(title: "Svar alle", icon: "arrowshape.turn.up.left.2", disabled: store.currentMessage == nil) {
                store.replyAll()
            }
            RibbonButton(title: "Videresend", icon: "arrowshape.turn.up.right", disabled: store.currentMessage == nil) {
                store.forward()
            }
            RibbonDivider()
            RibbonButton(title: "Hent post", icon: "arrow.clockwise", disabled: store.isLoading) {
                Task { await store.refresh() }
            }
            RibbonDivider()
            RibbonButton(title: "AI-assistent", icon: "sparkles", disabled: false) {
                store.showAssistant = true
            }
            Spacer()
            if updater.availableBuild != nil {
                Button { updater.showUpdatePrompt = true } label: {
                    Label("Ny versjon – oppdater", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Theme.good)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().stroke(Theme.good))
                }
                .buttonStyle(.plain)
                .help("En ny versjon av SMail er klar. Klikk for å oppdatere.")
                .padding(.trailing, 6)
            }
            if store.isLoading { ProgressView().controlSize(.small).padding(.trailing, 6) }
            Menu {
                Text(store.account?.email ?? "")
                Divider()
                Button("Ikke last ned bilder automatisk lenger") { store.resetImageChoices() }
                    .disabled(!store.imagesAlwaysAll && store.imagesSenders.isEmpty && store.imagesDomains.isEmpty)
                Divider()
                Button("Logg ut og slett passord", role: .destructive) { confirmSignOut = true }
            } label: {
                SenderAvatar(name: store.account?.displayName.isEmpty == false
                                ? store.account!.displayName : (store.account?.email ?? "?"),
                             size: 26)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(store.account?.email ?? "Konto")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Theme.ribbon)
    }
}

struct RibbonButton: View {
    let title: String
    let icon: String
    var disabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .foregroundColor(disabled ? Theme.muted : Theme.accent)
                Text(title)
                    .foregroundColor(disabled ? Theme.muted : .primary)
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 4).fill(hovering && !disabled ? Theme.hover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
    }
}

private struct RibbonDivider: View {
    var body: some View {
        Rectangle().fill(Theme.line).frame(width: 1, height: 20).padding(.horizontal, 4)
    }
}

/// «Kryptert forbindelse til Gmail» øverst i vinduet.
struct SecureStatusPill: View {
    let host: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill").font(.system(size: 10))
            Text("Kryptert · \(Self.providerName(host))")
                .font(.caption)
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

// MARK: - Mapper

struct FolderPane: View {
    @EnvironmentObject var store: MailStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    Text(store.account?.email ?? "")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundColor(Theme.neutralText)
                .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 6)

                ForEach(store.folders) { folder in
                    FolderRow(folder: folder,
                              selected: folder == store.selectedFolder,
                              count: folder.kind == .inbox ? store.inboxUnread : (store.unreadCounts[folder.path] ?? 0)) {
                        Task { await store.select(folder: folder) }
                    }
                    .modifier(FolderDropTarget(folder: folder))
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.pane)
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
            HStack(spacing: 8) {
                Image(systemName: folder.icon)
                    .frame(width: 18)
                    .foregroundColor(selected ? Theme.accent : Theme.neutralText)
                Text(folder.displayName)
                    .fontWeight(selected || count > 0 ? .semibold : .regular)
                    .lineLimit(1)
                Spacer()
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Theme.accent)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Theme.selection : (hovering ? Theme.hover : Color.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - E-postliste

struct MessageListPane: View {
    @EnvironmentObject var store: MailStore

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(store.selectedFolder.displayName)
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Picker("", selection: $store.unreadOnly) {
                    Text("Alle").tag(false)
                    Text("Uleste").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()

            AIFilterBanner()
            let groups = DateGroup.group(store.visibleMessages)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groups, id: \.title) { group in
                            Text(group.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(Theme.neutralText)
                                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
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
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(message.seen ? Color.clear : Theme.accent)
                .frame(width: 3)
            SenderAvatar(name: person, suspicious: assessment.level == .suspicious, size: 30)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(person)
                        .fontWeight(message.seen ? .regular : .semibold)
                        .lineLimit(1)
                    Spacer()
                    if message.flagged {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.orange)
                            .help("Merket med stjerne")
                    }
                    if let d = message.date {
                        Text(Self.format(d))
                            .font(.system(size: 11.5))
                            .foregroundColor(message.seen ? Theme.neutralText : Theme.accent)
                    }
                }
                HStack(spacing: 4) {
                    if assessment.level == .suspicious {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(Theme.warn)
                            .help("Mistenkelig avsender")
                    }
                    Text(message.subject)
                        .fontWeight(message.seen ? .regular : .semibold)
                        .foregroundColor(message.seen ? .primary : Theme.accentText)
                        .lineLimit(1)
                }
                .font(.system(size: 12.5))
            }
            .padding(.vertical, 8)
            .padding(.trailing, 14)
        }
        .font(.system(size: 13))
        .background(selected ? Theme.selection : (hovering ? Theme.hover : Color.clear))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.line).frame(height: 0.5).padding(.leading, 54)
        }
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
                .font(.system(size: 19, weight: .semibold))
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundColor(Theme.neutralText)
                (Text("Bilder er ikke lastet ned. ").fontWeight(.semibold)
                    + Text("De ligger på nettet, og hvis de hentes, får avsenderen vite at du har åpnet e-posten.")
                        .foregroundColor(Theme.neutralText))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 14) {
                Button("Last ned bilder") { store.allowImagesOnce(message) }
                if !suspicious {
                    Button("Last ned bilder i all e-post") { store.allowImagesEverywhere() }
                    if !address.isEmpty {
                        Button("Alltid fra \(address)") { store.allowImages(fromSenderOf: message) }
                            .lineLimit(1)
                    }
                    if !domain.isEmpty {
                        Button("Alltid fra @\(domain)") { store.allowImages(fromDomainOf: message) }
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(.link)
            .font(.system(size: 12.5, weight: .semibold))
        }
        .font(.system(size: 12.5))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.accentSoft))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.accent.opacity(0.25)))
    }
}
