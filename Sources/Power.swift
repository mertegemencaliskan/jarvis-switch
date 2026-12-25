import AppKit
import Darwin
import Foundation
import IOKit
import IOKit.ps

struct PowerGovernorInfo: Equatable {
    var cruisePreset: String?
    var cruiseTargetW: Double?
    var backgroundDuty: Double?
    var highPowerBurst: Bool
    var budgetMode: String?
}

struct PowerStatus: Equatable {
    var batteryPercent: Int
    var isCharging: Bool
    var externalConnected: Bool
    var powerMode: String
    var cpuWatts: Double?
    var gpuWatts: Double?
    var adapterWatts: Double?
    var adapterMaxWatts: Int?
    var systemWatts: Double? = nil
    var socWatts: Double? = nil
    var thermalWatts: Double? = nil
    var batteryWatts: Double? = nil
    var telemetrySource: String? = nil
    var governor: PowerGovernorInfo? = nil
}

struct PowerEfficiency: Equatable {
    var systemWatts: Double
    var tokensPerSecond: Double?
    var whPer1kTokens: Double?
    var tokensPerWatt: Double?
    var live: Bool
    var zone: String
    var zoneDetail: String
}

func cruisePresetLabel(_ preset: String?) -> String? {
    switch preset {
    case "eco": return "Eco"
    case "cruise_60w": return "Cruise 60W"
    case "cruise_70w": return "Cruise 70W"
    case "auto": return "Auto"
    default: return nil
    }
}

/// Live wall-to-token efficiency and power operating zone.
/// Never divides idle wattage by historical decode speed: Wh/1k and tok/W are only populated during live decode.
func computeEfficiency(power: PowerStatus, model: ModelStatus, liveSpeed: Double?) -> PowerEfficiency? {
    let watts: Double?
    if let sys = power.systemWatts {
        watts = sys
    } else if power.externalConnected, !power.isCharging, let ad = power.adapterWatts {
        watts = ad
    } else if let g = power.gpuWatts {
        watts = (power.cpuWatts ?? 0) + g
    } else {
        watts = nil
    }
    guard let w = watts, w.isFinite, w >= 0 else { return nil }

    let active = model.activeRequests > 0 || (liveSpeed ?? 0) > 0.5
    let zone: String
    let detail: String
    if power.externalConnected, let bw = power.batteryWatts, bw < -2.5 {
        zone = "Burst"
        detail = "Battery assist"
    } else if power.powerMode == "High Power", (active || w >= 75) {
        zone = "Burst"
        detail = "High Power"
    } else if !active, w < 24 {
        zone = "Idle"
        detail = "< 24 W"
    } else if w < 55 {
        zone = "Eco"
        detail = "< 55 W"
    } else if w <= 74.5 {
        zone = "Cruise"
        detail = "55–74 W"
    } else if w <= 88 {
        zone = "Auto"
        detail = "75–88 W"
    } else {
        zone = "Burst"
        detail = "> 88 W"
    }

    if let tps = liveSpeed, tps.isFinite, tps > 0.5, w > 1.0 {
        let whPer1k = (w / tps) * (1000.0 / 3600.0)
        let tokPerW = tps / w
        return PowerEfficiency(systemWatts: w, tokensPerSecond: tps,
                               whPer1kTokens: whPer1k, tokensPerWatt: tokPerW,
                               live: true, zone: zone, zoneDetail: detail)
    }
    return PowerEfficiency(systemWatts: w, tokensPerSecond: nil,
                           whPer1kTokens: nil, tokensPerWatt: nil,
                           live: false, zone: zone, zoneDetail: detail)
}

