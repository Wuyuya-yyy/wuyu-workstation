import Darwin
import Foundation

struct AgentWork: Sendable {
    enum Intent: Sendable { case turn, catalog, verifyConfiguration, quota }
    let client: Client
    let plan: RelayPlan
    let prompt: String
    let workspace: URL?
    var intent: Intent = .turn
}

struct AgentAnswer: Sendable {
    let text: String
    let runtime: String
    var summary: RunSummary? = nil
    var limits: [QuotaWindow] = []
}

enum AgentProgress: Sendable {
    case preparing(String), accepted, working(String)
}

protocol AgentTransport: Sendable {
    func perform(_ work: AgentWork, progress: @escaping @Sendable (AgentProgress) -> Void) async throws -> AgentAnswer
}

struct NativeAgentTransport: AgentTransport {
    var codexPath: String?
    var acpPath: String?
    var timeLimit: TimeInterval?

    /// Discover the installed runtime's model IDs without sending an inference prompt.
    func catalog(for client: Client) async throws -> [String] {
        guard client != .codex else { return [] }
        var driver = self
        driver.timeLimit = 16
        let work = AgentWork(client: client, plan: RelayPlan(), prompt: "", workspace: nil, intent: .catalog)
        let answer = try await driver.perform(work) { _ in }
        let values = answer.text.split(whereSeparator: \.isNewline).map(String.init)
        guard !values.isEmpty else { throw BridgeError("没有可用的模型档位。") }
        return values
    }

    /// A manual, read-only check. This never passes an inference prompt to the CLI.
    func quota(for provider: Client) async throws -> [QuotaWindow] {
        guard provider == .codex || provider == .antigravity else { throw BridgeError("此运行端不提供独立额度查询。") }
        var reader = self
        reader.timeLimit = min(timeLimit ?? 16, 16)
        let probe = AgentWork(client: provider, plan: RelayPlan(), prompt: "", workspace: nil, intent: .quota)
        return try await reader.perform(probe) { _ in }.limits
    }

    static func executable(_ client: Client) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if client == .dsh {
            let suffix = "/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh"
            return [home + "/Applications" + suffix, "/Applications" + suffix, home + "/.local/bin/dsh",
                    "/usr/local/bin/dsh", "/opt/homebrew/bin/dsh"]
                .first { FileManager.default.isExecutableFile(atPath: $0) }
        }
        if client == .codex {
            var paths = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                         "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
            let node = home + "/.nvm/versions/node/"
            if let versions = try? FileManager.default.contentsOfDirectory(atPath: node) {
                paths += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { node + $0 + "/bin/codex" }
            }
            return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
        }
        return [home + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func perform(_ work: AgentWork, progress: @escaping @Sendable (AgentProgress) -> Void) async throws -> AgentAnswer {
        if work.intent == .turn, work.plan.usesDesktop, [.gemini, .antigravity, .claude].contains(work.client) {
            throw BridgeError("桌面模式只能通过 Gemini 交接卡确认，不会启动反重力。")
        }
        let override = work.client == .codex ? codexPath : acpPath
        guard let binary = override ?? Self.executable(work.client) else {
            if work.client == .dsh { throw BridgeError("未找到 DeepSeek Harness，请检查 dsh 安装。") }
            throw BridgeError(work.client == .codex ? "未找到 Codex CLI，请检查 ChatGPT 安装。" : "未找到官方 Antigravity 的 agy acp，请先安装并登录。")
        }
        let cancel = AgentCancellation()
        let timeout = timeLimit ?? Double(work.plan.minutesPerTurn) * 60
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let job = AgentJob(work: work, program: binary, timeout: timeout, cancel: cancel, progress: progress)
                        reply.resume(returning: try job.run())
                    } catch { reply.resume(throwing: error) }
                }
            }
        } onCancel: { cancel.flag() }
    }
}

private final class AgentCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func flag() { lock.withLock { cancelled = true } }
    var isSet: Bool { lock.withLock { cancelled } }
}

