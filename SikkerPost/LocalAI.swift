import SwiftUI
import NaturalLanguage
#if canImport(FoundationModels)
import FoundationModels
#endif

// AI-hjelp som alltid virker på Mac-en, også uten Apple Intelligence og uten Claude:
// en enkel oppsummering (de viktigste setningene) og korte svarforslag. Ingenting sendes ut.
// Med Apple Intelligence (macOS 26, M-brikke) brukes den i stedet, også på Mac-en.

enum LocalSummarizer {
    private static let stopwords: Set<String> = [
        "og", "i", "jeg", "det", "at", "en", "et", "den", "til", "er", "som", "på", "de", "med", "han", "av", "ikke",
        "der", "så", "var", "meg", "seg", "men", "ett", "har", "om", "vi", "min", "mitt", "ha", "hadde", "hun", "nå",
        "over", "da", "ved", "fra", "du", "ut", "sin", "dem", "oss", "opp", "man", "kan", "hans", "hvor", "eller",
        "hva", "skal", "selv", "sjøl", "her", "alle", "vil", "bli", "ble", "blitt", "kunne", "inn", "når", "være",
        "kom", "noen", "noe", "ville", "dere", "deg", "din", "ditt", "for", "også", "hei", "hilsen", "mvh", "takk",
        "the", "and", "to", "of", "a", "in", "is", "it", "you", "that", "for", "on", "with", "be", "this", "are",
        "we", "your", "have", "as", "at", "or", "if", "will", "can", "from", "our", "by", "not", "please", "thanks",
        "hi", "hello", "regards", "best"
    ]

    /// Fjerner sitater («> …»), signatur og «… skrev:»-linjer, så bare den nye teksten blir igjen.
    static func clean(_ text: String) -> String {
        var out: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t == "--" || t == "-- " || t.hasPrefix("---------- Videresendt") || t.hasPrefix("-----Original") { break }
            if t.hasPrefix(">") { continue }
            if (t.hasSuffix("skrev:") || t.hasSuffix("wrote:")) && t.count < 200 { break }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    /// De `count` viktigste setningene, i samme rekkefølge som i teksten.
    static func summarize(_ raw: String, count: Int = 4) -> String {
        let text = clean(raw)
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var sentences: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { r, _ in
            let s = text[r].trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            if s.count >= 20 && s.count <= 400 { sentences.append(s) }
            return true
        }
        guard !sentences.isEmpty else {
            let short = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return short.isEmpty ? "E-posten har nesten ingen tekst." : "• " + String(short.prefix(300))
        }
        if sentences.count <= count { return sentences.map { "• " + $0 }.joined(separator: "\n") }

        func words(_ s: String) -> [String] {
            s.lowercased().components(separatedBy: CharacterSet.letters.inverted)
                .filter { $0.count > 2 && !stopwords.contains($0) }
        }
        var freq: [String: Int] = [:]
        for s in sentences { for w in Set(words(s)) { freq[w, default: 0] += 1 } }
        let keyWords = ["frist", "innen", "deadline", "betal", "kr", "beløp", "møte", "dato", "klokken", "kl.",
                        "trenger", "må", "viktig", "husk", "bekreft", "svar", "please", "due", "need", "asap"]
        var scored: [(Int, Double)] = []
        for (i, s) in sentences.enumerated() {
            let ws = words(s)
            guard !ws.isEmpty else { continue }
            var score = Double(ws.reduce(0) { $0 + (freq[$1] ?? 0) }) / Double(ws.count)
            let lower = s.lowercased()
            if keyWords.contains(where: { lower.contains($0) }) { score += 1.5 }
            if lower.range(of: "\\d", options: .regularExpression) != nil { score += 0.5 }
            if s.hasSuffix("?") { score += 1 }
            if i == 0 { score += 1 }
            scored.append((i, score))
        }
        let picked = scored.sorted { $0.1 > $1.1 }.prefix(count).map(\.0).sorted()
        return picked.map { "• " + sentences[$0] }.joined(separator: "\n")
    }
}

@MainActor
enum LocalReplies {
    /// Tre korte svarforslag ut fra hva e-posten handler om.
    static func suggestions(for text: String, sender: String) -> [String] {
        let t = LocalSummarizer.clean(text).lowercased()
        let first = TemplateStore.firstName(sender)
        let hi = first.isEmpty ? "Hei!" : "Hei \(first)!"
        let english = isEnglish(t)
        func wrap(_ s: String) -> String {
            english ? (first.isEmpty ? "Hi," : "Hi \(first),") + "\n\n\(s)\n\nBest regards"
                    : "\(hi)\n\n\(s)\n\nHilsen"
        }
        var out: [String] = []
        let meeting = ["møte", "treffes", "passer det", "tidspunkt", "kalender", "meeting", "call", "available"]
        let question = t.contains("?")
        let thanks = ["takk for", "tusen takk", "thank you", "thanks"]
        let request = ["kan du", "kunne du", "vil du", "trenger", "send meg", "could you", "can you", "please"]
        if meeting.contains(where: { t.contains($0) }) {
            out.append(english ? "That works well for me. See you then." : "Det passer fint for meg. Vi ses da.")
            out.append(english ? "Unfortunately that doesn't work for me. Could we find another time?"
                               : "Det passer dessverre ikke for meg. Kan vi finne et annet tidspunkt?")
        }
        if request.contains(where: { t.contains($0) }) {
            out.append(english ? "Sure, I'll take care of it." : "Ja, det ordner jeg.")
        }
        if question && out.count < 2 {
            out.append(english ? "Yes, that sounds good." : "Ja, det høres bra ut.")
            out.append(english ? "Unfortunately not, but thank you for asking." : "Dessverre ikke, men takk for at du spør.")
        }
        if thanks.contains(where: { t.contains($0) }) && out.count < 3 {
            out.append(english ? "You're welcome!" : "Bare hyggelig!")
        }
        out.append(english ? "Thank you for your email. I'll look into it and get back to you soon."
                           : "Takk for e-posten. Jeg ser på dette og kommer tilbake til deg snart.")
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }.prefix(3).map(wrap)
    }

