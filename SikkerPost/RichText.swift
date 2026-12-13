import SwiftUI
import AppKit

// MARK: - Formatert tekst ⇄ HTML

/// Gjør formatert tekst fra skrivevinduet om til HTML (og tilbake for utkast),
/// og vasker HTML fra e-posten det svares på før den siteres.
enum RichText {
    static let baseSize: CGFloat = 13.5
    static var baseFont: NSFont { NSFont.systemFont(ofSize: baseSize) }
    static var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: baseFont, .foregroundColor: NSColor.textColor]
    }

    /// Kommentar som skiller teksten din fra sitatet i HTML-en (brukes når et utkast åpnes igjen).
    static let quoteMarker = "<!--mailpulse-quote-->"
    private static let fontCSS = "font-family:-apple-system,BlinkMacSystemFont,'Helvetica Neue',Helvetica,Arial,sans-serif;font-size:14px;line-height:1.4"

    /// Vanlig tekst med standard skrift.
    static func plain(_ s: String) -> NSAttributedString {
        NSAttributedString(string: s, attributes: baseAttributes)
    }

    // MARK: Til e-post

    /// Ren tekst-utgaven (for e-postprogrammer som ikke viser HTML).
    static func plainText(of a: NSAttributedString) -> String {
        a.string.replacingOccurrences(of: "(?m)^\\t([^\\t\\n]*)\\t", with: "  $1 ", options: .regularExpression)
    }

    /// Hele HTML-dokumentet: teksten din, eventuelt med sitat/videresendt e-post under.
    static func document(body: NSAttributedString, quoteHTML: String?) -> String {
        var s = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>"
        s += "<div style=\"\(fontCSS)\">" + html(from: body) + "</div>"
        if let q = quoteHTML, !q.isEmpty {
            s += quoteMarker + "<div style=\"\(fontCSS)\">" + q + "</div>"
        }
        return s + "</body></html>"
    }

    /// Sitatblokk for svar: «Ola skrev:» + den opprinnelige e-posten med formatering.
    static func replyQuote(attribution: String, html original: String?, plain: String?) -> String {
        let inner = original.map(sanitizeQuoted) ?? fromPlain(plain ?? "")
        return "<br><div>\(escape(attribution))</div>"
            + "<blockquote type=\"cite\" style=\"margin:0 0 0 .8ex;border-left:2px solid #c6c6c6;padding-left:1ex\">"
            + inner + "</blockquote>"
    }

    /// Blokk for videresending: overskrift med Fra/Dato/Emne/Til + den opprinnelige e-posten.
    static func forwardBlock(header: [(String, String)], html original: String?, plain: String?) -> String {
        var s = "<br><div>---------- Videresendt e-post ----------</div>"
        for (k, v) in header { s += "<div><b>\(escape(k)):</b> \(escape(v))</div>" }
        s += "<br>" + (original.map(sanitizeQuoted) ?? fromPlain(plain ?? ""))
        return s
    }

    /// Ren tekst → HTML (linjeskift beholdes).
    static func fromPlain(_ s: String) -> String {
        s.components(separatedBy: .newlines)
            .map { $0.isEmpty ? "<div><br></div>" : "<div>\(escapeKeepingSpaces($0))</div>" }
            .joined()
    }

    /// Formatert tekst → HTML med innebygde stiler (som e-postprogrammer forstår).
    static func html(from a: NSAttributedString) -> String {
        let ns = a.string as NSString
        var out = ""
        var openList: String?
        var loc = 0
        while loc < ns.length {
            let pr = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            loc = NSMaxRange(pr)
            var content = pr
            while content.length > 0,
                  let last = UnicodeScalar(ns.character(at: NSMaxRange(content) - 1)),
                  CharacterSet.newlines.contains(last) {
                content.length -= 1
            }
            var listTag: String?
            if pr.length > 0,
               let ps = a.attribute(.paragraphStyle, at: pr.location, effectiveRange: nil) as? NSParagraphStyle,
               let list = ps.textLists.last {
                listTag = isOrdered(list) ? "ol" : "ul"
                let text = ns.substring(with: content)
                if let m = text.range(of: "^\\t[^\\t\\n]*\\t", options: .regularExpression) {
                    let n = text.utf16.distance(from: text.startIndex, to: m.upperBound)
                    content.location += n
                    content.length -= n
                }
            }
            if listTag != openList {
                if let o = openList { out += "</\(o)>" }
                if let t = listTag { out += "<\(t) style=\"margin:0;padding-left:28px\">" }
                openList = listTag
            }
            let inner = runs(a, in: content)
            let line = inner.isEmpty ? "<br>" : inner
            out += listTag != nil ? "<li>\(line)</li>" : "<div>\(line)</div>"
        }
        if let o = openList { out += "</\(o)>" }
        return out
    }

    private static func isOrdered(_ list: NSTextList) -> Bool {
        let ordered: [NSTextList.MarkerFormat] = [.decimal, .lowercaseAlpha, .uppercaseAlpha, .lowercaseRoman,
                                                  .uppercaseRoman, .lowercaseLatin, .uppercaseLatin, .octal,
                                                  .lowercaseHexadecimal, .uppercaseHexadecimal]
        return ordered.contains(list.markerFormat)
    }

    private static func runs(_ a: NSAttributedString, in range: NSRange) -> String {
        guard range.length > 0 else { return "" }
        var out = ""
        a.enumerateAttributes(in: range) { attrs, r, _ in
            var s = escapeKeepingSpaces(a.attributedSubstring(from: r).string)
            guard !s.isEmpty else { return }
            let font = attrs[.font] as? NSFont ?? baseFont
            let traits = font.fontDescriptor.symbolicTraits
            if (attrs[.strikethroughStyle] as? Int ?? 0) != 0 { s = "<s>\(s)</s>" }
            let link = linkURL(attrs[.link])
            if link == nil, (attrs[.underlineStyle] as? Int ?? 0) != 0 { s = "<u>\(s)</u>" }
            if traits.contains(.italic) { s = "<i>\(s)</i>" }
            if traits.contains(.bold) { s = "<b>\(s)</b>" }
            var css: [String] = []
            if let c = attrs[.foregroundColor] as? NSColor, let hex = hex(c) { css.append("color:\(hex)") }
            if abs(font.pointSize - baseSize) > 0.6 { css.append("font-size:\(Int(font.pointSize.rounded()))px") }
            if !css.isEmpty { s = "<span style=\"\(css.joined(separator: ";"))\">\(s)</span>" }
            if let link { s = "<a href=\"\(escape(link.absoluteString))\">\(s)</a>" }
            out += s
        }
        return out
    }

    /// Bare vanlige lenker (https, http, mailto) tas med.
    static func linkURL(_ value: Any?) -> URL? {
        let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
        guard let url, let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }

    /// Fargen som #rrggbb. Systemfarger (som følger lys/mørk modus) gir nil, så teksten blir vanlig svart hos mottakeren.
    private static func hex(_ c: NSColor) -> String? {
        guard c.type != .catalog, let rgb = c.usingColorSpace(.sRGB) else { return nil }
        let v = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Int(($0 * 255).rounded()).clamped(0, 255) }
        return String(format: "#%02x%02x%02x", v[0], v[1], v[2])
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Som escape, men flere mellomrom og tabulator vises slik du skrev dem.
    private static func escapeKeepingSpaces(_ s: String) -> String {
        escape(s).replacingOccurrences(of: "\t", with: "&nbsp;&nbsp;&nbsp;&nbsp;")
                 .replacingOccurrences(of: "  ", with: " &nbsp;")
                 .replacingOccurrences(of: "\u{2028}", with: "<br>")
    }

    // MARK: Vasking av HTML som siteres

    /// Fjerner alt som kan kjøre kode, sende skjema eller laste inn andre sider fra e-posten det svares på.
    /// Formatering (tekst, farger, tabeller, bilder) beholdes.
    static func sanitizeQuoted(_ html: String) -> String {
        var s = html
        if let r = s.range(of: "(?is)<body[^>]*>(.*)</body>", options: .regularExpression) {
            s = String(s[r])
            s = s.replacingOccurrences(of: "(?is)^<body[^>]*>", with: "", options: .regularExpression)
            s = s.replacingOccurrences(of: "(?is)</body>$", with: "", options: .regularExpression)
        } else {
            s = s.replacingOccurrences(of: "(?is)<head[^>]*>.*?</head>", with: "", options: .regularExpression)
        }
        let rules: [(String, String)] = [
            ("(?s)<!--.*?-->", ""),
            ("(?is)<(script|style|iframe|object|embed|form|noscript|template|svg|math|title|head|xml)\\b.*?</\\1\\s*>", ""),
            ("(?is)</?(script|style|iframe|frame|frameset|object|embed|applet|form|input|button|textarea|select|option|meta|link|base|html|body|head|!doctype)\\b[^>]*>", ""),
            ("(?i)\\s+on[a-z]+\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", ""),
            ("(?i)(javascript|vbscript|livescript)\\s*:", "blokkert:"),
            ("(?i)<img\\b[^>]*\\bsrc\\s*=\\s*[\"']?\\s*cid:[^>]*>", ""),
            ("(?i)\\bsrcset\\s*=\\s*(\"[^\"]*\"|'[^']*')", ""),
        ]
        for (pattern, replacement) in rules {
            s = s.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Fra HTML (når et utkast åpnes igjen)

    /// Deler HTML fra et utkast i teksten din og sitatet.
    static func splitDraft(_ html: String) -> (body: String, quote: String?) {
        guard let r = html.range(of: quoteMarker) else { return (html, nil) }
        var quote = String(html[r.upperBound...])
        quote = quote.replacingOccurrences(of: "(?is)</body>.*$", with: "", options: .regularExpression)
        quote = quote.replacingOccurrences(of: "(?is)^\\s*<div[^>]*>", with: "", options: .regularExpression)
        quote = quote.replacingOccurrences(of: "(?is)</div>\\s*$", with: "", options: .regularExpression)
        return (String(html[..<r.lowerBound]), quote)
    }

    /// HTML → formatert tekst. Bilder og alt fra internett fjernes først.
    static func importHTML(_ html: String) -> NSAttributedString? {
        var clean = sanitizeQuoted(html)
        clean = clean.replacingOccurrences(of: "(?i)<img\\b[^>]*>", with: "", options: .regularExpression)
        clean = clean.replacingOccurrences(of: "(?i)url\\s*\\(", with: "blokkert(", options: .regularExpression)
        let doc = "<meta charset=\"utf-8\"><div style=\"font-family:-apple-system;font-size:14px\">\(clean)</div>"
        guard let data = doc.data(using: .utf8),
              let a = try? NSMutableAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.html,
                          .characterEncoding: String.Encoding.utf8.rawValue],
                documentAttributes: nil) else { return nil }
        let full = NSRange(location: 0, length: a.length)
        a.enumerateAttribute(.font, in: full) { v, r, _ in
            let f = v as? NSFont ?? baseFont
            let size = abs(f.pointSize - 14) < 0.6 ? baseSize : f.pointSize
            let t = f.fontDescriptor.symbolicTraits
            a.addAttribute(.font, value: font(size: size, bold: t.contains(.bold), italic: t.contains(.italic)), range: r)
        }
        a.enumerateAttribute(.foregroundColor, in: full) { v, r, _ in
            // Svart fra HTML blir vanlig tekstfarge, så det også syns i mørk modus.
            guard let c = (v as? NSColor)?.usingColorSpace(.sRGB),
                  max(c.redComponent, c.greenComponent, c.blueComponent) > 0.12 else {
                a.addAttribute(.foregroundColor, value: NSColor.textColor, range: r)
                return
            }
        }
        while let last = a.string.last, last.isNewline { a.deleteCharacters(in: NSRange(location: a.length - 1, length: 1)) }
        return a
    }

    static func font(size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
        let base = NSFont.systemFont(ofSize: size)
        var t: NSFontDescriptor.SymbolicTraits = []
        if bold { t.insert(.bold) }
        if italic { t.insert(.italic) }
        guard !t.isEmpty else { return base }
        return NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(t), size: size) ?? base
    }
}

