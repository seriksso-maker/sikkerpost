import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Hovedvinduet: sidepanel med mapper til venstre, og til høyre søk og knapper øverst,
/// e-postlisten med stor overskrift og lesefeltet.
struct MailboxView: View {
    @EnvironmentObject var store: MailStore
    @State private var confirmSignOut = false
    @State private var keyMonitor = ListKeyMonitor()
    @AppStorage(Panels.contact) private var showContactPanel = true
    @AppStorage(Panels.folders) private var showFolders = true
    @AppStorage(Panels.list) private var showList = true
    @AppStorage(Panels.reader) private var showReader = true
    @AppStorage(AppDesign.iconRowKey) private var showIconRow = true
    @AppStorage(Panels.overview) private var showOverview = true

    var body: some View {
        // Lista eller lesefeltet må alltid vises, ellers blir vinduet tomt.
        let reader = showReader || !showList
        HSplitView {
            if showFolders {
                FolderPane(confirmSignOut: $confirmSignOut)
                    .frame(minWidth: 190, idealWidth: 230, maxWidth: 320)
            }
            VStack(spacing: 0) {
                if showIconRow { IconRow() } else { TopBar() }
                HSplitView {
                    if showList {
                        MessageListPane()
                            .frame(minWidth: 300, idealWidth: 360, maxWidth: reader ? 480 : .infinity)
                    }
                    if reader {
                        ReadingPane()
                            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if showContactPanel, store.selection.count <= 1, let m = store.currentMessage {
                        ContactPanel(message: m)
                            .frame(minWidth: 210, idealWidth: 250, maxWidth: 320, maxHeight: .infinity)
                    }
                    if showOverview {
                        OverviewPanel()
                            .frame(minWidth: 220, idealWidth: 260, maxWidth: 320, maxHeight: .infinity)
                    }
                }
            }
            .background(Theme.canvas)
        }
        .navigationTitle(store.listTitle)
        .background(KeyboardShortcuts())
        .onChange(of: store.selectedUID) { uid in
            if let uid, store.selection.count <= 1 { Task { await store.open(uid: uid) } }
        }
        .task { if store.messages.isEmpty { await store.refresh() } }
        .onAppear { keyMonitor.start(store: store) }
        .onDisappear { keyMonitor.stop() }
        .onChange(of: store.showCompose) { on in
            if on { ComposeWindow.open(store: store) } else { ComposeWindow.close() }
        }
        .sheet(isPresented: $store.showAssistant) { AssistantView() }
        .sheet(isPresented: $store.showScheduledList) { ScheduledListView() }
        .sheet(item: $store.ruleDraft) { rule in
            RuleEditor(rule: rule) { saved in
                RuleStore.shared.rules.append(saved)
                store.ruleDraft = nil
                Task {
                    if let a = store.account(email: saved.account) {
                        let n = await store.runRulesNow(for: a)
                        if n > 0 { store.showToast("Regelen ble brukt på \(n) e-poster i innboksen.") }
                    }
                }
            } onCancel: { store.ruleDraft = nil }
        }
        .sheet(item: $store.snoozeRequest) { req in
            LaterPickerSheet(title: "Utsett til", actionTitle: "Utsett") { date in
                Task { await store.snooze(uids: req.uids, until: date) }
            }
        }
        .overlay(alignment: .bottom) { SendStatusOverlay() }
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
        .confirmationDialog("Fjerne \(store.account?.email ?? "kontoen") fra SentIQ?", isPresented: $confirmSignOut) {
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
            Button("") {
                Task {
                    if store.selectedFolder.kind == .junk && !store.unified { await store.notSpamCurrent() }
                    else { await store.moveCurrentToJunk() }
                }
            }.keyboardShortcut("j", modifiers: [.command, .shift])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

// MARK: - Øverst: handlinger, søk og pilleknapper

struct TopBar: View {
    @EnvironmentObject var store: MailStore
    @AppStorage(Panels.contact) private var showContactPanel = true
    @AppStorage(AppDesign.iconRowKey) private var showIconRow = true
    @AppStorage(AppDesign.key) private var designRaw = AppDesign.ren.rawValue
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let blue = AppDesign.from(designRaw).blueTopBar
        let targets = store.actionUIDs
        let none = targets.isEmpty
        HStack(spacing: 2) {
            if !showIconRow {
                ToolIcon(icon: "square.and.pencil", help: "Ny e-post (⌘N)") { store.compose() }
                ToolIcon(icon: "arrow.clockwise", help: "Hent ny post (⌘R)", disabled: store.isLoading) {
                    Task { await store.refresh() }
                }
                .padding(.trailing, 8)
            }

            if store.isLoading { ProgressView().controlSize(.small).padding(.leading, 6) }

            Spacer(minLength: 12)

            if !showIconRow {
                ToolIcon(icon: "archivebox", help: "Arkiver (⌃⌘A)",
                         disabled: none || store.folder(.archive) == nil || store.selectedFolder.kind == .archive) {
                    Task { await store.archiveCurrent() }
                }
                ToolIcon(icon: "trash", help: "Slett (⌫)", disabled: none) { Task { await store.deleteCurrent() } }
                if store.selectedFolder.kind == .junk && !store.unified {
                    ToolIcon(icon: "tray.and.arrow.up", help: "Ikke spam – flytt til innboksen (⇧⌘J)", disabled: none) {
                        Task { await store.notSpamCurrent() }
                    }
                } else {
                    ToolIcon(icon: "xmark.bin", help: "Søppelpost (⇧⌘J)", disabled: none || !store.canMoveToJunk) {
                        Task { await store.moveCurrentToJunk() }
                    }
                }
                MoveMenuButton(uids: targets)
                SnoozeMenuButton(uids: targets)
                ToolIcon(icon: store.anyUnread(targets) || none ? "envelope.open" : "envelope.badge",
                         help: store.anyUnread(targets) || none ? "Merk som lest (⇧⌘U)" : "Merk som ulest (⇧⌘U)",
                         disabled: none) { Task { await store.toggleSeen(uids: targets) } }
                ToolIcon(icon: store.anyUnflagged(targets) || none ? "star" : "star.slash",
                         help: store.anyUnflagged(targets) || none ? "Merk med stjerne (⇧⌘L)" : "Fjern stjerne (⇧⌘L)",
                         disabled: none) { Task { await store.toggleFlagged(uids: targets) } }
            }

            Spacer(minLength: 12)

            if !store.scheduled.isEmpty {
                Button { store.showScheduledList = true } label: {
                    Label("\(store.scheduled.count) planlagt", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.accent)
                }
                .buttonStyle(.borderless)
                .help("E-post som sendes senere")
                .padding(.trailing, 6)
            }

            if !showIconRow {
                PillButton(title: "AI", icon: "sparkles", fill: Theme.mintSoft, tint: Theme.mint) {
                    store.showAssistant = true
                }
                .help("AI-assistent (⌘K)")
            }
            WindowPanelButtons()
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(blue ? Color(nsColor: NSColor(hex: 0x0F6CBD)) : Theme.canvas)
        .environment(\.colorScheme, blue ? .dark : colorScheme)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: blue ? 0 : 1) }
    }
}

/// Søkefeltet i lista, til høyre for mappenavnet. ⌘F hopper hit.
struct ListSearchField: View {
    @EnvironmentObject var store: MailStore
    @FocusState private var focused: Bool
    /// Rundere og litt høyere felt på øverste linje (utseendet «SentIQ»).
    var tall = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundColor(Theme.neutralText)
            TextField(tall ? "Søk i e-post …" : "Søk", text: $store.searchText)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { Task { await store.serverSearch(store.searchText) } }
            if !store.searchText.isEmpty {
                Button { store.searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(Theme.muted)
                }
                .buttonStyle(.plain)
            }
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, tall ? 11 : 8).padding(.vertical, tall ? 5 : 4)
        .frame(minWidth: 90, maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: tall ? 14 : 6).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: tall ? 14 : 6).stroke(focused ? Theme.accent : Theme.line, lineWidth: focused ? 1.5 : 1))
        .background(Button("") { focused = true }.keyboardShortcut("f").opacity(0))
        .help("Skriv for å filtrere lista. Trykk ↩ for å søke i hele mappen på serveren.")
    }
}

