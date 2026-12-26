import AppKit
import ApplicationServices
import Security

/// Only talk to the signed, independent Gemini app. This bridge never uses
/// browser cookies, local conversation databases, an API key or a global event tap.
struct GeminiElement: Equatable {
    let raw: AXUIElement
    init(_ raw: AXUIElement) { self.raw = raw }
    static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.raw, rhs.raw) }

    func read(_ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(raw, key as CFString, &result) == .success else { return nil }
        return result
    }

    func text(_ key: String) -> String { read(key) as? String ?? "" }
    func flag(_ key: String) -> Bool { (read(key) as? NSNumber)?.boolValue == true }
    func nodes(_ key: String) -> [Self] { (read(key) as? [AXUIElement] ?? []).map(Self.init) }
    func node(_ key: String) -> Self? {
        guard let ref = read(key), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return Self(ref as! AXUIElement)
    }

    var role: String { text(kAXRoleAttribute) }
    var children: [Self] { nodes(kAXChildrenAttribute) }
    var enabled: Bool { flag(kAXEnabledAttribute) }
    func supports(_ key: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(raw, key as CFString, &settable) == .success && settable.boolValue
    }
}

enum GeminiAccess {
    static let identity = "anchor apple generic and identifier \"\(bundle)\" and certificate leaf[subject.OU] = \"EQHXZ8M8AV\""
    static let bundle = "com.google.GeminiMacOS"
    static func verified(_ pid: pid_t) -> Bool {
        var guest: SecCode?
        var requirement: SecRequirement?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess,
              let guest,
              SecRequirementCreateWithString(identity as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(guest, [], requirement) == errSecSuccess
    }

    static func app(_ pid: pid_t) -> GeminiElement? {
        guard AXIsProcessTrusted(), verified(pid) else { return nil }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 1.5)
        return GeminiElement(element)
    }
}

extension GeminiElement {
    func press() -> Bool {
        AXUIElementPerformAction(raw, kAXPressAction as CFString) == .success
    }

    var newWindowMenuItem: Self? {
        let files = node(kAXMenuBarAttribute)?.children.filter { ["文件", "File", "檔案"].contains($0.text(kAXTitleAttribute)) } ?? []
        guard files.count == 1 else { return nil }
        let options = files[0].children.first?.children.filter {
            $0.role == kAXMenuItemRole && $0.enabled &&
                ["新窗口", "新視窗", "New Window"].contains($0.text(kAXTitleAttribute))
        } ?? []
        return options.count == 1 ? options[0] : nil
    }
}

extension GeminiElement {
    var identifier: String { text(kAXIdentifierAttribute) }
    var label: String { text(kAXDescriptionAttribute) }

    func replacingText(with value: String) -> Bool {
        AXUIElementSetAttributeValue(raw, kAXValueAttribute as CFString, value as CFString) == .success
    }

    /// Search native controls in a single detached window. Never traverse
    /// browser content, sidebars, history or another document.
    func controls(depth: Int = 7, budget: Int = 128) -> [Self] {
        var result: [Self] = []
        var stack: [(Self,Int)] = [(self, 0)]
        while let (node, n) = stack.popLast(), result.count < budget {
            let role = node.role
            if [kAXOutlineRole, kAXTableRole, "AXWebArea", kAXListRole, kAXRowRole].contains(role) { continue }
            result.append(node)
            if n < depth && [kAXWindowRole, kAXGroupRole, kAXScrollAreaRole, kAXToolbarRole, kAXSplitGroupRole].contains(role) {
                stack += node.children.prefix(48).reversed().map { ($0,n+1) }
            }
        }
        return result
    }

    var editor: Self? {
        let nodes = controls()
        let inputs = nodes.filter { $0.role == kAXTextAreaRole && $0.supports(kAXValueAttribute) }
        guard inputs.count == 1, let prompt = inputs.first,
              ["问问 Gemini", "Ask Gemini", "詢問 Gemini", "問問 Gemini"].contains(prompt.label),
              nodes.contains(where: { $0.identifier == "chat-input-mode-ask" && $0.flag("AXSelected") }),
              !nodes.contains(where: { $0.identifier == "codeModeExitButton" }) else { return nil }
        return prompt
    }
}

extension GeminiAccess {
    /// Launch only a verified Google app. No login, account switching or
    /// permission prompt is driven by the workstation.
    @MainActor
    static func process() async throws -> pid_t {
        guard AXIsProcessTrusted() else { throw DesktopIssue.permission }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        if running.count == 1, let client = running.first { return client.processIdentifier }
        guard running.isEmpty, let url = Client.gemini.resolvedAppURL(),
              Bundle(url: url)?.bundleIdentifier == bundle else { throw DesktopIssue.unavailable }
        var binary: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &binary) == errSecSuccess, let binary,
              SecRequirementCreateWithString(identity as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecStaticCodeCheckValidity(binary, [], requirement) == errSecSuccess else {
            throw DesktopIssue.identity
        }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        guard let process = try? await NSWorkspace.shared.openApplication(at: url, configuration: options) else {
            throw DesktopIssue.unavailable
        }
        return process.processIdentifier
    }
}

