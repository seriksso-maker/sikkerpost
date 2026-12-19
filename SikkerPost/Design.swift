import SwiftUI
import AppKit

/// Utseendene Steinar kan velge mellom (Innstillinger og Vis-menyen).
enum AppDesign: String, CaseIterable, Identifiable {
    /// Luftig, initialer i lista, ikonrad med tekst under ikonene.
    case ren
    /// Outlook-aktig: små rader, mange e-poster på skjermen, ikonrad med tekst ved siden av.
    case tett
    /// Som «Ren Mac», men alltid mørk, og ikonraden har bare ikoner.
    case mork
    /// Som før 1.13: ingen navnebobler, valgt e-post helt blå.
    case klassisk
    /// Grønn aksent og rolige grønngrå flater.
    case skog
    /// Varme, papiraktige farger med terrakotta-aksent.
    case sand
    /// Tett og alltid mørk, med fiolett aksent.
    case natt
    /// Outlook-aktig: blått felt øverst, Outlook-blå farger, tette rader og ikonrad med tekst ved siden av.
    case outlook
    /// Mørkt dashbord med oransje aksent (AI-oversikten).
    case glod
    /// Marineblått sidepanel med SentIQ-logo, grønn «Ny e-post»-knapp og lyst arbeidsområde.
    case sentiq

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ren: return "Ren Mac"
        case .tett: return "Tett og effektiv"
        case .mork: return "Mørk modus"
        case .klassisk: return "Klassisk blå"
        case .skog: return "Skog (grønn)"
        case .sand: return "Sand (varm)"
        case .natt: return "Natt kompakt"
        case .outlook: return "Outlook"
        case .glod: return "Glød (mørk, oransje)"
        case .sentiq: return "SentIQ (marineblå)"
        }
    }

    enum IconStyle { case labelsBelow, labelsBeside, iconsOnly }

    var iconStyle: IconStyle {
        switch self {
        case .ren, .skog, .sand, .klassisk: return .labelsBelow
        case .tett, .outlook, .glod, .sentiq: return .labelsBeside
        case .mork, .natt: return .iconsOnly
        }
    }

    /// Små rader med emne og forhåndsvisning på én linje.
    var compact: Bool { self == .tett || self == .natt || self == .outlook }
    /// Blått felt øverst i vinduet (som Outlook).
    var blueTopBar: Bool { self == .outlook }
    /// Navneboble i lista.
    var showsAvatars: Bool { self != .klassisk }
    /// Valgt rad helt farget med hvit tekst (ellers myk farge).
    var solidSelection: Bool { self == .klassisk }
    /// Mørkt marineblått sidepanel med logo, «Ny e-post»-knapp og konto nederst.
    var navySidebar: Bool { self == .sentiq }
    var forcedDark: Bool { self == .mork || self == .natt || self == .glod }

    static let key = "design.v1"
    static let iconRowKey = "iconRow.v1"

    static func from(_ raw: String) -> AppDesign { AppDesign(rawValue: raw) ?? .ren }
    /// Utseendet som er valgt. Leses av alle fargene hver gang noe tegnes, så det huskes
    /// og leses bare på nytt når innstillingene endres.
    static var current: AppDesign {
        _ = defaultsObserver
        if let c = cachedCurrent { return c }
        let d = from(UserDefaults.standard.string(forKey: key) ?? "")
        cachedCurrent = d
        return d
    }
    private static var cachedCurrent: AppDesign?
    private static let defaultsObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in AppDesign.cachedCurrent = nil }

    /// «Mørk modus» og «Natt kompakt» tvinger mørkt utseende. De andre følger innstillingen på Mac-en.
    static func applyAppearance(_ raw: String) {
        cachedCurrent = nil
        NSApp.appearance = from(raw).forcedDark ? NSAppearance(named: .darkAqua) : nil
    }
}

/// Valg av utseende og ikonrad. Brukes i Vis-menyen.
struct DesignMenuItems: View {
    @AppStorage(AppDesign.key) private var design = AppDesign.ren.rawValue
    @AppStorage(AppDesign.iconRowKey) private var iconRow = true
    var withShortcuts = false

