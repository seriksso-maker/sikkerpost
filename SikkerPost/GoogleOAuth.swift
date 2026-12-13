import Foundation
import AppKit
import AuthenticationServices
import CryptoKit
import SwiftUI

// «Logg inn med Google» for Gmail, så du slipper app-passord (OAuth 2.0 med PKCE, RFC 7636/8252).
// Innloggingen skjer i nettleservinduet til macOS; MailPulse ser aldri Google-passordet ditt.
// Det som lagres i nøkkelringen er en «refresh token» (i stedet for passordet), som kan trekkes
// tilbake når som helst på myaccount.google.com/permissions.
// IMAP og SMTP logger inn med XOAUTH2 og et tilgangsbevis som varer en time og fornyes automatisk.

enum GoogleOAuth {
    static let authKind = "google"
    /// Klient-ID av typen «iOS» fra Google Cloud (ingen hemmelighet). Kan også limes inn i appen.
    static let builtInClientID = "670406307674-kl0gjg48up06uoo2jk80jpr0ea9hatt2.apps.googleusercontent.com"
    static let clientIDKey = "google.clientID.v1"

    static var clientID: String {
        let own = UserDefaults.standard.string(forKey: clientIDKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return own.isEmpty ? builtInClientID : own
    }

    /// «123-abc.apps.googleusercontent.com» → «com.googleusercontent.apps.123-abc».
    static var redirectScheme: String {
        let id = clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
        return "com.googleusercontent.apps." + id
    }
    static var redirectURI: String { redirectScheme + ":/oauth2redirect" }

    static func isValidClientID(_ s: String) -> Bool {
        s.range(of: "^[0-9]+-[a-z0-9]+\\.apps\\.googleusercontent\\.com$", options: .regularExpression) != nil
    }

    // MARK: Innlogging

    struct SignInResult {
        let email: String
        let name: String
        let refreshToken: String
    }

    private static var activeSession: ASWebAuthenticationSession?
    private static let presenter = Presenter()

    @MainActor
    static func signIn(hint: String? = nil) async throws -> SignInResult {
        guard isValidClientID(clientID) else {
            throw MailError.invalidInput("Google-innlogging er ikke satt opp ennå (mangler klient-ID).")
        }
        let verifier = randomURLSafe(48)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = randomURLSafe(16)
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "https://mail.google.com/ openid email profile"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent")
        ]
        if let hint, !hint.isEmpty { c.queryItems?.append(.init(name: "login_hint", value: hint)) }

        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: redirectScheme) { url, error in
                if let url { cont.resume(returning: url) }
                else if let e = error as? ASWebAuthenticationSessionError, e.code == .canceledLogin {
                    cont.resume(throwing: MailError.invalidInput("Innloggingen ble avbrutt."))
                } else {
                    cont.resume(throwing: MailError.server("Google-innloggingen feilet: \(error?.localizedDescription ?? "ukjent feil")"))
                }
            }
            session.presentationContextProvider = presenter
            session.prefersEphemeralWebBrowserSession = false
            activeSession = session
            if !session.start() {
                cont.resume(throwing: MailError.server("Kunne ikke åpne Google-innloggingen."))
            }
        }
        activeSession = nil
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state else {
            throw MailError.server("Svaret fra Google stemte ikke (state). Prøv igjen.")
        }
        if let err = items.first(where: { $0.name == "error" })?.value {
            throw MailError.server(err == "access_denied" ? "Du ga ikke MailPulse tilgang." : "Google avviste innloggingen (\(err)).")
        }
        guard let code = items.first(where: { $0.name == "code" })?.value else {
            throw MailError.server("Fikk ingen kode fra Google.")
        }
        let json = try await tokenRequest([
            "code": code, "client_id": clientID, "redirect_uri": redirectURI,
            "grant_type": "authorization_code", "code_verifier": verifier
        ])
        guard let refresh = json["refresh_token"] as? String, let access = json["access_token"] as? String else {
            throw MailError.server("Google ga ikke tilgang til e-posten. Prøv igjen, og huk av for Gmail.")
        }
        let claims = (json["id_token"] as? String).flatMap(decodeJWT) ?? [:]
        guard let email = (claims["email"] as? String)?.lowercased() else {
            throw MailError.server("Fant ikke e-postadressen i svaret fra Google.")
        }
        TokenCache.shared.store(access, expiresIn: json["expires_in"] as? Double ?? 3000, for: refresh)
        return SignInResult(email: email, name: claims["name"] as? String ?? "", refreshToken: refresh)
    }

    // MARK: Tilgangsbevis

    /// Et gyldig tilgangsbevis for kontoen (fornyes med refresh token når det er gått ut).
    static func accessToken(refreshToken: String) async throws -> String {
        if let t = TokenCache.shared.token(for: refreshToken) { return t }
        let json: [String: Any]
        do {
            json = try await tokenRequest(["client_id": clientID, "grant_type": "refresh_token", "refresh_token": refreshToken])
        } catch MailError.server(let m) where m.contains("invalid_grant") {
            throw MailError.server("Google-innloggingen har gått ut eller er trukket tilbake. Fjern kontoen og logg inn med Google på nytt.")
        }
        guard let access = json["access_token"] as? String else { throw MailError.server("Fikk ikke fornyet Google-innloggingen.") }
        TokenCache.shared.store(access, expiresIn: json["expires_in"] as? Double ?? 3000, for: refreshToken)
        return access
    }

    /// SASL XOAUTH2: base64("user=" + e-post + ^A + "auth=Bearer " + token + ^A^A).
    static func xoauth2(user: String, token: String) -> String {
        Data("user=\(user)\u{1}auth=Bearer \(token)\u{1}\u{1}".utf8).base64EncodedString()
    }

    private static func tokenRequest(_ params: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        req.httpBody = params.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        let data: Data, resp: URLResponse
        do {
            (data, resp) = try await URLSession(configuration: .ephemeral).data(for: req)
        } catch {
            throw MailError.server("Fikk ikke kontakt med Google. Sjekk internettforbindelsen.")
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            let e = json["error"] as? String ?? "ukjent"
            throw MailError.server("Google svarte med en feil (\(e)): \(json["error_description"] as? String ?? "")")
        }
        return json
    }

    private static func decodeJWT(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func randomURLSafe(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return Data(b).base64URL
    }

    final class Presenter: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            NSApp.keyWindow ?? NSApp.windows.first ?? NSWindow()
        }
    }
}

