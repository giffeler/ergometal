import Foundation
import Testing
@testable import MetalErgoCore

struct ConsensusTests {
    @Test func testBlake2b256Vectors() {
        #expect(Blake2b256.hash([]).hex == "0e5751c026e543b2e8ab2eb06099daa1d1e5df47778f7787faab45cdf12fe3a8")
        #expect(Blake2b256.hash(Array("abc".utf8)).hex == "bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319")
    }

    @Test func testBlake2bBlockBoundariesAgainstPythonHashlib() {
        // Independent BLAKE2b-256 vectors, input byte i = i modulo 256.
        let vectors: [(Int, String)] = [
            (1, "03170a2e7597b7b7e3d84c05391d139a62b157e78786d8c082f29dcf4c111314"),
            (7, "9df14b7248764a869197c35e392d2a6d6fdc5b79d597297920fd3f1491b442d2"),
            (8, "77065d25b622a8251094d869edf6b4e9ba0708a8db1f239cb68e4eeb45851621"),
            (9, "8660231b62ce1d61fc8be93bd6acdb43ff61a7ab4cc9494f0cc803362360b07b"),
            (127, "f2fe67ff342e21b8f45e8f2e0bcd1d9243245d50ee6c78042e9c491388791c72"),
            (128, "c3582f71ebb2be66fa5dd750f80baae97554f3b015663c8be377cfcb2488c1d1"),
            (129, "f7f3c46ba2564ff4c4c162da1f5b605f9f1c4aa6a20652a9f9a337c1a2f5b9c9"),
            (255, "1d0850ee9bca0abc9601e9deabe1418fedec2fb6ac4150bd5302d2430f9be943"),
            (256, "39a7eb9fedc19aabc83425c6755dd90e6f9d0c804964a1f4aaeea3b9fb599835"),
            (257, "45f7f084c30bac7cbae2e1963bc6e6b0d8cb227a12927e97fb941d288fb1f9a3"),
            (8192, "5facd7ce6f94c793e0c9df345cccc272ada6e32ea17be996e512f346eef30652"),
            (8200, "e79a4315d81b3106c2374a46b3f3424c20232d86e99b890edc9d34392722f9f0"),
        ]
        for (count, expected) in vectors {
            let input = (0..<count).map { UInt8(truncatingIfNeeded: $0) }
            #expect(Blake2b256.hash(input).hex == expected, "length \(count)")
        }
    }

    @Test func testUInt256FixedStoragePreservesBytesAndValueSemantics() {
        for count in 0...32 {
            let bytes = (0..<count).map { UInt8($0 + 128) }
            let value = UInt256(bigEndian: bytes)
            #expect(value.bigEndianBytes == Array(repeating: 0, count: 32 - count) + bytes)
            #expect(UInt256(limbs: value.limbs) == value)
            var copy = value
            copy.limbs[7] ^= 1
            #expect(copy != value)
            #expect(value.bigEndianBytes.suffix(count) == bytes[...])
        }
        var overflow = UInt256.max
        overflow.add(UInt256(bigEndian: [1]))
        #expect(overflow == .zero)
        #expect(UInt256(encoded: "115792089237316195423570985008687907853269984665640564039457584007913129639936") == nil)
    }

