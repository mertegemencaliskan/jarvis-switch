import Foundation

// MARK: - OpenClaw gateway (unauthenticated health probes)

struct GatewayStatus {
    var live = false
    var ready: Bool?
    var failing: [String] = []
    var version: String?
    var uptimeSeconds: Double?
}

func probeGateway(_ base: String, withReadiness: Bool) -> GatewayStatus {
    var g = GatewayStatus()
    let start = httpGET(base + "/startupz", timeout: 2)
    if start.status == 200, let o = parseJSON(start.data) {
        g.live = true
        g.version = j(o, "version") as? String
        g.uptimeSeconds = num(j(o, "uptimeMs")).map { $0 / 1000 }
    } else {
        let h = httpGET(base + "/healthz", timeout: 2)
        g.live = h.status == 200 && (j(parseJSON(h.data), "ok") as? Bool) == true
    }
    if g.live && withReadiness {
        let r = httpGET(base + "/readyz", timeout: 3)
        if let o = parseJSON(r.data) {
            g.ready = (j(o, "ready") as? Bool) ?? (r.status == 200)
            g.failing = (j(o, "failing") as? [Any])?.compactMap { $0 as? String } ?? []
        }
    }
    return g
}

// MARK: - Scheduled jobs (openclaw cron list --json; ~1 s, polled slowly)

struct Job {
    let name: String
    let runningSince: Date?
    let nextRun: Date?
    let lastFailed: Bool
    let enabled: Bool
    var isDeferred = false
}

struct ActivityStatus {
    var known = false
    var error: String?
    var jobs: [Job] = []
    var running: [Job] { jobs.filter { $0.runningSince != nil } }
    var waiting: [Job] { jobs.filter { $0.enabled && $0.isDeferred && $0.runningSince == nil } }
    /// Jobs whose last run failed and that are not being re-run right now.
    var failed: [Job] { jobs.filter { $0.enabled && $0.lastFailed && $0.runningSince == nil } }
    var next: Job? {
        jobs.filter { $0.enabled && !$0.isDeferred && $0.runningSince == nil && $0.nextRun != nil }
            .min { $0.nextRun! < $1.nextRun! }
    }
}

/// The program that keeps this Mac's processor busiest, so resting never hides why the fans are on.
struct BusyProgram: Equatable {
    let name: String
    let cores: Double
    var text: String { "\(name) · \(Int(cores.rounded())) cores" }

    /// Busiest name between two looks at {process: (name, seconds of processor time)}; below two cores nobody hears it.
    static func between(_ old: [Int32: (String, Double)], _ new: [Int32: (String, Double)], seconds: Double) -> BusyProgram? {
        var sum: [String: Double] = [:]
        for (pid, now) in new {
            let before = old[pid].flatMap { $0.0 == now.0 && $0.1 <= now.1 ? $0.1 : nil } ?? 0
            sum[now.0, default: 0] += now.1 - before
        }
        guard seconds > 0, let top = sum.max(by: { $0.value < $1.value }), top.value / seconds >= 2 else { return nil }
        return BusyProgram(name: top.key, cores: top.value / seconds)
    }
}

/// Looks every five seconds at the programs of this user.
final class BusyProbe {
    private var last: [Int32: (String, Double)] = [:], at = Date.distantPast, result: BusyProgram?

    func look() -> BusyProgram? {
        let seconds = Date().timeIntervalSince(at)
        guard seconds >= 5 else { return result }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        var pids = [Int32](repeating: 0, count: 20_000), new: [Int32: (String, Double)] = [:]
        let n = Int(proc_listallpids(&pids, Int32(pids.count * 4)))
        for pid in pids.prefix(max(0, n)) where pid > 0 {
            var t = proc_taskinfo(), name = [CChar](repeating: 0, count: 64)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &t, Int32(MemoryLayout<proc_taskinfo>.size)) > 0, proc_name(pid, &name, 64) > 0 else { continue }
            new[pid] = (String(cString: name), Double(t.pti_total_user + t.pti_total_system) * Double(base.numer) / Double(base.denom) / 1e9)
        }
        result = seconds < 60 ? BusyProgram.between(last, new, seconds: seconds) : nil      // after sleep: start afresh
        (last, at) = (new, Date())
        return result
    }
}

