import Foundation
import Security
import SwiftUI

// Kryptering og signering med S/MIME (RFC 8551), med macOS sin egen kryptografi (CMS i Security-rammeverket).
//
// - Innkommende: signaturer sjekkes, og krypterte e-poster dekrypteres med sertifikatet ditt i nøkkelringen.
// - Utgående: signer med sertifikatet ditt, krypter til mottakere vi har sertifikatet til
//   (lært fra signerte e-poster de har sendt deg, eller lagt inn i nøkkelringen).
// Du trenger et personlig S/MIME-sertifikat (f.eks. fra Actalis, gratis) importert i Nøkkelring.

struct SecurityInfo: Equatable {
    var encrypted = false
    var signed = false
    /// Innholdet er ikke endret etter at det ble signert.
    var signatureOK = false
    /// Sertifikatet er utstedt av en kjent utsteder og gjelder fortsatt.
    var trusted = false
    var signer = ""
    var problem: String?
}

enum SMIME {
    // MARK: Innkommende

    /// Sjekker en «multipart/signed»-signatur. `content` er den signerte delen nøyaktig slik den kom.
    static func verifyDetached(content: Data, signature: Data) -> SecurityInfo {
        var info = SecurityInfo(signed: true)
        var dec: CMSDecoder?
        guard CMSDecoderCreate(&dec) == errSecSuccess, let dec else {
            info.problem = "Kunne ikke sjekke signaturen."
            return info
        }
        let ok = signature.withUnsafeBytes { CMSDecoderUpdateMessage(dec, $0.baseAddress!, signature.count) } == errSecSuccess
            && CMSDecoderSetDetachedContent(dec, content as CFData) == errSecSuccess
            && CMSDecoderFinalizeMessage(dec) == errSecSuccess
        guard ok else {
            info.problem = "Signaturen kunne ikke leses."
            return info
        }
        readSigner(dec, into: &info)
        return info
    }

    /// Dekrypterer eller pakker ut «application/pkcs7-mime». Gir tilbake innholdet (en MIME-del).
    static func open(_ data: Data) -> (content: Data?, info: SecurityInfo) {
        var info = SecurityInfo()
        var dec: CMSDecoder?
        guard CMSDecoderCreate(&dec) == errSecSuccess, let dec, !data.isEmpty else {
            info.problem = "Kunne ikke lese den krypterte e-posten."
            return (nil, info)
        }
        guard data.withUnsafeBytes({ CMSDecoderUpdateMessage(dec, $0.baseAddress!, data.count) }) == errSecSuccess,
              CMSDecoderFinalizeMessage(dec) == errSecSuccess else {
            info.encrypted = true
            info.problem = "E-posten er kryptert, men MailPulse fant ikke nøkkelen som trengs. Sertifikatet ditt (med privat nøkkel) må ligge i Nøkkelring."
            return (nil, info)
        }
        var enc: DarwinBoolean = false
        CMSDecoderIsContentEncrypted(dec, &enc)
        info.encrypted = enc.boolValue
        var n = 0
        CMSDecoderGetNumSigners(dec, &n)
        if n > 0 {
            info.signed = true
            readSigner(dec, into: &info)
        }
        var content: CFData?
        CMSDecoderCopyContent(dec, &content)
        return (content as Data?, info)
    }

    private static func readSigner(_ dec: CMSDecoder, into info: inout SecurityInfo) {
        var status = CMSSignerStatus.unsigned
        var verify: OSStatus = 0
        let policy = SecPolicyCreateBasicX509()
        CMSDecoderCopySignerStatus(dec, 0, policy, true, &status, nil, &verify)
        var cert: SecCertificate?
        CMSDecoderCopySignerCert(dec, 0, &cert)
        var emails: CFArray?
        if let cert { SecCertificateCopyEmailAddresses(cert, &emails) }
        let addresses = (emails as? [String] ?? []).map { $0.lowercased() }
        info.signer = addresses.first ?? (cert.flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? "")
        switch status {
        case .valid:
            info.signatureOK = true
            info.trusted = true
        case .invalidCert, .needsDetachedContent:
            // Innholdet er urørt, men sertifikatet er ikke godkjent (f.eks. selvsignert eller utløpt).
            info.signatureOK = status == .invalidCert
            info.problem = "Sertifikatet til avsenderen er ikke godkjent av en kjent utsteder, eller har utløpt."
        case .invalidSignature:
            info.problem = "Signaturen stemmer ikke. E-posten kan være endret underveis."
        default:
            info.problem = "Signaturen kunne ikke sjekkes."
        }
        if info.signatureOK, let cert {
            for a in addresses { CertificateBook.remember(cert, for: a) }
        }
    }