func readPowerGovernor(metricsDir: String?) -> PowerGovernorInfo? {
    guard let dir = metricsDir, !dir.isEmpty else { return nil }
    let path = (dir as NSString).appendingPathComponent("locks/power_budget.json")
    guard let data = FileManager.default.contents(atPath: path),
          let obj = parseJSON(data) as? [String: Any] else { return nil }
    if let observed = num(obj["observed_at"]), Date().timeIntervalSince1970 - observed > 180 {
        return nil
    }
    let preset = obj["cruise_preset"] as? String
    let targetW = num(obj["cruise_target_w"])
    let duty = num(obj["background_duty"])
    let burst = (obj["high_power_burst"] as? Bool) ?? false
    let mode = obj["mode"] as? String
    guard preset != nil || mode != nil else { return nil }
    return PowerGovernorInfo(cruisePreset: preset, cruiseTargetW: targetW,
                             backgroundDuty: duty, highPowerBurst: burst, budgetMode: mode)
}

private struct BatteryReading {
    var percent = -1
    var charging = false
    var external = false
}

private func readBattery() -> BatteryReading? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return nil }
    var reading = BatteryReading(external: source == "AC Power" || source == "UPS Power")
    let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
    for source in sources {
        guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
              details["Type"] as? String == "InternalBattery" else { continue }
        if let current = num(details["Current Capacity"]), let maximum = num(details["Max Capacity"]),
           current.isFinite, maximum.isFinite, maximum > 0 {
            reading.percent = Int(min(100, max(0, (100 * current / maximum).rounded())))
        }
        reading.charging = details["Is Charging"] as? Bool == true
        break
    }
    return reading
}

private func powerMode() -> String {
    let result = runCommand(["/usr/bin/pmset", "-g"], timeout: 2)
    for line in result.output.split(separator: "\n") {
        let fields = line.split { $0.isWhitespace || $0 == ":" }
        guard fields.first == "powermode", let mode = fields.dropFirst().first else { continue }
        switch mode {
        case "0": return "Automatic"
        case "1": return "Low Power"
        case "2": return "High Power"
        default: break
        }
    }
    return ProcessInfo.processInfo.isLowPowerModeEnabled ? "Low Power" : "Automatic"
}

private func wattsInRange(_ value: Double?) -> Double? {
    guard let value, value.isFinite, (0...300).contains(value) else { return nil }
    return value
}

private func signedWattsInRange(_ value: Double?) -> Double? {
    guard let value, value.isFinite, (-300...300).contains(value) else { return nil }
    return value
}

private struct SMCPowerReading {
    var systemWatts: Double?    // PSTR: total system power draw
    var adapterWatts: Double?   // PDTR: DC-In adapter delivery
    var socWatts: Double?       // PHPC: SoC package power
    var thermalWatts: Double?   // PTHS: thermal subsystem power
    var batteryWatts: Double?   // B0AC × B0AV: measured battery current × voltage, negative = the battery helps
    var anyWorked: Bool { systemWatts != nil || adapterWatts != nil || socWatts != nil }
}

