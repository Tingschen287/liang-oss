import CSMC
import Darwin
import Foundation
import IOKit
import Observation

/// This Mac, every few seconds: CPU load and temperature, memory as Activity
/// Monitor counts it, disk throughput, and the GPU's temperature and memory.
/// Everything comes from the kernel and IOKit — no `top`, `powermetrics` or
/// `nvidia-smi` in the loop.
@MainActor
@Observable
final class SystemMonitor {
    static let shared = SystemMonitor()
    static let interval: TimeInterval = 5

    struct Reading {
        /// Share of all cores busy, 0–100.
        var cpu: Double
        var cpuTemperature: Double?
        var memoryUsed: Double
        var memoryTotal: Double
        /// 1 normal, 2 warning, 4 critical.
        var pressure: Int
        /// Bytes per second.
        var diskRead: Double
        var diskWrite: Double
        var gpuTemperature: Double?
        var gpuMemory: Double?
    }

    private(set) var reading: Reading?
    /// Each account's bytes per day, from the counters' growth between reads.
    let ledger = VPSLedger()
    private var lastTicks: (busy: UInt64, total: UInt64)?
    private var lastDisk: (read: UInt64, write: UInt64, at: Date)?
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    private func sample() {
        let ticks = Self.cpuTicks()
        let cpu = lastTicks.map { last in
            let total = Double(ticks.total &- last.total)
            return total > 0 ? Double(ticks.busy &- last.busy) / total * 100 : 0
        } ?? 0
        lastTicks = ticks

        let now = Date()
        let disk = Self.diskBytes()
        var read = 0.0, write = 0.0
        if let last = lastDisk, now > last.at {
            let seconds = now.timeIntervalSince(last.at)
            read = Double(disk.read &- last.read) / seconds
            write = Double(disk.write &- last.write) / seconds
        }
        lastDisk = (disk.read, disk.write, now)

        let memory = Self.memory()
        let gpu = Self.gpu()
        reading = Reading(cpu: cpu, cpuTemperature: Self.cpuTemperature(),
                          memoryUsed: memory.used, memoryTotal: Double(ProcessInfo.processInfo.physicalMemory),
                          pressure: memory.pressure, diskRead: read, diskWrite: write,
                          gpuTemperature: gpu.temperature, gpuMemory: gpu.memory)
        // `LIANG_PERF_LOG=1` prints each reading, for checking the figures from a terminal.
        if ProcessInfo.processInfo.environment["LIANG_PERF_LOG"] != nil, let reading { print("perf", reading) }
    }

    // MARK: - Readers

    /// Busy and total ticks over every core (`CPU_STATE_IDLE` is the idle one).
    private static func cpuTicks() -> (busy: UInt64, total: UInt64) {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return (0, 0) }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        var busy: UInt64 = 0, total: UInt64 = 0
        for core in 0..<Int(count) {
            for state in 0..<Int(CPU_STATE_MAX) {
                let ticks = UInt64(UInt32(bitPattern: info[core * Int(CPU_STATE_MAX) + state]))
                total += ticks
                if state != Int(CPU_STATE_IDLE) { busy += ticks }
            }
        }
        return (busy, total)
    }

    /// Used = app memory (internal less purgeable) + wired + compressed — Activity Monitor's sum.
    private static func memory() -> (used: Double, pressure: Int) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        let page = Double(getpagesize())
        let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        let used = (app + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        return (used, Int(level))
    }

    private static func diskBytes() -> (read: UInt64, write: UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
            return (0, 0)
        }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0, write: UInt64 = 0
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            if let stats = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] {
                read += (stats["Bytes (Read)"] as? UInt64) ?? 0
                write += (stats["Bytes (Write)"] as? UInt64) ?? 0
            }
            IOObjectRelease(entry)
        }
        return (read, write)
    }

    /// The GPU driver's own statistics; utilization isn't among what this one reports.
    private static func gpu() -> (temperature: Double?, memory: Double?) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return (nil, nil)
        }
        defer { IOObjectRelease(iterator) }
        var temperature: Double?, memory: Double?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            var properties: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dictionary = properties?.takeRetainedValue() as? [String: Any] {
                let stats = dictionary["PerformanceStatistics"] as? [String: Any]
                let accumulated = dictionary["PerformanceStatisticsAccum"] as? [String: Any]
                temperature = temperature ?? (stats?["Temperature(C)"] as? NSNumber)?.doubleValue
                memory = memory ?? ((accumulated?["inUseVidMemoryBytes"] ?? stats?["In use system memory"]) as? NSNumber)?.doubleValue
            }
            IOObjectRelease(entry)
        }
        return (temperature, memory)
    }

    /// The CPU package's temperature: `TC0P`, else the die's `TC0D`.
    private static func cpuTemperature() -> Double? {
        for key in ["TC0P", "TC0D"] {
            let value = liang_smc_temperature(key)
            if value > 0, value < 130 { return value }
        }
        return nil
    }
}

