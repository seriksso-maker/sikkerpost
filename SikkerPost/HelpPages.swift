import AppKit
import WebKit

/// Hjelp og personvernerklæring. Sidene ligger i appen (mappen docs), så de virker uten nett,
/// og er de samme som publiseres på nettet. Lenker ut av appen åpnes i nettleseren.
enum HelpPage: String {
    case help = "hjelp"
    case privacy = "personvern"

    var title: String { self == .help ? "SentIQ Hjelp" : "Personvernerklæring" }
}

@MainActor
final class HelpWindow: NSObject, WKNavigationDelegate, NSWindowDelegate {
    static let shared = HelpWindow()
    private var window: NSWindow?
    private var webView: WKWebView?

    static func show(_ page: HelpPage) { shared.show(page) }

    private func show(_ page: HelpPage) {
        guard let url = Bundle.main.url(forResource: page.rawValue, withExtension: "html", subdirectory: "docs") else {
            NSSound.beep()
            return
        }
        if window == nil {
            let config = WKWebViewConfiguration()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            config.websiteDataStore = .nonPersistent()
            let web = WKWebView(frame: .zero, configuration: config)
            web.navigationDelegate = self
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 760),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.contentView = web
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.setFrameAutosaveName("SentIQHelpWindow")
            if !w.setFrameUsingName("SentIQHelpWindow") { w.center() }
            window = w
            webView = web
        }
        window?.title = page.title
        webView?.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        if url.isFileURL {
            if let page = HelpPage(rawValue: url.deletingPathExtension().lastPathComponent) { window?.title = page.title }
            return decisionHandler(.allow)
        }
        if ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        }
        decisionHandler(.cancel)
    }
}
