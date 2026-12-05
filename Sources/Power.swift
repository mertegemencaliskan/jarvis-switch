import AppKit
import Darwin
import Foundation
import IOKit
import IOKit.ps

struct PowerStatus: Equatable {
    var batteryPercent: Int
    var isCharging: Bool
    var externalConnected: Bool
    var powerMode: String
    var cpuWatts: Double?
    var gpuWatts: Double?
    var adapterWatts: Double?
    var adapterMaxWatts: Int?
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

// AppleSMC's user client uses an 80-byte packet. Decode only the four bytes
// of PDTR after both calls return the expected packet and key length.
private func adapterSMCWatts() -> Double? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    var connection: io_connect_t = 0
    guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return nil }
    defer { IOServiceClose(connection) }

    let size = 80
    let resultOffset = 40
    let commandOffset = 42
    let bytesOffset = 48
    let keyInfoSizeOffset = 26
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

    putWord(0x50445452, at: 0)
    guard call(9), output[keyInfoSizeOffset..<(keyInfoSizeOffset + 4)].elementsEqual([4, 0, 0, 0]) else { return nil }
    putWord(4, at: keyInfoSizeOffset)
    guard call(5) else { return nil }
    let bits = output[bytesOffset..<(bytesOffset + 4)].enumerated().reduce(UInt32(0)) {
        $0 | (UInt32($1.element) << (8 * $1.offset))
    }
    let watts = Double(Float(bitPattern: bits))
    return watts > 0 ? wattsInRange(watts) : nil
}

private func readAdapter(trySMC: Bool) -> (watts: Double?, rating: Int?, smcWorked: Bool) {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    let smc = trySMC ? adapterSMCWatts() : nil
    guard service != 0 else { return (smc, nil, smc != nil) }
    defer { IOObjectRelease(service) }
    var registry: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(service, &registry, kCFAllocatorDefault, 0) == kIOReturnSuccess,
          let properties = registry?.takeRetainedValue() as? [String: Any] else { return (smc, nil, smc != nil) }
    let adapter = properties["AdapterDetails"] as? [String: Any]
    let maximum = num(adapter?["Watts"]).flatMap { (1...300).contains($0) ? Int($0) : nil }
    let power = properties["PowerTelemetryData"] as? [String: Any]
    let battery = properties["BatteryData"] as? [String: Any]
    let input = num(power?["SystemPowerIn"] ?? battery?["SystemPowerIn"]).map { $0 / 1000 }
    return (smc ?? wattsInRange(input), maximum, smc != nil)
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

        var totals: [String: Double] = [:]
        var dies: [String: Double] = [:]
        for entry in entries {
            let channel = entry as CFDictionary
            guard let name = api.name(channel)?.takeUnretainedValue() as String?,
                  let key = ["CPU Energy", "GPU Energy"].first(where: { name.hasSuffix($0) }),
                  let unit = api.unit(channel)?.takeUnretainedValue() as String?,
                  let scale = units[unit.lowercased()] else { continue }
            let count = api.value(channel, nil)
            guard count > 0 else { continue }  // Some hosts expose counters that do not advance.
            let watts = Double(count) * scale / elapsed
            if name == key { totals[key] = watts }
            else if name.hasPrefix("DIE") { dies[key, default: 0] += watts }
        }
        return (wattsInRange(totals["CPU Energy"] ?? dies["CPU Energy"]),
                wattsInRange(totals["GPU Energy"] ?? dies["GPU Energy"]))
    }
}

private func powerStatus(_ reading: BatteryReading, mode: String, trySMC: Bool) -> (PowerStatus, Bool) {
    let adapter = reading.external ? readAdapter(trySMC: trySMC) : (nil, nil, false)
    return (PowerStatus(batteryPercent: reading.percent, isCharging: reading.charging,
                        externalConnected: reading.external, powerMode: mode,
                        cpuWatts: nil, gpuWatts: nil, adapterWatts: adapter.0, adapterMaxWatts: adapter.1), adapter.2)
}

func samplePowerOnce() -> PowerStatus? {
    guard let battery = readBattery() else { return nil }
    var (status, _) = powerStatus(battery, mode: powerMode(), trySMC: true)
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
    private var sample: (status: PowerStatus, at: TimeInterval)?
    private var wakeObserver: NSObjectProtocol?
    private var timer: DispatchSourceTimer?
    private var energy: EnergySampler?
    private var energyFailures = 0
    private var smcFailures = 0
    private var mode: String?
    private var modeTime = Date.distantPast
    private var modePending = false
    private var external: Bool?

    init(onChange: ((PowerStatus?) -> Void)? = nil) {
        self.onChange = onChange
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.reset() }
        }
    }

    deinit {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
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
            reset()
            let next = DispatchSource.makeTimerSource(queue: queue)
            next.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(120))
            next.setEventHandler { [weak self] in self?.tick() }
            timer = next
            next.resume()
        }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            reset()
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
        var (status, smcWorked) = powerStatus(battery, mode: currentMode, trySMC: trySMC)
        if battery.external && trySMC { smcFailures = smcWorked ? 0 : smcFailures + 1 }

        if energyFailures < 3 {
            if energy == nil { energy = EnergySampler() }
            if let energy {
                (status.cpuWatts, status.gpuWatts) = energy.sample()
            }
            if status.cpuWatts == nil && status.gpuWatts == nil {
                energyFailures += 1
                if energyFailures == 3 { energy = nil }
            } else {
                energyFailures = 0
            }
        }
        publish(status)
    }

    private func refreshMode(at time: Date) {
        guard !modePending, time.timeIntervalSince(modeTime) >= 2 else { return }
        modeTime = time
        modePending = true
        modeQueue.async { [self] in
            let reading = powerMode()
            queue.async { [self] in
                modePending = false
                if modeTime == time { mode = reading }
            }
        }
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

    func start() { sampler.start() }
    func stop() { sampler.stop() }
}
