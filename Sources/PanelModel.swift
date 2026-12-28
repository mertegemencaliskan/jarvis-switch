import Foundation

// What the panel shows, described once. The menu-bar panel (PanelItems.swift) and the phone page
// (mobile/web/app.js) both draw this list, so a change here appears on both.
// New drawing kind: add it to PanelKind, PanelItemView and `kinds` in app.js; scripts/test.sh checks all three.

enum PanelKind: String, Codable, CaseIterable {
    case row, note, line, figure, heading, bar, legend, foot, scale, tiles, pair, task, toggle, actions, fold, group, rule
}

enum PanelTint: String, Codable, CaseIterable {
    case text, muted, subtle, blue, green, orange, red, teal, indigo, purple, yellow, other, free
}

struct PanelPart: Codable, Equatable {
    var label: String
    var tint: PanelTint = .muted
    var icon: String? = nil
    var value: Double? = nil
    var action: String? = nil, help: String? = nil, confirm: String? = nil
}

struct PanelTile: Codable, Equatable {
    var icon: String
    var label: String
    var value: String
    var note: String? = nil
    var tint: PanelTint? = nil
}

struct PanelItem: Codable, Equatable {
    var kind: PanelKind
    var icon: String? = nil
    var title: String? = nil
    var sub: String? = nil
    var trailing: String? = nil
    var tint: PanelTint? = nil
    var trailingTint: PanelTint? = nil
    var pill: PanelPart? = nil
    var badges: [String]? = nil
    var value: Double? = nil            // bar: 0...1
    var band: [Double]? = nil           // bar: shaded part, start and end
    var parts: [PanelPart]? = nil
    var tiles: [PanelTile]? = nil
    var items: [PanelItem]? = nil       // group and fold
    var help: String? = nil
    var control: SwitchState?
    var working: Bool?
}

struct PanelSection: Codable, Equatable {
    var title: String
    var trailing: String? = nil
    var items: [PanelItem]
}

struct PanelHeader: Codable, Equatable {
    var name: String
    var subtitle: String
    var state: String
    var tint: PanelTint
    var icon: String
}

/// SF Symbols the panel uses; mobile/install.sh draws one picture per name for the phone.
let panelIcons = [
    "arrow.down.right", "arrow.triangle.2.circlepath", "arrow.up.right", "battery.0percent", "battery.100percent",
    "battery.25percent", "battery.50percent", "battery.75percent", "bolt.circle", "bolt.fill", "bolt.horizontal.circle",
    "brain.head.profile", "brain.head.profile.fill", "checkmark.circle.fill", "clock", "cloud", "cpu", "desktopcomputer", "display",
    "ellipsis", "ellipsis.circle", "equal", "exclamationmark.circle.fill", "exclamationmark.triangle.fill", "hourglass",
    "info.circle", "moon.fill", "moon.zzz", "moon.zzz.fill", "pause", "pause.circle", "pause.circle.fill", "play.circle.fill", "play.fill", "questionmark.circle",
    "sparkles", "speedometer", "square.grid.2x2", "square.stack.3d.up", "timer", "waveform",
]

struct PanelInput {
    var snap: Snapshot
    var name: String
    var context: ContextNow?
    var contextLabel: String?
    var gatewayURL: String?     // nil on the phone: addresses stay on the Mac
    var busy: String?
    var now = Date()
    var switches: PanelSection?
    var offload: OffloadConfig? = nil, result: String? = nil, hasScreen = false
}

func panelHeader(_ p: PanelInput) -> PanelHeader {
    let s = p.snap, g = s.gateway, kind = Kind.from(s, busy: p.busy != nil)
    var subtitle = "OpenClaw gateway not running"
    if s.updatedAt == .distantPast {
        subtitle = "Connecting to OpenClaw…"
    } else if g.live {
        var parts = ["OpenClaw \(g.version ?? "")".trimmingCharacters(in: .whitespaces)]
        if let up = g.uptimeSeconds { parts.append("up \(formatDurationShort(up))") }
        if g.ready == false { parts.append("not ready") }
        subtitle = parts.joined(separator: " · ")
    }
    return PanelHeader(name: p.name, subtitle: subtitle, state: kind.title, tint: kind.tint, icon: kind.glyph)
}