func probeActivity(cli: String?, env: [String: String]) -> ActivityStatus {
    var a = ActivityStatus()
    guard let cli = cli else { a.error = "openclaw CLI not found (set openclawCLI in config)"; return a }
    let r = runCommand([cli, "cron", "list", "--json"], timeout: 20, env: env)
    guard let o = lastJSONObject(r.output), let jobs = o["jobs"] as? [[String: Any]] else {
        a.error = r.code == 0 ? "unexpected cron output" : "cron list failed"
        return a
    }
    a.known = true
    a.jobs = jobs.map { jb in
        let st = jb["state"] as? [String: Any]
        let date: (Any?) -> Date? = { v in num(v).map { Date(timeIntervalSince1970: $0 / 1000) } }
        let last = (st?["lastRunStatus"] as? String) ?? (st?["lastStatus"] as? String)
        return Job(name: (jb["name"] as? String) ?? (jb["id"] as? String) ?? "job",
                   runningSince: date(st?["runningAtMs"]), nextRun: date(st?["nextRunAtMs"]),
                   lastFailed: last == "error" || last == "failed", enabled: (jb["enabled"] as? Bool) ?? true,
                   isDeferred: st?["admissionDeferred"] is [String: Any])
    }
    return a
}

// MARK: - Model server (Splash, LM Studio, Ollama, or any OpenAI-compatible server)

struct ModelStatus: Codable {
    var reachable = false
    var runtime = "unknown"
    var modelID: String?
    var servedNames: [String] = []
    var weightsLabel: String?
    var weightsBits: Double?
    var weightsOnDisk: Double?
    var kvLabel: String?
    var kvBits: Double?
    var kvAllocated: Double?
    var kvActive: Double?
    var contextTokens: Double?
    var memoryInUse: Double?
    var memoryPeak: Double?
    var memoryPressure: String?
    var activeRequests = 0
    var ttftSeconds: Double?
    var decodeTokensPerSecond: Double?
    var liveDecodeBatchTokensPerSecond: Double?
    var prefillTokensPerSecond: Double?
    var cacheHitRate: Double?
    var speculative: Bool?
    var weightsReleased = false
    var note: String?
    /// Set while probing a model folder; true when main `.gguf` shards were found (before the
    /// GGUF label measurement decides the final `weightFormat`). Not a display field.
    var ggufDetected = false
    /// In-flight requests (Splash reports these), for live context size and live speed.
    var requests: [LiveRequest] = []
    /// What the model server process takes in RAM (Activity Monitor's "Memory"), when known.
    var processFootprint: Double?
    var draftAcceptRate: Double?
    var weightFormat: String?

    var weightBadge: String? {
        weightFormat ?? weightsBits.map { $0 == 16 ? "BF16" : "\(Int($0))-bit" }
    }

    var weightQuality: Double? {
        // The generic estimates do not cover GGUF importance quantization (IQ*), whose nominal
        // bits understate quality. GGUF header measurements still return nil for IQ* labels;
        // header-measured non-IQ quants (Q*/TQ*/MXFP4) use the measured average bpw.
        guard weightFormat?.hasPrefix("IQ") != true, weightFormat?.hasPrefix("UD-IQ") != true else { return nil }
        return weightsBits.map { Quality.weights(bits: $0) }
    }
}

struct LiveRequest: Codable {
    let id: Int
    let phase: String          // "prefill" (reading the prompt) or "decode" (writing)
    let promptTokens: Double
    let promptProcessed: Double
    let generatedTokens: Double
    var contextTokens: Double { promptTokens + generatedTokens }
}

/// Per-process facts that never change while the server runs (model folder, quantization, served names).
/// Cached by pid so a 1-second refresh does not spawn `ps` or re-read files every time.
private struct StaticModelFacts {
    var weightsLabel: String?
    var weightsBits: Double?
    var weightFormat: String?
    var weightsOnDisk: Double?
    var speculative: Bool?
    var gguf = false
    var servedNames: [String] = []
}
private var staticFacts: [Int: StaticModelFacts] = [:]
private let staticFactsLock = NSLock()

