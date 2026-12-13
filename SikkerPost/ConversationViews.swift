import SwiftUI

/// Hva som vises på en samtalerad i lista.
enum ThreadRowInfo {
    /// Den nyeste e-posten, men ulest hvis noen i samtalen er ulest, og med stjerne hvis noen har stjerne.
    static func combined(_ newest: MessageSummary, _ thread: [MessageSummary]) -> MessageSummary {
        guard thread.count > 1 else { return newest }
        var m = newest
        m.seen = thread.allSatisfy(\.seen)
        m.flagged = thread.contains(where: \.flagged)
        return m
    }

    /// «Ola, Kari» – avsenderne i samtalen, nyeste først, uten dubletter.
    static func people(_ thread: [MessageSummary], recipients: Bool) -> String {
        guard thread.count > 1 else { return "" }
        var names: [String] = []
        for m in thread {
            let name = recipients ? MIME.displayName(from: m.to) : MIME.displayName(from: m.from)
            let first = name.split(separator: " ").first.map(String.init) ?? name
            if !first.isEmpty && !names.contains(first) { names.append(first) }
        }
        let list = names.count > 3 ? names.prefix(3).joined(separator: ", ") + " …" : names.joined(separator: ", ")
        return (recipients ? "Til: " : "") + list
    }
}

/// Over e-posten i lesefeltet: emnet og alle e-postene i samtalen. Klikk for å lese en annen.
struct ConversationHeader: View {
    @EnvironmentObject var store: MailStore

    private var subject: String {
        let s = store.conversation.last?.summary.subject ?? ""
        return s.isEmpty ? "(uten emne)" : s
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(subject)
                .font(.system(size: 19, weight: .semibold))
                .textSelection(.enabled)
                .lineLimit(3)
            Text("\(store.conversation.count) e-poster i samtalen")
                .font(.system(size: 11.5))
                .foregroundColor(Theme.neutralText)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(store.conversation) { item in
                            ConversationItemRow(item: item,
                                                focused: item.id == store.conversationFocus,
                                                mine: isMine(item))
                                .id(item.id)
                                .onTapGesture { Task { await store.focusConversation(item) } }
                                .contextMenu {
                                    if let uid = item.listUID {
                                        Button("Merk som lest") { Task { await store.setSeen(true, uids: [uid]) } }
                                        Button("Merk som ulest") { Task { await store.setSeen(false, uids: [uid]) } }
                                    }
                                }
                            if item.id != store.conversation.last?.id { Divider() }
                        }
                    }
                }
                .frame(maxHeight: min(CGFloat(store.conversation.count) * 44, 190))
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
                .onAppear { if let f = store.conversationFocus { proxy.scrollTo(f) } }
                .onChange(of: store.conversationFocus) { f in
                    if let f { proxy.scrollTo(f) }
                }
            }
            if store.conversation.count > 1 {
                ThreadSummaryBar()
            }
        }
        .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 10)
    }

    private func isMine(_ item: ConversationItem) -> Bool {
        MIME.address(from: item.summary.from).lowercased() == item.accountEmail.lowercased()
    }
}

private struct ConversationItemRow: View {
    let item: ConversationItem
    let focused: Bool
    let mine: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(item.summary.seen ? Color.clear : Theme.accent)
                .frame(width: 7, height: 7)
            Text(mine ? "Deg" : MIME.displayName(from: item.summary.from))
                .font(.system(size: 12, weight: focused ? .bold : .semibold))
                .lineLimit(1)
                .frame(width: 130, alignment: .leading)
            Text(item.summary.preview.isEmpty ? item.summary.subject : item.summary.preview)
                .font(.system(size: 11.5))
                .foregroundColor(Theme.neutralText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let d = item.summary.date {
                Text(MessageRow.format(d))
                    .font(.system(size: 11))
                    .foregroundColor(Theme.neutralText)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(focused ? Theme.accentSoft : (hovering ? Theme.hover : Color.clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(focused ? "Vises nå" : "Klikk for å lese denne e-posten")
    }
}
