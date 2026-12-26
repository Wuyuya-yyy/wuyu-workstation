import AppKit
import ApplicationServices
import Foundation

/// Quiet mode never sends an application launch, open-window, raise, or
/// activation event. Only a verified, hidden native chat can be a target.
extension GeminiElement {
    var primaryChatPane: Self? {
        guard role == kAXWindowRole, let main = children.first, main.role == kAXGroupRole,
              let split = main.children.first, split.role == kAXSplitGroupRole,
              let pane = split.children.last, pane.role == kAXGroupRole else { return nil }
        return pane
    }

    func backgroundComposer(_ wanted: String) -> Self? {
        guard let pane = primaryChatPane else { return nil }
        let contents = pane.children
        guard contents.count == 1, let area = contents.first, area.role == kAXScrollAreaRole else { return nil }
        let row = area.children
        let fields = row.filter { $0.role == kAXScrollAreaRole }.flatMap(\.children)
        guard fields.count == 1, let field = fields.first, field.role == kAXTextAreaRole,
              field.supports(kAXValueAttribute), field.node(kAXWindowAttribute) == self,
              (!wanted.isEmpty || (field.read(kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue == 0),
              field.read(kAXValueAttribute) as? String == wanted,
              ["问问 Gemini","Ask Gemini","詢問 Gemini","問問 Gemini"].contains(field.label) else { return nil }
        let identifiers = Set(["tab_stop_model_selector", "mic_button", "send_button", "stc_button", "chat-input-mode-toggle"])
        let labels = Set(["附加","共享屏幕","Attach","Attach files","Share screen","附加檔案","分享螢幕","新增檔案"])
        guard row.contains(where: { $0.identifier == "chat-input-mode-toggle" &&
            $0.children.contains(where: { $0.identifier == "chat-input-mode-ask" && $0.flag("AXSelected") }) }),
            row.allSatisfy({ node in
                if node.role == kAXScrollAreaRole { return node.children == [field] }
                if node.role == kAXStaticTextRole { return true }
                if identifiers.contains(node.identifier) { return true }
                return node.role == kAXButtonRole && labels.contains(node.label)
            }) else { return nil }
        return field
    }
}

enum QuietGemini {
    static func allowed(front: Bool?, hidden: Bool?, visible: Bool, windowRole: String) -> Bool {
        front == false && hidden == true && !visible && windowRole == kAXWindowRole
    }

    @MainActor static func runningPID() throws -> pid_t {
        guard AXIsProcessTrusted() else { throw DesktopIssue.permission }
        let clients = NSRunningApplication.runningApplications(withBundleIdentifier: GeminiAccess.bundle)
        guard clients.count == 1, let proc = clients.first, proc.isFinishedLaunching, proc.isHidden, !proc.isActive,
              NSWorkspace.shared.frontmostApplication?.processIdentifier != proc.processIdentifier else {
            throw DesktopIssue.notPrepared
        }
        return proc.processIdentifier
    }
    static func onscreen(_ pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return true }
        return list.contains { element in
            (element[kCGWindowOwnerPID as String] as? pid_t) == pid &&
            (element[kCGWindowLayer as String] as? Int) == 0
        }
    }
    static func hidden(pid: pid_t, app: GeminiElement, window: GeminiElement) -> Bool {
        allowed(front: (app.read(kAXFrontmostAttribute) as? NSNumber)?.boolValue,
                hidden: (app.read(kAXHiddenAttribute) as? NSNumber)?.boolValue,
                visible: onscreen(pid), windowRole: window.role)
    }
}

extension GeminiElement {
    /// The toolbar command clears only our completed conversation from view.
    /// It is not File → New Window. Other toolbar items sometimes share this
    /// label, so the native identifier and window identity are mandatory.
    func resetBackgroundChat(_ request: DesktopRequest, pid: pid_t, app: GeminiElement) -> Bool {
        guard let pane = primaryChatPane, app.nodes(kAXWindowsAttribute).contains(self),
              QuietGemini.hidden(pid: pid, app: app, window: self) else { return false }
        let status = replySnapshot(for: request)
        guard status.finished, !status.changed, !status.generating,
              status.matched(request) != nil else { return false }
        let buttons = children.filter { $0.role == kAXToolbarRole }.flatMap { $0.controls(depth: 5) }.filter {
            $0.role == kAXButtonRole && $0.identifier == "newChat_button" && $0.node(kAXWindowAttribute) == self &&
                $0.enabled && Self.blankTitles.contains($0.label)
        }
        let contents = pane.children
        let identifiers: Set<String> = ["tab_stop_model_selector","mic_button","stc_button"]
        let labels: Set<String> = ["附加","共享屏幕","Attach","Attach files","Share screen","附加檔案","分享螢幕","新增檔案"]
        guard contents.count(where: { $0.role == kAXScrollAreaRole }) == 2,
              contents.allSatisfy({ part in
                  part.role == kAXScrollAreaRole || (part.role == kAXButtonRole &&
                      (identifiers.contains(part.identifier) || labels.contains(part.label)))
              }) else { return false }
        let editors = contents.filter { $0.role == kAXScrollAreaRole }.flatMap { $0.children }
            .filter { $0.role == kAXTextAreaRole && $0.supports(kAXValueAttribute) }
        guard buttons.count == 1, editors.count == 1, let field = editors.first,
              field.read(kAXValueAttribute) as? String == "",
              !pane.controls().contains(where: { $0.identifier == "send_button" || $0.identifier == "stop_button" }),
              field.read(kAXValueAttribute) as? String == "",
              QuietGemini.hidden(pid: pid, app: app, window: self) else { return false }
        return buttons[0].press()
    }
}

/// Window identity spans processes. A second workstation or a connection
/// check must not replace a draft between verification and submission.
final class QuietGeminiLease {
    private let descriptor: Int32
    init(directory: URL = FileManager.default.temporaryDirectory) throws {
        let file = directory.appendingPathComponent("wuyu-gemini-background.lock")
        let fd = open(file.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw DesktopIssue.occupied }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw DesktopIssue.occupied
        }
        descriptor = fd
    }
    deinit { close(descriptor) }
}
