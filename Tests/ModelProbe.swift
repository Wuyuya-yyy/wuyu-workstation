import Darwin
import Foundation

/// Explicit configuration checks only. --quota queries official usage endpoints
/// without printing balances, subscription details, identities or raw responses.
@main struct ModelProbe {
    static func main() async {
        let runtime = NativeAgentTransport(timeLimit: 35)
        var failed = 0
        for client in [Client.antigravity, .dsh] {
            do {
                let catalog = try await runtime.catalog(for: client)
                let preferred = client == .dsh ? ["deepseek-v4-flash-high", "deepseek-v4-flash-max"] : ["gemini-4-neon-xhigh"]
                for value in preferred {
                    guard catalog.contains(value) else { throw BridgeError("未提供 \(value)") }
                    var plan = RelayPlan()
                    plan.models[client.rawValue] = value
                    let work = AgentWork(client: client, plan: plan, prompt: "", workspace: nil, intent: .verifyConfiguration)
                    let answer = try await runtime.perform(work) { _ in }
                    guard answer.text == value else { throw BridgeError("模型与档位不一致。") }
                    print("PASS · config acknowledged", value)
                }
            } catch {
                failed += 1
                print("UNAVAILABLE · \(client.label) · \(error.localizedDescription)")
            }
        }
        if CommandLine.arguments.contains("--quota") {
            for client in [Client.codex, .antigravity] {
                do {
                    let limits = try await runtime.quota(for: client)
                    print("PASS · \(client.label) · \(limits.count) quota windows; values withheld")
                } catch {
                    failed += 1
                    print("UNAVAILABLE · \(client.label) usage · \(error.localizedDescription)")
                }
            }
        }
        exit(failed == 0 ? 0 : 1)
    }
}