func modelRoot(_ baseURL: String) -> String {
    var s = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if s.hasSuffix("/v1") { s.removeLast(3) }
    return s
}

func probeModel(baseURL: String?, configuredModel: String?) -> ModelStatus {
    var m = ModelStatus()
    guard let baseURL = baseURL else {
        m.runtime = "cloud or not configured"
        m.modelID = configuredModel
        return m
    }
    let root = modelRoot(baseURL)
    let wanted = configuredModel?.split(separator: "/", maxSplits: 1).last.map(String.init)

    // Splash (MLX server): rich /status document.
    let st = httpGET(root + "/status", timeout: 2)
    if st.status == 200, let o = parseJSON(st.data) as? [String: Any], o["instance"] != nil, o["schema_version"] != nil {
        fillSplash(&m, o, root: root)
        return m
    }
    // LM Studio native REST API.
    let lms = httpGET(root + "/api/v0/models", timeout: 2)
    if lms.status == 200, let arr = j(parseJSON(lms.data), "data") as? [[String: Any]], arr.contains(where: { $0["state"] != nil }) {
        m.reachable = true
        m.runtime = "LM Studio"
        let loaded = arr.filter { ($0["state"] as? String) == "loaded" && ($0["type"] as? String) != "embeddings" }
        let pick = loaded.first { ($0["id"] as? String) == wanted } ?? loaded.first
        m.modelID = (pick?["id"] as? String) ?? wanted
        if let q = pick?["quantization"] as? String { m.weightsLabel = q; m.weightsBits = Quality.bits(fromLabel: q) }
        m.contextTokens = num(pick?["loaded_context_length"]) ?? num(pick?["max_context_length"])
        m.kvLabel = "not reported by LM Studio"
        if pick == nil { m.note = "no model loaded" }
        return m
    }
    // Ollama.
    let ol = httpGET(root + "/api/ps", timeout: 2)
    if ol.status == 200, let models = j(parseJSON(ol.data), "models") as? [[String: Any]] {
        m.reachable = true
        m.runtime = "Ollama"
        let pick = models.first { ($0["name"] as? String) == wanted || ($0["model"] as? String) == wanted } ?? models.first
        m.modelID = (pick?["name"] as? String) ?? wanted
        if let q = j(pick, "details", "quantization_level") as? String { m.weightsLabel = q; m.weightsBits = Quality.bits(fromLabel: q) }
        m.memoryInUse = num(pick?["size_vram"]) ?? num(pick?["size"])
        m.processFootprint = num(pick?["size"])
        m.contextTokens = num(pick?["context_length"])
        m.kvLabel = ProcessInfo.processInfo.environment["OLLAMA_KV_CACHE_TYPE"] ?? "f16 (Ollama default unless OLLAMA_KV_CACHE_TYPE is set)"
        m.kvBits = Quality.bits(fromLabel: m.kvLabel!)
        if pick == nil { m.note = "no model loaded" }
        return m
    }
    // Generic OpenAI-compatible server.
    let v1 = httpGET(root + "/v1/models", timeout: 2)
    if v1.status == 200, let arr = j(parseJSON(v1.data), "data") as? [[String: Any]] {
        m.reachable = true
        m.runtime = "OpenAI-compatible server"
        m.servedNames = arr.compactMap { $0["id"] as? String }
        m.modelID = wanted ?? m.servedNames.first
        if let id = m.modelID { m.weightsBits = Quality.bits(fromLabel: id); m.weightsLabel = m.weightsBits.map { "\(Int($0))-bit (from model name)" } }
        return m
    }
    m.runtime = "not reachable at \(root)"
    return m
}

