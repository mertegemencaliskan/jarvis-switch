// Jarvis Switch core tests: GGUF parsing, quality labels, and command-output JSON extraction.
// Run with scripts/test.sh (swiftc, Command Line Tools only; no Xcode / SwiftPM sandbox needed).
// Kept as a plain assertion harness on purpose: this machine has only the Command Line Tools,
// where Swift Testing's macro plugin and XCTest are not importable via swiftc.

import Foundation
import SQLite3

let repoSlug = "test", appVersion = "test"

// MARK: - what else is busy
let was: [Int32: (String, Double)] = [1: ("render", 100), 2: ("mail", 5), 3: ("old", 900)]
check(BusyProgram.between(was, [1: ("render", 110), 2: ("mail", 5.1), 4: ("render", 10)], seconds: 5) == BusyProgram(name: "render", cores: 4), "busy: helpers of one name count together")
check(BusyProgram.between(was, [1: ("render", 105), 2: ("mail", 5.1)], seconds: 5) == nil, "busy: one core is not news")
check(BusyProgram.between(was, [3: ("render", 20)], seconds: 5)?.cores == 4, "busy: a reused process number starts at zero")

// MARK: - GGUF parsing
let blockBytes: [UInt32: UInt64] = [3:20, 7:24, 11:110, 12:144, 13:176, 14:210, 15:292, 17:74, 18:98, 19:50,
                                   21:110, 22:82, 23:136, 24:1, 25:2, 26:4, 27:8, 28:8, 29:56, 34:54, 40:36]
check(blockBytes.allSatisfy { GGUFType.info($0.key)?.blockBytes == $0.value }, "GGML block sizes include scales and offsets")
check(parseGGUF(path: writeTemp(makeGGUF(tensors: [.init(name: "w", dims: [UInt64.max], type: 12)]))) == nil, "reject oversized tensor")
for (size, suffix) in [(1, "(Q4_K 100%)"), (256, "(Q4_K 94%, F32 6%)")] {
    let stats = parseGGUF(path: writeTemp(makeGGUF(tensors: [
        .init(name: "w", dims: [4096], type: 12),
        .init(name: "bias", dims: [UInt64(size)], type: 0)])))
    check(stats.map { ggufLabel($0, formatHint: nil).hasSuffix(suffix) } ?? false, "GGUF label " + suffix)
}

do {
    let stats = parseGGUF(path: writeTemp(makeGGUF(tensors: [
        .init(name: "blk.0.weight", dims: [4096, 4096], type: 12),
        .init(name: "output.weight", dims: [256, 4096], type: 12)])))
    check(stats != nil, "GGUF uniform Q4_K parses")
    check(stats?.version == 3 && stats?.tensorCount == 2, "GGUF uniform Q4_K header counts")
    check(stats?.totalElements == 4096 * 4096 + 256 * 4096, "GGUF uniform Q4_K element count")
    check(stats.map { approx($0.averageBits, 4.5) } ?? false, "GGUF uniform Q4_K bpw")
    check(stats?.breakdown.first?.name == "Q4_K", "GGUF uniform Q4_K breakdown")
}

do {
    // Q4_K bulk + Q6_K + BF16: the UD-Q4_K_XL shape.
    let stats = parseGGUF(path: writeTemp(makeGGUF(tensors: [
        .init(name: "blk.0.weight", dims: [256, 1000], type: 12),
        .init(name: "blk.1.attn.weight", dims: [256, 500], type: 14),
        .init(name: "embed_tokens.weight", dims: [256, 250], type: 30)])))
    let expected = (Double(256_000) * 4.5 + Double(128_000) * 6.5625
                    + Double(64_000) * 16.0) / Double(448_000)
    check(stats.map { approx($0.averageBits, expected) } ?? false, "GGUF mixed UD-Q4_K_XL bpw")
    check(stats?.breakdown.map(\.name) == ["Q4_K", "Q6_K", "BF16"], "GGUF mixed breakdown order")
    check(stats.map { approx($0.breakdown[0].share, Double(256_000) / 448_000) } ?? false, "GGUF mixed share")
}

