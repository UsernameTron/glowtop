import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §8.3's stable sort, §8.4's search and §8.7's PID-keyed selection -- all pure, so
    /// every test here runs against a fixture `ProcessSample`, never a live process table.
    final class ProcessesModelTests {
        private func row(
            pid: Int32, name: String = "proc", cpu: Double? = 0, memory: UInt64 = 0,
            threads: Int = 1, path: String? = nil
        ) -> ProcessRow {
            ProcessRow(pid: pid, name: name, cpuPercent: cpu, residentBytes: memory, threadCount: threads, path: path)
        }

        // MARK: - §8.3 stability

        /// This is the test that fails on a bare `sort(by:)`: 100 rows all at CPU 0.0 in a known
        /// order must come back in that same order, and must still be in that order the second
        /// time -- §8.3's own reason, "stops the large block of 0.0 % processes from reshuffling
        /// every second."
        @Test
        func testSortIsStableAcrossEqualValues() throws {
            let rows = (0..<100).map { row(pid: Int32($0), cpu: 0) }
            let sample = ProcessSample(rows: rows, totalCount: rows.count, inspectableCount: rows.count, enumerationMilliseconds: 1)

            let first = ProcessesModel.stableSort(sample.rows, key: .cpu, ascending: false)
            #expect(first.map(\.pid) == rows.map(\.pid))

            let second = ProcessesModel.stableSort(first, key: .cpu, ascending: false)
            #expect(second.map(\.pid) == first.map(\.pid))
        }

        // MARK: - §8.4 search

        @Test
        func testSearchMatchesNamePathAndPidSubstring() throws {
            let rows = [
                row(pid: 1138, name: "helper", path: "/usr/bin/helper"),
                row(pid: 42, name: "chrome", path: "/Applications/Chrome 1138.app/chrome"),
                row(pid: 7, name: "unrelated", path: "/bin/sh"),
            ]
            let sample = ProcessSample(rows: rows, totalCount: rows.count, inspectableCount: rows.count, enumerationMilliseconds: 1)

            let byPid = ProcessesModel.project(sample, sort: .pid, ascending: true, search: "1138")
            #expect(Set(byPid.rows.map(\.pid)) == [1138, 42], Comment(rawValue: "matches the PID exactly and any path containing it"))

            let byName = ProcessesModel.project(sample, sort: .pid, ascending: true, search: "chrome")
            #expect(byName.rows.map(\.pid) == [42])

            let byPath = ProcessesModel.project(sample, sort: .pid, ascending: true, search: "/bin/sh")
            #expect(byPath.rows.map(\.pid) == [7])
        }

        // MARK: - CPU's nil-last rule

        @Test
        func testNilCpuSortsLastInBothDirections() throws {
            let rows = [row(pid: 1, cpu: 5), row(pid: 2, cpu: nil), row(pid: 3, cpu: 10)]

            let ascending = ProcessesModel.stableSort(rows, key: .cpu, ascending: true)
            #expect(ascending.last?.pid == 2, Comment(rawValue: "unknown CPU is last ascending too"))

            let descending = ProcessesModel.stableSort(rows, key: .cpu, ascending: false)
            #expect(descending.last?.pid == 2, Comment(rawValue: "unknown CPU is last descending"))
            #expect(descending.first?.pid == 3, Comment(rawValue: "the known values still sort by value"))
        }

        // MARK: - §8.7 selection identity

        @Test
        func testSelectionSurvivesAResort() throws {
            let rows = [row(pid: 1, name: "b", cpu: 2), row(pid: 2, name: "a", cpu: 1)]
            let sample = ProcessSample(rows: rows, totalCount: rows.count, inspectableCount: rows.count, enumerationMilliseconds: 1)

            let byCPU = ProcessesModel.project(sample, sort: .cpu, ascending: false, search: "")
            let indexByCPU = ProcessesModel.selectionIndex(of: 1, in: byCPU.rows)

            let byName = ProcessesModel.project(sample, sort: .name, ascending: true, search: "")
            let indexByName = ProcessesModel.selectionIndex(of: 1, in: byName.rows)

            #expect(indexByCPU != indexByName, Comment(rawValue: "the sort actually reordered the rows"))
            #expect(byCPU.rows[indexByCPU!].pid == 1)
            #expect(byName.rows[indexByName!].pid == 1)
        }

        @Test
        func testSelectionIndexIsNilWhenThePidIsGone() throws {
            let rows = [row(pid: 1), row(pid: 2)]
            #expect(ProcessesModel.selectionIndex(of: 999, in: rows.map(Self.detail)) == nil)
            #expect(ProcessesModel.selectionIndex(of: nil, in: rows.map(Self.detail)) == nil)
        }

        private static func detail(_ row: ProcessRow) -> ProcessRowDetail {
            ProcessesModel.project(
                ProcessSample(rows: [row], totalCount: 1, inspectableCount: 1, enumerationMilliseconds: 1),
                sort: .pid, ascending: true, search: ""
            ).rows[0]
        }

        // MARK: - §8.1's count text

        @Test
        func testCountTextMatchesSpecFormat() throws {
            let rows = (0..<24).map { row(pid: Int32($0)) }
            let sample = ProcessSample(rows: rows, totalCount: 1138, inspectableCount: rows.count, enumerationMilliseconds: 1)
            let model = ProcessesModel.project(sample, sort: .pid, ascending: true, search: "")
            #expect(model.countText == "1138 processes · 24 shown")
        }

        // MARK: - Projection formats every column, never a raw number

        @Test
        func testProjectionFormatsEveryColumn() throws {
            // Built directly rather than through this file's `row(...)` helper, which has no way
            // to set uid/user/energyImpact/startedAt.
            let populatedRow = ProcessRow(
                pid: 99, name: "jappleseed-proc", cpuPercent: 42.567, residentBytes: 1024 * 1024 * 1024,
                threadCount: 4, gpuPercent: nil, uid: 501, user: "jappleseed", path: "/bin/x",
                energyImpact: 12.3, parentPID: 1, startedAt: Date()
            )
            let sample = ProcessSample(rows: [populatedRow], totalCount: 1, inspectableCount: 1, enumerationMilliseconds: 1)
            let detail = ProcessesModel.project(sample, sort: .pid, ascending: true, search: "").rows[0]

            #expect(detail.pidText == "99")
            #expect(detail.cpuText == "42.6%")
            #expect(detail.memoryText == "1 GB")
            #expect(detail.threadsText == "4")
            #expect(detail.userText == "jappleseed")
            #expect(detail.energyText == "12.3")
            #expect(detail.pathText == "/bin/x")

            let missing = ProcessRow(pid: 100, name: "ghost", cpuPercent: nil, residentBytes: 0, threadCount: 0)
            let missingSample = ProcessSample(rows: [missing], totalCount: 1, inspectableCount: 1, enumerationMilliseconds: 1)
            let missingDetail = ProcessesModel.project(missingSample, sort: .pid, ascending: true, search: "").rows[0]
            #expect(missingDetail.cpuText == Format.unknown)
            #expect(missingDetail.userText == Format.unknown)
            #expect(missingDetail.energyText == Format.unknown)
            #expect(missingDetail.pathText == Format.unknown)
        }

        // MARK: - §8.6's inspector

        /// A row with every optional field `nil`, and a PID (`-1`) no syscall in `inspector(for:in:)`
        /// can succeed against, must produce an em dash for every field it cannot resolve and must
        /// not crash.
        @Test
        func testInspectorFormatsEveryFieldOrEmDash() throws {
            let ghost = ProcessRow(pid: -1, name: "ghost", cpuPercent: nil, residentBytes: 0, threadCount: 0)
            let sample = ProcessSample(rows: [ghost], totalCount: 1, inspectableCount: 1, enumerationMilliseconds: 1)
            let inspector = ProcessesModel.inspector(for: ghost, in: sample)

            for text in [
                inspector.pathText, inspector.argumentsText, inspector.parentText, inspector.startText,
                inspector.elapsedText, inspector.uidText, inspector.userText, inspector.memoryText,
                inspector.cpuTimeText, inspector.diskText, inspector.architectureText,
            ] {
                #expect(text == Format.unknown, Comment(rawValue: text))
            }
            // `threadCount` is not optional on `ProcessRow` -- it defaults to a real `0`, not a
            // missing value -- so this is the one field that is never an em dash.
            #expect(inspector.threadsText == "0")
        }

        /// A fully-populated row, resolved against this test process's own PID so every syscall
        /// `inspector(for:in:)` makes actually succeeds, must produce a non-empty, non-`—` string
        /// for every field 2.1's identity cache or a live syscall can answer.
        @Test
        func testInspectorFormatsEveryColumnWhenFullyPopulated() throws {
            let me = ProcessRow(
                pid: getpid(), name: "self", cpuPercent: 1, residentBytes: 1024, threadCount: 4,
                gpuPercent: nil, uid: getuid(), user: "jappleseed", path: "/bin/self",
                energyImpact: nil, parentPID: 1, startedAt: Date(timeIntervalSinceNow: -60)
            )
            let parent = ProcessRow(pid: 1, name: "launchd", cpuPercent: nil, residentBytes: 0, threadCount: 1)
            let sample = ProcessSample(rows: [me, parent], totalCount: 2, inspectableCount: 2, enumerationMilliseconds: 1)
            let inspector = ProcessesModel.inspector(for: me, in: sample)

            #expect(inspector.pathText == "/bin/self")
            #expect(inspector.parentText == "1 (launchd)", Comment(rawValue: "the parent's name comes from a second lookup in the same snapshot"))
            #expect(inspector.uidText == String(getuid()))
            #expect(inspector.userText == "jappleseed")
            #expect(inspector.threadsText == "4")
            #expect(inspector.memoryText != Format.unknown, Comment(rawValue: "proc_taskinfo must succeed against this test's own PID"))
            #expect(inspector.cpuTimeText != Format.unknown)
            #expect(inspector.architectureText != Format.unknown)
        }

        /// A parent PID absent from the snapshot (§5.5.1: roughly 40 % of PIDs refuse inspection,
        /// and a parent can be one of them) must render as just the PID, not a crash or a blank.
        @Test
        func testInspectorParentTextFallsBackWhenParentIsNotInTheSnapshot() throws {
            let orphan = ProcessRow(
                pid: getpid(), name: "self", cpuPercent: nil, residentBytes: 0, threadCount: 1,
                parentPID: 424242
            )
            let sample = ProcessSample(rows: [orphan], totalCount: 1, inspectableCount: 1, enumerationMilliseconds: 1)
            let inspector = ProcessesModel.inspector(for: orphan, in: sample)
            #expect(inspector.parentText == "424242")
        }

        // MARK: - §5.5.6: the Memory column is the footprint

        private func sized(_ pid: Int32, resident: UInt64, footprint: UInt64?) -> ProcessRow {
            ProcessRow(pid: pid, name: "proc\(pid)", cpuPercent: 0, residentBytes: resident,
                       threadCount: 1, footprintBytes: footprint)
        }

        private func snapshot(_ rows: [ProcessRow]) -> ProcessSample {
            ProcessSample(rows: rows, totalCount: rows.count, inspectableCount: rows.count, enumerationMilliseconds: 1)
        }

        @Test
        func testTheMeasureIsFootprintWhenAnyRowHasOne() throws {
            let plain = sized(1, resident: 90, footprint: nil)
            let read = sized(2, resident: 10, footprint: 50)
            #expect(ProcessMemory.measure([]) == .resident)
            #expect(ProcessMemory.measure([plain]) == .resident)
            #expect(ProcessMemory.measure([plain, read]) == .footprint)
            #expect(ProcessMemory.bytes(read, measure: .footprint) == 50)
            #expect(ProcessMemory.bytes(read, measure: .resident) == 10)
            #expect(ProcessMemory.bytes(plain, measure: .footprint) == nil)
            #expect(ProcessMemory.text(plain, measure: .footprint) == Format.unknown)
            #expect(ProcessMemory.text(plain, measure: .resident) == Format.bytes(90))
        }

        /// A process that has been compressed or swapped out: the smallest resident size on
        /// the list and the largest footprint. The column and the sort follow the footprint.
        @Test
        func testTheMemoryColumnShowsAndSortsByFootprint() throws {
            let megabyte: UInt64 = 1024 * 1024
            let rows = [sized(1, resident: 2 * megabyte, footprint: 40 * megabyte),
                        sized(2, resident: 30 * megabyte, footprint: 31 * megabyte),
                        sized(3, resident: 25 * megabyte, footprint: 20 * megabyte)]
            let largestFirst = ProcessesModel.project(snapshot(rows), sort: .memory, ascending: false, search: "")
            #expect(largestFirst.rows.map(\.pid) == [1, 2, 3])
            let expected = [Format.bytes(40 * megabyte), Format.bytes(31 * megabyte), Format.bytes(20 * megabyte)]
            #expect(largestFirst.rows.map(\.memoryText) == expected)

            let smallestFirst = ProcessesModel.project(snapshot(rows), sort: .memory, ascending: true, search: "")
            #expect(smallestFirst.rows.map(\.pid) == [3, 2, 1])
        }

        @Test
        func testARowWithNoFootprintShowsThePlaceholderAndSortsLastEitherWay() throws {
            let rows = [sized(1, resident: 90, footprint: nil), sized(2, resident: 10, footprint: 50),
                        sized(3, resident: 20, footprint: 70)]
            let largestFirst = ProcessesModel.project(snapshot(rows), sort: .memory, ascending: false, search: "")
            #expect(largestFirst.rows.map(\.pid) == [3, 2, 1])
            #expect(largestFirst.rows[2].memoryText == Format.unknown)

            let smallestFirst = ProcessesModel.project(snapshot(rows), sort: .memory, ascending: true, search: "")
            #expect(smallestFirst.rows.map(\.pid) == [2, 3, 1])
        }

        @Test
        func testWithNoFootprintAnywhereTheColumnIsResidentSizeAsBefore() throws {
            let rows = [sized(1, resident: 10, footprint: nil), sized(2, resident: 90, footprint: nil)]
            let model = ProcessesModel.project(snapshot(rows), sort: .memory, ascending: false, search: "")
            #expect(model.rows.map(\.pid) == [2, 1])
            #expect(model.rows.map(\.memoryText) == [Format.bytes(90), Format.bytes(10)])
        }

        /// The measure belongs to the snapshot. A search that leaves only a row with no
        /// footprint does not turn the column back into resident size.
        @Test
        func testASearchDoesNotChangeWhatTheColumnMeans() throws {
            let rows = [ProcessRow(pid: 1, name: "alpha", cpuPercent: 0, residentBytes: 90, threadCount: 1),
                        ProcessRow(pid: 2, name: "beta", cpuPercent: 0, residentBytes: 10, threadCount: 1,
                                   footprintBytes: 50)]
            let model = ProcessesModel.project(snapshot(rows), sort: .memory, ascending: false, search: "alpha")
            #expect(model.rows.count == 1)
            #expect(model.rows[0].memoryText == Format.unknown)
        }

        @Test
        func testTheInspectorLeadsWithTheFootprintWhereThereIsOne() throws {
            let megabyte: UInt64 = 1024 * 1024
            let me = ProcessRow(pid: getpid(), name: "self", cpuPercent: 1, residentBytes: 3 * megabyte,
                                threadCount: 4, footprintBytes: 5 * megabyte)
            let sample = snapshot([me])
            let text = ProcessesModel.inspector(for: me, in: sample).memoryText
            let resident: String = Format.bytes(3 * megabyte) + " resident · "
            let lead: String = Format.bytes(5 * megabyte) + " footprint · " + resident
            #expect(text.hasPrefix(lead))
            #expect(text.hasSuffix(" virtual"))

            let plain = ProcessRow(pid: getpid(), name: "self", cpuPercent: 1, residentBytes: 3 * megabyte,
                                   threadCount: 4)
            let before = ProcessesModel.inspector(for: plain, in: snapshot([plain])).memoryText
            #expect(before.hasPrefix(resident))
            #expect(!before.contains("footprint"))
        }
    }
}