// AppleSMC's user client uses an 80-byte SMCKeyData_t packet on Apple Silicon.
// Layout: key(0..3), vers(4..9), pad(10..11), pLimitData(12..27), keyInfo.dataSize(28..31),
// result(40), status(41), data8/command(42), bytes(48..79).
private func readSMCPower() -> SMCPowerReading {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
    guard service != 0 else { return SMCPowerReading() }
    defer { IOObjectRelease(service) }
    var connection: io_connect_t = 0
    guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return SMCPowerReading() }
    defer { IOServiceClose(connection) }

    let size = 80
    let keyInfoSizeOffset = 28
    let resultOffset = 40
    let commandOffset = 42
    let bytesOffset = 48

    func readKey(_ fourCC: UInt32, size expected: Int) -> [UInt8]? {
        var input = [UInt8](repeating: 0, count: size)
        var output = input
        func putWord(_ value: UInt32, at offset: Int) {
            withUnsafeBytes(of: value.littleEndian) { input.replaceSubrange(offset..<(offset + 4), with: $0) }
        }
        func call(_ operation: UInt8) -> Bool {
            input[commandOffset] = operation
            var count = size
            let status = input.withUnsafeBytes { request in
                output.withUnsafeMutableBytes { reply in
                    IOConnectCallStructMethod(connection, 2, request.baseAddress, size, reply.baseAddress, &count)
                }
            }
            return status == kIOReturnSuccess && count == size && output[resultOffset] == 0
        }
        putWord(fourCC, at: 0)
        guard call(9), output[keyInfoSizeOffset..<(keyInfoSizeOffset + 4)].elementsEqual([UInt8(expected), 0, 0, 0]) else { return nil }
        putWord(UInt32(expected), at: keyInfoSizeOffset)
        guard call(5) else { return nil }
        return Array(output[bytesOffset..<(bytesOffset + expected)])
    }
    func readFloatKey(_ fourCC: UInt32) -> Double? {
        guard let bytes = readKey(fourCC, size: 4) else { return nil }
        let bits = bytes.enumerated().reduce(UInt32(0)) {
            $0 | (UInt32($1.element) << (8 * $1.offset))
        }
        let watts = Double(Float(bitPattern: bits))
        return wattsInRange(watts)
    }

    var out = SMCPowerReading()
    out.systemWatts = readFloatKey(0x50535452)   // PSTR
    out.adapterWatts = readFloatKey(0x50445452)  // PDTR
    out.socWatts = readFloatKey(0x50485043)      // PHPC
    out.thermalWatts = readFloatKey(0x50544853)  // PTHS
    if let mA = readKey(0x42304143, size: 2), let mV = readKey(0x42304156, size: 2) {  // B0AC (signed), B0AV
        out.batteryWatts = signedWattsInRange(batteryWatts(currentBytes: mA, voltageBytes: mV))
    }
    return out
}

private struct TelemetryReading {
    var systemWatts: Double?
    var socWatts: Double?
    var thermalWatts: Double?
    var adapterWatts: Double?
    var adapterMaxWatts: Int?
    var batteryWatts: Double?
    var source: String?
    var smcWorked = false
}

private func readTelemetry(external: Bool, trySMC: Bool) -> TelemetryReading {
    let smc = trySMC ? readSMCPower() : SMCPowerReading()
    var out = TelemetryReading(
        systemWatts: smc.systemWatts,
        socWatts: smc.socWatts,
        thermalWatts: smc.thermalWatts,
        adapterWatts: external ? smc.adapterWatts : nil,
        adapterMaxWatts: nil,
        batteryWatts: nil,
        source: smc.anyWorked ? "smc" : nil,
        smcWorked: smc.anyWorked
    )

    var regSystemW: Double?
    var regAdapterW: Double?
    var regBatteryW: Double?

    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    if service != 0 {
        defer { IOObjectRelease(service) }
        var registry: Unmanaged<CFMutableDictionary>?
        if IORegistryEntryCreateCFProperties(service, &registry, kCFAllocatorDefault, 0) == kIOReturnSuccess,
           let properties = registry?.takeRetainedValue() as? [String: Any] {
            let adapter = properties["AdapterDetails"] as? [String: Any]
            out.adapterMaxWatts = num(adapter?["Watts"]).flatMap { (1...300).contains($0) ? Int($0) : nil }
            let power = properties["PowerTelemetryData"] as? [String: Any]
            let battery = properties["BatteryData"] as? [String: Any]
            regAdapterW = wattsInRange(num(power?["SystemPowerIn"] ?? battery?["SystemPowerIn"]).map { $0 / 1000 })
            regSystemW = wattsInRange(num(power?["SystemLoad"] ?? battery?["SystemLoad"]).map { $0 / 1000 })
            if let bp = num(power?["BatteryPower"]) {
                regBatteryW = signedWattsInRange(bp / 1000)
            } else if let amp = num(properties["InstantAmperage"]), let mv = num(properties["Voltage"]) {
                // InstantAmperage is signed mA (represented as UInt64 bits when negative on some macOS builds).
                let signedAmp = amp > 1e15 ? Double(Int64(bitPattern: UInt64(amp))) : amp
                regBatteryW = signedWattsInRange(signedAmp * mv / 1_000_000)
            }
        }
    }

    if out.systemWatts == nil { out.systemWatts = regSystemW }
    if external, out.adapterWatts == nil { out.adapterWatts = regAdapterW }
    if out.source == nil, (out.systemWatts != nil || out.adapterWatts != nil) { out.source = "iokit" }

    // The battery's own sensor decides. Adapter minus system is only a fallback: the adapter value is smoothed and the
    // system value is not, so their difference showed 12 to 26 W of battery use while the battery really gave 3 W.
    if let measured = smc.batteryWatts {
        out.batteryWatts = measured
    } else if external {
        let acFloor = Double(out.adapterMaxWatts ?? 94) * 0.80
        if let sys = smc.systemWatts, let ad = smc.adapterWatts, sys >= acFloor, sys > ad + 2.5 {
            out.batteryWatts = signedWattsInRange(ad - sys)
        } else if let sys = smc.systemWatts, let ad = smc.adapterWatts,
                  let rb = regBatteryW, rb < -2.0, sys < acFloor, ad >= sys - 2.0 {
            out.batteryWatts = signedWattsInRange(ad - sys)
        } else if let rb = regBatteryW {
            out.batteryWatts = rb
        } else if let sys = smc.systemWatts, let ad = smc.adapterWatts {
            out.batteryWatts = signedWattsInRange(ad - sys)
        }
    } else {
        out.batteryWatts = smc.systemWatts.map { -$0 } ?? regBatteryW
    }

    return out
}