func panelSections(_ p: PanelInput) -> [PanelSection] {
    let s = p.snap
    var out = [PanelSection(title: "Activity", items: activityItems(p))]
    if let c = p.context, s.gateway.live || c.live {
        out.append(PanelSection(title: "Context", trailing: p.contextLabel ?? c.label, items: contextItems(c)))
    }
    out.append(PanelSection(title: "Model", trailing: s.model.reachable ? runtimeShort(s.model.runtime) : nil, items: modelItems(p)))
    if let w = s.power {
        out.append(PanelSection(title: "Power", trailing: w.externalConnected ? (w.isCharging ? "Charging" : "Plugged in") : "On battery",
                                items: powerItems(w, s)))
    }
    if let d = s.drives, !d.isStale(at: p.now), Calendar.current.isDate(d.updatedAt, inSameDayAs: p.now) {
        out.append(PanelSection(title: "Drives", trailing: "WriteBrake", items: d.drives.map { driveItem($0, window: d.window(at: p.now)) }))
    }
    let horizon = s.horizon.flatMap { $0.isStale(at: p.now) ? nil : $0 }
    if let l = s.learning {
        out.append(PanelSection(title: "Learning & Hygiene", trailing: l.projectsTracked > 0 ? "\(l.projectsTracked) projects" : "\(l.windowHours)h",
                                items: learningItems(l, horizon?.measures ?? [])))
    }
    if let h = horizon, !h.tasks.isEmpty {
        out.append(PanelSection(title: "Horizon", trailing: "\(h.tasks.filter { $0.state == "done" }.count) of \(h.tasks.count) done",
                                items: horizonItems(h, now: p.now)))
    }
    if let rows = s.schedule {
        out.append(PanelSection(title: "Schedule", trailing: s.gateway.live ? "\(rows.filter(\.enabled).count) active" : "Last saved",
                                items: scheduleItems(rows, live: s.gateway.live, now: p.now)))
    }
    if let o = p.offload, o.light != nil || o.deep != nil || o.restore != nil { out.append(PanelSection(title: "Pause", items: pauseItems(p, o))) }
    if p.hasScreen { out.append(PanelSection(title: "", items: [PanelItem(kind: .actions, parts: [PanelPart(label: "See \(p.name)’s screen", icon: "display", action: "screen")])])) }
    if let switches = p.switches { out.append(switches) }; return out
}
private func pauseItems(_ p: PanelInput, _ o: OffloadConfig) -> [PanelItem] {
    let b = [o.light != nil ? PanelPart(label: "Light", icon: "pause", action: "light", help: o.lightLabel ?? "Release the model's memory; resumes in seconds", confirm: "Pause \(p.name) (light)?") : nil, o.deep != nil ? PanelPart(label: "Deep", icon: "moon.zzz", action: "deep", help: o.deepLabel ?? "Stop the model server; frees the most memory", confirm: "Pause \(p.name) (deep)?") : nil].compactMap { $0 }
    return (p.busy.map { [PanelItem(kind: .row, icon: "hourglass", title: $0, tint: .blue, working: true)] }
        ?? (p.snap.offload.active ? [PanelItem(kind: .row, icon: "pause.circle.fill", title: "Paused" + (p.snap.offload.mode.map { " (\($0))" } ?? ""), trailing: p.snap.offload.purpose, tint: .indigo)] + (o.restore != nil ? [PanelItem(kind: .actions, parts: [PanelPart(label: "Resume \(p.name)", tint: .blue, icon: "play.fill", action: "restore")])] : [])
            : (b.isEmpty ? [] : [PanelItem(kind: .actions, parts: b)]) + [PanelItem(kind: .note, title: "Pause \(p.name) and free its memory for another task. Resume with one click.")])) + (p.result.map { [PanelItem(kind: .note, title: $0)] } ?? [])
}

// MARK: - sections

private func bar(_ value: Double, _ tint: PanelTint) -> PanelItem { PanelItem(kind: .bar, tint: tint, value: min(max(value, 0), 1)) }