extension GeminiElement {
    static let blankTitles: Set<String> = ["New chat", "New Chat", "发起新对话", "新對話", "發起新對話", "發起對話"]
    var blank: Bool { Self.blankTitles.contains(text(kAXTitleAttribute)) }
    func matchingComposer(_ desired: String) -> Self? {
        guard blank, let editor, let value = editor.read(kAXValueAttribute) as? String,
              value == desired, editor.node(kAXWindowAttribute) == self else { return nil }
        let content = children.first?.children ?? []
        guard content.count == 1, content[0].role == kAXScrollAreaRole else { return nil }
        let children = content[0].children
        let known = Set(["tab_stop_model_selector", "mic_button", "send_button", "stc_button", "chat-input-mode-toggle"])
        let actions = Set(["附加","共享屏幕","Attach","Attach files","Share screen","附加檔案","分享螢幕","新增檔案"])
        guard children.allSatisfy({ node in
            if node.role == kAXScrollAreaRole { return node.children.contains(editor) }
            if known.contains(node.identifier) { return true }
            return node.role == kAXButtonRole && actions.contains(node.label)
        }) else { return nil }
        return editor
    }
    var submitControl: Self? {
        let buttons = controls().filter {
            $0.identifier == "send_button" && $0.role == kAXButtonRole &&
                ["提交","Submit","Send","发送","傳送"].contains($0.label) && $0.enabled
        }
        return buttons.count == 1 ? buttons[0] : nil
    }

    /// Locate the reply by message row inside the window we created. The
    /// first row must still be the question we submitted. Never ask for text
    /// from another row, a sidebar, a draft or a different conversation.
    private func messageRows() -> [Self] {
        let tables = children.first?.children.filter { $0.role == kAXScrollAreaRole } ?? []
        for table in tables {
            guard let content = table.children.first, content.role == kAXGroupRole else { continue }
            let rows = content.children.filter { $0.role == kAXRowRole }
            if !rows.isEmpty { return rows }
        }
        return []
    }

    private var messageContent: [Self] {
        children.first?.children.first?.children ?? []
    }

    private func matchesQuestion(_ row: Self, request: DesktopRequest) -> Bool {
        guard let header = row.messageContent.first, header.role == "AXHeading" else { return false }
        let text = header.label
        return text.contains(request.begin) && text.contains(request.end) && text.contains("无语工作站")
    }

    func replySnapshot(for request: DesktopRequest) -> DesktopSnapshot {
        let rows = messageRows()
        let buttons = controls().filter { $0.role == kAXButtonRole }
        let generating = buttons.contains {
            ["stop_button", "stop_response_button"].contains($0.identifier) ||
            ["停止回答","停止回覆","Stop response","Stop generating","停止生成"].contains($0.label)
        }
        guard let question = rows.first else { return DesktopSnapshot(generating: generating) }
        guard matchesQuestion(question, request: request), rows.count <= 4 else {
            return DesktopSnapshot(changed: true)
        }
        guard rows.count > 1 else { return DesktopSnapshot(generating: generating) }
        var texts = [String]()
        var finished = false
        var todo = rows[1].messageContent.reversed().map { ($0, 0) }
        var nodes = 0, bytes = 0
        while let (node, depth) = todo.popLast() {
            nodes += 1
            guard nodes < 720, depth <= 20 else { return DesktopSnapshot() }
            let role = node.role
            if [kAXToolbarRole, kAXOutlineRole, "AXBrowser", kAXMenuRole, kAXTextFieldRole,
                kAXTableRole, "AXWebArea", "AXLink"].contains(role) { continue }
            // Gemini exposes rich text with code as one accessible button:
            // AXDescription carries the Markdown, while AXValue can contain
            // an attachment placeholder instead of the source. Never press it.
            if depth == 0 && [kAXButtonRole,kAXGroupRole,kAXStaticTextRole,kAXTextAreaRole].contains(role) {
                let markdown = node.label
                if markdown.contains(request.begin) || markdown.contains(request.end) {
                    guard markdown.utf8.count <= BridgeStore.maxBodyBytes + 2048 else { return DesktopSnapshot() }
                    texts.append(markdown)
                    continue
                }
            }
            if role == kAXButtonRole || role == kAXMenuButtonRole {
                if ["thumb-up-unselected","thumb-down-unselected","copy-button"].contains(node.identifier) ||
                    ["复制回答","複製回覆","Copy response","答得好","Good response","重新生成","Regenerate"].contains(node.label) {
                    finished = true
                }
                continue
            }
            if role == kAXTextAreaRole && node.supports(kAXValueAttribute) { continue }
            let kids = node.children
            if role == kAXStaticTextRole || role == kAXTextAreaRole || role == "AXHeading" ||
               (role == kAXGroupRole && kids.isEmpty) {
                for attribute in [kAXDescriptionAttribute,kAXValueAttribute,kAXTitleAttribute] {
                    let value = node.text(attribute)
                    if !value.isEmpty {
                        bytes += value.utf8.count
                        guard bytes <= 2_097_152 else { return DesktopSnapshot() }
                        texts.append(value)
                        break
                    }
                }
            } else {
                if kids.count > 400 { return DesktopSnapshot() }
                todo += kids.reversed().map { ($0,depth+1) }
            }
        }
        return DesktopSnapshot(fragments: texts, generating: generating, finished: finished)
    }