private struct EnergyAPI {
    typealias CopyChannels = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    typealias Subscribe = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary,
        UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> UnsafeMutableRawPointer?
    typealias Capture = @convention(c) (UnsafeMutableRawPointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias Delta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias Label = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias Counter = @convention(c) (CFDictionary, UnsafeMutableRawPointer?) -> Int64

    static let shared: EnergyAPI? = {
        guard let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW | RTLD_LOCAL) else { return nil }
        func load<T>(_ name: String, _: T.Type) -> T? { dlsym(library, name).map { unsafeBitCast($0, to: T.self) } }
        guard let copy = load("IOReportCopyChannelsInGroup", CopyChannels.self),
              let subscribe = load("IOReportCreateSubscription", Subscribe.self),
              let capture = load("IOReportCreateSamples", Capture.self),
              let delta = load("IOReportCreateSamplesDelta", Delta.self),
              let name = load("IOReportChannelGetChannelName", Label.self),
              let unit = load("IOReportChannelGetUnitLabel", Label.self),
              let value = load("IOReportSimpleGetIntegerValue", Counter.self) else {
            dlclose(library)
            return nil
        }
        return EnergyAPI(copy: copy, subscribe: subscribe, capture: capture, delta: delta,
                         name: name, unit: unit, value: value)
    }()

    var copy: CopyChannels
    var subscribe: Subscribe
    var capture: Capture
    var delta: Delta
    var name: Label
    var unit: Label
    var value: Counter
}

private final class EnergySampler {
    private let api: EnergyAPI
    private let subscription: CFTypeRef
    private let channels: CFMutableDictionary
    private var previous: (data: CFDictionary, uptime: TimeInterval)?
    private var cpuWindow = EnergyWindow()
    private(set) var answered = false   // the counters could be read, even if nothing used power
    private let units = ["j": 1.0, "joule": 1.0, "mj": 1e-3, "millijoule": 1e-3,
                         "uj": 1e-6, "µj": 1e-6, "μj": 1e-6, "microjoule": 1e-6,
                         "nj": 1e-9, "nanojoule": 1e-9]

