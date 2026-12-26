import AppKit
import SwiftUI

struct RelayDraft {
    let title: String
    let body: String
    let workspace: String?
    let plan: RelayPlan
}

struct RelaySetup: View {
    let existing: ConversationThread?
    let onStart: (RelayDraft) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workstationPalette) private var colors
    @State private var plan: RelayPlan
    private let excerptMode: Bool
    private let fetchCatalog: Bool
    @State private var quotes: [RelayExcerpt]
    @State private var title = ""
    @State private var instruction = ""
    @State private var project = ""
    @State private var files = [String]()
    @State private var available: [Client: [String]] = [:]
    @State private var catalogNote: String?
    @State private var generation = 0
    @State private var updating = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    init(existing: ConversationThread?, draft: String = "", lead: Client = .codex,
         excerpts: [RelayExcerpt] = [], fetchCatalog: Bool = true, onStart: @escaping (RelayDraft) throws -> Void) {
        excerptMode = !excerpts.isEmpty
        self.fetchCatalog = fetchCatalog
        _quotes = State(initialValue: excerpts)
        self.existing = existing
        self.onStart = onStart
        let unfinished = existing?.workflowSteps.filter { $0.completedPacketID == nil } ?? []
        var members = [Client]()
        for client in unfinished.map(\.client) where !members.contains(client) { members.append(client) }
        if members.isEmpty {
            let defaultLead = existing?.waitingFor == .claude ? Client.codex : (existing?.waitingFor ?? lead)
            members = [defaultLead] + [Client.codex, .antigravity, .gemini].filter { $0 != defaultLead }
        }
        if members.count == 1 { members.append(members[0] == .codex ? .antigravity : .codex) }
        var initial = RelayPlan(mode: unfinished.isEmpty ? .adaptive : .workflow,
                                participants: members, maxTurns: max(6, unfinished.count))
        if GoogleRoute.saved() == .desktop {
            if unfinished.isEmpty {
                let requested = existing?.waitingFor ?? lead
                initial = .desktop(lead: requested == .claude ? .codex : requested)
            } else {
                initial.desktopGemini = true
                if initial.participants.count == 2, members[0] == .codex, unfinished.allSatisfy({ $0.client == .codex }) {
                    initial.participants = [.codex, .gemini]
                }
            }
        }
        if initial.usesDesktop && GoogleRoute.autoEnabled() { initial.automaticGemini = true }
        for agent in Client.allCases where agent != .codex {
            if let saved = UserDefaults.standard.string(forKey: "workstation.model.\(agent.rawValue)"),
               RelayPlan.belongs(saved, to: agent) { initial.models[agent.rawValue] = saved }
        }
        _plan = State(initialValue: initial)
        _project = State(initialValue: existing?.workspacePath ?? "")
        _instruction = State(initialValue: draft)
    }

    private var subject: String {
        if let existing { return existing.subject }
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? String(SessionTimeline.summary(instruction).prefix(58)) : value
    }
    private var canStart: Bool {
        guard !subject.isEmpty, existing != nil || !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if excerptMode && (try? RelayExcerpt.assemble(goal: instruction, excerpts: quotes)) == nil { return false }
        guard !plan.usesDesktop || !plan.requiresAntigravity else { return false }
        return noLongerOffered == nil && plan.participants.count >= (plan.mode == .parallel ? 3 : 2)
            && (plan.access == .conversation || (!project.isEmpty && plan.participants.contains(.codex)))
    }

    private var noLongerOffered: Client? {
        plan.participants.first { client in
            guard let options = available[client] else { return false }
            return !options.contains(plan.model(for: client))
        }
    }

    private func choices(_ client: Client) -> [String] {
        let list = available[client] ?? RelayPlan.choices(client)
        let selection = plan.model(for: client)
        return list.contains(selection) ? list : [selection] + list
    }

    private func refreshCatalog() async {
        updating = true
        catalogNote = nil
        let source = NativeAgentTransport()
        do {
            let values = try await source.catalog(for: .antigravity)
            guard !Task.isCancelled else { return }
            for agent in [Client.antigravity, .gemini, .claude] {
                available[agent] = values.filter { RelayPlan.belongs($0, to: agent) }
            }
        } catch {
            if !Task.isCancelled { catalogNote = error.localizedDescription + " 启动前会再次核验，不会自动降档。" }
        }
        if !Task.isCancelled { updating = false }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 19, weight: .medium))
                    .foregroundStyle(colors.accent)
                Text(excerptMode ? "摘录交接" : existing == nil ? (plan.usesDesktop ? "新建协作" : "新建自动协作") : "在当前会话接力").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text("无语工作站").font(.system(size: 11.5, weight: .medium)).foregroundStyle(colors.quiet)
            }.padding(.horizontal, 21).frame(height: 54)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    assignment
                    if excerptMode { excerptEditor }
                    strategy
                    members
                    permissions
                    controls
                }.padding(.horizontal, 22).padding(.vertical, 17)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if let failure {
                    Label(failure, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(colors.danger)
                }
                HStack(spacing: 9) {
                    Text(plan.usesDesktop && plan.participants.contains(.gemini)
                         ? (plan.autoDesktop ? "向你预留的隐藏对话发送任务和所选材料。后台未就绪时，悬浮栏会等你处理。" : "Gemini 由你确认发送和回信。其他成员使用所选运行端的额度。")
                         : "使用所选官方运行端的现有登录与额度。可随时暂停。")
                        .font(.system(size: 11)).foregroundStyle(colors.muted).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("取消") { dismiss() }.buttonStyle(WorkstationButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                    Button(action: start) { Label("开始协作", systemImage: "play.fill") }
                        .buttonStyle(WorkstationButtonStyle(.primary)).keyboardShortcut(.return, modifiers: .command).disabled(!canStart)
                }
            }.padding(.horizontal, 20).padding(.vertical, 13)
        }
        .frame(width: 650, height: min(760, max(455, (NSScreen.main?.visibleFrame.height ?? 850) - 92)))
        .foregroundStyle(colors.ink).background(colors.canvas).tint(colors.accent)
        .environment(\.workstationTextScale, 1)
        .onAppear { focused = existing == nil }
        .task(id: generation) { if fetchCatalog && !plan.usesDesktop { await refreshCatalog() } }
        .task(id: plan.participants.contains(.dsh) ? generation : -1) {
            guard fetchCatalog, plan.participants.contains(.dsh) else { return }
            do {
                let options = try await NativeAgentTransport().catalog(for: .dsh)
                if !Task.isCancelled { available[.dsh] = options }
            } catch {
                if !Task.isCancelled { catalogNote = "DSH 暂时无法返回档位，请检查 DeepSeek Harness 配置。" }
            }
        }
        .onChange(of: plan) { _, newValue in
            failure = nil
            if [.roundtable, .parallel].contains(newValue.mode) && newValue.maxTurns < newValue.participants.count + 1 {
                plan.maxTurns = newValue.participants.count + 1
            }
            if !newValue.participants.contains(.codex) { plan.access = .conversation }
        }
    }

    private var assignment: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let existing {
                heading("任务")
                Text(existing.subject).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                Text(SessionTimeline.summary(existing.latest.body))
                    .font(.system(size: 12)).foregroundStyle(colors.muted).lineLimit(3)
                Text("会把当前会话的 \(existing.messages.count) 条消息作为上下文交给所选成员。子会话独立保留。")
                    .font(.system(size: 11)).foregroundStyle(colors.quiet)
                TextField("补充本次要求（可选）", text: $instruction, axis: .vertical)
                    .lineLimit(1...4).font(.system(size: 13)).textFieldStyle(.roundedBorder)
            } else {
                TextField("任务标题（可选）", text: $title)
                    .font(.system(size: 14, weight: .medium)).textFieldStyle(.plain)
                ZStack(alignment: .topLeading) {
                    if instruction.isEmpty {
                        Text(excerptMode ? "想让新团队如何使用下方摘录？例如，比较两份复核结论，列出冲突和验证方法。" :
                                "交代目标、约束和完成标准。比如，让 Codex 实现导出功能，交给另一位成员复核，再根据反馈修正。")
                            .font(.system(size: 13)).foregroundStyle(colors.quiet).padding(.horizontal, 13).padding(.vertical, 10)
                    }
                    TextEditor(text: $instruction).scrollContentBackground(.hidden).font(.system(size: 13))
                        .focused($focused).padding(8)
                }
                .frame(height: 102).background(colors.field, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused ? colors.accent.opacity(0.8) : colors.line))
            }
        }
    }

    private var excerptEditor: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("选中的摘录 · \(quotes.count)", systemImage: "bookmark.fill")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(colors.returnLine)
                Spacer()
                Text("独立新会话").font(.system(size: 11, weight: .medium)).foregroundStyle(colors.muted)
            }
            note("可删改下方文字。来源标题只在此处显示。新团队收到目标和编辑后的摘录，不继承原项目、附件或历史。取消后不保留本页编辑。")
            ForEach($quotes) { $quote in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Text(quote.author).font(.system(size: 12, weight: .semibold))
                        Text(quote.sourceTitle).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(colors.muted).help(quote.sourceTitle)
                        Spacer(minLength: 3)
                        Text("\(quote.text.count) 字").monospacedDigit().foregroundStyle(colors.quiet)
                        if quotes.count > 1 {
                            Button("移除") { let id = quote.id; quotes.removeAll { $0.id == id } }
                                .buttonStyle(.plain).foregroundStyle(colors.danger)
                        }
                    }.font(.system(size: 11.5))
                    TextEditor(text: $quote.text).font(.system(size: 13))
                        .scrollContentBackground(.hidden).padding(7).frame(height: 96)
                        .background(colors.field, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(colors.line))
                        .accessibilityLabel("\(quote.author) 的摘录")
                }
            }
            if !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let result = try? RelayExcerpt.assemble(goal: instruction, excerpts: quotes) {
                    DisclosureGroup("预览新任务正文 · \(result.count) 字") {
                        Text(result).font(.system(size: 12)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                            .background(colors.field, in: RoundedRectangle(cornerRadius: 8))
                    }.font(.system(size: 12, weight: .medium))
                } else {
                    Text("请检查空白摘录，并将目标与摘录合计控制在 \(RelayExcerpt.maxCharacters) 字内。")
                        .font(.system(size: 11.5)).foregroundStyle(colors.danger)
                }
            }
        }
        .padding(13).background(colors.successWash, in: RoundedRectangle(cornerRadius: 12))
    }

    private var strategy: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                heading("交接方式")
                Spacer()
                if plan.mode == .workflow { Text(plan.mode.title).font(.system(size: 12, weight: .medium)) }
                else {
                    Picker("交接方式", selection: $plan.mode) {
                        Text("自主分工").tag(RelayPlan.Mode.adaptive)
                        Text("全员会审").tag(RelayPlan.Mode.roundtable)
                        Text("并行分工").tag(RelayPlan.Mode.parallel)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 310)
                }
            }
            switch plan.mode {
            case .adaptive:
                note("负责人先处理，再自行选择同伴提问、移交或复核。收到答复后可以继续追问，至少两位成员参与。")
            case .roundtable:
                note((plan.participants + [plan.lead]).map(plan.name).joined(separator: " → ") + "，最后由负责人汇总。")
            case .parallel:
                note("负责人先产出初稿，至少两位同伴分到独立子会话并行复核，再由负责人汇总。并行成员只读。")
            case .workflow:
                note((existing?.workflowSteps.filter { $0.completedPacketID == nil }.map { "\($0.client.label) · \($0.role)" } ?? []).joined(separator: " → "))
            }
        }
    }

    private var members: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                heading("协作成员")
                if !plan.usesDesktop || plan.participants.contains(.dsh) {
                    ControlGlyph("arrow.clockwise", updating ? "正在获取模型" : "刷新本机可用模型", size: 11.5) { generation += 1 }
                        .disabled(updating)
                }
                Spacer()
                Text("负责人").font(.system(size: 11.5)).foregroundStyle(colors.muted)
                Picker("负责人", selection: Binding(get: { plan.lead }, set: { lead in
                    plan.participants = [lead] + plan.participants.filter { $0 != lead }
                })) {
                    ForEach(plan.participants) { client in Text(plan.name(client)).tag(client) }
                }.labelsHidden().frame(width: 145).disabled(plan.mode == .workflow)
            }
            VStack(spacing: 0) {
                ForEach(Client.groups) { agent in
                    memberRow(agent)
                    if agent != .dsh { Divider().padding(.leading, 49) }
                }
            }
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(colors.line).allowsHitTesting(false))
            if plan.usesDesktop && plan.requiresAntigravity {
                note("旧工作流需要反重力。可在原对话中摘录需要的消息，以独立 Gemini 新建协作。")
            } else if let absent = noLongerOffered {
                Text("\(absent.label) 当前未提供所选档位，请手动改选。").font(.system(size: 11.5)).foregroundStyle(colors.danger)
            } else if let catalogNote { note(catalogNote) }
            if plan.participants.contains(.dsh) {
                note("DSH 使用 DeepSeek Harness 自己的模型凭据，可能按量计费。请先在 DSH 配置可用凭据。")
            }
            if plan.usesDesktop {
                if plan.autoDesktop && plan.participants.contains(.gemini) {
                    note("请在 Gemini 主窗口留一个空白对话，按 ⌘H 隐藏。交接完成后在原窗口切回空白对话，供下一轮使用。")
                    if !AXIsProcessTrusted() {
                        Text("尚未获得辅助功能权限。请在系统设置中允许无语工作站，否则会转为人工交接。")
                            .font(.system(size: 11.5)).foregroundStyle(colors.warning)
                    }
                } else { note("独立 Gemini 使用现有桌面登录。你也可以在设置中恢复 Antigravity。") }
            } else { note("Gemini 与 Claude 通过 Antigravity 运行。每轮会核对模型和推理档位，不自动降档。") }
        }
    }

    private func memberRow(_ agent: Client) -> some View {
        let included = plan.participants.contains { $0.group == agent }
        let google = agent == .antigravity
        let desktop = google && plan.usesDesktop
        let unavailable = agent == .claude && plan.usesDesktop
        let title = desktop ? "Gemini 桌面端" : agent.groupName
        let two = plan.participants.contains(.antigravity) && plan.participants.contains(.gemini)
        let primary: Client = google && included && !plan.participants.contains(.antigravity) ? .gemini : agent
        return HStack(spacing: 10) {
            Toggle(title, isOn: Binding(get: { included }, set: { checked in
                if checked { plan.participants.append(desktop ? .gemini : agent) }
                else { plan.participants.removeAll { $0.group == agent } }
            }))
            .labelsHidden().toggleStyle(.checkbox)
            .disabled(unavailable || plan.mode == .workflow || (included && plan.participants.allSatisfy { $0.group == agent }))
            AgentAvatar(client: agent, diameter: 33, active: included)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(included ? colors.ink : colors.muted)
                if desktop { note(plan.autoDesktop ? "仅后台 · 悬浮栏进度" : "人工确认") }
                else if google && included && plan.mode != .workflow {
                    Button(two ? "移除第二实例" : "＋ 添加第二实例") {
                        if two { plan.participants.removeAll { $0 == .gemini } }
                        else if primary == .gemini { plan.participants.append(.antigravity) }
                        else { plan.participants.append(.gemini) }
                    }.buttonStyle(.plain).font(.system(size: 10.5, weight: .medium)).foregroundStyle(colors.accent)
                        .help("共享一个入口，两个实例使用独立上下文，可并行复核。")
                } else if agent == .claude { note("使用反重力第三方额度") }
                else if agent == .dsh { note("DeepSeek 独立授权") }
            }
            Spacer(minLength: 2)
            if desktop {
                Toggle("后台交接", isOn: Binding(get: { plan.autoDesktop }, set: { plan.automaticGemini = $0 ? true : nil }))
                    .toggleStyle(.switch).controlSize(.small).disabled(!included)
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(colors.returnLine)
                    .help("只在 Gemini 已隐藏且有空白对话时自动收发。关闭后改为人工确认。")
            } else if unavailable {
                Text("反重力已停用").font(.system(size: 11.5)).foregroundStyle(colors.quiet)
            } else if agent == .codex {
                Text("ChatGPT 登录 · Codex CLI").font(.system(size: 11.5)).foregroundStyle(colors.muted)
            } else {
                VStack(alignment: .trailing, spacing: 5) {
                    modelPicker(primary, caption: google ? (two ? "实例 1" : "Gemini") : (agent == .dsh ? "DSH" : "Claude"), enabled: included)
                    if google && two { modelPicker(.gemini, caption: "实例 2", enabled: included) }
                }
            }
        }.padding(.horizontal, 12).padding(.vertical, 7)
    }

    private func modelPicker(_ agent: Client, caption: String, enabled: Bool) -> some View {
        HStack(spacing: 6) {
            Text(caption).font(.system(size: 10.5, weight: .medium)).foregroundStyle(colors.quiet)
                .lineLimit(1).fixedSize().frame(width: 51, alignment: .trailing)
            Picker(agent.label, selection: Binding(get: { plan.model(for: agent) }, set: { plan.models[agent.rawValue] = $0 })) {
                ForEach(choices(agent), id: \.self) { id in
                    Text(RelayPlan.displayModel(id)).tag(id).disabled(available[agent]?.contains(id) == false)
                }
            }.labelsHidden().controlSize(.small).frame(width: 220).disabled(!enabled)
                .accessibilityLabel("\(caption) 模型与推理档位")
        }.frame(width: 277).fixedSize(horizontal: true, vertical: false)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                heading("项目权限")
                Spacer()
                Picker("项目权限", selection: $plan.access) {
                    ForEach(RelayPlan.Access.allCases, id: \.rawValue) { access in Text(access.title).tag(access) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 351)
                    .disabled(!plan.participants.contains(.codex))
            }
            if plan.access != .conversation {
                HStack {
                    Image(systemName: "folder")
                    Text(project.isEmpty ? "请选择任务目录" : project)
                        .font(.system(size: 12)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Button("选择目录…", action: chooseDirectory)
                }.foregroundStyle(colors.muted)
            }
            note(plan.access == .conversation ? "默认只传递会话内容。需要检查或修改代码时，请选择项目权限。" :
                    "只有 Codex 在指定项目里执行。其他成员会收到对话与执行成果，可以复核和提出修改请求。")
            HStack {
                Button("选择共享文件…", action: chooseFiles).controlSize(.small)
                note("可选。每轮重新读取所选文本，交给本次成员复核。")
            }
            ForEach(files, id: \.self) { file in
                HStack {
                    Text(file).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    ControlGlyph("xmark", "移除共享文件", size: 10) { files.removeAll { $0 == file } }
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            heading("停止条件")
            Spacer()
            Stepper("最多 \(plan.maxTurns) 轮", value: $plan.maxTurns,
                    in: ([.roundtable, .parallel].contains(plan.mode) ? plan.participants.count + 1 : 2)...12).fixedSize()
            Stepper("每轮 \(plan.minutesPerTurn) 分钟", value: $plan.minutesPerTurn, in: 1...60).fixedSize()
        }.font(.system(size: 12))
    }

    private func heading(_ value: String) -> some View {
        Text(value).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(colors.ink)
    }

    private func note(_ value: String) -> some View {
        Text(value).font(.system(size: 11.5)).foregroundStyle(colors.muted).fixedSize(horizontal: false, vertical: true)
    }

    private func chooseDirectory() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.prompt = "选择项目"
        if picker.runModal() == .OK, let url = picker.url { project = url.standardizedFileURL.path }
    }

    private func chooseFiles() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = true
        picker.prompt = "本次共享"
        if !project.isEmpty { picker.directoryURL = URL(fileURLWithPath: project, isDirectory: true) }
        if picker.runModal() == .OK {
            for url in picker.urls {
                let path = url.resolvingSymlinksInPath().standardizedFileURL.path
                if !files.contains(path) { files.append(path) }
            }
        }
    }

    private func start() {
        do {
            let path = plan.access == .conversation || project.isEmpty ? nil :
                URL(fileURLWithPath: project).resolvingSymlinksInPath().standardizedFileURL.path
            var selected = plan
            selected.projectPath = path
            selected.includeFiles = !files.isEmpty
            selected.sharedPaths = files.isEmpty ? nil : files
            let body = excerptMode ? try RelayExcerpt.assemble(goal: instruction, excerpts: quotes) : instruction
            try onStart(RelayDraft(title: subject, body: body, workspace: path, plan: selected))
            for member in selected.participants where member != .codex && !(selected.usesDesktop && member == .gemini) {
                UserDefaults.standard.set(selected.model(for: member), forKey: "workstation.model.\(member.rawValue)")
            }
        } catch { failure = error.localizedDescription }
    }
}

