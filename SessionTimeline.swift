import Foundation

/// A projection over the mailbox. Child sessions have independent status, steps and
/// recipients. Only explicit relationships (never similar titles or times) join them.
struct SessionTree: Sendable {
    let threads: [ConversationThread]
    let parent: [UUID: UUID]
    let children: [UUID: [UUID]]
    let byID: [UUID: ConversationThread]

    init(_ threads: [ConversationThread]) {
        self.threads = threads
        var owners = [UUID: UUID]()
        var table = [UUID: ConversationThread]()
        for thread in threads {
            table[thread.id] = thread
            for packet in thread.messages { owners[packet.id] = thread.id }
        }
        byID = table
        var parents = [UUID: UUID]()
        var branches = [UUID: [UUID]]()
        for thread in threads {
            guard let source = thread.parentPacketID, let owner = owners[source], owner != thread.id else { continue }
            // A malformed imported cycle must not hide an entire project from the sidebar.
            var cursor: UUID? = owner
            while let id = cursor, id != thread.id { cursor = parents[id] }
            guard cursor == nil else { continue }
            parents[thread.id] = owner
            branches[owner, default: []].append(thread.id)
        }
        self.parent = parents
        self.children = branches
    }

    func family(of root: ConversationThread) -> [ConversationThread] {
        var family = [root], index = 0
        while index < family.count {
            for id in children[family[index].id] ?? [] {
                if let child = byID[id] { family.append(child) }
            }
            index += 1
        }
        return family
    }

    /// When a parent is filtered out its visible children remain reachable.
    func orderedRows(matching filtered: [ConversationThread]) -> [(thread: ConversationThread, depth: Int)] {
        let visible = Set(filtered.map(\.id))
        let roots = filtered.filter { thread in
            guard let owner = parent[thread.id] else { return true }
            return !visible.contains(owner)
        }
        var projects = [String]()
        var grouped = [String: [ConversationThread]]()
        for thread in roots {
            let key = thread.workspacePath ?? ""
            if grouped[key] == nil { projects.append(key) }
            grouped[key, default: []].append(thread)
        }
        var stack = projects.flatMap { grouped[$0] ?? [] }.reversed().map { thread -> (ConversationThread, Int) in
            return (thread, 0)
        }
        var result: [(ConversationThread, Int)] = []
        while let (node, depth) = stack.popLast() {
            result.append((node, depth))
            for childID in (children[node.id] ?? []).reversed() where visible.contains(childID) {
                if let child = byID[childID] { stack.append((child, depth + 1)) }
            }
        }
        return result
    }
}

struct SessionTimeline: Sendable {
    enum Kind: Sendable {
        case user, turn, outgoing, incoming, response, handoff, supplement
    }

    struct Event: Identifiable, Sendable {
        let packet: Packet
        let threadID: UUID
        let branchTitle: String?
        let primary: Client
        let threadStatus: PacketStatus
        let isLast: Bool
        let original: Packet?
        let firstResponse: Packet?
        let responseCount: Int
        let summary: String
        let checkpoint: RelayCheckpoint?
        var id: UUID { packet.id }
        var sender: String { packet.relayRecord?.actorName ?? packet.from.label }
        var recipient: String { packet.relayRecord?.nextName ?? packet.to.label }
        var isChild: Bool { branchTitle != nil }
        var isUser: Bool { packet.author == .user }
        var isReply: Bool { original?.to == packet.from && !isUser }

        var kind: Kind {
            if isUser { return .user }
            if let record = packet.relayRecord {
                if record.action == "parallel" { return .turn }
                if record.action == "return" || record.action == "review_return" { return .response }
                if record.target == nil { return packet.from == primary ? .turn : .response }
                if packet.from == primary { return .outgoing }
                if record.target == primary { return .response }
                return .handoff
            }
            if isReply, let original {
                if packet.to != original.from { return .handoff }
                if original.author == .user { return .turn }
                return .response
            }
            if let original, original.from == packet.from { return .supplement }
            if packet.to == primary && packet.from != primary { return .incoming }
            return .outgoing
        }

        var name: String {
            if let record = packet.relayRecord {
                if let branches = record.branches { return "派出 \(branches.count) 个子会话" }
                if record.action == "ask", record.target != nil { return "询问 \(recipient)" }
                if record.action == "finish" { return "\(sender) 汇总" }
                if record.action == "review_return" { return "\(sender) 回复" }
                if record.action == "blocked" { return "\(sender) 待确认" }
            }
            return switch kind {
            case .user: "你"
            case .turn: sender
            case .outgoing: packet.from == primary ? "发给 \(recipient)" : "\(sender) → \(recipient)"
            case .incoming: "\(sender) 发来"
            case .response: packet.from == primary ? "回复 \(recipient)" : "\(sender) 回复"
            case .handoff: "\(sender) → \(recipient)"
            case .supplement: "\(sender) 补充"
            }
        }

