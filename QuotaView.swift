import SwiftUI
import AppKit

@MainActor
final class QuotaMonitor: ObservableObject {
    enum Reading {
        case loading, ready([QuotaWindow], Date), failed(String)
    }
    @Published private(set) var readings: [Client: Reading] = [:]
    private var requests = [Client: Task<Void, Never>]()
    private let transport: NativeAgentTransport

    init(transport: NativeAgentTransport = NativeAgentTransport()) { self.transport = transport }

    func refresh(_ source: Client) {
        guard requests[source] == nil,
              source == .codex || (source == .antigravity && GoogleRoute.saved() == .antigravity) else { return }
        readings[source] = .loading
        requests[source] = Task { @MainActor [weak self, transport] in
            do {
                let limits = try await transport.quota(for: source)
                guard !Task.isCancelled else { return }
                self?.readings[source] = .ready(limits, Date())
            } catch {
                guard !Task.isCancelled else { return }
                self?.readings[source] = .failed(error.localizedDescription)
            }
            self?.requests[source] = nil
        }
    }

    func clear() {
        for task in requests.values { task.cancel() }
        requests = [:]
        readings = [:]
    }
}

struct QuotaView: View {
    @ObservedObject var monitor: QuotaMonitor
    let back: () -> Void
    let close: () -> Void
    let resize: (CGFloat) -> Void
    @Environment(\.workstationPalette) private var p
    @AppStorage(GoogleRoute.key) private var route = GoogleRoute.antigravity

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                ControlGlyph("chevron.left", "回到接力看板", size: 13, action: back)
                Text("运行端额度").font(.system(size: 15, weight: .semibold))
                Spacer()
                if !monitor.readings.isEmpty {
                    Button("清除读数") { monitor.clear() }.buttonStyle(.plain)
                        .font(.system(size: 11.5)).foregroundStyle(p.muted)
                }
                ControlGlyph("xmark", "关闭看板", size: 12, action: close).keyboardShortcut(.cancelAction)
            }.frame(height: 52).padding(.horizontal, 13)
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    provider(.codex)
                    if route == .desktop {
                        HStack(spacing: 10) {
                            AgentAvatar(client: .gemini, diameter: 31)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Gemini 桌面端").font(.system(size: 13, weight: .semibold))
                                Text("请在客户端查看，反重力已停用。").font(.system(size: 11)).foregroundStyle(p.muted)
                            }
                            Spacer(minLength: 0)
                        }.padding(13).background(p.surface, in: RoundedRectangle(cornerRadius: 13))
                    } else { provider(.antigravity) }
                    Text("点查询才会联系对应的官方运行端。只显示可用窗口与重置时间，读数保存在本次运行的内存里。DSH 余额请在原服务查看。")
                        .lineSpacing(3).font(.system(size: 11.5)).foregroundStyle(p.muted)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
                }.padding(.horizontal, 14).padding(.bottom, 17)
                 .onGeometryChange(for: CGFloat.self) { min(600, ceil($0.size.height + 54)) } action: { resize($0) }
            }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private func provider(_ client: Client) -> some View {
        let reading = monitor.readings[client]
        let busy = if case .loading = reading { true } else { false }
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                AgentAvatar(client: client, diameter: 31)
                VStack(alignment: .leading, spacing: 2) {
                    Text(client == .codex ? "Codex" : "Antigravity").font(.system(size: 13, weight: .semibold))
                    if case .ready(_, let date) = reading {
                        Text("查询于 \(date.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 11)).foregroundStyle(p.muted)
                    } else {
                        Text(client == .codex ? "Codex CLI" : "Gemini 与第三方模型组")
                            .font(.system(size: 11)).foregroundStyle(p.muted)
                    }
                }
                Spacer(minLength: 0)
                Button { monitor.refresh(client) } label: {
                    Label(busy ? "查询中" : reading == nil ? "查询" : "刷新", systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 9).frame(height: 26)
                        .foregroundStyle(p.returnLine).background(p.successWash, in: Capsule())
                }.buttonStyle(.plain).disabled(busy)
            }
            if case .ready(let windows, _) = reading {
                TimelineView(.periodic(from: .now, by: 30)) { tick in
                    VStack(spacing: 12) {
                        ForEach(Array(windows.enumerated()), id: \.offset) { _, window in
                            bar(window, now: tick.date)
                        }
                    }
                }
            }
            if case .failed(let error) = reading {
                Text(error).font(.system(size: 11.5)).foregroundStyle(p.warning)
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(13).background(p.surface, in: RoundedRectangle(cornerRadius: 13))
    }

    private func bar(_ window: QuotaWindow, now: Date) -> some View {
        let expired = window.expired(at: now)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(window.label)
                Spacer(minLength: 2)
                Text(expired ? "已过重置时间，请刷新" : "剩余 \(window.balance.text)")
                    .foregroundStyle(expired ? p.muted : p.ink).monospacedDigit().fontWeight(.medium)
            }.font(.system(size: 12))
            if !expired, case .percent(let value) = window.balance {
                let color = value <= 10 ? p.danger : value <= 30 ? p.warning : p.returnLine
                ProgressView(value: value, total: 100).progressViewStyle(.linear).tint(color).controlSize(.small)
                    .accessibilityLabel("\(window.label) 剩余额度")
            }
            if !expired, let date = window.resets {
                Text("\(date.formatted(.dateTime.month().day().hour().minute())) 重置")
                    .font(.system(size: 10.5)).foregroundStyle(p.muted)
            }
        }
    }
}
