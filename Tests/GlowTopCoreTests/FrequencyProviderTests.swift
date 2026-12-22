import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §5.9.1's weighted mean and device-tree decode. Pure and static, tested from
    /// fixture arrays and hand-built byte fixtures with no hardware.
    final class FrequencyProviderTests {
        @Test
        func testWeightedMeanOfKnownResidencies() throws {
            // 10 ticks @ 1000 MHz, 30 ticks @ 2000 MHz -> (10*1000 + 30*2000) / 40 = 1750
            let mean = try #require(FrequencyProvider.weightedMean(residencies: [10, 30], frequenciesMHz: [1_000, 2_000]))
            #expect(abs((mean) - (1_750)) <= (0.0001))
        }

        @Test
        func testZeroTotalResidencyReturnsNil() throws {
            #expect(FrequencyProvider.weightedMean(residencies: [0, 0], frequenciesMHz: [1_000, 2_000]) == nil)
        }

        @Test
        func testNegativeResidencyDeltaReturnsNil() throws {
            #expect(FrequencyProvider.weightedMean(residencies: [-1, 30], frequenciesMHz: [1_000, 2_000]) == nil)
        }

        /// Two records: 600 MHz @ 700 mV, then a zero-frequency terminator dropped from the
        /// result. The field is **kHz**, confirmed live against this Mac's own
        /// `voltage-states5-sram` (raw `4512000` is the M4 Pro's known 4.512 GHz ceiling only at
        /// kHz scale, not Hz) -- see the deviation note on `decodeVoltageStates`.
        @Test
        func testDecodeVoltageStatesFromFixtureBytes() throws {
            var data = Data()
            data.append(contentsOf: withUnsafeBytes(of: UInt32(600_000).littleEndian) { Array($0) })
            data.append(contentsOf: withUnsafeBytes(of: UInt32(700).littleEndian) { Array($0) })
            data.append(contentsOf: withUnsafeBytes(of: UInt32(0).littleEndian) { Array($0) })
            data.append(contentsOf: withUnsafeBytes(of: UInt32(0).littleEndian) { Array($0) })

            let table = try #require(FrequencyProvider.decodeVoltageStates(data))
            #expect(table == [600])
        }

        /// The unit is checked: a table whose top value could only be Hz is read as Hz. Every
        /// measured table is kHz and stays so.
        @Test
        func testATableThatCanOnlyBeHertzIsReadAsHertz() throws {
            func table(_ values: [UInt32]) -> Data {
                var data = Data()
                for value in values {
                    data.append(contentsOf: withUnsafeBytes(of: value.littleEndian) { Array($0) })
                    data.append(contentsOf: withUnsafeBytes(of: UInt32(700).littleEndian) { Array($0) })
                }
                return data
            }
            #expect(FrequencyProvider.decodeVoltageStates(table([600_000_000, 3_204_000_000])) == [600, 3204])
            #expect(FrequencyProvider.decodeVoltageStates(table([1_260_000, 4_512_000])) == [1260, 4512])
            #expect(FrequencyProvider.decodeVoltageStates(table([1_260_000, 4_608_000])) == [1260, 4608])
            // The unit is one decision per table, never per entry.
            #expect(FrequencyProvider.decodeVoltageStates(table([99_999_999])) == [99_999.999])
        }

        @Test
        func testOddLengthTableIsRejected() throws {
            #expect(FrequencyProvider.decodeVoltageStates(Data([1, 2, 3])) == nil)
            #expect(FrequencyProvider.decodeVoltageStates(Data()) == nil)
        }

        @Test
        func testFractionClampsToOne() throws {
            #expect(min(1, max(0, 5_000.0 / 4_000.0)) == 1)
        }

        /// §5.9's naming rule never matches the E-cluster, on this Mac or any other.
        @Test
        func testEClusterIsNeverSelectedAsPCluster() throws {
            #expect(!(FrequencyProvider.isPClusterChannel(name: "ECPU")))
            #expect(!(FrequencyProvider.isPClusterChannel(name: "ECPM")))
            #expect(FrequencyProvider.isPClusterChannel(name: "PCPU"))
            #expect(FrequencyProvider.isPClusterChannel(name: "PCPU1"))
        }

        /// This Mac's own `PCPM`/`PCPM1`/`*_IDLE` channels also begin with `P` but are not
        /// `PCPU`-prefixed -- the deviation this provider's selection rule exists to avoid
        /// triple-counting.
        @Test
        func testPClusterVariantChannelsAreExcluded() throws {
            #expect(!(FrequencyProvider.isPClusterChannel(name: "PCPM")))
            #expect(!(FrequencyProvider.isPClusterChannel(name: "PCPM_IDLE")))
        }

        @Test
        func testActiveStatesDropsDownAndIdle() throws {
            let states: [(name: String, residency: UInt64)] = [("DOWN", 5), ("IDLE", 7), ("V0P18", 3)]
            #expect(FrequencyProvider.activeStates(states).map(\.name) == ["V0P18"])
        }

        // MARK: - §14.1's per-cluster output (phase-11)

        private func stateChannel(_ name: String, _ states: [(String, UInt64)]) -> IOReportChannel {
            IOReportChannel(group: "CPU Stats", subGroup: "CPU Complex Performance States",
                            name: name, unit: "24Mticks", states: states, value: 0)
        }

        @Test
        func testClusterRuleAcceptsTheThreeClusterChannelsAndRejectsCPMAndCores() throws {
            for name in ["ECPU", "PCPU", "PCPU1"] {
                #expect(FrequencyProvider.isClusterChannel(name: name), Comment(rawValue: name))
            }
            for name in ["ECPM", "ECPM_IDLE", "PCPM", "PCPM_IDLE", "PCPM1", "PCPM1_IDLE", "PCPU140", "ECPU000"] {
                #expect(!(FrequencyProvider.isClusterChannel(name: name)), Comment(rawValue: name))
            }
        }

        @Test
        func testClusterLabelsMatchTheSpecTable() throws {
            #expect(FrequencyProvider.clusterLabel(for: "PCPU") == "P0")
            #expect(FrequencyProvider.clusterLabel(for: "PCPU1") == "P1")
            #expect(FrequencyProvider.clusterLabel(for: "ECPU") == "E")
        }

        /// The fourteen `CPU Core Performance States` names from the 2026-09-03 dump.
        @Test
        func testCoreCountsFromTheDumpsOwnChannelNames() throws {
            let names = [
                "ECPU000", "ECPU010", "ECPU020", "ECPU030",
                "PCPU000", "PCPU010", "PCPU020", "PCPU030", "PCPU040",
                "PCPU100", "PCPU110", "PCPU120", "PCPU130", "PCPU140",
            ]
            #expect(FrequencyProvider.coreCounts(from: names) == ["ECPU": 4, "PCPU": 5, "PCPU1": 5])
        }

        @Test
        func testTableKeysSplitByClusterKind() throws {
            #expect(FrequencyProvider.tableKeys(forCluster: "ECPU") == ["voltage-states1-sram", "voltage-states1"])
            #expect(FrequencyProvider.tableKeys(forCluster: "PCPU1") == ["voltage-states5-sram", "voltage-states5"])
        }

        @Test
        func testColumnOrderIsP0P1ERegardlessOfEnumerationOrder() throws {
            let channels = [
                stateChannel("ECPU", [("DOWN", 1), ("V0", 1)]),
                stateChannel("PCPU1", [("DOWN", 1), ("V0", 1)]),
                stateChannel("PCPU", [("DOWN", 1), ("V0", 1)]),
            ]
            let clusters = FrequencyProvider.buildClusters(channels: channels, coreCounts: [:]) { _ in [1_000] }
            #expect(clusters.map(\.label) == ["P0", "P1", "E"])
        }

        // MARK: - The second reference machine (recon of 2026-12-22, Mac17,14)

        /// `voltage-states5-sram`, `voltage-states22-sram` and `voltage-states23-sram` as
        /// that machine's device tree holds them, and two tables that must never be taken
        /// for a cluster's: `voltage-states22` (the same states written as 65,536,000 over
        /// the frequency in MHz) and `voltage-states16-sram` (Hz, topping out at 1620 MHz).
        private enum Studio {
            static let superHex = "60f51300f802000020b818001103000060361e003403000020f9220057030000205e27007503000000f22b0098030000e0853000b6030000405e3400d403000000aa3700f203000020693a000604000080ca3c001a040000409f3e002904000060e73f0033040000e0a2400033040000605e41003304000020bc410033040000e019420033040000e09043003304000000d94400600400000050460060040000"
            static let performanceHex = "00821400fd020000e01519001b03000040651e003e030000002823005c030000607728007a030000203a2d009d03000040703100bb03000080773500d403000080653800e8030000a0243b00fc030000e0b43d001004000080b83f001f040000605e41002e04000020bc41002e04000060d542002e040000"
            static let reciprocalHex = "79be00005d020000b79b000080020000838000009e0200001c6f0000b702000087600000df0200005e56000002030000034f00001b0300000f49000043030000434500007a0300000c4200008e0300004d3f0000cf0300004d3d0000e8030000c13b0000fc0300006c3b0000fc030000723a0000fc030000"
            static let graphicsHex = "0000000007030000807825140703000080c5f71c070300000097e8250703000000ff712f0703000000ceed340703000000afe33a0703000000879c401603000080e373463403000080bb2c4c610300008093e55189030000806b9e57b1030000805e0e5e01040000003d8f6024040000"

            static let superMHz: [Double] = [1308, 1620, 1980, 2292, 2580, 2880, 3180, 3432, 3648, 3828, 3984, 4104, 4188, 4236,
                                             4284, 4308, 4332, 4428, 4512, 4608]
            static let performanceMHz: [Double] = [1344, 1644, 1992, 2304, 2652, 2964, 3240, 3504, 3696, 3876, 4044, 4176,
                                                   4284, 4308, 4380]

            static func data(_ hex: String) -> Data {
                var bytes: [UInt8] = []
                var index = hex.startIndex
                while index < hex.endIndex {
                    let next = hex.index(index, offsetBy: 2)
                    bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
                    index = next
                }
                return Data(bytes)
            }

            /// The key to table lookup the provider is handed, over that machine's keys.
            static func table(_ key: String) -> [Double]? {
                switch key {
                case "voltage-states5-sram": return FrequencyProvider.decodeVoltageStates(data(superHex))
                case "voltage-states22-sram", "voltage-states23-sram":
                    return FrequencyProvider.decodeVoltageStates(data(performanceHex))
                case "voltage-states9-sram", "voltage-states14-sram", "voltage-states15-sram", "voltage-states16-sram":
                    return FrequencyProvider.decodeVoltageStates(data(graphicsHex))
                case "voltage-states5", "voltage-states22", "voltage-states23":
                    return FrequencyProvider.decodeVoltageStates(data(reciprocalHex))
                default: return nil
                }
            }

            /// Six `M` cores in cluster 0, six in cluster 1, six `P` cores in cluster 2.
            static let deviceTree: [HardwareTopology.DeviceTreeCPU] = (0..<18).map {
                HardwareTopology.DeviceTreeCPU(logicalCPU: $0, clusterType: $0 < 12 ? "M" : "P", clusterID: $0 / 6)
            }
        }

        /// `count` active states after the two idle ones, every state with one tick.
        private func cluster(_ name: String, activeStates count: Int) -> IOReportChannel {
            var states: [(String, UInt64)] = [("DOWN", 1), ("IDLE", 1)]
            for index in 0..<count { states.append(("V\(index)P\(count - 1 - index)", 1)) }
            return stateChannel(name, states)
        }

        @Test
        func testTheStudiosOwnTablesDecodeToItsPublishedCeilings() throws {
            #expect(FrequencyProvider.decodeVoltageStates(Studio.data(Studio.superHex)) == Studio.superMHz)
            #expect(FrequencyProvider.decodeVoltageStates(Studio.data(Studio.performanceHex)) == Studio.performanceMHz)
            #expect(Studio.superMHz.last == 4608)
            #expect(Studio.performanceMHz.last == 4380)
        }

        @Test
        func testOnlyARisingTableWithACoresCeilingIsACandidate() throws {
            #expect(FrequencyProvider.isPlausibleClusterTable(Studio.superMHz))
            #expect(FrequencyProvider.isPlausibleClusterTable(Studio.performanceMHz))
            // The reciprocal encoding falls and never reaches 2 GHz; the graphics table stops at 1620 MHz.
            let reciprocal = try #require(Studio.table("voltage-states22"))
            let graphics = try #require(Studio.table("voltage-states16-sram"))
            #expect(reciprocal.count == 15)
            #expect(graphics.last == 1620)
            #expect(!FrequencyProvider.isPlausibleClusterTable(reciprocal))
            #expect(!FrequencyProvider.isPlausibleClusterTable(graphics))
            #expect(!FrequencyProvider.isPlausibleClusterTable([]))
            #expect(!FrequencyProvider.isPlausibleClusterTable([1_000, 3_000, 3_000]), "not strictly rising")
            #expect(!FrequencyProvider.isPlausibleClusterTable([100, 3_000]), "starts below any core's floor")
        }

        @Test
        func testClusterRuleAcceptsTheStudiosChannelsAndNothingElseInItsSubgroup() throws {
            for name in ["MCPU0", "MCPU1", "PCPU"] {
                #expect(FrequencyProvider.isClusterChannel(name: name), Comment(rawValue: name))
            }
            for name in ["MCPM0", "MCPM0_IDLE", "MCPM1", "MCPM1_IDLE", "PCPM", "PCPM_IDLE", "MCPU00", "MCPU15",
                         "CPU", "0CPU", "MCPUX", "MCPU0 ", " v2", "PCPM v2", ""] {
                #expect(!FrequencyProvider.isClusterChannel(name: name), Comment(rawValue: name))
            }
            // A letter that names no tier keeps the channel's own name and has no pinned table.
            #expect(FrequencyProvider.clusterLabel(for: "MCPU0") == "MCPU0")
            #expect(FrequencyProvider.clusterLabel(for: "MCPU1") == "MCPU1")
            #expect(FrequencyProvider.tableKeys(forCluster: "MCPU0").isEmpty)
        }

        @Test
        func testCoreCountsComeFromTheDeviceTreeWhenThePerCoreNamesGiveNone() throws {
            let names = ["MCPU0", "MCPU1", "PCPU"]
            let expected = ["MCPU0": 6, "MCPU1": 6, "PCPU": 6]
            #expect(FrequencyProvider.coreCounts(clusterNames: names, deviceTree: Studio.deviceTree) == expected)

            // That machine's per-core names are not the three-digit form, so they give nothing.
            let perCore = ["MCPU00", "MCPU05", "MCPU10", "MCPU15", "PCPU0", "PCPU5"]
            #expect(FrequencyProvider.coreCounts(from: perCore).isEmpty)
            #expect(FrequencyProvider.settledCoreCounts(clusterNames: names, fromCoreChannels: [:],
                                                        deviceTree: Studio.deviceTree) == expected)

            // A partial answer is no answer: a channel missing, a letter the tree does not
            // have, a cluster index past the tree's, or no tree at all.
            #expect(FrequencyProvider.coreCounts(clusterNames: ["MCPU0", "PCPU"], deviceTree: Studio.deviceTree) == nil)
            #expect(FrequencyProvider.coreCounts(clusterNames: ["ECPU", "PCPU"], deviceTree: Studio.deviceTree) == nil)
            #expect(FrequencyProvider.coreCounts(clusterNames: names + ["MCPU2"], deviceTree: Studio.deviceTree) == nil)
            #expect(FrequencyProvider.coreCounts(clusterNames: names, deviceTree: []) == nil)
            #expect(FrequencyProvider.settledCoreCounts(clusterNames: names, fromCoreChannels: [:], deviceTree: []).isEmpty)
        }

        /// The first reference machine is answered by its per-core names, as it always was,
        /// and the device tree is not consulted even when it would say something else.
        @Test
        func testThePerCoreNamesStillAnswerFirst() throws {
            let fromNames = ["ECPU": 4, "PCPU": 5, "PCPU1": 5]
            let settled = FrequencyProvider.settledCoreCounts(
                clusterNames: ["ECPU", "PCPU", "PCPU1"], fromCoreChannels: fromNames, deviceTree: Studio.deviceTree)
            #expect(settled == fromNames)
        }

        @Test
        func testTheScanFindsThePerformanceClustersTablesAndLeavesTheSuperClustersAlone() throws {
            let channels = [cluster("PCPU", activeStates: 20), cluster("MCPU0", activeStates: 15),
                            cluster("MCPU1", activeStates: 15)]
            let found = FrequencyProvider.scanAssignment(
                channels: channels, candidateKeys: FrequencyProvider.scanKeys, tableFor: Studio.table)
            #expect(found == ["MCPU0": "voltage-states22-sram", "MCPU1": "voltage-states23-sram"])

            let clusters = FrequencyProvider.buildClusters(
                channels: channels, coreCounts: ["MCPU0": 6, "MCPU1": 6, "PCPU": 6], scanned: found, tableFor: Studio.table)
            let columns = FrequencyProvider.relabelled(clusters, topology: topology([("Super", 6), ("Performance", 12)]))

            #expect(columns.map(\.name) == ["PCPU", "MCPU0", "MCPU1"])
            #expect(columns.map(\.label) == ["S", "P0", "P1"])
            #expect(columns.map(\.coreCount) == [6, 6, 6])
            #expect(columns.map(\.maxMegahertz) == [4608, 4380, 4380])
            #expect(columns.map(\.tableSource) == ["device-tree:voltage-states5-sram", "device-tree:voltage-states22-sram",
                                                   "device-tree:voltage-states23-sram"])
            #expect(columns.allSatisfy { $0.missingTableKey == nil })
            // Every active state with one tick: the mean is the table's plain average.
            let superMean = Studio.superMHz.reduce(0, +) / 20
            let performanceMean = Studio.performanceMHz.reduce(0, +) / 15
            #expect(abs((try #require(columns[0].averageMegahertz)) - superMean) <= 1e-9)
            #expect(abs((try #require(columns[1].averageMegahertz)) - performanceMean) <= 1e-9)
        }

        /// A cluster is left without a table rather than given a guess.
        @Test
        func testTheScanAnswersNothingWhenItCannotTell() throws {
            // The state count matches no table on the machine.
            let odd = [cluster("PCPU", activeStates: 20), cluster("MCPU0", activeStates: 14), cluster("MCPU1", activeStates: 14)]
            #expect(FrequencyProvider.scanAssignment(channels: odd, candidateKeys: FrequencyProvider.scanKeys,
                                                     tableFor: Studio.table).isEmpty)
            let unpaired = FrequencyProvider.buildClusters(channels: odd, coreCounts: [:], tableFor: Studio.table)
            let mcpu0 = try #require(unpaired.first { $0.name == "MCPU0" })
            #expect(mcpu0.tableSource == nil)
            #expect(mcpu0.averageMegahertz == nil)
            #expect(mcpu0.states.count == 16)

            // Two letters asking for the same count: neither is answered.
            let rivals = [cluster("MCPU0", activeStates: 15), cluster("XCPU0", activeStates: 15)]
            #expect(FrequencyProvider.scanAssignment(channels: rivals, candidateKeys: FrequencyProvider.scanKeys,
                                                     tableFor: Studio.table).isEmpty)

            // One letter's clusters disagreeing on their count: not answered.
            let mixed = [cluster("MCPU0", activeStates: 15), cluster("MCPU1", activeStates: 20)]
            #expect(FrequencyProvider.scanAssignment(channels: mixed, candidateKeys: FrequencyProvider.scanKeys,
                                                     tableFor: Studio.table).isEmpty)

            // Three different candidate tables for two clusters: ambiguous.
            let three: (String) -> [Double]? = { key in
                switch key {
                case "voltage-states1-sram": return [1_000, 2_500]
                case "voltage-states2-sram": return [1_100, 2_600]
                case "voltage-states3-sram": return [1_200, 2_700]
                default: return nil
                }
            }
            let two = [cluster("MCPU0", activeStates: 2), cluster("MCPU1", activeStates: 2)]
            #expect(FrequencyProvider.scanAssignment(channels: two, candidateKeys: FrequencyProvider.scanKeys,
                                                     tableFor: three).isEmpty)
        }

        /// One table shared by every cluster of a letter, however many keys repeat it.
        @Test
        func testClustersThatShareOneTableAllGetIt() throws {
            let same: (String) -> [Double]? = { key in
                ["voltage-states7-sram", "voltage-states8-sram", "voltage-states9-sram"].contains(key) ? [1_000, 2_500] : nil
            }
            let two = [cluster("MCPU1", activeStates: 2), cluster("MCPU0", activeStates: 2)]
            let found = FrequencyProvider.scanAssignment(channels: two, candidateKeys: FrequencyProvider.scanKeys, tableFor: same)
            #expect(found == ["MCPU0": "voltage-states7-sram", "MCPU1": "voltage-states7-sram"])
        }

        /// The first reference machine has a pinned key for every cluster: nothing is scanned.
        @Test
        func testNoScanWhereEveryClusterHasAPinnedTable() throws {
            var asked: [String] = []
            let lookup: (String) -> [Double]? = { key in
                asked.append(key)
                switch key {
                case "voltage-states5-sram": return [1_000, 2_000, 3_000]
                case "voltage-states1-sram": return [900, 2_100]
                default: return nil
                }
            }
            let channels = [cluster("PCPU", activeStates: 3), cluster("PCPU1", activeStates: 3), cluster("ECPU", activeStates: 2)]
            #expect(FrequencyProvider.scanAssignment(channels: channels, candidateKeys: FrequencyProvider.scanKeys,
                                                     tableFor: lookup).isEmpty)
            #expect(Set(asked) == ["voltage-states5-sram", "voltage-states1-sram"])
        }

        // MARK: - §5.1.4 applied to the columns (§13.5 item 15)

        private func built(_ name: String, cores: Int) -> ClusterFrequency {
            ClusterFrequency(name: name, label: FrequencyProvider.clusterLabel(for: name), coreCount: cores,
                             states: [], averageMegahertz: 1_000, maxMegahertz: 2_000,
                             tableSource: "device-tree:fixture", missingTableKey: nil)
        }

        private func topology(_ levels: [(String, Int)]) -> HardwareTopology {
            HardwareTopology.make(
                logicalCores: levels.reduce(0) { $0 + $1.1 },
                levels: levels.map { HardwareTopology.Level(name: $0.0, logicalCores: $0.1, coresPerCluster: nil) },
                deviceTree: []
            )
        }

        @Test
        func testClassicClustersKeepTheirLabelsAndOrder() throws {
            let clusters = [built("PCPU", cores: 5), built("PCPU1", cores: 5), built("ECPU", cores: 4)]
            let result = FrequencyProvider.relabelled(clusters, topology: topology([("Performance", 10), ("Efficiency", 4)]))
            #expect(result == clusters)
            #expect(result.map(\.label) == ["P0", "P1", "E"])
        }

        /// A chip with no efficiency tier whose channels keep the kernel's `E`/`P` letters:
        /// the twelve cores behind `ECPU`/`ECPU1` are the performance tier, the six behind
        /// `PCPU` are the super tier, and the fastest tier's column comes first.
        @Test
        func testChannelsAreRelabelledByTierWhenTheLettersAreNotTierNames() throws {
            let clusters = [built("PCPU", cores: 6), built("ECPU", cores: 6), built("ECPU1", cores: 6)]
            let result = FrequencyProvider.relabelled(clusters, topology: topology([("Super", 6), ("Performance", 12)]))

            #expect(result.map(\.name) == ["PCPU", "ECPU", "ECPU1"])
            #expect(result.map(\.label) == ["S", "P0", "P1"])
            #expect(!result.contains { $0.label.hasPrefix("E") })
            // Nothing but the label changes.
            #expect(result.map(\.coreCount) == [6, 6, 6])
            #expect(result.map(\.tableSource) == clusters.map(\.tableSource))
            #expect(result.map(\.averageMegahertz) == clusters.map(\.averageMegahertz))
        }

        @Test
        func testEnumerationOrderDoesNotDecideTheColumnOrder() throws {
            let clusters = [built("ECPU1", cores: 6), built("ECPU", cores: 6), built("PCPU", cores: 6)]
            let result = FrequencyProvider.relabelled(clusters, topology: topology([("Super", 6), ("Performance", 12)]))
            #expect(result.map(\.name) == ["PCPU", "ECPU", "ECPU1"])
            #expect(result.map(\.label) == ["S", "P0", "P1"])
        }

        /// A guess is never shown as a label. Channels that cannot be paired with the tiers
        /// keep §14.1's labels where the channel letters are the tier letters, and show the
        /// channel's own name anywhere else: unknown core counts, a total that does not
        /// match, or a tier count that does not match.
        @Test
        func testChannelsThatCannotBePairedNeverClaimATier() throws {
            let superAndPerformance = topology([("Super", 6), ("Performance", 12)])

            let unknownCounts = [built("PCPU", cores: 0), built("ECPU", cores: 0)]
            let unknown = FrequencyProvider.relabelled(unknownCounts, topology: superAndPerformance)
            #expect(unknown.map(\.label) == ["PCPU", "ECPU"])
            #expect(unknown.map(\.name) == ["PCPU", "ECPU"])
            #expect(unknown.map(\.tableSource) == unknownCounts.map(\.tableSource))

            let wrongTotal = [built("PCPU", cores: 6), built("ECPU", cores: 8)]
            let wrong = FrequencyProvider.relabelled(wrongTotal, topology: superAndPerformance)
            #expect(wrong.map(\.label) == ["PCPU", "ECPU"])

            let twoChannels = [built("PCPU", cores: 6), built("ECPU", cores: 12)]
            let threeTiers = FrequencyProvider.relabelled(
                twoChannels, topology: topology([("Super", 6), ("Performance", 6), ("Efficiency", 6)]))
            #expect(threeTiers.map(\.label) == ["PCPU", "ECPU"])

            // The classic pair: the channel letters are the tier letters, so nothing changes.
            let classic = topology([("Performance", 10), ("Efficiency", 4)])
            let classicUnknown = [built("PCPU", cores: 0), built("ECPU", cores: 0)]
            #expect(FrequencyProvider.relabelled(classicUnknown, topology: classic) == classicUnknown)

            #expect(FrequencyProvider.relabelled([], topology: classic).isEmpty)
        }

        /// The kernel orders its performance levels by cluster type, so two tiers of one size
        /// are still paired: the `P` channels are level 0, whatever level 0 is called.
        @Test
        func testTwoTiersOfOneSizeArePairedByTheKernelsOrder() throws {
            let clusters = [built("ECPU", cores: 6), built("PCPU", cores: 6)]
            let result = FrequencyProvider.relabelled(clusters, topology: topology([("Super", 6), ("Performance", 6)]))
            #expect(result.map(\.name) == ["PCPU", "ECPU"])
            #expect(result.map(\.label) == ["S", "P"])
        }

        /// Two tiers of equal size are settled by the letter when the letters are tier names.
        @Test
        func testEqualSizedTiersPairByLetter() throws {
            let clusters = [built("PCPU", cores: 4), built("ECPU", cores: 4)]
            let result = FrequencyProvider.relabelled(clusters, topology: topology([("Performance", 4), ("Efficiency", 4)]))
            #expect(result.map(\.label) == ["P0", "E"])
        }

        /// D-11: a cluster whose table cannot be paired is unavailable **alone**; its siblings stay live.
        @Test
        func testAClusterWhoseTableLengthDoesNotMatchIsUnavailableAlone() throws {
            let channels = [
                stateChannel("PCPU", [("DOWN", 10), ("V0", 10), ("V1", 30)]),
                stateChannel("ECPU", [("DOWN", 10), ("V0", 10), ("V1", 10), ("V2", 10)]),
            ]
            let clusters = FrequencyProvider.buildClusters(channels: channels, coreCounts: ["PCPU": 5, "ECPU": 4]) { key in
                key == "voltage-states5-sram" ? [1_000, 2_000] : nil
            }
            let p0 = try #require(clusters.first { $0.label == "P0" })
            let e = try #require(clusters.first { $0.label == "E" })
            #expect(p0.tableSource == "device-tree:voltage-states5-sram")
            #expect(p0.missingTableKey == nil)
            #expect(abs((try #require(p0.averageMegahertz)) - (1_750)) <= (1e-9))
            #expect(p0.maxMegahertz == 2_000)
            #expect(p0.coreCount == 5)
            #expect(e.tableSource == nil)
            #expect(e.averageMegahertz == nil)
            #expect(e.maxMegahertz == nil)
            #expect(e.missingTableKey == "voltage-states1-sram")
            #expect(e.states.count == 4, Comment(rawValue: "the unpaired cluster keeps its states, with no MHz"))
            #expect(e.states.allSatisfy { $0.megahertz == nil })
        }

        @Test
        func testResidencyFractionsSumToOnePerCluster() throws {
            let channel = stateChannel("PCPU", [("DOWN", 30), ("IDLE", 10), ("V0", 40), ("V1", 20)])
            let cluster = try #require(FrequencyProvider.buildClusters(channels: [channel], coreCounts: [:]) { _ in [1_000, 2_000] }.first)
            let fractions = cluster.states.map(\.residencyFraction)
            #expect(fractions.count == 4)
            for (got, want) in zip(fractions, [0.3, 0.1, 0.4, 0.2]) { #expect(abs((got) - (want)) <= (1e-9)) }
            #expect(abs((fractions.reduce(0, +)) - (1.0)) <= (1e-9))
            #expect(cluster.states.map(\.isIdle) == [true, true, false, false])
            #expect(cluster.states.map(\.megahertz) == [nil, nil, 1_000, 2_000])
        }

        // MARK: - Live provider

        @Test
        func testFirstSampleWarms() throws {
            var provider = FrequencyProvider()
            guard case .warming = provider.sample() else {
                Issue.record(Comment(rawValue: "first sample of a delta provider must be .warming (§5.0.3)")); return
            }
        }
    }
}
