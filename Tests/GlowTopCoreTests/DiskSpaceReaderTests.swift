import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// §14.6's reader, from fixture trees written into a temp directory (override O-3, precedent
    /// `LaunchdReaderTests.swift:10`) -- no real `~` or volume walked by any test here except the
    /// one live smoke test, which only asserts non-negative shape, never a specific byte count.
    final class DiskSpaceReaderTests {
        private var tempDir: URL!

        init() throws {
            tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("DiskSpaceReaderTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: tempDir)
        }

        @Test
        func testVolumesReturnsAtLeastTheRootWithNonZeroCapacity() throws {
            let volumes = DiskSpaceReader.volumes()
            #expect(!(volumes.isEmpty))
            #expect(volumes.contains { $0.isRootFileSystem })
            for volume in volumes {
                #expect(volume.capacityBytes > 0)
                #expect(volume.freeBytes <= volume.capacityBytes)
            }
        }

        @Test
        func testChildrenSumsBothSizeKeysForAKnownFixture() throws {
            let child = tempDir.appendingPathComponent("known")
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            let sizes = [100, 200, 300]
            for (index, size) in sizes.enumerated() {
                try Data(count: size).write(to: child.appendingPathComponent("file\(index).bin"))
            }

            let result = DiskSpaceReader.children(of: tempDir)
            #expect(result.children.count == 1)
            let known = result.children[0]
            #expect(known.readable)
            #expect(known.apparentBytes == UInt64(sizes.reduce(0, +)))
            #expect(known.allocatedBytes != nil)
            #expect(known.allocatedBytes! % 4096 == 0, Comment(rawValue: "allocated size rounds up to filesystem blocks"))
            #expect(known.allocatedBytes! >= known.apparentBytes!)
        }

        @Test
        func testASparseFileReadsSmallerAllocatedThanApparent() throws {
            let child = tempDir.appendingPathComponent("sparse")
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            let sparseURL = child.appendingPathComponent("hole.bin")
            FileManager.default.createFile(atPath: sparseURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: sparseURL)
            try handle.truncate(atOffset: 64 * 1024 * 1024)
            handle.closeFile()

            let result = DiskSpaceReader.children(of: tempDir)
            let sparse = try #require(result.children.first { $0.name == "sparse" })
            #expect(sparse.apparentBytes != nil)
            #expect(sparse.allocatedBytes != nil)
            #expect(sparse.apparentBytes == 64 * 1024 * 1024)
            #expect(sparse.allocatedBytes! < sparse.apparentBytes!, Comment(rawValue: "this is the com.docker.docker case in miniature -- a reader silently reading one key for both would fail here"))
        }

        @Test
        func testHardLinkedFilesAreCountedOnce() throws {
            let child = tempDir.appendingPathComponent("linked")
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            let original = child.appendingPathComponent("original.bin")
            try Data(count: 1_000_000).write(to: original)
            for index in 0..<3 {
                try FileManager.default.linkItem(
                    at: original, to: child.appendingPathComponent("link\(index).bin")
                )
            }

            let result = DiskSpaceReader.children(of: tempDir)
            let linked = try #require(result.children.first { $0.name == "linked" })
            // Counted once, matching a per-invocation `du`-style total (F-8's defect, pinned):
            // four directory entries share one inode, so the allocated total is one file's worth,
            // not four.
            #expect(linked.allocatedBytes != nil)
            #expect(linked.allocatedBytes! < 2_000_000)
        }

        /// `/System/Volumes/Data` is a volume root on every APFS Mac since 10.15. Crossing it from
        /// `/System/Volumes` re-walks the whole disk (5.3b found a `/` drill doing exactly that
        /// through `/.nofollow` and this firmlink, minutes long at 2.5 GB RSS); `du -x` reads 0.
        @Test
        func testAVolumeRootBeneathTheNodeIsNotCrossed() throws {
            let started = Date()
            let result = DiskSpaceReader.children(of: URL(fileURLWithPath: "/System/Volumes"))
            let data = try #require(result.children.first { $0.name == "Data" })
            #expect(data.isDirectory)
            #expect(data.readable, Comment(rawValue: "a mount point is not Locked -- it is sized on its own when entered"))
            #expect(data.allocatedBytes == 0)
            #expect(data.entries == 0)
            #expect(Date().timeIntervalSince(started) < 10, Comment(rawValue: "the data volume was walked"))
        }

        /// `/.nofollow` (macOS 26) is a root-level alias of `/` itself -- a volume root by every key,
        /// but only through the full key set: a three-key `resourceValues` read answers `isVolume`
        /// false for it, and 5.3b's first fix missed it that way (368.9 GB, 5.2 M entries walked).
        /// Cancels right after the third child so the test never sizes `/Applications`.
        @Test(.enabled(if: FileManager.default.fileExists(atPath: "/.nofollow"), "no /.nofollow on this macOS"))
        func testTheRootAliasNofollowIsNotWalked() throws {
            var calls = 0
            let result = DiskSpaceReader.children(of: URL(fileURLWithPath: "/"), isCancelled: { calls += 1; return calls > 3 })
            let alias = try #require(result.children.first { $0.name == ".nofollow" })
            #expect(alias.isDirectory)
            #expect(alias.entries == 0, Comment(rawValue: "walked into the alias -- a 512-entry checkpoint would have cancelled inside it"))
            #expect(alias.allocatedBytes == 0)
        }

        @Test
        func testASymlinkIsNeverFollowed() throws {
            let child = tempDir.appendingPathComponent("withSymlink")
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            let outside = tempDir.appendingPathComponent("outside.bin")
            try Data(count: 5_000_000).write(to: outside)
            try FileManager.default.createSymbolicLink(
                at: child.appendingPathComponent("link.bin"), withDestinationURL: outside
            )

            let result = DiskSpaceReader.children(of: tempDir)
            let withSymlink = try #require(result.children.first { $0.name == "withSymlink" })
            #expect(withSymlink.allocatedBytes != nil)
            #expect(withSymlink.allocatedBytes! < 1_000_000, Comment(rawValue: "the 5 MB symlink target must not be counted"))
        }

        @Test
        func testAnUnreadableChildIsLockedWithNilBytesNotZero() throws {
            let locked = tempDir.appendingPathComponent("locked")
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            try Data(count: 100).write(to: locked.appendingPathComponent("hidden.bin"))
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

            let result = DiskSpaceReader.children(of: tempDir)
            let child = try #require(result.children.first { $0.name == "locked" })
            #expect(!(child.readable))
            #expect(child.allocatedBytes == nil)
            #expect(child.apparentBytes == nil)
        }

        @Test
        func testCancellationMidWalkReturnsAPartialResultFlagged() throws {
            let first = tempDir.appendingPathComponent("aFirst")
            try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
            for index in 0..<700 {
                try Data(count: 10).write(to: first.appendingPathComponent("f\(index).bin"))
            }
            let second = tempDir.appendingPathComponent("bSecond")
            try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
            try Data(count: 10).write(to: second.appendingPathComponent("g.bin"))

            // False on the first (pre-child) check, true on every check after -- lands the
            // cancellation inside `aFirst`'s own 512-entry checkpoint, never reaching `bSecond`.
            var callCount = 0
            let isCancelled: () -> Bool = {
                callCount += 1
                return callCount > 1
            }

            let result = DiskSpaceReader.children(of: tempDir, isCancelled: isCancelled)
            #expect(result.cancelled)
            #expect(result.sizedCount < result.totalCount)
            #expect(result.children.count == 1, Comment(rawValue: "the children already sized are kept"))
            #expect(result.children[0].name == "aFirst")
        }
    }
}