/// Avsenderpanel, ikonrad av/på og panelmeny – øverst til høyre i vinduet.
struct WindowPanelButtons: View {
    @AppStorage(Panels.contact) private var showContactPanel = true
    @AppStorage(Panels.overview) private var showOverview = true
    @AppStorage(AppDesign.iconRowKey) private var showIconRow = true

    var body: some View {
        HStack(spacing: 2) {
            ToolIcon(icon: showContactPanel ? "person.crop.circle.fill" : "person.crop.circle",
                     help: showContactPanel ? "Skjul avsenderpanelet (⌥⌘4)" : "Vis avsenderpanelet (⌥⌘4)") {
                showContactPanel.toggle()
            }
            ToolIcon(icon: showOverview ? "chart.bar.xaxis" : "chart.bar",
                     help: showOverview ? "Skjul oversikten (⌥⌘6)" : "Vis oversikten (⌥⌘6)") {
                showOverview.toggle()
            }
            ToolIcon(icon: showIconRow ? "menubar.rectangle" : "rectangle",
                     help: showIconRow ? "Skjul ikonraden (⌥⌘5)" : "Vis ikonraden (⌥⌘5)") {
                showIconRow.toggle()
            }
            Menu {
                PanelToggles()
                Divider()
                DesignMenuItems()
            } label: {
                Image(systemName: "rectangle.split.3x1")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.neutralText)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 32, height: 32)
            .help("Velg hvilke paneler som vises")
        }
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

// MARK: - Sidepanel med kontoer og mapper

struct FolderPane: View {
    @EnvironmentObject var store: MailStore
    @EnvironmentObject var updater: UpdateChecker
    @Binding var confirmSignOut: Bool
    /// Kontoer brukeren har lagt sammen (pila peker til høyre). Alle er foldet ut fra start.
    @State private var collapsedAccounts: Set<String> = []
    /// Kontoer der «Mapper»-seksjonen er lagt sammen.
    @State private var collapsedFolderSections: Set<String> = []
    /// Mapper med undermapper som er foldet ut. Nøkkel: «e-post|sti».
    @State private var expandedFolders: Set<String> = []
    @AppStorage(AppDesign.key) private var designRaw = AppDesign.ren.rawValue
    @Environment(\.colorScheme) private var colorScheme

