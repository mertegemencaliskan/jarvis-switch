import Foundation

/// One-shot synchronous probe for the command-line modes. With sampleSpeed, a second model sample one
/// second later gives a live tokens-per-second figure while the model is writing.
func probeOnce(_ r: Resolved, sampleSpeed: Bool = true) -> Snapshot {
    var s = Snapshot()
    s.gateway = probeGateway(r.gatewayURL, withReadiness: true)
    if s.gateway.live {
        s.activity = defaultCronDBPath(openclawConfig: r.openclawConfigPath).flatMap(readSchedule)?.activity
            ?? probeActivity(cli: r.cli, env: r.cliEnv)
    }
    if s.gateway.live, let path = sessionStorePath(cli: r.cli, env: r.cliEnv) { s.sessions = readSessions(path) ?? [] }
    let active = activeModel(s.sessions, r)
    s.active = active
    s.model = probeModel(baseURL: active.baseURL, configuredModel: active.alias)
    s.offload = readOffloadState(r.pauseMarker)
    s.memory = systemMemory()
    s.power = samplePowerOnce(metricsDir: r.metricsDir)
    s.learning = probeLearning(metricsDir: r.metricsDir)
    s.horizon = probeHorizon(metricsDir: r.metricsDir)
    s.drives = probeDrives()
    s.updatedAt = Date()
    if sampleSpeed && s.model.requests.contains(where: { $0.phase == "decode" || $0.phase == "decoding" }) {
        Thread.sleep(forTimeInterval: 1)
        var next = s
        next.model = probeModel(baseURL: active.baseURL, configuredModel: active.alias)
        next.updatedAt = Date()
        next.liveTokensPerSecond = liveSpeed(previous: s, current: next)
        s = next
    }
    return s
}

private let iso: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