    var body: some View {
        Picker("Utseende", selection: $design) {
            ForEach(AppDesign.allCases) { d in Text(d.title).tag(d.rawValue) }
        }
        if withShortcuts {
            Toggle("Vis ikonrad", isOn: $iconRow)
                .keyboardShortcut("5", modifiers: [.command, .option])
        } else {
            Toggle("Vis ikonrad", isOn: $iconRow)
        }
    }
}

// MARK: - Ikonrad

/// Raden med store knapper under søkefeltet. Kan skjules med knappen øverst til høyre, Vis-menyen (⌥⌘5) eller i Innstillinger.
struct IconRow: View {
    @EnvironmentObject var store: MailStore
    @AppStorage(AppDesign.key) private var designRaw = AppDesign.ren.rawValue
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let style = AppDesign.from(designRaw).iconStyle
        let blue = AppDesign.from(designRaw).blueTopBar
        let c: (Color) -> Color = { blue ? .white : $0 }
        let targets = store.actionUIDs
        let none = targets.isEmpty
        let noMessage = store.currentMessage == nil || store.selection.count > 1
        let inJunk = store.selectedFolder.kind == .junk && !store.unified
        HStack(spacing: style == .labelsBeside ? 1 : 2) {
            IconRowItem(title: "Ny e-post", icon: "square.and.pencil", color: c(Theme.accent), style: style) { store.compose() }
            IconRowItem(title: "Hent", icon: "arrow.clockwise", color: c(Theme.accent), style: style, disabled: store.isLoading) {
                Task { await store.refresh() }
            }
            IconRowSeparator(style: style)
            IconRowItem(title: "Svar", icon: "arrowshape.turn.up.left", color: c(Theme.accent), style: style, disabled: noMessage) { store.reply() }
            IconRowItem(title: "Svar alle", icon: "arrowshape.turn.up.left.2", color: c(Theme.accent), style: style, disabled: noMessage) { store.replyAll() }
            IconRowItem(title: "Videresend", icon: "arrowshape.turn.up.right", color: c(Theme.accent), style: style, disabled: noMessage) { store.forward() }
            IconRowSeparator(style: style)
            IconRowItem(title: "Arkiver", icon: "archivebox", color: c(Theme.folderColor(.archive)), style: style,
                        disabled: none || store.folder(.archive) == nil || store.selectedFolder.kind == .archive) {
                Task { await store.archiveCurrent() }
            }
            IconRowItem(title: "Slett", icon: "trash", color: c(Theme.folderColor(.trash)), style: style, disabled: none) {
                Task { await store.deleteCurrent() }
            }
            if inJunk {
                IconRowItem(title: "Ikke spam", icon: "tray.and.arrow.up", color: c(Theme.good), style: style, disabled: none) {
                    Task { await store.notSpamCurrent() }
                }
            } else {
                IconRowItem(title: "Søppelpost", icon: "xmark.bin", color: c(Theme.folderColor(.junk)), style: style,
                            disabled: none || !store.canMoveToJunk) {
                    Task { await store.moveCurrentToJunk() }
                }
            }
            IconRowItem(title: "Flytt", icon: "folder", color: c(Theme.folderColor(.other)), style: style,
                        disabled: none || store.unified) {
                let items: [(String, () -> Void)] = store.folders.filter { $0 != store.selectedFolder }.map { f in
                    let run: () -> Void = { _ = Task { await store.move(uids: targets, to: f) } }
                    return (f.displayName, run)
                }
                PopUpMenu.show(items)
            }
            IconRowSeparator(style: style)
            IconRowItem(title: store.anyUnread(targets) || none ? "Lest" : "Ulest",
                        icon: store.anyUnread(targets) || none ? "envelope.open" : "envelope.badge",
                        color: c(Theme.neutralText), style: style, disabled: none) {
                Task { await store.toggleSeen(uids: targets) }
            }
            IconRowItem(title: "Stjerne", icon: store.anyUnflagged(targets) || none ? "star" : "star.slash",
                        color: c(Theme.folderColor(.flagged)), style: style, disabled: none) {
                Task { await store.toggleFlagged(uids: targets) }
            }
            IconRowItem(title: "Utsett", icon: "clock", color: c(Theme.folderColor(.sent)), style: style, disabled: none) {
                var items: [(String, () -> Void)] = LaterTimes.snoozeChoices().map { c in
                    let run: () -> Void = { _ = Task { await store.snooze(uids: targets, until: c.date) } }
                    return ("\(c.title) (\(LaterTimes.describe(c.date)))", run)
                }
                items.append(("Velg dag og tid …", { store.snoozeRequest = SnoozeRequest(uids: targets) }))
                PopUpMenu.show(items)
            }
            IconRowSeparator(style: style)
            IconRowItem(title: "AI", icon: "sparkles", color: c(Theme.mint), style: style) { store.showAssistant = true }
            if AppDesign.from(designRaw).navySidebar {
                // «SentIQ»: søkefeltet ligger på øverste linje (ikke over lista).
                Spacer(minLength: 8)
                ListSearchField(tall: true)
                    .frame(minWidth: 160, idealWidth: 300, maxWidth: 380)
                SearchFilterButton()
            }
            Spacer(minLength: 8)
            if store.isLoading { ProgressView().controlSize(.small).padding(.trailing, 6) }
            WindowPanelButtons()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, style == .labelsBelow ? 4 : 3)
        .background(blue ? Color(nsColor: NSColor(hex: 0x0F6CBD)) : Theme.ribbonRow)
        .environment(\.colorScheme, blue ? .dark : colorScheme)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: blue ? 0 : 1) }
    }
}

