import SwiftUI

// MARK: - Utsett

/// Valgene i «Utsett»-menyen (høyreklikk og verktøylinja).
struct SnoozeMenuItems: View {
    @EnvironmentObject var store: MailStore
    let uids: [UInt32]

    var body: some View {
        if store.selectedFolder.path.caseInsensitiveCompare(Snooze.folderName) == .orderedSame && !store.unified {
            Button("Tilbake til innboksen nå") { Task { await store.unsnoozeNow(uids: uids) } }
        } else {
            Menu("Utsett") { SnoozeChoices(uids: uids) }
        }
    }
}

struct SnoozeChoices: View {
    @EnvironmentObject var store: MailStore
    let uids: [UInt32]

    var body: some View {
        ForEach(LaterTimes.snoozeChoices()) { c in
            Button("\(c.title) (\(LaterTimes.describe(c.date)))") {
                Task { await store.snooze(uids: uids, until: c.date) }
            }
        }
        Divider()
        Button("Velg dag og tid …") { store.snoozeRequest = SnoozeRequest(uids: uids) }
    }
}

/// Klokke-knapp i verktøylinja.
struct SnoozeMenuButton: View {
    @EnvironmentObject var store: MailStore
    let uids: [UInt32]

    var body: some View {
        Menu {
            SnoozeChoices(uids: uids)
        } label: {
            Image(systemName: "clock")
                .font(.system(size: 14))
                .foregroundColor(uids.isEmpty ? Theme.muted : Theme.neutralText)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 32, height: 32)
        .disabled(uids.isEmpty)
        .help("Utsett: e-posten forsvinner fra innboksen og kommer tilbake som ulest på tidspunktet du velger")
    }
}

/// Velg dag og klokkeslett selv.
struct LaterPickerSheet: View {
    let title: String
    let actionTitle: String
    let onPick: (Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var date = Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            DatePicker("", selection: $date, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .labelsHidden()
                .environment(\.locale, Locale(identifier: "nb_NO"))
            Text(LaterTimes.describe(date).capitalizedFirst)
                .foregroundColor(Theme.neutralText)
            HStack {
                Spacer()
                Button("Avbryt") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(actionTitle) {
                    onPick(date)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(date <= Date())
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: - Angre sending og korte beskjeder

/// Nederst i hovedvinduet: «Sender om 8 s … Angre», og korte beskjeder som «Sendt».
struct SendStatusOverlay: View {
    @EnvironmentObject var store: MailStore

    var body: some View {
        VStack(spacing: 8) {
            ForEach(store.pendingSends) { p in
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = max(0, Int(ceil(p.sendAt.timeIntervalSince(context.date))))
                    HStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text("Sender «\(p.message.subject.isEmpty ? "(uten emne)" : p.message.subject)» om \(left) s")
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Button("Angre") { store.undoSend(p.id) }
                            .keyboardShortcut("z", modifiers: .command)
                        Button("Send nå") { Task { await store.deliver(p.id) } }
                    }
                }
                .bubble()
            }
            if let toast = store.toast {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.good)
                    Text(toast).lineLimit(2)
                    if let label = store.toastActionLabel, let action = store.toastAction {
                        Spacer(minLength: 8)
                        Button(label) {
                            store.dismissToast()
                            action()
                        }
                    }
                }
                .bubble()
                .onTapGesture { store.dismissToast() }
            }
        }
        .font(.system(size: 13))
        .frame(maxWidth: 520)
        .padding(.bottom, 18)
        .animation(.easeInOut(duration: 0.2), value: store.pendingSends.count)
        .animation(.easeInOut(duration: 0.2), value: store.toast)
    }
}

private extension View {
    func bubble() -> some View {
        self
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
            .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: - Planlagt sending

/// «Send senere»-meny ved Send-knappen i skrivevinduet.
struct SendLaterMenu: View {
    let onPick: (Date) -> Void
    let onCustom: () -> Void

    var body: some View {
        Menu {
            ForEach(LaterTimes.sendChoices()) { c in
                Button(LaterTimes.describe(c.date).capitalizedFirst) { onPick(c.date) }
            }
            Divider()
            Button("Velg dag og tid …") { onCustom() }
        } label: {
            Image(systemName: "clock")
                .font(.system(size: 13))
                .foregroundColor(Theme.neutralText)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Send senere")
    }
}

/// Lista over planlagte e-poster.
struct ScheduledListView: View {
    @EnvironmentObject var store: MailStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Planlagt sending").font(.headline).padding(16)
            Divider()
            if store.scheduled.isEmpty {
                Text("Ingen e-post venter på å bli sendt.")
                    .foregroundColor(Theme.neutralText)
                    .padding(20)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(store.scheduled.sorted { $0.sendAt < $1.sendAt }) { s in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "clock").foregroundColor(Theme.accent).padding(.top, 2)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(s.subject.isEmpty ? "(uten emne)" : s.subject).fontWeight(.semibold).lineLimit(1)
                                    Text("Til: " + s.to.joined(separator: ", "))
                                        .font(.system(size: 12)).foregroundColor(Theme.neutralText).lineLimit(1)
                                    Text("Sendes \(LaterTimes.describe(s.sendAt))"
                                         + (store.accounts.count > 1 ? " fra \(s.accountEmail)" : ""))
                                        .font(.system(size: 12)).foregroundColor(Theme.neutralText)
                                    if let err = s.lastError {
                                        Text("Siste forsøk feilet: \(err)")
                                            .font(.system(size: 11.5)).foregroundColor(Theme.warn)
                                    }
                                }
                                Spacer()
                                Button("Send nå") { Task { await store.sendScheduledNow(s.id) } }
                                Button("Avbryt") { store.cancelScheduled(s.id) }
                                    .help("Sendes ikke. E-posten blir liggende i Utkast.")
                            }
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            Divider()
                        }
                    }
                }
            }
            Text("Planlagt e-post ligger i Utkast på serveren til den sendes. MailPulse må være åpen på tidspunktet; var den lukket, sendes e-posten straks du åpner appen igjen.")
                .font(.system(size: 11.5))
                .foregroundColor(Theme.neutralText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
            HStack {
                Spacer()
                Button("Lukk") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 16)
        }
        .frame(width: 560)
        .frame(minHeight: 260)
    }
}
