import Foundation

enum MailError: LocalizedError {
    case connectionClosed
    case server(String)
    case insecureServer(String)
    case invalidInput(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .connectionClosed: return "Forbindelsen til serveren ble brutt."
        case .server(let msg): return "Serveren svarte: \(msg)"
        case .insecureServer(let msg): return "Avbrutt av sikkerhetshensyn: \(msg)"
        case .invalidInput(let msg): return msg
        case .timeout: return "Serveren svarte ikke i tide."
        }
    }
}

/// En TCP-forbindelse som alltid krypteres med TLS før passord eller e-post sendes.
/// Sertifikatet og vertsnavnet sjekkes av macOS (samme kontroll som Safari gjør).
/// Ugyldige eller selvsignerte sertifikater avvises – det finnes ingen "godta likevel"-knapp.
final class SecureConnection {
    private let session: URLSession
    private let task: URLSessionStreamTask
    private var buffer = Data()
    private(set) var isEncrypted = false

    init(host: String, port: Int) {
        let config = URLSessionConfiguration.ephemeral   // ingen cache, ingen cookies på disk
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        config.urlCache = nil
        session = URLSession(configuration: config)
        task = session.streamTask(withHostName: host, port: port)
        task.resume()
    }

    deinit {
        task.cancel()
        session.invalidateAndCancel()
    }

    /// Start TLS (brukes rett etter tilkobling for port 993/465, eller etter STARTTLS for port 587).
    func startTLS() {
        task.startSecureConnection()
        isEncrypted = true
    }

    func close() {
        task.closeWrite()
        task.cancel()
    }

    func write(_ string: String, timeout: TimeInterval = 60) async throws {
        try await write(Data(string.utf8), timeout: timeout)
    }

    func write(_ data: Data, timeout: TimeInterval = 60) async throws {
        try await task.write(data, timeout: timeout)
    }

    /// Leser én linje (uten CRLF på slutten).
    func readLine(timeout: TimeInterval = 60) async throws -> String {
        while true {
            if let idx = buffer.firstIndex(of: 0x0A) {
                var lineEnd = idx
                if lineEnd > buffer.startIndex, buffer[buffer.index(before: lineEnd)] == 0x0D {
                    lineEnd = buffer.index(before: lineEnd)
                }
                let line = buffer[buffer.startIndex..<lineEnd]
                let rest = buffer[buffer.index(after: idx)...]
                let text = String(decoding: line, as: UTF8.self)
                buffer = Data(rest)
                return text
            }
            try await fill(timeout: timeout)
        }
    }

    /// Leser nøyaktig `count` byte (brukes for IMAP-"literals" som inneholder selve e-posten).
    func readBytes(_ count: Int, timeout: TimeInterval = 120) async throws -> Data {
        while buffer.count < count {
            try await fill(timeout: timeout)
        }
        let chunk = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return chunk
    }

    private func fill(timeout: TimeInterval) async throws {
        let (data, atEOF) = try await task.readData(ofMinLength: 1, maxLength: 256 * 1024, timeout: timeout)
        if let data, !data.isEmpty {
            buffer.append(data)
            // Beskyttelse mot en ondsinnet server som sender uendelig mye data.
            if buffer.count > 100 * 1024 * 1024 {
                throw MailError.server("Svaret var urimelig stort og ble stoppet.")
            }
        } else if atEOF {
            throw MailError.connectionClosed
        }
    }
}
