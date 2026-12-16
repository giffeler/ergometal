import Foundation
import IOKit.hidsystem
import Darwin
import Synchronization

public struct SoCTemperatureSample: Codable, Sendable {
    public let averageCelsius: Double
    public let maximumCelsius: Double
    public let sensorCount: Int

    fileprivate init(averageCelsius: Double, maximumCelsius: Double, sensorCount: Int) {
        self.averageCelsius = averageCelsius
        self.maximumCelsius = maximumCelsius
        self.sensorCount = sensorCount
    }
}

public enum SoCTemperatureTelemetry {
    public static func sample() -> SoCTemperatureSample? {
        SoCTemperatureReader().sample()
    }
}

/// Best-effort Apple Silicon temperature telemetry. macOS has no public API
/// for numeric SoC temperatures, so the private HID event functions are
/// resolved dynamically. Missing symbols or sensors simply disable the
/// numeric fields while ProcessInfo.thermalState remains available.
private final class SoCTemperatureReader {
    private typealias CreateClient = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatching = @convention(c) (UnsafeRawPointer, CFDictionary) -> Void
    private typealias CopyEvent = @convention(c) (
        UnsafeRawPointer, Int64, Int32, Int64
    ) -> Unmanaged<AnyObject>?
    private typealias GetFloatValue = @convention(c) (UnsafeRawPointer, Int64) -> Double

    private struct Functions {
        let createClient: CreateClient
        let setMatching: SetMatching
        let copyEvent: CopyEvent
        let getFloatValue: GetFloatValue
    }

    private let framework: UnsafeMutableRawPointer?
    private let functions: Functions?

    init() {
        guard let framework = dlopen(
            "/System/Library/Frameworks/IOKit.framework/IOKit",
            RTLD_LAZY | RTLD_LOCAL)
        else {
            self.framework = nil
            functions = nil
            return
        }
        guard let createClient = dlsym(framework, "IOHIDEventSystemClientCreate"),
              let setMatching = dlsym(framework, "IOHIDEventSystemClientSetMatching"),
              let copyEvent = dlsym(framework, "IOHIDServiceClientCopyEvent"),
              let getFloatValue = dlsym(framework, "IOHIDEventGetFloatValue")
        else {
            dlclose(framework)
            self.framework = nil
            functions = nil
            return
        }
        self.framework = framework
        functions = Functions(
            createClient: unsafeBitCast(createClient, to: CreateClient.self),
            setMatching: unsafeBitCast(setMatching, to: SetMatching.self),
            copyEvent: unsafeBitCast(copyEvent, to: CopyEvent.self),
            getFloatValue: unsafeBitCast(getFloatValue, to: GetFloatValue.self))
    }

    deinit {
        if let framework { dlclose(framework) }
    }

    func sample() -> SoCTemperatureSample? {
        guard let functions,
              let unmanagedClient = functions.createClient(nil)
        else { return nil }

        let clientObject = unmanagedClient.takeRetainedValue()
        let clientPointer = Unmanaged.passUnretained(clientObject).toOpaque()
        let matching = [
            "PrimaryUsagePage": 0xff00,
            "PrimaryUsage": 0x0005
        ] as CFDictionary
        functions.setMatching(clientPointer, matching)

        let client = unsafeDowncast(clientObject, to: IOHIDEventSystemClient.self)
        guard let services = IOHIDEventSystemClientCopyServices(client) else { return nil }

        var readingsByName: [String: [Double]] = [:]
        for index in 0..<CFArrayGetCount(services) {
            let service = unsafeBitCast(
                CFArrayGetValueAtIndex(services, index),
                to: IOHIDServiceClient.self)
            guard let rawName = IOHIDServiceClientCopyProperty(service, "Product" as CFString)
            else { continue }
            let name = String(describing: rawName)
            let lowercasedName = name.lowercased()
            guard lowercasedName.contains("tdie")
                    || lowercasedName.contains("mtr temp sensor")
            else { continue }

            let servicePointer = Unmanaged.passUnretained(service).toOpaque()
            guard let unmanagedEvent = functions.copyEvent(
                servicePointer, 15, 0, 0)
            else { continue }
            let event = unmanagedEvent.takeRetainedValue()
            let value = functions.getFloatValue(
                Unmanaged.passUnretained(event).toOpaque(),
                15 << 16)
            guard value.isFinite, value > 0, value <= 150 else { continue }
            readingsByName[name, default: []].append(value)
        }

        let readings = readingsByName.values.map {
            $0.reduce(0, +) / Double($0.count)
        }
        guard let maximum = readings.max(), !readings.isEmpty else { return nil }
        return SoCTemperatureSample(
            averageCelsius: readings.reduce(0, +) / Double(readings.count),
            maximumCelsius: maximum,
            sensorCount: readings.count)
    }
}

public enum MinerMode: String, Codable, Sendable { case idle, benchmark, replay, mining }
public enum MinerState: String, Codable, Sendable {
    case starting, buildingDataset = "building_dataset", searching, reconnecting, stopped, failed
}

public struct JobStatistics: Codable, Sendable {
    public var id: String?
    public var height: Int?
    public var receivedAt: Date?
    public var difficulty: Double?
    public var targetHex: String?

    public init(
        id: String? = nil,
        height: Int? = nil,
        receivedAt: Date? = nil,
        difficulty: Double? = nil,
        targetHex: String? = nil
    ) {
        self.id = id
        self.height = height
        self.receivedAt = receivedAt
        self.difficulty = difficulty
        self.targetHex = targetHex
    }
}

