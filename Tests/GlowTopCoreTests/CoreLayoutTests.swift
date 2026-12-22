import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §5.1.4, §13.5 item 15: how a machine's cores are captioned, grouped, ordered
    /// and spoken, from fixture topologies. No hardware is read.
    final class CoreLayoutTests {
        private typealias Level = HardwareTopology.Level
        private typealias Node = HardwareTopology.DeviceTreeCPU

        private func nodes(_ groups: [(type: String, cluster: Int, cores: ClosedRange<Int>)]) -> [Node] {
            groups.flatMap { group in
                group.cores.map { Node(logicalCPU: $0, clusterType: group.type, clusterID: group.cluster) }
            }
        }

        /// The first reference machine as every release before M04 read it.
        private var classic: HardwareTopology {
            HardwareTopology.legacy(logicalCores: 14, performanceCores: 10)
        }

        /// The second reference machine as its reference describes it: performance cores at
        /// kernel indices 0 to 11 in two clusters, super cores at 12 to 17.
        private var studio: HardwareTopology {
            HardwareTopology.make(
                logicalCores: 18,
                levels: [Level(name: "Super", logicalCores: 6, coresPerCluster: 6),
                         Level(name: "Performance", logicalCores: 12, coresPerCluster: 6)],
                deviceTree: nodes([("E", 0, 0...5), ("E", 1, 6...11), ("P", 2, 12...17)])
            )
        }

        // MARK: - The classic pair is unchanged

        @Test
        func testClassicPairReadsExactlyAsItDidBeforeTopologies() throws {
            let layout = CoreLayout(topology: classic, coreCount: 14, mode: .technical)

            #expect(layout.captions == [String](repeating: "P", count: 10) + [String](repeating: "E", count: 4))
            #expect(layout.blocks.map(\.caption) == ["P · 10 cores", "E · 4 cores"])
            #expect(layout.order == Array(0..<14))
            #expect(layout.dimmed == [Bool](repeating: false, count: 10) + [Bool](repeating: true, count: 4))
            #expect(layout.spokenLabel(core: 0) == "Core 1, performance")
            #expect(layout.spokenLabel(core: 10) == "Core 11, efficiency")
        }

        @Test
        func testClassicPairKeepsItsPlainWords() throws {
            let layout = CoreLayout(topology: classic, coreCount: 14, mode: .simple)

            #expect(classic.plainTierWords == ["Fast", "Efficient"])
            #expect(layout.captions == [String](repeating: "F", count: 10) + [String](repeating: "E", count: 4))
            #expect(layout.blocks.map(\.caption) == ["Fast · 10 cores", "Efficient · 4 cores"])
            #expect(layout.summaryText == "10 fast cores · 4 efficient cores")
            // What VoiceOver says is the tier's name in both modes.
            #expect(layout.spokenLabel(core: 13) == "Core 14, efficiency")
        }

        // MARK: - A chip with no efficiency tier

        @Test
        func testSuperAndPerformanceCoresAreNeverCalledEfficiency() throws {
            let layout = CoreLayout(topology: studio, coreCount: 18, mode: .technical)

            #expect(layout.captions == [String](repeating: "P", count: 12) + [String](repeating: "S", count: 6))
            #expect(layout.blocks.map(\.caption) == ["S · 6 cores", "P · 12 cores"])
            #expect(layout.blocks.map(\.tierName) == ["super", "performance"])
            #expect(layout.spokenLabel(core: 12) == "Core 13, super")
            #expect(layout.spokenLabel(core: 0) == "Core 1, performance")
            for index in 0..<18 {
                #expect(!layout.spokenLabel(core: index).contains("efficien"))
                #expect(layout.captions[index] != "E")
            }
        }

        /// Fastest tier first, wherever the kernel numbers it, and one group per cluster.
        @Test
        func testDisplayOrderPutsTheFastestTierFirstAndGroupsByCluster() throws {
            let layout = CoreLayout(topology: studio, coreCount: 18, mode: .technical)

            #expect(layout.order == Array(12...17) + Array(0...11))
            #expect(layout.groups == [Array(12...17), Array(0...5), Array(6...11)])
            #expect(layout.blocks.map(\.cores) == [Array(12...17), Array(0...11)])
            // Only the slower tier is dimmed, and it is the tier with more cores here.
            #expect(layout.dimmed == [Bool](repeating: true, count: 12) + [Bool](repeating: false, count: 6))
            #expect(layout.blocks.map(\.isDimmed) == [false, true])
        }

        /// The machine's own tier names in Simple mode: two grades of "fast" would be this
        /// app's wording, and their captions could not be told apart.
        @Test
        func testSimpleModeNamesTheTiersAsTheMachineDoes() throws {
            let layout = CoreLayout(topology: studio, coreCount: 18, mode: .simple)

            #expect(studio.plainTierWords == ["Super", "Performance"])
            #expect(layout.blocks.map(\.caption) == ["Super · 6 cores", "Performance · 12 cores"])
            #expect(layout.summaryText == "6 super cores · 12 performance cores")
            #expect(Set(layout.captions) == Set(["S", "P"]))
            #expect(!layout.summaryText.contains("efficien"))
        }

        // MARK: - Index maps that are not in tier order

        /// Efficiency cores at the low indices: the captions follow the map, and the strip
        /// still draws the performance cores first.
        @Test
        func testCaptionsFollowTheIndexMapNotThePosition() throws {
            let topology = HardwareTopology.make(
                logicalCores: 14,
                levels: [Level(name: "Performance", logicalCores: 10, coresPerCluster: 5),
                         Level(name: "Efficiency", logicalCores: 4, coresPerCluster: 4)],
                deviceTree: nodes([("E", 0, 0...3), ("P", 1, 4...8), ("P", 2, 9...13)])
            )
            let layout = CoreLayout(topology: topology, coreCount: 14, mode: .technical)

            #expect(layout.captions == [String](repeating: "E", count: 4) + [String](repeating: "P", count: 10))
            #expect(layout.order == Array(4...13) + Array(0...3))
            #expect(layout.spokenLabel(core: 0) == "Core 1, efficiency")
            #expect(layout.blocks.map(\.caption) == ["P · 10 cores", "E · 4 cores"])
            #expect(layout.groups == [Array(4...8), Array(9...13), Array(0...3)])
        }

        @Test
        func testThreeTiersInFourClustersGetOneBlockPerTier() throws {
            let topology = HardwareTopology.make(
                logicalCores: 16,
                levels: [Level(name: "Super", logicalCores: 2, coresPerCluster: 2),
                         Level(name: "Performance", logicalCores: 8, coresPerCluster: 4),
                         Level(name: "Efficiency", logicalCores: 6, coresPerCluster: 6)],
                deviceTree: nodes([("P", 0, 0...1), ("M", 1, 2...5), ("M", 2, 6...9), ("E", 3, 10...15)])
            )
            #expect(topology.coreMapSource == HardwareTopology.deviceTreeSource)
            let layout = CoreLayout(topology: topology, coreCount: 16, mode: .technical)

            #expect(layout.blocks.map(\.caption) == ["S · 2 cores", "P · 8 cores", "E · 6 cores"])
            #expect(layout.groups.count == 4)
            #expect(layout.order.sorted() == Array(0..<16))
            // Only the slowest of the three is dimmed.
            #expect(layout.blocks.map(\.isDimmed) == [false, false, true])
        }

        /// §5.1.4: an index map that had to be assumed on a chip with several tiers is a
        /// guess. No mark is captioned or dimmed, every core is still drawn, and the tier
        /// counts are still said, because those are `sysctl`'s.
        @Test
        func testAnAssumedMapOnSeveralTiersCaptionsNothing() throws {
            let topology = HardwareTopology.make(
                logicalCores: 18,
                levels: [Level(name: "Super", logicalCores: 6, coresPerCluster: 6),
                         Level(name: "Performance", logicalCores: 12, coresPerCluster: 6)],
                deviceTree: []
            )
            #expect(topology.coreMapSource == HardwareTopology.assumedSource)
            #expect(!topology.indexMapIsKnown)

            let layout = CoreLayout(topology: topology, coreCount: 18, mode: .technical)
            #expect(layout.captions == [String](repeating: "", count: 18))
            #expect(layout.dimmed == [Bool](repeating: false, count: 18))
            #expect(layout.order == Array(0..<18))
            #expect(layout.groups == [Array(0..<18)])
            #expect(layout.blocks.map(\.caption) == ["18 cores"])
            #expect(layout.spokenLabel(core: 12) == "Core 13")
            #expect(layout.summaryText.isEmpty)
            #expect(topology.plainSummaryText == "6 super cores · 12 performance cores")
            #expect(topology.coreSummaryText == "6 super cores · 12 performance cores")

            // One tier leaves nothing to guess, and a sample read by the pre-M04 rule is a
            // definition, not a guess about a machine.
            let oneTier = HardwareTopology.make(logicalCores: 8, levels: [], deviceTree: [])
            #expect(oneTier.indexMapIsKnown)
            let classicPair = HardwareTopology.legacy(logicalCores: 14, performanceCores: 10)
            #expect(classicPair.indexMapIsKnown)
            #expect(classicPair.coreMapSource == HardwareTopology.legacySource)
            #expect(classicPair.plainSummaryText == "10 fast cores · 4 efficient cores")
        }

        @Test
        func testOneCoreIsNotCalledCores() throws {
            #expect(Format.coreNoun(1) == "core")
            #expect(Format.coreNoun(0) == "cores")
            #expect(Format.coreNoun(12) == "cores")
            let block = CoreLayout.Block(word: "S", tierName: "super", cores: [7], isDimmed: false)
            #expect(block.caption == "S · 1 core")
        }

        @Test
        func testASingleTierChipHasNoDimmedCores() throws {
            let topology = HardwareTopology.make(logicalCores: 8, levels: [], deviceTree: [])
            let layout = CoreLayout(topology: topology, coreCount: 8, mode: .technical)

            #expect(layout.blocks.count == 1)
            #expect(layout.dimmed == [Bool](repeating: false, count: 8))
            #expect(layout.order == Array(0..<8))
        }

        // MARK: - A layout never loses a core

        /// A sample with more cores than the topology describes: the extra cores still get
        /// a place, with no tier claimed for them.
        @Test
        func testCoresNoTierClaimsStillGetAPlace() throws {
            let layout = CoreLayout(topology: classic, coreCount: 16, mode: .technical)

            #expect(layout.order.sorted() == Array(0..<16))
            #expect(layout.captions[14] == "")
            #expect(layout.spokenLabel(core: 14) == "Core 15")
            #expect(layout.blocks.last?.caption == "2 cores")
            #expect(layout.blocks.last?.cores == [14, 15])
        }

        /// A sample with fewer cores than the topology: indices past the sample are dropped.
        @Test
        func testIndicesPastTheSampleAreDropped() throws {
            let layout = CoreLayout(topology: studio, coreCount: 4, mode: .technical)

            #expect(layout.order == [0, 1, 2, 3])
            #expect(layout.captions == ["P", "P", "P", "P"])
            #expect(layout.blocks.map(\.caption) == ["P · 4 cores"])
        }

        @Test
        func testAnEmptySampleProducesAnEmptyLayout() throws {
            let layout = CoreLayout(topology: classic, coreCount: 0, mode: .technical)
            #expect(layout.blocks.isEmpty)
            #expect(layout.order.isEmpty)
            #expect(layout.summaryText == "")
            #expect(layout.spokenLabel(core: 3) == "Core 4")
        }

        // MARK: - A model built by hand

        @Test
        func testLayoutDerivedFromCaptionsAloneMatchesTheOldReading() throws {
            let layout = CoreLayout(captions: ["P", "P", "E", "E"])

            #expect(layout.blocks.map(\.caption) == ["P · 2 cores", "E · 2 cores"])
            #expect(layout.dimmed == [false, false, true, true])
            #expect(layout.spokenLabel(core: 0) == "Core 1, performance")
            #expect(layout.spokenLabel(core: 3) == "Core 4, efficiency")
            #expect(layout.order == [0, 1, 2, 3])

            let simple = CoreLayout(captions: ["F", "E"])
            #expect(simple.spokenLabel(core: 0) == "Core 1, performance")
        }

        // MARK: - A topology is never applied to a sample it does not describe

        @Test
        func testDescribingRefusesAnotherCoreCount() throws {
            #expect(studio.describing(coreCount: 18) == studio)
            #expect(studio.describing(coreCount: 14) == nil)
            #expect(studio.describing(coreCount: 0) == nil)
        }

        @Test
        func testLegacyTopologyClampsItsCounts() throws {
            let allFast = HardwareTopology.legacy(logicalCores: 4, performanceCores: 9)
            #expect(allFast.tiers.map(\.letter) == ["P"])
            #expect(allFast.slowestTierLevel == nil)

            let noneFast = HardwareTopology.legacy(logicalCores: 4, performanceCores: 0)
            #expect(noneFast.tiers.map(\.letter) == ["E"])

            let empty = HardwareTopology.legacy(logicalCores: 0, performanceCores: 0)
            #expect(empty.logicalCores == 1, "a topology always describes at least one core")
        }
    }
}
