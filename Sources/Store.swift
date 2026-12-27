import AppKit
import SwiftUI

struct Snapshot {
    var gateway = GatewayStatus()
    var activity = ActivityStatus()
    var busy: BusyProgram?
    var model = ModelStatus()
    var offload = OffloadState()
    var sessions: [SessionInfo] = []
    var active: ActiveModel?
    var memory: SystemMemory?
    var power: PowerStatus?
    var learning: LearningStatus?
    var horizon: HorizonStatus?
    var drives: DriveStatus?
    var schedule: [ScheduleRow]?
    /// Tokens per second measured between the last two refreshes while the model was writing.
    var liveTokensPerSecond: Double?
    var updatedAt = Date.distantPast
}

/// What the assistant is doing, as one word, with a colour and symbols.
enum Kind: Equatable {
    case checking, offline, offloaded, working, idle, resting

    var title: String {
        switch self {
        case .checking: return "Checking"
        case .offline: return "Offline"
        case .offloaded: return "Paused"
        case .working: return "Working"
        case .idle: return "Idle"
        case .resting: return "Resting"
        }
    }

    var tint: PanelTint {
        switch self {
        case .checking: return .muted
        case .offline: return .red
        case .offloaded: return .indigo
        case .working: return .blue
        case .idle: return .green
        case .resting: return .teal
        }
    }

    var color: Color { tint.color }

    /// White glyph on the coloured tile in the panel header.
    var glyph: String {
        switch self {
        case .checking: return "brain.head.profile"
        case .offline: return "exclamationmark.triangle.fill"
        case .offloaded: return "moon.zzz.fill"
        case .working: return symbol("brain.head.profile.fill", or: "brain.head.profile")
        case .idle: return "brain.head.profile"
        case .resting: return "moon.fill"
        }
    }

    /// Template symbol in the menu bar.
    var menuSymbol: String {
        switch self {
        case .checking, .idle: return "brain.head.profile"
        case .offline: return "exclamationmark.triangle"
        case .offloaded: return "moon.zzz"
        case .working: return symbol("brain.head.profile.fill", or: "brain.head.profile")
        case .resting: return "moon"
        }
    }
}

extension Kind {
    static func from(_ s: Snapshot, busy: Bool) -> Kind {
        if busy { return .working }
        if s.updatedAt == .distantPast { return .checking }
        if s.offload.active { return .offloaded }
        if !s.gateway.live { return .offline }
        if !s.activity.running.isEmpty || s.model.activeRequests > 0 { return .working }
        if s.model.weightsReleased { return .resting }
        return .idle
    }
}

func symbol(_ name: String, or fallback: String) -> String {
    NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil ? name : fallback
}

/// Generated tokens since the previous refresh, per second; snaps immediately on decode second #1.
func liveSpeed(previous: Snapshot, current: Snapshot) -> Double? {
    let writingReqs = current.model.requests.filter { $0.phase == "decode" || $0.phase == "decoding" }
    guard !writingReqs.isEmpty else { return nil }
    let sameServer = previous.model.modelID == current.model.modelID
        && previous.active?.baseURL == current.active?.baseURL
    let dt = current.updatedAt.timeIntervalSince(previous.updatedAt)
    if sameServer, dt > 0.25, dt < 120 {
        let before = Dictionary(previous.model.requests.map { ($0.id, $0.generatedTokens) }, uniquingKeysWith: { a, _ in a })
        var delta = 0.0
        for r in writingReqs {
            if let b = before[r.id] { delta += max(0, r.generatedTokens - b) } else { delta += r.generatedTokens }
        }
        if delta > 0 {
            let now = delta / dt
            if let last = previous.liveTokensPerSecond { return 0.65 * now + 0.35 * last }
            return now
        }
    }
    // Second #1 of decode (or between batch flushes): use Splash's live current_decode_batch speed.
    if let batchTps = current.model.liveDecodeBatchTokensPerSecond, batchTps > 0.5 {
        return batchTps
    }
    return nil
}

final class Store: ObservableObject {
    static let shared = Store()
    private let switches = SwitchMonitor()

