import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// AI-assistent: du skriver hva du vil gjøre («sett alle e-poster i Arkiv som ulest»),
// AI-en lager en plan, appen viser planen med antall e-poster, og ingenting skjer før du trykker «Utfør».
//
// Personvern: AI-en ser bare det du skriver og navnene på mappene dine. Innholdet i e-postene
// sendes aldri til AI-en. Med Apple Intelligence skjer alt på Macen.

/// Én handling i planen. Tom tekst, false og 0 betyr «ingen filter».
struct AIAction: Codable, Equatable {
    var action: String          // mark_read, mark_unread, flag, unflag, move, delete, show
    var folder: String
    var target_folder: String
    var from: String
    var subject: String
    var text: String
    var unread_only: Bool
    var read_only: Bool
    var flagged_only: Bool
    var older_than_days: Int
    var newer_than_days: Int
}

struct AIPlan: Codable {
    var reply: String
    var actions: [AIAction]
}

enum AIEngine: String, CaseIterable, Identifiable {
    case automatic, apple, claude
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "Automatisk"
        case .apple: return "Apple Intelligence (på Macen)"
        case .claude: return "Claude (krever API-nøkkel)"
        }
    }
}

enum AssistantError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let m) = self { return m }
        return nil
    }
}

enum AIPlanner {
    static let actionNames = ["mark_read", "mark_unread", "flag", "unflag", "move", "delete", "show"]
    static let apiKeyAccount = "anthropic-api-key"

    static var hasClaudeKey: Bool { (try? Keychain.password(for: apiKeyAccount)).map { !$0.isEmpty } ?? false }

    static var appleAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    /// Hvorfor Apple Intelligence ikke kan brukes, forklart enkelt.
    static var appleStatusText: String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            if SystemLanguageModel.default.isAvailable { return "Apple Intelligence er klar og kjører på Macen." }
            return "Apple Intelligence er ikke klar. Slå det på i Systeminnstillinger → Apple Intelligence og Siri, og vent til det er lastet ned."
        }
        return "Apple Intelligence krever macOS 26 (Tahoe) på en Mac med M-brikke."
        #else
        return "Denne versjonen av SMail er bygget uten Apple Intelligence."
        #endif
    }

    /// Hvilken motor som faktisk brukes nå.
    static func resolve(_ choice: AIEngine) -> AIEngine? {
        switch choice {
        case .apple: return appleAvailable ? .apple : nil
        case .claude: return hasClaudeKey ? .claude : nil
        case .automatic: return appleAvailable ? .apple : (hasClaudeKey ? .claude : nil)
        }
    }

    static func instructions(folders: [MailFolder]) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let list = folders.map { "- \($0.path)  (\($0.displayName))" }.joined(separator: "\n")
        return """
        You turn a user's request (usually in Norwegian) about their email into a plan for the mail app SMail.
        You never see the emails themselves, only the request and the folder list.
        Today's date: \(df.string(from: Date())).

        Folders (exact path, then the Norwegian name shown in the app):
        \(list)

        Rules:
        - "folder" and "target_folder" must be an exact path from the list. "Innboks" means INBOX.
        - action is one of: mark_read, mark_unread, flag, unflag, move, delete, show.
          delete moves emails to the trash folder. show only displays matching emails in the app.
          move needs target_folder; for other actions target_folder is "".
        - Filters narrow which emails are affected. Use "" for no text filter, false for no flag filter, 0 for no date filter.
          from = sender name or address contains, subject = subject contains, text = anywhere in the email.
          unread_only / read_only / flagged_only limit by status. older_than_days / newer_than_days limit by date.
        - "all emails in X" means no filters.
        - One request can need several actions (for example the same action in several folders).
        - If the request cannot be done with these actions, return an empty actions list and explain why in reply.
        - reply is one short, friendly sentence in Norwegian (bokmål) describing what will happen.
        """
    }

    static func plan(for request: String, folders: [MailFolder], engine: AIEngine) async throws -> AIPlan {
        switch engine {
        case .apple:
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                return try await ApplePlanner.plan(request: request, instructions: instructions(folders: folders))
            }
            #endif
            throw AssistantError.message(appleStatusText)
        case .claude, .automatic:
            return try await ClaudePlanner.plan(request: request, instructions: instructions(folders: folders))
        }
    }
}

// MARK: - Claude (Anthropic API)