public struct ShareStatistics: Codable, Sendable {
    public var expected = 0.0
    public var found = 0
    public var submitted = 0
    public var accepted = 0
    public var rejected = 0
    public var stale = 0

    public init(
        expected: Double = 0,
        found: Int = 0,
        submitted: Int = 0,
        accepted: Int = 0,
        rejected: Int = 0,
        stale: Int = 0
    ) {
        self.expected = expected
        self.found = found
        self.submitted = submitted
        self.accepted = accepted
        self.rejected = rejected
        self.stale = stale
    }
}

public struct MinerSnapshot: Codable, Sendable {
    public let schemaVersion: Int
    public let sessionID: UUID
    public let startedAt: Date
    public var sampledAt: Date
    public var mode: MinerMode
    public var state: MinerState
    public var device: MetalDeviceInfo?
    public var profile: String
    public var autotuneMode: AutotuneMode?
    public var tuning: ResolvedTuning?
    public var poolHost: String?
    public var poolConnected: Bool
    public var job: JobStatistics
    public var nonces: UInt64
    public var hashrate: Double
    public var averageHashrate: Double
    public var effectiveHashrate: Double
    public var datasetBytes: UInt64
    public var datasetBuildSeconds: Double
    public var datasetBuildGPUSeconds: Double
    public var datasetActivationSeconds: Double
    public var datasetSource: DatasetBuildSource?
    public var datasetActivations: Int
    public var datasetBuiltActivations: Int
    public var datasetPrefetchedActivations: Int
    public var datasetCachedActivations: Int
    public var datasetActivationSecondsTotal: Double
    public var datasetPrefetchWaits: Int
    public var datasetPrefetchWaitSecondsTotal: Double
    public var datasetWork: DatasetWorkMetrics
    public var prefetchHeight: Int?
    public var prefetchProgress: Double
    public var prefetchBuildSeconds: Double?
    public var prefetchError: String?
    public var gpuSeconds: Double
    public var searchSeconds: Double
    public var reconnects: Int
    public var protocolErrors: Int
    public var environment: RunEnvironment?
    public var searchEnvironment: RunEnvironment?
    public var thermalState: String
    public var socTemperatureAverageCelsius: Double?
    public var socTemperatureMaximumCelsius: Double?
    public var socTemperatureSessionPeakCelsius: Double?
    public var socTemperatureSensorCount: Int
    public var temperatureSource: String
    public var shares: ShareStatistics
    public var donation: DonationStatistics
    public var lastError: String?
}

public extension MinerSnapshot {
    var searchDutyCycle: Double {
        let elapsed = max(0, sampledAt.timeIntervalSince(startedAt))
        return elapsed > 0 ? min(1, max(0, searchSeconds / elapsed)) : 0
    }

    var shareLuckRatio: Double? {
        shares.expected > 0 ? Double(shares.accepted) / shares.expected : nil
    }