struct RelayStatusView: View {
    @ObservedObject var model: WorkstationModel
    @ObservedObject var team: TeamRelay
    let thread: ConversationThread
    let state: RelayCheckpoint
    @Environment(\.workstationPalette) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let turn = team.desktopTurn(for: thread.id) {
                HStack(spacing: 9) {
                    AgentAvatar(client: .gemini, diameter: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(turn.help == nil ? "等待 Gemini 桌面回信" : turn.sendAttempt == nil ? "等待 Gemini 后台就绪" : "Gemini 需要接管").font(.system(size: 12.5, weight: .semibold))
                        Text(turn.help ?? "核对任务，带回回复后继续。").font(.system(size: 11.5)).foregroundStyle(colors.muted)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 1)
                    Button("交接卡") { model.openGemini(turn) }
                        .buttonStyle(WorkstationButtonStyle(.primary, compact: true))
                    Button("暂停") { team.stop(thread.id) }
                        .buttonStyle(WorkstationButtonStyle(.secondary, compact: true))
                }
            } else if let activity = team.live[thread.id] {
                HStack(spacing: 9) {
                    AgentAvatar(client: activity.client, diameter: 30, active: true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(state.plan.name(activity.client)).font(.system(size: 12.5, weight: .semibold))
                            Text("第 \(activity.turn)/\(activity.limit) 轮").font(.system(size: 11)).foregroundStyle(colors.muted)
                            Text(activity.startedAt, style: .timer).monospacedDigit().font(.system(size: 11)).foregroundStyle(colors.quiet)
                        }
                        Text(activity.text).font(.system(size: 11.5)).foregroundStyle(colors.muted).lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    ProgressView().controlSize(.small)
                    Button("暂停") { team.stop(thread.id) }
                        .buttonStyle(WorkstationButtonStyle(.secondary, compact: true)).disabled(activity.stopping)
                }
                ProgressView(value: Double(activity.turn - 1), total: Double(activity.limit))
                    .progressViewStyle(.linear).controlSize(.mini).tint(colors.returnLine)
            } else {
                HStack(spacing: 7) {
                    Image(systemName: state.phase == .failed ? "exclamationmark.triangle" : "pause.circle")
                        .foregroundStyle(state.phase == .failed ? colors.danger : colors.warning)
                    Text(state.phase.title).font(.system(size: 12, weight: .semibold))
                    Text("\(state.turnCount) 轮已保存").font(.system(size: 11)).foregroundStyle(colors.muted)
                    Spacer(minLength: 4)
                    if [.paused, .failed].contains(state.phase) && state.lastPacketID == thread.latest.id && thread.root.templateId != "relay_review" {
                        Button("继续") { model.resumeRelay(thread) }
                            .buttonStyle(WorkstationButtonStyle(.primary, compact: true)).help("从中断的这一轮继续，保留已有成果")
                    }
                    if !state.isActive {
                        Button("重新分工") { model.openRelay(thread) }.buttonStyle(WorkstationButtonStyle(.secondary, compact: true))
                    }
                }
                if let reason = state.note {
                    Text(reason).font(.system(size: 11.5)).foregroundStyle(colors.muted).textSelection(.enabled).lineLimit(3)
                }
                if let next = state.next, [.paused, .failed].contains(state.phase) {
                    Text("下一位 \(state.plan.name(next)) · \(state.plan.access.title)" + (state.plan.projectPath.map { " · " + $0 } ?? ""))
                        .font(.system(size: 10.5)).lineLimit(1).truncationMode(.middle).foregroundStyle(colors.muted)
                }
            }
        }
        .padding(11)
        .background(colors.sidebar, in: RoundedRectangle(cornerRadius: 11))
        .padding(.horizontal, 14).padding(.vertical, 6)
    }
}