    // MARK: Utgående

    /// Mitt sertifikat med privat nøkkel for denne adressen (fra Nøkkelring).
    static func identity(for email: String) -> SecIdentity? {
        let q: [String: Any] = [kSecClass as String: kSecClassIdentity,
                                kSecReturnRef as String: true,
                                kSecMatchLimit as String: kSecMatchLimitAll]
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let list = result as? [SecIdentity] else { return nil }
        let target = email.lowercased()
        for id in list {
            var cert: SecCertificate?
            guard SecIdentityCopyCertificate(id, &cert) == errSecSuccess, let cert else { continue }
            var emails: CFArray?
            SecCertificateCopyEmailAddresses(cert, &emails)
            if (emails as? [String] ?? []).contains(where: { $0.lowercased() == target }) { return id }
        }
        return nil
    }

    /// Signerer og/eller krypterer e-posten. `raw` er hele e-posten slik SMTPClient bygger den.
    static func protect(_ raw: String, sign: SecIdentity?, encryptFor recipients: [SecCertificate]) throws -> String {
        guard let split = raw.range(of: "\r\n\r\n") else { return raw }
        // Hodene om innholdet (Content-*) flyttes inn i den beskyttede delen; resten blir stående.
        var top: [String] = [], inner: [String] = []
        var currentIsInner = false
        for line in raw[..<split.lowerBound].components(separatedBy: "\r\n") {
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                if currentIsInner { inner[inner.count - 1] += "\r\n" + line } else { top[top.count - 1] += "\r\n" + line }
                continue
            }
            currentIsInner = line.lowercased().hasPrefix("content-")
            if currentIsInner { inner.append(line) } else { top.append(line) }
        }
        var entity = inner.joined(separator: "\r\n") + "\r\n\r\n" + raw[split.upperBound...]

        if let sign {
            let sig = try cms(Data(entity.utf8), signer: sign, recipients: [], detached: true)
            let b = "mailpulse-signed-" + UUID().uuidString
            entity = "Content-Type: multipart/signed; protocol=\"application/pkcs7-signature\"; micalg=sha-256; boundary=\"\(b)\"\r\n\r\n"
                + "Dette er en signert e-post (S/MIME).\r\n"
                + "--\(b)\r\n" + entity + "\r\n--\(b)\r\n"
                + "Content-Type: application/pkcs7-signature; name=\"smime.p7s\"\r\n"
                + "Content-Transfer-Encoding: base64\r\n"
                + "Content-Disposition: attachment; filename=\"smime.p7s\"\r\n\r\n"
                + sig.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
                + "\r\n--\(b)--"
        }
        if !recipients.isEmpty {
            let enc = try cms(Data(entity.utf8), signer: nil, recipients: recipients, detached: false)
            entity = "Content-Type: application/pkcs7-mime; smime-type=enveloped-data; name=\"smime.p7m\"\r\n"
                + "Content-Transfer-Encoding: base64\r\n"
                + "Content-Disposition: attachment; filename=\"smime.p7m\"\r\n\r\n"
                + enc.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        }
        return top.joined(separator: "\r\n") + "\r\n" + entity
    }

    private static func cms(_ content: Data, signer: SecIdentity?, recipients: [SecCertificate], detached: Bool) throws -> Data {
        var enc: CMSEncoder?
        guard CMSEncoderCreate(&enc) == errSecSuccess, let enc else { throw MailError.server("Kunne ikke starte kryptering.") }
        func check(_ s: OSStatus, _ what: String) throws {
            guard s == errSecSuccess else {
                let msg = SecCopyErrorMessageString(s, nil) as String? ?? "kode \(s)"
                throw MailError.server("\(what) (\(msg)).")
            }
        }
        if let signer {
            try check(CMSEncoderAddSigners(enc, signer), "Kunne ikke bruke sertifikatet ditt til å signere")
            try check(CMSEncoderSetSignerAlgorithm(enc, kCMSEncoderDigestAlgorithmSHA256), "Kunne ikke velge SHA-256")
            try check(CMSEncoderAddSignedAttributes(enc, [.attrSmimeCapabilities, .attrSigningTime]), "Kunne ikke signere")
            try check(CMSEncoderSetCertificateChainMode(enc, .chain), "Kunne ikke legge ved sertifikatet")
            try check(CMSEncoderSetHasDetachedContent(enc, detached), "Kunne ikke signere")
        }
        if !recipients.isEmpty {
            try check(CMSEncoderAddRecipients(enc, recipients as CFArray), "Kunne ikke kryptere til mottakerne")
        }
        try content.withUnsafeBytes { try check(CMSEncoderUpdateContent(enc, $0.baseAddress!, content.count), "Kunne ikke kryptere") }
        var out: CFData?
        try check(CMSEncoderCopyEncodedContent(enc, &out), "Kryptering/signering mislyktes")
        guard let out else { throw MailError.server("Kryptering/signering ga ingen data.") }
        return out as Data
    }
}