    /// A credential-free, flat representation for append-only event logs.
    var eventFields: [String: String] {
        var fields: [String: String] = [
            "elapsed_seconds": String(max(0, sampledAt.timeIntervalSince(startedAt))),
            "state": state.rawValue,
            "profile": profile,
            "nonces": String(nonces),
            "hashrate": String(hashrate),
            "average_hashrate": String(averageHashrate),
            "effective_hashrate": String(effectiveHashrate),
            "gpu_seconds": String(gpuSeconds),
            "search_seconds": String(searchSeconds),
            "search_duty_cycle": String(searchDutyCycle),
            "dataset_bytes": String(datasetBytes),
            "dataset_build_seconds": String(datasetBuildSeconds),
            "dataset_build_gpu_seconds": String(datasetBuildGPUSeconds),
            "dataset_activation_seconds": String(datasetActivationSeconds),
            "dataset_activations_total": String(datasetActivations),
            "dataset_built_activations_total": String(datasetBuiltActivations),
            "dataset_prefetched_activations_total": String(datasetPrefetchedActivations),
            "dataset_cached_activations_total": String(datasetCachedActivations),
            "dataset_activation_seconds_total": String(datasetActivationSecondsTotal),
            "dataset_prefetch_waits_total": String(datasetPrefetchWaits),
            "dataset_prefetch_wait_seconds_total": String(datasetPrefetchWaitSecondsTotal),
            "prefetch_progress": String(prefetchProgress)
        ]
        for (prefix, window) in [("system_", environment), ("search_system_", searchEnvironment)] {
            if let window {
                for (key, value) in window.fields { fields[prefix + key] = value }
            }
        }
        fields["metal_recommended_working_set_bytes"] = device.map { String($0.recommendedWorkingSetBytes) }
        let workFields: [String: String] = [
            "dataset_cold_builds_completed_total": String(datasetWork.coldBuildsCompleted),
            "dataset_cold_builds_cancelled_total": String(datasetWork.coldBuildsCancelled),
            "dataset_cold_builds_failed_total": String(datasetWork.coldBuildsFailed),
            "dataset_cold_builds_resumed_total": String(datasetWork.coldBuildsResumed),
            "dataset_cold_build_resumed_elements_total": String(datasetWork.coldBuildResumedElements),
            "dataset_cold_build_wall_seconds_total": String(datasetWork.coldBuildWallSeconds),
            "dataset_cold_build_gpu_seconds_total": String(datasetWork.coldBuildGPUSeconds),
            "dataset_prefetch_builds_started_total": String(datasetWork.prefetchBuildsStarted),
            "dataset_prefetch_builds_completed_total": String(datasetWork.prefetchBuildsCompleted),
            "dataset_prefetch_builds_cancelled_total": String(datasetWork.prefetchBuildsCancelled),
            "dataset_prefetch_builds_failed_total": String(datasetWork.prefetchBuildsFailed),
            "dataset_prefetch_builds_discarded_total": String(datasetWork.prefetchBuildsDiscarded),
            "dataset_prefetch_build_wall_seconds_total": String(datasetWork.prefetchBuildWallSeconds),
            "dataset_prefetch_build_gpu_seconds_total": String(datasetWork.prefetchBuildGPUSeconds),
            "dataset_prefetch_wasted_wall_seconds_total": String(datasetWork.prefetchWastedWallSeconds),
            "dataset_prefetch_wasted_gpu_seconds_total": String(datasetWork.prefetchWastedGPUSeconds),
            "gpu_build_commands_completed_total": String(datasetWork.buildCommandsCompleted),
            "gpu_build_command_wall_seconds_total": String(datasetWork.buildCommandWallSeconds),
            "gpu_build_command_gpu_seconds_total": String(datasetWork.buildCommandGPUSeconds),
            "gpu_build_command_non_gpu_seconds_total": String(max(
                0, datasetWork.buildCommandWallSeconds - datasetWork.buildCommandGPUSeconds)),
            "gpu_search_commands_completed_total": String(datasetWork.searchCommandsCompleted),
            "gpu_search_command_wall_seconds_total": String(datasetWork.searchCommandWallSeconds),
            "gpu_search_command_gpu_seconds_total": String(datasetWork.searchCommandGPUSeconds),
            "gpu_search_command_non_gpu_seconds_total": String(max(
                0, datasetWork.searchCommandWallSeconds - datasetWork.searchCommandGPUSeconds)),
            "gpu_search_command_wall_busy_seconds_total": String(
                datasetWork.searchCommandWallBusySeconds),
            "gpu_search_command_gpu_busy_seconds_total": String(
                datasetWork.searchCommandGPUBusySeconds),
            "gpu_search_command_non_gpu_busy_seconds_total": String(max(
                0,
                datasetWork.searchCommandWallBusySeconds
                    - datasetWork.searchCommandGPUBusySeconds))
        ]
        fields.merge(workFields) { _, new in new }
        let runtimeFields: [String: String] = [
            "pool_connected": String(poolConnected),
            "reconnects": String(reconnects),
            "protocol_errors": String(protocolErrors),
            "thermal_state": thermalState,
            "soc_temperature_sensor_count": String(socTemperatureSensorCount),
            "temperature_source": temperatureSource,
            "shares_expected": String(shares.expected),
            "shares_found": String(shares.found),
            "shares_submitted": String(shares.submitted),
            "shares_accepted": String(shares.accepted),
            "shares_rejected": String(shares.rejected),
            "shares_stale": String(shares.stale),
            "donation_percent": String(donation.percent),
            "donation_scheduled_recipient": donation.scheduledRecipient.rawValue,
            "donation_active_recipient": donation.activeRecipient.rawValue,
            "donation_window_seconds": String(donation.windowSeconds),
            "donation_search_seconds": String(donation.searchSeconds),
            "donation_nonces": String(donation.nonces),
            "donation_shares_expected": String(donation.shares.expected),
            "donation_shares_found": String(donation.shares.found),
            "donation_shares_submitted": String(donation.shares.submitted),
            "donation_shares_accepted": String(donation.shares.accepted),
            "donation_shares_rejected": String(donation.shares.rejected),
            "donation_shares_stale": String(donation.shares.stale),
            "donation_switches": String(donation.switches),
            "donation_failures": String(donation.failures)
        ]
        fields.merge(runtimeFields) { _, new in new }
        if let id = job.id { fields["job_id"] = id }
        if let height = job.height { fields["height"] = String(height) }
        if let difficulty = job.difficulty { fields["difficulty"] = String(difficulty) }
        if let targetHex = job.targetHex { fields["job_target_hex"] = targetHex }
        if let source = datasetSource { fields["dataset_source"] = source.rawValue }
        if let height = prefetchHeight { fields["prefetch_height"] = String(height) }
        if let seconds = prefetchBuildSeconds { fields["prefetch_build_seconds"] = String(seconds) }
        if let error = prefetchError { fields["prefetch_error"] = error }
        if let temperature = socTemperatureAverageCelsius {
            fields["soc_temperature_average_celsius"] = String(temperature)
        }
        if let temperature = socTemperatureMaximumCelsius {
            fields["soc_temperature_maximum_celsius"] = String(temperature)
        }
        if let temperature = socTemperatureSessionPeakCelsius {
            fields["soc_temperature_session_peak_celsius"] = String(temperature)
        }
        if let luck = shareLuckRatio {
            fields["share_luck_ratio"] = String(luck)
        }
        if let value = device?.searchPipelineMaxThreads {
            fields["search_pipeline_max_threads"] = String(value)
        }
        if let value = device?.buildPipelineMaxThreads {
            fields["build_pipeline_max_threads"] = String(value)
        }
        if let device {
            fields["gpu_architecture"] = device.architectureName
            fields["gpu_generation"] = device.generation.rawValue
            fields["gpu_family"] = device.highestKnownAppleFamily.map { "apple\($0)" } ?? "unknown"
        }
        if let autotuneMode { fields["autotune_mode"] = autotuneMode.rawValue }
        if let tuning {
            let configuration = tuning.configuration
            fields["threadgroup_size"] = String(configuration.searchThreadgroupSize)
            fields["dataset_threadgroup_size"] = String(configuration.datasetThreadgroupSize)
            fields["batch_nonces"] = String(configuration.batchNonces)
            fields["prebuild_batch_nonces"] = String(configuration.prebuildBatchNonces)
            fields["build_chunk_elements"] = String(
                configuration.synchronousBuildChunkElements)
            fields["prefetch_chunk_elements"] = String(
                configuration.prefetchBuildChunkElements)
            fields["search_pipeline_depth"] = String(configuration.searchPipelineDepth)
            fields["build_pipeline_depth"] = String(configuration.buildPipelineDepth)
            fields["tuning_provenance"] = tuning.summaryProvenance.rawValue
            if let cacheKey = tuning.cacheKey { fields["autotune_cache_key"] = cacheKey }
            for (field, source) in tuning.provenance {
                fields["tuning_source_\(field)"] = source.rawValue
            }
        }
        return fields
    }
}