/// The VPS's traffic this billing cycle (3x-ui server: vnstat for what is
/// billed), read over SSH by running the bundled `vps_probe.py` there from
/// stdin: nothing is installed or left on the server. Over SSH rather than the
/// panel's API, whose port has no TLS — its token would cross in the clear.
@MainActor
@Observable
final class VPSMonitor {
    static let shared = VPSMonitor()
    static let interval: TimeInterval = 900

    struct Reading {
        var used: Double
        var quota: Double
        var percent: Double
        var reset: String
        var daysLeft: Int?
        var start = ""
        var daysIn = 0
        var perDay: Double = 0
        /// The NIC's bytes each day of the cycle, by the server's date.
        var days: [String: Double] = [:]
        /// Each account's bytes as 3x-ui counts them, since its last reset.
        var clients: [Client] = []
    }

    struct Client: Hashable {
        let name: String
        let up: Double
        let down: Double
        var total: Double { up + down }
    }

    /// Where the VPS is set: without this file Liang has no VPS to watch.
    nonisolated static let settingsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".liang/vps.json")
    static var isConfigured: Bool { !PromoRender.hidesPrivate && FileManager.default.fileExists(atPath: settingsURL.path) }

    /// `~/.liang/vps.json`, every field given (an unreadable file falls back to these).
    struct Settings: Decodable {
        /// The `VPS` alias in ~/.ssh/config, as root (the alias's own user can't log in).
        var host = "root@VPS"
        var quotaGB = 1000.0
        var resetDay = 25
        var tzOffset = 8.0
    }

    private(set) var reading: Reading?
    /// Each account's bytes per day, from the counters' growth between reads.
    let ledger: VPSLedger
    private(set) var error: String?
    private(set) var checkedAt: Date?
    private var timer: Timer?

    init() {
        ledger = VPSLedger()
    }

    /// These figures and this ledger, for a synthetic picture or a test: it never
    /// probes, starts no timer, and keeps no file of its own.
    init(preview: Reading?, error: String? = nil, ledger: VPSLedger) {
        reading = preview
        self.ledger = ledger
        self.error = error
    }

    func start() {
        guard timer == nil, Self.isConfigured else { return }
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    func refresh() async {
        let settings = (try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: Self.settingsURL))) ?? Settings()
        guard let script = AppResources.bundle.url(forResource: "vps_probe", withExtension: "py").flatMap({ try? Data(contentsOf: $0) }) else {
            error = "缺少 vps_probe.py"
            return
        }
        let result = await Task.detached { Self.probe(settings, script: script) }.value
        checkedAt = Date()
        switch result {
        case .success(let reading):
            self.reading = reading
            ledger.record(reading.clients, at: checkedAt ?? Date())
            error = nil
            if ProcessInfo.processInfo.environment["LIANG_PERF_LOG"] != nil { print("vps", reading) }
        case .failure(let failure):
            error = failure.message
            if ProcessInfo.processInfo.environment["LIANG_PERF_LOG"] != nil { print("vps error", failure.message) }
        }
    }

    struct Failure: Error { let message: String }

    /// One SSH round trip; the numbers go into the command as numbers only.
    nonisolated private static func probe(_ settings: Settings, script: Data) -> Result<Reading, Failure> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        let remote = String(format: "python3 - --quota-gb %.3f --reset-day %d --tz-offset %.2f",
                            settings.quotaGB, settings.resetDay, settings.tzOffset)
        process.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", settings.host, remote]
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { return .failure(Failure(message: "ssh 启动失败")) }
        input.fileHandleForWriting.write(script)
        try? input.fileHandleForWriting.close()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let stderr = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        guard process.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let billing = json["billing"] as? [String: Any], let cycle = json["cycle"] as? [String: Any] else {
            let line = String(decoding: stderr, as: UTF8.self).split(separator: "\n").last.map(String.init)
            return .failure(Failure(message: line?.contains("Connection closed") == true ? "连不上（服务器断开 SSH）" : (line ?? "读取失败")))
        }
        let forecast = json["forecast"] as? [String: Any]
        let number = { (value: Any?) in (value as? NSNumber)?.doubleValue ?? 0 }
        let days = (json["days"] as? [String: Any] ?? [:]).mapValues(number)
        let clients = (json["clients"] as? [[String: Any]] ?? []).compactMap { client -> Client? in
            guard let name = client["name"] as? String else { return nil }
            return Client(name: name, up: number(client["up"]), down: number(client["down"]))
        }
        return .success(Reading(used: number(billing["bytes"]),
                                quota: number(billing["quota_bytes"]),
                                percent: number(billing["pct"]),
                                reset: cycle["reset"] as? String ?? "",
                                daysLeft: (forecast?["days_left"] as? NSNumber)?.intValue,
                                start: cycle["start"] as? String ?? "",
                                daysIn: (cycle["days_in"] as? NSNumber)?.intValue ?? 0,
                                perDay: number(forecast?["per_day_bytes"]),
                                days: days, clients: clients))
    }
}