private extension Int {
    func clamped(_ lo: Int, _ hi: Int) -> Int { Swift.min(Swift.max(self, lo), hi) }
}

// MARK: - Redigering (fet, kursiv, lister …)

/// Gir verktøylinja tilgang til tekstfeltet.
final class RichTextController: ObservableObject {
    weak var textView: NSTextView?

    private var tv: NSTextView? { textView }

    func toggleBold() { toggleTrait(.bold) }
    func toggleItalic() { toggleTrait(.italic) }

    private func toggleTrait(_ trait: NSFontDescriptor.SymbolicTraits) {
        guard let tv else { return }
        let r = tv.selectedRange()
        func has(_ f: NSFont) -> Bool { f.fontDescriptor.symbolicTraits.contains(trait) }
        func change(_ f: NSFont, on: Bool) -> NSFont {
            var t = f.fontDescriptor.symbolicTraits
            if on { t.insert(trait) } else { t.remove(trait) }
            return RichText.font(size: f.pointSize, bold: t.contains(.bold), italic: t.contains(.italic))
        }
        if r.length == 0 {
            let f = tv.typingAttributes[.font] as? NSFont ?? RichText.baseFont
            tv.typingAttributes[.font] = change(f, on: !has(f))
            focus()
            return
        }
        var all = true
        tv.textStorage?.enumerateAttribute(.font, in: r) { v, _, _ in
            if !has(v as? NSFont ?? RichText.baseFont) { all = false }
        }
        edit { ts in
            ts.enumerateAttribute(.font, in: r) { v, sub, _ in
                ts.addAttribute(.font, value: change(v as? NSFont ?? RichText.baseFont, on: !all), range: sub)
            }
        }
    }