enum ClaudePlanner {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    static var schema: [String: Any] {
        let str: [String: Any] = ["type": "string"]
        let bool: [String: Any] = ["type": "boolean"]
        let int: [String: Any] = ["type": "integer"]
        let actionProps: [String: Any] = [
            "action": ["type": "string", "enum": AIPlanner.actionNames],
            "folder": str, "target_folder": str, "from": str, "subject": str, "text": str,
            "unread_only": bool, "read_only": bool, "flagged_only": bool,
            "older_than_days": int, "newer_than_days": int
        ]
        return [
            "type": "object",
            "additionalProperties": false,
            "required": ["reply", "actions"],
            "properties": [
                "reply": str,
                "actions": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": Array(actionProps.keys).sorted(),
                        "properties": actionProps
                    ] as [String: Any]
                ] as [String: Any]
            ] as [String: Any]
        ]
    }

    static func plan(request: String, instructions: String) async throws -> AIPlan {
        guard let key = try? Keychain.password(for: AIPlanner.apiKeyAccount), !key.isEmpty else {
            throw AssistantError.message("Legg inn en Claude API-nøkkel under «Innstillinger» i assistenten.")
        }
        let body: [String: Any] = [
            "model": "claude-opus-5-5",
            "max_tokens": 4096,
            "system": instructions,
            "fallbacks": "default",
            "output_config": [
                "effort": "low",
                "format": ["type": "json_schema", "schema": schema] as [String: Any]
            ] as [String: Any],
            "messages": [["role": "user", "content": request]]
        ]
        var req = URLRequest(url: endpoint, timeoutInterval: 90)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession(configuration: .ephemeral).data(for: req)
        } catch {
            throw AssistantError.message("Fikk ikke kontakt med Claude. Sjekk internettforbindelsen.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            switch status {
            case 401, 403: throw AssistantError.message("Claude avviste API-nøkkelen. Sjekk at den er riktig under «Innstillinger».")
            case 429: throw AssistantError.message("Claude har for mange forespørsler akkurat nå. Prøv igjen om litt.")
            case 500...599: throw AssistantError.message("Claude er utilgjengelig akkurat nå. Prøv igjen om litt.")
            default:
                let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                    .flatMap { ($0["error"] as? [String: Any])?["message"] as? String } ?? "kode \(status)"
                throw AssistantError.message("Claude svarte med en feil (\(detail)).")
            }
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AssistantError.message("Uventet svar fra Claude.")
        }
        if json["stop_reason"] as? String == "refusal" {
            throw AssistantError.message("Claude ville ikke utføre denne forespørselen.")
        }
        let blocks = json["content"] as? [[String: Any]] ?? []
        guard let text = blocks.last(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let planData = text.data(using: .utf8),
              let plan = try? JSONDecoder().decode(AIPlan.self, from: planData) else {
            throw AssistantError.message("Forsto ikke svaret fra Claude. Prøv å skrive det litt annerledes.")
        }
        return plan
    }
}

// MARK: - Apple Intelligence (på Macen, macOS 26+)

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
struct FMAction {
    @Guide(description: "What to do", .anyOf(["mark_read", "mark_unread", "flag", "unflag", "move", "delete", "show"]))
    var action: String
    @Guide(description: "Exact folder path from the list")
    var folder: String
    @Guide(description: "Exact destination folder path for move, otherwise empty")
    var target_folder: String
    @Guide(description: "Sender contains, or empty")
    var from: String
    @Guide(description: "Subject contains, or empty")
    var subject: String
    @Guide(description: "Text anywhere in the email, or empty")
    var text: String
    var unread_only: Bool
    var read_only: Bool
    var flagged_only: Bool
    @Guide(description: "Only emails older than this many days, 0 for no limit")
    var older_than_days: Int
    @Guide(description: "Only emails newer than this many days, 0 for no limit")
    var newer_than_days: Int
}

@available(macOS 26.0, *)
@Generable
struct FMPlan {
    @Guide(description: "One short sentence in Norwegian describing what will happen")
    var reply: String
    var actions: [FMAction]
}

