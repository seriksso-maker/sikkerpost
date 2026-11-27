import Foundation
import SwiftUI

/// Appens tilstand. E-post holdes kun i minnet – ingenting lagres på disken.
@MainActor
final class MailStore: ObservableObject {
    @Published var account: Account? = Account.load()
    @Published var messages: [MessageSummary] = []
    @Published var selectedUID: UInt32?
    @Published var currentMessage: MessageBody?
    @Published var isLoading = false
    @Published var isLoadingMessage = false
    @Published var errorMessage: String?
    @Published var showCompose = false
    @Published var draft = OutgoingDraft()
    /// Adresser du har sendt e-post til. Hentes fra «Sendt»-mappen og holdes bare i minnet.
    @Published var knownSenders: Set<String> = []
    /// Adresser du selv har sagt at du stoler på.
    @Published var trustedSenders: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "trustedSenders.v1") ?? [])
    @Published var searchText = ""
    private var junkFolder: String?
    private var loadedKnownSenders = false

    private let fetchCount = 50

    struct OutgoingDraft {
        var to = ""
        var cc = ""
        var subject = ""
        var body = ""
        var inReplyTo: String?
    }

    // MARK: - Konto

    /// Tester innloggingen før noe lagres.
    func addAccount(_ account: Account, password: String) async throws {
        let client = try await IMAPClient.connect(account: account, password: password)
        await client.logout()
        try Keychain.savePassword(password, for: account.email)
        account.save()
        self.account = account
        await refresh()
    }

    func signOut() {
        if let a = account { Keychain.deletePassword(for: a.email) }
        Account.remove()
        account = nil
        messages = []
        currentMessage = nil
        selectedUID = nil
        knownSenders = []
        loadedKnownSenders = false
        junkFolder = nil
    }

    private func password() throws -> String {
        guard let a = account else { throw MailError.invalidInput("Ingen konto.") }
        return try Keychain.password(for: a.email)
    }

    // MARK: - Lese

    func refresh() async {
        guard let account else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let client = try await IMAPClient.connect(account: account, password: try password())
            let list = try await client.fetchRecent(count: fetchCount)
            messages = list
            if !loadedKnownSenders {
                // Valgfritt: feiler dette, virker appen som før, bare uten «Kjent avsender».
                if let folders = try? await client.specialFolders() { junkFolder = folders.junk }
                if let known = try? await client.sentRecipients(limit: 300) {
                    knownSenders = known
                    loadedKnownSenders = true
                }
            }
            await client.logout()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func open(uid: UInt32) async {
        guard let account else { return }
        isLoadingMessage = true
        currentMessage = nil
        defer { isLoadingMessage = false }
        do {
            let client = try await IMAPClient.connect(account: account, password: try password())
            let body = try await client.fetchMessage(uid: uid)
            await client.logout()
            guard selectedUID == uid else { return }   // brukeren har valgt en annen melding imens
            currentMessage = body
            if let i = messages.firstIndex(where: { $0.uid == uid }) { messages[i].seen = true }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Sikkerhet

    var filteredMessages: [MessageSummary] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return messages }
        return messages.filter { $0.from.lowercased().contains(q) || $0.subject.lowercased().contains(q) }
    }

    var unreadCount: Int { messages.filter { !$0.seen }.count }

    func assessment(for m: MessageSummary) -> SafetyAssessment {
        Safety.assess(from: m.from, replyTo: m.replyTo, subject: m.subject, authResults: m.authResults,
                      known: knownSenders, trusted: trustedSenders)
    }

    func assessment(for m: MessageBody) -> SafetyAssessment {
        Safety.assess(from: m.from, replyTo: m.replyTo, subject: m.subject, authResults: m.authResults,
                      known: knownSenders, trusted: trustedSenders)
    }

    func trustSender(of m: MessageBody) {
        let address = MIME.address(from: m.from).lowercased()
        guard !address.isEmpty else { return }
        trustedSenders.insert(address)
        UserDefaults.standard.set(Array(trustedSenders).sorted(), forKey: "trustedSenders.v1")
    }

    /// Flytter den åpne e-posten til søppelpost-mappen på serveren.
    func moveCurrentToJunk() async {
        guard let account, let uid = selectedUID else { return }
        do {
            let client = try await IMAPClient.connect(account: account, password: try password())
            var folder = junkFolder
            if folder == nil { folder = try await client.specialFolders().junk }
            guard let folder else {
                await client.logout()
                errorMessage = "Fant ingen søppelpost-mappe på serveren."
                return
            }
            junkFolder = folder
            try await client.move(uid: uid, to: folder)
            await client.logout()
            messages.removeAll { $0.uid == uid }
            selectedUID = nil
            currentMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Skrive

    func compose() {
        draft = OutgoingDraft()
        showCompose = true
    }

    func reply() {
        guard let m = currentMessage else { return }
        var d = OutgoingDraft()
        d.to = MIME.address(from: m.from)
        d.subject = m.subject.lowercased().hasPrefix("re:") ? m.subject : "Re: \(m.subject)"
        let quoted = (m.plainText ?? HTMLText.strip(m.html ?? ""))
            .components(separatedBy: .newlines).map { "> " + $0 }.joined(separator: "\n")
        d.body = "\n\n\(MIME.displayName(from: m.from)) skrev:\n\(quoted)"
        d.inReplyTo = m.messageID
        draft = d
        showCompose = true
    }

    func send() async throws {
        guard let account else { return }
        func list(_ s: String) -> [String] {
            s.split(whereSeparator: { $0 == "," || $0 == ";" })
             .map { MIME.address(from: String($0)) }
             .filter { !$0.isEmpty }
        }
        let msg = OutgoingMessage(to: list(draft.to), cc: list(draft.cc),
                                  subject: draft.subject, body: draft.body, inReplyTo: draft.inReplyTo)
        try await SMTPClient.send(msg, account: account, password: try password())
        showCompose = false
        draft = OutgoingDraft()
    }
}