do {
    // STRING, UINT32, BOOL, ARRAY-of-FLOAT32 metadata must be skipped cleanly.
    // GGUF strings are length-prefixed (u64 length + bytes).
    func ggufString(_ s: String) -> [UInt8] {
        let b = Array(s.utf8)
        var v: [UInt8] = []
        for i in 0..<8 { v.append(UInt8(UInt64(b.count) >> (8 * i) & 0xff)) }
        return v + b
    }
    let stats = parseGGUF(path: writeTemp(makeGGUF(
        meta: [
            (key: "general.name", type: 8, value: ggufString("Glimmer")),
            (key: "general.size_label", type: 4, value: [30, 0, 0, 0]),
            (key: "general.is_multimodal", type: 7, value: [1]),
            // ARRAY of 2 FLOAT32 (1.0, 2.0): elem type (u32=6) + count (u64=2) + 2×4 bytes.
            (key: "scales", type: 9, value: [6, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 128, 63, 0, 0, 0, 64]),
        ],
        tensors: [.init(name: "blk.0.weight", dims: [256, 256], type: 39)]))) // MXFP4
    check(stats.map { approx($0.averageBits, Double(17 * 8) / 32) } ?? false, "GGUF metadata skip (incl. ARRAY)")
}

do {
    let stats = parseGGUF(path: writeTemp(makeGGUF(version: 2, tensors: [
        .init(name: "w", dims: [32, 32], type: 34)]))) // TQ1_0
    check(stats?.version == 2, "GGUF v2 parses")
    check(stats.map { approx($0.averageBits, Double(54 * 8) / 256) } ?? false, "GGUF v2 TQ1_0 bpw")
}

check(parseGGUF(path: writeTemp(Data("NOPE".utf8))) == nil, "GGUF rejects bad magic")
let good = makeGGUF(tensors: [.init(name: "w", dims: [1], type: 12)])
check(parseGGUF(path: writeTemp(Data(good.dropLast(4)))) == nil, "GGUF rejects truncation")

do {
    let dir = tempDir()
    for name in ["model-00001-of-00002.gguf", "model-00002-of-00002.gguf",
                 "mmproj-BF16.gguf", "draft-Q4_K.gguf", "config.json"] {
        write(Data(), dir + "/" + name)
    }
    check(mainGGUFFiles(in: dir).map { ($0 as NSString).lastPathComponent } ==
            ["model-00001-of-00002.gguf", "model-00002-of-00002.gguf"],
          "mainGGUFFiles excludes mmproj and draft")
}

do {
    let dir = tempDir()
    write(makeGGUF(tensors: [.init(name: "w", dims: [256, 1000], type: 12)]), dir + "/M-UD-Q4_K_XL.gguf")
    write(makeGGUF(tensors: [.init(name: "v", dims: [256, 1000], type: 30)]), dir + "/mmproj-BF16.gguf")
    var m = ModelStatus()
    fillWeightsFromDir(&m, dir)
    check(m.weightsBits.map { approx($0, 4.5) } ?? false, "fillWeightsFromDir GGUF bpw (mmproj excluded)")
    check(m.weightFormat == "UD-Q4_K_XL (GGUF)", "fillWeightsFromDir GGUF format")
    check(m.weightsLabel?.contains("UD-Q4_K_XL") == true, "fillWeightsFromDir GGUF label")
    check(!(m.weightsLabel ?? "").contains("unquantized"), "fillWeightsFromDir never says unquantized for GGUF")
    check(m.weightBadge != "BF16", "fillWeightsFromDir badge is not BF16")
    check(m.ggufDetected, "fillWeightsFromDir flags GGUF")
}

do {
    let dir = tempDir()
    write(Data("{}".utf8), dir + "/config.json")
    var m = ModelStatus()
    fillWeightsFromDir(&m, dir)
    check(m.weightsBits == nil && m.weightsLabel == "quantization unknown" && m.weightBadge == nil,
          "bare config without dtype is unknown, not unquantized/BF16")
}

