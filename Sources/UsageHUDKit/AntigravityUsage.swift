import Foundation

/// Antigravity's status-line JSON reports remaining quota per model group.
enum AntigravityUsage {
    static func reading(from payload: [String: Any], at now: Date) -> UsageReading? {
        guard let quota = payload["quota"] as? [String: Any] else { return nil }
        var windows: [UsageWindow] = []
        for id in quota.keys.sorted(by: bucketOrder) {
            guard let bucket = quota[id] as? [String: Any], PayloadValues.bool(bucket["disabled"]) != true,
                  let remaining = PayloadValues.number(bucket["remaining_fraction"]),
                  (0...1).contains(remaining) else { continue }
            let parts = id.split(separator: "-").map(String.init)
            let group = parts.dropLast().joined(separator: " ")
            let name = group == "3p" ? "Third-party" : group.capitalized
            let kind: UsageWindow.Kind
            let label: String
            let seconds: Int?
            switch parts.last {
            case "5h":
                kind = .session
                label = "\(name) 5h"
                seconds = 18_000
            case "weekly":
                kind = .weekly
                label = "\(name) weekly"
                seconds = 604_800
            default:
                kind = .other
                label = parts.joined(separator: " ")
                seconds = nil
            }
            let absolute = PayloadValues.date(bucket["reset_time"])
            var reset = absolute.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
            if reset == nil, let delay = PayloadValues.number(bucket["reset_in_seconds"]), delay.isFinite, delay > 0 {
                reset = now.addingTimeInterval(delay)
            }
            windows.append(UsageWindow(id: id, label: label, kind: kind, percentUsed: 100 * (1 - remaining),
                                       resetsAt: reset, windowSeconds: seconds))
        }
        guard !windows.isEmpty else { return nil }
        return UsageReading(windows: windows, plan: payload["plan_tier"] as? String, observedAt: now)
    }

    private static func bucketOrder(_ lhs: String, _ rhs: String) -> Bool {
        let known = ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"]
        return (known.firstIndex(of: lhs) ?? known.count, lhs) < (known.firstIndex(of: rhs) ?? known.count, rhs)
    }
}
