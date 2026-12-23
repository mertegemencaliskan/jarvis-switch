import Darwin
import Foundation
import SQLite3

// MARK: - OpenClaw sessions (context size and compactions)

/// One OpenClaw conversation session, as stored by the gateway.
struct SessionInfo {
    let key: String
    let label: String
    let running: Bool
    let totalTokens: Double?     // context used at the end of the last model call
    let contextTokens: Double?   // the session's context window
    let compactions: Int
    let updatedAt: Date
    var model: String? = nil       // the alias OpenClaw asked for, e.g. "jarvis_flash_high"
    var provider: String? = nil    // e.g. "splash-flash"
    var thinking: String? = nil    // effort: off, minimal, low, medium, high, xhigh
}

/// Direct local SQLite paths derived from openclaw.json so 1 Hz polling never blocks on CLI discovery.
func defaultSessionStorePath(openclawConfig: String?) -> String? {
    guard let cfg = openclawConfig else { return nil }
    let base = (cfg as NSString).deletingLastPathComponent
    for rel in ["openclaw_state/agents/main/agent/openclaw-agent.sqlite", "agents/main/agent/openclaw-agent.sqlite"] {
        let p = (base as NSString).appendingPathComponent(rel)
        if FileManager.default.fileExists(atPath: p) { return p }
    }
    return nil
}

func defaultCronDBPath(openclawConfig: String?) -> String? {
    guard let cfg = openclawConfig else { return nil }
    let base = (cfg as NSString).deletingLastPathComponent
    for rel in ["openclaw_state/state/openclaw.sqlite", "state/openclaw.sqlite"] {
        let p = (base as NSString).appendingPathComponent(rel)
        if FileManager.default.fileExists(atPath: p) { return p }
    }
    return nil
}