func fillSplash(_ m: inout ModelStatus, _ o: [String: Any], root: String) {
    m.reachable = true
    m.modelID = j(o, "instance", "model") as? String
    // Splash serves both MLX and GGUF models; say which one this instance actually is, once the
    // model ID (GGUF quant suffix) and the on-disk shard evidence are known.
    m.runtime = "Splash"
    m.contextTokens = num(j(o, "maximum_context_tokens"))
    m.activeRequests = (j(o, "active_requests") as? [Any])?.count ?? 0
    let lanes = ["prefilling", "decoding"].reduce(0) { $0 + Int(num(j(o, "scheduler", $1)) ?? 0) }
    m.activeRequests = max(m.activeRequests, lanes)
    let kvFormat = j(o, "identity", "kv", "format") as? String
    let kvQuant = j(o, "identity", "kv", "quantization") as? String
    if let f = kvFormat {
        // "symmetric_int8" + "float32" -> "int8 (symmetric, f32 scales)"
        let q = (kvQuant ?? f).lowercased()
        var parts: [String] = []
        if q.contains("symmetric") && !q.contains("asymmetric") { parts.append("symmetric") }
        if q.contains("asymmetric") { parts.append("asymmetric") }
        if let scale = j(o, "identity", "kv", "scale_type") as? String {
            parts.append(scale.replacingOccurrences(of: "float", with: "f") + " scales")
        }
        m.kvLabel = f + (parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))")
        m.kvBits = Quality.bits(fromLabel: f)
    }
    m.kvAllocated = num(j(o, "kv", "allocated_bytes"))
    m.kvActive = num(j(o, "kv", "active_bytes"))
    m.memoryInUse = num(j(o, "memory_actual", "current_bytes"))
    m.memoryPeak = num(j(o, "memory_actual", "peak_bytes"))
    m.memoryPressure = j(o, "memory_governor", "system_pressure") as? String ?? j(o, "memory_pressure") as? String
    m.ttftSeconds = num(j(o, "metrics", "ttft_ms", "p50")).map { $0 / 1000 }
    if let d = num(j(o, "metrics", "decode_tokens_per_second")), d > 0 {
        m.decodeTokensPerSecond = d
    } else if let itl = num(j(o, "metrics", "itl_ms", "p50")), itl > 0 {
        m.decodeTokensPerSecond = 1000 / itl
    }
    if (j(o, "metrics", "current_prefill_batch", "valid") as? Bool) == true,
       let pt = num(j(o, "metrics", "current_prefill_batch", "tokens_per_second")), pt > 0 {
        m.prefillTokensPerSecond = pt
    } else if let pt = num(j(o, "metrics", "prefill_tokens_per_second")), pt > 0 {
        m.prefillTokensPerSecond = pt
    }
    m.cacheHitRate = num(j(o, "cache", "hit_rate"))
    m.weightsReleased = (j(o, "weights", "released") as? Bool) == true
    m.processFootprint = num(j(o, "memory_governor", "host_telemetry", "phys_footprint_bytes"))
    m.requests = ((j(o, "active_requests") as? [[String: Any]]) ?? []).map { r in
        LiveRequest(id: Int(num(r["id"]) ?? 0), phase: (r["phase"] as? String) ?? "",
                    promptTokens: num(r["prompt_tokens"]) ?? 0, promptProcessed: num(r["prompt_processed"]) ?? 0,
                    generatedTokens: num(r["generated_tokens"]) ?? 0)
    }
    if m.requests.contains(where: { $0.phase == "decode" || $0.phase == "decoding" }),
       (j(o, "metrics", "current_decode_batch", "valid") as? Bool) == true,
       let cur = num(j(o, "metrics", "current_decode_batch", "tokens_per_second")), cur > 0 {
        m.liveDecodeBatchTokensPerSecond = cur
    }
    if let id = m.modelID, let format = Quality.ggufWeightFormat(from: id) {
        m.weightFormat = format
        m.weightsLabel = format + " (GGUF)"
        m.weightsBits = Quality.bits(fromLabel: format)
    }
    guard let pid = num(j(o, "instance", "pid")).map(Int.init) else { return }
    staticFactsLock.lock()
    let cached = staticFacts[pid]
    staticFactsLock.unlock()
    // Prefer the /status-reported model path; fall back to the process command line when the
    // server does not report one (older builds) or `ps` is unavailable.
    let statusDir = (j(o, "memory_plan", "model", "model_name") as? String)
        ?? (j(o, "instance", "model_dir") as? String)
    let facts = cached ?? loadSplashFacts(pid: pid, root: root, modelID: m.modelID, statusDir: statusDir)
    if cached == nil {
        staticFactsLock.lock(); staticFacts = [pid: facts]; staticFactsLock.unlock()
    }
    if m.weightFormat == nil {
        m.weightsLabel = facts.weightsLabel
        m.weightsBits = facts.weightsBits ?? m.modelID.flatMap { Quality.bits(fromLabel: $0) }
        m.weightFormat = facts.weightFormat
    } else if facts.weightFormat != nil {
        // GGUF header measurement wins over the nominal label bits.
        m.weightsBits = facts.weightsBits
        m.weightsLabel = facts.weightsLabel
    }
    m.runtime = facts.gguf ? "Splash (GGUF)" : "Splash (MLX)"
    m.weightsOnDisk = facts.weightsOnDisk
    m.speculative = facts.speculative
    m.servedNames = facts.servedNames.filter { $0 != m.modelID }
}