/// Sertifikatene til folk som har sendt deg signert e-post (så du kan sende dem kryptert e-post).
/// Bare offentlige sertifikater lagres; de er ikke hemmelige.
enum CertificateBook {
    private static let key = "smime.certs.v1"

    static func remember(_ cert: SecCertificate, for email: String) {
        var d = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        d[email.lowercased()] = (SecCertificateCopyData(cert) as Data).base64EncodedString()
        UserDefaults.standard.set(d, forKey: key)
    }

    static func certificate(for email: String) -> SecCertificate? {
        let e = email.lowercased()
        if let b64 = (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[e],
           let data = Data(base64Encoded: b64), let c = SecCertificateCreateWithData(nil, data as CFData) {
            return c
        }
        // Ellers: et sertifikat i nøkkelringen med denne adressen.
        let q: [String: Any] = [kSecClass as String: kSecClassCertificate,
                                kSecMatchEmailAddressIfPresent as String: e,
                                kSecReturnRef as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let r = result else { return nil }
        return (r as! SecCertificate)
    }

    static var count: Int { (UserDefaults.standard.dictionary(forKey: key) ?? [:]).count }
}

extension MailStore {
    /// Hvilke mottakere mangler vi sertifikat til?
    func missingCertificates(for d: OutgoingDraft) -> [String] {
        MIME.addressList(d.to + "," + d.cc).map(\.email).filter { CertificateBook.certificate(for: $0) == nil }
    }

    static var signByDefault: Bool { UserDefaults.standard.bool(forKey: "smime.sign.v1") }
    static var encryptWhenPossible: Bool { UserDefaults.standard.bool(forKey: "smime.encrypt.v1") }
}

// MARK: - Visning

/// Linje i e-posthodet: «Kryptert», «Signert av …» eller en advarsel.
struct SecurityBadge: View {
    let info: SecurityInfo

    var body: some View {
        HStack(spacing: 10) {
            if info.encrypted {
                Label("Kryptert (S/MIME)", systemImage: "lock.fill")
                    .foregroundColor(info.problem != nil && !info.signed ? Theme.warnText : Theme.good)
            }
            if info.signed {
                if info.signatureOK && info.trusted {
                    Label("Signert av \(info.signer)", systemImage: "checkmark.seal.fill").foregroundColor(Theme.good)
                } else if info.signatureOK {
                    Label("Signert av \(info.signer) (sertifikatet er ikke godkjent)", systemImage: "seal")
                        .foregroundColor(Theme.warnText)
                } else {
                    Label("Signaturen stemmer ikke", systemImage: "exclamationmark.triangle.fill").foregroundColor(Theme.warnText)
                }
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .help(info.problem ?? (info.encrypted ? "Bare du kunne lese denne e-posten." : "E-posten er ikke endret etter at avsenderen signerte den."))
        if let p = info.problem {
            Text(p).font(.system(size: 11)).foregroundColor(Theme.warnText).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// «Signer» og «Krypter» i skrivevinduet.
struct SMIMEToggles: View {
    @EnvironmentObject var store: MailStore
    /// Følger utkastet (det ligger utenfor MailStore, se DraftModel).
    @ObservedObject private var draftModel = DraftModel.shared
    @State private var hasIdentity = false

    var body: some View {
        let missing = store.missingCertificates(for: store.draft)
        let hasRecipients = !MIME.addressList(store.draft.to + "," + store.draft.cc).isEmpty
        // Vises bare når det er noe å velge (sertifikat funnet, eller alle mottakerne har sertifikat).
        let canEncrypt = hasRecipients && missing.isEmpty
        HStack(spacing: 8) {
            if hasIdentity || canEncrypt {
            Toggle(isOn: $store.draft.sign) {
                Label("Signer", systemImage: "signature")
            }
            .toggleStyle(.button)
            .disabled(!hasIdentity)
            .help(hasIdentity ? "Signer e-posten med S/MIME-sertifikatet ditt, så mottakeren ser at den er fra deg og ikke endret."
                              : "Fant ikke noe S/MIME-sertifikat for \(fromEmail) i Nøkkelring. Se Innstillinger → Kryptering.")
            Toggle(isOn: $store.draft.encrypt) {
                Label("Krypter", systemImage: store.draft.encrypt ? "lock.fill" : "lock.open")
            }
            .toggleStyle(.button)
            .disabled(!hasRecipients || !missing.isEmpty)
            .help(missing.isEmpty ? "Krypter e-posten med S/MIME, så bare mottakerne kan lese den."
                                  : "Mangler sertifikat for: \(missing.joined(separator: ", ")). De må sende deg en signert e-post først.")
            }
        }
        .fixedSize()
        .labelStyle(.titleAndIcon)
        .controlSize(.small)
        .font(.system(size: 12))
        .onAppear(perform: refresh)
        .onChange(of: store.draft.fromEmail) { _ in refresh() }
        .onChange(of: missing.isEmpty && hasRecipients) { ok in
            if !ok { store.draft.encrypt = false }
            else if MailStore.encryptWhenPossible { store.draft.encrypt = true }
        }
    }

    private var fromEmail: String { store.draft.fromEmail ?? store.account?.email ?? "" }

    private func refresh() {
        hasIdentity = SMIME.identity(for: fromEmail) != nil
        if !hasIdentity { store.draft.sign = false }
        else if MailStore.signByDefault && !store.draft.sign { store.draft.sign = true }
    }
}

struct EncryptionSettings: View {
    @EnvironmentObject var store: MailStore
    @AppStorage("smime.sign.v1") private var signDefault = false
    @AppStorage("smime.encrypt.v1") private var encryptDefault = false
    @State private var found: [String: Bool] = [:]

    var body: some View {
        Form {
            Section {
                ForEach(store.accounts, id: \.email) { a in
                    HStack {
                        Text(a.email)
                        Spacer()
                        if found[a.email] == true {
                            Label("Sertifikat funnet", systemImage: "checkmark.seal.fill").foregroundColor(Theme.good)
                        } else {
                            Label("Ingen sertifikat", systemImage: "xmark.seal").foregroundColor(Theme.neutralText)
                        }
                    }
                    .font(.system(size: 12.5))
                }
                Button("Se etter sertifikater på nytt") { refresh() }
            } header: {
                Text("Dine S/MIME-sertifikater").font(.headline)
            } footer: {
                Text("For å signere og kryptere trenger du et personlig S/MIME-sertifikat for e-postadressen din (f.eks. gratis fra Actalis). Dobbeltklikk på .p12-filen for å legge det i Nøkkelring. macOS kan spørre om MailPulse får bruke nøkkelen.")
                    .font(.caption).foregroundColor(Theme.neutralText).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Signer alltid når jeg har sertifikat", isOn: $signDefault)
                Toggle("Krypter automatisk når alle mottakerne har sertifikat", isOn: $encryptDefault)
                Text("MailPulse kjenner sertifikatene til \(CertificateBook.count) personer (fra signerte e-poster de har sendt deg).")
                    .font(.caption).foregroundColor(Theme.neutralText)
            } header: {
                Text("Sending").font(.headline)
            } footer: {
                Text("PGP støttes ikke ennå. Det krever et eget krypteringsbibliotek som ikke følger med macOS.")
                    .font(.caption).foregroundColor(Theme.neutralText)
            }
        }
        .groupedFormIfAvailable()
        .padding(.vertical, 8)
        .onAppear(perform: refresh)
    }

    private func refresh() {
        var f: [String: Bool] = [:]
        for a in store.accounts { f[a.email] = SMIME.identity(for: a.email) != nil }
        found = f
    }
}
