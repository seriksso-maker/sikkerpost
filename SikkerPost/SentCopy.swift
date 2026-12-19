import Foundation

// Kopi i «Sendte elementer». Gmail og Outlook/Microsoft 365 lagrer sendt e-post selv;
// andre servere (Domeneshop, iCloud, Fastmail, egne servere …) gjør det ikke, så appen legger
// en kopi der med IMAP APPEND, merket som lest.

extension MailStore {
    /// Lagrer serveren selv sendt e-post i Sendt?
    static func serverSavesSent(_ a: Account) -> Bool {
        let s = a.smtpHost.lowercased()
        return s.hasSuffix("gmail.com") || s.hasSuffix("googlemail.com")
            || s.hasSuffix("office365.com") || s.hasSuffix("outlook.com") || s.hasSuffix("hotmail.com")
            || s.hasSuffix("live.com")
    }

    /// Legger en kopi av den sendte e-posten i Sendt-mappen. Feil her stopper ikke sendingen.
    func saveSentCopy(_ raw: String, account a: Account) async {
        // Svaret ditt skal vises i samtalen neste gang den åpnes.
        conversationExtras.removeAll()
        guard !Self.serverSavesSent(a) else { return }
        do {
            let client = try await IMAPClient.connect(account: a, password: try Keychain.password(for: a.email))
            defer { Task { await client.logout() } }
            guard let path = await sentFolder(for: a, client: client) else { return }
            let data = Data(raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n").utf8)
            _ = try await client.append(path, message: data, flags: "\\Seen")
            if a.email == account?.email, selectedFolder.path == path, !unified, !isLoading {
                await refresh()
            }
        } catch {
            showToast("E-posten er sendt, men kopien kom ikke i Sendt (\(error.localizedDescription)).")
        }
    }

    /// Sendt-mappen: den serveren merker som \Sent, ellers en med vanlig navn, ellers lages «Sent».
    func sentFolder(for a: Account, client: IMAPClient) async -> String? {
        if let f = folder(.sent, for: a) { return f.path }
        guard let list = try? await client.listFolders() else { return nil }
        if a.email == account?.email { folders = list; loadedFolders = true }
        folderCache[a.email] = list
        if let f = list.first(where: { $0.kind == .sent }) { return f.path }
        let names = ["sent", "sent items", "sent messages", "sendt", "sendte elementer", "sendte", "inbox.sent",
                     "inbox.sent items", "inbox.sendt", "inbox/sent"]
        if let f = list.first(where: { names.contains(MailFolder.decodeModifiedUTF7($0.path).lowercased()) }) { return f.path }
        // Domeneshop og andre Dovecot-servere bruker ofte «INBOX.» foran mappene.
        let prefix = list.contains { $0.path.uppercased().hasPrefix("INBOX.") } ? "INBOX." : ""
        let path = prefix + "Sent"
        do {
            try await client.createFolder(path)
            return path
        } catch {
            return nil
        }
    }
}