private func loadSplashFacts(pid: Int, root: String, modelID: String?, statusDir: String?) -> StaticModelFacts {
    var f = StaticModelFacts()
    if let names = j(parseJSON(httpGET(root + "/v1/models", timeout: 2).data), "data") as? [[String: Any]] {
        f.servedNames = names.compactMap { $0["id"] as? String }
    }
    // The model dir comes from /status when available; otherwise parse the process command line.
    // Splash runs `... -m server.server <resolved-model-dir> --flags`; `splash serve` itself takes --model-dir.
    let cmd = runCommand(["/bin/ps", "-o", "command=", "-p", String(pid)], timeout: 3).output
    var dir = statusDir
    if dir == nil {
        for marker in ["server.server ", "--model-dir "] {
            if let r = cmd.range(of: marker) {
                var d = String(cmd[r.upperBound...])
                if let next = d.range(of: " --") { d = String(d[..<next.lowerBound]) }
                dir = d.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
    }
    var tmp = ModelStatus()
    if let dir = dir {
        fillWeightsFromDir(&tmp, dir)
        f.speculative = cmd.contains("--draft-model") || ((try? FileManager.default.contentsOfDirectory(atPath: dir + "/draft"))?.isEmpty == false)
    } else {
        f.speculative = cmd.contains("--draft-model") ? true : nil
    }
    f.weightsLabel = tmp.weightsLabel
    f.weightsBits = tmp.weightsBits
    f.weightFormat = tmp.weightFormat
    f.gguf = tmp.weightFormat?.hasSuffix("(GGUF)") == true || tmp.ggufDetected
    f.weightsOnDisk = tmp.weightsOnDisk
    return f
}

/// Reads {"quantization": {"bits": 4, "group_size": 64, "mode": "affine"}} and sums the safetensors size.
/// Mixed-precision quants (OptiQ and the like) add per-layer {"bits": 8, ...} entries: then the label says so and
/// the bits become the weight-weighted average, counted from the safetensors headers.
func fillWeightsFromDir(_ m: inout ModelStatus, _ dir: String) {
    let fm = FileManager.default
    let cfg = parseJSON(fm.contents(atPath: dir + "/config.json"))
    let q = (j(cfg, "quantization") ?? j(cfg, "quantization_config")) as? [String: Any]
    if let q = q, let bits = num(q["bits"]) {
        m.weightsBits = bits
        var label = "\(Int(bits))-bit"
        var details = ""
        if let mode = q["mode"] as? String { details += " \(mode)" }
        if let g = num(q["group_size"]) { details += ", group size \(Int(g))" }
        m.weightsLabel = label + details
        if let mixed = mixedQuantization(dir: dir, quant: q, defaultBits: Int(bits)) {
            label = "\(mixed.low)/\(mixed.high)-bit"
            m.weightsBits = mixed.averageBits
            m.weightFormat = label + " mixed"
            m.weightsLabel = "mixed " + label + details
                + String(format: " · %.0f%% of weights at %d-bit, ≈%.1f bits per weight", mixed.highShare * 100, mixed.high, mixed.averageBits)
        }
    } else {
        // No MLX quantization block. GGUF weights carry their quantization in the binary header,
        // so measure the shards directly; only a config that actually declares a dtype is
        // unquantized, and a bare config with no dtype evidence is "unknown" — never assume BF16
        // just because a `.gguf` folder has no `quantization` block.
        let ggufStats = ggufWeightStats(in: dir)
        if let stats = ggufStats {
            m.ggufDetected = true
            let hint = m.weightFormatHint(in: dir) ?? "GGUF"
            m.weightsBits = stats.averageBits
            m.weightFormat = hint + " (GGUF)"
            m.weightsLabel = ggufLabel(stats, formatHint: hint)
        } else if q == nil, let dtype = j(cfg, "torch_dtype") as? String {
            m.weightsLabel = dtype
            m.weightsBits = 16
        } else if q == nil, cfg != nil {
            m.weightsLabel = "quantization unknown"
            m.weightsBits = nil
        }
    }
    // Weights may sit in the directory itself or in target/ (Splash), often as symlinks: measure the real files.
    var total = 0.0
    for sub in ["", "/target"] {
        let d = dir + sub
        guard let files = try? fm.contentsOfDirectory(atPath: d) else { continue }
        for f in files where f.hasSuffix(".safetensors") || f.hasSuffix(".gguf") {
            let real = (d + "/" + f as NSString).resolvingSymlinksInPath
            if let n = (try? fm.attributesOfItem(atPath: real)[.size]) as? NSNumber { total += n.doubleValue }
        }
        if total > 0 { break }
    }
    if total > 0 { m.weightsOnDisk = total }
}

extension ModelStatus {
    /// Quantization hint from the main `.gguf` filename (e.g. `...-UD-Q4_K_XL.gguf` → `UD-Q4_K_XL`),
    /// used only to name the measured format; the bpw comes from the header parse.
    func weightFormatHint(in dir: String) -> String? {
        for sub in ["", "/target"] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir + sub)) ?? [] where f.hasSuffix(".gguf") {
                let stem = String(f.dropLast(".gguf".count))
                if let r = stem.range(of: #"(?:UD-)?(?:IQ|Q)[2-8](?:_[A-Z0-9]+)*$|TQ[12]_0$|MXFP4$|NVFP4$"#, options: .regularExpression) {
                    return String(stem[r])
                }
            }
        }
        return nil
    }
}

