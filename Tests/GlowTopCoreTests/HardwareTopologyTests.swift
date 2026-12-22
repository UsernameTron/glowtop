import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §5.1.4, §13.5 item 10.
    final class HardwareTopologyTests {
        private typealias Level = HardwareTopology.Level
        private typealias Node = HardwareTopology.DeviceTreeCPU

        private func nodes(_ groups: [(type: String, cluster: Int, cores: ClosedRange<Int>)]) -> [Node] {
            groups.flatMap { group in
                group.cores.map { Node(logicalCPU: $0, clusterType: group.type, clusterID: group.cluster) }
            }
        }

        /// The old reference machine, with the efficiency cores at the low kernel indices:
        /// the captions follow the device tree, not the position.
        @Test
        func testTwoTierChipReadsItsIndexMapFromTheDeviceTree() throws {
            let topology = HardwareTopology.make(
                logicalCores: 14,
                levels: [Level(name: "Performance", logicalCores: 10, coresPerCluster: 5),
                         Level(name: "Efficiency", logicalCores: 4, coresPerCluster: 4)],
                deviceTree: nodes([("E", 0, 0...3), ("P", 1, 4...8), ("P", 2, 9...13)])
            )

            #expect(topology.coreMapSource == HardwareTopology.deviceTreeSource)
            #expect(topology.tiers.map(\.name) == ["Performance", "Efficiency"])
            #expect(topology.tiers.map(\.letter) == ["P", "E"])
            #expect(topology.tiers.map(\.clusterCount) == [2, 1])
            #expect(topology.clusters.map(\.label) == ["P0", "P1", "E"])
            #expect(topology.clusters.map(\.cores) == [Array(4...8), Array(9...13), Array(0...3)])
            #expect(topology.captionByCore == ["E", "E", "E", "E"] + [String](repeating: "P", count: 10))
            #expect(topology.displayOrder == Array(4...13) + Array(0...3))
            #expect(topology.coreSplitText == "14 (10 performance, 4 efficiency)")
        }

        /// The new reference machine: six super cores, twelve performance cores in two
        /// clusters, no efficiency cores. Whatever letters the device tree uses for its
        /// cluster types, the tier names come from `sysctl` and the pairing from the counts.
        @Test
        func testSuperAndPerformanceTiersAreNamedAndPairedByCount() throws {
            let topology = HardwareTopology.make(
                logicalCores: 18,
                levels: [Level(name: "Super", logicalCores: 6, coresPerCluster: 6),
                         Level(name: "Performance", logicalCores: 12, coresPerCluster: 6)],
                deviceTree: nodes([("E", 0, 0...5), ("E", 1, 6...11), ("P", 2, 12...17)])
            )

            #expect(topology.coreMapSource == HardwareTopology.deviceTreeSource)
            #expect(topology.tiers.map(\.letter) == ["S", "P"])
            #expect(topology.clusters.map(\.label) == ["S", "P0", "P1"])
            #expect(topology.clusters.map(\.cores) == [Array(12...17), Array(0...5), Array(6...11)])
            #expect(topology.captionByCore == [String](repeating: "P", count: 12) + [String](repeating: "S", count: 6))
            #expect(topology.coreSplitText == "18 (6 super, 12 performance)")
            #expect(topology.coreSummaryText == "6 super cores · 12 performance cores")
            #expect(!topology.coreSummaryText.contains("efficien"))
        }

        /// Four and four: the counts cannot pair the tiers, so the tier's own letter does.
        @Test
        func testEqualSizedTiersArePairedByLetter() throws {
            let topology = HardwareTopology.make(
                logicalCores: 8,
                levels: [Level(name: "Performance", logicalCores: 4, coresPerCluster: 4),
                         Level(name: "Efficiency", logicalCores: 4, coresPerCluster: 4)],
                deviceTree: nodes([("E", 0, 0...3), ("P", 1, 4...7)])
            )

            #expect(topology.coreMapSource == HardwareTopology.deviceTreeSource)
            #expect(topology.clusters.map(\.label) == ["P", "E"])
            #expect(topology.clusters.map(\.cores) == [Array(4...7), Array(0...3)])
        }

        /// Six and six on a chip whose tiers are not the classic pair. The device tree's `P`
        /// type is level 0 by the kernel's own ordering, so the tier called Performance does
        /// not take it for sharing its letter.
        @Test
        func testEqualSizedTiersArePairedByTheKernelsOrderNotTheLetter() throws {
            let topology = HardwareTopology.make(
                logicalCores: 12,
                levels: [Level(name: "Super", logicalCores: 6, coresPerCluster: 6),
                         Level(name: "Performance", logicalCores: 6, coresPerCluster: 6)],
                deviceTree: nodes([("E", 0, 0...5), ("P", 1, 6...11)])
            )

            #expect(topology.coreMapSource == HardwareTopology.deviceTreeSource)
            #expect(topology.clusters.map(\.label) == ["S", "P"])
            #expect(topology.clusters.map(\.cores) == [Array(6...11), Array(0...5)])
            #expect(topology.captionByCore == [String](repeating: "P", count: 6) + [String](repeating: "S", count: 6))
        }

        /// The two kernel types with counts the levels do not have: not trusted, and not
        /// paired crosswise by count either.
        @Test
        func testTheKernelsTwoTypesWithTheWrongCountsAreNotUsed() throws {
            let crossed = HardwareTopology.make(
                logicalCores: 14,
                levels: [Level(name: "Performance", logicalCores: 10, coresPerCluster: 5),
                         Level(name: "Efficiency", logicalCores: 4, coresPerCluster: 4)],
                deviceTree: nodes([("P", 0, 0...3), ("E", 1, 4...13)])
            )
            #expect(crossed.coreMapSource == HardwareTopology.assumedSource)
        }

        /// No device tree: the pre-2026-12 rule, flagged as an assumption, with `cpusperl2`
        /// splitting a tier into its clusters.
        @Test
        func testMissingDeviceTreeFallsBackToTheAssumedOrder() throws {
            let topology = HardwareTopology.make(
                logicalCores: 14,
                levels: [Level(name: "Performance", logicalCores: 10, coresPerCluster: 5),
                         Level(name: "Efficiency", logicalCores: 4, coresPerCluster: 4)],
                deviceTree: []
            )

            #expect(topology.coreMapSource == HardwareTopology.assumedSource)
            #expect(topology.clusters.map(\.label) == ["P0", "P1", "E"])
            #expect(topology.clusters.map(\.cores) == [Array(0...4), Array(5...9), Array(10...13)])
            #expect(topology.captionByCore == [String](repeating: "P", count: 10) + ["E", "E", "E", "E"])
        }

        /// A device tree that does not describe exactly the cores `sysctl` counted is not
        /// trusted in part.
        @Test
        func testInconsistentDeviceTreeIsNotUsed() throws {
            let levels = [Level(name: "Performance", logicalCores: 10, coresPerCluster: 5),
                          Level(name: "Efficiency", logicalCores: 4, coresPerCluster: 4)]

            let short = HardwareTopology.make(
                logicalCores: 14, levels: levels, deviceTree: nodes([("E", 0, 0...3), ("P", 1, 4...8)])
            )
            #expect(short.coreMapSource == HardwareTopology.assumedSource)

            let wrongSizes = HardwareTopology.make(
                logicalCores: 14, levels: levels, deviceTree: nodes([("E", 0, 0...5), ("P", 1, 6...13)])
            )
            #expect(wrongSizes.coreMapSource == HardwareTopology.assumedSource)

            let duplicated = HardwareTopology.make(
                logicalCores: 14, levels: levels,
                deviceTree: nodes([("E", 0, 0...3), ("P", 1, 4...8), ("P", 2, 4...8)])
            )
            #expect(duplicated.coreMapSource == HardwareTopology.assumedSource)
        }

        /// §5.1.4: with no `perflevel` keys every core is one tier rather than a failure.
        @Test
        func testNoLevelsReportsEveryCoreAsOneTier() throws {
            let topology = HardwareTopology.make(logicalCores: 8, levels: [], deviceTree: [])

            #expect(topology.tiers.count == 1)
            #expect(topology.tiers.first?.name == "Performance")
            #expect(topology.clusters.map(\.cores) == [Array(0...7)])
            #expect(topology.captionByCore == [String](repeating: "P", count: 8))
        }

        @Test
        func testUnnamedLevelsKeepTheClassicNames() throws {
            let topology = HardwareTopology.make(
                logicalCores: 6,
                levels: [Level(name: nil, logicalCores: 4, coresPerCluster: nil),
                         Level(name: "  ", logicalCores: 2, coresPerCluster: nil)],
                deviceTree: []
            )

            #expect(topology.tiers.map(\.name) == ["Performance", "Efficiency"])
        }

        /// Two tiers sharing a first letter would make the caption useless.
        @Test
        func testSharedFirstLetterFallsBackToLevelCaptions() throws {
            #expect(HardwareTopology.tierLetters(["Performance", "Power"]) == ["T0", "T1"])
            #expect(HardwareTopology.tierLetters(["Super", "Performance", "Efficiency"]) == ["S", "P", "E"])
        }

        /// A fourth cluster is labeled, ordered and covered like any other.
        @Test
        func testFourClustersAcrossThreeTiers() throws {
            let topology = HardwareTopology.make(
                logicalCores: 16,
                levels: [Level(name: "Super", logicalCores: 4, coresPerCluster: 4),
                         Level(name: "Performance", logicalCores: 8, coresPerCluster: 4),
                         Level(name: "Efficiency", logicalCores: 4, coresPerCluster: 4)],
                deviceTree: nodes([("E", 0, 0...3), ("M", 1, 4...7), ("M", 2, 8...11), ("P", 3, 12...15)])
            )

            // Efficiency pairs by letter; the two remaining types pair by count.
            #expect(topology.coreMapSource == HardwareTopology.deviceTreeSource)
            #expect(topology.clusters.map(\.label) == ["S", "P0", "P1", "E"])
            #expect(topology.clusters.map(\.cores) == [Array(12...15), Array(4...7), Array(8...11), Array(0...3)])
        }

        @Test
        func testDeviceTreeValueDecoding() throws {
            #expect(HardwareTopology.decodeInteger(Data([0x0C, 0x00, 0x00, 0x00])) == 12)
            #expect(HardwareTopology.decodeInteger(NSNumber(value: 7)) == 7)
            #expect(HardwareTopology.decodeInteger(Data()) == nil)
            #expect(HardwareTopology.decodeInteger("12") == nil)
            #expect(HardwareTopology.decodeString(Data([0x45, 0x00])) == "E")
            #expect(HardwareTopology.decodeString("P") == "P")
            #expect(HardwareTopology.decodeString(Data([0x00])) == nil)
        }

        /// Whatever this machine is, the reader's answer is internally consistent: no core
        /// claimed twice, none out of range, and the tiers account for what they claim.
        @Test
        func testLiveReadIsInternallyConsistent() throws {
            let topology = HardwareTopology.read()
            let claimed = topology.clusters.flatMap(\.cores)

            #expect(topology.logicalCores == (Sysctl.integer("hw.logicalcpu") ?? 1))
            #expect(!topology.tiers.isEmpty)
            #expect(Set(claimed).count == claimed.count)
            #expect(claimed.allSatisfy { (0..<topology.logicalCores).contains($0) })
            #expect(topology.captionByCore.count == topology.logicalCores)
            #expect(topology.displayOrder.sorted() == Array(0..<topology.logicalCores))
        }
    }
}
