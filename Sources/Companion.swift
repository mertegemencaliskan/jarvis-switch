import Foundation
import SQLite3

/// The companion uses the menu bar's actual model sample while that app is publishing.
struct CompanionModelSample: Codable {
    let sampledAt: Date
    let model: ModelStatus
    let active: ActiveModel?
    let speed: Double?

    private static let installed = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/jarvis_switch_mobile", isDirectory: true)
    private static let directory = installed.appendingPathComponent("state", isDirectory: true)
    private static let file = directory.appendingPathComponent("menubar_sample.json")

    static func publish(_ snapshot: Snapshot) {
        let manager = FileManager.default
        guard manager.fileExists(atPath: installed.appendingPathComponent("server.py").path),
              snapshot.updatedAt != .distantPast,
              age(of: wanted, at: Date()) < 30 else { return }   // nobody is looking: spare the SSD
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            let sample = CompanionModelSample(sampledAt: snapshot.updatedAt, model: snapshot.model,
                                             active: snapshot.active, speed: snapshot.liveTokensPerSecond)
            try JSONEncoder().encode(sample).write(to: file, options: .atomic)
        } catch {
            // The companion can probe the same local model directly if the shared sample is unavailable.
        }
    }

    /// Touched by the companion's reader while a phone has the panel open.
    private static let wanted = directory.appendingPathComponent("menubar_sample.wanted")

    private static func age(of url: URL, at now: Date) -> TimeInterval {
        let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        return date.map { abs(now.timeIntervalSince($0)) } ?? .infinity
    }

    static func latest(at now: Date) -> CompanionModelSample? {
        if age(of: wanted, at: now) > 10 { try? Data().write(to: wanted) }
        guard let data = try? Data(contentsOf: file),
              let sample = try? JSONDecoder().decode(Self.self, from: data),
              (0...3).contains(now.timeIntervalSince(sample.sampledAt)) else { return nil }
        return sample
    }
}

struct SavedSchedule {
    var activity = ActivityStatus()
    var rows: [ScheduleRow] = []
}

/// Read the scheduler's saved definition and runtime state in one SQLite snapshot.
/// The projection omits job payloads, destinations, diagnostics and identifiers.
func readSchedule(_ path: String) -> SavedSchedule? {
    var db: OpaquePointer?
    let url = URL(fileURLWithPath: path).absoluteString + "?mode=ro"
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(url, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return nil }
    sqlite3_busy_timeout(db, 100)

    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    // A receipt can land before the scheduler rewrites state_json. Older stores have no receipts.
    let receipts = sqlite3_table_column_metadata(db, nil, "cron_run_receipts", "started_at_ms", nil, nil, nil, nil, nil) == SQLITE_OK
    let latest = receipts ? """
        LEFT JOIN (
            SELECT store_key, job_id, status, max(started_at_ms) AS started, finished_at_ms
            FROM cron_run_receipts WHERE store_key = ?1 AND status != 'skipped'
            GROUP BY job_id
        ) USING (store_key, job_id)
        """ : ""
    let sql = """
        SELECT name, enabled,
               json_extract(job_json, '$.schedule.kind'),
               json_extract(job_json, '$.schedule.expr'),
               json_extract(job_json, '$.schedule.tz'),
               json_extract(job_json, '$.schedule.everyMs'),
               json_extract(state_json, '$.nextRunAtMs') AS nextRunAtMs,
               json_extract(state_json, '$.runningAtMs'),
               json_extract(state_json, '$.lastRunAtMs'),
               coalesce(json_extract(state_json, '$.lastRunStatus'), json_extract(state_json, '$.lastStatus')),
               json_type(state_json, '$.admissionDeferred') = 'object'
               \(receipts ? ", status, started, finished_at_ms" : "")
        FROM cron_jobs \(latest)
        WHERE store_key = ?1
        ORDER BY nextRunAtMs IS NULL, nextRunAtMs, name COLLATE NOCASE
        """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    let stateDir = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
    let key = stateDir.appendingPathComponent("cron/jobs.json").path
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    guard sqlite3_bind_text(stmt, 1, key, -1, transient) == SQLITE_OK else { return nil }

    func string(_ index: Int32) -> String? {
        sqlite3_column_text(stmt, index).map { String(cString: $0) }
    }
    func milliseconds(_ index: Int32) -> Int64? {
        let value = sqlite3_column_int64(stmt, index)
        return value > 0 ? value : nil
    }
    func date(_ ms: Int64?) -> Date? {
        ms.map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }

    var schedule = SavedSchedule()
    var result = sqlite3_step(stmt)
    while result == SQLITE_ROW {
        let name = String((string(0) ?? "Scheduled task").prefix(160))
        let enabled = sqlite3_column_int(stmt, 1) != 0
        let kind = string(2) ?? "unknown"
        var next = milliseconds(6), running = milliseconds(7)
        let last = milliseconds(8)
        var lastStatus = string(9)
        var deferred = sqlite3_column_int(stmt, 10) != 0
        if let last, let due = next, due <= last { next = nil; deferred = false }
        if let last, (running ?? 0) <= last { running = nil }
        if receipts, let start = milliseconds(12), start >= (last ?? 0) {
            if string(11) == "running", milliseconds(13) == nil, start > (last ?? 0) {
                running = max(start, running ?? 0)
            } else if milliseconds(13) != nil {
                lastStatus = string(11)
                if (running ?? 0) <= start { running = nil }
                if (next ?? 0) <= start { next = nil; deferred = false }
            }
        }
        let failed = ["error", "failed", "interrupted"].contains(lastStatus ?? "")
        let finished = kind == "at" && running == nil && (!enabled || next == nil)
        if !finished || failed {
            let active = enabled && !finished
            let waiting = active && deferred && running == nil
            let due = active ? date(next) : nil
            schedule.activity.jobs.append(Job(name: name, runningSince: date(running), nextRun: due,
                                              lastFailed: failed, enabled: active, isDeferred: waiting))
            schedule.rows.append(ScheduleRow(name: name, enabled: active, kind: kind, expression: string(3), timezone: string(4),
                                             everyMs: milliseconds(5), next: due, running: running != nil, waiting: waiting, failed: failed))
        }
        result = sqlite3_step(stmt)
    }
    guard result == SQLITE_DONE else { return nil }
    schedule.activity.known = true
    return schedule
}