private func activityItems(_ p: PanelInput) -> [PanelItem] {
    let s = p.snap
    if s.updatedAt == .distantPast { return [PanelItem(kind: .row, icon: "ellipsis.circle", title: "Checking…")] }
    if !s.gateway.live {
        let place = p.gatewayURL.map { "Expected at \($0). Start OpenClaw, or set the address in Settings." } ?? "Start OpenClaw on the Mac."
        return [PanelItem(kind: .row, icon: "bolt.horizontal.circle", title: "Gateway not running", tint: .red),
                PanelItem(kind: .note, title: place)]
    }
    var rows: [PanelItem] = []
    if let busy = p.busy { rows.append(PanelItem(kind: .row, icon: "hourglass", title: busy, tint: .blue)) }
    if s.offload.active {
        rows.append(PanelItem(kind: .row, icon: "pause.circle.fill", title: "Paused" + (s.offload.mode.map { " (\($0))" } ?? ""),
                              trailing: s.offload.purpose, tint: .indigo))
    }
    for job in s.activity.running {
        rows.append(PanelItem(kind: .row, icon: "play.circle.fill", title: job.name,
                              trailing: formatDuration(p.now.timeIntervalSince(job.runningSince ?? p.now)), tint: .blue))
    }
    let n = s.model.activeRequests
    if n > 0 {
        rows.append(PanelItem(kind: .row, icon: "waveform", title: "Model is generating", trailing: n == 1 ? "1 request" : "\(n) requests", tint: .blue))
    }
    if rows.isEmpty {
        rows.append(s.activity.known
                    ? PanelItem(kind: .row, icon: "checkmark.circle.fill", title: "Nothing running", tint: .green)
                    : PanelItem(kind: .row, icon: "ellipsis.circle", title: "Checking scheduled jobs"))
    }
    if let b = s.busy { rows.append(PanelItem(kind: .row, icon: "cpu", title: "Busiest program", trailing: b.text, tint: .orange)) }
    for job in s.activity.waiting { rows.append(PanelItem(kind: .row, icon: "hourglass", title: job.name, trailing: "Waiting")) }
    if let next = s.activity.next, let at = next.nextRun {
        let delta = at.timeIntervalSince(p.now)
        rows.append(PanelItem(kind: .row, icon: "clock", title: next.name,
                              trailing: delta < 60 ? "now" : delta < 10_800 ? "in \(formatDuration(delta))" : formatDay(at, now: p.now)))
    }
    for job in s.activity.failed {
        rows.append(PanelItem(kind: .row, icon: "exclamationmark.triangle.fill", title: job.name, trailing: "last run failed",
                              tint: .orange, trailingTint: .orange))
    }
    if !s.gateway.failing.isEmpty {
        rows.append(PanelItem(kind: .row, icon: "exclamationmark.circle.fill",
                              title: "Not ready: " + s.gateway.failing.joined(separator: ", "), tint: .orange))
    }
    if let e = s.activity.error { rows.append(PanelItem(kind: .row, icon: "questionmark.circle", title: e)) }
    return rows
}

private func contextItems(_ c: ContextNow) -> [PanelItem] {
    let part: Double? = c.tokens.flatMap { t in c.window.flatMap { $0 > 0 ? t / $0 : nil } }
    var top = PanelItem(kind: .figure, sub: "Size shows at the next model call")
    if let t = c.tokens {
        top.title = formatTokens(t)
        top.sub = c.window.map { "of \(formatTokens($0)) tokens" } ?? "tokens"
        top.trailing = part.map { "\(Int(($0 * 100).rounded()))%" }
    }
    var foot = [PanelPart(label: c.phase, tint: c.live ? .blue : .muted, icon: c.live ? "waveform" : c.phase == "Idle" ? "pause.circle" : "ellipsis")]
    if let n = c.compactions {
        foot.append(PanelPart(label: n == 0 ? "Not compacted" : n == 1 ? "Compacted once" : "Compacted \(n)×",
                              tint: n > 0 ? .purple : .muted, icon: "arrow.triangle.2.circlepath"))
    }
    let f = part ?? 0
    return [PanelItem(kind: .group, items: [top, bar(f, f > 0.9 ? .red : f > 0.75 ? .orange : .blue), PanelItem(kind: .foot, parts: foot)])]
}