    /// Utseendet «SentIQ»: marineblått sidepanel med logo, «Ny e-post» og kontoen nederst.
    private var navy: Bool { AppDesign.from(designRaw).navySidebar }
    private var muted: Color { navy ? Theme.navyMuted : Theme.muted }
    private var subtle: Color { navy ? Theme.navyIcon : Theme.neutralText }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if navy { brandHeader }
            HStack {
                Text("Kontoer")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(muted)
                Spacer()
                optionsMenu
            }
            .padding(.leading, 18).padding(.trailing, 12).padding(.top, 14).padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if store.accounts.count > 1 {
                        FolderRow(icon: "tray.2", title: "Alle innbokser",
                                  selected: store.unified && !store.unreadOnly && !store.smartViewActive,
                                  count: store.allInboxesUnread) {
                            Task { await store.showUnified() }
                        }
                        FolderRow(icon: "envelope.badge", title: "Alle uleste",
                                  selected: store.unified && store.unreadOnly,
                                  count: 0) {
                            Task { await store.showUnified(unreadOnly: true) }
                        }
                        .padding(.bottom, 8)
                    }
                    smartViewsSection
                    ForEach(store.accounts, id: \.email) { a in
                        accountSection(a)
                    }
                    Button { store.showAddAccount = true } label: {
                        Label("Legg til konto", systemImage: "plus")
                            .font(.system(size: 12.5))
                            .foregroundColor(subtle)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
                    .help("En ny versjon av SentIQ er klar. Klikk for å oppdatere.")
                }
                if navy { accountFooter } else { SecureStatusPill(host: store.account?.imapHost ?? "") }
            }
            .padding(.horizontal, navy ? 10 : 16).padding(.vertical, navy ? 10 : 14)
        }
        .background(navy ? Theme.navy : Theme.pane)
        .environment(\.navySidebar, navy)
        .environment(\.colorScheme, navy ? .dark : colorScheme)
    }

    // MARK: SentIQ-utseendet

    /// Logo og grønn «Ny e-post»-knapp øverst i det marineblå sidepanelet.
    private var brandHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 30, height: 30)
                Text("SentIQ")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundColor(Theme.navyText)
                Spacer()
            }
            Button { store.compose() } label: {
                Label("Ny e-post", systemImage: "square.and.pencil")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(Capsule().fill(LinearGradient(colors: [Theme.sentiqGreen, Theme.sentiqGreenDark],
                                                              startPoint: .top, endPoint: .bottom)))
                    .shadow(color: Theme.sentiqGreen.opacity(0.35), radius: 6, y: 2)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Skriv en ny e-post (⌘N)")
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
    }

    /// Kontoen som er i bruk, med tannhjul for Innstillinger, nederst i sidepanelet.
    private var accountFooter: some View {
        HStack(spacing: 10) {
            SenderAvatar(name: store.account?.label ?? "?", size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(store.account?.label ?? "Ingen konto")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Theme.navyText)
                    .lineLimit(1)
                HStack(spacing: 3) {
                    Image(systemName: "lock.fill").font(.system(size: 8)).foregroundColor(Theme.sentiqGreen)
                    Text(store.account?.email ?? "")
                        .font(.system(size: 10.5))
                        .foregroundColor(Theme.navyMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            Button { openSettingsWindow() } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.navyIcon)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Innstillinger (⌘,)")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05)))
        .help("Sikker forbindelse til \(store.account?.imapHost ?? "serveren") (TLS)")
    }

    // MARK: Visninger

    @ViewBuilder private var smartViewsSection: some View {
        let counts = store.smartViewCounts
        Text("Visninger")
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(muted)
            .padding(.leading, 10).padding(.top, 2).padding(.bottom, 2)
        ForEach(SmartView.allCases) { sv in
            FolderRow(icon: sv.icon, title: sv.title,
                      selected: store.smartViewActive && store.smartView == sv,
                      count: counts[sv] ?? (sv == .followUp ? FollowUpStore.shared.items.count : 0)) {
                Task { await store.showSmartView(sv) }
            }
            .help(sv.help)
        }
        if let snooze = store.snoozeFolder {
            FolderRow(icon: "clock", title: "Utsatt",
                      selected: !store.unified && store.selectedFolder == snooze,
                      count: 0) {
                store.smartView = nil
                Task { await store.select(folder: snooze) }
            }
            .help("E-post du har utsatt. Den kommer tilbake til innboksen på valgt tidspunkt.")
        }
        Color.clear.frame(height: 8)
    }

    // MARK: Kontoer

    private func isActive(_ a: Account) -> Bool { a.email == store.account?.email }

    private func folders(of a: Account) -> [MailFolder] {
        isActive(a) ? store.folders : (store.folderCache[a.email] ?? [])
    }

    private func count(_ f: MailFolder, in a: Account) -> Int {
        if isActive(a) {
            return f.kind == .inbox ? store.inboxUnread : (store.unreadCounts[f.path] ?? 0)
        }
        return store.otherUnreadCounts[a.email]?[f.path] ?? 0
    }

    private func open(_ f: MailFolder, in a: Account, unreadOnly: Bool = false) {
        store.unreadOnly = unreadOnly
        store.smartView = nil
        if isActive(a) {
            Task { await store.select(folder: f) }
        } else {
            Task { await store.switchAccount(to: a, folder: f) }
        }
    }

    @ViewBuilder private func accountSection(_ a: Account) -> some View {
        let active = isActive(a)
        let expanded = !collapsedAccounts.contains(a.email)
        let all = folders(of: a)
        let main = all.filter { $0.kind != .other }
        let others = all.filter { $0.kind == .other }
        let index = store.accounts.firstIndex { $0.email == a.email } ?? 0
        AccountHeaderRow(account: a, active: active, expanded: expanded,
                         unread: active ? store.inboxUnread : (store.otherInboxUnread[a.email] ?? 0)) {
            if collapsedAccounts.contains(a.email) { collapsedAccounts.remove(a.email) }
            else { collapsedAccounts.insert(a.email) }
        }
        .onDrag { NSItemProvider(object: (MailStore.accountDragPrefix + a.email) as NSString) }
        .modifier(AccountDropTarget(email: a.email))
        .contextMenu {
            Button("Flytt opp") { store.moveAccount(email: a.email, by: -1) }
                .disabled(index == 0)
            Button("Flytt ned") { store.moveAccount(email: a.email, by: 1) }
                .disabled(index >= store.accounts.count - 1)
            Divider()
            Button("Flytt øverst") { store.moveAccount(email: a.email, to: 0) }
                .disabled(index == 0)
            Button("Flytt nederst") { store.moveAccount(email: a.email, to: store.accounts.count - 1) }
                .disabled(index >= store.accounts.count - 1)
        }
        if expanded {
            VStack(alignment: .leading, spacing: 1) {
                if all.isEmpty {
                    Text("Henter mapper …")
                        .font(.system(size: 12))
                        .foregroundColor(muted)
                        .padding(.leading, 22).padding(.vertical, 4)
                }
                ForEach(main) { f in
                    folderRow(f, in: a, depth: 0)
                    if f.kind == .inbox {
                        FolderRow(icon: "envelope.badge", title: "Uleste",
                                  selected: active && !store.unified && store.selectedFolder.kind == .inbox && store.unreadOnly,
                                  count: 0) {
                            open(f, in: a, unreadOnly: true)
                        }
                    }
                }
                if !others.isEmpty {
                    let sectionCollapsed = collapsedFolderSections.contains(a.email)
                    Button {
                        if sectionCollapsed { collapsedFolderSections.remove(a.email) }
                        else { collapsedFolderSections.insert(a.email) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .rotationEffect(.degrees(sectionCollapsed ? 0 : 90))
                                .frame(width: 14)
                            Text("Mapper")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                        }
                        .foregroundColor(muted)
                        .padding(.top, 12).padding(.bottom, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(sectionCollapsed ? "Vis mappene" : "Skjul mappene")
                    if !sectionCollapsed {
                        ForEach(others.filter { parentPath($0, among: others) == nil }) { f in
                            folderTree(f, in: a, among: others, depth: 0)
                        }
                    }
                }
            }
            .padding(.leading, 8)
            .padding(.bottom, 10)
        }
    }

    // MARK: Mapper og undermapper

    /// Nærmeste mappe over denne («Jobb» for «Jobb/Kunder»). Både / og . brukes som skille av ulike servere.
    private func parentPath(_ f: MailFolder, among list: [MailFolder]) -> String? {
        list.map(\.path)
            .filter { p in p != f.path && (f.path.hasPrefix(p + "/") || f.path.hasPrefix(p + ".")) }
            .max { $0.count < $1.count }
    }

    private func shortName(_ f: MailFolder, among list: [MailFolder]) -> String {
        guard let p = parentPath(f, among: list) else { return f.displayName }
        let full = MailFolder.decodeModifiedUTF7(f.path)
        let parent = MailFolder.decodeModifiedUTF7(p)
        return full.count > parent.count + 1 ? String(full.dropFirst(parent.count + 1)) : f.displayName
    }

    private func folderTree(_ f: MailFolder, in a: Account, among list: [MailFolder], depth: Int) -> AnyView {
        let kids = list.filter { parentPath($0, among: list) == f.path }
        let key = a.email + "|" + f.path
        let isOpen = expandedFolders.contains(key)
        return AnyView(VStack(alignment: .leading, spacing: 1) {
            folderRow(f, in: a, depth: depth, title: shortName(f, among: list), disclosure: kids.isEmpty ? nil : isOpen)
            if isOpen {
                ForEach(kids) { folderTree($0, in: a, among: list, depth: depth + 1) }
            }
        })
    }

    private func folderRow(_ folder: MailFolder, in a: Account, depth: Int,
                           title: String? = nil, disclosure: Bool? = nil) -> some View {
        let key = a.email + "|" + folder.path
        let active = isActive(a)
        return FolderRow(icon: folder.icon,
                         title: title ?? folder.displayName,
                         depth: depth,
                         selected: active && !store.unified && folder == store.selectedFolder
                            && !(folder.kind == .inbox && (store.unreadOnly || store.smartViewActive)),
                         count: count(folder, in: a),
                         disclosure: disclosure,
                         onDisclosure: {
                             if expandedFolders.contains(key) { expandedFolders.remove(key) }
                             else { expandedFolders.insert(key) }
                         }) {
            open(folder, in: a)
        }
        .modifier(FolderDropTarget(folder: folder, enabled: active))
        .contextMenu {
            FolderContextMenu(folder: folder, active: active) { open(folder, in: a) }
        }
    }

    private var optionsMenu: some View {
        Menu {
            Button("Legg til konto …") { store.showAddAccount = true }
            Divider()
            Button("Ikke last ned bilder automatisk lenger") { store.resetImageChoices() }
                .disabled(!store.imagesAlwaysAll && store.imagesSenders.isEmpty && store.imagesDomains.isEmpty)
            Divider()
            Button("Fjern \(store.account?.email ?? "kontoen") …", role: .destructive) { confirmSignOut = true }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 14))
                .foregroundColor(subtle)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Kontoinnstillinger")
    }
}

/// Kontooverskriften tar imot en annen konto som dras dit: den legges på denne kontoens plass.
private struct AccountDropTarget: ViewModifier {
    @EnvironmentObject var store: MailStore
    let email: String
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                Rectangle().fill(Theme.accent).frame(height: 2).opacity(targeted ? 1 : 0)
            }
            .onDrop(of: [UTType.plainText], isTargeted: $targeted) { providers in
                guard let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    guard let text = object as? String, text.hasPrefix(MailStore.accountDragPrefix) else { return }
                    let dragged = String(text.dropFirst(MailStore.accountDragPrefix.count))
                    DispatchQueue.main.async {
                        guard dragged != email,
                              let to = store.accounts.firstIndex(where: { $0.email == email }) else { return }
                        withAnimation(.easeInOut(duration: 0.15)) { store.moveAccount(email: dragged, to: to) }
                    }
                }
                return true
            }
    }
}