    /// A successful send may create a conversation in Gemini's own history.
    /// Only close its detached window, after the workstation has saved the reply.
    func closeIfUntouched(_ request: DesktopRequest) {
        let nodes = controls()
        let inputs = nodes.filter { $0.role == kAXTextAreaRole && $0.supports(kAXValueAttribute) }
        guard inputs.count == 1, let editor = inputs.first,
              editor.read(kAXValueAttribute) as? String == "",
              !nodes.contains(where: { $0.identifier == "send_button" || $0.identifier == "stop_button" }),
              messageRows().count == 4 else { return }
        let current = replySnapshot(for: request)
        guard current.finished, !current.generating, !current.changed,
              current.matched(request) != nil, editor.read(kAXValueAttribute) as? String == "" else { return }
        _ = node(kAXCloseButtonAttribute)?.press()
    }
}

/// AX calls can block, so all window handles live on this actor, not on the UI
/// thread. One operation at a time also makes new-window identity unambiguous.
actor NativeGeminiDesktop: GeminiDesktopChannel {
    static let shared = NativeGeminiDesktop()
    private struct Session {
        let pid: pid_t
        let application: GeminiElement
        let window: GeminiElement
        let opened: TimeInterval
        var verified = false
        var alive: Bool { application.nodes(kAXWindowsAttribute).contains(window) }
    }

    private var sessions = [UUID: Session]()
    private var busy = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func newSession() async throws -> Session {
        let pid = try await GeminiAccess.process()
        guard let root = GeminiAccess.app(pid) else { throw DesktopIssue.identity }
        for _ in 0..<40 {
            try Task.checkCancellation()
            if let action = root.newWindowMenuItem {
                guard let listing = root.read(kAXWindowsAttribute) as? [AXUIElement] else { throw DesktopIssue.newWindow }
                let previous = listing.map(GeminiElement.init)
                guard action.press() else { throw DesktopIssue.newWindow }
                for _ in 0..<44 {
                    try await Task.sleep(for: .milliseconds(160))
                    let candidates = root.nodes(kAXWindowsAttribute).filter { !previous.contains($0) }
                    if candidates.count > 1 { throw DesktopIssue.newWindow }
                    guard let win = candidates.first, win.matchingComposer("") != nil else { continue }
                    try await Task.sleep(for: .milliseconds(200))
                    guard root.nodes(kAXWindowsAttribute).filter({ !previous.contains($0) }) == [win],
                          win.matchingComposer("") != nil, win.submitControl == nil else { throw DesktopIssue.unsafeInput }
                    return Session(pid: pid, application: root, window: win, opened: now)
                }
                throw DesktopIssue.unsafeInput
            }
            try await Task.sleep(for: .milliseconds(160))
        }
        throw DesktopIssue.newWindow
    }

    func exchange(_ request: DesktopRequest, beforeSubmit: @MainActor @Sendable () throws -> Void,
                  progress: @MainActor @Sendable (DesktopStep) -> Void) async throws -> String {
        guard AXIsProcessTrusted() else { throw DesktopIssue.permission }
        let deadline = now + request.timeout
        if busy { await progress(.queued) }
        while busy {
            guard now < deadline else { throw DesktopIssue.timeout }
            try await Task.sleep(for: .milliseconds(240))
        }
        busy = true
        defer { busy = false }
        try Task.checkCancellation()
        guard now < deadline else { throw DesktopIssue.timeout }
        sessions = sessions.filter { now - $0.value.opened < 86_400 }
        let session: Session
        if request.resuming {
            await progress(.reconnecting)
            guard let original = sessions[request.id], GeminiAccess.verified(original.pid), original.alive else {
                throw DesktopIssue.notFound
            }
            session = original
        } else {
            guard sessions[request.id] == nil else { throw DesktopIssue.unknownDelivery }
            let prompt = request.prompt
            guard prompt.utf8.count <= BridgeStore.maxBodyBytes else { throw DesktopIssue.tooLarge }
            await progress(.opening)
            session = try await newSession()
            try Task.checkCancellation()
            await progress(.composing)
            let win = session.window
            guard session.alive, let input = win.matchingComposer(""), input.replacingText(with: prompt) else {
                throw DesktopIssue.unsafeInput
            }
            var pressed = false
            defer {
                if !pressed, session.alive, let editor = win.matchingComposer(prompt) {
                    if editor.replacingText(with: ""), win.matchingComposer("") != nil {
                        _ = win.node(kAXCloseButtonAttribute)?.press()
                    }
                }
            }
            for _ in 0..<16 {
                try await Task.sleep(for: .milliseconds(140))
                guard session.alive, input.text(kAXValueAttribute) == prompt else { throw DesktopIssue.changed }
                guard win.submitControl != nil else { continue }
                guard win.matchingComposer(prompt) == input, now < deadline else { throw DesktopIssue.changed }
                try await beforeSubmit()
                try Task.checkCancellation()
                // Last read is on the exact window and editor set above. Never
                // fall back to Return, global keyboard focus, or pointer position.
                guard session.alive, win.matchingComposer(prompt) == input, let submit = win.submitControl,
                      submit.node(kAXWindowAttribute) == win, input.text(kAXValueAttribute) == prompt else {
                    throw DesktopIssue.changed
                }
                try Task.checkCancellation()
                sessions[request.id] = session
                pressed = true
                guard submit.press() else { throw DesktopIssue.unknownDelivery }
                await progress(.submitted)
                break
            }
            guard pressed else { throw DesktopIssue.unsupported }
        }
        var gate = DesktopReceiptGate()
        var stage: DesktopStep?
        var idleSince: TimeInterval?
        var missingSince: TimeInterval?
        while now < deadline {
            try await Task.sleep(for: .milliseconds(430))
            guard session.alive else { throw DesktopIssue.notFound }
            let snapshot = session.window.replySnapshot(for: request)
            let raw = snapshot.matched(request)
            if snapshot.changed {
                if let since = missingSince, now - since >= 1.3 { throw DesktopIssue.changed }
                if missingSince == nil { missingSince = now }
            } else { missingSince = nil }
            let finished = !snapshot.generating && snapshot.finished
            if let answer = gate.observe(raw, finished: finished, at: now) {
                sessions[request.id]?.verified = true
                return answer
            }
            let next: DesktopStep? = raw != nil ? .checking : (snapshot.generating ? .generating : nil)
            if let next, next != stage { await progress(next); stage = next }
            if finished && raw == nil {
                if let since = idleSince, now - since > 5 { throw DesktopIssue.incomplete }
                if idleSince == nil { idleSince = now }
            } else { idleSince = nil }
        }
        throw DesktopIssue.timeout
    }

    func release(_ id: UUID) async {
        guard let session = sessions.removeValue(forKey: id),
              session.verified, session.alive, GeminiAccess.verified(session.pid) else { return }
        let token = DesktopRequest(id: id, text: "", timeout: 0, resuming: true)
        session.window.closeIfUntouched(token)
    }
}

extension NativeGeminiDesktop {
    /// No send action is taken during connection tests.
    func checkComposer() async throws {
        guard AXIsProcessTrusted() else { throw DesktopIssue.permission }
        guard !busy else { throw BridgeError("当前有交接正在进行，请稍后检测。") }
        busy = true
        defer { busy = false }
        let session = try await newSession()
        let win = session.window
        let text = "无语工作站 · 本机输入测试\n这段文字不会发送。"
        guard let editor = win.matchingComposer(""), editor.replacingText(with: text) else { throw DesktopIssue.unsafeInput }
        defer {
            if session.alive, let ownEditor = win.matchingComposer(text), ownEditor.replacingText(with: ""),
               ownEditor.text(kAXValueAttribute).isEmpty, win.blank {
                _ = win.node(kAXCloseButtonAttribute)?.press()
            }
        }
        for _ in 0..<15 {
            try await Task.sleep(for: .milliseconds(145))
            guard session.alive else { throw DesktopIssue.changed }
            if let submit = win.submitControl, win.matchingComposer(text) == editor, submit.node(kAXWindowAttribute) == win {
                return
            }
        }
        throw DesktopIssue.unsupported
    }
}
