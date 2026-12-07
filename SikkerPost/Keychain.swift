import Foundation
import Security

/// Lagrer passordet kryptert i macOS-nøkkelringen.
/// - Kun tilgjengelig når Macen er låst opp.
/// - "ThisDeviceOnly": følger ikke med i sikkerhetskopier eller iCloud-nøkkelring.
enum Keychain {
    private static let service = "no.steinar.sikkerpost"

    /// Passordene holdes i minnet mens appen er åpen, så nøkkelringen bare blir spurt én gang per konto
    /// (ikke ved hver eneste tilkobling). Lagres aldri på disk utenfor nøkkelringen.
    private static var cache: [String: String] = [:]
    private static let lock = NSLock()

    enum KeychainError: LocalizedError {
        case status(OSStatus)
        case oldItemLocked
        var errorDescription: String? {
            switch self {
            case .oldItemLocked:
                return "Det ligger et gammelt passord for denne kontoen i nøkkelringen som MailPulse ikke får endre. " +
                    "Åpne «Nøkkelringtilgang», søk etter «no.steinar.sikkerpost», slett oppføringen og trykk «Koble til» igjen."
            case .status(let s):
                return (SecCopyErrorMessageString(s, nil) as String?) ?? "Nøkkelringfeil \(s)"
            }
        }
    }

    /// Lagrer eller oppdaterer passordet. Finnes det fra før, oppdateres det i stedet for å legge til et nytt.
    static func savePassword(_ password: String, for account: String) throws {
        let data = Data(password.utf8)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        // 1) Finnes det fra før? Oppdater det.
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        lock.lock(); cache[account] = password; lock.unlock()
        let updateStatus = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess { return }

        // 2) Ellers (eller hvis oppdatering ble nektet): fjern eventuelt gammelt og legg til nytt.
        if updateStatus != errSecItemNotFound {
            SecItemDelete(base as CFDictionary)
        }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "MailPulse (\(account))"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecSuccess { return }
        if status == errSecDuplicateItem { throw KeychainError.oldItemLocked }
        throw KeychainError.status(status)
    }

    static func password(for account: String) throws -> String {
        lock.lock()
        let cached = cache[account]
        lock.unlock()
        if let cached { return cached }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let pw = String(data: data, encoding: .utf8) else {
            throw KeychainError.status(status)
        }
        lock.lock(); cache[account] = pw; lock.unlock()
        return pw
    }

    static func deletePassword(for account: String) {
        lock.lock(); cache[account] = nil; lock.unlock()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