/// Én konto i sidepanelet. Klikk bytter til kontoen, eller folder mappene inn og ut.
private struct AccountHeaderRow: View {
    let account: Account
    let active: Bool
    let expanded: Bool
    let unread: Int
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.navySidebar) private var navy

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .foregroundColor(navy ? Theme.navyMuted : Theme.muted)
                    .frame(width: 14)
                SenderAvatar(name: account.label, size: 20)
                Text(account.email)
                    .font(.system(size: 12, weight: active ? .semibold : .regular))
                    .foregroundColor(navy ? (active ? Theme.navyText : Theme.navyIcon) : (active ? .primary : Theme.neutralText))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if unread > 0 && !expanded {
                    CountBadge(count: unread)
                }
            }
            .padding(.horizontal, 4).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? (navy ? Theme.navyHover : Theme.hover) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(active ? (expanded ? "Skjul mappene" : "Vis mappene") : "Bytt til \(account.email)")
    }
}

private struct CountBadge: View {
    let count: Int
    /// I det marineblå sidepanelet er merket grønt for valgt mappe og dempet for de andre.
    var highlight = true
    @Environment(\.navySidebar) private var navy

    var body: some View {
        Text("\(count)")
            .font(.system(size: 10.5, weight: .bold))
            .foregroundColor(navy && !highlight ? Theme.navyIcon : .white)
            .padding(.horizontal, navy ? 7 : 6).padding(.vertical, navy ? 2 : 1)
            .background(Capsule().fill(navy ? (highlight ? Theme.sentiqGreen : Theme.navyBadge) : Theme.accent))
    }
}

