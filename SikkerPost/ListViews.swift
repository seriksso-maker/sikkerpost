import SwiftUI
import UniformTypeIdentifiers

/// Høyreklikkmeny på en e-post (eller alle valgte).
struct MessageContextMenu: View {
    @EnvironmentObject var store: MailStore
    let uids: [UInt32]

    var body: some View {
        let many = uids.count > 1
        if many { Text("\(uids.count) e-poster valgt") }
        Button(store.anyUnread(uids) ? "Merk som lest" : "Merk som ulest") {
            Task { await store.toggleSeen(uids: uids) }
        }
        Button(store.anyUnflagged(uids) ? "Merk med stjerne" : "Fjern stjerne") {
            Task { await store.toggleFlagged(uids: uids) }
        }
        Divider()
        if !many, let m = store.message(uids[0]) {
            Button("Åpne i eget vindu") {
                MessageWindows.open(uid: m.uid, subject: m.subject, folder: store.selectedFolder, store: store)
            }
            Divider()
        }
        Menu("Flytt til") {
            ForEach(store.folders.filter { $0 != store.selectedFolder }) { f in
                Button(f.displayName) { Task { await store.move(uids: uids, to: f) } }
            }
        }
        if store.folder(.archive) != nil && store.selectedFolder.kind != .archive {
            Button("Arkiver") { Task { await store.archive(uids: uids) } }
        }
        if store.canMoveToJunk {
            Button("Søppelpost") { Task { await store.moveToJunk(uids: uids) } }
        }
        if store.selectedFolder.kind != .trash {
            Divider()
            Button("Slett") { Task { await store.delete(uids: uids) } }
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
            Label("Flytt", systemImage: "folder")
                .font(.system(size: 12.5))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 6)
        .disabled(uids.isEmpty)
        .help("Flytt til en annen mappe (eller dra e-postene til mappen)")
    }
}

/// Mappene tar imot e-poster som dras fra lista.
struct FolderDropTarget: ViewModifier {
    @EnvironmentObject var store: MailStore
    let folder: MailFolder
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 4).stroke(Theme.accent, lineWidth: targeted ? 2 : 0))
            .onDrop(of: [UTType.plainText], isTargeted: $targeted) { providers in
                guard folder != store.selectedFolder, let provider = providers.first else { return false }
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
