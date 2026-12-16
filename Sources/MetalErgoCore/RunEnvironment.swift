import Darwin
import Foundation
import IOKit.ps

/// System-wide observations. They cannot establish residency of a Metal buffer.
public struct EnvironmentReading: Codable, Sendable {
    public enum Pressure: String, Codable, Sendable {
        case normal, warning, critical

        // The sysctl exports dispatch flags, not XNU's internal enum.
        init?(flag: Int32) {
            switch flag {
            case 1: self = .normal
            case 2: self = .warning
            case 4: self = .critical
            default: return nil
            }
        }
    }

    public let pressure: Pressure?
    public let swapUsedBytes: UInt64?
    public let compressorBytes: UInt64?
    public let powerSource: String?
    public let lowPowerMode: Bool

    static func sample() -> Self {
        var flag: Int32 = 0
        var size = MemoryLayout.size(ofValue: flag)
        let pressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &flag, &size, nil, 0) == 0
            ? Pressure(flag: flag) : nil
        var swap = xsw_usage()
        size = MemoryLayout.size(ofValue: swap)
        let used = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 ? swap.xsu_used : nil
        var power: String?
        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
            power = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?
        }
        return Self(pressure: pressure, swapUsedBytes: used, compressorBytes: compressorSize(),
                    powerSource: power, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    private static func compressorSize() -> UInt64? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64()
        let capacity = MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, count == capacity else { return nil }
        return UInt64(stats.compressor_page_count) * UInt64(getpagesize())
    }
}

public struct RunEnvironment: Codable, Sendable {
    public let start: EnvironmentReading
    public private(set) var latest: EnvironmentReading
    public private(set) var peakPressure: EnvironmentReading.Pressure?
    public private(set) var peakSwapUsedBytes: UInt64?
    public private(set) var powerSourceChanged = false
    public private(set) var lowPowerModeChanged = false
    public private(set) var samples = 1

    init(_ reading: EnvironmentReading) {
        start = reading
        latest = reading
        peakPressure = reading.pressure
        peakSwapUsedBytes = reading.swapUsedBytes
    }

    mutating func record(_ reading: EnvironmentReading) {
        samples += 1
        latest = reading
        if let pressure = reading.pressure,
           peakPressure == nil || peakPressure == .normal || pressure == .critical {
            peakPressure = pressure
        }
        if let used = reading.swapUsedBytes {
            peakSwapUsedBytes = max(peakSwapUsedBytes ?? used, used)
        }
        if let initial = start.powerSource, let current = reading.powerSource, initial != current {
            powerSourceChanged = true
        }
        if start.lowPowerMode != reading.lowPowerMode { lowPowerModeChanged = true }
    }

    var fields: [String: String] {
        var result = [
            "samples": String(samples),
            "low_power_mode_start": String(start.lowPowerMode),
            "low_power_mode": String(latest.lowPowerMode),
            "low_power_mode_changed": String(lowPowerModeChanged),
            "power_source_changed": String(powerSourceChanged)
        ]
        result["power_source_start"] = start.powerSource
        result["power_source"] = latest.powerSource
        result["memory_pressure"] = latest.pressure?.rawValue
        result["peak_memory_pressure"] = peakPressure?.rawValue
        result["swap_used_bytes_start"] = start.swapUsedBytes.map(String.init)
        result["swap_used_bytes"] = latest.swapUsedBytes.map(String.init)
        result["peak_swap_used_bytes"] = peakSwapUsedBytes.map(String.init)
        result["compressor_bytes_start"] = start.compressorBytes.map(String.init)
        result["compressor_bytes"] = latest.compressorBytes.map(String.init)
        if let initial = start.swapUsedBytes, let current = latest.swapUsedBytes {
            result["swap_delta_bytes"] = String(Int64(clamping: current) - Int64(clamping: initial))
        }
        return result
    }
}

/// Keep slow system calls off the GPU submission path and statistics lock.
/// The first reading and each explicit boundary are serialized with timer ticks.
public final class EnvironmentMonitor: Sendable {
    private let queue = DispatchQueue(label: "dev.ergometal.environment", qos: .utility)
    private let timer: any DispatchSourceTimer
    private let store: StatisticsStore

    public init(store: StatisticsStore) {
        self.store = store
        timer = DispatchSource.makeTimerSource(queue: queue)
        store.recordEnvironment(.sample())
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(50))
        timer.setEventHandler { store.recordEnvironment(.sample()) }
        timer.resume()
    }

    public func beginSearchWindow() {
        queue.sync { store.recordEnvironment(.sample(), beginSearch: true) }
    }

    public func finish() {
        timer.cancel()
        queue.sync { store.recordEnvironment(.sample()) }
    }

    deinit { timer.cancel() }
}
