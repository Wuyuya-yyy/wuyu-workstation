import AppKit
import ApplicationServices

/// Only counts Gemini activations and on-screen window IDs. A focus reference
/// is compared for identity; neither its text nor its application is recorded.
@MainActor
final class QuietFocusAudit {
    private let desktop = GeminiElement(AXUIElementCreateSystemWide())
    private let before: pid_t?
    private let focused: GeminiElement?
    private let normal: Set<CGWindowID>
    private let bundle = GeminiAccess.bundle
    private var activations: NSObjectProtocol?
    private var samples = 0
    private var switched = false
    private var popped = false
    private var changedField = false
    private var userSwitched = false
    private var observer: Task<Void, Never>?
    private var pids: Set<pid_t>

    init() {
        before = NSWorkspace.shared.frontmostApplication?.processIdentifier
        focused = desktop.node(kAXFocusedUIElementAttribute)
        let owners = Set(NSRunningApplication.runningApplications(withBundleIdentifier: GeminiAccess.bundle).map(\.processIdentifier))
        pids = owners
        normal = Self.visible(owners)
    }

    private static func visible(_ pids: Set<pid_t>) -> Set<CGWindowID> {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String:Any]] else { return [] }
        return Set(windows.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  window[kCGWindowLayer as String] as? Int == 0 else { return nil }
            return window[kCGWindowNumber as String] as? CGWindowID
        })
    }

    var ready: Bool {
        before != nil && focused != nil &&
        before == NSWorkspace.shared.frontmostApplication?.processIdentifier &&
        desktop.node(kAXFocusedUIElementAttribute) == focused &&
        !pids.isEmpty && normal.isEmpty && !pids.contains(before ?? 0)
    }

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        activations = nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] event in
            let activated = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let isGemini = activated?.bundleIdentifier == GeminiAccess.bundle
            let pid = activated?.processIdentifier
            MainActor.assumeIsolated {
                if isGemini { self?.switched = true }
                if !isGemini && pid != self?.before { self?.userSwitched = true }
            }
        }
        observer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.sample()
                do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
            }
        }
    }

    private func sample() {
        samples += 1
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier == bundle { switched = true }
        if let pid = front?.processIdentifier, pid != before && !pids.contains(pid) { userSwitched = true }
        if samples % 8 == 0 {
            pids.formUnion(NSRunningApplication.runningApplications(withBundleIdentifier: bundle).map(\.processIdentifier))
        }
        if !Self.visible(pids).subtracting(normal).isEmpty { popped = true }
        if let focused, let field = desktop.node(kAXFocusedUIElementAttribute), focused != field { changedField = true }
    }

    @discardableResult
    func finish() -> Bool {
        sample()
        observer?.cancel()
        if let activations { NSWorkspace.shared.notificationCenter.removeObserver(activations) }
        activations = nil
        let kept = before != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier == before
        let same = focused != nil && focused == desktop.node(kAXFocusedUIElementAttribute)
        print("samples", samples, "Gemini activation", switched, "new on-screen windows", popped,
              "original frontmost", kept, "other switch", userSwitched,
              "focus available", focused != nil, "same focus", same, "field changed", changedField)
        return samples > 0 && !switched && !popped && !userSwitched && kept && same && !changedField
    }
}