// MARK: - Quality labels

check(Quality.ggufWeightFormat(from: "unsloth/Muse-Glimmer-1.5-30B-GGUF:UD-Q4_K_XL") == "UD-Q4_K_XL", "ggufWeightFormat UD-Q4_K_XL")
check(Quality.ggufWeightFormat(from: "model:UD-IQ2_XXS") == "UD-IQ2_XXS", "ggufWeightFormat UD-IQ2_XXS")
check(Quality.ggufWeightFormat(from: "model:UD-Q5_K_M") == "UD-Q5_K_M", "ggufWeightFormat UD-Q5_K_M")
check(Quality.ggufWeightFormat(from: "model:MXFP4") == "MXFP4", "ggufWeightFormat MXFP4")
check(Quality.ggufWeightFormat(from: "model:NVFP4") == "NVFP4", "ggufWeightFormat NVFP4")
check(Quality.ggufWeightFormat(from: "model:TQ1_0") == "TQ1_0", "ggufWeightFormat TQ1_0")
check(Quality.ggufWeightFormat(from: "model:TQ2_0") == "TQ2_0", "ggufWeightFormat TQ2_0")
check(Quality.ggufWeightFormat(from: "model:IQ3_XXS") == "IQ3_XXS", "ggufWeightFormat IQ3_XXS")
check(Quality.ggufWeightFormat(from: "model:Q8_0") == "Q8_0", "ggufWeightFormat Q8_0")
check(Quality.ggufWeightFormat(from: "model:Q4_K_M") == "Q4_K_M", "ggufWeightFormat Q4_K_M")
check(Quality.ggufWeightFormat(from: "mlx-community/Qwen3.8-27B-4bit") == nil, "ggufWeightFormat rejects MLX 4bit")
check(Quality.ggufWeightFormat(from: "unsloth/Muse-Glimmer-1.5-30B-GGUF") == nil, "ggufWeightFormat rejects suffix-less id")
check(Quality.ggufWeightFormat(from: "model:bf16") == nil, "ggufWeightFormat rejects bf16")
check(Quality.ggufWeightFormat(from: "model:4bit") == nil, "ggufWeightFormat rejects 4bit")

check(Quality.bits(fromLabel: "UD-Q4_K_XL").map { approx($0, 4) } ?? false, "bits UD-Q4_K_XL")
check(Quality.bits(fromLabel: "UD-IQ2_XXS").map { approx($0, 2) } ?? false, "bits UD-IQ2_XXS")
check(Quality.bits(fromLabel: "MXFP4").map { approx($0, 4) } ?? false, "bits MXFP4")
check(Quality.bits(fromLabel: "NVFP4").map { approx($0, 4) } ?? false, "bits NVFP4")
check(Quality.bits(fromLabel: "TQ1_0").map { approx($0, 1) } ?? false, "bits TQ1_0")
check(Quality.bits(fromLabel: "TQ2_0").map { approx($0, 2) } ?? false, "bits TQ2_0")
check(Quality.bits(fromLabel: "IQ1_S").map { approx($0, 1) } ?? false, "bits IQ1_S")
check(Quality.bits(fromLabel: "bf16").map { approx($0, 16) } ?? false, "bits bf16")
check(Quality.bits(fromLabel: "safetensors") == nil, "bits unknown is nil, not 16")

do {
    var m = ModelStatus()
    m.weightFormat = "UD-Q4_K_XL (GGUF)"; m.weightsBits = 4.5
    check(m.weightBadge == "UD-Q4_K_XL (GGUF)", "weightBadge for GGUF format")
    check(m.weightQuality != nil, "weightQuality for GGUF format")
}

// MARK: - Command-output JSON extraction

