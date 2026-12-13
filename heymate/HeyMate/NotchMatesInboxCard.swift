import SwiftUI

/// The card left of Today in the notch home: a small messaging app. Mates
/// message you when they need an answer; the answer is built into the
/// message as a card, and a reply box covers everything else.
struct NotchMatesInboxCard: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var inbox: MateInboxStore = .shared

    @State private var selectedID: UUID?
    @State private var draft = ""
    @State private var notice: String?
    @FocusState private var composing: Bool

    struct Row: Identifiable, Equatable {
        let id: UUID
        let name: String
        let preview: String
        let date: Date?
        let unread: Int
        let waiting: Int
    }

    /// One row per active mate: what it needs from you first, else its newest
    /// reply, else its job. Mates that need you sort first, then newest.
    static func rows(mates: [Mate], chats: [ChatSession], waiting: [MateInboxItem], defaultMateID: UUID?) -> [Row] {
        mates.filter { !$0.archived }.map { mate in
            let asks = waiting.filter { $0.mateID == mate.id }
            let latest = chats
                .filter { ($0.mateID ?? defaultMateID) == mate.id }
                .compactMap { chat in chat.messages.last { $0.role == .assistant && !$0.text.isEmpty } }
                .max { $0.createdAt < $1.createdAt }
            let preview = asks.first.map(askTitle)
                ?? latest.map { plain($0.taskSummary ?? $0.text) }
                ?? mate.job
            let date = [asks.map(\.createdAt).max(), latest?.createdAt].compactMap { $0 }.max()
            return Row(id: mate.id, name: mate.name, preview: preview, date: date,
                       unread: mate.unreadCount, waiting: asks.count)
        }
        .sorted {
            if ($0.waiting > 0) != ($1.waiting > 0) { return $0.waiting > 0 }
            return ($0.date ?? .distantPast) > ($1.date ?? .distantPast)
        }
    }

    /// One line of text without Markdown marks, for previews.
    static func plain(_ text: String) -> String {
        // A reel or card previews as its words, never its ``` source.
        let text = text.contains("```") ? GuidedReplyParser.strippingMarkdownEmphasis(text) : text
        let attributed = (try? AttributedString(markdown: text, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { String($0.characters) } ?? text
        return attributed.replacingOccurrences(of: "\n", with: " ")
    }

    static func styled(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    static func askTitle(_ item: MateInboxItem) -> String {
        switch item.kind {
        case .question(let prompt, _, _): return prompt
        case .signIn(let site, _, let reason, _): return reason.isEmpty ? "Sign in to \(site)" : reason
        case .routineFailed(_, let summary): return summary
        case .appliedChange(let summary, _): return summary
        case .proposal(let proposal): return proposal.title
        }
    }

    private var waiting: [MateInboxItem] { inbox.blockingItems }

    var body: some View {
        let rows = Self.rows(mates: companionManager.mates, chats: allChats, waiting: waiting,
                             defaultMateID: companionManager.mateDirectory.defaultMateID)
        let needYou = rows.filter { $0.waiting > 0 }.count
        let current = rows.first { $0.id == selectedID } ?? rows.first
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Text(SetupLocalization.text("Mates")).fontWeight(.semibold)
                Text("·").foregroundStyle(DS.Colors.paperInkSecondary)
                Text(needYou == 0 ? SetupLocalization.text("All caught up")
                     : needYou == 1 ? SetupLocalization.text("1 needs you")
                     : SetupLocalization.format("%lld need you", needYou))
                    .foregroundStyle(DS.Colors.paperInkSecondary)
                    .monospacedDigit()
            }
            .font(DS.Fonts.caption)
            .foregroundStyle(DS.Colors.paperInk)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(DS.Colors.paperStrip)

            HStack(spacing: 0) {
                list(rows, selected: current?.id)
                    .frame(width: 210)
                Rectangle().fill(DS.Colors.paperRule).frame(width: 1)
                if let current, let mate = companionManager.mates.first(where: { $0.id == current.id }) {
                    thread(mate)
                } else {
                    Text(SetupLocalization.text("Make a mate and it will message you here."))
                        .font(DS.Fonts.caption)
                        .foregroundStyle(DS.Colors.paperInkSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { PaperSurface(cornerRadius: 22) }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, .light)
        .accessibilityIdentifier("notch-home-mates-card")
    }

    private var allChats: [ChatSession] {
        var chats = companionManager.savedChats
        for mate in companionManager.mates {
            if let live = companionManager.independentSession(forMateID: mate.id),
               !chats.contains(where: { $0.id == live.id }) { chats.append(live) }
        }
        if !chats.contains(where: { $0.id == companionManager.currentChat.id }) { chats.append(companionManager.currentChat) }
        return chats
    }

    // MARK: List

    private func list(_ rows: [Row], selected: UUID?) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                    Button {
                        selectedID = row.id
                        notice = nil
                        companionManager.mateDirectory.markRead(id: row.id)
                    } label: {
                        rowView(row, selected: row.id == selected)
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .accessibilityAddTraits(row.id == selected ? .isSelected : [])
                    .accessibilityIdentifier("notch-mates-row")
                    Rectangle().fill(DS.Colors.paperRule).frame(height: 1)
                }
            }
        }
        .scrollIndicators(.never)
        .background(Color.white.opacity(0.35))
    }

    private func rowView(_ row: Row, selected: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if let mate = companionManager.mates.first(where: { $0.id == row.id }) {
                MateFaceView(mate: mate, size: 30)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(row.name)
                        .font(DS.Fonts.caption.weight(.semibold))
                        .foregroundStyle(DS.Colors.paperInk)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if let date = row.date {
                        Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                            .font(DS.Fonts.micro)
                            .foregroundStyle(DS.Colors.paperInkSecondary)
                            .lineLimit(1)
                    }
                    let badge = row.waiting + row.unread
                    if badge > 0 {
                        Text("\(badge)")
                            .font(DS.Fonts.micro.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(Color.black.opacity(0.75))
                            .padding(.horizontal, 5)
                            .frame(minWidth: 17, minHeight: 17)
                            .background(Capsule().fill(companionManager.themeColor))
                            .accessibilityLabel(SetupLocalization.format("%lld waiting", badge))
                    }
                }
                Text(row.preview)
                    .font(DS.Fonts.micro)
                    .foregroundStyle(row.waiting + row.unread > 0 ? DS.Colors.paperInk : DS.Colors.paperInkSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Color.white.opacity(0.7) : .clear)
        .contentShape(Rectangle())
    }

    // MARK: Thread

    private func thread(_ mate: Mate) -> some View {
        let asks = waiting.filter { $0.mateID == mate.id }
        let chat = allChats.filter { ($0.mateID ?? companionManager.mateDirectory.defaultMateID) == mate.id }
            .max { $0.updatedAt < $1.updatedAt }
        let messages = Array((chat?.messages ?? []).filter { !$0.text.isEmpty }.suffix(30))
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                MateFaceView(mate: mate, size: 24)
                VStack(alignment: .leading, spacing: 0) {
                    Text(mate.name).font(DS.Fonts.caption.weight(.semibold)).foregroundStyle(DS.Colors.paperInk)
                    Text(asks.isEmpty ? mate.job : SetupLocalization.text("Needs your answer"))
                        .font(DS.Fonts.micro)
                        .foregroundStyle(DS.Colors.paperInkSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    companionManager.openMate(id: mate.id)
                    companionManager.openDesktopWindow(section: .chat)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .foregroundStyle(DS.Colors.paperInkSecondary)
                        .dsIconHitArea(24)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help(SetupLocalization.format("Open %@’s chat", mate.name))
                .accessibilityLabel(SetupLocalization.format("Open %@’s chat", mate.name))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            Rectangle().fill(DS.Colors.paperRule).frame(height: 1)

            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 7) {
                        if messages.isEmpty && asks.isEmpty {
                            Text(SetupLocalization.format("%@ will message you here when it needs an answer.", mate.name))
                                .font(DS.Fonts.caption)
                                .foregroundStyle(DS.Colors.paperInkSecondary)
                                .multilineTextAlignment(.center)
                                .padding(.top, 30)
                        }
                        ForEach(messages) { message in bubble(message, mate: mate) }
                        ForEach(asks) { item in answerCard(item, mate: mate) }
                        if let notice {
                            Text(notice).font(DS.Fonts.micro).foregroundStyle(DS.Colors.paperInkSecondary)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(12)
                }
                .scrollIndicators(.never)
                .onAppear { reader.scrollTo("end", anchor: .bottom) }
                .onChange(of: messages.count + asks.count) { _, _ in reader.scrollTo("end", anchor: .bottom) }
                .onChange(of: mate.id) { _, _ in reader.scrollTo("end", anchor: .bottom) }
            }

            Rectangle().fill(DS.Colors.paperRule).frame(height: 1)
            HStack(spacing: 8) {
                TextField(SetupLocalization.text("Message"), text: $draft)
                    .textFieldStyle(.plain)
                    .font(DS.Fonts.caption)
                    .foregroundStyle(DS.Colors.paperInk)
                    .focused($composing)
                    .onSubmit { send(to: mate, chat: chat, asks: asks) }
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Capsule().fill(Color.white))
                    .overlay(Capsule().strokeBorder(DS.Colors.paperRule))
                Button(SetupLocalization.text("Send")) { send(to: mate, chat: chat, asks: asks) }
                    .dsCapsuleButtonStyle(.primary, height: 30)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func bubble(_ message: ChatMessage, mate: Mate) -> some View {
        if message.role == .assistant, message.taskSummary == nil,
           let reel = ChatReelParser.firstReel(in: message.text) {
            reelBubble(message, reel: reel, mate: mate)
        } else {
            textBubble(message)
        }
    }

    /// A reel reply: the strip on the paper, then its words in a bubble.
    private func reelBubble(_ message: ChatMessage, reel: ChatReel, mate: Mate) -> some View {
        MatesReelBubble(reel: reel, words: ChatReelParser.liftingReels(from: GuidedReplyParser.chatText(message.text))) {
            companionManager.openMate(id: mate.id)
            companionManager.openDesktopWindow(section: .chat)
        }
    }

    private func textBubble(_ message: ChatMessage) -> some View {
        let mine = message.role == .user
        return HStack {
            if mine { Spacer(minLength: 40) }
            Text(Self.styled(message.taskSummary ?? message.text))
                .font(DS.Fonts.caption)
                .foregroundStyle(mine ? Color.black.opacity(0.82) : DS.Colors.paperInk)
                .lineLimit(10)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background {
                    UnevenRoundedRectangle(topLeadingRadius: 15, bottomLeadingRadius: mine ? 15 : 5,
                                           bottomTrailingRadius: mine ? 5 : 15, topTrailingRadius: 15,
                                           style: .continuous)
                        .fill(mine ? companionManager.themeColor : Color.white)
                }
                .overlay {
                    if !mine {
                        UnevenRoundedRectangle(topLeadingRadius: 15, bottomLeadingRadius: 5,
                                               bottomTrailingRadius: 15, topTrailingRadius: 15, style: .continuous)
                            .strokeBorder(DS.Colors.paperRule)
                    }
                }
                .textSelection(.enabled)
            if !mine { Spacer(minLength: 40) }
        }
    }

    /// What the mate needs, as a card you answer in place.
    private func answerCard(_ item: MateInboxItem, mate: Mate) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(SetupLocalization.text("Needs your answer").uppercased())
                Spacer()
                Text(item.createdAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))
            }
            .font(DS.Fonts.micro)
            .tracking(0.5)
            .foregroundStyle(DS.Colors.paperInkSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(DS.Colors.paperStrip)
            VStack(alignment: .leading, spacing: 8) {
                Text(Self.askTitle(item))
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundStyle(DS.Colors.paperInk)
                    .fixedSize(horizontal: false, vertical: true)
                answerChoices(item)
            }
            .padding(10)
        }
        .frame(maxWidth: 300, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(DS.Colors.paperRule))
        .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func answerChoices(_ item: MateInboxItem) -> some View {
        switch item.kind {
        case .question(_, let defaultAnswer, let choices):
            let options = choices.isEmpty ? [defaultAnswer].compactMap { $0 } : choices
            if options.isEmpty {
                Text(SetupLocalization.text("Reply below."))
                    .font(DS.Fonts.micro)
                    .foregroundStyle(DS.Colors.paperInkSecondary)
            } else {
                FlowChips(options: options, tint: companionManager.themeColor) { answer(item, with: $0) }
            }
        case .signIn(_, let urlString, _, _):
            HStack(spacing: 6) {
                if let urlString, let url = URL(string: urlString) {
                    Button(SetupLocalization.text("Open sign-in")) { NSWorkspace.shared.open(url) }
                        .dsCapsuleButtonStyle(.secondary, height: 26)
                }
                Button(SetupLocalization.text("I signed in")) { answer(item, with: "done") }
                    .dsCapsuleButtonStyle(.primary, height: 26)
            }
        case .routineFailed:
            Text(SetupLocalization.text("Tell it what to do differently below."))
                .font(DS.Fonts.micro)
                .foregroundStyle(DS.Colors.paperInkSecondary)
        case .appliedChange, .proposal:
            EmptyView()
        }
    }

    private func answer(_ item: MateInboxItem, with text: String) {
        notice = companionManager.answerMateInboxItem(id: item.id, answer: text)
            ? nil : SetupLocalization.text("Couldn’t send that answer. Open the chat to reply.")
    }

    /// The reply box answers the newest question first; otherwise it carries
    /// on the mate's latest chat in the background.
    private func send(to mate: Mate, chat: ChatSession?, asks: [MateInboxItem]) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var sent = false
        if let ask = asks.last(where: { if case .signIn = $0.kind { return false }; return true }) {
            sent = companionManager.answerMateInboxItem(id: ask.id, answer: text)
        } else if let chat {
            sent = companionManager.resumeMateChatInBackground(mateID: mate.id, chatID: chat.id,
                                                               userMessage: text, modelPrompt: text)
        }
        if !sent {
            // No chat yet, or that chat is busy: hand it to the full chat.
            companionManager.openMate(id: mate.id)
            sent = companionManager.sendTypedMessage(text)
        }
        if sent {
            draft = ""
            notice = nil
        } else {
            notice = SetupLocalization.format("%@ is busy. Try again in a moment.", mate.name)
        }
    }
}

/// Answer choices as chips that wrap onto new lines.
private struct FlowChips: View {
    let options: [String]
    let tint: Color
    let pick: (String) -> Void

    var body: some View {
        WrapLayout(spacing: 6) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                Button(option) { pick(option) }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.micro.weight(.medium))
                    .foregroundStyle(index == 0 ? Color.black.opacity(0.8) : DS.Colors.paperInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(index == 0 ? tint : DS.Colors.paper))
                    .overlay(Capsule().strokeBorder(index == 0 ? .clear : DS.Colors.paperRule))
                    .pointerCursor()
            }
        }
    }
}

private struct WrapLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [(indices: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(indices: [Int], width: CGFloat, height: CGFloat)] = []
        var current: (indices: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = ([index], size.width, size.height)
            } else {
                current = (current.indices + [index], needed, max(current.height, size.height))
            }
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