    func toggleUnderline() {
        guard let tv else { return }
        let r = tv.selectedRange()
        if r.length == 0 {
            let on = (tv.typingAttributes[.underlineStyle] as? Int ?? 0) != 0
            tv.typingAttributes[.underlineStyle] = on ? nil : NSUnderlineStyle.single.rawValue
            focus()
            return
        }
        var all = true
        tv.textStorage?.enumerateAttribute(.underlineStyle, in: r) { v, _, _ in
            if (v as? Int ?? 0) == 0 { all = false }
        }
        edit { ts in
            if all { ts.removeAttribute(.underlineStyle, range: r) }
            else { ts.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r) }
        }
    }

    /// nil = vanlig tekstfarge.
    func setColor(_ color: NSColor?) {
        setAttribute(.foregroundColor, color ?? NSColor.textColor)
    }

    func setSize(_ size: CGFloat) {
        guard let tv else { return }
        let r = tv.selectedRange()
        if r.length == 0 {
            let f = tv.typingAttributes[.font] as? NSFont ?? RichText.baseFont
            let t = f.fontDescriptor.symbolicTraits
            tv.typingAttributes[.font] = RichText.font(size: size, bold: t.contains(.bold), italic: t.contains(.italic))
            focus()
            return
        }
        edit { ts in
            ts.enumerateAttribute(.font, in: r) { v, sub, _ in
                let t = (v as? NSFont ?? RichText.baseFont).fontDescriptor.symbolicTraits
                ts.addAttribute(.font, value: RichText.font(size: size, bold: t.contains(.bold), italic: t.contains(.italic)), range: sub)
            }
        }
    }

    /// Fjerner fet, kursiv, farger og størrelse fra det som er merket (lenker og lister beholdes).
    func clearFormatting() {
        guard let tv else { return }
        let r = tv.selectedRange()
        tv.typingAttributes = RichText.baseAttributes
        guard r.length > 0 else { focus(); return }
        edit { ts in
            ts.removeAttribute(.underlineStyle, range: r)
            ts.removeAttribute(.strikethroughStyle, range: r)
            ts.addAttributes(RichText.baseAttributes, range: r)
        }
    }

    /// Spør etter adressen og gjør det merkede til en lenke (uten merking settes adressen inn).
    func addLink() {
        guard let tv, let window = tv.window else { return }
        let r = tv.selectedRange()
        let existing = r.length > 0 ? RichText.linkURL(tv.textStorage?.attribute(.link, at: r.location, effectiveRange: nil)) : nil
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "https://eksempel.no eller navn@eksempel.no"
        field.stringValue = existing?.absoluteString ?? ""
        let alert = NSAlert()
        alert.messageText = r.length > 0 ? "Lag lenke av den merkede teksten" : "Sett inn lenke"
        alert.informativeText = "Skriv inn adressen. La feltet stå tomt for å fjerne en lenke."
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Avbryt")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self, let tv = self.textView else { return }
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                if r.length > 0 { self.edit { $0.removeAttribute(.link, range: r) } }
                return
            }
            var address = text
            if !address.contains(":") { address = (address.contains("@") ? "mailto:" : "https://") + address }
            guard let url = RichText.linkURL(address) else { NSSound.beep(); return }
            if r.length > 0 {
                self.edit { $0.addAttribute(.link, value: url, range: r) }
            } else {
                var attrs = tv.typingAttributes
                attrs[.link] = url
                let insert = NSAttributedString(string: text, attributes: attrs)
                guard tv.shouldChangeText(in: r, replacementString: text) else { return }
                tv.textStorage?.replaceCharacters(in: r, with: insert)
                tv.didChangeText()
                tv.setSelectedRange(NSRange(location: r.location + insert.length, length: 0))
                tv.typingAttributes.removeValue(forKey: .link)
            }
            self.focus()
        }
    }

    /// Punktliste eller nummerert liste av / på for avsnittene som er merket.
    func toggleList(ordered: Bool) {
        guard let tv, let ts = tv.textStorage else { return }
        let ns = ts.string as NSString
        let whole = ns.paragraphRange(for: tv.selectedRange())
        var paragraphs: [NSRange] = []
        var loc = whole.location
        repeat {
            let p = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            paragraphs.append(p)
            loc = NSMaxRange(p)
        } while loc < NSMaxRange(whole)

        let format: NSTextList.MarkerFormat = ordered ? .decimal : .disc
        let allInList = paragraphs.allSatisfy { p in
            guard p.length > 0, let ps = ts.attribute(.paragraphStyle, at: p.location, effectiveRange: nil) as? NSParagraphStyle,
                  let l = ps.textLists.last else { return false }
            return l.markerFormat == format
        }
        let list = NSTextList(markerFormat: format, options: .init())
        let block = NSMutableAttributedString()
        for (i, p) in paragraphs.enumerated() {
            let para = NSMutableAttributedString(attributedString: ts.attributedSubstring(from: p))
            if let m = para.string.range(of: "^\\t[^\\t\\n]*\\t", options: .regularExpression) {
                para.deleteCharacters(in: NSRange(m, in: para.string))
            }
            let style = NSMutableParagraphStyle()
            if !allInList {
                var attrs = para.length > 0 ? para.attributes(at: 0, effectiveRange: nil) : tv.typingAttributes
                attrs.removeValue(forKey: .link)
                para.insert(NSAttributedString(string: "\t\(list.marker(forItemNumber: i + 1))\t", attributes: attrs), at: 0)
                style.textLists = [list]
                style.tabStops = [NSTextTab(textAlignment: .natural, location: 10),
                                  NSTextTab(textAlignment: .natural, location: 28)]
                style.headIndent = 28
            }
            para.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: para.length))
            block.append(para)
        }
        guard tv.shouldChangeText(in: whole, replacementString: block.string) else { return }
        ts.replaceCharacters(in: whole, with: block)
        tv.didChangeText()
        // Markøren havner på slutten av første avsnitt hvis ingenting var merket.
        let end = block.string.firstIndex(where: { $0 == "\n" }).map { block.string.utf16.distance(from: block.string.startIndex, to: $0) } ?? block.length
        tv.setSelectedRange(paragraphs.count == 1 ? NSRange(location: whole.location + end, length: 0)
                                                  : NSRange(location: whole.location, length: block.length))
        if !allInList, let style = block.attribute(.paragraphStyle, at: 0, effectiveRange: nil) {
            tv.typingAttributes[.paragraphStyle] = style
        } else {
            tv.typingAttributes.removeValue(forKey: .paragraphStyle)
        }
        focus()
    }

    // MARK: Hjelpere

    private func setAttribute(_ key: NSAttributedString.Key, _ value: Any) {
        guard let tv else { return }
        let r = tv.selectedRange()
        if r.length == 0 { tv.typingAttributes[key] = value; focus(); return }
        edit { $0.addAttribute(key, value: value, range: r) }
    }

    /// Endrer formateringen slik at Angre (⌘Z) virker.
    /// Setter inn tekst der markøren står (f.eks. en mal). Kan angres med ⌘Z.
    func insertText(_ s: String) {
        guard let tv else { return }
        let r = tv.selectedRange()
        var attrs = tv.typingAttributes
        if attrs[.font] == nil { attrs = RichText.baseAttributes }
        guard tv.shouldChangeText(in: r, replacementString: s) else { return }
        tv.textStorage?.replaceCharacters(in: r, with: NSAttributedString(string: s, attributes: attrs))
        tv.didChangeText()
        tv.setSelectedRange(NSRange(location: r.location + (s as NSString).length, length: 0))
        focus()
    }

    private func edit(_ change: (NSTextStorage) -> Void) {
        guard let tv, let ts = tv.textStorage else { return }
        let r = tv.selectedRange()
        // nil = bare formateringen endres; tekstfeltet husker den gamle for Angre.
        guard tv.shouldChangeText(in: r, replacementString: nil) else { return }
        ts.beginEditing()
        change(ts)
        ts.endEditing()
        tv.didChangeText()
        tv.setSelectedRange(r)
        focus()
    }

    private func focus() {
        guard let tv else { return }
        tv.window?.makeFirstResponder(tv)
    }
}