do {
    // The live failure: Node.js security warning on stderr, pretty-printed JSON on stdout.
    let text = """
    openclaw: SECURITY WARNING: Node.js 24.22.3 is below the recommended security patch level: it lacks the December 9, 2026 Node.js security fixes. Upgrade to Node 24.24.0+ on the 24.x line or Node 26.15.1+.
    {
      "jobs": [
        {
          "name": "Issue watch",
          "enabled": true,
          "state": { "nextRunAtMs": 1797860000000 }
        }
      ]
    }
    """
    let obj = lastJSONObject(text)
    check((obj?["jobs"] as? [[String: Any]])?.count == 1, "lastJSONObject banner + pretty JSON")
    check((obj?["jobs"] as? [[String: Any]])?.first?["name"] as? String == "Issue watch", "lastJSONObject banner job name")
}
check((lastJSONObject("2026-12-21T18:00:00Z INFO connecting…\n{\"jobs\": []}\n")?["jobs"]) != nil, "lastJSONObject compact after noise")
check((lastJSONObject("{\"jobs\": [{\"name\": \"A\"}]}\nclosing…")?["jobs"] as? [[String: Any]])?.first?["name"] as? String == "A", "lastJSONObject trailing noise")
check(lastJSONObject("{\"jobs\": []}") != nil, "lastJSONObject whole JSON")
check(lastJSONObject("openclaw: SECURITY WARNING: …") == nil, "lastJSONObject no JSON")

do {
    let r = runCommand(["/bin/sh", "-c", "echo out-line; echo err-line >&2; exit 0"], timeout: 5)
    check(r.code == 0, "runCommand exit code")
    check(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "out-line", "runCommand stdout only")
    check(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines) == "err-line", "runCommand stderr only")
}

do {
    func h(_ t: String) -> HorizonStatus? { parseHorizon(Data("{\"updatedAtMs\":1000,\"tasks\":[\(t)]}".utf8)) }
    let utc = TimeZone(identifier: "UTC")!, now = Date(timeIntervalSince1970: 1000)
    check(h("{\"title\":\"A\",\"percent\":100,\"state\":\"running\"}")?.tasks[0].percent == 99, "horizon 100 % only when done")
    check(h("{\"title\":\"A\",\"percent\":40,\"state\":\"done\"}")?.tasks[0].percent == 100, "horizon done is 100 %")
    check(h("") == nil && parseHorizon(Data("{".utf8)) == nil, "horizon empty or broken file shows no card")
    let t = h("{\"title\":\"A\",\"percent\":5,\"state\":\"running\",\"etaMs\":4600000,\"etaFor\":\"task\"}")!.tasks[0]
    check(horizonFinish(t, stale: false, now: now, timeZone: utc) == "done ~01:16", "horizon finish time")
    check(horizonFinish(t, stale: false, now: Date(timeIntervalSince1970: 9000), timeZone: utc) == "Working", "horizon passed time is not shown")
    check(horizonFinish(t, stale: true, now: now, timeZone: utc) == "Not updated", "horizon stale")
    let m = HorizonMeasure(title: "x", baseline: 31, now: 10, unit: "%", higherIsBetter: false, since: nil)
    check(m.improved == true && m.text == "31% → 10%", "horizon lower can be better")
}

