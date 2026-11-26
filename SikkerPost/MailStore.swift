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
            await client.logout()
            messages = list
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