    func toggle(_ row: SwitchState) {
        if row.on {
            let alert = NSAlert()
            alert.messageText = row.confirmation
            alert.addButton(withTitle: "Turn off")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        switches.change(row) { self.objectWillChange.send() }
        objectWillChange.send()
    }

    @Published private(set) var config: AppConfig
    @Published private(set) var resolved: Resolved
    @Published private(set) var snap = Snapshot()
    @Published private(set) var offloadBusy: String?
    @Published private(set) var result: (text: String, at: Date)?
    @Published private(set) var latestVersion: String?
    @Published private(set) var updateMessage: String?

    /// Set by the app delegate: closes the panel and opens the Settings window.
    var openSettings: () -> Void = {}

    private var timer: Timer?
    private let busyProbe = BusyProbe()
    private var fastProbing = false
    private var slowProbing = false
    private var lastJobs = Date.distantPast
    private var lastReadiness = Date.distantPast
    private var lastGateway = Date.distantPast
    private var lastUpdateCheck = Date.distantPast
    private var pendingRefresh: DispatchWorkItem?
    private var configDate = AppConfig.modificationDate()
    private var sessionStore: String?
    private var cronDBPath: String?
    private var lastSessionLookup = Date.distantPast
    /// Last live context size per running session, shown while the agent is between model calls.
    private(set) var lastLiveContext: [String: Double] = [:]
    private let fastQueue = DispatchQueue(label: "jarvis-switch.fast", qos: .userInitiated)
    private let slowQueue = DispatchQueue(label: "jarvis-switch.slow", qos: .utility)

    init(config: AppConfig? = nil) {
        let c = config ?? AppConfig.load()
        self.config = c
        let r = Resolved.resolve(c)
        resolved = r
        sessionStore = defaultSessionStorePath(openclawConfig: r.openclawConfigPath)
        cronDBPath = defaultCronDBPath(openclawConfig: r.openclawConfigPath)
    }

    /// Command-line modes probe synchronously and hand the result over.
    func setSnapshotForCLI(_ s: Snapshot) { snap = s }

    /// PowerMonitor publishes on the main queue; this is its entry point into the snapshot.
    func updatePower(_ p: PowerStatus?) {
        var s = snap
        s.power = p
        snap = s
    }

    // MARK: derived state

    var kind: Kind { Kind.from(snap, busy: offloadBusy != nil) }

    var updateAvailable: String? {
        guard let l = latestVersion, isNewer(l, than: appVersion) else { return nil }
        return l
    }

    // MARK: settings

    func update(_ change: (inout AppConfig) -> Void) {
        var c = config
        change(&c)
        if c.offload?.isEmpty == true { c.offload = nil }
        guard c != config else { return }
        let intervalChanged = c.refreshSeconds != config.refreshSeconds
        config = c
        c.save()
        configDate = AppConfig.modificationDate()
        resolved = Resolved.resolve(c)
        if intervalChanged { scheduleTimer() }
        // Typing in a text field changes settings on every keystroke: probe once the user pauses.
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh(full: true) }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    // MARK: polling

    func start() {
        scheduleTimer()
        refresh(full: true)
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval = resolved.refreshSeconds
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.refresh(full: false) }
        t.tolerance = min(0.08, interval * 0.08)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Settings edited outside the app (by hand, a script or an agent) apply on the next refresh.
    private func reloadIfChangedOnDisk() {
        let d = AppConfig.modificationDate()
        guard d != configDate else { return }
        configDate = d
        let c = AppConfig.load()
        guard c != config else { return }
        let intervalChanged = c.refreshSeconds != config.refreshSeconds
        config = c
        resolved = Resolved.resolve(c)
        sessionStore = defaultSessionStorePath(openclawConfig: resolved.openclawConfigPath) ?? sessionStore
        cronDBPath = defaultCronDBPath(openclawConfig: resolved.openclawConfigPath) ?? cronDBPath
        if intervalChanged { scheduleTimer() }
    }

    /// Non-blocking 1 Hz refresh: fast model/context/tokens/memory telemetry runs on `fastQueue`
    /// every second without ever stalling behind slow CLI jobs (`openclaw cron list`, readiness, GitHub).
    func refresh(full: Bool) {
        reloadIfChangedOnDisk()
        refreshFast()
        refreshSlow(full: full)
    }

    private func refreshFast() {
        guard !fastProbing else { return }
        fastProbing = true
        let cfg = resolved
        let previous = snap
        let storePath = sessionStore
        let cronPath = cronDBPath
        fastQueue.async {
            var s = previous
            if !s.gateway.live {
                s.gateway = probeGateway(cfg.gatewayURL, withReadiness: false)
            }
            if let cronPath {
                let saved = readSchedule(cronPath)
                s.activity = s.gateway.live ? saved?.activity ?? ActivityStatus() : ActivityStatus()
                s.schedule = saved?.rows
            }
            s.sessions = storePath.flatMap { readSessions($0) } ?? []
            let active = activeModel(s.sessions, cfg)
            s.active = active
            s.model = probeModel(baseURL: active.baseURL, configuredModel: active.alias)
            s.offload = readOffloadState(cfg.pauseMarker)
            s.memory = systemMemory()
            s.busy = self.busyProbe.look()
            s.updatedAt = Date()
            s.liveTokensPerSecond = liveSpeed(previous: previous, current: s)
            CompanionModelSample.publish(s)
            DispatchQueue.main.async {
                if let running = s.sessions.filter({ $0.running }).first, s.sessions.filter({ $0.running }).count == 1,
                   let req = s.model.requests.max(by: { $0.contextTokens < $1.contextTokens }) {
                    self.lastLiveContext[running.key] = req.contextTokens
                }
                // Preserve fields owned by slowQueue and PowerMonitor so neither clobbers the other.
                s.gateway = self.snap.gateway.live ? self.snap.gateway : s.gateway
                if cronPath == nil { s.activity = self.snap.activity }
                s.learning = self.snap.learning
                s.horizon = self.snap.horizon
                s.drives = self.snap.drives
                s.power = self.snap.power
                self.snap = s
                self.fastProbing = false
            }
        }
    }

    private func refreshSlow(full: Bool) {
        guard !slowProbing else { return }
        let cfg = resolved
        let now = Date()
        let wantGateway = full || now.timeIntervalSince(lastGateway) >= 5
        let wantReady = full || now.timeIntervalSince(lastReadiness) >= max(15, cfg.refreshSeconds)
        let wantLearning = full || now.timeIntervalSince(lastJobs) >= 15
        let wantCliJobs = cronDBPath == nil && (full || now.timeIntervalSince(lastJobs) >= max(30, cfg.refreshSeconds))
        let wantStore = sessionStore == nil && now.timeIntervalSince(lastSessionLookup) >= 60
        let wantUpdate = cfg.checkForUpdates && now.timeIntervalSince(lastUpdateCheck) > 86_400
        guard wantGateway || wantReady || wantLearning || wantCliJobs || wantStore || wantUpdate else { return }
        slowProbing = true
        let prevGateway = snap.gateway
        slowQueue.async {
            let gw = (wantGateway || wantReady) ? probeGateway(cfg.gatewayURL, withReadiness: wantReady) : prevGateway
            let cliAct: ActivityStatus? = wantCliJobs ? (gw.live ? probeActivity(cli: cfg.cli, env: cfg.cliEnv) : ActivityStatus()) : nil
            let learn: LearningStatus? = wantLearning ? probeLearning(metricsDir: cfg.metricsDir) : nil
            let horizon: HorizonStatus? = wantLearning ? probeHorizon(metricsDir: cfg.metricsDir) : nil
            let drives: DriveStatus? = wantLearning ? probeDrives() : nil
            let storePath: String? = (wantStore && gw.live) ? sessionStorePath(cli: cfg.cli, env: cfg.cliEnv) : nil
            let latest: String? = wantUpdate ? latestReleaseTag(repo: repoSlug) : nil
            DispatchQueue.main.async {
                var s = self.snap
                if wantGateway || wantReady {
                    var merged = gw
                    if !wantReady { merged.ready = prevGateway.ready; merged.failing = prevGateway.failing }
                    s.gateway = merged
                    self.lastGateway = now
                    if wantReady { self.lastReadiness = now }
                }
                if let cliAct { s.activity = cliAct }
                if wantLearning { s.horizon = horizon; s.drives = drives; s.learning = learn }
                if wantLearning || wantCliJobs { self.lastJobs = now }
                if wantStore {
                    self.lastSessionLookup = now
                    if let storePath { self.sessionStore = storePath }
                }
                if wantUpdate { self.lastUpdateCheck = now; if let latest { self.latestVersion = latest } }
                self.snap = s
                self.slowProbing = false
            }
        }
    }

    func panelInput(now: Date = Date()) -> PanelInput {
        PanelInput(snap: snap, name: resolved.name, context: context, gatewayURL: resolved.gatewayURL, busy: offloadBusy, now: now, switches: switches.sample(config.switches))
    }

    var context: ContextNow? { contextNow(snap, lastLive: lastLiveContext) }

    func checkForUpdatesNow() {
        updateMessage = "Checking…"
        DispatchQueue.global(qos: .utility).async {
            let latest = latestReleaseTag(repo: repoSlug)
            DispatchQueue.main.async {
                self.lastUpdateCheck = Date()
                if let l = latest {
                    self.latestVersion = l
                    self.updateMessage = isNewer(l, than: appVersion) ? "Version \(l) is available." : "You're up to date."
                } else {
                    self.updateMessage = "Couldn't reach GitHub."
                }
            }
        }
    }

    // MARK: actions

    func openDashboard() {
        guard let cmd = resolved.dashboard else { return }
        let env = resolved.cliEnv
        DispatchQueue.global().async { _ = runCommand(cmd, timeout: 30, env: env) }
    }

    func openScreen() {
        guard let cmd = resolved.screen else { return }
        let env = resolved.cliEnv
        DispatchQueue.global().async { _ = runCommand(cmd, timeout: 30, env: env) }
    }

    func copyUpgradeCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("brew upgrade jarvis-switch && brew services restart jarvis-switch", forType: .string)
        result = ("Upgrade command copied. Paste it in Terminal.", Date())
    }

