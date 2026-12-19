import SwiftUI
import WebKit
import AppKit

/// Viser HTML-e-post trygt:
/// - JavaScript er slått av.
/// - Alt innhold fra internett (bilder, skrifter, sporingspiksler, CSS) blokkeres,
///   både med Content-Security-Policy og med en WebKit-blokkeringsregel.
/// - Skjemaer kan ikke sendes, og siden kan ikke navigere noe sted.
/// - Lenker åpnes bare etter at du har sett den EKTE adressen og sagt ja (mot phishing).
/// - Ingen informasjonskapsler eller cache lagres.
struct SafeHTMLView: NSViewRepresentable {
    let html: String
    /// Når brukeren har valgt å laste ned bilder: kun bilder over HTTPS slippes gjennom, alt annet er fortsatt blokkert.
    var allowRemoteImages = false

    private var csp: String {
        let img = allowRemoteImages ? "data: https:" : "data:"
        return "default-src 'none'; img-src \(img); style-src 'unsafe-inline'; font-src data:; " +
            "script-src 'none'; form-action 'none'; frame-src 'none'; base-uri 'none'"
    }

    private static let blockRules = """
    [{"trigger":{"url-filter":"^(https?|ftp|wss?|file):"},"action":{"type":"block"}}]
    """

    private static let allowImagesRules = """
    [{"trigger":{"url-filter":"^(https?|ftp|wss?|file):"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^https:","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}}]
    """

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.suppressesIncrementalRendering = true

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsLinkPreview = false
        let coordinator = context.coordinator
        coordinator.webView = web

        let identifier = allowRemoteImages ? "SikkerPostAllowImages" : "SikkerPostBlockRemote"
        if let list = Self.compiledRules[identifier] {
            // Reglene er laget før: e-posten kan vises med en gang.
            web.configuration.userContentController.add(list)
            coordinator.rulesReady = true
        } else {
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: allowRemoteImages ? Self.allowImagesRules : Self.blockRules
            ) { list, _ in
                DispatchQueue.main.async {
                    if let list {
                        Self.compiledRules[identifier] = list
                        web.configuration.userContentController.add(list)
                    }
                    coordinator.rulesReady = true
                    coordinator.loadPending()
                }
            }
        }
        return web
    }

    /// Ferdig kompilerte blokkeringsregler. Før ble de kompilert på nytt for hver e-post som ble åpnet.
    private static var compiledRules: [String: WKContentRuleList] = [:]

    func updateNSView(_ web: WKWebView, context: Context) {
        // Samme e-post som sist: ikke bygg dokumentet på nytt (lesefeltet tegnes ofte).
        let input = context.coordinator.lastInput
        if input?.allow == allowRemoteImages, input?.html == html { return }
        context.coordinator.lastInput = (html, allowRemoteImages)
        let doc = """
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <meta name="referrer" content="no-referrer">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <style>body{font:13px -apple-system,sans-serif;margin:16px;word-wrap:break-word}
        @media (prefers-color-scheme: dark){body{background:#1e1e1e;color:#ddd}a{color:#6cb4ff}}</style>
        \(html)
        """
        context.coordinator.pendingHTML = doc
        context.coordinator.loadPending()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var webView: WKWebView?
        var rulesReady = false
        var pendingHTML: String?
        var lastInput: (html: String, allow: Bool)?
        private var loadedHTML: String?

        func loadPending() {
            // Vent til blokkeringsreglene er på plass før noe vises.
            guard rulesReady, let html = pendingHTML, html != loadedHTML, let web = webView else { return }
            loadedHTML = html
            web.loadHTMLString(html, baseURL: nil)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            if action.navigationType == .linkActivated, let url {
                decisionHandler(.cancel)
                confirmAndOpen(url)
                return
            }
            // Tillat bare selve e-posten (about:blank). Alt annet stoppes (omdirigeringer, skjema osv.).
            if action.navigationType == .other, url == nil || url?.absoluteString == "about:blank" {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        private func confirmAndOpen(_ url: URL) {
            guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
            let alert = NSAlert()
            alert.messageText = "Åpne lenke?"
            var info = ""
            if let host = url.host, !host.isEmpty, scheme != "mailto" {
                info += "Nettstedet er: \(host)\n\n"
            }
            info += "Hele adressen:\n\(url.absoluteString)"
            let warnings = LinkCheck.warnings(for: url)
            if !warnings.isEmpty {
                alert.alertStyle = .critical
                info += "\n\n" + warnings.map { "⚠️ " + $0 }.joined(separator: "\n")
            }
            info += "\n\nSjekk at adressen er den du forventer før du åpner den."
            alert.informativeText = info
            alert.addButton(withTitle: "Avbryt")
            alert.addButton(withTitle: "Åpne i nettleser")
            if alert.runModal() == .alertSecondButtonReturn {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

/// Kjennetegn på lenker som ofte brukes i svindel (phishing).
enum LinkCheck {
    static func warnings(for url: URL) -> [String] {
        var w: [String] = []
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "http" { w.append("Lenken er ikke kryptert (http).") }
        guard scheme == "http" || scheme == "https" else { return w }
        if url.user != nil || url.password != nil {
            w.append("Adressen inneholder «@». Alt før @ er pynt, du havner egentlig på \(url.host ?? "et annet nettsted").")
        }
        let host = (url.host ?? "").lowercased()
        if host.split(separator: ".").contains(where: { $0.hasPrefix("xn--") }) || host.unicodeScalars.contains(where: { !$0.isASCII }) {
            w.append("Nettstedsnavnet har spesielle bokstaver som kan ligne på et kjent navn (f.eks. «раypal» med kyrillisk a).")
        }
        if host.range(of: "^[0-9.]+$", options: .regularExpression) != nil || host.contains(":") {
            w.append("Lenken går til en IP-adresse (bare tall), ikke et vanlig nettstedsnavn.")
        }
        if let port = url.port, ![80, 443].contains(port) {
            w.append("Lenken bruker en uvanlig port (\(port)).")
        }
        let shorteners: Set<String> = ["bit.ly", "tinyurl.com", "t.co", "goo.gl", "ow.ly", "is.gd", "buff.ly", "rebrand.ly", "cutt.ly", "shorturl.at", "rb.gy"]
        if shorteners.contains(host) {
            w.append("Dette er en forkortet lenke. Du ser ikke hvor den egentlig ender.")
        }
        return w
    }
}

enum HTMLText {
    /// Grov omgjøring av HTML til ren tekst (brukes til sitat i svar).
    static func strip(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>|</p>|</div>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