do {
    let utc = TimeZone(identifier: "UTC")!, now = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15
    func log(_ day: String) -> DriveStatus? {
        parseDrives(Data("""
        {"at":1799999000,"drives":{"a":{"model":"USB","name":"Backup","internal":false,"connected":true,"first":1799000000,"counted":2e9,"day":"\(day)","today":1e9},
        "b":{"model":"APPLE","name":"Internal","internal":true,"connected":true,"first":1,"counted":5,"day":"\(day)","today":7e10,"life":2.948e13},
        "c":{"model":"Old","name":"","internal":false,"connected":false,"first":1,"counted":5,"day":"\(day)","today":0}}}
        """.utf8), now: now, timeZone: utc)
    }
    let d = log("2027-01-15")
    check(d?.drives.map(\.name) == ["Internal", "Backup"], "drives: internal first, unplugged ones hidden")
    check(d?.drives[0].total == 2.948e13 && d?.drives[0].since == nil && d?.drives[1].since != nil, "drives: whole life or since the first day")
    check(log("2027-01-14")?.drives[0].today == 0, "drives: yesterday is not today")
    check(d?.isStale(at: now) == false && d?.isStale(at: now.addingTimeInterval(3600)) == true, "drives: old log is marked")
    check(d?.window(at: now, timeZone: utc) == "00:00–07:43" && d?.window(at: now.addingTimeInterval(86400), timeZone: utc) == "today", "drives: the hours counted today")
    check(parseDrives(Data("{".utf8)) == nil, "drives: broken log shows no card")
    check(formatWritten(2.948e13) == "29.5 TB" && formatWritten(7e10) == "70 GB" && formatWritten(1.25e9) == "1.2 GB" && formatWritten(3e6) == "3 MB", "drives: decimal units")
}

do {
    // -737 mA × 13072 mV, read from a real Mac while the adapter carried 84.7 W
    check(abs((batteryWatts(currentBytes: [0x1F, 0xFD], voltageBytes: [0x10, 0x33]) ?? 0) + 9.634) < 0.01, "battery sensor is signed")
    check(batteryWatts(currentBytes: [0, 0], voltageBytes: [0, 0]) == nil && batteryWatts(currentBytes: [1], voltageBytes: [1, 2]) == nil, "battery sensor missing")
    // energy arrives in lumps of 22 J every 5.5 s = 4 W
    var w = EnergyWindow(), seen: [Double] = []
    for i in 0..<120 { let t = Double(i) * 0.5; if let v = w.add(joules: i % 11 == 0 ? 22 : 0, from: t, to: t + 0.5) { seen.append(v) } }
    check(seen.count > 90 && seen.allSatisfy { $0 > 3 && $0 < 6 }, "cpu lumps become a steady average")
    check(w.add(joules: 5, from: 200, to: 201) == nil, "cpu average starts again after sleep")
    var z = EnergyWindow(); var last: Double? = 1
    for i in 0..<40 { last = z.add(joules: 0, from: Double(i), to: Double(i + 1)) }
    check(last == nil, "a counter that never moves shows nothing")
}