        var failedDelivery: Bool { firstResponse == nil && packet.delivery?.state == .failed }
        var failedExecution: Bool { firstResponse == nil && (packet.executionFailure != nil || checkpoint?.phase == .failed) }
        var inProgress: Bool { threadStatus == .inProgress && isLast && !failedDelivery && !failedExecution }
        var elapsed: String? {
            guard let response = firstResponse else { return nil }
            return SessionTimeline.duration(response.createdAt.timeIntervalSince(packet.createdAt))
        }

        var detail: String? {
            if let elapsed {
                return responseCount > 1 ? "\(responseCount) 条回复，首次用时 \(elapsed)" : "已回复，用时 \(elapsed)"
            }
            if failedDelivery { return "未送达 · \(packet.delivery?.detail ?? "投递失败")" }
            if let checkpoint, !checkpoint.isActive, checkpoint.phase != .completed {
                return [checkpoint.phase.title, checkpoint.note].compactMap { $0 }.joined(separator: " · ")
            }
            if let failure = packet.executionFailure { return "执行失败 · \(failure)" }
            if let checkpoint, checkpoint.isDesktopTurn {
                if checkpoint.waitingForDesktop && checkpoint.desktopHelp == nil { return "等待 Gemini 桌面回信" }
                return checkpoint.displayPhase
            }
            if inProgress { return "进行中" }
            if packet.delivery?.state == .delivered {
                return kind == .outgoing && threadStatus.isActive ? "已送达，等待回复" : "已送达"
            }
            if isLast && !threadStatus.isActive { return threadStatus.label }
            if kind == .incoming { return threadStatus.isActive ? "待 \(primary.shortLabel) 回复" : nil }
            if kind == .outgoing || kind == .handoff || kind == .user {
                if !threadStatus.isActive { return "未记录回复" }
                return isUser ? "待 \(packet.to.shortLabel) 回复" : "等待送达确认"
            }
            if isLast && threadStatus.isActive && kind == .response { return "待 \(packet.to.shortLabel) 接力" }
            return nil
        }

        var actionLine: String {
            if isUser { return "你的消息 → \(packet.to.label)" }
            if let original, isReply {
                if kind == .handoff { return "回复 \(original.from.label) · 转交 \(packet.to.label)" }
                if original.author == .user { return "回复你的消息" }
                let time = SessionTimeline.duration(packet.createdAt.timeIntervalSince(original.createdAt))
                return "回复 \(original.from.label) · 用时 \(time)"
            }
            let label = kind == .supplement ? "补充给" : "发给"
            return "\(label) \(packet.to.label)"
        }
    }

    /// One curve can span unrelated turns. Greedy interval colouring keeps concurrent
    /// exchanges on separate tracks. Extra branches share a labelled overflow lane.
    struct Link: Identifiable, Sendable {
        enum Style: Sendable { case roundTrip, pending, delivered, failed, inbound, branch }
        let start: UUID
        let end: UUID?
        let fork: UUID?
        let memberIDs: [UUID]
        let client: Client
        let style: Style
        let label: String?
        let lane: Int
        var id: UUID { start }
    }

    let root: ConversationThread
    let family: [ConversationThread]
    let events: [Event]
    let links: [Link]
    let lookup: [UUID: Int]
    let primary: Client
    var branchCount: Int { family.count - 1 }

    init(root: ConversationThread, tree: SessionTree) {
        self.root = root
        let family = tree.family(of: root)
        self.family = family
        let primary = Self.mainClient(of: root)
        self.primary = primary
        var owners = [UUID: ConversationThread]()
        for thread in family {
            for packet in thread.messages { owners[packet.id] = thread }
        }
        let records = BridgeStore.chronological(family.flatMap(\.messages)).map { packet in
            (packet: packet, thread: owners[packet.id] ?? root)
        }
        var lookup = [UUID: Int]()
        for (i, entry) in records.enumerated() { lookup[entry.packet.id] = i }
        self.lookup = lookup
        var replies = [UUID: [Packet]]()
        for (index, entry) in records.enumerated() {
            let packet = entry.packet
            guard let id = packet.replyTo, let prev = lookup[id], prev < index,
                  records[prev].thread.id == entry.thread.id,
                  records[prev].packet.to == packet.from, packet.author != .user else { continue }
            replies[id, default: []].append(packet)
        }
        var events = [Event]()
        for (index, entry) in records.enumerated() {
            let (packet, thread) = entry
            let original: Packet? = packet.replyTo.flatMap { id in
                guard let previous = lookup[id], previous < index, records[previous].thread.id == thread.id else { return nil }
                return records[previous].packet
            }
            let responses = replies[packet.id] ?? []
            events.append(Event(
                packet: packet, threadID: thread.id, branchTitle: thread.id == root.id ? nil : thread.subject,
                primary: Self.mainClient(of: thread), threadStatus: thread.status, isLast: thread.latest.id == packet.id,
                original: original, firstResponse: responses.first, responseCount: responses.count,
                summary: Self.summary(packet.body),
                checkpoint: thread.latest.id == packet.id ? thread.root.relay : nil
            ))
        }
        self.events = events
        self.links = Self.route(events, lookup: lookup, main: primary)
    }

