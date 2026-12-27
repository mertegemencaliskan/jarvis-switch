import Foundation

/// What every drive has written, from WriteBrake's own log. No log means no card.
struct DriveWrites: Equatable {
    var name: String
    var today: Double       // bytes
    var total: Double       // bytes in the drive's whole life, or since `since`
    var totalText: String { formatWritten(total) + (since.map { " since " + formatDate($0) } ?? " in total") }
    var since: Date?        // set when the drive does not tell its whole life
}

struct DriveStatus: Equatable {
    var updatedAt: Date
    var drives: [DriveWrites]

    func isStale(at now: Date) -> Bool { now.timeIntervalSince(updatedAt) > 20 * 60 }

    /// The part of today that is counted: from midnight to the last measurement.
    func window(at now: Date, timeZone: TimeZone = .current) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        guard c.isDate(updatedAt, inSameDayAs: now) else { return "today" }
        let t = c.dateComponents([.hour, .minute], from: updatedAt)
        return String(format: "00:00–%02d:%02d", t.hour!, t.minute!)
    }
}

func probeDrives() -> DriveStatus? {
    let home = ProcessInfo.processInfo.environment["WRITEBRAKE_HOME"] ?? expandPath("~/Library/Application Support/WriteBrake")
    guard let data = FileManager.default.contents(atPath: (home as NSString).appendingPathComponent("drives.json")) else { return nil }
    guard let sample = parseDrives(data), !sample.isStale(at: Date()) else { return nil }
    return sample
}

/// Connected drives, the internal one first.
func parseDrives(_ data: Data, now: Date = Date(), timeZone: TimeZone = .current) -> DriveStatus? {
    struct Entry: Decodable {
        var model: String, name: String?, `internal`: Bool, connected: Bool?
        var first: Double, counted: Double, day: String, today: Double, life: Double?
    }
    struct Log: Decodable { var at: Double, drives: [String: Entry] }
    guard let log = try? JSONDecoder().decode(Log.self, from: data) else { return nil }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = timeZone
    f.dateFormat = "yyyy-MM-dd"
    let today = f.string(from: now)
    let drives = log.drives.values.filter { $0.connected ?? false }.map { e in
        (e.internal, DriveWrites(name: e.name.flatMap { $0.isEmpty ? nil : $0 } ?? e.model, today: e.day == today ? e.today : 0,
                                 total: e.life ?? e.counted, since: e.life == nil ? Date(timeIntervalSince1970: e.first) : nil))
    }.sorted { ($0.0 ? 0 : 1, $0.1.name) < ($1.0 ? 0 : 1, $1.1.name) }.map(\.1)
    return drives.isEmpty ? nil : DriveStatus(updatedAt: Date(timeIntervalSince1970: log.at), drives: Array(drives.prefix(6)))
}

/// Drives are sold and counted in decimal units: 1 TB = 1000 GB.
func formatWritten(_ b: Double) -> String {
    if b >= 1e12 { return String(format: "%.1f TB", b / 1e12) }
    if b >= 1e9 { return String(format: b >= 1e10 ? "%.0f GB" : "%.1f GB", b / 1e9) }
    return String(format: "%.0f MB", b / 1e6)
}