public final class StatisticsStore: Sendable {
    private struct State {
        let temperatureReader: SoCTemperatureReader
        var value: MinerSnapshot
        var donationWindowStartedAt: Date?
    }

    private let state: Mutex<State>

    public init(
        mode: MinerMode = .idle,
        profile: String = "efficiency",
        device: MetalDeviceInfo? = nil,
        autotuneMode: AutotuneMode? = nil,
        tuning: ResolvedTuning? = nil
    ) {
        let now = Date()
        let temperatureReader = SoCTemperatureReader()
        let temperature = temperatureReader.sample()
        let value = MinerSnapshot(schemaVersion: 1, sessionID: UUID(), startedAt: now, sampledAt: now,
            mode: mode, state: .starting, device: device, profile: profile,
            autotuneMode: autotuneMode, tuning: tuning, poolHost: nil,
            poolConnected: false, job: JobStatistics(), nonces: 0, hashrate: 0,
            averageHashrate: 0, effectiveHashrate: 0, datasetBytes: 0,
            datasetBuildSeconds: 0, datasetBuildGPUSeconds: 0,
            datasetActivationSeconds: 0, datasetSource: nil,
            datasetActivations: 0, datasetBuiltActivations: 0,
            datasetPrefetchedActivations: 0, datasetCachedActivations: 0,
            datasetActivationSecondsTotal: 0, datasetPrefetchWaits: 0,
            datasetPrefetchWaitSecondsTotal: 0, datasetWork: DatasetWorkMetrics(),
            prefetchHeight: nil, prefetchProgress: 0, prefetchBuildSeconds: nil,
            prefetchError: nil,
            gpuSeconds: 0, searchSeconds: 0,
            reconnects: 0, protocolErrors: 0, thermalState: Self.thermalName,
            socTemperatureAverageCelsius: temperature?.averageCelsius,
            socTemperatureMaximumCelsius: temperature?.maximumCelsius,
            socTemperatureSessionPeakCelsius: temperature?.maximumCelsius,
            socTemperatureSensorCount: temperature?.sensorCount ?? 0,
            temperatureSource: temperature == nil ? "unavailable" : "iohid_soc_die",
            shares: ShareStatistics(), donation: DonationStatistics(), lastError: nil)
        state = Mutex(State(
            temperatureReader: temperatureReader,
            value: value,
            donationWindowStartedAt: nil))
    }

    public func update(_ body: @Sendable (inout MinerSnapshot) -> Void) {
        state.withLock { state in
            body(&state.value)
            // A completed search window is no longer current during dataset
            // work, reconnects or shutdown. Do not revive it on search restart.
            if state.value.state != .searching { state.value.hashrate = 0 }
            if let temperature = state.value.socTemperatureMaximumCelsius {
                state.value.socTemperatureSessionPeakCelsius = max(
                    state.value.socTemperatureSessionPeakCelsius ?? temperature,
                    temperature)
            }
            state.value.sampledAt = Date()
            state.value.thermalState = Self.thermalName
        }
    }

    func recordEnvironment(_ reading: EnvironmentReading, beginSearch: Bool = false) {
        state.withLock { state in
            if state.value.environment == nil {
                state.value.environment = RunEnvironment(reading)
            } else {
                state.value.environment?.record(reading)
            }
            if beginSearch {
                state.value.searchEnvironment = RunEnvironment(reading)
            } else {
                state.value.searchEnvironment?.record(reading)
            }
        }
    }

    public func recordDatasetActivation(_ build: DatasetBuild) {
        state.withLock { state in
            state.value.datasetBytes = build.bytes
            state.value.datasetBuildSeconds = build.seconds
            state.value.datasetBuildGPUSeconds = build.gpuSeconds
            state.value.datasetActivationSeconds = build.activationSeconds
            state.value.datasetSource = build.source
            state.value.datasetActivations += 1
            state.value.datasetActivationSecondsTotal += build.activationSeconds
            switch build.source {
            case .built: state.value.datasetBuiltActivations += 1
            case .prefetched: state.value.datasetPrefetchedActivations += 1
            case .cached: state.value.datasetCachedActivations += 1
            }
            if build.waitedForPrefetch {
                state.value.datasetPrefetchWaits += 1
                state.value.datasetPrefetchWaitSecondsTotal += build.prefetchWaitSeconds
            }
            state.value.sampledAt = Date()
        }
    }

    public func updateDatasetWork(_ metrics: DatasetWorkMetrics) {
        state.withLock { state in
            state.value.datasetWork = metrics
            state.value.sampledAt = Date()
        }
    }

