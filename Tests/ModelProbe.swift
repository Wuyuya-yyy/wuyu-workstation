import Foundation

/// Discovery and configuration only. This program cannot submit a session/prompt.
@main struct ModelProbe {
    static func main() async throws {
        let runtime = NativeAgentTransport(timeLimit: 35)
        let agy = try await runtime.catalog(for: .antigravity)
        let models = try await runtime.catalog(for: .dsh)
        let google = agy.filter { RelayPlan.belongs($0, to: .antigravity) }
        print("Google", google)
        print("DSH", models)
        guard google.contains("gemini-4-neon-xhigh"), models.contains("deepseek-v4-flash-high") else {
            throw BridgeError("Missing expected model")
        }
        for (client, value) in [(Client.antigravity, "gemini-4-neon-xhigh"), (.dsh, "deepseek-v4-flash-high"),
                                (.dsh, "deepseek-v4-flash-max")] {
            var plan = RelayPlan()
            plan.models[client.rawValue] = value
            let work = AgentWork(client: client, plan: plan, prompt: "", workspace: nil, intent: .verifyConfiguration)
            let answer = try await runtime.perform(work) { _ in }
            guard answer.text == value else { throw BridgeError("Wrong model or effort") }
            print("PASS · config acknowledged", answer.text)
        }
    }
}