/// Tilgangsbevis i minnet (aldri på disk). Nøkkel: refresh token.
final class TokenCache {
    static let shared = TokenCache()
    private var tokens: [String: (String, Date)] = [:]
    private let lock = NSLock()

    func token(for refresh: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let e = tokens[refresh], e.1 > Date().addingTimeInterval(60) else { return nil }
        return e.0
    }

    func store(_ token: String, expiresIn: Double, for refresh: String) {
        lock.lock(); defer { lock.unlock() }
        tokens[refresh] = (token, Date().addingTimeInterval(expiresIn))
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension MailStore {
    /// Legger til en Gmail-konto med Google-innlogging. Refresh token lagres i nøkkelringen.
    func addGoogleAccount(displayName: String, hint: String?) async throws {
        let r = try await GoogleOAuth.signIn(hint: hint)
        let p = Provider.all[0]
        let a = Account(email: r.email, displayName: displayName.isEmpty ? r.name : displayName, username: r.email,
                        imapHost: p.imapHost, imapPort: 993, smtpHost: p.smtpHost, smtpPort: p.smtpPort,
                        auth: GoogleOAuth.authKind)
        try await addAccount(a, password: r.refreshToken)
    }
}

/// Knappen «Logg inn med Google» i kontoskjemaet, med felt for klient-ID hvis den mangler.
struct GoogleSignInSection: View {
    @EnvironmentObject var store: MailStore
    let name: String
    let email: String
    @Binding var error: String?
    @Binding var busy: Bool
    @AppStorage(GoogleOAuth.clientIDKey) private var ownClientID = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if GoogleOAuth.isValidClientID(GoogleOAuth.clientID) {
                Button { Task { await signIn() } } label: {
                    Label("Logg inn med Google", systemImage: "person.badge.key.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
                Text("Anbefalt for Gmail: du logger inn hos Google og slipper app-passord. Eller bruk app-passord under.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Google-innlogging er ikke satt opp ennå. Lim inn klient-ID-en fra Google Cloud (slutter på .apps.googleusercontent.com), eller bruk app-passord under.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("Klient-ID fra Google Cloud", text: $ownClientID)
            }
        }
    }

    private func signIn() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await store.addGoogleAccount(displayName: name.trimmingCharacters(in: .whitespaces),
                                             hint: email.trimmingCharacters(in: .whitespaces))
        } catch {
            self.error = error.localizedDescription
        }
    }
}