do {
    // Learning: partial lines, tutor and test turns, reverted benchmarks.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("learning-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: root.appendingPathComponent("logs"), withIntermediateDirectories: true)
    func log(_ name: String, _ lines: [String]) {
        try! lines.joined(separator: "\n").write(to: root.appendingPathComponent("logs/\(name).jsonl"), atomically: true, encoding: .utf8)
    }
    let end = Int(Date().timeIntervalSince1970 * 1000)
    let round = [#"{"end_ms":\#(end),"session_key":"agent:main:tutor-test"}"#, #"{"end_ms":\#(end),"session_key":"agent:main:explicit:eval_a"}"#,
                 #"{"end_ms":\#(end),"friction_score":1,"stop_reasons":["error"]}"#]
    log("run_metrics", Array(repeating: round, count: 7).flatMap { $0 } + ["{", "null", #"{"end_ms":\#(end)}"#, #"{"end_ms":1}"#])
    log("eval_history", [#"{"mode":"full","passed":10,"total":11}"#] + Array(repeating: #"{"mode":"fast"}"#, count: 65)
        + [#"{"mode":"full","note":" Reverted after review","passed":3,"total":10}"#, #"{"mode":"full"}"#, "{"])
    log("cleanup_receipts", Array(repeating: #"{"date":"2026-01-15"}"#, count: 501))
    let l = probeLearning(metricsDir: root.path)
    check(l?.evalPassed == 10 && l?.evalTotal == 11, "learning: last full benchmark that was kept")
    check(l?.totalRuns == 8 && l?.failedRuns == 7 && l?.cleanPercent == 13, "learning: only real, complete runs count")
    check(l?.lastCleanupCount == 501, "learning: cleanup receipts")
    try? FileManager.default.removeItem(at: root)
}

do {
    // PowerSampler must not spawn pmset every second while polling at 1 Hz.
    var spawns = 0
    let sampler = PowerSampler(readMode: { spawns += 1; return "Automatic" })
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    for sec in 0..<10 {
        sampler.refreshMode(at: t0.addingTimeInterval(Double(sec)))
        sampler.flushForTests()
    }
    check(spawns == 1, "power mode: polled at most once in 10 seconds (got \(spawns))")
    sampler.refreshMode(at: t0.addingTimeInterval(16))
    sampler.flushForTests()
    check(spawns == 2, "power mode: refreshes again after 15 seconds (got \(spawns))")
}

do {
    let now = Date(timeIntervalSince1970: 86400 - 60)
    let next = now.addingTimeInterval(120)
    check(formatDay(next, now: now, timeZone: TimeZone(secondsFromGMT: 0)!) == "2 Jan · 00:01" &&
          formatDay(next, now: now, timeZone: TimeZone(secondsFromGMT: 10800)!) == "03:01", "next uses the sample day and local zone")
    var snap = Snapshot()
    snap.gateway.live = true
    snap.schedule = (1...5).map { ScheduleRow(name: "task\($0)", enabled: true, kind: "every", next: next.addingTimeInterval(Double($0))) }
    snap.schedule! += [ScheduleRow(name: "late", enabled: true, kind: "every", failed: true),
                       ScheduleRow(name: "busy", enabled: true, kind: "cron", running: true),
                       ScheduleRow(name: "queue", enabled: true, kind: "at", waiting: true),
                       ScheduleRow(name: "paused", enabled: false, kind: "cron")]
    snap.learning = LearningStatus()
    snap.horizon = HorizonStatus(updatedAtMs: 1, tasks: [HorizonTask(title: "Old", percent: 100, state: "done")],
                                 measures: [HorizonMeasure(title: "Old", baseline: 1, now: 2, unit: "%", higherIsBetter: true)])
    snap.drives = DriveStatus(updatedAt: now.addingTimeInterval(-1300), drives: [])
    let sections = panelSections(PanelInput(snap: snap, name: "", now: now))
    let rows = sections.last!.items
    check(sections.last?.trailing == "8 active" && rows.dropLast().compactMap(\.title) == ["task1","task2","task3","busy","late","queue"], "attention and next three stay visible")
    check(rows.last?.title == "3 more" && rows.last?.items?.compactMap(\.title) == ["task4","task5","paused"], "one fold includes paused jobs")
    check(!sections.contains { ["Horizon","Drives"].contains($0.title) || $0.items.contains { $0.title == "Old" } }, "expired cards and comparisons disappear")

    let root = tempDir(), path = root + "/state.sqlite"
    let key = URL(fileURLWithPath: root).deletingLastPathComponent().appendingPathComponent("cron/jobs.json").path
    var db: OpaquePointer?
    sqlite3_open(path, &db)
    let sql = """
        CREATE TABLE cron_jobs(store_key, job_id, name, enabled, job_json, state_json);
        CREATE TABLE cron_run_receipts(store_key, job_id, status, started_at_ms, finished_at_ms);
        INSERT INTO cron_jobs VALUES
        ('\(key)',1,'fixed',1,'{}','{"lastRunAtMs":10,"lastRunStatus":"error","nextRunAtMs":90}'),
        ('\(key)',2,'once',1,'{"schedule":{"kind":"at"}}','{"lastRunAtMs":10,"nextRunAtMs":10}'),
        ('\(key)',3,'busy',1,'{}','{"admissionDeferred":{}}');
        INSERT INTO cron_run_receipts VALUES ('\(key)',1,'ok',20,30), ('\(key)',3,'running',40,NULL);
        """
    check(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "schedule fixture")
    sqlite3_close(db)
    let saved = readSchedule(path)
    check(saved?.rows.count == 2 && saved?.activity.failed.isEmpty == true && saved?.activity.next?.name == "fixed", "new success supersedes failure and finished one-off retires")
    check(saved?.activity.running.first?.name == "busy" && saved?.activity.waiting.isEmpty == true, "running receipt supersedes waiting")

    var model = ModelStatus()
    fillSplash(&model, ["scheduler": ["prefilling": 1, "decoding": 1, "queued": 4]], root: "")
    check(model.activeRequests == 2, "count active lanes without the queue")
    snap.model.requests = [LiveRequest(id: 1, phase: "decode", promptTokens: 10, promptProcessed: 10, generatedTokens: 10)]
    snap.liveTokensPerSecond = 42
    check(liveSpeed(previous: snap, current: snap) == nil, "stalled requests do not replay old speed")
    check(DriveWrites(name: "Backup", today: 0, total: 2e9, since: now).totalText.contains("since"), "tracked drive has start date")
    let monitor = SwitchMonitor()
    let raw = #"{"switches":[{"id":"desk","title":"Desk","on":true,"note":"Ready"}]}"#
    let settings = SwitchConfig(title: "Devices", status: ["/bin/echo", raw], set: ["/bin/sh","-c","echo '{\"error\":\"Try later\"}'; exit 1"])
    let decoded = try! JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(AppConfig(switches: settings)))
    check(decoded.switches == settings, "settings preserve both switch commands")
    _ = monitor.sample(settings)
    func waitForRows() -> [PanelItem] {
        for _ in 0..<200 {
            if let items = monitor.sample(settings)?.items, items.first?.working == false { return items }
            usleep(10000)
        }
        return []
    }
    let first = waitForRows().first?.control
    check(first?.confirmation == "Turn off Desk?", "status supplies control and confirmation")
    if let first {
        monitor.change(first) {}
        monitor.change(first) { check(false, "double press") }
        check(monitor.sample(settings)?.items.first?.working == true, "switch busy before action returns")
        let after = waitForRows()
        check(after.first?.control?.on == true && after.last?.title == "Try later", "failure re-reads status and shows one line")
    }
    check(monitor.sample(nil) == nil, "removing configuration clears switches")
    let fakeOffload = OffloadConfig(light: ["/bin/echo", #"{"offloaded":true}"#], deep: ["/bin/echo", #"{"offloaded":true}"#], restore: ["/bin/echo", #"{"restored":true,"error":null,"restore_seconds":4,"identical_to_before":true}"#]), marker = tempDir() + "/paused.json", rOff = Resolved.resolve(AppConfig(offload: fakeOffload))
    check(panelSections(PanelInput(snap: snap, name: "Jarvis", now: now, switches: PanelSection(title: "Cores", items: []), offload: fakeOffload, hasScreen: true)).map(\.title).suffix(4) == ["Schedule", "Pause", "", "Cores"], "order: Pause, Screen button, then Switches last")
    check(!sections.contains { ["Pause", "", "Cores"].contains($0.title) }, "unconfigured Pause, Screen and Switches stay hidden")
    let pRes = Store.runOffloadNow("light", rOff, marker: marker); var pSnap = snap; pSnap.offload = readOffloadState(marker)
    let pItems = panelSections(PanelInput(snap: pSnap, name: "Jarvis", now: now, offload: fakeOffload)).first { $0.title == "Pause" }?.items ?? []
    check(pRes?.ok == true && pSnap.offload.active && pSnap.offload.mode == "light" && pItems.first?.title == "Paused (light)" && pItems.last?.parts?.first?.label == "Resume Jarvis", "pause writes own marker and shows Paused (light) + Resume")
    let rRes = Store.runOffloadNow("restore", rOff, marker: marker)
    check(rRes?.ok == true && rRes?.text == "Back in 4 s, identical to before." && !FileManager.default.fileExists(atPath: marker) && Store.runOffloadNow("bad", rOff, marker: marker) == nil, "restore clears marker and rejects unknown action")
}

print(failures == 0 ? "\nAll core tests passed." : "\n\(failures) failure(s).")
exit(failures == 0 ? 0 : 1)