private func modelItems(_ p: PanelInput) -> [PanelItem] {
    let s = p.snap, m = s.model
    guard m.reachable else {
        let paused = s.offload.active
        let text = paused ? pausedModelText(s.offload) + ". It loads again when the pause ends."
            : m.modelID == nil ? "Looking for the model server of your default OpenClaw model."
            : s.active?.fromSession == true ? "Not loaded right now; it loads when the next request arrives." : "Model server: \(m.runtime)"
        return [PanelItem(kind: .row, icon: paused ? "pause.circle" : m.modelID == nil ? "questionmark.circle" : "cloud",
                          title: m.modelID.map(shortModelName) ?? (paused ? "Model" : "No local model found")),
                PanelItem(kind: .note, title: text)] + memoryItems(p)
    }
    let short = m.modelID.map(shortModelName) ?? "Unknown model"
    let speed = s.liveTokensPerSecond ?? m.decodeTokensPerSecond
    let live = s.liveTokensPerSecond != nil
    var out = [
        PanelItem(kind: .heading, title: short, sub: m.modelID == short ? nil : m.modelID,
                  badges: [m.weightBadge, s.active?.effort.map(effortLabel), m.note].compactMap { $0 }),
        PanelItem(kind: .tiles, tiles: [
            PanelTile(icon: "speedometer", label: "Speed", value: speed.map { String(format: "%.0f tok/s", $0) } ?? "—",
                      note: live ? "live" : speed != nil ? "typical" : nil, tint: live ? .blue : nil),
            PanelTile(icon: "timer", label: "First token", value: m.ttftSeconds.map { String(format: "%.1f s", $0) } ?? "—",
                      note: m.ttftSeconds != nil ? "typical" : nil),
            PanelTile(icon: "square.stack.3d.up", label: "KV cache", value: m.kvAllocated.map(formatBytes) ?? "—",
                      note: m.kvBits.map { $0 >= 16 ? "16-bit" : "\(Int($0))-bit" }),
        ]),
    ] + memoryItems(p)
    if let w = m.weightsBits, let weights = m.weightQuality {
        let kv = m.kvBits.map { Quality.kv(bits: $0) }
        let kept = weights * (kv ?? 100) / 100
        out.append(PanelItem(kind: .group, items: [
            PanelItem(kind: .line, icon: "info.circle", title: "Quality kept vs BF16", trailing: Quality.percent(kept)),
            bar(kept / 100, kept >= 97 ? .green : kept >= 93 ? .yellow : kept >= 85 ? .orange : .red),
        ], help: qualityHelp(weightsBits: w, weights: weights, kv: kv)))
    }
    out.append(PanelItem(kind: .fold, title: "Details", items: detailItems(s)))
    return out
}

/// Mac memory as one stacked bar: the assistant, everything else, free.
private func memoryItems(_ p: PanelInput) -> [PanelItem] {
    guard let mem = p.snap.memory, mem.total > 0 else { return [] }
    let m = p.snap.model
    let own = min(m.processFootprint ?? m.memoryInUse ?? 0, mem.used), other = max(0, mem.used - own)
    var top = PanelItem(kind: .line, title: "Memory", trailing: "\(formatBytes(mem.free)) available of \(formatBytes(mem.total))")
    if let q = m.memoryPressure, !["normal", "nominal"].contains(q.lowercased()) {
        top.pill = PanelPart(label: pressureLabel(q), tint: ["critical", "urgent"].contains(q.lowercased()) ? .red
                             : ["warning", "warn"].contains(q.lowercased()) ? .orange : .muted)
    }
    var legend = [PanelPart(label: "Other \(formatBytes(other))", tint: .other), PanelPart(label: "Available \(formatBytes(mem.free))", tint: .free)]
    if own > 0 { legend.insert(PanelPart(label: "\(p.name) \(formatBytes(own))", tint: .blue), at: 0) }
    return [PanelItem(kind: .group, items: [
        top, PanelItem(kind: .bar, parts: [PanelPart(label: "", tint: .blue, value: own / mem.total), PanelPart(label: "", tint: .other, value: other / mem.total)]),
        PanelItem(kind: .legend, parts: legend),
    ])]
}