    private static func isEnglish(_ t: String) -> Bool {
        let r = NLLanguageRecognizer()
        r.processString(String(t.prefix(2000)))
        return r.dominantLanguage == .english
    }
}

// MARK: - Oppsummere hele samtalen

extension AIPlanner {
    static let threadInstruction = "Summarize this email conversation (oldest message first) in Norwegian (bokmål) in 3-6 short bullet points starting with \"• \": what it is about, what has been agreed or decided, open questions, and what the reader still needs to do (if anything). Mention who said what only when it matters."

    /// Oppsummerer en samtale. Uten AI-motor: den enkle oppsummeringen på Mac-en.
    static func summarizeThread(_ bodies: [MessageBody], engine: AIEngine?) async throws -> String {
        let ordered = bodies.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
        guard let engine else {
            return ordered.map { b in
                "\(MIME.displayName(from: b.from)):\n" + LocalSummarizer.summarize(b.plainText ?? HTMLText.strip(b.html ?? ""), count: 2)
            }.joined(separator: "\n\n")
        }
        let limitPer = engine == .apple ? 1_500 : 12_000
        let joined = ordered.map { b in
            let text = LocalSummarizer.clean(b.plainText ?? HTMLText.strip(b.html ?? ""))
            let when = b.date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
            return "From: \(b.from)\nDate: \(when)\n\n\(String(text.prefix(limitPer)))"
        }.joined(separator: "\n\n---\n\n")
        let prompt = "\(threadInstruction)\n\n<conversation>\n\(joined)\n</conversation>"
        switch engine {
        case .apple:
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                let session = LanguageModelSession(instructions: emailSystemPrompt)
                do {
                    return try await session.respond(to: prompt).content.trimmingCharacters(in: .whitespacesAndNewlines)
                } catch {
                    throw AssistantError.message("Apple Intelligence klarte ikke å oppsummere samtalen. Den kan være for lang. (\(error.localizedDescription))")
                }
            }
            #endif
            throw AssistantError.message(appleStatusText)
        case .claude, .automatic:
            return try await ClaudePlanner.text(system: emailSystemPrompt, prompt: prompt)
        }
    }
}

extension MailStore {
    /// Henter alle e-postene i samtalen (uten å merke dem som lest).
    func conversationBodies() async throws -> [MessageBody] {
        var out: [MessageBody] = []
        let items = Array(conversation.suffix(15))
        var clients: [String: IMAPClient] = [:]
        defer { for c in clients.values { Task { await c.logout() } } }
        for item in items {
            guard let acc = account(email: item.accountEmail) else { continue }
            let client: IMAPClient
            if let c = clients[acc.email] { client = c } else {
                client = try await IMAPClient.connect(account: acc, password: try Keychain.password(for: acc.email))
                clients[acc.email] = client
            }
            let raw = try await client.fetchRaw(uid: item.serverUID, mailbox: item.folderPath)
            out.append(MIME.parseMessage(raw))
        }
        return out
    }
}

/// «Oppsummer samtalen» under samtalelista i lesefeltet.
struct ThreadSummaryBar: View {
    @EnvironmentObject var store: MailStore
    @State private var busy = false
    @State private var result: String?
    @State private var error: String?
    @State private var askConsent = false
    @AppStorage("ai.claudeContentConsent.v1") private var claudeConsent = false

    private var engine: AIEngine? { AIPlanner.resolve(AIPlanner.chosenEngine) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button { start() } label: {
                    Label("Oppsummer samtalen", systemImage: "sparkles").font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .disabled(busy)
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Text(engine == .claude ? "Sendes til Claude" : "På Macen")
                    .font(.system(size: 10.5)).foregroundColor(Theme.neutralText)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundColor(Theme.warnText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let result {
                VStack(alignment: .leading, spacing: 6) {
                    ScrollView {
                        Text(result).font(.system(size: 12.5)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                    HStack {
                        Text(engine == nil ? "Enkel oppsummering laget på Mac-en (de viktigste setningene)." : "Laget av AI. Sjekk før du bruker det.")
                            .font(.system(size: 10.5)).foregroundColor(Theme.neutralText)
                        Spacer()
                        Button("Lukk") { self.result = nil }.font(.system(size: 12))
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.accentSoft))
            }
        }
        .onChange(of: store.conversation.first?.id) { _ in result = nil; error = nil }
        .alert("Sende samtalen til Claude?", isPresented: $askConsent) {
            Button("Send til Claude") { claudeConsent = true; run() }
            Button("Avbryt", role: .cancel) {}
        } message: {
            Text("For å oppsummere sendes avsender, dato og tekst i e-postene i denne samtalen til Claude (Anthropic). Vil du at alt skal bli på Macen, velg Apple Intelligence i AI-assistenten.")
        }
    }

    private func start() {
        if engine == .claude && !claudeConsent { askConsent = true; return }
        run()
    }

    private func run() {
        busy = true
        error = nil
        Task {
            do {
                let bodies = try await store.conversationBodies()
                result = try await AIPlanner.summarizeThread(bodies, engine: engine)
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
