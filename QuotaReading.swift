import Foundation

/// The only account fields retained are a local label, remaining percentage
/// or count, and reset time. Never persist credentials or raw provider output.
struct QuotaWindow: Equatable, Sendable {
    enum Balance: Equatable, Sendable {
        case percent(Double), count(Int)
        var text: String {
            switch self {
            case .percent(let value):
                if value > 0 && value < 0.1 { return "<0.1%" }
                if value < 100 && value > 99.9 { return ">99.9%" }
                return value.formatted(.number.precision(.fractionLength(0...1))) + "%"
            case .count(let value): return "\(value.formatted()) 次"
            }
        }
    }
    let label: String
    let balance: Balance
    let resets: Date?
    func expired(at date: Date) -> Bool { resets.map { $0 <= date } ?? false }

    private static func number(_ value: Any?) -> Double? {
        guard let x = value as? NSNumber, CFGetTypeID(x) != CFBooleanGetTypeID(),
              x.doubleValue.isFinite else { return nil }
        return x.doubleValue
    }

    private static func duration(_ value: Any?, fallback: String) -> String {
        guard let n = number(value), let minutes = Int(exactly: n), (1...525_600).contains(minutes) else { return fallback }
        if minutes.isMultiple(of: 1440) { return "\(minutes / 1440) 天" }
        if minutes.isMultiple(of: 60) { return "\(minutes / 60) 小时" }
        return "\(minutes) 分钟"
    }

    /// Read the main Codex bucket once, not both the legacy alias and the
    /// keyed view. Cached tokens and the plan's credit balance are unrelated.
    static func codex(_ result: [String: Any]) -> [Self] {
        let buckets = result["rateLimitsByLimitId"] as? [String: Any]
        guard let main = (buckets?["codex"] ?? result["rateLimits"]) as? [String: Any] else { return [] }
        return ["primary", "secondary"].compactMap { key in
            guard let row = main[key] as? [String: Any], let used = number(row["usedPercent"]),
                  (0...100).contains(used) else { return nil }
            let label = duration(row["windowDurationMins"], fallback: key == "primary" ? "主窗口" : "次窗口")
            let reset = number(row["resetsAt"]).flatMap { (1...32_503_680_000).contains($0) ? Date(timeIntervalSince1970: $0) : nil }
            return Self(label: label, balance: .percent(100 - used), resets: reset)
        }
    }

    /// agy usage --json. Accept snake_case and camelCase, and ignore unknown
    /// measurements instead of inventing a remaining percentage.
    static func antigravity(_ value: [String: Any]) -> [Self] {
        if let status = value["status"] as? String, status.uppercased() != "SUCCESS" { return [] }
        let command = value["command"] as? [String: Any]
        if let name = command?["name"] as? String, name != "usage" { return [] }
        let data = (command?["data"] ?? value["data"]) as? [String: Any] ?? value
        guard let groups = data["groups"] as? [[String: Any]] else { return [] }
        var windows = [Self]()
        for (index, group) in groups.prefix(20).enumerated() {
            let name = (group["name"] ?? group["displayName"]) as? String ?? ""
            let rows = group["buckets"] as? [[String: Any]] ?? []
            for row in rows.prefix(12) {
                let id = ((row["id"] ?? row["bucketId"]) as? String ?? "").lowercased()
                let family = (name + " " + id).lowercased()
                let title: String
                if family.contains("3p") || family.contains("third") || family.contains("第三方") { title = "第三方模型" }
                else if family.contains("claude") { title = "Claude" }
                else if family.contains("gemini") {
                    let model = ["Neon", "Carbon", "Hydrogen", "Argon", "Flash", "Pro"].first { family.contains($0.lowercased()) }
                    title = model.map { "Gemini \($0)" } ?? "Gemini"
                } else { title = "模型组 \(index+1)" }
                let period = ((row["window"] as? String) ?? id.split(whereSeparator: { "-_".contains($0) }).last.map(String.init) ?? "").lowercased()
                let interval: String
                switch period {
                case "5h": interval = "5 小时"
                case "weekly", "7d": interval = "7 天"
                case "daily", "1d": interval = "1 天"
                default: interval = ""
                }
                let amount: Balance
                if let remaining = number(row["remaining_fraction"] ?? row["remainingFraction"]), (0...1).contains(remaining) {
                    amount = .percent(remaining * 100)
                } else if let n = number(row["remaining_count"] ?? row["remainingCount"]), n >= 0, let count = Int(exactly: n) {
                    amount = .count(count)
                } else { continue }
                var reset: Date?
                if let date = (row["reset_time"] ?? row["resetTime"]) as? String {
                    reset = try? Date(date, strategy: .iso8601)
                    if reset == nil { reset = try? Date(date, strategy: .iso8601.time(includingFractionalSeconds: true)) }
                }
                windows.append(Self(label: interval.isEmpty ? title : "\(title) · \(interval)", balance: amount, resets: reset))
            }
        }
        return windows
    }
}
