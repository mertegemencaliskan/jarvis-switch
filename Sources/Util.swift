import Foundation

/// Read a nested value from decoded JSON: j(obj, "a", "b", 0, "c").
func j(_ value: Any?, _ path: Any...) -> Any? {
    var cur = value
    for key in path {
        if let k = key as? String { cur = (cur as? [String: Any])?[k] }
        else if let i = key as? Int, let arr = cur as? [Any], i >= 0, i < arr.count { cur = arr[i] }
        else { return nil }
    }
    return cur
}

func num(_ v: Any?) -> Double? {
    if let d = v as? Double { return d }
    if let i = v as? Int { return Double(i) }
    if let n = v as? NSNumber { return n.doubleValue }
    if let s = v as? String { return Double(s) }
    return nil
}

func parseJSON(_ data: Data?) -> Any? {
    guard let data = data, !data.isEmpty else { return nil }
    return try? JSONSerialization.jsonObject(with: data)
}

/// One shared session for every probe: creating a session per request churns threads and costs real CPU
/// when the status refreshes every second.
private let probeSession: URLSession = {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.connectionProxyDictionary = [:]   // local services only; never through a proxy
    cfg.timeoutIntervalForRequest = 6
    cfg.httpMaximumConnectionsPerHost = 2
    cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: cfg)
}()

/// Small synchronous GET with a short timeout. Called from background queues only.
func httpGET(_ url: String, timeout: TimeInterval = 3) -> (status: Int, data: Data?) {
    guard let u = URL(string: url) else { return (0, nil) }
    var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
    req.httpMethod = "GET"
    let sem = DispatchSemaphore(value: 0)
    var result: (Int, Data?) = (0, nil)
    let task = probeSession.dataTask(with: req) { data, resp, _ in
        result = ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
        sem.signal()
    }
    task.resume()
    if sem.wait(timeout: .now() + timeout + 1) == .timedOut { task.cancel() }
    return result
}

struct RunCommandResult {
    let code: Int32
    let stdout: String
    let stderr: String
    /// stdout, falling back to stderr when stdout is empty (e.g. an error payload on stderr).
    var output: String { stdout.isEmpty ? stderr : stdout }
}

/// Run a command (argv, no shell) with a timeout; returns exit code, stdout and stderr kept
/// separate: CLIs commonly print warnings (e.g. a Node.js security banner) to stderr while the
/// machine-readable payload goes to stdout, and merging the two corrupts JSON extraction.
func runCommand(_ argv: [String], timeout: TimeInterval = 20, env: [String: String] = [:])
    -> RunCommandResult {
    guard let exe = argv.first else { return RunCommandResult(code: -1, stdout: "", stderr: "empty command") }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = Array(argv.dropFirst())
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (environment["PATH"] ?? "")
    for (k, v) in env { environment[k] = v }
    p.environment = environment
    let outPipe = Pipe(), errPipe = Pipe()
    p.standardOutput = outPipe
    p.standardError = errPipe
    var outData = Data(), errData = Data()
    let lock = NSLock()
    outPipe.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        lock.lock(); outData.append(d); lock.unlock()
    }
    errPipe.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        lock.lock(); errData.append(d); lock.unlock()
    }
    do { try p.run() } catch { return RunCommandResult(code: -1, stdout: "", stderr: error.localizedDescription) }
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { usleep(50_000) }
    if p.isRunning { p.terminate(); usleep(200_000); if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
    p.waitUntilExit()
    outPipe.fileHandleForReading.readabilityHandler = nil
    errPipe.fileHandleForReading.readabilityHandler = nil
    lock.lock()
    outData.append(outPipe.fileHandleForReading.readDataToEndOfFile())
    errData.append(errPipe.fileHandleForReading.readDataToEndOfFile())
    lock.unlock()
    return RunCommandResult(code: p.terminationStatus,
                            stdout: String(data: outData, encoding: .utf8) ?? "",
                            stderr: String(data: errData, encoding: .utf8) ?? "")
}