private func detailItems(_ s: Snapshot) -> [PanelItem] {
    let m = s.model
    var out: [PanelItem] = []
    func add(_ label: String, _ value: String?) { if let value { out.append(PanelItem(kind: .pair, title: label, trailing: value)) } }
    add("Runtime", m.runtime)
    add("In use", (s.active?.alias).map { $0 + (s.active?.fromSession == true ? " (running session)" : " (default)") })
    add("Served as", m.servedNames.isEmpty ? nil : m.servedNames.joined(separator: ", "))
    add("Weights", m.weightsLabel ?? "unknown")
    add("On disk", m.weightsOnDisk.map { formatBytes($0) })
    add("Weights keep", m.weightQuality.map { "\(Quality.percent($0)) of BF16 (estimate)" })
    add("KV cache", m.kvLabel ?? "not reported")
    add("KV memory", m.kvAllocated.map { a in (m.kvActive.map { "\(formatBytes($0)) used of " } ?? "") + "\(formatBytes(a)) reserved" })
    add("KV keeps", m.kvBits.map { "\(Quality.percent(Quality.kv(bits: $0))) of BF16 (estimate)" })
    add("Max context", m.contextTokens.map { "\(formatInt($0)) tokens" })
    add("GPU memory", m.memoryInUse.map { formatBytes($0) + (m.memoryPeak.map { ", peak \(formatBytes($0))" } ?? "") })
    add("Typical speed", m.decodeTokensPerSecond.map { String(format: "%.0f tok/s", $0) })
    add("Prompt cache", m.cacheHitRate.map { String(format: "%.0f%% hits", $0 * 100) })
    add("Speculative", m.speculative.map { $0 ? "On (draft model)" : "Off" })
    if m.weightsReleased { add("Weights", "Released from memory") }
    return out
}

private func powerItems(_ p: PowerStatus, _ s: Snapshot) -> [PanelItem] {
    let pct = p.batteryPercent >= 0 ? p.batteryPercent : nil
    let tint: PanelTint = pct.map { $0 <= 10 ? .red : $0 <= 20 ? .orange : .green } ?? .muted
    let level = pct.map { $0 > 75 ? 100 : $0 > 50 ? 75 : $0 > 25 ? 50 : $0 > 5 ? 25 : 0 }
    var note: String?, noteTint: PanelTint?
    if p.externalConnected {
        note = p.adapterMaxWatts.map { "\($0) W max" }
        if let w = p.batteryWatts, w < -2 { note = "−\(fmtW(abs(w))) batt"; noteTint = .orange }
        else if p.isCharging, let w = p.batteryWatts, w > 2 { note = "+\(fmtW(w)) chg"; noteTint = .green }
    } else {
        note = p.batteryWatts.map { "\(fmtW(abs($0))) draw" } ?? "on battery"
    }
    let first = p.systemWatts != nil
        ? PanelTile(icon: "bolt.circle", label: "System", value: fmtW(p.systemWatts), note: p.socWatts.map { "SoC \(fmtW($0))" } ?? "live", tint: .blue)
        : PanelTile(icon: "cpu", label: "CPU", value: fmtW(p.cpuWatts), note: p.cpuWatts != nil ? "live" : nil, tint: .blue)
    var out = [
        PanelItem(kind: .group, items: [
            PanelItem(kind: .line, icon: level.map { "battery.\($0)percent" } ?? "desktopcomputer", title: "Battery", trailing: pct.map { "\($0)%" } ?? "—",
                      tint: tint, pill: PanelPart(label: p.powerMode, tint: p.powerMode == "High Power" ? .orange : p.powerMode == "Low Power" ? .green : .blue)),
            bar(Double(pct ?? 0) / 100, tint),
        ]),
        PanelItem(kind: .tiles, tiles: [
            first,
            PanelTile(icon: "square.grid.2x2", label: "GPU", value: fmtW(p.gpuWatts), note: p.gpuWatts != nil ? "live" : nil, tint: .blue),
            PanelTile(icon: "bolt.fill", label: "Adapter", value: p.externalConnected ? fmtW(p.adapterWatts) : "Unplugged", note: note, tint: noteTint),
        ]),
    ]
    if let e = computeEfficiency(power: p, model: s.model, liveSpeed: s.liveTokensPerSecond) { out.append(efficiencyItem(e, p, s.model)) }
    return out
}