/// Sant inne i det marineblå sidepanelet (utseendet «SentIQ»).
private struct NavySidebarKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var navySidebar: Bool {
        get { self[NavySidebarKey.self] }
        set { self[NavySidebarKey.self] = newValue }
    }
}

struct FolderRow: View {
    let icon: String
    let title: String
    var depth = 0
    let selected: Bool
    let count: Int
    /// nil: ingen undermapper. true/false: foldet ut/inn.
    var disclosure: Bool? = nil
    var onDisclosure: () -> Void = {}
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.navySidebar) private var navy

    var body: some View {
        HStack(spacing: 0) {
            if let open = disclosure {
                Button(action: onDisclosure) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .foregroundColor(navy ? Theme.navyMuted : Theme.muted)
                        .frame(width: 14, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(open ? "Skjul undermapper" : "Vis undermapper")
            } else {
                Color.clear.frame(width: 14, height: 1)
            }
            Button(action: action) {
                HStack(spacing: 9) {
                    Image(systemName: icon)
                        .font(.system(size: 12.5))
                        .frame(width: 20)
                        .foregroundColor(navy ? (selected ? Theme.navyText : Theme.navyIcon) : (selected ? Theme.accent : Theme.neutralText))
                    Text(title)
                        .fontWeight(selected ? .semibold : .regular)
                        .foregroundColor(navy ? Theme.navyText : (selected ? Theme.accent : .primary))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if count > 0 { CountBadge(count: count, highlight: selected) }
                }
                .font(.system(size: navy ? 13 : 12.5))
                .padding(.horizontal, 8).padding(.vertical, navy ? 6 : 5)
                .background(RoundedRectangle(cornerRadius: navy ? 8 : 6)
                    .fill(navy ? (selected ? Theme.navyRaised : (hovering ? Theme.navyHover : Color.clear))
                               : (selected ? Theme.accentSoft : (hovering ? Theme.hover : Color.clear))))
                .overlay(alignment: .leading) {
                    if navy && selected {
                        Capsule().fill(Theme.sentiqGreen).frame(width: 3).padding(.vertical, 5)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
        }
        .padding(.leading, CGFloat(depth) * 14)
    }
}

// MARK: - E-postliste

struct MessageListPane: View {
    @EnvironmentObject var store: MailStore
    @AppStorage(Triage.badgesKey) private var showPriority = true
    @AppStorage(AppDesign.iconRowKey) private var showIconRow = true
    @AppStorage(AppDesign.key) private var designRaw = AppDesign.ren.rawValue
    /// «SentIQ» med ikonrad: søkefeltet ligger på øverste linje i stedet for over lista.
    private var searchOnTop: Bool { showIconRow && AppDesign.from(designRaw).navySidebar }

    private var unreadInFolder: Int {
        if store.unified { return store.allInboxesUnread }
        if store.selectedFolder.kind == .inbox { return store.inboxUnread }
        // Mapper som ikke telles på serveren (Sendt, Papirkurv, arkiv …): tell det som er lastet inn.
        return store.unreadCounts[store.selectedFolder.path] ?? store.messages.lazy.filter { !$0.seen }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.listTitle)
                        .font(.system(size: AppDesign.current.navySidebar ? 20 : 15, weight: .bold))
                        .lineLimit(1)
                    Text(unreadInFolder == 0 ? "Ingen uleste" : (unreadInFolder == 1 ? "1 ulest" : "\(unreadInFolder) uleste"))
                        .font(.system(size: 11))
                        .foregroundColor(Theme.neutralText)
                }
                .layoutPriority(1)
                if searchOnTop {
                    Spacer(minLength: 0)
                } else {
                    ListSearchField()
                    SearchFilterButton()
                }
                Button { store.threadsEnabled.toggle() } label: {
                    Image(systemName: store.threadsEnabled ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
                        .font(.system(size: 13))
                        .foregroundColor(store.threadsEnabled ? Theme.accent : Theme.neutralText)
                }
                .buttonStyle(.borderless)
                .help(store.threadsEnabled ? "Vis hver e-post for seg" : "Samle e-post i samtaler")
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
            ListFilterChips()
            Divider()

            AIFilterBanner()
            CategoryBar()
            let groups = store.listGroups(store.visibleMessages)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groups, id: \.title) { group in
                            Text(group.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(Theme.muted)
                                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.pane)
                            ForEach(group.messages) { msg in
                                let thread = store.threadMembers(of: msg.uid).compactMap { store.message($0) }
                                MessageRow(message: ThreadRowInfo.combined(msg, thread),
                                           assessment: store.assessment(for: msg),
                                           showRecipient: store.showsRecipients,
                                           selected: store.isRowSelected(msg.uid),
                                           threadCount: thread.count,
                                           people: ThreadRowInfo.people(thread, recipients: store.showsRecipients),
                                           accountTag: store.unified ? store.account(email: msg.accountEmail)?.label : nil,
                                           snoozedUntil: store.snoozedUntil(msg),
                                           priority: showPriority ? store.priority(of: msg) : nil,
                                           reminder: FollowUpStore.shared.item(for: msg.messageID)?.due)
                                    .equatable()   // rader som ikke er endret, tegnes ikke på nytt
                                    .id(msg.uid)
                                    // Én trykk-handling som ser på klikktallet selv. Med to separate (count: 2 og 1)
                                    // venter SwiftUI på dobbeltklikk-tiden før et vanlig klikk virker, og lista føles treg.
                                    .onTapGesture {
                                        if (NSApp.currentEvent?.clickCount ?? 1) >= 2 {
                                            store.selection = [msg.uid]
                                            store.selectedUID = msg.uid
                                            MessageWindows.open(uid: msg.uid, subject: msg.subject,
                                                                folder: store.selectedFolder, store: store)
                                            return
                                        }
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
                    .padding(.bottom, 12)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: store.selectedUID) { uid in
                    if let uid { proxy.scrollTo(store.rowUID(for: uid)) }
                }
            }
            .overlay {
                if store.isLoading && store.messages.isEmpty {
                    ProgressView("Henter post …")
                } else if store.messages.isEmpty {
                    Text(store.unified ? "Ingen e-post i innboksene" : "Ingen e-post i denne mappen").foregroundColor(.secondary)
                } else if store.visibleMessages.isEmpty {
                    Text("Ingen treff").foregroundColor(.secondary)
                }
            }
        }
        .background(Theme.canvas)
    }
}

/// Raden tegnes bare på nytt når noe av det den viser er endret (ikke ved hver endring i appen).
extension MessageRow: Equatable {
    static func == (a: MessageRow, b: MessageRow) -> Bool {
        a.message == b.message && a.assessment == b.assessment && a.showRecipient == b.showRecipient
            && a.selected == b.selected && a.threadCount == b.threadCount && a.people == b.people
            && a.accountTag == b.accountTag && a.snoozedUntil == b.snoozedUntil
            && a.priority == b.priority && a.reminder == b.reminder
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
    /// Antall e-poster i samtalen (1 = ingen samtale).
    var threadCount = 1
    /// Navnene i samtalen («Ola, Kari, deg»). Tom = avsenderen.
    var people = ""
    /// Kontoen e-posten kom til (bare i «Alle innbokser»).
    var accountTag: String? = nil
    /// Når en utsatt e-post kommer tilbake (vises i «Utsatt»).
    var snoozedUntil: Date? = nil
    /// Prioritet (merket «P1 Høy», «P2 Middels» eller «P3 Lav»).
    var priority: Priority? = nil
    /// Påminnelse satt på e-posten.
    var reminder: Date? = nil
    @State private var hovering = false
    @AppStorage(AppDesign.key) private var designRaw = AppDesign.ren.rawValue
    @AppStorage(PreviewLines.key) private var previewLines = PreviewLines.standard

    private var design: AppDesign { AppDesign.from(designRaw) }
    private var compact: Bool { design.compact }
    private var lines: Int { max(0, min(previewLines, PreviewLines.max)) }
    private var solid: Bool { selected && design.solidSelection }

    private var person: String {
        if !people.isEmpty { return people }
        return showRecipient ? "Til: " + MIME.displayName(from: message.to) : MIME.displayName(from: message.from)
    }

    private var primary: Color { solid ? .white : .primary }
    private var secondary: Color { solid ? Color.white.opacity(0.85) : Theme.neutralText }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // Venstre kolonne: blå prikk for ulest, ellers stjerne.
            ZStack {
                if !message.seen {
                    Circle().fill(solid ? Color.white : Theme.accent).frame(width: 9, height: 9)
                } else if message.flagged {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10))
                        .foregroundColor(Theme.folderColor(.flagged))
                }
            }
            .frame(width: 14, height: compact ? 16 : 18)
            .padding(.top, compact ? 4 : 10)

            if design.showsAvatars {
                SenderAvatar(name: showRecipient ? MIME.displayName(from: message.to) : MIME.displayName(from: message.from),
                             suspicious: assessment.level == .suspicious,
                             size: compact ? 24 : 34)
                    .padding(.top, compact ? 1 : 2)
            }

            VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if assessment.level == .suspicious {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(Theme.warn)
                            .help("Mistenkelig avsender")
                    }
                    Text(person)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if threadCount > 1 {
                        Text("\(threadCount)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(secondary)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().stroke(secondary.opacity(0.6), lineWidth: 1))
                            .help("\(threadCount) e-poster i samtalen")
                    }
                    Spacer(minLength: 4)
                    if let reminder {
                        Image(systemName: "bell.fill")
                            .font(.system(size: 9.5))
                            .foregroundColor(solid ? .white : Theme.accent)
                            .help("Påminnelse \(LaterTimes.describe(reminder))")
                    }
                    if let priority {
                        PriorityBadge(priority: priority, compact: compact)
                    }
                    if message.flagged && !message.seen {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundColor(Theme.folderColor(.flagged))
                    }
                    if let d = message.date {
                        Text(Self.format(d))
                            .font(.system(size: 11))
                            .foregroundColor(secondary)
                            .fixedSize()
                    }
                }
                if compact {
                    (Text(message.subject.isEmpty ? "(uten emne)" : message.subject)
                        .font(.system(size: 12, weight: message.seen ? .regular : .semibold))
                        .foregroundColor(message.seen || solid ? primary : Theme.accentText)
                     + Text(message.preview.isEmpty || lines == 0 ? "" : "   " + message.preview)
                        .font(.system(size: 11.5))
                        .foregroundColor(secondary))
                        .lineLimit(Swift.max(1, lines))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(message.subject.isEmpty ? "(uten emne)" : message.subject)
                        .font(.system(size: 12, weight: message.seen ? .regular : .semibold))
                        .foregroundColor(primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !message.preview.isEmpty && lines > 0 {
                        Text(message.preview)
                            .font(.system(size: 11.5))
                            .foregroundColor(secondary)
                            .lineLimit(lines)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let snoozedUntil {
                    Label("Tilbake \(LaterTimes.describe(snoozedUntil))", systemImage: "clock")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(Theme.accent)
                        .padding(.top, 1)
                }
                if let accountTag {
                    HStack(spacing: 4) {
                        Circle().fill(Theme.avatarColor(for: accountTag)).frame(width: 6, height: 6)
                        Text(accountTag)
                            .font(.system(size: 10.5))
                            .foregroundColor(secondary)
                            .lineLimit(1)
                    }
                    .padding(.top, 1)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, compact ? 6 : 8).padding(.trailing, compact ? 12 : 14).padding(.vertical, compact ? 5 : 9)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(solid ? Theme.accent : (selected ? Theme.selection : (hovering ? Theme.hover : Theme.canvas)))
        .overlay(alignment: .leading) {
            if selected && !solid { Rectangle().fill(Theme.accent).frame(width: 3) }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.line).frame(height: 1)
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
            } else if store.threadsEnabled && store.conversation.count > 1 {
                VStack(spacing: 0) {
                    ConversationHeader()
                    if store.isLoadingMessage {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let m = store.currentMessage {
                        MessageDetailView(message: m, assessment: store.assessment(for: m), showSubject: false)
                            .id(m.messageID + "\(store.selectedUID ?? 0)")
                    } else {
                        Spacer()
                    }
                }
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
        .background(Theme.pane)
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
    /// false når emnet allerede står over samtalen.
    var showSubject = true
    @State private var plainTextOnly: Bool
    @AppStorage(AIDraftSettings.key) private var aiDraft = true
    @AppStorage(AIDraftSettings.actionsKey) private var aiActions = true

    init(message: MessageBody, assessment: SafetyAssessment,
         windowUID: UInt32? = nil, windowFolder: MailFolder? = nil, closeWindow: (() -> Void)? = nil,
         showSubject: Bool = true) {
        self.message = message
        self.showSubject = showSubject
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
                if await store.move(uid: uid, from: folder, to: kind) {
                    if kind == .junk { SpamFilter.shared.learn(message, spam: true) }
                    closeWindow?()
                }
                else if store.errorMessage != nil { MessageWindows.focusMain() }
            }
        } else if kind == .junk {
            Task { await store.moveCurrentToJunk() }
        } else if kind == .trash {
            Task { await store.deleteCurrent() }
        }
    }

    /// Ligger e-posten i søppelpost?
    private var inJunk: Bool {
        if let f = windowFolder { return f.kind == .junk }
        return !store.unified && store.selectedFolder.kind == .junk
    }

    private func notSpam() {
        if let uid = windowUID, let folder = windowFolder {
            Task {
                if await store.move(uid: uid, from: folder, to: .inbox, missing: "Fant ikke innboksen.") {
                    SpamFilter.shared.learn(message, spam: false)
                    closeWindow?()
                } else if store.errorMessage != nil { MessageWindows.focusMain() }
            }
        } else {
            Task { await store.notSpamCurrent() }
        }
    }

    private var showImagesBanner: Bool {
        !plainTextOnly && message.html != nil && !imagesAllowed
            && MessageAnalysis.blockedImages(in: message) > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showSubject {
                Text(message.subject.isEmpty ? "(uten emne)" : message.subject)
                    .font(.system(size: 19, weight: .semibold))
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 10)
            }

            messageCard
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                .padding(.horizontal, 14)

            if aiActions {
                SuggestedActionsBar(message: message, inWindow: inWindow)
                    .padding(.horizontal, 14).padding(.top, 10)
            }
            if !inWindow && aiDraft && store.likelyNeedsReply(message) {
                AIDraftPanel(message: message)
                    .padding(.horizontal, 14).padding(.top, 10)
            }
            if !inWindow {
                QuickReplyBox(message: message)
                    .padding(.horizontal, 14).padding(.top, 10)
            }
            Color.clear.frame(height: 14)
        }
        .background(inWindow ? Theme.canvas : Theme.pane)
    }

    private var messageCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 14)
            if inJunk {
                JunkBanner(reason: SpamFilter.shared.log.first { !message.messageID.isEmpty && $0.messageID == message.messageID }?.reason,
                           onNotSpam: notSpam)
                    .padding(.horizontal, 20).padding(.bottom, 10)
            } else if assessment.level == .suspicious {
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
            if let sec = message.security {
                VStack(alignment: .leading, spacing: 3) { SecurityBadge(info: sec) }
                    .padding(.horizontal, 20).padding(.top, 8)
            }
            if let ics = message.calendar, let invite = CalendarInvite.parse(ics) {
                InviteCard(invite: invite, message: message)
                    .padding(.horizontal, 20).padding(.top, 10)
            }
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
                if !inWindow && store.selectedFolder.kind == .drafts && !store.unified {
                    IconButton(icon: "square.and.pencil", help: "Fortsett å skrive på utkastet") {
                        store.editDraft(message)
                    }
                }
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
        HStack(alignment: .center, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(message.attachments) { a in
                        HStack(spacing: 0) {
                            Button { AttachmentOpener.open(a) } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: AttachmentSaver.icon(for: a)).foregroundColor(Theme.accent)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(a.filename).font(.system(size: 12)).lineLimit(1)
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(a.size), countStyle: .file))
                                            .font(.system(size: 10.5)).foregroundColor(Theme.neutralText)
                                    }
                                }
                                .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Klikk for å åpne vedlegget. Høyreklikk for flere valg.")
                            Button { AttachmentOpener.quickLook(a) } label: {
                                Image(systemName: "eye")
                                    .foregroundColor(Theme.neutralText)
                                    .frame(width: 22, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Hurtigvisning")
                            Button { AttachmentSaver.save(a) } label: {
                                Image(systemName: "arrow.down.circle")
                                    .foregroundColor(Theme.neutralText)
                                    .frame(width: 24, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Lagre vedlegget …")
                            .padding(.trailing, 4)
                        }
                        .background(RoundedRectangle(cornerRadius: 4).stroke(Theme.line))
                        .contextMenu {
                            Button("Åpne") { AttachmentOpener.open(a) }
                            Button("Hurtigvisning") { AttachmentOpener.quickLook(a) }
                            Divider()
                            Button("Lagre som …") { AttachmentSaver.save(a) }
                            if message.attachments.count > 1 {
                                Button("Lagre alle vedlegg …") { AttachmentSaver.saveAll(message.attachments) }
                            }
                        }
                    }
                }
                .padding(1)
            }
            if message.attachments.count > 1 {
                Button { AttachmentSaver.saveAll(message.attachments) } label: {
                    Label("Lagre alle", systemImage: "square.and.arrow.down.on.square")
                        .font(.system(size: 12))
                }
                .help("Lagre alle \(message.attachments.count) vedleggene i en mappe du velger")
            }
        }
        .padding(.horizontal, 20).padding(.top, 10)
    }

    @ViewBuilder private var content: some View {
        if let html = message.html, !plainTextOnly {
            SafeHTMLView(html: html, allowRemoteImages: imagesAllowed)
                .id(imagesAllowed)
        } else {
            ScrollView {
                Text(MessageAnalysis.text(of: message))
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
        let blocked = MessageAnalysis.blockedImages(in: message)
        let imagesText = blocked == 0 ? "Ingen sporing funnet"
            : (imagesAllowed ? "Bilder lastet ned" : "\(blocked) eksterne bilder blokkert")
        return HStack(spacing: 16) {
            CheckLine(text: "Hentet kryptert", color: Theme.good)
            if blocked > 0 && !plainTextOnly {
                ImagesChoiceMenu(message: message, title: imagesText, allowed: imagesAllowed,
                                 suspicious: assessment.level == .suspicious)
            } else {
                CheckLine(text: imagesText, color: Theme.good)
            }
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

/// Over e-post i søppelpost: hvorfor den havnet der, og «Ikke spam».
struct JunkBanner: View {
    let reason: String?
    let onNotSpam: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "xmark.bin.fill")
                .foregroundColor(Theme.neutralText)
            VStack(alignment: .leading, spacing: 4) {
                Text("Denne e-posten ligger i søppelpost.")
                    .fontWeight(.semibold)
                if let reason, !reason.isEmpty {
                    Text("Spamfilteret flyttet den hit: " + reason)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Ikke spam – flytt til innboksen", action: onNotSpam)
                    .buttonStyle(.link)
                    .padding(.top, 2)
                Text("Filteret lærer av det du velger, og flytter ikke e-post fra denne avsenderen igjen.")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.neutralText)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12.5))
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.line.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.line))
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

/// Hvilke paneler som vises. Lagres mellom oppstarter.
enum Panels {
    static let folders = "panel.folders.v1"
    static let list = "panel.list.v1"
    static let reader = "panel.reader.v1"
    static let contact = "contactPanel.v1"
    static let overview = "panel.overview.v1"
}

/// Av/på for panelene. Brukes både i «Vis»-menyen og i knappen i verktøylinja.
struct PanelToggles: View {
    @AppStorage(Panels.folders) private var showFolders = true
    @AppStorage(Panels.list) private var showList = true
    @AppStorage(Panels.reader) private var showReader = true
    @AppStorage(Panels.contact) private var showContact = true
    @AppStorage(Panels.overview) private var showOverview = true
    var withShortcuts = false

    var body: some View {
        toggle("Kontoer og mapper", $showFolders, "1")
        toggle("E-postliste", $showList, "2")
        toggle("Lesefelt", $showReader, "3")
        toggle("Avsenderpanel", $showContact, "4")
        toggle("Oversikt (AI-dashbord)", $showOverview, "6")
        Divider()
        Button("Vis alle panelene") {
            showFolders = true; showList = true; showReader = true; showContact = true; showOverview = true
        }
    }

    @ViewBuilder private func toggle(_ title: String, _ on: Binding<Bool>, _ key: Character) -> some View {
        if withShortcuts {
            Toggle(title, isOn: on).keyboardShortcut(KeyEquivalent(key), modifiers: [.command, .option])
        } else {
            Toggle(title, isOn: on)
        }
    }
}

/// Hvor mange linjer forhåndsvisning hver e-post viser i lista (Innstillinger → Generelt).
enum PreviewLines {
    static let key = "previewLines.v1"
    static let standard = 2
    static let max = 5
    static func title(_ n: Int) -> String { n == 0 ? "Ingen" : n == 1 ? "1 linje" : "\(n) linjer" }
}