    /// Counts completed nonces exactly once. `wallSeconds` is newly accounted
    /// active time, with overlap across calls removed by the caller. For a
    /// pipelined measurement, `hashrateWindowSeconds` must instead be the union
    /// of the full command intervals belonging to these same `nonces`.
    /// Omitting it is appropriate for standalone, nonoverlapping batches.
    public func recordBatch(
        nonces: Int,
        gpuSeconds: Double,
        wallSeconds: Double,
        hashrateWindowSeconds: Double? = nil,
        shareTarget: UInt256? = nil,
        recipient: MiningRecipient = .user
    ) {
        state.withLock { state in
            state.value.nonces += UInt64(nonces)
            state.value.gpuSeconds += gpuSeconds
            state.value.searchSeconds += wallSeconds
            if recipient == .donation {
                state.value.donation.nonces += UInt64(nonces)
                state.value.donation.searchSeconds += wallSeconds
            }
            if let shareTarget {
                let expected = Double(nonces) * Self.shareProbability(for: shareTarget)
                state.value.shares.expected += expected
                if recipient == .donation {
                    state.value.donation.shares.expected += expected
                }
            }
            let now = Date()
            let windowSeconds = hashrateWindowSeconds ?? wallSeconds
            // Late completions still count during a drain, but must not restore
            // the current rate after search has stopped.
            state.value.hashrate = state.value.state == .searching && windowSeconds > 0
                ? Double(nonces) / windowSeconds
                : 0
            state.value.averageHashrate = state.value.searchSeconds > 0
                ? Double(state.value.nonces) / state.value.searchSeconds
                : 0
            let elapsed = now.timeIntervalSince(state.value.startedAt)
            state.value.effectiveHashrate = elapsed > 0
                ? Double(state.value.nonces) / elapsed
                : 0
            state.value.sampledAt = now
            state.value.thermalState = Self.thermalName
        }
    }

    public func configureDonation(percent: Int, initialRecipient: MiningRecipient) {
        state.withLock { state in
            let now = Date()
            state.value.donation = DonationStatistics(
                percent: percent,
                scheduledRecipient: initialRecipient,
                activeRecipient: initialRecipient)
            state.donationWindowStartedAt = percent > 0 && initialRecipient == .donation
                ? now
                : nil
            state.value.sampledAt = now
        }
    }

    public func setDonationScheduledRecipient(_ recipient: MiningRecipient) {
        state.withLock { state in
            let now = Date()
            Self.finishDonationWindow(in: &state, at: now)
            state.value.donation.scheduledRecipient = recipient
            state.donationWindowStartedAt = state.value.donation.percent > 0
                    && recipient == .donation
                ? now
                : nil
            state.value.sampledAt = now
        }
    }

    public func setActiveMiningRecipient(_ recipient: MiningRecipient, switched: Bool) {
        state.withLock { state in
            state.value.donation.activeRecipient = recipient
            if switched { state.value.donation.switches += 1 }
            state.value.sampledAt = Date()
        }
    }

    public func recordDonationFailure() {
        state.withLock { state in
            state.value.donation.failures += 1
            state.value.sampledAt = Date()
        }
    }

    public func recordShareFound(recipient: MiningRecipient) {
        state.withLock { state in
            state.value.shares.found += 1
            if recipient == .donation { state.value.donation.shares.found += 1 }
            state.value.sampledAt = Date()
        }
    }

    public func recordShareSubmitted(recipient: MiningRecipient) {
        state.withLock { state in
            state.value.shares.submitted += 1
            if recipient == .donation { state.value.donation.shares.submitted += 1 }
            state.value.sampledAt = Date()
        }
    }

    public func recordShareStale(recipient: MiningRecipient) {
        state.withLock { state in
            state.value.shares.stale += 1
            if recipient == .donation { state.value.donation.shares.stale += 1 }
            state.value.sampledAt = Date()
        }
    }

    public func recordShareResult(recipient: MiningRecipient, accepted: Bool) {
        state.withLock { state in
            if accepted {
                state.value.shares.accepted += 1
                if recipient == .donation { state.value.donation.shares.accepted += 1 }
            } else {
                state.value.shares.rejected += 1
                if recipient == .donation { state.value.donation.shares.rejected += 1 }
            }
            state.value.sampledAt = Date()
        }
    }

    public func finishDonationTiming() {
        state.withLock { state in
            let now = Date()
            Self.finishDonationWindow(in: &state, at: now)
            state.value.sampledAt = now
        }
    }

    /// Refreshes wall-clock dependent values even while no search batch is
    /// completing, for example during a long dataset build.
    @discardableResult
    public func refresh() -> MinerSnapshot {
        refresh(at: Date())
    }

    @discardableResult
    func refresh(at now: Date) -> MinerSnapshot {
        state.withLock { state in
            let elapsed = now.timeIntervalSince(state.value.startedAt)
            state.value.effectiveHashrate = elapsed > 0
                ? Double(state.value.nonces) / elapsed
                : 0
            let temperature = state.temperatureReader.sample()
            state.value.socTemperatureAverageCelsius = temperature?.averageCelsius
            state.value.socTemperatureMaximumCelsius = temperature?.maximumCelsius
            if let maximum = temperature?.maximumCelsius {
                state.value.socTemperatureSessionPeakCelsius = max(
                    state.value.socTemperatureSessionPeakCelsius ?? maximum,
                    maximum)
            }
            state.value.socTemperatureSensorCount = temperature?.sensorCount ?? 0
            state.value.temperatureSource = temperature == nil ? "unavailable" : "iohid_soc_die"
            state.value.sampledAt = now
            state.value.thermalState = Self.thermalName
            return Self.snapshotValue(from: state, at: now)
        }
    }

    public func snapshot() -> MinerSnapshot {
        state.withLock { Self.snapshotValue(from: $0, at: Date()) }
    }