/// Parameter-weighted quantization measured from the main `.gguf` shards (never `mmproj*` or draft
/// models), checking the directory and then `target/`.
func ggufWeightStats(in dir: String) -> GGUFQuantStats? {
    for sub in ["", "/target"] {
        let shards = mainGGUFFiles(in: dir + sub)
        guard !shards.isEmpty else { continue }
        let parsed = shards.compactMap { parseGGUF(path: ($0 as NSString).resolvingSymlinksInPath) }
        if parsed.count == shards.count { return combinedGGUFStats(parsed) }
    }
    return nil
}

func ggufLabel(_ stats: GGUFQuantStats, formatHint: String?) -> String {
    let head = formatHint ?? "GGUF"
    let detail = stats.breakdown.filter { stats.breakdown.count == 1 || ($0.share * 100).rounded() > 0 }
        .prefix(3).map { "\($0.name) \(Int(($0.share * 100).rounded()))%" }.joined(separator: ", ")
    return String(format: "%@ · ≈%.1f bpw", head, stats.averageBits) + (detail.isEmpty ? "" : " (\(detail))")
}

struct MixedQuantization {
    var low: Int
    var high: Int
    var highShare: Double      // share of quantized weights stored at `high` bits
    var averageBits: Double    // bits per weight, averaged over the quantized weights
}

