import SwiftUI
import AppKit

/// Åpner e-post i egne vinduer. (Bygget med AppKit, så det virker på macOS 12.)
@MainActor
enum MessageWindows {
    private static var controllers: [String: NSWindowController] = [:]

    static func open(uid: UInt32, subject: String, folder: MailFolder, store: MailStore) {
        let key = "\(folder.path)#\(uid)"
        if let existing = controllers[key], let window = existing.window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = subject.isEmpty ? "(uten emne)" : subject
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("mailpulse.message")
        window.minSize = NSSize(width: 560, height: 420)

        let view = MessageWindowView(uid: uid, folder: folder, close: { [weak window] in window?.close() })
            .environmentObject(store)
        window.contentView = NSHostingView(rootView: view)

        let controller = NSWindowController(window: window)
        controllers[key] = controller
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            Task { @MainActor in controllers[key] = nil }
        }

        // Litt forskjøvet fra forrige vindu, som i andre e-postprogrammer.
        if let last = NSApp.keyWindow, last !== window {
            window.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 40, y: last.frame.maxY - 40))
        } else {
            window.center()
        }
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    /// Lukker alle e-postvinduer (når brukeren bytter eller fjerner konto).
    static func closeAll() {
        for c in controllers.values { c.window?.close() }
        controllers = [:]
    }

    /// Henter hovedvinduet fram (der skrivevinduet vises).
    static func focusMain() {
        let messageWindows = Set(controllers.values.compactMap { $0.window.map(ObjectIdentifier.init) })
        if let main = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain && !messageWindows.contains(ObjectIdentifier($0)) }) {
            main.makeKeyAndOrderFront(nil)
        }
    }
}

/// Innholdet i et eget e-postvindu.
struct MessageWindowView: View {
    @EnvironmentObject var store: MailStore
    let uid: UInt32
    let folder: MailFolder
    let close: () -> Void

    @State private var message: MessageBody?
    @State private var error: String?

    var body: some View {
        Group {
            if let message {
                MessageDetailView(message: message, assessment: store.assessment(for: message),
                                  windowUID: uid, windowFolder: folder, closeWindow: close)
            } else if let error {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 28)).foregroundColor(Theme.warn)
                    Text(error).multilineTextAlignment(.center).foregroundColor(Theme.neutralText)
                    Button("Prøv igjen") { Task { await load() } }
                }
                .padding(30)
            } else {
                ProgressView("Henter e-post …")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
        .accentColor(Theme.accent)
        .tint(Theme.accent)
        .task { await load() }
    }

    private func load() async {
        error = nil
        do {
            message = try await store.fetchBody(uid: uid, folder: folder)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