    public func prometheus() -> String {
        let s = snapshot()
        let labels = "session=\"\(s.sessionID.uuidString)\",mode=\"\(s.mode.rawValue)\""
        var output = """
        # HELP ergometal_hashrate Nonces per active second in the latest completed command window; zero outside searching.
        # TYPE ergometal_hashrate gauge
        ergometal_hashrate{\(labels)} \(s.hashrate)
        # TYPE ergometal_nonces_total counter
        ergometal_nonces_total{\(labels)} \(s.nonces)
        # HELP ergometal_effective_hashrate Nonces searched per wall-clock second, including dataset work.
        # TYPE ergometal_effective_hashrate gauge
        ergometal_effective_hashrate{\(labels)} \(s.effectiveHashrate)
        # TYPE ergometal_gpu_seconds_total counter
        ergometal_gpu_seconds_total{\(labels)} \(s.gpuSeconds)
        # TYPE ergometal_search_seconds_total counter
        ergometal_search_seconds_total{\(labels)} \(s.searchSeconds)
        # HELP ergometal_search_duty_cycle Fraction of session wall time spent actively searching.
        # TYPE ergometal_search_duty_cycle gauge
        ergometal_search_duty_cycle{\(labels)} \(s.searchDutyCycle)
        # TYPE ergometal_dataset_build_seconds gauge
        ergometal_dataset_build_seconds{\(labels)} \(s.datasetBuildSeconds)
        # TYPE ergometal_dataset_build_gpu_seconds gauge
        ergometal_dataset_build_gpu_seconds{\(labels)} \(s.datasetBuildGPUSeconds)
        # TYPE ergometal_dataset_activation_seconds gauge
        ergometal_dataset_activation_seconds{\(labels)} \(s.datasetActivationSeconds)
        # TYPE ergometal_dataset_activations_total counter
        ergometal_dataset_activations_total{\(labels)} \(s.datasetActivations)
        # TYPE ergometal_dataset_built_activations_total counter
        ergometal_dataset_built_activations_total{\(labels)} \(s.datasetBuiltActivations)
        # TYPE ergometal_dataset_prefetched_activations_total counter
        ergometal_dataset_prefetched_activations_total{\(labels)} \(s.datasetPrefetchedActivations)
        # TYPE ergometal_dataset_cached_activations_total counter
        ergometal_dataset_cached_activations_total{\(labels)} \(s.datasetCachedActivations)
        # TYPE ergometal_dataset_activation_seconds_total counter
        ergometal_dataset_activation_seconds_total{\(labels)} \(s.datasetActivationSecondsTotal)
        # TYPE ergometal_dataset_prefetch_waits_total counter
        ergometal_dataset_prefetch_waits_total{\(labels)} \(s.datasetPrefetchWaits)
        # TYPE ergometal_dataset_prefetch_wait_seconds_total counter
        ergometal_dataset_prefetch_wait_seconds_total{\(labels)} \(s.datasetPrefetchWaitSecondsTotal)
        # TYPE ergometal_dataset_cold_builds_completed_total counter
        ergometal_dataset_cold_builds_completed_total{\(labels)} \(s.datasetWork.coldBuildsCompleted)
        # TYPE ergometal_dataset_cold_builds_cancelled_total counter
        ergometal_dataset_cold_builds_cancelled_total{\(labels)} \(s.datasetWork.coldBuildsCancelled)
        # TYPE ergometal_dataset_cold_builds_failed_total counter
        ergometal_dataset_cold_builds_failed_total{\(labels)} \(s.datasetWork.coldBuildsFailed)
        # TYPE ergometal_dataset_cold_builds_resumed_total counter
        ergometal_dataset_cold_builds_resumed_total{\(labels)} \(s.datasetWork.coldBuildsResumed)
        # TYPE ergometal_dataset_cold_build_resumed_elements_total counter
        ergometal_dataset_cold_build_resumed_elements_total{\(labels)} \(s.datasetWork.coldBuildResumedElements)
        # TYPE ergometal_dataset_cold_build_wall_seconds_total counter
        ergometal_dataset_cold_build_wall_seconds_total{\(labels)} \(s.datasetWork.coldBuildWallSeconds)
        # TYPE ergometal_dataset_cold_build_gpu_seconds_total counter
        ergometal_dataset_cold_build_gpu_seconds_total{\(labels)} \(s.datasetWork.coldBuildGPUSeconds)
        # TYPE ergometal_dataset_prefetch_builds_started_total counter
        ergometal_dataset_prefetch_builds_started_total{\(labels)} \(s.datasetWork.prefetchBuildsStarted)
        # TYPE ergometal_dataset_prefetch_builds_completed_total counter
        ergometal_dataset_prefetch_builds_completed_total{\(labels)} \(s.datasetWork.prefetchBuildsCompleted)
        # TYPE ergometal_dataset_prefetch_builds_cancelled_total counter
        ergometal_dataset_prefetch_builds_cancelled_total{\(labels)} \(s.datasetWork.prefetchBuildsCancelled)
        # TYPE ergometal_dataset_prefetch_builds_failed_total counter
        ergometal_dataset_prefetch_builds_failed_total{\(labels)} \(s.datasetWork.prefetchBuildsFailed)
        # TYPE ergometal_dataset_prefetch_builds_discarded_total counter
        ergometal_dataset_prefetch_builds_discarded_total{\(labels)} \(s.datasetWork.prefetchBuildsDiscarded)
        # TYPE ergometal_dataset_prefetch_build_wall_seconds_total counter
        ergometal_dataset_prefetch_build_wall_seconds_total{\(labels)} \(s.datasetWork.prefetchBuildWallSeconds)
        # TYPE ergometal_dataset_prefetch_build_gpu_seconds_total counter
        ergometal_dataset_prefetch_build_gpu_seconds_total{\(labels)} \(s.datasetWork.prefetchBuildGPUSeconds)
        # TYPE ergometal_dataset_prefetch_wasted_wall_seconds_total counter
        ergometal_dataset_prefetch_wasted_wall_seconds_total{\(labels)} \(s.datasetWork.prefetchWastedWallSeconds)
        # TYPE ergometal_dataset_prefetch_wasted_gpu_seconds_total counter
        ergometal_dataset_prefetch_wasted_gpu_seconds_total{\(labels)} \(s.datasetWork.prefetchWastedGPUSeconds)
        # TYPE ergometal_gpu_build_commands_completed_total counter
        ergometal_gpu_build_commands_completed_total{\(labels)} \(s.datasetWork.buildCommandsCompleted)
        # TYPE ergometal_gpu_build_command_wall_seconds_total counter
        ergometal_gpu_build_command_wall_seconds_total{\(labels)} \(s.datasetWork.buildCommandWallSeconds)
        # TYPE ergometal_gpu_build_command_gpu_seconds_total counter
        ergometal_gpu_build_command_gpu_seconds_total{\(labels)} \(s.datasetWork.buildCommandGPUSeconds)
        # TYPE ergometal_gpu_search_commands_completed_total counter
        ergometal_gpu_search_commands_completed_total{\(labels)} \(s.datasetWork.searchCommandsCompleted)
        # TYPE ergometal_gpu_search_command_wall_seconds_total counter
        ergometal_gpu_search_command_wall_seconds_total{\(labels)} \(s.datasetWork.searchCommandWallSeconds)
        # TYPE ergometal_gpu_search_command_gpu_seconds_total counter
        ergometal_gpu_search_command_gpu_seconds_total{\(labels)} \(s.datasetWork.searchCommandGPUSeconds)
        # HELP ergometal_gpu_search_command_wall_busy_seconds_total Union of overlapping search command wall intervals.
        # TYPE ergometal_gpu_search_command_wall_busy_seconds_total counter
        ergometal_gpu_search_command_wall_busy_seconds_total{\(labels)} \(s.datasetWork.searchCommandWallBusySeconds)
        # HELP ergometal_gpu_search_command_gpu_busy_seconds_total Union of overlapping search command GPU intervals.
        # TYPE ergometal_gpu_search_command_gpu_busy_seconds_total counter
        ergometal_gpu_search_command_gpu_busy_seconds_total{\(labels)} \(s.datasetWork.searchCommandGPUBusySeconds)
        # HELP ergometal_gpu_search_command_non_gpu_busy_seconds_total Busy search wall time outside GPU execution.
        # TYPE ergometal_gpu_search_command_non_gpu_busy_seconds_total counter
        ergometal_gpu_search_command_non_gpu_busy_seconds_total{\(labels)} \(max(
            0,
            s.datasetWork.searchCommandWallBusySeconds
                - s.datasetWork.searchCommandGPUBusySeconds))
        # TYPE ergometal_dataset_bytes gauge
        ergometal_dataset_bytes{\(labels)} \(s.datasetBytes)
        # TYPE ergometal_dataset_prefetch_progress gauge
        ergometal_dataset_prefetch_progress{\(labels)} \(s.prefetchProgress)
        # TYPE ergometal_pool_connected gauge
        ergometal_pool_connected{\(labels)} \(s.poolConnected ? 1 : 0)
        # TYPE ergometal_shares_found_total counter
        ergometal_shares_found_total{\(labels)} \(s.shares.found)
        # HELP ergometal_shares_expected_total Expected candidate shares for all searched nonces and their job targets.
        # TYPE ergometal_shares_expected_total counter
        ergometal_shares_expected_total{\(labels)} \(s.shares.expected)
        # TYPE ergometal_shares_submitted_total counter
        ergometal_shares_submitted_total{\(labels)} \(s.shares.submitted)
        # TYPE ergometal_shares_accepted_total counter
        ergometal_shares_accepted_total{\(labels)} \(s.shares.accepted)
        # TYPE ergometal_shares_rejected_total counter
        ergometal_shares_rejected_total{\(labels)} \(s.shares.rejected)
        # TYPE ergometal_shares_stale_total counter
        ergometal_shares_stale_total{\(labels)} \(s.shares.stale)
        # TYPE ergometal_reconnects_total counter
        ergometal_reconnects_total{\(labels)} \(s.reconnects)
        # TYPE ergometal_protocol_errors_total counter
        ergometal_protocol_errors_total{\(labels)} \(s.protocolErrors)
        # HELP ergometal_donation_percent Configured wall-clock donation percentage.
        # TYPE ergometal_donation_percent gauge
        ergometal_donation_percent{\(labels)} \(s.donation.percent)
        # HELP ergometal_donation_active Whether the active pool recipient is the donation address.
        # TYPE ergometal_donation_active gauge
        ergometal_donation_active{\(labels)} \(s.donation.activeRecipient == .donation ? 1 : 0)
        # TYPE ergometal_donation_window_seconds_total counter
        ergometal_donation_window_seconds_total{\(labels)} \(s.donation.windowSeconds)
        # TYPE ergometal_donation_search_seconds_total counter
        ergometal_donation_search_seconds_total{\(labels)} \(s.donation.searchSeconds)
        # TYPE ergometal_donation_nonces_total counter
        ergometal_donation_nonces_total{\(labels)} \(s.donation.nonces)
        # TYPE ergometal_donation_shares_expected_total counter
        ergometal_donation_shares_expected_total{\(labels)} \(s.donation.shares.expected)
        # TYPE ergometal_donation_shares_found_total counter
        ergometal_donation_shares_found_total{\(labels)} \(s.donation.shares.found)
        # TYPE ergometal_donation_shares_submitted_total counter
        ergometal_donation_shares_submitted_total{\(labels)} \(s.donation.shares.submitted)
        # TYPE ergometal_donation_shares_accepted_total counter
        ergometal_donation_shares_accepted_total{\(labels)} \(s.donation.shares.accepted)
        # TYPE ergometal_donation_shares_rejected_total counter
        ergometal_donation_shares_rejected_total{\(labels)} \(s.donation.shares.rejected)
        # TYPE ergometal_donation_shares_stale_total counter
        ergometal_donation_shares_stale_total{\(labels)} \(s.donation.shares.stale)
        # TYPE ergometal_donation_switches_total counter
        ergometal_donation_switches_total{\(labels)} \(s.donation.switches)
        # TYPE ergometal_donation_failures_total counter
        ergometal_donation_failures_total{\(labels)} \(s.donation.failures)
        """
        if let temperature = s.socTemperatureAverageCelsius {
            output += """

            # HELP ergometal_soc_temperature_average_celsius Average available SoC die temperature in degrees Celsius.
            # TYPE ergometal_soc_temperature_average_celsius gauge
            ergometal_soc_temperature_average_celsius{\(labels)} \(temperature)
            """
        }
        if let temperature = s.socTemperatureMaximumCelsius {
            output += """

            # HELP ergometal_soc_temperature_maximum_celsius Maximum available SoC die temperature in degrees Celsius.
            # TYPE ergometal_soc_temperature_maximum_celsius gauge
            ergometal_soc_temperature_maximum_celsius{\(labels)} \(temperature)
            """
        }
        if let temperature = s.socTemperatureSessionPeakCelsius {
            output += """

            # HELP ergometal_soc_temperature_session_peak_celsius Highest observed SoC die temperature in this session.
            # TYPE ergometal_soc_temperature_session_peak_celsius gauge
            ergometal_soc_temperature_session_peak_celsius{\(labels)} \(temperature)
            """
        }
        if let luck = s.shareLuckRatio {
            output += """

            # HELP ergometal_share_luck_ratio Accepted shares divided by statistically expected shares.
            # TYPE ergometal_share_luck_ratio gauge
            ergometal_share_luck_ratio{\(labels)} \(luck)
            """
        }
        return output + "\n"
    }

