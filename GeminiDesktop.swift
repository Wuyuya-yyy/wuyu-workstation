import Foundation

/// Content and identity are scoped to a single turn, never a global "last reply".
struct DesktopRequest: Sendable {
    let id: UUID
    let text: String
    let timeout: TimeInterval
    let resuming: Bool

    var tag: String { String(id.uuidString.replacingOccurrences(of: "-", with: "").prefix(16)) }
    var begin: String { "WYBEGIN" + tag }
    var end: String { "WYEND" + tag }
    var prompt: String {
        """
        这是无语工作站转交的文字任务。请直接作答，不调用工具、发送消息或更改文件。
        \(text)

        【交接格式】为确认回复属于本轮，请在正文前后各加一行校验标记。不要解释标记，不要把整份答复放在代码块里。
        第一行只写 \(begin)
        中间只写本轮要求的正文，不要额外解释。
        最后一行只写 \(end)
        """
    }

    /// The instructions mention both tokens but do not put either token on
    /// its own line, so even a full prompt echo does not count as a receipt.
    func receipt(from raw: String) -> String? {
        let cleaned = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = cleaned.components(separatedBy: "\n")
        guard lines.count >= 3, lines.first?.trimmingCharacters(in: .whitespaces) == begin,
              lines.last?.trimmingCharacters(in: .whitespaces) == end else { return nil }
        let body = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .newlines)
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, body != text, !body.contains(begin), !body.contains(end),
              !body.contains("\u{FFFC}"),
              body.utf8.count <= BridgeStore.maxBodyBytes else { return nil }
        return body
    }
}

enum DesktopStep: String, Sendable {
    case queued = "正在排队，等待上一个 Gemini 交接完成"
    case background = "正在连接后台 Gemini"
    case composing = "核对后台对话和本轮任务"
    case submitted = "已点击提交，等待 Gemini 回复"
    case generating = "Gemini 桌面端正在回答"
    case checking = "正在确认完整回复"
    case reconnecting = "检查原来的 Gemini 窗口，不重复发送"
}

enum DesktopIssue: LocalizedError, Sendable {
    case permission, unavailable, identity, unsafeInput, changed, unknownDelivery
    case notPrepared, backgroundLost, occupied
    case notFound, incomplete, unsupported, timeout, provider, tooLarge
    var errorDescription: String? {
        switch self {
        case .occupied: "另一项交接正在使用 Gemini，请稍后在悬浮栏重试。"
        case .notPrepared: "请在 Gemini 主窗口留一个空白对话，用 ⌘H 隐藏后点「后台重试」。"
        case .backgroundLost: "Gemini 不再处于后台。请按 ⌘H 隐藏，再检查这次交接。"
        case .permission: "请在系统设置的「隐私与安全性 → 辅助功能」允许无语工作站。"
        case .unavailable: "没有找到已安装的 Gemini 桌面端，或客户端未能启动。"
        case .identity: "无法确认独立 Gemini 的签名或运行进程。"
        case .unsafeInput: "无法确认空白的 Gemini 对话和输入框，未向其他窗口发送。"
        case .changed: "窗口、输入内容或对话模式发生变化，已停止自动操作。"
        case .unknownDelivery: "没有收到提交确认。本轮不会再自动发送，请检查负责这一轮的窗口。"
        case .notFound: "原 Gemini 窗口已关闭或不再可用。本轮不会自动重发。"
        case .incomplete: "未能核对本轮的完整回信。请检查 Gemini 回答，本轮不会重发。"
        case .unsupported: "当前 Gemini 版本的对话控件无法识别。"
        case .timeout: "本轮等待超时。若 Gemini 仍在回答，可以稍后检查原窗口。"
        case .provider: "Gemini 报告访问或额度问题，未将提示当作回信。"
        case .tooLarge: "内容超出桌面自动交接的安全长度，请在卡片里精简后交接。"
        }
    }
}

protocol GeminiDesktopChannel: Sendable {
    func exchange(_ request: DesktopRequest,
                  beforeSubmit: @MainActor @Sendable () throws -> Void,
                  progress: @MainActor @Sendable (DesktopStep) -> Void) async throws -> String
    func release(_ id: UUID) async
}

extension GeminiDesktopChannel {
    func release(_ id: UUID) async {}
}

/// Even a valid trailing marker is not enough during a streaming update. Wait
/// for the same complete body on separate observations after the final controls
/// appear. A missing or changed result resets the observation window.
struct DesktopReceiptGate {
    private var last: String?
    private var since: TimeInterval?
    mutating func observe(_ text: String?, finished: Bool, at now: TimeInterval) -> String? {
        guard finished, let text, !text.isEmpty else { last = nil; since = nil; return nil }
        if text != last { last = text; since = now; return nil }
        guard let since, now - since >= 0.65 else { return nil }
        return text
    }
}

struct DesktopSnapshot: Sendable {
    var fragments = [String]()
    var generating = false
    var finished = false
    var changed = false

    func matched(_ request: DesktopRequest) -> String? {
        guard !changed else { return nil }
        // Prefer a full text block to a fragmented presentation of the same
        // answer. Do not ever treat the prompt or a partial response as output.
        var matches = Set<String>()
        let prompt = request.prompt
        let texts = fragments.filter { !$0.isEmpty && !$0.contains(prompt) }
        for part in texts {
            let source = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = request.receipt(from: source) { matches.insert(value) }
        }
        if matches.isEmpty {
            let lines = texts.joined(separator: "\n").components(separatedBy: .newlines)
            let starts = lines.indices.filter { lines[$0].trimmingCharacters(in: .whitespaces) == request.begin }
            let ends = lines.indices.filter { lines[$0].trimmingCharacters(in: .whitespaces) == request.end }
            if starts.count == 1, ends.count == 1, starts[0] < ends[0],
               let value = request.receipt(from: lines[starts[0]...ends[0]].joined(separator: "\n")) {
                matches.insert(value)
            }
        }
        guard matches.count == 1, let body = matches.first else { return nil }
        return request.begin + "\n" + body + "\n" + request.end
    }
}
