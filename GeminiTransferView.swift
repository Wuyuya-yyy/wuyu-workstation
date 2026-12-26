import AppKit
import SwiftUI

struct GeminiTransferView: View {
    @ObservedObject var model: WorkstationModel
    @ObservedObject var team: TeamRelay
    @ObservedObject var turn: GeminiTurn
    @Environment(\.workstationPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editingReply: Bool
    @State private var feedback: String?
    @State private var error = false
    private var active: Bool { team.desktopTurns[turn.threadID]?.id == turn.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                AgentAvatar(client: .gemini, diameter: 41)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Gemini 桌面交接").font(.system(size: 16, weight: .semibold))
                    Text(turn.title).font(.system(size: 12)).lineLimit(1).foregroundStyle(p.muted)
                }
                Spacer()
                Text("第 \(turn.number) 轮").font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .foregroundStyle(p.returnLine).background(p.successWash, in: Capsule())
            }.padding(.horizontal, 21).frame(height: 72)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let help = turn.help {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("自动交接需要处理", systemImage: "exclamationmark.circle.fill")
                                .font(.system(size: 13, weight: .semibold))
                            Text(help).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Button(turn.sendAttempt == nil ? "重试自动交接" : "只检查原窗口") {
                                    do { try team.retryDesktop(turn); model.sheet = nil }
                                    catch { self.error = true; feedback = error.localizedDescription }
                                }.buttonStyle(WorkstationButtonStyle(.secondary, compact: true))
                                    .disabled(!active || !turn.canRetry)
                                if turn.sendAttempt != nil {
                                    Text("不会重复发送").font(.system(size: 11)).foregroundStyle(p.muted)
                                }
                            }
                        }.foregroundStyle(p.warning).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                         .background(p.warningWash, in: RoundedRectangle(cornerRadius: 10))
                    }
                    HStack {
                        Text(turn.sendAttempt == nil ? "1   核对要交出的内容" : "1   本轮交接内容").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        if turn.sendAttempt == nil {
                            Button("恢复原稿") { turn.outgoing = turn.initialMessage }
                                .buttonStyle(.plain).foregroundStyle(p.muted).disabled(turn.outgoing == turn.initialMessage)
                        }
                    }
                    if turn.sendAttempt == nil {
                        editor($turn.outgoing, title: "交给 Gemini 的文字", height: turn.help == nil ? 186 : 106)
                        HStack(spacing: 9) {
                            Button { copy(open: true) } label: {
                                Label("复制并打开 Gemini", systemImage: "arrow.up.forward.app")
                            }.buttonStyle(WorkstationButtonStyle(.primary, compact: true))
                            Button("仅复制") { copy(open: false) }.buttonStyle(WorkstationButtonStyle(.secondary, compact: true))
                            Spacer()
                            Text("\(turn.outgoing.count) 字").monospacedDigit().foregroundStyle(p.quiet)
                        }.disabled(!active || turn.outgoing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Text("请在 Gemini 新对话里粘贴并发送。上方编辑只影响复制的文字，不改动原会话。")
                            .foregroundStyle(p.muted).font(.system(size: 11.5))
                    } else {
                        DisclosureGroup("查看任务全文 · \(turn.initialMessage.count) 字") {
                            Text(turn.initialMessage).font(.system(size: 12.5)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                        }
                        .font(.system(size: 12, weight: .medium)).padding(11)
                        .background(p.field, in: RoundedRectangle(cornerRadius: 9))
                        HStack {
                            Button("查看 Gemini") {
                                if let url = Client.gemini.resolvedAppURL() { NSWorkspace.shared.open(url) }
                            }.buttonStyle(WorkstationButtonStyle(.secondary, compact: true))
                            Text("若已收到答案，可在下方补录本轮回信。").font(.system(size: 11.5)).foregroundStyle(p.muted)
                        }
                    }
                    Divider()
                    HStack {
                        Text("2   带回 Gemini 的回复").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Text("⌘V  粘贴").foregroundStyle(p.quiet)
                    }
                    editor($turn.response, title: "粘贴 Gemini 回复").focused($editingReply)
                    Text("项目权限为「\(turn.access.title)」。确认后按原计划继续，自动轮次使用所选服务额度。")
                        .font(.system(size: 11.5)).foregroundStyle(p.muted)
                }.padding(.horizontal, 21).padding(.vertical, 17)
            }
            Divider()
            HStack(spacing: 10) {
                Text(!active ? "交接已结束或暂停。" : feedback ?? (turn.sendAttempt == nil ? "仅在你点击时复制，不自动发送。" : "核对回信后再继续。"))
                    .font(.system(size: 11)).foregroundStyle(error ? p.danger : p.muted).lineLimit(3)
                Spacer(minLength: 1)
                Button(active ? "稍后处理" : "关闭") { dismiss() }
                    .buttonStyle(WorkstationButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button(turn.nextLabel) {
                    do { try team.submit(turn); model.sheet = nil }
                    catch { self.error = true; feedback = error.localizedDescription }
                }.buttonStyle(WorkstationButtonStyle(.primary))
                    .disabled(!active || turn.response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(.horizontal, 18).frame(minHeight: 60)
        }
        .font(.system(size: 12)).foregroundStyle(p.ink).background(p.canvas).tint(p.accent)
        .frame(width: min(650, max(490, (NSScreen.main?.visibleFrame.width ?? 900) - 54)),
               height: min(turn.sendAttempt == nil ? 646 : 576, max(400, (NSScreen.main?.visibleFrame.height ?? 850) - 96)))
        .onAppear { if turn.copiedText != nil { editingReply = true } }
    }

    private func editor(_ binding: Binding<String>, title: String, height: CGFloat = 126) -> some View {
        TextEditor(text: binding).font(.system(size: 13)).scrollContentBackground(.hidden)
            .padding(8).frame(height: height)
            .background(p.field, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(p.line).allowsHitTesting(false))
            .accessibilityLabel(title).disabled(!active)
    }

    private func copy(open: Bool) {
        guard active, model.copy(turn.outgoing) else {
            error = true
            feedback = "无法复制，请检查交接状态。"
            return
        }
        turn.didCopy()
        error = false
        editingReply = true
        feedback = "已复制，等待你在 Gemini 确认发送。"
        if open, Client.gemini.resolvedAppURL().map({ NSWorkspace.shared.open($0) }) != true {
            error = true
            feedback = "已复制。请打开 Gemini 或在设置里检查客户端绑定。"
        }
    }
}