    /// A uniformly distributed 256-bit hit is below `target` with probability
    /// target / 2^256. Limbs are stored most-significant first.
    private static func shareProbability(for target: UInt256) -> Double {
        let radix = 4_294_967_296.0
        return (0..<8).reversed().reduce(0.0) {
            ($0 + Double(target.words[$1])) / radix
        }
    }

    private static func finishDonationWindow(in state: inout State, at now: Date) {
        guard let startedAt = state.donationWindowStartedAt else { return }
        state.value.donation.windowSeconds += max(0, now.timeIntervalSince(startedAt))
        state.donationWindowStartedAt = nil
    }

    private static func snapshotValue(from state: State, at now: Date) -> MinerSnapshot {
        var value = state.value
        if let startedAt = state.donationWindowStartedAt {
            value.donation.windowSeconds += max(0, now.timeIntervalSince(startedAt))
        }
        return value
    }

    private static var thermalName: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}

public struct MinerEvent: Codable, Sendable {
    public let schemaVersion: Int
    public let timestamp: Date
    public let sessionID: UUID
    public let type: String
    public let fields: [String: String]

    public init(sessionID: UUID, type: String, fields: [String: String] = [:]) {
        self.schemaVersion = 1
        self.timestamp = Date()
        self.sessionID = sessionID
        self.type = type
        self.fields = fields
    }
}