/// Fast (<2 ms) read-only SQLite activity probe so 1 Hz menu-bar updates never wait on `openclaw cron list`.
func probeActivitySQLite(_ path: String) -> ActivityStatus? {
    var db: OpaquePointer?
    let url = URL(fileURLWithPath: path).absoluteString + "?mode=ro"
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(url, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return nil }
    sqlite3_busy_timeout(db, 100)
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
        SELECT name, enabled,
               json_extract(state_json, '$.nextRunAtMs'),
               json_extract(state_json, '$.runningAtMs'),
               coalesce(json_extract(state_json, '$.lastRunStatus'), json_extract(state_json, '$.lastStatus')),
               json_type(state_json, '$.admissionDeferred') = 'object'
        FROM cron_jobs
        WHERE store_key = ?
        """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    let stateDir = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
    let key = stateDir.appendingPathComponent("cron/jobs.json").path
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    guard sqlite3_bind_text(stmt, 1, key, -1, transient) == SQLITE_OK else { return nil }

    var a = ActivityStatus()
    var result = sqlite3_step(stmt)
    while result == SQLITE_ROW {
        let name = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "job"
        let enabled = sqlite3_column_int(stmt, 1) != 0
        let nextMs = sqlite3_column_int64(stmt, 2)
        let runMs = sqlite3_column_int64(stmt, 3)
        let last = sqlite3_column_text(stmt, 4).map { String(cString: $0) }
        a.jobs.append(Job(
            name: name,
            runningSince: runMs > 0 ? Date(timeIntervalSince1970: Double(runMs) / 1000) : nil,
            nextRun: nextMs > 0 ? Date(timeIntervalSince1970: Double(nextMs) / 1000) : nil,
            lastFailed: last == "error" || last == "failed",
            enabled: enabled,
            isDeferred: sqlite3_column_int(stmt, 5) != 0
        ))
        result = sqlite3_step(stmt)
    }
    guard result == SQLITE_DONE else { return nil }
    a.known = true
    return a
}

/// Where OpenClaw keeps the agent's session store. Asked once from `openclaw sessions --json` (its "path"),
/// so it follows whatever state directory the user's OpenClaw runs with.
func sessionStorePath(cli: String?, env: [String: String]) -> String? {
    guard let cli = cli else { return nil }
    let r = runCommand([cli, "sessions", "--json", "--limit", "1"], timeout: 20, env: env)
    guard let o = lastJSONObject(r.output), let p = o["path"] as? String, FileManager.default.fileExists(atPath: p) else { return nil }
    return p
}

/// Reads recent sessions straight from the store, read-only (fast enough for a 1-second refresh).
/// Returns nil when the store layout is not one this version understands; the panel then hides the details.
func readSessions(_ path: String, limit: Int = 30) -> [SessionInfo]? {
    var db: OpaquePointer?
    let uri = "file:" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path) + "?mode=ro"
    guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
        sqlite3_close(db); return nil
    }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 200)
    var stmt: OpaquePointer?
    let sql = "SELECT session_key, status, entry_json, updated_at FROM session_nodes ORDER BY updated_at DESC LIMIT \(limit)"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    defer { sqlite3_finalize(stmt) }
    var out: [SessionInfo] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
        let key = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
        let status = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
        let entry = sqlite3_column_text(stmt, 2).map { parseJSON(Data(String(cString: $0).utf8)) } ?? nil
        let updated = Double(sqlite3_column_int64(stmt, 3)) / 1000
        let entryStatus = (j(entry, "status") as? String) ?? status
        let finished = ["done", "failed", "killed", "timeout"].contains(entryStatus ?? "")
        let running = !finished && (j(entry, "activeWriterRunId") as? String) != nil
        var label = (j(entry, "label") as? String) ?? ""
        if label.hasPrefix("Automation: ") { label = String(label.dropFirst("Automation: ".count)) }
        if label.isEmpty { label = key.hasSuffix(":main") ? "Main chat" : (key.split(separator: ":").dropFirst(2).first.map(String.init) ?? key) }
        let fresh = (j(entry, "totalTokensFresh") as? Bool) ?? true
        let totalTok = num(j(entry, "totalTokens")) ?? {
            if let inp = num(j(entry, "inputTokens")) { return inp + (num(j(entry, "outputTokens")) ?? 0) }
            return nil
        }()
        out.append(SessionInfo(key: key, label: label, running: running,
                               totalTokens: fresh ? totalTok : nil,
                               contextTokens: num(j(entry, "contextTokens")),
                               compactions: Int(num(j(entry, "compactionCount")) ?? 0),
                               updatedAt: Date(timeIntervalSince1970: updated),
                               model: j(entry, "model") as? String, provider: j(entry, "modelProvider") as? String,
                               thinking: j(entry, "thinkingLevel") as? String))
    }
    return out
}

/// What the Context card shows: the session that is running now, otherwise the main chat.
struct ContextNow {
    let label: String
    let tokens: Double?
    let window: Double?
    let compactions: Int?
    let phase: String          // "Reading prompt 61%", "Writing · 85 tokens", "Between steps", "Idle"
    let live: Bool
}

func contextNow(_ s: Snapshot, lastLive: [String: Double]) -> ContextNow? {
    let running = s.sessions.first { $0.running }
    let target = running ?? s.sessions.first { $0.key.hasSuffix(":main") } ?? s.sessions.first
    let req = s.model.requests.max { $0.contextTokens < $1.contextTokens }
    if target == nil && req == nil { return nil }
    let window = target?.contextTokens ?? s.model.contextTokens
    var phase = running != nil ? "Between steps" : "Idle"
    var tokens = target?.totalTokens
    if let key = target?.key, running != nil, tokens == nil { tokens = lastLive[key] }
    if let r = req {
        tokens = r.contextTokens
        let laneNote = s.model.requests.count > 1 ? " (\(s.model.requests.count) lanes)" : ""
        if (r.phase == "prefill" || r.phase == "prefilling"), r.promptTokens > 0 {
            let pct = Int(min(100, r.promptProcessed / r.promptTokens * 100))
            if let pt = s.model.prefillTokensPerSecond, pt > 1 {
                phase = "Reading prompt \(pct)% · \(Int(pt.rounded())) tok/s"
            } else {
                phase = "Reading prompt \(pct)%"
            }
        } else {
            let genTotal = s.model.requests
                .filter { $0.phase == "decode" || $0.phase == "decoding" }
                .reduce(0.0) { $0 + $1.generatedTokens }
            let shown = genTotal > 0 ? genTotal : r.generatedTokens
            phase = "Writing\(laneNote) · \(formatInt(shown)) tokens"
        }
    }
    return ContextNow(label: target?.label ?? "Model", tokens: tokens, window: window,
                      compactions: target?.compactions, phase: phase, live: req != nil)
}

func formatTokens(_ t: Double) -> String {
    if t >= 100_000 { return String(format: "%.0fK", t / 1000) }
    if t >= 1000 { return String(format: "%.1fK", t / 1000) }
    return String(Int(t))
}

/// Which model is in use and at what effort: the running session's model and thinking level, else the
/// default model and OpenClaw's default thinking level.
struct ActiveModel: Codable {
    let alias: String?         // "provider/model" as OpenClaw names it
    let baseURL: String?
    let effort: String?
    let fromSession: Bool
}

func activeModel(_ sessions: [SessionInfo], _ r: Resolved) -> ActiveModel {
    if let s = sessions.first(where: { $0.running }) {
        let effort = s.thinking ?? r.thinkingDefault
        guard let p = s.provider, let m = s.model else {
            // OpenClaw records the model only after a session's first run; its thinking level is there from the start.
            return ActiveModel(alias: r.primaryModel, baseURL: r.providerBaseURL, effort: effort, fromSession: false)
        }
        return ActiveModel(alias: "\(p)/\(m)", baseURL: r.providers[p] ?? r.providerBaseURL, effort: effort, fromSession: true)
    }
    return ActiveModel(alias: r.primaryModel, baseURL: r.providerBaseURL, effort: r.thinkingDefault, fromSession: false)
}

func effortLabel(_ e: String) -> String {
    switch e.lowercased() {
    case "off", "none": return "Thinking off"
    case "xhigh": return "XHigh effort"
    default: return e.prefix(1).uppercased() + e.dropFirst() + " effort"
    }
}

// MARK: - Mac memory

struct SystemMemory {
    let total: Double
    let used: Double
    var free: Double { max(0, total - used) }
}

/// Memory in use the way Activity Monitor counts it: app memory + wired + compressed.
func systemMemory() -> SystemMemory? {
    var stats = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &stats) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
    }
    guard kr == KERN_SUCCESS else { return nil }
    let page = Double(vm_kernel_page_size)
    let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
    let used = (max(0, app) + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page
    return SystemMemory(total: Double(ProcessInfo.processInfo.physicalMemory), used: used)
}
