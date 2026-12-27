import Foundation

/// Long tasks and measured progress, written by the assistant to state/horizon.json. The app only shows counted
/// values: no file means no card.
struct HorizonTask: Codable, Equatable {
    var title: String
    var percent: Int
    var state: String          // running, waiting, open, done
    var step: String?
    var goal: String?
    var toFix: Int?
    var etaMs: Double?
    var etaFor: String?        // "task" (everything finished) or "step" (only the current step)
}

struct HorizonMeasure: Codable, Equatable {
    var title: String
    var baseline: Double
    var now: Double
    var unit: String
    var higherIsBetter: Bool
    var since: String?

    /// true better, false worse, nil unchanged
    var improved: Bool? { now == baseline ? nil : (now > baseline) == higherIsBetter }
    var text: String { String(format: "%.0f%@ → %.0f%@", baseline, unit, now, unit) }
}

struct HorizonStatus: Codable, Equatable {
    var updatedAtMs: Double
    var tasks: [HorizonTask]
    var measures: [HorizonMeasure]?

    func isStale(at now: Date) -> Bool { now.timeIntervalSince1970 * 1000 - updatedAtMs > 40 * 60_000 }
}

func probeHorizon(metricsDir: String?) -> HorizonStatus? {
    guard let base = metricsDir, !base.isEmpty,
          let data = FileManager.default.contents(atPath: (base as NSString).appendingPathComponent("state/horizon.json"))
    else { return nil }
    guard let sample = parseHorizon(data), !sample.isStale(at: Date()) else { return nil }
    return sample
}

func parseHorizon(_ data: Data) -> HorizonStatus? {
    guard var h = try? JSONDecoder().decode(HorizonStatus.self, from: data) else { return nil }
    h.tasks = h.tasks.prefix(6).map { t in
        var t = t
        // 100 % belongs to finished tasks only.
        t.percent = t.state == "done" ? 100 : min(99, max(0, t.percent))
        return t
    }
    return h.tasks.isEmpty && (h.measures ?? []).isEmpty ? nil : h
}

/// "this step ~19:24", "done ~Thu 08:10", or why there is no time yet.
func horizonFinish(_ t: HorizonTask, stale: Bool, now: Date, timeZone: TimeZone = .current) -> String {
    if t.state == "done" { return "Done" }
    if stale { return "Not updated" }
    if t.state == "running" {
        guard let ms = t.etaMs, ms / 1000 > now.timeIntervalSince1970 else { return "Working" }
        let end = Date(timeIntervalSince1970: ms / 1000)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = cal.isDate(end, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
        return (t.etaFor == "task" ? "done ~" : "this step ~") + f.string(from: end)
    }
    return t.state == "open" ? "No fixed end" : "Waiting"
}

func horizonJSON(_ h: HorizonStatus) -> Any? {
    (try? JSONEncoder().encode(h)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
}
