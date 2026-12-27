// Jarvis Switch core tests: GGUF parsing, quality labels, and command-output JSON extraction.
// Run with scripts/test.sh (swiftc, Command Line Tools only; no Xcode / SwiftPM sandbox needed).
// Kept as a plain assertion harness on purpose: this machine has only the Command Line Tools,
// where Swift Testing's macro plugin and XCTest are not importable via swiftc.

import Foundation

// MARK: - what else is busy
let was: [Int32: (String, Double)] = [1: ("render", 100), 2: ("mail", 5), 3: ("old", 900)]
check(BusyProgram.between(was, [1: ("render", 110), 2: ("mail", 5.1), 4: ("render", 10)], seconds: 5) == BusyProgram(name: "render", cores: 4), "busy: helpers of one name count together")
check(BusyProgram.between(was, [1: ("render", 105), 2: ("mail", 5.1)], seconds: 5) == nil, "busy: one core is not news")
check(BusyProgram.between(was, [3: ("render", 20)], seconds: 5)?.cores == 4, "busy: a reused process number starts at zero")

// MARK: - GGUF parsing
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
    check(stats.map { approx($0.averageBits, Double(148 * 8) / 256) } ?? false, "GGUF uniform Q4_K bpw")
    check(stats?.breakdown.first?.name == "Q4_K", "GGUF uniform Q4_K breakdown")
}

do {
    // Q4_K bulk + Q6_K + BF16: the UD-Q4_K_XL shape.
    let stats = parseGGUF(path: writeTemp(makeGGUF(tensors: [
        .init(name: "blk.0.weight", dims: [256, 1000], type: 12),
        .init(name: "blk.1.attn.weight", dims: [256, 500], type: 14),
        .init(name: "embed_tokens.weight", dims: [256, 250], type: 30)])))
    let expected = (Double(256_000) * 148.0 * 8 / 256 + Double(128_000) * 208.0 * 8 / 256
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
    check(stats.map { approx($0.averageBits, Double(34 * 8) / 256) } ?? false, "GGUF v2 TQ1_0 bpw")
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
    check(m.weightsBits.map { approx($0, Double(148 * 8) / 256) } ?? false, "fillWeightsFromDir GGUF bpw (mmproj excluded)")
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
    m.weightFormat = "UD-Q4_K_XL (GGUF)"; m.weightsBits = 4.625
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
    log("cleanup_receipts", ["{", #"{"date":"2026-01-15"}"#])
    let l = probeLearning(metricsDir: root.path)
    check(l?.evalPassed == 10 && l?.evalTotal == 11, "learning: last full benchmark that was kept")
    check(l?.totalRuns == 8 && l?.failedRuns == 7 && l?.cleanPercent == 13, "learning: only real, complete runs count")
    check(l?.lastCleanupCount == 1, "learning: cleanup receipts")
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

print(failures == 0 ? "\nAll core tests passed." : "\n\(failures) failure(s).")
exit(failures == 0 ? 0 : 1)