/// An invocation owns one process. Its protocol state belongs to a single worker
/// queue. Pipe writes can block independently of reads; polling has a bounded wait.
private final class AgentJob {
    let work: AgentWork
    let program: String
    let timeout: TimeInterval
    let cancel: AgentCancellation
    let progress: @Sendable (AgentProgress) -> Void
    let process = Process()
    let input = Pipe(), output = Pipe(), diagnostic = Pipe()
    let writer = DispatchQueue(label: "wuyu.agent.stdin")
    var diagnosticText = Data()
    var acpSession = ""
    var response = ""
    var accepted = false
    var activeRequest = 0
    var exitReported = false
    var denied = false
    var summary = RunSummary()
    var lastFailure: String?
    var completed = false
    var requestedModel: String { work.plan.model(for: work.client) }
    var isDSH: Bool { work.client == .dsh }
    var endpoint: String { isDSH ? "DeepSeek Harness" : "Antigravity" }
    var listing: Bool { work.intent == .catalog && !isDSH }
    var checkingQuota: Bool { work.intent == .quota }
    var quotaData = Data()
    var quotaWindows = [QuotaWindow]()
    var selectedBase = ""
    var effortKey: String { isDSH ? "reasoning_effort" : "thought_level" }
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("Wuyu-Turn-\(UUID())", isDirectory: true)

    init(work: AgentWork, program: String, timeout: TimeInterval, cancel: AgentCancellation,
         progress: @escaping @Sendable (AgentProgress) -> Void) {
        self.work = work
        self.program = program
        self.timeout = timeout
        self.cancel = cancel
        self.progress = progress
    }

    func run() throws -> AgentAnswer {
        if cancel.isSet { throw CancellationError() }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let codex = work.client == .codex
        let file = scratch.appendingPathComponent("answer.txt")
        process.executableURL = URL(fileURLWithPath: program)
        process.currentDirectoryURL = scratch
        process.standardInput = input
        process.standardOutput = output
        process.standardError = diagnostic
        process.environment = environment()
        if checkingQuota {
            guard codex || work.client == .antigravity else { throw BridgeError("此运行端不支持额度查询。") }
            process.arguments = codex ? ["app-server", "--listen", "stdio://"] : ["usage", "--json"]
        } else if listing {
            process.arguments = ["models"]
        } else if codex {
            let access = work.plan.access
            let directory: URL
            if access == .conversation { directory = scratch }
            else if let workspace = work.workspace { directory = workspace }
            else { throw BridgeError("未指定 Codex 的项目目录。") }
            process.arguments = ["exec", "--json", "--ephemeral", "--ignore-user-config", "--skip-git-repo-check",
                                 "-s", access == .edit ? "workspace-write" : "read-only", "-C", directory.path,
                                 "-c", "model_reasoning_effort=\"\(effort())\"", "-o", file.path, "-"]
        } else if isDSH {
            process.arguments = ["--profile", "acp"]
        } else {
            // The workstation is an ACP editor client. Use the unmodified agent,
            // its own login and model selection, never a raw inference endpoint.
            process.arguments = ["acp", "--stdio", "--sandbox", "--include-default-customizations=false"]
        }
        let exitSignal = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exitSignal.signal() }
        let started = ProcessInfo.processInfo.systemUptime
        progress(.preparing(codex ? "正在启动 Codex" : "正在连接 \(endpoint) ACP"))
        do { try process.run() }
        catch { throw BridgeError("无法启动 \(work.client.label) · \(error.localizedDescription)") }
        defer { shutdown(exitSignal) }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        if checkingQuota && codex {
            try request(10, "initialize", ["clientInfo": ["name": "wuyu_workstation", "title": "无语工作站", "version": "3.2.0"]])
        } else if listing || checkingQuota { send(Data(), closing: true) }
        else if codex { send(Data(work.prompt.utf8), closing: true) }
        else {
            try request(1, "initialize", ["protocolVersion": 1, "clientCapabilities": ["tokenUsage": [String: Any]()],
                                          "clientInfo": ["name": "wuyu-workstation", "title": "无语工作站", "version": "3.2.0"]])
        }