@available(macOS 26.0, *)
enum ApplePlanner {
    static func plan(request: String, instructions: String) async throws -> AIPlan {
        let session = LanguageModelSession(instructions: instructions)
        let result: FMPlan
        do {
            result = try await session.respond(to: request, generating: FMPlan.self).content
        } catch {
            throw AssistantError.message("Apple Intelligence klarte ikke å tolke dette. Prøv å skrive det enklere, eller bruk Claude. (\(error.localizedDescription))")
        }
        return AIPlan(reply: result.reply, actions: result.actions.map {
            AIAction(action: $0.action, folder: $0.folder, target_folder: $0.target_folder,
                     from: $0.from, subject: $0.subject, text: $0.text,
                     unread_only: $0.unread_only, read_only: $0.read_only, flagged_only: $0.flagged_only,
                     older_than_days: $0.older_than_days, newer_than_days: $0.newer_than_days)
        })
    }
}
#endif

// MARK: - Utføring

/// En handling som er sjekket mot kontoen: riktige mapper og antall e-poster som blir berørt.
struct PreparedAction: Identifiable {
    let id = UUID()
    let action: AIAction
    let folder: MailFolder
    let target: MailFolder?
    let uids: [UInt32]

    var isChange: Bool { action.action != "show" }

    var description: String {
        let n = uids.count
        let mails = n == 1 ? "1 e-post" : "\(n) e-poster"
        let filter = filterText.isEmpty ? "" : " (\(filterText))"
        switch action.action {
        case "mark_read": return "\(folder.displayName): \(mails)\(filter) merkes som lest"
        case "mark_unread": return "\(folder.displayName): \(mails)\(filter) merkes som ulest"
        case "flag": return "\(folder.displayName): \(mails)\(filter) merkes med stjerne"
        case "unflag": return "\(folder.displayName): stjernen fjernes fra \(mails)\(filter)"
        case "move": return "\(folder.displayName): \(mails)\(filter) flyttes til \(target?.displayName ?? "?")"
        case "delete":
            return folder.kind == .trash
                ? "\(folder.displayName): \(mails)\(filter) slettes for godt"
                : "\(folder.displayName): \(mails)\(filter) flyttes til \(target?.displayName ?? "Slettede elementer")"
        default: return "Vis \(mails)\(filter) i \(folder.displayName)"
        }
    }

    var filterText: String {
        var parts: [String] = []
        if !action.from.isEmpty { parts.append("fra «\(action.from)»") }
        if !action.subject.isEmpty { parts.append("emne «\(action.subject)»") }
        if !action.text.isEmpty { parts.append("inneholder «\(action.text)»") }
        if action.unread_only { parts.append("uleste") }
        if action.read_only { parts.append("leste") }
        if action.flagged_only { parts.append("med stjerne") }
        if action.older_than_days > 0 { parts.append("eldre enn \(action.older_than_days) dager") }
        if action.newer_than_days > 0 { parts.append("nyere enn \(action.newer_than_days) dager") }
        return parts.joined(separator: ", ")
    }
}

extension MailStore {
    /// Finner mappen AI-en mente, ut fra sti eller norsk navn.
    func resolveFolder(_ name: String) -> MailFolder? {
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard !n.isEmpty else { return nil }
        if n == "inbox" || n == "innboks" { return folders.first { $0.kind == .inbox } ?? .inbox }
        return folders.first { $0.path.lowercased() == n }
            ?? folders.first { $0.displayName.lowercased() == n }
    }

    static func imapDate(daysAgo: Int) -> String {
        let date = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d-MMM-yyyy"
        return f.string(from: date)
    }

    static func searchTerms(for a: AIAction) -> [IMAPClient.SearchTerm] {
        var t: [IMAPClient.SearchTerm] = []
        if a.unread_only { t.append(.init(key: "UNSEEN")) }
        if a.read_only { t.append(.init(key: "SEEN")) }
        if a.flagged_only { t.append(.init(key: "FLAGGED")) }
        // Bare e-poster som faktisk endres: ingen vits i å merke leste som lest.
        switch a.action {
        case "mark_read": if !a.read_only { t.append(.init(key: "UNSEEN")) }
        case "mark_unread": if !a.unread_only { t.append(.init(key: "SEEN")) }
        case "flag": t.append(.init(key: "UNFLAGGED"))
        case "unflag": if !a.flagged_only { t.append(.init(key: "FLAGGED")) }
        default: break
        }
        if !a.from.isEmpty { t.append(.init(key: "FROM", value: a.from)) }
        if !a.subject.isEmpty { t.append(.init(key: "SUBJECT", value: a.subject)) }
        if !a.text.isEmpty { t.append(.init(key: "TEXT", value: a.text)) }
        if a.older_than_days > 0 { t.append(.init(key: "BEFORE", value: imapDate(daysAgo: a.older_than_days))) }
        if a.newer_than_days > 0 { t.append(.init(key: "SINCE", value: imapDate(daysAgo: a.newer_than_days))) }
        // Dupliserte nøkkelord skader ikke, men hold det ryddig.
        var seen = Set<String>()
        return t.filter { $0.value != nil || seen.insert($0.key).inserted }
    }

