import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §14.4's override store: `LaunchdOverrides.read` in isolation, then
    /// `LaunchdReader.read(sources:overrides:)`'s "the store wins" rule end to end.
    final class LaunchdOverridesTests {
        private var tempDir: URL!

        init() throws {
            tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("LaunchdOverridesTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: tempDir)
        }

        private func writePlist(_ contents: String, name: String) -> URL {
            let url = tempDir.appendingPathComponent(name)
            try! contents.data(using: .utf8)!.write(to: url)
            return url
        }

        private static let flatDictionaryPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>com.glowtop.disabled-in-store</key><true/>
            <key>com.glowtop.enabled-in-store</key><false/>
        </dict>
        </plist>
        """

        @Test
        func testFixtureStoreDecodesTrueAndFalse() throws {
            let url = writePlist(Self.flatDictionaryPlist, name: "disabled.501.plist")
            let (overrides, note) = LaunchdOverrides.read(uid: 501, storeURL: url)
            #expect(overrides["com.glowtop.disabled-in-store"] == true)
            #expect(overrides["com.glowtop.enabled-in-store"] == false)
            #expect(note == nil)
        }

        @Test
        func testAbsentStoreYieldsEmptyOverridesAndANote() throws {
            let missing = tempDir.appendingPathComponent("does-not-exist.plist")
            let (overrides, note) = LaunchdOverrides.read(uid: 501, storeURL: missing)
            #expect(overrides.isEmpty)
            #expect(note == LaunchdOverrides.unreadableNote)
        }

        @Test
        func testNonDictionaryPlistYieldsEmptyOverridesAndANote() throws {
            let url = writePlist("this is not a plist", name: "broken.501.plist")
            let (overrides, note) = LaunchdOverrides.read(uid: 501, storeURL: url)
            #expect(overrides.isEmpty)
            #expect(note == LaunchdOverrides.unreadableNote)
        }

        /// The store's `true` flips a job with **no** `Disabled` key to `enabled == false`.
        @Test
        func testStoreTrueFlipsAJobWithNoDisabledKeyToDisabled() throws {
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Label</key><string>com.glowtop.store-disabled</string>
                <key>Program</key><string>/usr/bin/true</string>
            </dict>
            </plist>
            """
            _ = writePlist(plist, name: "job.plist")
            let inventory = LaunchdReader.read(
                sources: [(tempDir, "Launch Agent")],
                overrides: ["com.glowtop.store-disabled": true]
            )
            #expect(inventory.jobs[0].enabled == false)
        }

        /// The store's `false` overrides a plist that **has** `Disabled: true` -- the direction
        /// that proves "store wins", not merely "store agrees with the plist".
        @Test
        func testStoreFalseOverridesAPlistDisabledTrue() throws {
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Label</key><string>com.glowtop.plist-disabled</string>
                <key>Program</key><string>/usr/bin/true</string>
                <key>Disabled</key><true/>
            </dict>
            </plist>
            """
            _ = writePlist(plist, name: "job.plist")
            let inventory = LaunchdReader.read(
                sources: [(tempDir, "Launch Agent")],
                overrides: ["com.glowtop.plist-disabled": false]
            )
            #expect(inventory.jobs[0].enabled == true)
        }

        /// A label absent from the store falls back to the plist's own `Disabled` key --
        /// `LaunchdReaderTests`' existing cases keep passing because this is the default path.
        @Test
        func testLabelAbsentFromStoreFallsBackToPlistKey() throws {
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Label</key><string>com.glowtop.not-in-store</string>
                <key>Program</key><string>/usr/bin/true</string>
                <key>Disabled</key><true/>
            </dict>
            </plist>
            """
            _ = writePlist(plist, name: "job.plist")
            let inventory = LaunchdReader.read(
                sources: [(tempDir, "Launch Agent")],
                overrides: ["com.glowtop.some-other-label": true]
            )
            #expect(inventory.jobs[0].enabled == false)
        }

        /// The real store path, read as-is: either it decodes (this Mac has one, §14.4's recon)
        /// or the read reports the note -- recorded either way, not asserted to be one or the other.
        @Test
        func testRealStorePathEitherDecodesOrReportsTheNote() throws {
            let (overrides, note) = LaunchdOverrides.read()
            if let note {
                #expect(note == LaunchdOverrides.unreadableNote)
                #expect(overrides.isEmpty)
            } else {
                #expect(note == nil)
            }
        }
    }
}
