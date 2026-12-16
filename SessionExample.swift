import Foundation

/// An explicitly selected, read-only tour. Never insert these records in a user's store.
enum SessionExample {
    static let packets: [Packet] = {
        let time = Calendar.current.date(bySettingHour: 14, minute: 0, second: 0, of: Date()) ?? Date()
        let title = "按页导出论文批注"
        var rows = [Packet]()
        @discardableResult
        func add(_ minute: Int, _ sender: Client, _ recipient: Client, _ text: String,
                 user: Bool = false, reply: Int? = nil, branch: String? = nil, session: Int = 0,
                 fork: Int? = nil, status: PacketStatus? = nil, delivery: DeliveryRecord.State? = nil,
                 reason: String? = nil, files: [String]? = nil) -> Int {
            let id = UUID()
            let date = time.addingTimeInterval(60 * Double(minute) + Double(rows.filter { Calendar.current.component(.minute, from: $0.createdAt) == minute }.count))
            let root = rows.isEmpty || branch != nil
            let packet = Packet(id: id, createdAt: date, from: sender, to: recipient,
                                subject: root ? (branch ?? title) : rows[session].subject, body: text,
                                replyTo: reply.map { rows[$0].id }, threadId: root ? id : rows[session].id,
                                status: status, workspacePath: root ? "/示例/论文阅读器" : nil,
                                attachedFiles: files, parentPacketID: fork.map { rows[$0].id },
                                author: user ? .user : .agent,
                                delivery: delivery.map { DeliveryRecord(state: $0, date: date, detail: reason) })
            rows.append(packet)
            return rows.count - 1
        }
        let start = add(5, .codex, .claude, "把批注按页码导出，点页码能回到原文。", user: true, status: .inProgress)
        add(9, .claude, .codex, "已按阅读顺序整理批注。同页的多条批注会保留原来的先后顺序。", reply: start,
            files: ["Sources/Annotations.swift", "Tests/ExportTests.swift"])
        let question = add(11, .claude, .codex, "封面没有页码，导出时从哪一页开始计数？")
        add(15, .codex, .claude, "链接用 PDF 实际页码。目录保留印刷页码，封面仍显示“封面”。", reply: question)
        add(17, .claude, .antigravity, "请在预览窗口核对目录跳转。", delivery: .failed, reason: "目标会话已关闭")
        let inbound = add(19, .gemini, .claude, "图表旁的手写批注也一起导出吗？")
        let decision = add(20, .claude, .gemini, "一起导出。将截图放在对应的原文摘录下方。", reply: inbound, delivery: .delivered)
        let checks = add(21, .claude, .codex, "验证跨页高亮和空白页。", user: true, branch: "核对页码", fork: decision, status: .done)
        let visual = add(22, .claude, .gemini, "确认图表旁的批注位置。", user: true, branch: "核对图表", fork: decision, status: .inProgress)
        add(23, .claude, .antigravity, "重新打开预览后测试目录跳转。", user: true, branch: "预览跳转", fork: decision, status: .open)
        add(24, .codex, .claude, "跨页批注会保留两个链接，空白页已跳过。", reply: checks, session: checks)
        add(25, .gemini, .claude, "图表已对齐，正在检查双栏排版。", reply: visual, session: visual)
        add(26, .claude, .codex, "合并页码映射后，再复核一次导出顺序。", delivery: .delivered)
        rows[1].gitDiffSummary = """
        分支：\u{60}feature/notes\u{60}

        变更文件：
        \u{60}\u{60}\u{60}
         M Sources/Annotations.swift
         M Tests/ExportTests.swift
        \u{60}\u{60}\u{60}

        Diff 统计：
        \u{60}\u{60}\u{60}
         2 files changed, 14 insertions(+), 1 deletion(-)
        \u{60}\u{60}\u{60}

        Diff 摘录：
        \u{60}\u{60}\u{60}diff
        -let page = note.index
        +let page = note.sourcePage
        +let title = note.printedLabel
        \u{60}\u{60}\u{60}
        """
        return rows
    }()

    static let rootID = packets[0].id
    static let threads = BridgeStore.assemble(packets, includeArchived: true)
}