/// The last JSON object printed by a command. Tolerates banner/warning lines before or after the
/// payload and pretty-printed (multi-line) JSON: scans the text once, tracking brace depth
/// (strings and escapes aware) to find complete top-level object spans, and returns the last one
/// that parses. A line-at-a-time scan misses multi-line payloads, and a backwards "{" scan
/// returns inner nested objects instead of the outer one.
func lastJSONObject(_ text: String) -> [String: Any]? {
    if let whole = parseJSON(Data(text.utf8)) as? [String: Any] { return whole }
    var depth = 0, inString = false, escaped = false
    var spanStart: String.Index? = nil
    var last: [String: Any]? = nil
    for idx in text.indices {
        let ch = text[idx]
        if inString {
            if escaped { escaped = false }
            else if ch == "\\" { escaped = true }
            else if ch == "\"" { inString = false }
            continue
        }
        if ch == "\"" { inString = true; continue }
        if ch == "{" {
            if depth == 0 { spanStart = idx }
            depth += 1
        } else if ch == "}" && depth > 0 {
            depth -= 1
            if depth == 0, let start = spanStart {
                last = parseJSON(Data(text[start...idx].utf8)) as? [String: Any] ?? last
                spanStart = nil
            }
        }
    }
    return last
}

func expandPath(_ p: String) -> String { (p as NSString).expandingTildeInPath }

func formatBytes(_ b: Double?) -> String {
    guard let b = b, b >= 0 else { return "?" }
    let gb = b / 1_073_741_824
    if gb >= 1 { return String(format: gb >= 10 ? "%.0f GB" : "%.1f GB", gb) }
    let mb = b / 1_048_576
    return String(format: "%.0f MB", mb)
}

func formatDuration(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    if s < 60 { return "\(s) s" }
    if s < 3600 { return "\(s / 60) min" }
    if s < 86400 { return "\(s / 3600) h \(s % 3600 / 60) min" }
    return "\(s / 86400) d \(s % 86400 / 3600) h"
}

/// Compact form for tight spots: "45 s", "12 min", "18 h", "3 d".
func formatDurationShort(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    if s < 60 { return "\(s) s" }
    if s < 3600 { return "\(s / 60) min" }
    if s < 86400 { return "\(s / 3600) h" }
    return "\(s / 86400) d"
}

func formatClock(_ date: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "EEE HH:mm"
    return f.string(from: date)
}

func formatInt(_ n: Double) -> String {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    return f.string(from: NSNumber(value: Int(n))) ?? "\(Int(n))"
}

/// "8.4 W" / "12 W"; nil renders as "—" (never guessed).
func fmtW(_ w: Double?) -> String {
    guard let w = w else { return "—" }
    return w >= 10 ? String(format: "%.0f W", w) : String(format: "%.1f W", w)
}

/// Battery power from the SMC's raw little-endian bytes: signed mA × mV. Negative while the battery supplies power.
func batteryWatts(currentBytes c: [UInt8], voltageBytes v: [UInt8]) -> Double? {
    guard c.count == 2, v.count == 2 else { return nil }
    let mA = Int16(bitPattern: UInt16(c[0]) | UInt16(c[1]) << 8), mV = UInt16(v[0]) | UInt16(v[1]) << 8
    return mV > 0 ? Double(mA) * Double(mV) / 1_000_000 : nil
}

/// Average power over the last 12 seconds. macOS adds CPU energy in lumps about every 5.5 seconds: divided by a single
/// second a lump reads as a spike, and the seconds between as nothing.
struct EnergyWindow {
    static let span = 12.0
    private var parts: [(from: Double, to: Double, joules: Double)] = []

    /// nil until one full window has been seen, after a gap, and while the counter never moves.
    mutating func add(joules: Double, from: Double, to: Double) -> Double? {
        if let last = parts.last, abs(from - last.to) > 3 { parts = [] }
        parts.append((from, to, joules))
        while parts.count > 1, to - parts[1].from >= Self.span { parts.removeFirst() }
        let seconds = to - parts[0].from, total = parts.reduce(0) { $0 + $1.joules }
        return seconds >= Self.span && total > 0 ? total / seconds : nil
    }
}
