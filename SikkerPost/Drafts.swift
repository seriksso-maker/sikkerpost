import Foundation

/// Et utkast som ligger i «Utkast»-mappen på serveren.
struct DraftRef: Equatable {
    let accountEmail: String
    let folder: String
    let messageID: String
    let uid: UInt32?
}

// MARK: - Signatur og utkast

extension MailStore {

    /// Signaturen med skillelinje («-- »), klar til å settes inn i teksten. Tom hvis kontoen ikke har signatur.
    func signatureBlock(for email: String?) -> String {
        let a = email.flatMap { account(email: $0) } ?? account
        let sig = (a?.signature ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return sig.isEmpty ? "" : "\n\n-- \n" + sig
    }

    /// Lagrer signaturen for en konto.
    func setSignature(_ text: String, for email: String) {
        guard let i = accounts.firstIndex(where: { $0.email == email }) else { return }
        accounts[i].signature = text
        Account.saveAll(accounts)
        if account?.email == email { account?.signature = text }
    }

    /// Bytter signatur i teksten når du velger en annen «Fra»-konto.
    func swapSignature(from oldEmail: String?, to newEmail: String?) {
        let old = signatureBlock(for: oldEmail)
        let new = signatureBlock(for: newEmail)
        guard old != new else { return }
        let text = NSMutableAttributedString(attributedString: draft.rich)
        let r = old.isEmpty ? NSRange(location: NSNotFound, length: 0)
                            : (text.string as NSString).range(of: old, options: .backwards)
        if r.location != NSNotFound {
            text.replaceCharacters(in: r, with: RichText.plain(new))
        } else if !new.isEmpty {
            // Sitatet ligger for seg selv, så signaturen havner nederst i teksten din.
            text.append(RichText.plain(new))
        } else {
            return
        }
        draft.rich = text
    }

    /// Har utkastet noe som er verdt å ta vare på?
    func hasContent(_ d: OutgoingDraft) -> Bool {
        let body = d.body.replacingOccurrences(of: signatureBlock(for: d.fromEmail), with: "")
        return !d.to.trimmingCharacters(in: .whitespaces).isEmpty
            || !d.subject.trimmingCharacters(in: .whitespaces).isEmpty
            || !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !d.attachments.isEmpty
    }

    /// «Utkast»-mappen til en konto. Spør serveren hvis mappene ikke er hentet ennå.
    func draftsFolder(for a: Account, client: IMAPClient) async -> String? {
        if let f = folder(.drafts, for: a) { return f.path }
        guard let list = try? await client.listFolders() else { return nil }
        if a.email == account?.email { folders = list; loadedFolders = true }
        folderCache[a.email] = list
        return list.first { $0.kind == .drafts }?.path
    }

    // MARK: Automatisk lagring

    /// Legger utkastet i «Utkast» på serveren og fjerner forrige utgave. Kjøres i kø per utkast.
    func saveDraft(_ d: OutgoingDraft) async {
        await enqueueDraftJob(d.id) { await self.performDraftSave(d) }
    }

    /// Sletter utkastet fra serveren (etter sending, eller når du forkaster det).
    func deleteServerDraft(_ id: UUID) async {
        await enqueueDraftJob(id) { await self.performDraftDelete(id) }
    }

    private func enqueueDraftJob(_ id: UUID, _ job: @escaping @MainActor () async -> Void) async {
        let previous = draftJobs[id]
        let task = Task { @MainActor in
            await previous?.value
            await job()
        }
        draftJobs[id] = task
        await task.value
    }

    private func performDraftSave(_ d: OutgoingDraft) async {
        guard !closedDrafts.contains(d.id), hasContent(d), let a = sendingAccount(for: d) else { return }
        let old = draftRefs[d.id]
        do {
            let client = try await IMAPClient.connect(account: a, password: try Keychain.password(for: a.email))
            defer { Task { await client.logout() } }
            guard let folder = await draftsFolder(for: a, client: client) else {
                draftStatus = "Fant ingen utkastmappe på serveren"
                return
            }
            var msg = OutgoingMessage(to: Self.addressList(d.to), cc: Self.addressList(d.cc),
                                      subject: d.subject, body: d.fullText, inReplyTo: d.inReplyTo,
                                      attachments: d.attachments)
            msg.html = d.fullHTML
            msg.messageID = SMTPClient.newMessageID(for: a)
            let raw = Data(SMTPClient.build(msg, account: a).utf8)
            let uid = try await client.append(folder, message: raw, flags: "\\Seen \\Draft")
            draftRefs[d.id] = DraftRef(accountEmail: a.email, folder: folder, messageID: msg.messageID ?? "", uid: uid)
            if let old, old.accountEmail == a.email {
                try? await removeDraft(old, using: client)
            } else if let old {
                await removeDraftElsewhere(old)
            }
            if draft.id == d.id {
                draftStatus = "Utkast lagret kl. " + Date().formatted(date: .omitted, time: .shortened)
            }
            if a.email == account?.email && selectedFolder.path == folder && !unified { Task { await refresh() } }
        } catch {
            if draft.id == d.id { draftStatus = "Utkastet ble ikke lagret: \(error.localizedDescription)" }
        }
    }

    private func performDraftDelete(_ id: UUID) async {
        closedDrafts.insert(id)
        guard let ref = draftRefs.removeValue(forKey: id) else { return }
        await removeDraftElsewhere(ref)
        if ref.accountEmail == account?.email && selectedFolder.path == ref.folder && !unified { await refresh() }
    }

    private func removeDraftElsewhere(_ ref: DraftRef) async {
        guard let a = account(email: ref.accountEmail),
              let client = try? await IMAPClient.connect(account: a, password: try Keychain.password(for: a.email)) else { return }
        try? await removeDraft(ref, using: client)
        await client.logout()
    }

    private func removeDraft(_ ref: DraftRef, using client: IMAPClient) async throws {
        var uids = try await client.uids(messageID: ref.messageID, in: ref.folder)
        if uids.isEmpty, let uid = ref.uid { uids = [uid] }
        try await client.expunge(uids: uids, in: ref.folder)
    }

    static func addressList(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == "," || $0 == ";" })
         .map { MIME.address(from: String($0)) }
         .filter { !$0.isEmpty }
    }

    // MARK: Fortsette på et utkast

    /// Åpner et utkast fra «Utkast»-mappen i skrivevinduet. Lagres det igjen, erstattes det gamle.
    func editDraft(_ m: MessageBody) {
        guard let uid = selectedUID, let loc = location(of: uid) else { return }
        let (a, folder, serverUID) = loc
        var d = OutgoingDraft()
        d.to = m.to
        d.cc = m.cc
        d.subject = m.subject == "(uten emne)" ? "" : m.subject
        if let html = m.html {
            let parts = RichText.splitDraft(html)
            d.rich = RichText.importHTML(parts.body) ?? RichText.plain(m.plainText ?? HTMLText.strip(parts.body))
            if let q = parts.quote, !q.isEmpty {
                d.quoteHTML = q
                d.quoteText = HTMLText.strip(q)
            }
        } else {
            d.body = m.plainText ?? ""
        }
        d.attachments = m.attachments.map {
            OutgoingAttachment(filename: $0.filename, mimeType: $0.mimeType, data: $0.data)
        }
        d.fromEmail = a.email
        draftRefs[d.id] = DraftRef(accountEmail: a.email, folder: folder, messageID: m.messageID, uid: serverUID)
        draft = d
        draftStatus = nil
        showCompose = true
    }
}