    @Test func testUInt256CodablePreservesSchemaAndRejectsMalformedWidths() throws {
        let json = Data(#"{"limbs":[0,1,2,3,4,5,6,4294967295]}"#.utf8)
        let value = try JSONDecoder().decode(UInt256.self, from: json)
        #expect(value.limbs == [0, 1, 2, 3, 4, 5, 6, .max])
        #expect(try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: [UInt32]] == ["limbs": value.limbs])
        for count in [0, 7, 9] {
            let malformed = try JSONEncoder().encode(["limbs": Array(repeating: UInt32(0), count: count)])
            #expect(throws: (any Error).self) { try JSONDecoder().decode(UInt256.self, from: malformed) }
        }
    }

    @Test func testCalcNConsensusBoundaries() {
        #expect(AutolykosV2.calcN(height: 614_399) == 67_108_864)
        #expect(AutolykosV2.calcN(height: 614_400) == 70_464_240)
        #expect(AutolykosV2.calcN(height: 665_599) == 70_464_240)
        #expect(AutolykosV2.calcN(height: 665_600) == 73_987_410)
        #expect(AutolykosV2.calcN(version: 1, height: 9_000_000) == 67_108_864)
        #expect(AutolykosV2.calcN(height: 4_198_400) == AutolykosV2.calcN(height: 9_000_000))
    }

    @Test func testIndependentAutolykosFixture() throws {
        let message = try #require([UInt8](hex: "fb4ea208049836e0b879b90da0ab9b2173cd84f5889b85668378081f95e0bbf6"))
        let nonce = try #require([UInt8](hex: "000000000000002a"))
        let hit = try AutolykosV2.hit(message: message, nonce: nonce, height: 614_400, tableSize: 1_024)
        #expect(hit.hex == "2d9b2daa19cba01c595881ed4cc12eb24f3417d4b2e76f062ae1f355464deede")
    }

    @Test func testCPUConsensusRejectsOutOfRangeHeightAndDatasetIndex() {
        #expect(throws: (any Error).self) { try AutolykosV2.datasetElement(index: -1, height: 614_400) }
        #expect(throws: (any Error).self) { try AutolykosV2.datasetElement(index: 0, height: -1) }
        #expect(throws: (any Error).self) {
            try AutolykosV2.hit(
                message: [UInt8](repeating: 0, count: 32),
                nonce: [UInt8](repeating: 0, count: 8),
                height: -1)
        }
    }