/// Machine-readable status (`jarvis-switch --status --json`). Missing values are left out, never guessed.
func statusJSON(name: String, kind: Kind, _ s: Snapshot, offloadConfigured: Bool, gatewayURL: String,
                lastLive: [String: Double] = [:]) -> [String: Any] {
    var out: [String: Any] = [
        "name": name,
        "state": kind.title.lowercased(),
        "checkedAt": iso.string(from: s.updatedAt),
        "app": ["name": "jarvis-switch", "version": appVersion],
    ]
    var g: [String: Any] = ["url": gatewayURL, "live": s.gateway.live]
    if let v = s.gateway.version { g["version"] = v }
    if let r = s.gateway.ready { g["ready"] = r }
    if let u = s.gateway.uptimeSeconds { g["uptimeSeconds"] = Int(u) }
    if !s.gateway.failing.isEmpty { g["failing"] = s.gateway.failing }
    out["gateway"] = g

    var jobs: [String: Any] = ["known": s.activity.known]
    let now = Date()
    jobs["running"] = s.activity.running.map { ["name": $0.name, "runningSeconds": Int(now.timeIntervalSince($0.runningSince ?? now))] }
    jobs["waiting"] = s.activity.waiting.map(\.name)
    if let n = s.activity.next, let at = n.nextRun { jobs["next"] = ["name": n.name, "at": iso.string(from: at)] }
    jobs["lastRunFailed"] = s.activity.failed.map(\.name)
    if let e = s.activity.error { jobs["error"] = e }
    out["jobs"] = jobs

    let m = s.model
    var model: [String: Any] = ["reachable": m.reachable, "runtime": m.runtime, "activeRequests": m.activeRequests]
    if let id = m.modelID { model["id"] = id; model["displayName"] = shortModelName(id) }
    if let a = s.active {
        if let alias = a.alias { model["requestedAs"] = alias }
        if let e = a.effort { model["effort"] = e }
        model["activeFromSession"] = a.fromSession
    }
    if !m.servedNames.isEmpty { model["servedAs"] = m.servedNames }
    var weights: [String: Any] = [:]
    if let l = m.weightsLabel { weights["label"] = l }
    if let badge = m.weightBadge { weights["badge"] = badge }
    if let b = m.weightsBits { weights["bits"] = b }
    if let kept = m.weightQuality { weights["estimatedQualityPercent"] = kept }
    if let d = m.weightsOnDisk { weights["bytesOnDisk"] = Int(d) }
    if !weights.isEmpty { model["weights"] = weights }
    var kv: [String: Any] = [:]
    if let l = m.kvLabel { kv["label"] = l }
    if let b = m.kvBits { kv["bits"] = b; kv["estimatedQualityPercent"] = Quality.kv(bits: b) }
    if let a = m.kvAllocated { kv["reservedBytes"] = Int(a) }
    if let u = m.kvActive { kv["usedBytes"] = Int(u) }
    if !kv.isEmpty { model["kvCache"] = kv }
    if let kept = m.weightQuality {
        let combined = kept * (m.kvBits.map { Quality.kv(bits: $0) } ?? 100) / 100
        model["estimatedQualityPercent"] = (combined * 10).rounded() / 10
        model["qualityNote"] = "Rough estimate versus BF16 from published quantization studies; not measured on this model."
    }
    if let c = m.contextTokens { model["contextTokens"] = Int(c) }
    if let v = m.memoryInUse { model["memoryBytes"] = Int(v) }
    if let v = m.memoryPeak { model["peakMemoryBytes"] = Int(v) }
    if let v = m.memoryPressure { model["memoryPressure"] = v }
    if let v = m.decodeTokensPerSecond { model["decodeTokensPerSecond"] = (v * 10).rounded() / 10 }
    if let v = m.prefillTokensPerSecond { model["prefillTokensPerSecond"] = (v * 10).rounded() / 10 }
    if let v = m.ttftSeconds { model["timeToFirstTokenSeconds"] = (v * 100).rounded() / 100 }
    if let v = m.cacheHitRate { model["promptCacheHitRate"] = (v * 1000).rounded() / 1000 }
    if let v = m.speculative { model["speculativeDecoding"] = v }
    if m.weightsReleased { model["weightsReleased"] = true }
    if let live = s.liveTokensPerSecond { model["liveTokensPerSecond"] = (live * 10).rounded() / 10 }
    if !m.requests.isEmpty {
        model["requests"] = m.requests.map { r in
            ["id": r.id, "phase": r.phase, "promptTokens": Int(r.promptTokens),
             "promptProcessed": Int(r.promptProcessed), "generatedTokens": Int(r.generatedTokens)]
        }
    }
    if let f = m.processFootprint { model["processMemoryBytes"] = Int(f) }
    out["model"] = model

    if let c = contextNow(s, lastLive: lastLive) {
        var ctx: [String: Any] = ["session": c.label, "phase": c.phase, "live": c.live]
        if let t = c.tokens { ctx["tokens"] = Int(t) }
        if let w = c.window { ctx["windowTokens"] = Int(w) }
        if let t = c.tokens, let w = c.window, w > 0 { ctx["percent"] = (t / w * 1000).rounded() / 10 }
        if let n = c.compactions { ctx["compactions"] = n; ctx["compacted"] = n > 0 }
        out["context"] = ctx
    }
    if let mem = s.memory {
        var mm: [String: Any] = ["totalBytes": Int(mem.total), "usedBytes": Int(mem.used), "freeBytes": Int(mem.free)]
        if let j = m.processFootprint ?? m.memoryInUse { mm["assistantBytes"] = Int(min(j, mem.used)) }
        out["memory"] = mm
    }
    if let p = s.power {
        var pw: [String: Any] = [
            "isCharging": p.isCharging,
            "externalConnected": p.externalConnected,
        ]
        if p.batteryPercent >= 0 { pw["batteryPercent"] = p.batteryPercent }
        if p.powerMode != "—" { pw["powerMode"] = p.powerMode }
        if let w = p.systemWatts { pw["systemWatts"] = (w * 10).rounded() / 10 }
        if let w = p.socWatts { pw["socWatts"] = (w * 10).rounded() / 10 }
        if let w = p.thermalWatts { pw["thermalWatts"] = (w * 10).rounded() / 10 }
        if let w = p.cpuWatts { pw["cpuWatts"] = (w * 10).rounded() / 10 }
        if let w = p.gpuWatts { pw["gpuWatts"] = (w * 10).rounded() / 10 }
        if let w = p.adapterWatts { pw["adapterWatts"] = (w * 10).rounded() / 10 }
        if let w = p.adapterMaxWatts { pw["adapterMaxWatts"] = w }
        if let w = p.batteryWatts { pw["batteryWatts"] = (w * 10).rounded() / 10 }
        if let src = p.telemetrySource { pw["source"] = src }
        if let g = p.governor {
            var gv: [String: Any] = ["highPowerBurst": g.highPowerBurst]
            if let preset = g.cruisePreset { gv["cruisePreset"] = preset }
            if let target = g.cruiseTargetW { gv["cruiseTargetW"] = (target * 10).rounded() / 10 }
            if let duty = g.backgroundDuty { gv["backgroundDuty"] = (duty * 100).rounded() / 100 }
            if let mode = g.budgetMode { gv["budgetMode"] = mode }
            pw["governor"] = gv
        }
        if let eff = computeEfficiency(power: p, model: s.model, liveSpeed: s.liveTokensPerSecond) {
            var ef: [String: Any] = [
                "systemWatts": (eff.systemWatts * 10).rounded() / 10,
                "live": eff.live,
                "zone": eff.zone,
                "zoneDetail": eff.zoneDetail,
            ]
            if let tps = eff.tokensPerSecond { ef["tokensPerSecond"] = (tps * 10).rounded() / 10 }
            if let wh = eff.whPer1kTokens { ef["whPer1kTokens"] = (wh * 1000).rounded() / 1000 }
            if let tpw = eff.tokensPerWatt { ef["tokensPerWatt"] = (tpw * 100).rounded() / 100 }
            pw["efficiency"] = ef
        }
        out["power"] = pw
    }

    if let l = s.learning {
        var lr: [String: Any] = [
            "windowHours": l.windowHours,
            "totalRuns": l.totalRuns,
            "cleanPercent": l.cleanPercent,
            "frictionRuns": l.frictionRuns,
            "failedRuns": l.failedRuns,
            "projectsTracked": l.projectsTracked,
        ]
        if let ep = l.evalPassed { lr["evalPassed"] = ep }
        if let et = l.evalTotal { lr["evalTotal"] = et }
        if let d = l.lastCleanupDate { lr["lastCleanupDate"] = d; lr["lastCleanupCount"] = l.lastCleanupCount }
        out["learning"] = lr
    }
    if let h = s.horizon.flatMap(horizonJSON) { out["horizon"] = h }
    if let d = s.drives { out["drives"] = d.drives.map { ["name": $0.name, "todayBytes": $0.today, "totalBytes": $0.total, "wholeLife": $0.since == nil] as [String: Any] } }

    var off: [String: Any] = ["configured": offloadConfigured, "active": s.offload.active]
    if let v = s.offload.mode { off["mode"] = v }
    if let v = s.offload.purpose { off["purpose"] = v }
    out["offload"] = off
    return out
}