/// One line per second for the companion's local web server. This path performs only passive probes.
func streamCompanionStatus(cronDB: String, sessionDB: String, metricsDir: String? = nil) {
    var config = AppConfig.load()
    var resolved = Resolved.resolve(config)
    let switches = SwitchMonitor(), stateLock = NSLock(), wake = DispatchSemaphore(value: 0); var pauseBusy: String?, pauseResult: (text: String, at: Date)?
    // The server writes a newline after a change, including a failed change.
    DispatchQueue.global().async {
        while let line = readLine() { if let o = parseJSON(Data(line.utf8)) as? [String: Any] { stateLock.lock(); pauseBusy = o["busy"] as? String; pauseResult = (o["result"] as? String).map { ($0, Date()) }; stateLock.unlock() } else { _ = switches.sample(AppConfig.load().switches, force: true) }; wake.signal() }
    }
    func metrics() -> String? { resolved.metricsDir ?? metricsDir }
    // The web server runs this process only while viewers are requesting status.
    let power = PowerSampler(metricsDir: metrics())
    power.start()
    let busyProbe = BusyProbe()
    var configDate = AppConfig.modificationDate()
    var previous = Snapshot()
    var readinessAt = -Double.infinity
    var learningAt = -Double.infinity
    var lastLive: [String: Double] = [:]
    let process = ProcessInfo.processInfo
    var nextTick = process.systemUptime

    while true {
        let tick = process.systemUptime
        let modified = AppConfig.modificationDate()
        if modified != configDate {
            configDate = modified
            config = AppConfig.load()
            resolved = Resolved.resolve(config)
            power.setMetricsDir(metrics())
        }
        let withReadiness = !previous.gateway.live || tick - readinessAt >= 15
        let schedule = readSchedule(cronDB)
        var snapshot = Snapshot()
        snapshot.gateway = probeGateway(resolved.gatewayURL, withReadiness: withReadiness)
        if withReadiness {
            readinessAt = tick
        } else if snapshot.gateway.live {
            snapshot.gateway.ready = previous.gateway.ready
            snapshot.gateway.failing = previous.gateway.failing
        }
        if snapshot.gateway.live {
            snapshot.activity = schedule?.activity ?? ActivityStatus()
            snapshot.sessions = readSessions(sessionDB) ?? []
        }
        let menuBar = CompanionModelSample.latest(at: Date())
        if let menuBar {
            snapshot.active = menuBar.active
            snapshot.model = menuBar.model
        } else {
            let active = activeModel(snapshot.sessions, resolved)
            snapshot.active = active
            snapshot.model = probeModel(baseURL: active.baseURL, configuredModel: active.alias)
        }
        snapshot.offload = readOffloadState(resolved.pauseMarker)
        snapshot.memory = systemMemory()
        snapshot.busy = busyProbe.look()
        snapshot.power = power.latest
        if tick - learningAt >= 15 {
            learningAt = tick
            snapshot.learning = probeLearning(metricsDir: metrics())
            snapshot.horizon = probeHorizon(metricsDir: metrics())
            snapshot.drives = probeDrives()
        } else {
            snapshot.learning = previous.learning
            snapshot.horizon = previous.horizon
            snapshot.drives = previous.drives
        }
        snapshot.schedule = schedule?.rows
        snapshot.updatedAt = Date()
        if let menuBar {
            snapshot.liveTokensPerSecond = menuBar.speed
        } else {
            snapshot.liveTokensPerSecond = liveSpeed(previous: previous, current: snapshot)
        }
        let running = snapshot.sessions.filter(\.running)
        lastLive = lastLive.filter { key, _ in running.contains { $0.key == key } }
        if running.count == 1, let request = snapshot.model.requests.max(by: { $0.contextTokens < $1.contextTokens }) {
            lastLive[running[0].key] = request.contextTokens
        }

        // Session keys and local addresses stay on the Mac; everything else is the same panel.
        let label = running.first.map { active in
            snapshot.activity.running.first { $0.name == active.label }?.name ?? "Active session"
        } ?? "Main chat"
        let context = contextNow(snapshot, lastLive: lastLive)
        stateLock.lock(); let busy = pauseBusy, res = pauseResult.flatMap { snapshot.updatedAt.timeIntervalSince($0.at) < 600 ? $0.text : nil }; stateLock.unlock()
        var status = panelJSON(PanelInput(snap: snapshot, name: resolved.name, context: context, contextLabel: label, busy: busy, now: snapshot.updatedAt, switches: switches.sample(config.switches), offload: resolved.offloadConfigured ? resolved.offload : nil, result: res, hasScreen: resolved.screen != nil))
        status["sampledAtMs"] = Int64(snapshot.updatedAt.timeIntervalSince1970 * 1000)
        status["sampledAt"] = formatClock(snapshot.updatedAt)
        if var data = try? JSONSerialization.data(withJSONObject: status) {
            data.append(0x0a)
            FileHandle.standardOutput.write(data)
        }
        previous = snapshot
        let finished = process.systemUptime
        nextTick = wake.wait(timeout: .now() + max(0, max(nextTick + 1, finished) - finished)) == .success ? process.systemUptime : max(nextTick + 1, finished)
    }
}
