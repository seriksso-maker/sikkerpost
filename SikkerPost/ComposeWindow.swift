import SwiftUI
import AppKit

/// Skrivevinduet som eget vindu som kan flyttes og gjøres større/mindre (i stedet for et fast ark).
@MainActor
enum ComposeWindow {
    private static var controller: NSWindowController?
    private static let delegate = Delegate()
    static let requestClose = Notification.Name("mailpulse.compose.requestClose")

    static func open(store: MailStore) {
        if let w = controller?.window {
            w.makeKeyAndOrderFront(nil)
            return
        }
        let saved = NSRectFromString(UserDefaults.standard.string(forKey: "composeFrame.v1") ?? "")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 660),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = store.draft.subject.isEmpty ? "Ny e-post" : store.draft.subject
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("mailpulse.compose")
        window.minSize = NSSize(width: 560, height: 420)
        window.delegate = delegate
        window.contentView = NSHostingView(rootView: ComposeView().environmentObject(store))
        if saved.width >= 560 && saved.height >= 420 {
            window.setFrame(saved, display: false)
        } else {
            window.center()
        }
        let c = NSWindowController(window: window)
        controller = c
        c.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    static func close() {
        guard let w = controller?.window else { return }
        UserDefaults.standard.set(NSStringFromRect(w.frame), forKey: "composeFrame.v1")
        controller = nil
        w.delegate = nil
        w.close()
    }

    static func setTitle(_ subject: String) {
        controller?.window?.title = subject.isEmpty ? "Ny e-post" : subject
    }

    final class Delegate: NSObject, NSWindowDelegate {
        /// Lukkeknappen virker som «Forkast»: spør om utkastet skal tas vare på.
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            NotificationCenter.default.post(name: ComposeWindow.requestClose, object: nil)
            return false
        }
    }
}
