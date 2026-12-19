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
    /// Hvor langt i `buffer` som er lest (bufferen starter alltid på indeks 0).
    private var head = 0
    private(set) var isEncrypted = false
    /// Satt når lesing/skriving har feilet eller forbindelsen er lukket. Da kan den ikke brukes om igjen.
    private(set) var broken = false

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
    /// Har serveren (eller noen på veien) sendt mer ukryptert data enn svaret på STARTTLS, avbrytes det:
    /// slike byte kunne ellers blitt lest som om de kom over den krypterte forbindelsen («STARTTLS-injeksjon»).
    func startTLS() throws {
        guard head == buffer.count else {
            broken = true
            throw MailError.insecureServer("Serveren sendte ukryptert data før krypteringen startet.")
        }
        buffer.removeAll(keepingCapacity: true)
        head = 0
        task.startSecureConnection()
        isEncrypted = true
    }

    func close() {
        broken = true
        task.closeWrite()
        task.cancel()
    }

    func write(_ string: String, timeout: TimeInterval = 60) async throws {
        try await write(Data(string.utf8), timeout: timeout)
    }

    func write(_ data: Data, timeout: TimeInterval = 60) async throws {
        do {
            try await task.write(data, timeout: timeout)
        } catch {
            broken = true
            throw error
        }
    }

    /// Leser én linje (uten CRLF på slutten).
    func readLine(timeout: TimeInterval = 60) async throws -> String {
        var searchFrom = head
        while true {
            if let idx = buffer[searchFrom...].firstIndex(of: 0x0A) {
                var lineEnd = idx
                if lineEnd > head, buffer[lineEnd - 1] == 0x0D { lineEnd -= 1 }
                let text = String(decoding: buffer[head..<lineEnd], as: UTF8.self)
                head = idx + 1
                compact()
                return text
            }
            searchFrom = buffer.count
            try await fill(timeout: timeout)
        }
    }

    /// Leser nøyaktig `count` byte (brukes for IMAP-"literals" som inneholder selve e-posten).
    func readBytes(_ count: Int, timeout: TimeInterval = 120) async throws -> Data {
        while buffer.count - head < count {
            try await fill(timeout: timeout)
        }
        let chunk = buffer.subdata(in: head..<(head + count))
        head += count
        compact()
        return chunk
    }

    /// Fjerner det som er lest fra starten av bufferen, men bare innimellom (å kopiere hver gang er tregt).
    private func compact() {
        if head == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            head = 0
        } else if head > 512 * 1024 {
            buffer = buffer.subdata(in: head..<buffer.count)
            head = 0
        }
    }

    private func fill(timeout: TimeInterval) async throws {
        let data: Data?
        let atEOF: Bool
        do {
            (data, atEOF) = try await task.readData(ofMinLength: 1, maxLength: 256 * 1024, timeout: timeout)
        } catch {
            broken = true
            throw error
        }
        if let data, !data.isEmpty {
            buffer.append(data)
            // Beskyttelse mot en ondsinnet server som sender uendelig mye data.
            if buffer.count - head > 100 * 1024 * 1024 {
                broken = true
                throw MailError.server("Svaret var urimelig stort og ble stoppet.")
            }
        } else if atEOF {
            broken = true
            throw MailError.connectionClosed
        }
    }
}
