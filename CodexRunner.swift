import CFNetwork
import Foundation

enum CodexSandboxMode: String, CaseIterable, Identifiable, Sendable {
    case readOnly = "read-only"
    case workspaceWrite = "workspace-write"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .readOnly: "只读审查"
        case .workspaceWrite: "允许改代码"
        }
    }
}

@MainActor
final class CodexRunner: ObservableObject {
    @Published var runningThreadID: UUID?
    @Published var liveStatusText: String = ""
    @Published var liveLogLines: [String] = []
    @Published var elapsedSeconds: Int = 0

    private var activeProcess: Process?
    private var timerTask: Task<Void, Never>?
    private var cancelRequested = false
    private let binaryOverride: String?

    init(binaryOverride: String? = nil) { self.binaryOverride = binaryOverride }

    var isRunning: Bool { runningThreadID != nil }

    func cancel() {
        guard let activeProcess else { return }
        cancelRequested = true
        if activeProcess.isRunning { activeProcess.terminate() }
        timerTask?.cancel()
        timerTask = nil
        liveStatusText = "正在停止 Codex…"
    }

    func run(
        thread: ConversationThread,
        sandbox: CodexSandboxMode,
        store: BridgeStore,
        onComplete: @escaping @MainActor (Result<Packet, Error>) -> Void
    ) {
        guard !isRunning else {
            onComplete(.failure(BridgeError("已有正在运行中的 Codex 任务，请先等待完成或停止。")))
            return
        }

        guard let codexBin = binaryOverride ?? resolveCodexBinary() else {
            let reason = "未在本机找到 Codex CLI。"
            try? store.updateExecution(for: thread, starting: false, failure: reason)
            onComplete(.failure(BridgeError(reason)))
            return
        }

        do { try store.updateExecution(for: thread, starting: true) }
        catch { onComplete(.failure(error)); return }
        cancelRequested = false
        runningThreadID = thread.id
        liveStatusText = "正在启动 Codex（\(sandbox.label)）…"
        liveLogLines = ["→ 使用模型引擎：\(codexBin)", "→ 沙箱模式：\(sandbox.label)"]
        elapsedSeconds = 0

        timerTask?.cancel()
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.isRunning else { break }
                self.elapsedSeconds += 1
            }
        }

        let prompt = buildPrompt(for: thread, sandbox: sandbox)
        let workingDir = thread.workspacePath ?? FileManager.default.homeDirectoryForCurrentUser.path
        let outFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("wuyu-codex-\(UUID().uuidString).md")

        let effort = UserDefaults.standard.string(forKey: "workstation.codexReasoningEffort") ?? "medium"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: codexBin)
        process.arguments = [
            "exec",
            "--json",
            "--skip-git-repo-check",
            "-c", "model_reasoning_effort=\"\(effort)\"",
            "-s", sandbox.rawValue,
            "-C", workingDir,
            "-o", outFile.path,
            "-",
        ]

        var env = ProcessInfo.processInfo.environment
        let extraPaths = [
            URL(fileURLWithPath: codexBin).deletingLastPathComponent().path,
            "/Users/\(NSUserName())/.nvm/versions/node/v24.14.0/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
        let existingPath = env["PATH"] ?? ""
        env["PATH"] = (extraPaths + (existingPath.isEmpty ? [] : [existingPath])).joined(separator: ":")

        // Apply custom proxy override from Settings, or inherit macOS system proxy if configured
        let customProxy = (UserDefaults.standard.string(forKey: "workstation.codexProxyURL") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !customProxy.isEmpty {
            env["HTTP_PROXY"] = customProxy
            env["HTTPS_PROXY"] = customProxy
            env["ALL_PROXY"] = customProxy
        } else {
            Self.injectSystemProxyIfEnabled(into: &env)
        }
        process.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        self.activeProcess = process
        // Install before launch. Extremely short-lived commands may have already
        // exited by the time a background executor finishes reading the pipes.
        let (exits, exitSignal) = AsyncStream<Int32>.makeStream(bufferingPolicy: .bufferingNewest(1))
        process.terminationHandler = { finished in
            exitSignal.yield(finished.terminationStatus)
            exitSignal.finish()
        }

        Task.detached { [weak self] in
            var lastAgentMessage = ""
            var runSummary = RunSummary()
            var turnFailed = false
            var acknowledged = false

            do {
                try process.run()
            } catch {
                exitSignal.finish()
                try? store.updateExecution(for: thread, starting: false, failure: "无法启动本地 Codex 进程。")
                await MainActor.run {
                    self?.finishCleanup()
                    onComplete(.failure(BridgeError("启动 Codex 失败：\(error.localizedDescription)")))
                }
                return
            }

            let cancelled = await MainActor.run { self?.cancelRequested != false }
            if cancelled && process.isRunning { process.terminate() }
            // Drain both output streams while writing stdin. A large prompt must not
            // deadlock with a child reporting an early diagnostic or login error.
            DispatchQueue.global(qos: .utility).async {
                let input = stdinPipe.fileHandleForWriting
                defer { try? input.close() }
                guard !cancelled else { return }
                _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
                try? input.write(contentsOf: Data(prompt.utf8))
            }
            let (errors, errorSignal) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
            DispatchQueue.global(qos: .utility).async {
                var preview = Data()
                while true {
                    let data = stderrPipe.fileHandleForReading.availableData
                    if data.isEmpty { break }
                    if preview.count < 4096 { preview.append(data.prefix(4096 - preview.count)) }
                }
                errorSignal.yield(String(decoding: preview, as: UTF8.self))
                errorSignal.finish()
            }

            let handle = stdoutPipe.fileHandleForReading
            var lineBuffer = Data()
            while true {
                let chunk = handle.availableData
                lineBuffer.append(chunk)
                if chunk.isEmpty && !lineBuffer.isEmpty { lineBuffer.append(UInt8(ascii: "\n")) }
                while let nlIndex = lineBuffer.firstIndex(of: UInt8(ascii: "\n")) {
                    let lineData = lineBuffer[..<nlIndex]
                    lineBuffer.removeSubrange(...nlIndex)
                    if let line = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !line.isEmpty {
                        if let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                           let type = json["type"] as? String {
                            if type == "turn.failed" { turnFailed = true }
                            if type == "turn.completed" { runSummary.codexUsage(json["usage"]) }
                            if type == "turn.started" && !acknowledged && thread.latest.to == .codex {
                                acknowledged = true
                                _ = try? store.recordDelivery(thread.latest.id, state: .delivered, detail: "本地 Codex 已接收任务。")
                            }
                            if type == "item.completed", let item = json["item"] as? [String: Any] {
                                Self.collect(item, into: &runSummary)
                            }
                        }
                        if let parsed = Self.parseCodexEvent(line) {
                            if let msg = parsed.agentText, !msg.isEmpty {
                                lastAgentMessage = msg
                            }
                            await MainActor.run {
                                guard let self else { return }
                                if let status = parsed.statusLine {
                                    self.liveStatusText = status
                                    self.appendLog(status)
                                }
                            }
                        }
                    }
                }
                if chunk.isEmpty { break }
            }

            var exitIterator = exits.makeAsyncIterator()
            let exitCode = await exitIterator.next() ?? -1
            var errorIterator = errors.makeAsyncIterator()
            let stderrBuffer = await errorIterator.next() ?? ""

            let outputFromFile = (try? String(contentsOf: outFile, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            try? FileManager.default.removeItem(at: outFile)

            let finalBody = !outputFromFile.isEmpty ? outputFromFile : lastAgentMessage.trimmingCharacters(in: .whitespacesAndNewlines)

            let summary = runSummary
            let failed = turnFailed || exitCode != 0
            await MainActor.run {
                guard let self else { return }
                let wasCancelled = self.cancelRequested
                self.finishCleanup()
                if wasCancelled {
                    try? store.updateExecution(for: thread, starting: false)
                    onComplete(.failure(CancellationError()))
                    return
                }
                if failed || finalBody.isEmpty {
                    let reason = failed ? "Codex 本轮失败（退出码 \(exitCode)），未写入回执。" : "Codex 未返回正文，未写入回执。"
                    try? store.updateExecution(for: thread, starting: false, failure: reason)
                    let errPreview = String(stderrBuffer.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
                    onComplete(.failure(BridgeError(reason + errPreview)))
                    return
                }
                do {
                    let saved = try store.reply(to: thread.latest.id, from: .codex, body: finalBody,
                                                runSummary: summary.label.isEmpty ? nil : summary)
                    onComplete(.success(saved))
                } catch {
                    try? store.updateExecution(for: thread, starting: false, failure: "Codex 回执写入失败。")
                    onComplete(.failure(error))
                }
            }
        }
    }

    private func finishCleanup() {
        activeProcess = nil
        timerTask?.cancel()
        timerTask = nil
        runningThreadID = nil
        cancelRequested = false
    }

    nonisolated static func collect(_ item: [String: Any], into summary: inout RunSummary) {
        switch item["type"] as? String {
        case "command_execution":
            summary.commands += 1
            if let code = item["exit_code"] as? Int, code != 0 { summary.nonzeroExits += 1 }
        case "file_change":
            for change in item["changes"] as? [[String: Any]] ?? [] {
                guard let path = change["path"] as? String, !path.isEmpty, path.utf8.count <= 4096,
                      !summary.changedFiles.contains(path), summary.changedFiles.count < 256 else { continue }
                summary.changedFiles.append(path)
            }
        default: break
        }
    }

    private func appendLog(_ line: String) {
        if liveLogLines.last != line {
            liveLogLines.append(line)
            if liveLogLines.count > 12 {
                liveLogLines.removeFirst(liveLogLines.count - 12)
            }
        }
    }

    private func resolveCodexBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates: [String] = [
            // Prefer ChatGPT.app's latest bundled official Codex CLI first (supports gpt-6.2-sol / astra)
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "\(home)/.nvm/versions/node/v24.14.0/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
        ]
        let nvmDir = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmDir) {
            for v in versions.sorted().reversed() {
                candidates.append("\(nvmDir)/\(v)/bin/codex")
            }
        }
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    nonisolated static func injectSystemProxyIfEnabled(into env: inout [String: String]) {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else { return }
        if (settings[kCFNetworkProxiesHTTPEnable as String] as? Int) == 1,
           let host = settings[kCFNetworkProxiesHTTPProxy as String] as? String,
           let port = settings[kCFNetworkProxiesHTTPPort as String] as? Int {
            env["HTTP_PROXY"] = "http://\(host):\(port)"
        }
        if (settings[kCFNetworkProxiesHTTPSEnable as String] as? Int) == 1,
           let host = settings[kCFNetworkProxiesHTTPSProxy as String] as? String,
           let port = settings[kCFNetworkProxiesHTTPSPort as String] as? Int {
            env["HTTPS_PROXY"] = "http://\(host):\(port)"
        }
        if (settings[kCFNetworkProxiesSOCKSEnable as String] as? Int) == 1,
           let host = settings[kCFNetworkProxiesSOCKSProxy as String] as? String,
           let port = settings[kCFNetworkProxiesSOCKSPort as String] as? Int {
            env["ALL_PROXY"] = "socks5://\(host):\(port)"
        }
    }

    private func buildPrompt(for thread: ConversationThread, sandbox: CodexSandboxMode) -> String {
        var lines: [String] = []
        lines.append("你正在「无语工作站」的自动协同流水线中作为 Codex 执行本阶段任务。")
        lines.append("当前沙箱权限：\(sandbox.label)（\(sandbox.rawValue)）。请直接基于本地真实文件完成工作，用清晰简洁的中文 Markdown 输出结果，标明修改/核查的文件位置与实测命令结果。")
        lines.append("\n# 任务标题：\(thread.subject)")
        if let ws = thread.workspacePath {
            lines.append("- 项目目录：`\(ws)`")
        }
        if !thread.attachedFiles.isEmpty {
            lines.append("- 关键文件：" + thread.attachedFiles.map { "`\($0)`" }.joined(separator: "、"))
        }
        if let stage = thread.currentStage {
            lines.append("- 当前阶段（第 \(stage.index + 1) 步）：\(stage.role) —— \(stage.instruction)")
        }
        if let diff = thread.gitDiffSummary {
            lines.append("\n## 初始 Git 变更上下文\n\(diff)")
        }
        lines.append("\n## 历史协作记录")
        for (idx, msg) in thread.messages.enumerated() {
            lines.append("\n### 第 \(idx + 1) 轮 · \(msg.senderLabel) → \(msg.recipientLabel)\n\(msg.body)")
        }
        lines.append("\n请完成本阶段任务，直接给出结构化的最终回执正文。")
        return lines.joined(separator: "\n")
    }

    private nonisolated static func parseCodexEvent(_ line: String) -> (statusLine: String?, agentText: String?)? {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return nil
        }

        switch type {
        case "thread.started":
            return ("Codex 会话已建立，正在读取任务上下文…", nil)
        case "turn.started":
            return ("Codex 正在思考与分析代码…", nil)
        case "item.started":
            if let item = json["item"] as? [String: Any], let itemType = item["type"] as? String {
                if itemType == "command_execution", let cmd = item["command"] as? String {
                    let compact = cmd.replacingOccurrences(of: "\n", with: " ").prefix(72)
                    return ("执行命令：\(compact)", nil)
                }
                if itemType == "file_change" {
                    return ("正在修改本地文件…", nil)
                }
            }
            return nil
        case "item.completed":
            if let item = json["item"] as? [String: Any], let itemType = item["type"] as? String {
                if itemType == "agent_message", let text = item["text"] as? String {
                    return ("Codex 已产出阶段回复，正在写入工作站…", text)
                }
                if itemType == "command_execution", let cmd = item["command"] as? String {
                    let exitCode = item["exit_code"] as? Int ?? 0
                    let compact = cmd.replacingOccurrences(of: "\n", with: " ").prefix(60)
                    return ("命令完成（exit \(exitCode)）：\(compact)", nil)
                }
                if itemType == "file_change" {
                    return ("文件修改已完成", nil)
                }
            }
            return nil
        case "turn.completed":
            return ("本轮 Codex 执行完成", nil)
        case "error", "turn.failed":
            let msg = (json["message"] as? String) ?? ((json["error"] as? [String: Any])?["message"] as? String) ?? "执行出错"
            return ("错误：\(msg)", nil)
        default:
            return nil
        }
    }
}