func jsonString(_ o: Any) -> String {
    guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
    return String(data: d, encoding: .utf8) ?? "{}"
}

/// Human-readable status (`jarvis-switch --status`).
func statusText(name: String, kind: Kind, _ s: Snapshot, offloadConfigured: Bool, gatewayURL: String) -> String {
    var out: [String] = []
    out.append("\(name): \(kind.title)")
    if s.gateway.live {
        var g = "  OpenClaw \(s.gateway.version ?? "")"
        if let up = s.gateway.uptimeSeconds { g += " · up \(formatDuration(up))" }
        if let ready = s.gateway.ready { g += ready ? " · ready" : " · NOT ready" }
        out.append(g)
    } else {
        out.append("  OpenClaw gateway not running at \(gatewayURL)")
    }
    if s.activity.known { out.append("  Jobs: \(s.activity.running.count) running · \(s.activity.waiting.count) waiting · \(s.activity.failed.count) failed") }
    for jb in s.activity.running { out.append("  Running: \(jb.name) (\(formatDuration(Date().timeIntervalSince(jb.runningSince!))))") }
    if s.activity.known && s.activity.running.isEmpty { out.append("  Nothing running") }
    for job in s.activity.waiting { out.append("  Waiting: \(job.name)") }
    if let nx = s.activity.next, let at = nx.nextRun { out.append("  Next: \(nx.name) at \(formatDay(at, now: s.updatedAt))") }
    if !s.activity.failed.isEmpty { out.append("  Last run failed: \(s.activity.failed.map(\.name).joined(separator: ", "))") }
    if let e = s.activity.error { out.append("  Jobs: \(e)") }
    if let c = contextNow(s, lastLive: [:]) {
        var line = "Context (\(c.label)): "
        if let t = c.tokens, let w = c.window { line += "\(formatTokens(t)) of \(formatTokens(w)) tokens (\(Int((t / max(w, 1) * 100).rounded()))%)" }
        else if let t = c.tokens { line += "\(formatTokens(t)) tokens" } else { line += "size unknown until the next model call" }
        line += " · \(c.phase)"
        if let n = c.compactions { line += n == 0 ? " · not compacted" : " · compacted \(n)×" }
        out.append(line)
    }
    let m = s.model
    out.append("Model")
    if m.reachable {
        out.append("  \(m.modelID ?? "unknown") · \(m.runtime)\(m.activeRequests > 0 ? " · generating" : "")")
        if let a = s.active { out.append("  In use: \(a.alias ?? "default")" + (a.effort.map { " · \(effortLabel($0).lowercased())" } ?? "")) }
        var w = "  Weights: \(m.weightsLabel ?? "quantization unknown")"
        if let d = m.weightsOnDisk { w += " · \(formatBytes(d)) on disk" }
        out.append(w)
        var kv = "  KV cache: \(m.kvLabel ?? "not reported")"
        if let a = m.kvAllocated { kv += " · \(formatBytes(a)) reserved" }
        out.append(kv)
        if let weights = m.weightQuality {
            let kvq = m.kvBits.map { Quality.kv(bits: $0) }
            var q = "  Quality kept vs BF16 (estimate): \(Quality.percent(weights * (kvq ?? 100) / 100))"
            q += " (weights \(Quality.percent(weights))" + (kvq.map { ", KV \(Quality.percent($0))" } ?? "") + ")"
            out.append(q)
        }
        if let p = m.memoryPressure { out.append("  Memory pressure: \(p)") }
        if let live = s.liveTokensPerSecond {
            out.append(String(format: "  Speed: %.0f tok/s live", live))
        } else if let tps = m.decodeTokensPerSecond {
            out.append(String(format: "  Speed: %.0f tok/s typical", tps) + (m.ttftSeconds.map { String(format: " · %.1f s to first token", $0) } ?? ""))
        }
    } else if s.offload.active {
        out.append("  \(m.modelID.map { "\($0) · " } ?? "")\(pausedModelText(s.offload))")
    } else {
        out.append("  \(m.modelID.map { "\($0) · " } ?? "")\(m.runtime)")
    }
    if let mem = s.memory {
        var line = "Memory: \(formatBytes(mem.free)) available of \(formatBytes(mem.total))"
        if let j = m.processFootprint ?? m.memoryInUse { line += " · \(name) \(formatBytes(min(j, mem.used))) · other \(formatBytes(max(0, mem.used - min(j, mem.used))))" }
        out.append(line)
    }
    if let p = s.power {
        let bat = p.batteryPercent >= 0 ? "\(p.batteryPercent)%" : "no battery"
        var line = "Power: battery \(bat) · \(p.powerMode)"
        if p.isCharging { line += " · charging" }
        if let sys = p.systemWatts { line += " · system \(fmtW(sys))" }
        if let soc = p.socWatts { line += " (SoC \(fmtW(soc)))" }
        if p.externalConnected, let w = p.adapterWatts {
            line += " · adapter \(fmtW(w))"
            if let mx = p.adapterMaxWatts { line += " of \(mx) W" }
        }
        if let bw = p.batteryWatts, abs(bw) >= 1.5 {
            line += bw < 0 ? " · battery −\(fmtW(abs(bw)))" : " · +\(fmtW(bw)) chg"
        }
        if let c = p.cpuWatts { line += " · CPU \(fmtW(c))" }
        if let g = p.gpuWatts { line += " · GPU \(fmtW(g))" }
        out.append(line)
        if let eff = computeEfficiency(power: p, model: s.model, liveSpeed: s.liveTokensPerSecond) {
            var eline = "  Efficiency: \(eff.zone) (\(eff.zoneDetail))"
            if eff.live, let wh = eff.whPer1kTokens, let tpw = eff.tokensPerWatt {
                eline += String(format: " · %.2f Wh/1k tok · %.2f tok/W live", wh, tpw)
            }
            if let g = p.governor, let preset = cruisePresetLabel(g.cruisePreset) {
                eline += " · \(preset)" + (g.highPowerBurst ? " + High Power burst" : "")
            }
            out.append(eline)
        }
    }
    if let l = s.learning {
        let scope = l.projectsTracked > 0 ? "\(l.windowHours)h · \(l.projectsTracked) projects" : "\(l.windowHours)h"
        out.append("Learning & Hygiene (\(scope))")
        out.append("  \(l.totalRuns) runs · \(l.frictionRuns) friction · \(l.failedRuns) failed · \(l.cleanPercent)% clean")
        if let ep = l.evalPassed, let et = l.evalTotal { out.append("  RSI benchmark: \(ep)/\(et) offline tests") }
        if let d = l.lastCleanupDate { out.append("  Auto-cleanup: \(l.lastCleanupCount) quarantined · \(d)") }
    }
    if let d = s.drives {
        out.append("Drives")
        for x in d.drives { out.append("  \(x.name): \(formatWritten(x.today)) \(d.window(at: Date())) · \(x.totalText)") }
    }
    if let h = s.horizon {
        out.append("Horizon")
        let now = Date()
        for t in h.tasks {
            let parts = [t.step, (t.toFix ?? 0) > 0 ? "\(t.toFix!) to fix" : nil, horizonFinish(t, stale: h.isStale(at: now), now: now)]
            out.append("  \(t.title): \(t.percent)% · " + parts.compactMap { $0 }.joined(separator: " · "))
        }
        for m in h.measures ?? [] { out.append("  \(m.title): \(m.text)" + (m.improved.map { $0 ? " (better)" : " (worse)" } ?? "")) }
    }
    if offloadConfigured {
        out.append("Pause: " + (s.offload.active ? "paused" + (s.offload.mode.map { " (\($0))" } ?? "") : "available"))
    }
    return out.joined(separator: "\n")
}