    init?() {
        guard let api = EnergyAPI.shared,
              let reported = api.copy("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let requested = CFDictionaryCreateMutableCopy(nil, 0, reported) else { return nil }
        var subscribed: Unmanaged<CFMutableDictionary>?
        // IOReport owns the retained copy passed into subscription creation.
        _ = Unmanaged.passRetained(requested)
        guard let handle = api.subscribe(nil, requested, &subscribed, 0, nil) else { return nil }
        let subscription = Unmanaged<CFTypeRef>.fromOpaque(handle).takeRetainedValue()
        guard let channels = subscribed?.takeRetainedValue() else { return nil }
        self.api = api
        self.subscription = subscription
        self.channels = channels
    }

    func sample() -> (cpu: Double?, gpu: Double?) {
        answered = false
        let handle = Unmanaged.passUnretained(subscription).toOpaque()
        guard let latest = api.capture(handle, channels, nil)?.takeRetainedValue() else { return (nil, nil) }
        let uptime = ProcessInfo.processInfo.systemUptime
        let preceding = previous
        previous = (latest, uptime)
        guard let preceding else { return (nil, nil) }
        let elapsed = uptime - preceding.uptime
        guard (0.2...3).contains(elapsed),
              let change = api.delta(preceding.data, latest, nil)?.takeRetainedValue() as? [String: Any],
              let entries = change["IOReportChannels"] as? [NSDictionary] else { return (nil, nil) }

        answered = !entries.isEmpty
        var totals: [String: Double] = [:]
        var dies: [String: Double] = [:]
        var cpuJoules = 0.0, cpuDieJoules = 0.0
        for entry in entries {
            let channel = entry as CFDictionary
            guard let name = api.name(channel)?.takeUnretainedValue() as String?,
                  let key = ["CPU Energy", "GPU Energy"].first(where: { name.hasSuffix($0) }),
                  let unit = api.unit(channel)?.takeUnretainedValue() as String?,
                  let scale = units[unit.lowercased()] else { continue }
            let count = api.value(channel, nil)
            guard count > 0 else { continue }  // Some hosts expose counters that do not advance.
            if key == "CPU Energy" {
                if name == key { cpuJoules += Double(count) * scale } else if name.hasPrefix("DIE") { cpuDieJoules += Double(count) * scale }
                continue
            }
            let watts = Double(count) * scale / elapsed
            if name == key { totals[key] = watts }
            else if name.hasPrefix("DIE") { dies[key, default: 0] += watts }
        }
        return (wattsInRange(cpuWindow.add(joules: cpuJoules > 0 ? cpuJoules : cpuDieJoules, from: preceding.uptime, to: uptime)),
                wattsInRange(totals["GPU Energy"] ?? dies["GPU Energy"]))
    }
}

private func powerStatus(_ reading: BatteryReading, mode: String, trySMC: Bool, metricsDir: String?) -> (PowerStatus, Bool) {
    let tel = readTelemetry(external: reading.external, trySMC: trySMC)
    let gov = readPowerGovernor(metricsDir: metricsDir)
    let status = PowerStatus(
        batteryPercent: reading.percent,
        isCharging: reading.charging,
        externalConnected: reading.external,
        powerMode: mode,
        cpuWatts: nil,
        gpuWatts: nil,
        adapterWatts: tel.adapterWatts,
        adapterMaxWatts: tel.adapterMaxWatts,
        systemWatts: tel.systemWatts,
        socWatts: tel.socWatts,
        thermalWatts: tel.thermalWatts,
        batteryWatts: tel.batteryWatts,
        telemetrySource: tel.source,
        governor: gov
    )
    return (status, tel.smcWorked)
}

func samplePowerOnce(metricsDir: String? = nil) -> PowerStatus? {
    guard let battery = readBattery() else { return nil }
    var (status, _) = powerStatus(battery, mode: powerMode(), trySMC: true, metricsDir: metricsDir)
    if let energy = EnergySampler() {
        _ = energy.sample()
        Thread.sleep(forTimeInterval: 1)
        (status.cpuWatts, status.gpuWatts) = energy.sample()
    }
    return status
}

final class PowerSampler {
    private let queue = DispatchQueue(label: "jarvis-switch.power", qos: .utility)
    private let modeQueue = DispatchQueue(label: "jarvis-switch.power-mode", qos: .utility)
    private let sampleLock = NSLock()
    private let onChange: ((PowerStatus?) -> Void)?
    private let readMode: () -> String
    private var metricsDir: String?
    private var sample: (status: PowerStatus, at: TimeInterval)?
    private var wakeObserver: NSObjectProtocol?
    private var powerStateObserver: NSObjectProtocol?
    private var timer: DispatchSourceTimer?
    private var energy: EnergySampler?
    private var energyFailures = 0
    private var smcFailures = 0
    private var mode: String?
    private var modeTime = Date.distantPast
    private var modePending = false
    private var external: Bool?