/// Tekstfeltet i skrivevinduet. Limer inn som vanlig tekst (så rare skrifter og farger ikke blir med),
/// og tar ikke imot bilder.
final class MailTextView: NSTextView {
    weak var controller: RichTextController?

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let c = controller else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "b": c.toggleBold(); return true
        case "i": c.toggleItalic(); return true
        case "u": c.toggleUnderline(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }
}

struct RichTextEditor: NSViewRepresentable {
    @Binding var text: NSAttributedString
    let controller: RichTextController

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1, som har lister på alle macOS-versjoner appen støtter.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)

        let tv = MailTextView(frame: .zero, textContainer: container)
        tv.controller = controller
        tv.isRichText = true
        tv.importsGraphics = false
        tv.allowsImageEditing = false
        tv.usesFontPanel = false
        tv.allowsUndo = true
        tv.isEditable = true
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.isAutomaticLinkDetectionEnabled = true
        tv.isContinuousSpellCheckingEnabled = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainerInset = NSSize(width: 10, height: 10)
        tv.typingAttributes = RichText.baseAttributes
        tv.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                 .cursor: NSCursor.pointingHand]
        storage.setAttributedString(text)
        tv.delegate = context.coordinator
        controller.textView = tv

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = tv
        // Markøren klar i tekstfeltet når skrivevinduet åpnes (svaret skrives øverst).
        DispatchQueue.main.async {
            if tv.window?.firstResponder == nil || tv.window?.firstResponder === tv.window {
                tv.window?.makeFirstResponder(tv)
            }
            tv.setSelectedRange(NSRange(location: 0, length: 0))
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView, let ts = tv.textStorage else { return }
        controller.textView = tv
        if !ts.isEqual(to: text) {
            let sel = tv.selectedRange()
            ts.setAttributedString(text)
            tv.setSelectedRange(NSRange(location: min(sel.location, ts.length), length: 0))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: RichTextEditor
        init(_ parent: RichTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = NSAttributedString(attributedString: tv.attributedString())
        }

        // Lenker i skrivevinduet åpnes ikke ved klikk (du redigerer, ikke leser).
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool { true }
    }
}