        let events = Int16(POLLIN | POLLHUP | POLLERR)
        var fds = [pollfd(fd: output.fileHandleForReading.fileDescriptor, events: events, revents: 0),
                   pollfd(fd: diagnostic.fileHandleForReading.fileDescriptor, events: events, revents: 0)]
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        var closed = [false, false]
        while true {
            if cancel.isSet { throw CancellationError() }
            if ProcessInfo.processInfo.systemUptime - started > timeout {
                throw BridgeError("\(work.client.label) 超过本轮时限，已停止。")
            }
            let ready = poll(&fds, nfds_t(fds.count), 120)
            if ready < 0 && errno != EINTR { throw BridgeError("读取运行端输出失败。") }
            if ready > 0 {
                for i in fds.indices where fds[i].revents != 0 && !closed[i] {
                    let fd = fds[i].fd
                    let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                    if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                    if n <= 0 {
                        closed[i] = true
                        fds[i].fd = -1
                        if i == 0 && !pending.isEmpty { try consume(pending, codex: codex); pending = Data() }
                        continue
                    }
                    if i == 1 {
                        if diagnosticText.count < 8192 { diagnosticText.append(contentsOf: buffer.prefix(min(n, 8192 - diagnosticText.count))) }
                        continue
                    }
                    pending.append(contentsOf: buffer.prefix(n))
                    while let index = pending.firstIndex(of: 10) {
                        let line = pending[..<index]
                        pending.removeSubrange(...index)
                        try consume(line, codex: codex)
                    }
                    guard pending.count <= 16 * 1024 * 1024 else { throw BridgeError("运行端单条事件过大，已停止。") }
                }
            }
            if (!codex || checkingQuota) && completed { break }
            if closed[0] && closed[1] {
                if exitSignal.wait(timeout: .now() + .milliseconds(120)) == .success { exitReported = true; break }
            } else if ready == 0 && !process.isRunning {
                if exitSignal.wait(timeout: .now() + .milliseconds(100)) == .success { exitReported = true; break }
            }
        }
        if cancel.isSet { throw CancellationError() }
        if let lastFailure { throw BridgeError(lastFailure) }
        if checkingQuota {
            let diagnostic = String(decoding: diagnosticText, as: UTF8.self)
            if !codex {
                let obj = try? JSONSerialization.jsonObject(with: quotaData) as? [String: Any]
                guard exitReported, process.terminationStatus == 0, let obj, (obj["status"] as? String)?.uppercased() != "ERROR" else {
                    throw BridgeError(safeError(diagnostic + " " + String(decoding: quotaData.prefix(2_048), as: UTF8.self)))
                }
                quotaWindows = QuotaWindow.antigravity(obj)
            } else if !completed { throw BridgeError(safeError(diagnostic)) }
            guard !quotaWindows.isEmpty else { throw BridgeError("本次没有可显示的额度窗口。请在官方客户端查看。") }
            return AgentAnswer(text: "", runtime: codex ? "Codex" : "Antigravity", limits: quotaWindows)
        }
        if listing {
            guard exitReported, process.terminationStatus == 0, !response.isEmpty else {
                throw BridgeError("无法查询 Antigravity 模型列表。\(safeError(String(decoding: diagnosticText, as: UTF8.self)))")
            }
        } else if codex {
            guard exitReported, process.terminationStatus == 0, completed else {
                throw BridgeError("Codex 未正常完成。\(safeError(String(decoding: diagnosticText, as: UTF8.self)))")
            }
            if let answer = try? String(contentsOf: file, encoding: .utf8),
               !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { response = answer }
        } else if !completed {
            throw BridgeError("\(endpoint) 连接中断。\(safeError(String(decoding: diagnosticText, as: UTF8.self)))")
        }
        guard !denied else { throw BridgeError("本轮请求了会话授权之外的工具，操作未获准，已暂停。") }
        let text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw BridgeError("运行端未返回可用正文，不会记为完成。") }
        return AgentAnswer(text: text, runtime: work.plan.runtime(for: work.client), summary: summary.label.isEmpty ? nil : summary)
    }

    private func environment() -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var env = [String: String]()
        for name in ["HOME", "USER", "LOGNAME", "SHELL", "LANG", "LC_ALL", "TMPDIR", "HTTP_PROXY", "HTTPS_PROXY",
                     "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy", "TERM"] {
            env[name] = inherited[name]
        }
        let binDir = URL(fileURLWithPath: program).deletingLastPathComponent().path
        if isDSH { env["DSH_TELEMETRY_MODE"] = "DISABLED" }
        env["PATH"] = [binDir, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
        if work.client == .codex, let proxy = UserDefaults.standard.string(forKey: "workstation.codexProxyURL"), !proxy.isEmpty {
            for key in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"] { env[key] = proxy }
        } else if env["HTTPS_PROXY"] == nil { CodexRunner.injectSystemProxyIfEnabled(into: &env) }
        return env
    }

    private func effort() -> String {
        let value = UserDefaults.standard.string(forKey: "workstation.codexReasoningEffort") ?? "medium"
        return ["low", "medium", "high", "xhigh"].contains(value) ? value : "medium"
    }

    private func send(_ bytes: Data, closing: Bool = false) {
        let handle = input.fileHandleForWriting
        writer.async {
            try? handle.write(contentsOf: bytes)
            if closing { try? handle.close() }
        }
    }

    private func request(_ id: Int, _ method: String, _ params: [String: Any]) throws {
        activeRequest = id
        try rpc(["id": id, "method": method, "params": params])
    }

    private func rpc(_ obj: [String: Any]) throws {
        var record = obj
        record["jsonrpc"] = "2.0"
        var data = try JSONSerialization.data(withJSONObject: record, options: [.withoutEscapingSlashes])
        data.append(10)
        send(data)
    }

    private func accept() {
        if !accepted { accepted = true; progress(.accepted) }
    }

    private func consume(_ data: Data, codex: Bool) throws {
        if checkingQuota {
            if !codex {
                guard quotaData.count + data.count < 1_048_576 else { throw BridgeError("额度响应异常，已停止。") }
                quotaData.append(data)
                quotaData.append(10)
                return
            }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["method"] == nil, let id = object["id"] as? Int, id == activeRequest else { return }
            if let error = object["error"] as? [String: Any] {
                throw BridgeError(safeError(error["message"] as? String ?? ""))
            }
            guard let result = object["result"] as? [String: Any] else { return }
            if id == 10 {
                try rpc(["method": "initialized", "params": [String: Any]()])
                try request(11, "account/rateLimits/read", [:])
            } else if id == 11 {
                quotaWindows = QuotaWindow.codex(result)
                completed = true
            }
            return
        }
        if listing {
            let line = String(decoding: data, as: UTF8.self)
            if let head = line.split(whereSeparator: \.isWhitespace).first {
                let id = String(head)
                if RelayPlan.belongs(id, to: .gemini) || RelayPlan.belongs(id, to: .claude) {
                    response += id + "\n"
                }
            }
            return
        }
        guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if codex {
            switch message["type"] as? String {
            case "turn.started": accept()
            case "turn.completed":
                summary.codexUsage(message["usage"])
                completed = true
            case "turn.failed":
                let message = (message["error"] as? [String: Any])?["message"] as? String ?? "本轮失败"
                lastFailure = "Codex · \(safeError(message))"
            case "item.started":
                let type = (message["item"] as? [String: Any])?["type"] as? String
                if type == "file_change" { progress(.working("Codex 正在修改项目文件")) }
                if type == "command_execution" { progress(.working("Codex 正在运行项目检查")) }
            case "item.completed":
                if let item = message["item"] as? [String: Any] {
                    CodexRunner.collect(item, into: &summary)
                    if item["type"] as? String == "agent_message", let text = item["text"] as? String {
                        response = text
                    }
                }
            default: break
            }
            return
        }
        if let method = message["method"] as? String {
            let params = message["params"] as? [String: Any] ?? [:]
            if let id = message["id"] {
                if method == "session/request_permission" {
                    denied = true
                    try rpc(["id": id, "result": ["outcome": ["outcome": "cancelled"]]])
                } else { try rpc(["id": id, "error": ["code": -32601, "message": "Capability not enabled"]]) }
                return
            }
            guard method == "session/update", activeRequest == 4, params["sessionId"] as? String == acpSession,
                  let update = params["update"] as? [String: Any] else { return }
            switch update["sessionUpdate"] as? String {
            case "token_usage": summary.acpUsage(update["usage"])
            case "agent_message_chunk":
                accept()
                if let content = update["content"] as? [String: Any], content["type"] as? String == "text",
                   let text = content["text"] as? String {
                    response += text
                    guard response.utf8.count <= BridgeStore.maxBodyBytes + 16384 else { throw BridgeError("回执超出大小限制。") }
                }
            case "agent_thought_chunk", "plan": accept()
            case "tool_call": accept(); progress(.working("\(work.client.label) 正在处理任务"))
            default: break
            }
            return
        }

        guard let id = message["id"] as? Int, id == activeRequest else { return }
        if let error = message["error"] as? [String: Any] {
            let raw = error["message"] as? String ?? "请求失败"
            throw BridgeError("\(endpoint) ACP · \(safeError(raw))")
        }
        let result = message["result"] as? [String: Any] ?? [:]
        switch id {
        case 1:
            guard result["protocolVersion"] as? Int == 1 else { throw BridgeError("当前 \(endpoint) 版本不支持 ACP v1。") }
            try request(2, "session/new", ["cwd": scratch.path, "mcpServers": []])
        case 2:
            guard let session = result["sessionId"] as? String, !session.isEmpty else { throw BridgeError("无法创建 \(endpoint) 会话。") }
            acpSession = session
            if isDSH {
                let available = Self.dshOptions(result)
                if work.intent == .catalog {
                    response = available.keys.sorted().joined(separator: "\n")
                    completed = true
                    return
                }
                guard let option = available[requestedModel] else { throw BridgeError("DSH 没有提供所选的 \(requestedModel) 档位。") }
                selectedBase = option
                try request(3, "session/set_config_option", ["sessionId": session, "configId": "model", "value": option])
                return
            }
            let models = (result["models"] as? [String: Any])?["availableModels"] as? [[String: Any]] ?? []
            guard models.contains(where: { $0["modelId"] as? String == requestedModel }) else {
                throw BridgeError("当前账户没有可选的 \(requestedModel)。未切换到其他模型。")
            }
            selectedBase = RelayPlan.components(requestedModel).model
            try request(3, "session/set_model", ["sessionId": session, "modelId": requestedModel])
        case 3:
            let effort = RelayPlan.components(requestedModel).effort
            try request(5, "session/set_config_option", ["sessionId": acpSession, "configId": effortKey, "value": effort])
        case 5:
            let options = result["configOptions"] as? [[String: Any]] ?? []
            let activeModel = options.first { $0["id"] as? String == "model" }?["currentValue"] as? String
            let activeEffort = options.first { $0["id"] as? String == effortKey }?["currentValue"] as? String
            guard activeModel == selectedBase, activeEffort == RelayPlan.components(requestedModel).effort else {
                throw BridgeError("\(endpoint) 未确认 \(requestedModel) 的模型和推理档位。已停止，没有降档。")
            }
            if work.intent == .verifyConfiguration {
                response = requestedModel
                completed = true
                return
            }
            progress(.preparing("已连接 \(RelayPlan.displayModel(requestedModel))，等待响应"))
            try request(4, "session/prompt", ["sessionId": acpSession, "prompt": [["type": "text", "text": work.prompt]]])
        case 4:
            guard let reason = result["stopReason"] as? String, reason == "end_turn" else {
                let reason = result["stopReason"] as? String ?? "unknown"
                throw BridgeError("\(endpoint) 未正常完成本轮（\(reason.prefix(80))）。")
            }
            completed = true
        default: break
        }
    }

    private static func dshOptions(_ result: [String: Any]) -> [String: String] {
        let conf = result["configOptions"] as? [[String: Any]] ?? []
        let options = conf.first { $0["id"] as? String == "model" }?["options"] as? [[String: Any]] ?? []
        let levels = conf.first { $0["id"] as? String == "reasoning_effort" }?["options"] as? [[String: Any]] ?? []
        let rows = options.flatMap { $0["options"] as? [[String: Any]] ?? [$0] }
        var available = [String: String]()
        for row in rows {
            guard let raw = row["value"] as? String, let pair = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)),
                  pair.count == 2, pair[0] == "deepseek-official" else { continue }
            for effort in levels.compactMap({ $0["value"] as? String }) {
                let id = pair[1] + "-" + effort
                if RelayPlan.belongs(id, to: .dsh) { available[id] = raw }
            }
        }
        return available
    }

    private func safeError(_ raw: String) -> String {
        let text = raw.lowercased()
        if isDSH && ["credential", "api key", "api_key", "401", "unauthorized", "authenticat"].contains(where: text.contains) {
            return "请先在 DeepSeek Harness 配置可用的官方模型凭据。工作站不会读取或保存密钥。"
        }
        if text.contains("not currently available in your location") || text.contains("not eligible for antigravity") {
            return "Antigravity 提示当前账号或所在地区暂不可用。请在官方客户端核对使用资格。"
        }
        if ["quota", "429", "rate limit", "resource_exhausted", "capacity"].contains(where: text.contains) {
            return "额度不足或请求受限。请在官方客户端检查配额。"
        }
        if ["region", "country", "location", "not eligible"].contains(where: text.contains) {
            return "账号所在地区或资格不支持此运行端。"
        }
        if ["unauthenticated", "authenticat", "login", "log in", "sign in", "401"].contains(where: text.contains) {
            return "需要在官方客户端完成登录。"
        }
        if ["connection", "network", "timed out", "tls", "stream disconnected"].contains(where: text.contains) {
            return "网络连接失败，请检查代理或网络。"
        }
        if ["permission", "forbidden", "403"].contains(where: text.contains) {
            return "官方运行端拒绝了这次操作，请检查账号与授权。"
        }
        // Do not persist raw diagnostics, URLs, account data, credential fragments or requests.
        return "运行端未返回有效结果，请检查官方客户端的状态。"
    }

    private func shutdown(_ signal: DispatchSemaphore) {
        if !exitReported, !acpSession.isEmpty, !completed {
            try? rpc(["method": "session/cancel", "params": ["sessionId": acpSession]])
        }
        let handle = input.fileHandleForWriting
        writer.async { try? handle.close() }
        if !exitReported && signal.wait(timeout: .now() + .milliseconds(550)) != .success && process.isRunning {
            process.terminate()
            if signal.wait(timeout: .now() + .seconds(2)) != .success && process.isRunning {
                // Only this owned, still-running subprocess, never another client window.
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }
}
