import Foundation

/// Short-lived read-only sources. They are never registered with BridgeStore or MCP.
struct SessionPreview: Sendable {
    let source: URL?
    let threads: [ConversationThread]
    let initialID: UUID
    let omittedLargeLines: Int

    static var example: SessionPreview {
        SessionPreview(source: nil, threads: SessionExample.threads, initialID: SessionExample.rootID, omittedLargeLines: 0)
    }
}

enum LocalTranscript {
    private struct Archive: Decodable {
        let format: String
        let initialID: UUID
        let packets: [Packet]
    }
    private enum Role { case request, result }
    private struct Turn {
        let client: Client
        let role: Role
        let body: String
        let date: Date
    }

    /// A single file explicitly picked by the user. Ignore internal events, tools,
    /// intermediate messages and attachments. No reading sibling files or resolving paths.
    static func open(_ url: URL) throws -> SessionPreview {
        guard url.isFileURL, ["wuyu", "jsonl", "ndjson"].contains(url.pathExtension.lowercased()) else {
            throw BridgeError("请选择无语工作站回放或 JSONL 会话记录。")
        }
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true && attributes.isSymbolicLink != true else {
            throw BridgeError("请选择普通的会话文件。")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        if url.pathExtension.lowercased() == "wuyu" {
            let limit = 32 * 1024 * 1024
            guard let bytes = try file.read(upToCount: limit + 1), bytes.count <= limit,
                  let archive = try? BridgeStore.decoder().decode(Archive.self, from: bytes),
                  archive.format == "wuyu.read-only.v1", !archive.packets.isEmpty,
                  Set(archive.packets.map(\.id)).count == archive.packets.count else {
                throw BridgeError("回放文件格式无效或超过 32 MiB。")
            }
            let sessions = BridgeStore.assemble(archive.packets, includeArchived: true)
            guard sessions.contains(where: { $0.id == archive.initialID }) else { throw BridgeError("找不到回放的主会话。") }
            return SessionPreview(source: url, threads: sessions, initialID: archive.initialID, omittedLargeLines: 0)
        }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        var turns = [Turn]()
        var omitted = 0
        func accept(_ data: Data) {
            guard !data.isEmpty, let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let stamp = record["timestamp"] as? String, let date = precise.date(from: stamp) ?? standard.date(from: stamp),
                  let turn = extract(record, date: date) else { return }
            guard turn.client == (turns.first?.client ?? turn.client) else { return }
            if turn.role == .result {
                guard turns.last?.role == .request else { return }
            }
            turns.append(turn)
        }
        var line = Data(), discarding = false
        while let chunk = try file.read(upToCount: 128 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            var start = chunk.startIndex
            while start < chunk.endIndex {
                let end = chunk[start...].firstIndex(of: 10) ?? chunk.endIndex
                if !discarding {
                    if end - start + line.count > 4 * 1024 * 1024 {
                        omitted += 1
                        discarding = true
                    } else { line.append(chunk[start..<end]) }
                }
                if end != chunk.endIndex {
                    if !discarding { accept(line) }
                    line.removeAll(keepingCapacity: true)
                    discarding = false
                }
                start = end + 1
            }
        }
        if !discarding { accept(line) }
        guard let first = turns.first else { throw BridgeError("没有找到带时间戳的提问。支持 Codex 和 Claude Code 的 JSONL 会话记录。") }

        let root = UUID()
        let subject = String(SessionTimeline.summary(first.body).prefix(64))
        var previousUser: UUID?
        let packets: [Packet] = turns.enumerated().map { index, turn in
            let id = index == 0 ? root : UUID()
            let user = turn.role == .request
            if user { previousUser = id }
            // There is no proxy client in a local transcript. The two endpoints refer
            // to one session, and these values are never accepted as a send operation.
            return Packet(id: id, createdAt: turn.date, from: turn.client, to: turn.client,
                          subject: subject, body: turn.body, replyTo: user ? nil : previousUser,
                          threadId: root, status: index == 0 ? (turns.last?.role == .request ? .open : .done) : nil,
                          author: user ? .user : .agent)
        }
        return SessionPreview(source: url, threads: BridgeStore.assemble(packets), initialID: root, omittedLargeLines: omitted)
    }

    private static func extract(_ record: [String: Any], date: Date) -> Turn? {
        guard record["isMeta"] as? Bool != true, record["isSidechain"] as? Bool != true,
              record["isSynthetic"] as? Bool != true else { return nil }
        func make(_ client: Client, _ role: Role, _ body: Any?) -> Turn? {
            guard let text = body as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Turn(client: client, role: role, body: text, date: date)
        }
        if record["type"] as? String == "event_msg", let payload = record["payload"] as? [String: Any] {
            switch payload["type"] as? String {
            case "user_message": return make(.codex, .request, payload["message"])
            case "agent_message" where payload["phase"] as? String == "final_answer":
                return make(.codex, .result, payload["message"])
            case "task_complete", "turn_complete": return make(.codex, .result, payload["last_agent_message"])
            default: return nil
            }
        }
        guard let type = record["type"] as? String, ["user", "assistant"].contains(type),
              let message = record["message"] as? [String: Any], message["role"] as? String == type else { return nil }
        if type == "assistant" && message["stop_reason"] as? String != "end_turn" { return nil }
        let role: Role = type == "user" ? .request : .result
        if let raw = message["content"] as? String { return make(.claude, role, raw) }
        guard let blocks = message["content"] as? [[String: Any]],
              !blocks.contains(where: { ["tool_result", "tool_use"].contains($0["type"] as? String ?? "") }) else { return nil }
        let visible = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        return make(.claude, role, visible.joined(separator: "\n"))
    }
}