// MARK: - Verktøylinje

struct FormatBar: View {
    @ObservedObject var controller: RichTextController

    private let colors: [(String, NSColor?)] = [
        ("Automatisk", nil),
        ("Rød", NSColor(srgbRed: 0.82, green: 0.13, blue: 0.13, alpha: 1)),
        ("Oransje", NSColor(srgbRed: 0.90, green: 0.45, blue: 0.05, alpha: 1)),
        ("Grønn", NSColor(srgbRed: 0.10, green: 0.55, blue: 0.25, alpha: 1)),
        ("Blå", NSColor(srgbRed: 0.06, green: 0.42, blue: 0.74, alpha: 1)),
        ("Lilla", NSColor(srgbRed: 0.45, green: 0.22, blue: 0.70, alpha: 1)),
        ("Grå", NSColor(srgbRed: 0.45, green: 0.45, blue: 0.45, alpha: 1)),
    ]
    private let sizes: [(String, CGFloat)] = [("Liten", 11), ("Normal", RichText.baseSize), ("Stor", 18), ("Ekstra stor", 24)]

    var body: some View {
        HStack(spacing: 2) {
            icon("bold", "Fet (⌘B)") { controller.toggleBold() }
            icon("italic", "Kursiv (⌘I)") { controller.toggleItalic() }
            icon("underline", "Understreket (⌘U)") { controller.toggleUnderline() }
            separator
            Menu {
                ForEach(sizes, id: \.0) { s in
                    Button(s.0) { controller.setSize(s.1) }
                }
            } label: {
                Image(systemName: "textformat.size")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Tekststørrelse")
            Menu {
                ForEach(colors, id: \.0) { c in
                    Button(c.0) { controller.setColor(c.1) }
                }
            } label: {
                Image(systemName: "paintpalette")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Tekstfarge")
            separator
            icon("list.bullet", "Punktliste") { controller.toggleList(ordered: false) }
            icon("list.number", "Nummerert liste") { controller.toggleList(ordered: true) }
            icon("link", "Lenke") { controller.addLink() }
            separator
            icon("textformat", "Fjern formatering") { controller.clearFormatting() }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private var separator: some View {
        Divider().frame(height: 16).padding(.horizontal, 6)
    }

    private func icon(_ name: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.neutralText)
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