/// Per-layer bit overrides next to the default (MLX mixed-precision quants such as OptiQ). Counts each quantized
/// layer's weights from the safetensors headers: a packed U32 "<layer>.weight" with a "<layer>.scales" sibling
/// holds rows × columns × 32 / bits weights. Nil for uniform quants or when the headers cannot be read.
func mixedQuantization(dir: String, quant q: [String: Any], defaultBits: Int) -> MixedQuantization? {
    var layerBits: [String: Int] = [:]
    for (key, value) in q {
        if let o = value as? [String: Any], let b = num(o["bits"]) { layerBits[key] = Int(b) }
    }
    let levels = Set(layerBits.values).union([defaultBits])
    guard levels.count > 1, let low = levels.min(), let high = levels.max() else { return nil }
    let fm = FileManager.default
    var files: [String] = []
    for sub in ["", "/target"] {
        let d = dir + sub
        let names = (try? fm.contentsOfDirectory(atPath: d)) ?? []
        files = names.filter { $0.hasSuffix(".safetensors") }.map { (d + "/" + $0 as NSString).resolvingSymlinksInPath }
        if !files.isEmpty { break }
    }
    var total = 0.0, atHigh = 0.0, bitSum = 0.0
    for path in files {
        guard let header = safetensorsHeader(path) else { return nil }
        for (name, info) in header where name.hasSuffix(".weight") {
            let layer = String(name.dropLast(".weight".count))
            guard let t = info as? [String: Any], (t["dtype"] as? String) == "U32", header[layer + ".scales"] != nil,
                  let shape = t["shape"] as? [Any] else { continue }
            let bits = layerBits[layer] ?? defaultBits
            let weights = shape.compactMap { num($0) }.reduce(1, *) * 32 / Double(bits)
            total += weights
            bitSum += weights * Double(bits)
            if bits == high { atHigh += weights }
        }
    }
    guard total > 0 else { return nil }
    return MixedQuantization(low: low, high: high, highShare: atHigh / total, averageBits: bitSum / total)
}

/// The JSON header of a .safetensors file: an 8-byte little-endian length, then that many bytes of JSON.
func safetensorsHeader(_ path: String) -> [String: Any]? {
    guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? fh.close() }
    guard let lengthBytes = try? fh.read(upToCount: 8), lengthBytes.count == 8 else { return nil }
    var length: UInt64 = 0
    for (i, byte) in lengthBytes.enumerated() { length |= UInt64(byte) << (8 * UInt64(i)) }
    guard length > 0, length < 100_000_000, let body = try? fh.read(upToCount: Int(length)), body.count == Int(length) else { return nil }
    return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
}

// MARK: - Offload state file

struct OffloadState {
    var active = false
    var mode: String?
    var purpose: String?
}

func readOffloadState(_ path: String?) -> OffloadState {
    guard let p = path.map(expandPath), let d = FileManager.default.contents(atPath: p) else { return OffloadState() }
    let o = parseJSON(d)
    return OffloadState(active: true, mode: j(o, "mode") as? String, purpose: j(o, "purpose") as? String)
}

/// While the assistant is paused its model server is down on purpose: say that instead of "not reachable".
func pausedModelText(_ o: OffloadState) -> String {
    var t = "Offloaded while paused" + (o.mode.map { " (\($0))" } ?? "")
    if let p = o.purpose, !p.isEmpty { t += ": " + p }
    return t
}

// MARK: - Update check (GitHub releases, at most daily)

func latestReleaseTag(repo: String) -> String? {
    let r = httpGET("https://api.github.com/repos/\(repo)/releases/latest", timeout: 6)
    guard r.status == 200 else { return nil }
    return (j(parseJSON(r.data), "tag_name") as? String).map { $0.hasPrefix("v") ? String($0.dropFirst()) : $0 }
}

func isNewer(_ a: String, than b: String) -> Bool {
    let pa = a.split(separator: ".").compactMap { Int($0) }, pb = b.split(separator: ".").compactMap { Int($0) }
    for i in 0..<max(pa.count, pb.count) {
        let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
        if x != y { return x > y }
    }
    return false
}
