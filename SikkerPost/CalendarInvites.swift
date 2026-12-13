import SwiftUI
import AppKit

// Kalenderinvitasjoner (iCalendar / iTIP, RFC 5545/5546). Invitasjonen vises som et kort over e-posten.
// «Godta», «Kanskje» og «Avslå» sender et svar til den som inviterte (slik Outlook, Gmail og Kalender gjør).
// «Legg i Kalender» åpner invitasjonen i Kalender-appen på Mac-en, så du selv bekrefter der.

struct CalendarInvite: Equatable {
    var method = ""            // REQUEST, CANCEL, REPLY …
    var uid = ""
    var summary = ""
    var location = ""
    var description = ""
    var start: Date?
    var end: Date?
    var allDay = false
    var organizerEmail = ""
    var organizerName = ""
    var sequence = "0"
    var attendees: [(name: String, email: String, status: String)] = []
    /// Linjene som kopieres uendret inn i svaret.
    var rawStart = ""
    var rawEnd = ""
    var rawOrganizer = ""
    var rawRecurrenceID = ""
    /// Hele kalenderfilen (til «Legg i Kalender»).
    var ics = ""

    static func == (a: CalendarInvite, b: CalendarInvite) -> Bool { a.uid == b.uid && a.sequence == b.sequence && a.method == b.method }

    var isCancel: Bool { method == "CANCEL" }
    var isRequest: Bool { method == "REQUEST" || method.isEmpty }

    // MARK: Tolke