    @Test func testOfficialMainnetAutolykosVector() throws {
        let message = try #require([UInt8](
            hex: "548c3e602a8f36f8f2738f5f643b02425038044d98543a51cabaa9785e7e864f"))
        let nonce = try #require([UInt8](hex: "0000000000003105"))
        let hit = try AutolykosV2.hit(message: message, nonce: nonce, height: 614_400)
        #expect(hit.hex == "0002fcb113fe65e5754959872dfdbffea0489bf830beb4961ddc0e9e66a1412a")
    }

    @Test func testDecimalUInt256ParsingAndAddition() throws {
        let decimal = try #require(UInt256(encoded: "115792089237316195423570985008687907853269984665640564039457584007913129639935"))
        #expect(decimal == .max)
        var value = UInt256(bigEndian: [0xff])
        value.add(UInt256(bigEndian: [1]))
        #expect(value.hex.suffix(4) == "0100")
    }

    @Test func testErgoAddressValidationForNetworkAndType() {
        let testPayoutAddress = "9emWVfBsLPbV6dvpugpjsjwKwETT7yBBfCyMefXbZDory7kDUVg"
        #expect(ErgoAddress.isPlausible(testPayoutAddress, network: .mainnet))
        #expect(!ErgoAddress.isPlausible(testPayoutAddress, network: .testnet))
        #expect(!ErgoAddress.isPlausible(testPayoutAddress, network: "devnet"))

        #expect(ErgoAddress.isPlausible(
            "8UApt8czfFVuTgQmMwtsRBZ4nfWquNiSwCWUjMg", network: .mainnet))
        #expect(ErgoAddress.isPlausible(
            "4MQyML64GnzMxZgm", network: .mainnet))
        #expect(ErgoAddress.isPlausible(
            "3WvsT2Gm4EpsM9Pg18PdY6XyhNNMqXDsvJTbbf6ihLvAmSb7u5RN", network: .testnet))

        let corrupted = String(testPayoutAddress.dropLast()) + "h"
        #expect(!ErgoAddress.isPlausible(corrupted, network: .mainnet))
    }

    @Test func testNonceSpaceHandlesUInt64BoundaryWithoutOverflow() throws {
        #expect(NonceSpace.maximumOffset(variableBytes: 0) == 0)
        #expect(NonceSpace.maximumOffset(variableBytes: 6) == 0x0000_ffff_ffff_ffff)
        #expect(NonceSpace.maximumOffset(variableBytes: 8) == .max)
        #expect(NonceSpace.maximumOffset(variableBytes: 9) == nil)

        #expect(NonceSpace.batchSize(offset: 0, maximumOffset: .max, requested: 65_536) == 65_536)
        #expect(NonceSpace.batchSize(offset: .max - 9, maximumOffset: .max, requested: 65_536) == 10)
        #expect(NonceSpace.advance(offset: .max - 9, count: 10, maximumOffset: .max) == nil)
        #expect(NonceSpace.advance(offset: 0, count: 65_536, maximumOffset: .max) == 65_536)
    }

    @Test func testMetalMatchesCPUForFixture() throws {
        let solver = try MetalAutolykosSolver()
        _ = try solver.buildDataset(height: 614_400, tableSize: 1_024)
        let message = try #require([UInt8](hex: "fb4ea208049836e0b879b90da0ab9b2173cd84f5889b85668378081f95e0bbf6"))
        let cpuHit = try AutolykosV2.hit(message: message, nonce: [0,0,0,0,0,0,0,42], height: 614_400, tableSize: 1_024)
        let rejected = try solver.search(message: message, target: cpuHit, baseNonce: 42, nonceCount: 1)
        #expect(rejected.candidates == [], "Metal hit must use strict less-than target semantics")
        var nextLimbs = cpuHit.limbs
        nextLimbs[7] += 1
        let accepted = try solver.search(message: message, target: UInt256(limbs: nextLimbs), baseNonce: 42, nonceCount: 1)
        #expect(accepted.candidates == [42], "Metal and CPU must calculate the same 256-bit hit")
    }

    @Test func testDatasetKernelsMatchCPUElementsExactly() throws {
        let height = 614_401
        let tableSize = 257
        let indices = [0, 1, 2, 7, 31, 63, 127, 128, 255, 256]

        for kernel in DatasetKernel.allCases {
            let solver = try MetalAutolykosSolver(datasetKernel: kernel)
            _ = try solver.buildDataset(height: height, tableSize: tableSize)
            let actual = try solver.datasetElements(at: indices)
            let expected = try indices.map {
                try AutolykosV2.datasetElement(index: $0, height: height)
            }
            #expect(actual == expected, "Dataset kernel \(kernel.rawValue) diverged")
        }
    }

    @Test func testGatherOnlySearchKernelExecutesOnlyWhenSelected() throws {
        let defaultSolver = try MetalAutolykosSolver()
        #expect(defaultSolver.searchKernel == .search)

        let gatherSolver = try MetalAutolykosSolver(searchKernel: .gatherOnly)
        #expect(gatherSolver.searchKernel == .gatherOnly)
        _ = try gatherSolver.buildDataset(height: 614_400, tableSize: 1_024)
        let batch = try gatherSolver.search(
            message: [UInt8](repeating: 0x5a, count: 32),
            target: .zero,
            baseNonce: 0,
            nonceCount: 1_024)
        #expect(batch.candidates == [])
    }

    @Test func testDatasetElementReadbackRejectsInvalidIndices() throws {
        let solver = try MetalAutolykosSolver()
        _ = try solver.buildDataset(height: 614_400, tableSize: 32)
        #expect(try solver.datasetElements(at: []) == [])
        #expect(throws: (any Error).self) { try solver.datasetElements(at: [-1]) }
        #expect(throws: (any Error).self) { try solver.datasetElements(at: [32]) }
    }

    @Test func testMetalMatchesCPUForNontrivialNonceBytePatterns() throws {
        let solver = try MetalAutolykosSolver()
        let height = 614_401
        // A non-power-of-two table exercises both reciprocal-modulo paths.
        let tableSize = 257
        _ = try solver.buildDataset(height: height, tableSize: tableSize)
        let message = try #require([UInt8](
            hex: "00112233445566778899aabbccddeeffffeeddccbbaa99887766554433221100"))

        for nonce in [UInt64(0), 0x0102_0304_0506_0708, UInt64.max] {
            let nonceBytes = stride(from: 56, through: 0, by: -8).map {
                UInt8(truncatingIfNeeded: nonce >> UInt64($0))
            }
            let cpuHit = try AutolykosV2.hit(
                message: message, nonce: nonceBytes, height: height, tableSize: tableSize)
            var next = cpuHit.limbs
            for index in stride(from: 7, through: 0, by: -1) {
                if next[index] == .max {
                    next[index] = 0
                } else {
                    next[index] += 1
                    break
                }
            }

            #expect(try solver.search(
                message: message, target: cpuHit, baseNonce: nonce, nonceCount: 1
            ).candidates == [])
            #expect(try solver.search(
                message: message, target: UInt256(limbs: next),
                baseNonce: nonce, nonceCount: 1
            ).candidates == [nonce])
        }
    }

    @Test func testMetalQueuesTwoSearchesWithIndependentResults() throws {
        let solver = try MetalAutolykosSolver()
        _ = try solver.buildDataset(height: 614_400, tableSize: 2_048)
        let message = [UInt8](repeating: 0xa5, count: 32)

        let first = try solver.enqueueSearch(
            message: message, target: .max, baseNonce: 1_000, nonceCount: 64)
        let second = try solver.enqueueSearch(
            message: message, target: .max, baseNonce: 2_000, nonceCount: 64)

        #expect(first.baseNonce == 1_000)
        #expect(second.baseNonce == 2_000)
        let firstBatch = try first.wait()
        let secondBatch = try second.wait()
        #expect(firstBatch.candidates == Array(1_000..<1_064).map(UInt64.init))
        #expect(secondBatch.candidates == Array(2_000..<2_064).map(UInt64.init))
        #expect(firstBatch.nonceCount == 64)
        #expect(secondBatch.nonceCount == 64)
        #expect(firstBatch.gpuSeconds >= 0)
        #expect(secondBatch.wallSeconds >= 0)
        let metrics = solver.datasetWorkMetrics()
        #expect(metrics.buildCommandsCompleted >= 1)
        #expect(metrics.searchCommandsCompleted == 2)
        #expect(metrics.buildCommandWallSeconds >= metrics.buildCommandGPUSeconds)
        #expect(metrics.searchCommandWallSeconds >= metrics.searchCommandGPUSeconds)
    }

    @Test func testQueuedSearchKeepsUnretainedCommandResourcesAlive() throws {
        var solver: MetalAutolykosSolver? = try MetalAutolykosSolver()
        _ = try solver?.buildDataset(height: 614_400, tableSize: 2_048)
        let submission = try #require(solver).enqueueSearch(
            message: [UInt8](repeating: 0x5a, count: 32),
            target: .zero,
            baseNonce: 7_000,
            nonceCount: 262_144)

        solver = nil
        let batch = try submission.wait()
        #expect(batch.baseNonce == 7_000)
        #expect(batch.nonceCount == 262_144)
        #expect(batch.candidates == [])
        #expect(batch.gpuSeconds >= 0)
    }

    @Test func testMetalRejectsUnsafeInputsAndCandidateOverflow() throws {
        let solver = try MetalAutolykosSolver()
        #expect(throws: (any Error).self) { try solver.buildDataset(height: -1, tableSize: 1_024) }
        let initialBuild = try solver.buildDataset(height: 614_400, tableSize: 1_024)
        let reusedBuild = try solver.buildDataset(height: 614_400, tableSize: 1_024)
        #expect(reusedBuild.seconds == initialBuild.seconds)
        #expect(reusedBuild.source == .cached)
        #expect(solver.datasetWorkMetrics().coldBuildsCompleted == 1)
        #expect(throws: (any Error).self) { try MetalAutolykosSolver(synchronousBuildChunkElements: 0) }
        #expect(throws: (any Error).self) { try MetalAutolykosSolver(prefetchBuildChunkElements: 0) }
        #expect(throws: (any Error).self) { try MetalAutolykosSolver(datasetThreadgroupSize: 0) }
        let message = [UInt8](repeating: 0, count: 32)
        #expect(throws: (any Error).self) {
            try solver.search(
                message: message, target: .max, baseNonce: 0, nonceCount: 0)
        }
        #expect(throws: (any Error).self) {
            try solver.search(
                message: message, target: .max, baseNonce: 0, nonceCount: 1, threadgroupSize: 0)
        }
        #expect(throws: (any Error).self) {
            try solver.search(
                message: message, target: .max, baseNonce: .max, nonceCount: 2)
        }
        #expect(throws: (any Error).self) {
            try solver.search(
                message: message, target: .max, baseNonce: 0, nonceCount: 257)
        }
    }

    @Test func testDatasetBuildPipelinesChunksAndPreservesMetrics() throws {
        let solver = try MetalAutolykosSolver(
            synchronousBuildChunkElements: 64,
            prefetchBuildChunkElements: 64)
        let tableSize = 257
        let cold = try solver.buildDataset(height: 614_400, tableSize: tableSize)
        let coldMetrics = solver.datasetWorkMetrics()

        #expect(coldMetrics.buildCommandsCompleted == 5)
        #expect(abs(coldMetrics.coldBuildGPUSeconds - cold.gpuSeconds) <= 1e-9)
        #expect(coldMetrics.buildCommandWallSeconds >= coldMetrics.buildCommandGPUSeconds)
        #expect(coldMetrics.buildCommandWallSeconds <= cold.seconds)
        let indices = [0, 63, 64, 127, 128, 255, 256]
        #expect(try solver.datasetElements(at: indices) == (try indices.map { try AutolykosV2.datasetElement(index: $0, height: 614_400) }))

        #expect(try solver.prefetchDataset(height: 614_401, tableSize: tableSize))
        let prefetched = try solver.buildDataset(height: 614_401, tableSize: tableSize)
        let metrics = solver.datasetWorkMetrics()
        #expect(prefetched.source == .prefetched)
        #expect(metrics.buildCommandsCompleted == 10)
        #expect(metrics.coldBuildsCompleted == 1)
        #expect(metrics.prefetchBuildsCompleted == 1)
        #expect(abs(metrics.prefetchBuildGPUSeconds - prefetched.gpuSeconds) <= 1e-9)
        #expect(metrics.buildCommandWallSeconds <= cold.seconds + prefetched.seconds)
    }

    @Test func testPipelinedBuildCancellationDrainsSubmittedCommands() throws {
        let solver = try MetalAutolykosSolver(synchronousBuildChunkElements: 32_768)
        var continuationChecks = 0

        #expect {
            try solver.buildDataset(
                height: 614_400,
                tableSize: 262_144,
                shouldContinue: {
                    continuationChecks += 1
                    return continuationChecks <= 2
                }
            )
        } throws: { error in
            if case MetalSolverError.cancelled = error { true } else { false }
        }

        let metrics = solver.datasetWorkMetrics()
        #expect(continuationChecks == 3)
        #expect(metrics.buildCommandsCompleted == 2)
        #expect(metrics.coldBuildsCancelled == 1)
        #expect(abs(metrics.coldBuildGPUSeconds - metrics.buildCommandGPUSeconds) <= 1e-9)
    }

    @Test func testPipelinedPrefetchCancellationDrainsSubmittedCommands() throws {
        let solver = try MetalAutolykosSolver(prefetchBuildChunkElements: 32_768)
        #expect(try solver.prefetchDataset(height: 614_400, tableSize: 2_097_152))

        let deadline = Date(timeIntervalSinceNow: 2)
        while solver.prefetchStatus()?.completedElements == 0, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.001)
        }
        #expect(solver.prefetchStatus()?.completedElements ?? 0 > 0)
        solver.cancelPrefetch(waitUntilFinished: true)

        let metrics = solver.datasetWorkMetrics()
        #expect(metrics.prefetchBuildsCancelled == 1)
        #expect(metrics.prefetchBuildsCompleted == 0)
        #expect(metrics.buildCommandsCompleted > 0)
        #expect(abs(metrics.prefetchWastedGPUSeconds - metrics.buildCommandGPUSeconds) <= 1e-9)
    }

    @Test func testMetalPrefetchPromotesNextHeightAndCanCancelBuild() throws {
        let solver = try MetalAutolykosSolver()
        _ = try solver.buildDataset(height: 614_400, tableSize: 1_024)
        #expect(try solver.prefetchDataset(height: 614_401, tableSize: 1_024))
        let prefetched = try solver.buildDataset(height: 614_401, tableSize: 1_024)
        #expect(prefetched.source == .prefetched)
        #expect(prefetched.height == 614_401)
        #expect(prefetched.gpuSeconds >= 0)
        #expect(solver.prefetchStatus() == nil)
        let metrics = solver.datasetWorkMetrics()
        #expect(metrics.coldBuildsCompleted == 1)
        #expect(metrics.prefetchBuildsStarted == 1)
        #expect(metrics.prefetchBuildsCompleted == 1)
        #expect(metrics.prefetchBuildsDiscarded == 0)

        let message = try #require([UInt8](
            hex: "fb4ea208049836e0b879b90da0ab9b2173cd84f5889b85668378081f95e0bbf6"))
        let nonce = [UInt8](repeating: 0, count: 7) + [42]
        let cpuHit = try AutolykosV2.hit(
            message: message, nonce: nonce, height: 614_401, tableSize: 1_024)
        var targetLimbs = cpuHit.limbs
        targetLimbs[7] += 1
        let search = try solver.search(
            message: message, target: UInt256(limbs: targetLimbs),
            baseNonce: 42, nonceCount: 1)
        #expect(search.candidates == [42])

        #expect {
            try solver.buildDataset(
                height: 614_402, tableSize: 1_024, shouldContinue: { false })
        } throws: { error in
            if case MetalSolverError.cancelled = error { true } else { false }
        }
    }

    @Test func testMetalPrefetchAndSearchBothMakeProgress() throws {
        let solver = try MetalAutolykosSolver(datasetScheduling: .serialized)
        let tableSize = 262_144
        _ = try solver.buildDataset(height: 614_400, tableSize: tableSize)
        #expect(try solver.prefetchDataset(height: 614_401, tableSize: tableSize))

        let deadline = Date(timeIntervalSinceNow: 5)
        var searches = 0
        while solver.prefetchStatus()?.finished == false, Date() < deadline {
            _ = try solver.search(
                message: [UInt8](repeating: 0, count: 32),
                target: .zero,
                baseNonce: UInt64(searches),
                nonceCount: 1)
            searches += 1
        }

        let status = try #require(solver.prefetchStatus())
        #expect(status.finished)
        #expect(status.errorDescription == nil)
        #expect(searches > 0)
        #expect(try solver.buildDataset(height: 614_401, tableSize: tableSize).source == .prefetched)
    }

    @Test func testOverlappedDatasetSchedulingPreservesConsensusAndProgress() throws {
        let solver = try MetalAutolykosSolver(
            prefetchBuildChunkElements: 16_384,
            datasetKernel: .u32Pair,
            datasetScheduling: .overlap)
        let tableSize = 131_072
        _ = try solver.buildDataset(height: 614_400, tableSize: tableSize)
        #expect(try solver.prefetchDataset(height: 614_401, tableSize: tableSize))

        let message = [UInt8](repeating: 0x5a, count: 32)
        var nonces = 0
        let deadline = Date(timeIntervalSinceNow: 5)
        while solver.prefetchStatus()?.finished == false, Date() < deadline {
            _ = try solver.search(
                message: message, target: .zero,
                baseNonce: UInt64(nonces), nonceCount: 64)
            nonces += 64
        }

        #expect(nonces > 0)
        #expect(try #require(solver.prefetchStatus()).finished)
        #expect(try solver.buildDataset(height: 614_401, tableSize: tableSize).source == .prefetched)
        let indices = [0, 1, 65_535, 131_071]
        #expect(try solver.datasetElements(at: indices) == (try indices.map { try AutolykosV2.datasetElement(index: $0, height: 614_401) }))
    }
}