    /// Sjekker planen mot serveren: finner mappene og teller e-postene. Endrer ingenting.
    func prepare(_ plan: AIPlan) async throws -> [PreparedAction] {
        guard let account else { throw AssistantError.message("Ingen konto.") }
        guard plan.actions.count <= 20 else { throw AssistantError.message("Planen ble for stor. Del opp forespørselen.") }
        var result: [PreparedAction] = []
        let client = try await IMAPClient.connect(account: account, password: try password())
        do {
            for a in plan.actions {
                guard AIPlanner.actionNames.contains(a.action) else { continue }
                guard let folder = resolveFolder(a.folder) else {
                    throw AssistantError.message("Fant ikke mappen «\(a.folder)».")
                }
                var target: MailFolder?
                if a.action == "move" {
                    guard let t = resolveFolder(a.target_folder) else {
                        throw AssistantError.message("Fant ikke mappen «\(a.target_folder)» å flytte til.")
                    }
                    guard t != folder else { continue }
                    target = t
                } else if a.action == "delete", folder.kind != .trash {
                    // Sletting = flytt til «Slettede elementer», så det kan angres. Aldri slett for godt herfra.
                    guard let trash = self.folder(.trash) else {
                        throw AssistantError.message("Fant ikke mappen «Slettede elementer», så ingenting ble slettet.")
                    }
                    target = trash
                }
                let uids = try await client.searchUIDs(folder.path, terms: Self.searchTerms(for: a))
                result.append(PreparedAction(action: a, folder: folder, target: target, uids: uids))
            }
        } catch {
            await client.logout()
            throw error
        }
        await client.logout()
        return result
    }

    /// Utfører planen etter at brukeren har trykket «Utfør».
    func execute(_ actions: [PreparedAction]) async throws -> String {
        guard let account else { throw AssistantError.message("Ingen konto.") }
        let changes = actions.filter { $0.isChange && !$0.uids.isEmpty }
        var total = 0
        if !changes.isEmpty {
            let client = try await IMAPClient.connect(account: account, password: try password())
            do {
                for p in changes {
                    switch p.action.action {
                    case "mark_read": try await client.setFlag("\\Seen", on: true, uids: p.uids, in: p.folder.path)
                    case "mark_unread": try await client.setFlag("\\Seen", on: false, uids: p.uids, in: p.folder.path)
                    case "flag": try await client.setFlag("\\Flagged", on: true, uids: p.uids, in: p.folder.path)
                    case "unflag": try await client.setFlag("\\Flagged", on: false, uids: p.uids, in: p.folder.path)
                    case "move":
                        if let t = p.target { try await client.move(uids: p.uids, from: p.folder.path, to: t.path) }
                    case "delete":
                        if let t = p.target {
                            try await client.move(uids: p.uids, from: p.folder.path, to: t.path)
                        } else {
                            try await client.expunge(uids: p.uids, in: p.folder.path)
                        }
                    default: break
                    }
                    total += p.uids.count
                }
            } catch {
                await client.logout()
                await refresh()
                throw error
            }
            await client.logout()
        }

        // «Vis»: åpne mappen og filtrer lista.
        if let show = actions.first(where: { !$0.isChange }) {
            if show.folder != selectedFolder { await select(folder: show.folder) }
            unreadOnly = show.action.unread_only
            searchText = [show.action.from, show.action.subject, show.action.text].first { !$0.isEmpty } ?? ""
        }
        currentMessage = nil
        await refresh()
        if changes.isEmpty { return actions.contains { !$0.isChange } ? "Viser e-postene." : "Ingen e-poster måtte endres." }
        return total == 1 ? "Ferdig. 1 e-post er endret." : "Ferdig. \(total) e-poster er endret."
    }
}
