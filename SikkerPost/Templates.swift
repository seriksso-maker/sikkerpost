import SwiftUI
import AppKit

// Maler og hurtigsvar: tekster du skriver ofte. Settes inn med ett klikk i skrivevinduet
// eller i svarfeltet under e-posten. {navn} byttes ut med fornavnet til mottakeren.

struct MailTemplate: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var text: String
    /// Vises som hurtigknapp under e-posten.
    var quick: Bool = true
}

@MainActor
final class TemplateStore: ObservableObject {
    static let shared = TemplateStore()
    private static let key = "templates.v1"

    @Published var templates: [MailTemplate] {
        didSet { save() }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let list = try? JSONDecoder().decode([MailTemplate].self, from: data) {
            templates = list
        } else {
            templates = [
                MailTemplate(name: "Takk, mottatt", text: "Hei {navn}!\n\nTakk, dette er mottatt.\n\nHilsen"),
                MailTemplate(name: "Kommer tilbake", text: "Hei {navn}!\n\nTakk for e-posten. Jeg ser på dette og kommer tilbake til deg så snart jeg kan.\n\nHilsen"),
                MailTemplate(name: "Høres bra ut", text: "Hei {navn}!\n\nDet høres bra ut. Vi gjør det slik.\n\nHilsen"),
                MailTemplate(name: "Nei takk", text: "Hei {navn}!\n\nTakk for tilbudet, men jeg takker nei denne gangen.\n\nHilsen", quick: false)
            ]
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(templates) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    var quickOnes: [MailTemplate] { templates.filter(\.quick) }

    func add(name: String, text: String) {
        templates.append(MailTemplate(name: name, text: text))
    }

    /// Bytter ut {navn} og {fornavn} med fornavnet, og {dato} med dagens dato.
    static func expand(_ t: MailTemplate, recipient: String) -> String {
        let first = firstName(recipient)
        var s = t.text
        for key in ["{navn}", "{fornavn}", "{name}"] {
            s = s.replacingOccurrences(of: key, with: first)
        }
        s = s.replacingOccurrences(of: "{dato}", with: Date().formatted(date: .long, time: .omitted))
        // «Hei !» når navnet mangler ser rart ut.
        s = s.replacingOccurrences(of: "Hei !", with: "Hei!")
        return s
    }

    /// «Ola Nordmann <ola@x.no>» → «Ola». Uten navn: ingenting (ikke e-postadressen).
    static func firstName(_ s: String) -> String {
        let first = MIME.addressList(s).first
        var name = first?.name ?? ""
        if name.isEmpty, let email = first?.email { name = AddressBook.shared.name(for: email) ?? "" }
        if name.contains(",") {   // «Nordmann, Ola»
            name = name.split(separator: ",").last.map { String($0) } ?? name
        }
        return name.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
    }

    /// Spør etter et navn og lagrer teksten som ny mal.
    func saveAsTemplate(_ text: String, window: NSWindow?) {
        let clean = text.components(separatedBy: "\n-- \n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !clean.isEmpty else { return }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Navn på malen"
        let alert = NSAlert()
        alert.messageText = "Lagre som mal"
        alert.informativeText = "Teksten du har skrevet (uten signatur) lagres som mal. Du finner den under «Maler»."
        alert.accessoryView = field
        alert.addButton(withTitle: "Lagre")
        alert.addButton(withTitle: "Avbryt")
        alert.window.initialFirstResponder = field
        let done: (NSApplication.ModalResponse) -> Void = { r in
            guard r == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            self.add(name: name.isEmpty ? String(clean.prefix(30)) : name, text: clean)
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }
}

/// Åpner Innstillinger-vinduet (navnet på handlingen er endret i macOS 13).
@MainActor func openSettingsWindow() {
    if #available(macOS 13, *) {
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    } else {
        NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
    }
    NSApp.activate(ignoringOtherApps: true)
}

/// «Maler»-menyen i skrivevinduet.
struct TemplateMenu: View {
    @ObservedObject private var store = TemplateStore.shared
    let recipient: String
    let currentText: String
    let insert: (String) -> Void

    var body: some View {
        Menu {
            ForEach(store.templates) { t in
                Button(t.name) { insert(TemplateStore.expand(t, recipient: recipient)) }
            }
            if !store.templates.isEmpty { Divider() }
            Button("Lagre teksten som mal …") {
                store.saveAsTemplate(currentText, window: NSApp.keyWindow)
            }
            Button("Rediger maler …") { openSettingsWindow() }
        } label: {
            Label("Maler", systemImage: "text.badge.plus")
                .font(.system(size: 13))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Sett inn en ferdig tekst. {navn} blir fornavnet til mottakeren.")
    }
}

/// Små knapper med hurtigsvar under e-posten.
struct QuickReplyChips: View {
    @ObservedObject private var store = TemplateStore.shared
    let recipient: String
    let pick: (String) -> Void

    var body: some View {
        if !store.quickOnes.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill").font(.system(size: 10)).foregroundColor(Theme.muted)
                ForEach(store.quickOnes.prefix(4)) { t in
                    Button { pick(TemplateStore.expand(t, recipient: recipient)) } label: {
                        Text(t.name)
                            .font(.system(size: 11.5))
                            .lineLimit(1)
                            .padding(.horizontal, 9).padding(.vertical, 3)
                            .background(Capsule().fill(Theme.card))
                            .overlay(Capsule().stroke(Theme.line))
                    }
                    .buttonStyle(.plain)
                    .help("Skriv et svar med denne malen (du kan endre før du sender)")
                }
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - Innstillinger → Maler

struct TemplateSettings: View {
    @ObservedObject private var store = TemplateStore.shared
    @State private var selected: UUID?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 6) {
                List(selection: $selected) {
                    ForEach(store.templates) { t in
                        HStack {
                            Text(t.name.isEmpty ? "(uten navn)" : t.name)
                            Spacer()
                            if t.quick { Image(systemName: "bolt.fill").font(.system(size: 9)).foregroundColor(Theme.muted) }
                        }
                        .tag(t.id)
                    }
                    .onMove { store.templates.move(fromOffsets: $0, toOffset: $1) }
                }
                .frame(width: 170, height: 260)
                HStack {
                    Button {
                        let t = MailTemplate(name: "Ny mal", text: "Hei {navn}!\n\n")
                        store.templates.append(t)
                        selected = t.id
                    } label: { Image(systemName: "plus") }
                    Button {
                        if let id = selected { store.templates.removeAll { $0.id == id }; selected = nil }
                    } label: { Image(systemName: "minus") }
                    .disabled(selected == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
            }
            if let i = store.templates.firstIndex(where: { $0.id == selected }) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Navn", text: $store.templates[i].name).textFieldStyle(.roundedBorder)
                    TextEditor(text: $store.templates[i].text)
                        .font(.system(size: 12.5))
                        .frame(height: 170)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.line))
                    Toggle("Vis som hurtigsvar under e-posten", isOn: $store.templates[i].quick)
                    Text("{navn} blir fornavnet til den du skriver til, {dato} blir dagens dato.")
                        .font(.caption).foregroundColor(Theme.neutralText)
                }
            } else {
                Text("Velg en mal for å endre den, eller trykk + for å lage en ny. De fire første hurtigsvarene vises som knapper under e-posten du leser.")
                    .font(.callout).foregroundColor(Theme.neutralText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
    }
}