private func efficiencyItem(_ e: PowerEfficiency, _ p: PowerStatus, _ m: ModelStatus) -> PanelItem {
    let tint: PanelTint = ["Eco": .green, "Cruise": .teal, "Auto": .blue, "Burst": .orange][e.zone] ?? .muted
    let preset = p.governor.flatMap { cruisePresetLabel($0.cruisePreset) }, burst = p.governor?.highPowerBurst == true
    var summary = e.zoneDetail
    if e.live, let wh = e.whPer1kTokens, let tpw = e.tokensPerWatt {
        summary = String(format: "%.2f Wh/1k · %.2f tok/W", wh, tpw)
    } else if m.requests.contains(where: { $0.phase.hasPrefix("prefill") }) {
        let reading = m.prefillTokensPerSecond.flatMap { $0 > 1 ? " · \(Int($0.rounded())) tok/s" : nil } ?? ""
        summary = "Prefilling\(reading) · \(fmtW(e.systemWatts))"
    } else if let preset {
        summary = burst ? "\(preset) · Burst ready" : preset
    }
    let ceiling = Double(max(p.adapterMaxWatts ?? 96, 96))
    var gauge = bar(e.systemWatts / ceiling, tint)
    gauge.band = [55 / ceiling, 74 / ceiling]
    return PanelItem(kind: .group, items: [
        PanelItem(kind: .line, title: "Efficiency", trailing: summary, pill: PanelPart(label: e.zone, tint: tint)),
        gauge,
        PanelItem(kind: .scale, parts: [
            PanelPart(label: "Eco <55 W", tint: .subtle), PanelPart(label: "Cruise 55–74 W", tint: e.zone == "Cruise" ? .teal : .muted),
            PanelPart(label: e.live && preset != nil ? preset! + (burst ? " · Burst" : "") : "\(Int(ceiling)) W", tint: .subtle),
        ]),
    ], help: "Live whole-Mac wattage and token energy efficiency (Wh per 1,000 tokens). The shaded band marks the 55–74 W long-haul cruise window.")
}

private func learningItems(_ l: LearningStatus, _ measures: [HorizonMeasure]) -> [PanelItem] {
    var out = [PanelItem(kind: .group, items: [
        PanelItem(kind: .line, title: "\(l.totalRuns) runs · \(l.frictionRuns) friction · \(l.failedRuns) failed", trailing: "\(l.cleanPercent)% clean"),
        bar(Double(l.cleanPercent) / 100, l.cleanPercent >= 80 ? .green : l.cleanPercent >= 50 ? .blue : .orange),
    ])]
    if let passed = l.evalPassed, let total = l.evalTotal {
        let ok = passed == total
        out.append(PanelItem(kind: .row, icon: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", title: "RSI benchmark",
                             trailing: "\(passed)/\(total) offline tests", tint: ok ? .green : .orange, trailingTint: ok ? .green : .orange))
    }
    if let d = l.lastCleanupDate {
        out.append(PanelItem(kind: .row, icon: "sparkles", title: "Auto-cleanup", trailing: "\(l.lastCleanupCount) quarantined · \(shortISODate(d))", tint: .green))
    }
    if let first = measures.first {
        out.append(PanelItem(kind: .rule))
        out.append(PanelItem(kind: .note, title: "First week" + (first.since.map { " (from \(shortISODate($0)))" } ?? "") + " → last 7 days"))
        for m in measures {
            let tint: PanelTint = m.improved.map { $0 ? .green : .orange } ?? .muted
            out.append(PanelItem(kind: .row, icon: m.now == m.baseline ? "equal" : m.now > m.baseline ? "arrow.up.right" : "arrow.down.right",
                                 title: m.title, trailing: m.text, tint: tint, trailingTint: tint))
        }
    }
    return out
}

func formatDate(_ at: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "d MMM yyyy"
    return f.string(from: at)
}

private func driveItem(_ d: DriveWrites, window: String) -> PanelItem {
    PanelItem(kind: .task, title: d.name, sub: d.totalText,
              trailing: formatWritten(d.today) + " · " + window)
}

private func horizonItems(_ h: HorizonStatus, now: Date) -> [PanelItem] {
    h.tasks.map { t in
        var foot = [PanelPart(label: t.step ?? "")]
        if let n = t.toFix, n > 0 { foot.append(PanelPart(label: "\(n) to fix", tint: .orange)) }
        foot.append(PanelPart(label: horizonFinish(t, stale: h.isStale(at: now), now: now)))
        return PanelItem(kind: .group, items: [
            PanelItem(kind: .line, title: t.title, trailing: "\(t.percent)%", tint: .text, badges: t.goal.map { ["goal " + $0] }),
            bar(Double(t.percent) / 100, t.state == "done" ? .green : .blue), PanelItem(kind: .foot, parts: foot),
        ])
    }
}