    func offloadLight() { runOffload(resolved.offload?.light, busy: "Pausing (light)…", marker: .pause("light")) }
    func offloadDeep() { runOffload(resolved.offload?.deep, busy: "Pausing (deep)…", marker: .pause("deep")) }
    func restore() { runOffload(resolved.offload?.restore, busy: "Resuming \(resolved.name)…", marker: .resume) }

    enum MarkerChange { case pause(String), resume }

    private func runOffload(_ argv: [String]?, busy: String, marker: MarkerChange) {
        guard let argv = argv, !argv.isEmpty, offloadBusy == nil else { return }
        offloadBusy = busy
        let env = resolved.cliEnv
        // Without a marker file of the user's own, the app keeps one so the panel knows it is paused.
        let ownMarker = resolved.offload?.stateFile == nil
        DispatchQueue.global(qos: .userInitiated).async {
            let r = runCommand(argv.map(expandPath), timeout: 900, env: env)
            let o = lastJSONObject(r.output)
            let text = Store.summarize(o, code: r.code, raw: r.output)
            let ok = r.code == 0 && o?["error"] == nil && (o?["offloaded"] as? Bool) != false && (o?["restored"] as? Bool) != false
            if ownMarker && ok {
                switch marker {
                case .pause(let mode):
                    let body: [String: Any] = ["mode": mode, "purpose": "paused from the menu bar",
                                               "since": ISO8601DateFormatter().string(from: Date())]
                    try? FileManager.default.createDirectory(atPath: (appPauseMarker as NSString).deletingLastPathComponent,
                                                             withIntermediateDirectories: true)
                    try? JSONSerialization.data(withJSONObject: body).write(to: URL(fileURLWithPath: appPauseMarker))
                case .resume:
                    try? FileManager.default.removeItem(atPath: appPauseMarker)
                }
            }
            DispatchQueue.main.async {
                self.offloadBusy = nil
                self.result = (text, Date())
                self.refresh(full: true)
            }
        }
    }

    static func summarize(_ o: [String: Any]?, code: Int32, raw: String) -> String {
        guard let o = o else {
            let tail = raw.split(separator: "\n").last.map(String.init) ?? ""
            return code == 0 ? "Done." : "Failed (exit \(code)): \(tail.prefix(120))"
        }
        if (o["restored"] as? Bool) == true {
            var t = "Back"
            if let s = num(o["restore_seconds"]) { t += String(format: " in %.0f s", s) }
            if let same = o["identical_to_before"] as? Bool { t += same ? ", identical to before." : ", but something changed: check the logs." }
            return t
        }
        if (o["offloaded"] as? Bool) == true { return "Offloaded." }
        if let e = o["error"] ?? o["reason"] { return "Not done: \(e)" }
        return code == 0 ? "Done." : "Failed (exit \(code))."
    }
}