struct DatasetCapacityTests {
    private func device(_ budget: UInt64, buffer: UInt64 = .max) -> MetalDeviceInfo {
        MetalDeviceInfo(name: "Synthetic", registryID: 0, recommendedWorkingSetBytes: budget,
                        maxBufferBytes: buffer, unifiedMemory: true,
                        searchPipelineMaxThreads: nil, buildPipelineMaxThreads: nil)
    }

    @Test func referencePairUsesTenPercentHeadroom() throws {
        let exact: UInt64 = 15_236_693_472
        try device(exact).validateDatasetCapacity(height: 1_841_500, prebuild: true)
        try device(exact - 1).validateDatasetCapacity(height: 1_841_500, prebuild: false)
        #expect(throws: MetalSolverError.self) {
            try device(exact - 1).validateDatasetCapacity(height: 1_841_500, prebuild: true)
        }
    }

    @Test func largerNextHeightCanExceedIndividualBufferLimit() throws {
        let gpu = device(.max, buffer: 1 << 31)
        try gpu.validateDatasetCapacity(height: 614_398, prebuild: true)
        try gpu.validateDatasetCapacity(height: 614_399, prebuild: false)
        #expect(throws: MetalSolverError.self) {
            try gpu.validateDatasetCapacity(height: 614_399, prebuild: true)
        }
    }

    @Test func smallOverrideUsesBothBuffersAndMinimumReserve() throws {
        let budget: UInt64 = (512 << 20) + 2 * 1_024 * 32
        try device(budget).validateDatasetCapacity(height: 614_399, tableSize: 1_024, prebuild: true)
        #expect(throws: MetalSolverError.self) {
            try device(budget - 1).validateDatasetCapacity(height: 614_399, tableSize: 1_024, prebuild: true)
        }
    }

    @Test func invalidHeightAndOverrideFailWithoutAllocating() throws {
        let gpu = device(.max)
        try gpu.validateDatasetCapacity(height: Int(UInt32.max), prebuild: false)
        #expect(throws: MetalSolverError.self) {
            try gpu.validateDatasetCapacity(height: Int(UInt32.max), prebuild: true)
        }
        #expect(throws: AutolykosError.self) {
            try gpu.validateDatasetCapacity(height: 1, tableSize: 0, prebuild: false)
        }
    }
}