private struct IconRowSeparator: View {
    let style: AppDesign.IconStyle
    var body: some View {
        Rectangle().fill(Theme.line)
            .frame(width: 1, height: style == .labelsBelow ? 30 : 20)
            .padding(.horizontal, 5)
    }
}

/// Én knapp i ikonraden: tekst under (Ren Mac), tekst ved siden av (Tett) eller bare ikon (Mørk).
struct IconRowItem: View {
    let title: String
    let icon: String
    let color: Color
    let style: AppDesign.IconStyle
    var disabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label
                .background(RoundedRectangle(cornerRadius: 7).fill(hovering && !disabled ? Theme.hover : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(title)
        .accessibilityLabel(title)
        .onHover { hovering = $0 }
    }

    @ViewBuilder private var label: some View {
        let tint = disabled ? Theme.muted : color
        let text = disabled ? Theme.muted : Color.primary
        switch style {
        case .labelsBelow:
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 16)).foregroundColor(tint).frame(height: 18)
                Text(title).font(.system(size: 10.5)).foregroundColor(text).lineLimit(1)
            }
            .frame(minWidth: 56)
            .padding(.horizontal, 4).padding(.vertical, 4)
        case .labelsBeside:
            // «SentIQ» har litt mindre ikoner og tekst, så søkefeltet får plass på samme linje.
            let small = AppDesign.current.navySidebar
            HStack(spacing: small ? 4 : 5) {
                Image(systemName: icon).font(.system(size: small ? 11 : 13)).foregroundColor(tint)
                Text(title).font(.system(size: small ? 11 : 12)).foregroundColor(text).lineLimit(1)
            }
            .padding(.horizontal, small ? 5 : 7).frame(height: small ? 24 : 28)
        case .iconsOnly:
            Image(systemName: icon).font(.system(size: 15)).foregroundColor(tint)
                .frame(width: 34, height: 30)
        }
    }
}

/// Liten AppKit-meny som åpnes der musa er (Flytt og Utsett i ikonraden).
enum PopUpMenu {
    private final class Target: NSObject {
        let actions: [() -> Void]
        init(_ actions: [() -> Void]) { self.actions = actions }
        @objc func run(_ sender: NSMenuItem) { actions[sender.tag]() }
    }

    static func show(_ items: [(String, () -> Void)]) {
        guard !items.isEmpty else { return }
        let target = Target(items.map { $0.1 })
        let menu = NSMenu()
        for (i, item) in items.enumerated() {
            let mi = NSMenuItem(title: item.0, action: #selector(Target.run(_:)), keyEquivalent: "")
            mi.tag = i
            mi.target = target
            menu.addItem(mi)
        }
        // popUp venter til menyen lukkes, så target lever lenge nok.
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }
}