    init(metricsDir: String? = nil, readMode: @escaping () -> String = powerMode, onChange: ((PowerStatus?) -> Void)? = nil) {
        self.metricsDir = metricsDir
        self.readMode = readMode
        self.onChange = onChange
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.reset() }
        }
        powerStateObserver = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.modeTime = .distantPast }
        }
    }

    func setMetricsDir(_ dir: String?) {
        queue.async { [self] in self.metricsDir = dir }
    }

    deinit {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let powerStateObserver { NotificationCenter.default.removeObserver(powerStateObserver) }
    }

    var latest: PowerStatus? {
        sampleLock.withLock {
            guard let sample, ProcessInfo.processInfo.systemUptime - sample.at < 3 else { return nil }
            return sample.status
        }
    }

    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            energy = nil
            energyFailures = 0
            smcFailures = 0
            modeTime = .distantPast
            let next = DispatchSource.makeTimerSource(queue: queue)
            next.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(50))
            next.setEventHandler { [weak self] in self?.tick() }
            timer = next
            next.resume()
        }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            energy = nil
        }
    }

    private func reset() {
        energy = nil
        energyFailures = 0
        smcFailures = 0
        mode = nil
        modeTime = .distantPast
        external = nil
        publish(nil)
    }

    private func tick() {
        guard let battery = readBattery() else { publish(nil); return }
        if external != battery.external {
            smcFailures = 0
            external = battery.external
            mode = nil
            modeTime = .distantPast
        }
        refreshMode(at: Date())

        let trySMC = smcFailures < 3
        let currentMode = mode ?? (ProcessInfo.processInfo.isLowPowerModeEnabled ? "Low Power" : "—")
        var (status, smcWorked) = powerStatus(battery, mode: currentMode, trySMC: trySMC, metricsDir: metricsDir)
        if trySMC { smcFailures = smcWorked ? 0 : smcFailures + 1 }

        if energyFailures < 3 {
            if energy == nil { energy = EnergySampler() }
            if let energy {
                (status.cpuWatts, status.gpuWatts) = energy.sample()
            }
            if energy?.answered != true {
                energyFailures += 1
                if energyFailures == 3 { energy = nil }
            } else {
                energyFailures = 0
            }
        }
        publish(status)
    }

    func refreshMode(at time: Date) {
        guard !modePending, time.timeIntervalSince(modeTime) >= 14.5 else { return }
        modeTime = time
        modePending = true
        modeQueue.async { [self] in
            let reading = readMode()
            queue.async { [self] in
                modePending = false
                if modeTime == time { mode = reading }
            }
        }
    }

    func flushForTests() {
        modeQueue.sync {}
        queue.sync {}
    }

    private func publish(_ reading: PowerStatus?) {
        let changed = sampleLock.withLock {
            let previous = sample?.status
            sample = reading.map { ($0, ProcessInfo.processInfo.systemUptime) }
            return previous != reading
        }
        if changed { onChange?(reading) }
    }
}

final class PowerMonitor: ObservableObject {
    static let shared = PowerMonitor()
    @Published private(set) var status: PowerStatus?

    private lazy var sampler = PowerSampler { [weak self] reading in
        DispatchQueue.main.async { [weak self] in
            self?.status = reading
        }
    }

    private init() {}

    func configure(metricsDir: String?) { sampler.setMetricsDir(metricsDir) }
    func start() { sampler.start() }
    func stop() { sampler.stop() }
}