public final class JSONLEventWriter: Sendable {
    private struct State {
        var handle: FileHandle?
        let encoder: JSONEncoder
        var failure: Error?
    }

    private let state: Mutex<State>

    public var failure: Error? {
        state.withLock { $0.failure }
    }

    public init(path: String?) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var handle: FileHandle?
        var failure: Error?
        if let path {
            do {
                let descriptor = Darwin.open(
                    path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC,
                    S_IRUSR | S_IWUSR)
                guard descriptor >= 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            } catch {
                failure = error
                fputs("ergometal event log: \(error.localizedDescription)\n", stderr)
            }
        }
        state = Mutex(State(handle: handle, encoder: encoder, failure: failure))
    }

    public func write(_ event: MinerEvent) {
        state.withLock { state in
            guard state.failure == nil, let handle = state.handle else { return }
            do {
                var data = try state.encoder.encode(event)
                data.append(0x0a)
                try Self.append(data, to: handle)
            } catch {
                state.failure = error
                try? handle.close()
                state.handle = nil
                fputs("ergometal event log: \(error.localizedDescription)\n", stderr)
            }
        }
    }

    private static func append(_ data: Data, to handle: FileHandle) throws {
        // FileHandle may use multiple writes for one record. The file lock
        // keeps those together across independent writers and processes.
        while flock(handle.fileDescriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { flock(handle.fileDescriptor, LOCK_UN) }
        try handle.write(contentsOf: data)
    }

    deinit {
        state.withLock { try? $0.handle?.close() }
    }
}
