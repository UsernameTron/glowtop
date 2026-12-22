import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// §14.3's scan, from fixture bundles written into a temp directory -- no real
    /// `/Applications` or `~/Applications` read by any test here (override O-6, precedent
    /// `LaunchdReaderTests.swift:10`).
    final class InstalledAppsReaderTests {
        private var tempDir: URL!

        init() throws {
            tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("InstalledAppsReaderTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: tempDir)
        }

        private func makeBundle(at url: URL, infoPlist: [String: Any]?) throws {
            let contents = url.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let plistURL = contents.appendingPathComponent("Info.plist")
            if let infoPlist {
                let data = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
                try data.write(to: plistURL)
            } else {
                try Data("this is not a plist".utf8).write(to: plistURL)
            }
        }

        @Test
        func testAppAtReadsNameVersionAndIdentifierFromAWellFormedInfoPlist() throws {
            let url = tempDir.appendingPathComponent("Fixture.app")
            try makeBundle(at: url, infoPlist: [
                "CFBundleShortVersionString": "1.2.3",
                "CFBundleIdentifier": "com.example.fixture",
                "CFBundleName": "Fixture",
            ])
            let app = InstalledAppsReader.app(at: url)
            #expect(!(app.isUnparseable))
            #expect(app.version == "1.2.3")
            #expect(app.bundleIdentifier == "com.example.fixture")
            #expect(app.name == "Fixture")
        }

        @Test
        func testAMalformedInfoPlistYieldsAnUnparseableRowNotOmission() throws {
            let url = tempDir.appendingPathComponent("Broken.app")
            try makeBundle(at: url, infoPlist: nil)
            try Data(count: 128).write(to: url.appendingPathComponent("Contents/payload.bin"))

            let app = InstalledAppsReader.app(at: url)
            #expect(app.isUnparseable)
            #expect(app.bundleIdentifier == "Unparseable")
            #expect(app.name == "Broken") // folder-stem fallback, §5.5.1's rule
            // APPS-04: size is still computed even though the plist failed.
            #expect(app.allocatedBytes != nil)
            #expect(app.allocatedBytes ?? 0 > 0)
        }

        @Test
        func testAllocatedSizeSumsRegularFilesUnderTheBundle() throws {
            let url = tempDir.appendingPathComponent("Sized.app")
            let contents = url.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            for (index, size) in [100, 200, 300].enumerated() {
                try Data(count: size).write(to: contents.appendingPathComponent("file\(index).bin"))
            }
            // A symlink inside the bundle pointing outside it, to a file large enough that
            // double-counting it would be unmistakable -- must not be double-counted.
            let outside = tempDir.appendingPathComponent("outside.bin")
            try Data(count: 5_000_000).write(to: outside)
            try FileManager.default.createSymbolicLink(
                at: contents.appendingPathComponent("link.bin"), withDestinationURL: outside
            )

            let total = InstalledAppsReader.allocatedSize(of: url)
            #expect(total != nil)
            // Allocated size rounds each file up to a filesystem block, so three small files sum
            // to a few blocks, not their 600-byte logical total -- the assertion is a generous
            // ceiling, not the exact block count, so it is not filesystem-specific.
            #expect(total ?? 0 > 0)
            #expect(total ?? 0 < 1_000_000, Comment(rawValue: "the 5 MB symlink target must not be counted"))
        }

        @Test
        func testAllocatedSizeReturnsNilWhenCancelledMidWalk() throws {
            let url = tempDir.appendingPathComponent("Big.app")
            let resources = url.appendingPathComponent("Contents/Resources")
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            for index in 0..<513 {
                try Data(count: 0).write(to: resources.appendingPathComponent("f\(index).bin"))
            }
            let result = InstalledAppsReader.allocatedSize(of: url, isCancelled: { true })
            #expect(result == nil)
        }

        @Test
        func testBundleURLsFindsOneLevelDeepAndFollowsSymlinks() throws {
            let root = tempDir.appendingPathComponent("Root")
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Plain.app/Contents"), withIntermediateDirectories: true
            )
            let sub = root.appendingPathComponent("SubFolder")
            try FileManager.default.createDirectory(
                at: sub.appendingPathComponent("Nested.app/Contents"), withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: sub.appendingPathComponent("TooDeep/Ghost.app/Contents"), withIntermediateDirectories: true
            )
            let real = tempDir.appendingPathComponent("RealTarget.app")
            try FileManager.default.createDirectory(at: real.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("Linked.app"), withDestinationURL: real
            )

            let (urls, unreadable) = InstalledAppsReader.bundleURLs(under: [root])
            #expect(unreadable.isEmpty)
            let names = Set(urls.map(\.lastPathComponent))
            #expect(names.contains("Plain.app"))
            #expect(names.contains("Nested.app"))
            #expect(names.contains("RealTarget.app"), Comment(rawValue: "symlink should resolve to its real target"))
            #expect(!(names.contains("Ghost.app")), Comment(rawValue: "two levels deep must not be found"))
        }

        @Test
        func testUnreadableRootProducesNoRowsAndAFooterNote() throws {
            let missing = tempDir.appendingPathComponent("DoesNotExist")
            let (urls, unreadable) = InstalledAppsReader.bundleURLs(under: [missing])
            #expect(urls.isEmpty)
            #expect(unreadable == [missing.path])
        }

        @Test
        func testArchitectureNamesMapsTheTwoKnownConstants() throws {
            // A `Bundle` stub is not constructible without a real executable (finding F-16), so
            // this asserts the mapping directly against `NSBundle.h`'s two raw values, plus an
            // unknown third value dropped.
            let numbers: [NSNumber] = [
                NSNumber(value: 0x0100000c), // NSBundleExecutableArchitectureARM64
                NSNumber(value: 0x01000007), // NSBundleExecutableArchitectureX86_64
                NSNumber(value: 0x00000001), // unknown -- dropped
            ]
            #expect(InstalledAppsReader.architectureNames(from: numbers) == ["arm64", "x86_64"])
        }
    }
}