    static func parse(_ text: String) -> CalendarInvite? {
        // «Folding»: en linje som starter med mellomrom eller tab hører til linjen over.
        var lines: [String] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if (raw.hasPrefix(" ") || raw.hasPrefix("\t")), !lines.isEmpty {
                lines[lines.count - 1] += raw.dropFirst()
            } else {
                lines.append(raw)
            }
        }
        var inv = CalendarInvite()
        inv.ics = text
        var inEvent = false, done = false, nested = 0
        for line in lines {
            let upper = line.uppercased()
            if upper.hasPrefix("METHOD:") { inv.method = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces).uppercased() }
            if upper == "BEGIN:VEVENT" { if !done { inEvent = true }; continue }
            if upper == "END:VEVENT" { if inEvent { done = true }; inEvent = false; continue }
            guard inEvent else { continue }
            if upper.hasPrefix("BEGIN:") { nested += 1; continue }   // VALARM o.l.
            if upper.hasPrefix("END:") { nested -= 1; continue }
            guard nested == 0, let colon = line.firstIndex(of: ":") else { continue }
            let head = String(line[..<colon])
            let value = String(line[line.index(after: colon)...])
            let parts = head.split(separator: ";").map(String.init)
            let name = parts.first?.uppercased() ?? ""
            var params: [String: String] = [:]
            for p in parts.dropFirst() {
                let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { params[kv[0].uppercased()] = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            }
            switch name {
            case "UID": inv.uid = value
            case "SUMMARY": inv.summary = unescape(value)
            case "LOCATION": inv.location = unescape(value)
            case "DESCRIPTION": inv.description = unescape(value)
            case "SEQUENCE": inv.sequence = value.trimmingCharacters(in: .whitespaces)
            case "RECURRENCE-ID": inv.rawRecurrenceID = line
            case "DTSTART":
                inv.rawStart = line
                inv.allDay = params["VALUE"]?.uppercased() == "DATE" || value.count == 8
                inv.start = date(value, tzid: params["TZID"])
            case "DTEND":
                inv.rawEnd = line
                inv.end = date(value, tzid: params["TZID"])
            case "ORGANIZER":
                inv.rawOrganizer = line
                inv.organizerEmail = mailto(value)
                inv.organizerName = params["CN"] ?? ""
            case "ATTENDEE":
                inv.attendees.append((params["CN"] ?? "", mailto(value), params["PARTSTAT"]?.uppercased() ?? ""))
            default: break
            }
        }
        guard done || !inv.uid.isEmpty, !inv.uid.isEmpty else { return nil }
        return inv
    }

    private static func mailto(_ v: String) -> String {
        var s = v.trimmingCharacters(in: .whitespaces)
        if s.lowercased().hasPrefix("mailto:") { s = String(s.dropFirst(7)) }
        return s.lowercased()
    }

    private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\N", with: "\n")
         .replacingOccurrences(of: "\\,", with: ",").replacingOccurrences(of: "\\;", with: ";")
         .replacingOccurrences(of: "\\\\", with: "\\")
    }

    /// 20261214T100000Z, 20261214T100000 (med TZID) eller 20261214 (hele dagen).
    static func date(_ v: String, tzid: String?) -> Date? {
        let s = v.trimmingCharacters(in: .whitespaces)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        if s.count == 8 {
            f.dateFormat = "yyyyMMdd"
            f.timeZone = .current
            return f.date(from: s)
        }
        if s.hasSuffix("Z") {
            f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            f.timeZone = TimeZone(identifier: "UTC")
            return f.date(from: s)
        }
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        f.timeZone = tzid.flatMap(timeZone(for:)) ?? .current
        return f.date(from: s)
    }

    /// Outlook bruker Windows-navn på tidssoner («W. Europe Standard Time»).
    private static func timeZone(for id: String) -> TimeZone? {
        if let tz = TimeZone(identifier: id) { return tz }
        let windows: [String: String] = [
            "W. Europe Standard Time": "Europe/Oslo", "Romance Standard Time": "Europe/Paris",
            "Central Europe Standard Time": "Europe/Budapest", "Central European Standard Time": "Europe/Warsaw",
            "GMT Standard Time": "Europe/London", "Greenwich Standard Time": "Atlantic/Reykjavik",
            "FLE Standard Time": "Europe/Helsinki", "E. Europe Standard Time": "Europe/Bucharest",
            "Eastern Standard Time": "America/New_York", "Pacific Standard Time": "America/Los_Angeles",
            "Central Standard Time": "America/Chicago", "UTC": "UTC"
        ]
        return windows[id].flatMap(TimeZone.init(identifier:))
    }

    /// «Mandag 14. desember, 10:00–11:00».
    var whenText: String {
        guard let start else { return "Tidspunkt ukjent" }
        let day = DateFormatter()
        day.locale = Locale(identifier: "nb_NO")
        day.dateFormat = "EEEE d. MMMM yyyy"
        var s = day.string(from: start).capitalized(with: Locale(identifier: "nb_NO"))
        if allDay {
            if let end, let last = Calendar.current.date(byAdding: .day, value: -1, to: end),
               !Calendar.current.isDate(last, inSameDayAs: start) {
                s += " – " + day.string(from: last)
            }
            return s + " (hele dagen)"
        }
        let t = DateFormatter()
        t.dateFormat = "HH:mm"
        s += ", " + t.string(from: start)
        if let end {
            s += Calendar.current.isDate(end, inSameDayAs: start) ? "–" + t.string(from: end)
                                                                    : " – " + day.string(from: end) + " " + t.string(from: end)
        }
        return s
    }

    // MARK: Svar

    enum Response: String, CaseIterable {
        case accepted = "ACCEPTED", tentative = "TENTATIVE", declined = "DECLINED"
        var title: String {
            switch self {
            case .accepted: return "Godta"
            case .tentative: return "Kanskje"
            case .declined: return "Avslå"
            }
        }
        var subjectPrefix: String {
            switch self {
            case .accepted: return "Godtatt"
            case .tentative: return "Foreløpig godtatt"
            case .declined: return "Avslått"
            }
        }
        var icon: String {
            switch self {
            case .accepted: return "checkmark.circle.fill"
            case .tentative: return "questionmark.circle.fill"
            case .declined: return "xmark.circle.fill"
            }
        }
    }

    /// Svaret til arrangøren (METHOD:REPLY).
    func replyICS(_ r: Response, me: String, myName: String) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;")
             .replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: "\n", with: "\\n")
        }
        let stamp: String = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            return f.string(from: Date())
        }()
        let cn = myName.replacingOccurrences(of: "\"", with: "")
        var lines = ["BEGIN:VCALENDAR", "PRODID:-//Grotbekklia AS//MailPulse//NO", "VERSION:2.0", "METHOD:REPLY",
                     "BEGIN:VEVENT", "UID:\(uid)", "DTSTAMP:\(stamp)", "SEQUENCE:\(sequence)"]
        for raw in [rawRecurrenceID, rawStart, rawEnd, rawOrganizer] where !raw.isEmpty { lines.append(raw) }
        lines.append("ATTENDEE;PARTSTAT=\(r.rawValue)" + (cn.isEmpty ? "" : ";CN=\"\(cn)\"") + ":mailto:\(me)")
        lines.append("SUMMARY:\(esc(summary))")
        lines += ["END:VEVENT", "END:VCALENDAR"]
        return lines.map(Self.fold).joined(separator: "\r\n") + "\r\n"
    }

    /// Lange linjer brytes ved 74 tegn (RFC 5545 3.1).
    private static func fold(_ line: String) -> String {
        guard line.utf8.count > 74 else { return line }
        var out = "", count = 0
        for ch in line {
            let n = String(ch).utf8.count
            if count + n > 74 { out += "\r\n "; count = 1 }
            out.append(ch); count += n
        }
        return out
    }
}

// MARK: - Husker hva du har svart

enum InviteResponses {
    private static let key = "invites.replied.v1"
    static func get(_ uid: String) -> CalendarInvite.Response? {
        (UserDefaults.standard.dictionary(forKey: key)?[uid] as? String).flatMap(CalendarInvite.Response.init(rawValue:))
    }
    static func set(_ r: CalendarInvite.Response, for uid: String) {
        var d = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        d[uid] = r.rawValue
        if d.count > 500 { d = Dictionary(uniqueKeysWithValues: d.suffix(400).map { ($0.key, $0.value) }) }
        UserDefaults.standard.set(d, forKey: key)
    }
}