    func event(_ id: UUID?) -> Event? {
        guard let id, let index = lookup[id] else { return nil }
        return events[index]
    }

    static func mainClient(of thread: ConversationThread) -> Client {
        thread.root.author == .user || thread.root.templateId == "relay_review" ? thread.root.to : thread.root.from
    }

    private static func route(_ events: [Event], lookup: [UUID: Int], main: Client) -> [Link] {
        var edges = [Link]()
        var lastUse = [Int]()
        func reserve(_ index: Int, through last: Int) -> Int {
            if let slot = lastUse.firstIndex(where: { $0 <= index }) {
                lastUse[slot] = last
                return slot + 1
            }
            lastUse.append(last)
            return lastUse.count
        }
        let children = Dictionary(grouping: events.filter(\.isChild), by: \.threadID)
        for (i, event) in events.enumerated() {
            let packet = event.packet
            if event.isChild {
                guard let members = children[event.threadID], members.first?.id == event.id,
                      let end = members.last, let last = lookup[end.id] else { continue }
                let fork = packet.parentPacketID.flatMap { (lookup[$0] ?? i) < i ? $0 : nil }
                edges.append(Link(
                    start: event.id, end: end.id, fork: fork, memberIDs: members.map(\.id),
                    client: event.primary, style: .branch, label: nil,
                    lane: reserve(i, through: last + 1)
                ))
                continue
            }
            let end = event.firstResponse?.id
            if let record = packet.relayRecord, record.target == nil && !event.failedDelivery { continue }
            let isReturn = event.kind == .response && packet.from != main
            let style: Link.Style
            let client: Client
            if event.failedDelivery {
                style = .failed
                client = packet.to
            } else if event.kind == .incoming || (isReturn && event.original?.from != main) {
                style = .inbound
                client = packet.from
            } else if packet.to != main && !event.isUser &&
                        (event.kind == .outgoing || event.kind == .handoff ||
                         (packet.from == main && event.kind == .response) || end != nil || packet.delivery != nil) {
                style = end != nil ? .roundTrip : (packet.delivery?.state == .delivered ? .delivered : .pending)
                client = packet.to
            } else {
                continue
            }
            let finish = style == .roundTrip ? end : nil
            let lane = reserve(i, through: finish.flatMap { lookup[$0] } ?? i + 1)
            edges.append(Link(
                start: event.id, end: finish, fork: nil, memberIDs: [],
                client: client, style: style, label: style == .roundTrip ? event.elapsed : nil, lane: lane
            ))
        }
        return edges
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let time = Int(max(0, seconds).rounded(.down))
        if time < 1 { return "不到 1 秒" }
        if time < 60 { return "\(time) 秒" }
        if time < 3600 { return "\(time / 60) 分钟" }
        if time < 86400 {
            let minutes = time % 3600 / 60
            return minutes == 0 ? "\(time / 3600) 小时" : "\(time / 3600) 小时 \(minutes) 分"
        }
        return "\(time / 86400) 天"
    }

    static func summary(_ body: String) -> String {
        let lines = body.prefix(2400).split(whereSeparator: \.isNewline)
        let trim = CharacterSet(charactersIn: " #>*_•-~\t")
        var first = ""
        for raw in lines.prefix(20) {
            let text = raw.trimmingCharacters(in: trim).replacingOccurrences(of: "\u{60}", with: "")
            guard !text.isEmpty, !text.hasPrefix("【") || !text.hasSuffix("】") else { continue }
            if first.isEmpty { first = text }
            if text.count >= 9 && !raw.hasPrefix("#") { return String(text.prefix(140)) }
        }
        return String((first.isEmpty ? String(body) : first).prefix(140))
    }
}