// MARK: - schedule

struct ScheduleRow: Equatable {
    var name: String
    var enabled: Bool
    var kind: String
    var expression: String? = nil
    var timezone: String? = nil
    var everyMs: Int64? = nil
    var next: Date? = nil
    var running = false
    var waiting = false
    var failed = false

    var recurrence: String {
        if kind == "at" { return "One time" }
        if kind == "every", let every = everyMs, every > 0 { return "Every " + formatDuration(Double(every) / 1000).replacingOccurrences(of: " h 0 min", with: " h") }
        guard kind == "cron", let expression else { return "Scheduled" }
        let zone = timezone.flatMap { $0 == TimeZone.current.identifier ? nil : " · " + $0 } ?? ""
        let f = expression.split(separator: " ").map(String.init)
        guard f.count == 5, let minute = Int(f[0]), f[2] == "*", f[3] == "*" else { return "Cron · " + expression + zone }
        let min = String(format: "%02d", minute)
        if f[4] == "*" {
            if f[1] == "*" { return "Hourly · minute " + min + zone }
            if f[1].hasPrefix("*/"), let n = Int(f[1].dropFirst(2)) { return "Every \(n) hours · minute " + min + zone }
        }
        let hours = f[1].split(separator: ",").map { Int($0) }, days = f[4].split(separator: ",").map { Int($0) }
        guard !hours.contains(where: { $0 == nil || $0! > 23 }), f[4] == "*" || !days.contains(where: { $0 == nil || $0! < 0 || $0! > 7 }) else {
            return "Cron · " + expression + zone
        }
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let when = f[4] == "*" ? "Daily" : days.map { names[$0! % 7] }.joined(separator: ", ")
        return when + " · " + hours.map { String(format: "%02d", $0!) + ":" + min }.joined(separator: ", ") + zone
    }
}

private func scheduleItems(_ rows: [ScheduleRow], live: Bool, now: Date) -> [PanelItem] {
    if rows.isEmpty { return [PanelItem(kind: .note, title: "No scheduled tasks")] }
    let ordered = rows.sorted {
        if $0.enabled != $1.enabled { return $0.enabled }
        let a = $0.next ?? .distantFuture, b = $1.next ?? .distantFuture
        return a == b ? $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending : a < b
    }
    func item(_ r: ScheduleRow) -> PanelItem {
        let state = live && r.running ? "Running" : live && r.waiting ? "Waiting" : r.enabled ? r.next.map { formatDay($0, now: now) } ?? "—" : "Paused"
        return PanelItem(kind: .task, title: r.name, sub: r.recurrence + (r.failed ? " · Last run failed" : ""), trailing: state, trailingTint: live && r.running ? .blue : r.failed ? .orange : nil)
    }
    var out: [PanelItem] = [], more: [PanelItem] = []
    var remaining = 3
    for row in ordered {
        if row.running || row.waiting || row.failed {
            out.append(item(row))
        } else if remaining > 0 && row.enabled && row.next != nil {
            out.append(item(row))
            remaining -= 1
        } else {
            more.append(item(row))
        }
    }
    if !more.isEmpty { out.append(PanelItem(kind: .fold, title: "\(more.count) more", items: more)) }
    return out
}

/// "21:00" today, else "25 Dec · 21:00".
func formatDay(_ at: Date, now: Date, timeZone: TimeZone = .current) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = timeZone
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    f.dateFormat = calendar.isDate(at, inSameDayAs: now) ? "HH:mm" : "d MMM · HH:mm"
    return f.string(from: at)
}

private func shortISODate(_ iso: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    guard let date = f.date(from: iso) else { return iso }
    f.dateFormat = "MMM d"
    return f.string(from: date)
}

func panelJSON(_ p: PanelInput) -> [String: Any] {
    func object<T: Encodable>(_ v: T) -> Any { (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(v))) ?? NSNull() }
    return ["version": appVersion, "header": object(panelHeader(p)), "sections": object(panelSections(p))]
}