extension MailStore {
    /// Sender svaret på en invitasjon til arrangøren, fra kontoen invitasjonen kom til.
    func respond(to invite: CalendarInvite, _ r: CalendarInvite.Response, message m: MessageBody) async throws {
        guard let a = (m.accountEmail.isEmpty ? nil : account(email: m.accountEmail)) ?? account else {
            throw MailError.invalidInput("Ingen konto.")
        }
        let organizer = invite.organizerEmail.isEmpty ? MIME.address(from: m.from) : invite.organizerEmail
        guard SMTPClient.isSafeAddress(organizer) else { throw MailError.invalidInput("Fant ikke adressen til den som inviterte.") }
        // Svar som den adressen som faktisk er invitert, hvis det er en av dine.
        let mine = Set(accounts.map { $0.email.lowercased() })
        let me = invite.attendees.first { mine.contains($0.email) }?.email ?? a.email
        let name = a.displayName.isEmpty ? a.email : a.displayName
        var msg = OutgoingMessage(to: [organizer], cc: [],
                                  subject: "\(r.subjectPrefix): \(invite.summary)",
                                  body: "\(name) har svart «\(r.subjectPrefix.lowercased())» på invitasjonen «\(invite.summary)» (\(invite.whenText)).",
                                  inReplyTo: m.messageID)
        msg.calendar = invite.replyICS(r, me: me, myName: name)
        try await SMTPClient.send(msg, account: a, password: try Keychain.password(for: a.email))
        InviteResponses.set(r, for: invite.uid)
    }

    /// Åpner invitasjonen i Kalender-appen (der du legger den inn).
    func openInCalendar(_ invite: CalendarInvite) {
        let att = Attachment(filename: "invitasjon.ics", mimeType: "text/calendar", data: Data(invite.ics.utf8))
        AttachmentOpener.open(att)
    }
}

// MARK: - Kortet over e-posten

struct InviteCard: View {
    @EnvironmentObject var store: MailStore
    let invite: CalendarInvite
    let message: MessageBody
    @State private var replied: CalendarInvite.Response?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Text(monthText).font(.system(size: 10, weight: .bold)).foregroundColor(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 2)
                    .background(invite.isCancel ? Theme.warn : Theme.accent)
                Text(dayText).font(.system(size: 20, weight: .semibold)).padding(.vertical, 3)
            }
            .frame(width: 46)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if invite.isCancel {
                        Text("AVLYST").font(.system(size: 10, weight: .bold)).foregroundColor(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(Theme.warn))
                    }
                    Text(invite.summary.isEmpty ? "Invitasjon" : invite.summary)
                        .font(.system(size: 14, weight: .semibold)).lineLimit(2)
                }
                Label(invite.whenText, systemImage: "clock").font(.system(size: 12))
                if !invite.location.isEmpty {
                    Label(invite.location, systemImage: "mappin.and.ellipse").font(.system(size: 12)).lineLimit(2)
                        .textSelection(.enabled)
                }
                if !invite.organizerEmail.isEmpty {
                    Label("Fra \(invite.organizerName.isEmpty ? invite.organizerEmail : invite.organizerName)",
                          systemImage: "person").font(.system(size: 12)).foregroundColor(Theme.neutralText)
                }
                if invite.attendees.count > 1 {
                    Text("\(invite.attendees.count) invitert").font(.system(size: 11)).foregroundColor(Theme.neutralText)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12)).foregroundColor(Theme.warnText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if invite.isRequest {
                        ForEach(CalendarInvite.Response.allCases, id: \.self) { r in
                            Button { send(r) } label: {
                                if replied == r {
                                    Label(r.title, systemImage: r.icon)
                                } else {
                                    Text(r.title)
                                }
                            }
                            .disabled(busy)
                            .help("Sender svaret ditt til \(invite.organizerEmail.isEmpty ? "den som inviterte" : invite.organizerEmail)")
                        }
                    }
                    Button { store.openInCalendar(invite) } label: {
                        Label(invite.isCancel ? "Åpne i Kalender" : "Legg i Kalender", systemImage: "calendar.badge.plus")
                    }
                    .help("Åpner invitasjonen i Kalender-appen")
                    if busy { ProgressView().controlSize(.small) }
                }
                .controlSize(.small)
                .padding(.top, 2)
                if let replied, !busy {
                    Text("Du har svart: \(replied.subjectPrefix.lowercased()).")
                        .font(.system(size: 11)).foregroundColor(Theme.good)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accentSoft))
        .onAppear { replied = InviteResponses.get(invite.uid) }
    }

    private var monthText: String {
        guard let d = invite.start else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "nb_NO")
        f.dateFormat = "MMM"
        return f.string(from: d).uppercased().replacingOccurrences(of: ".", with: "")
    }

    private var dayText: String {
        guard let d = invite.start else { return "?" }
        return "\(Calendar.current.component(.day, from: d))"
    }

    private func send(_ r: CalendarInvite.Response) {
        busy = true
        error = nil
        Task {
            do {
                try await store.respond(to: invite, r, message: message)
                replied = r
                store.showToast("Svaret er sendt til \(invite.organizerName.isEmpty ? invite.organizerEmail : invite.organizerName).")
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
