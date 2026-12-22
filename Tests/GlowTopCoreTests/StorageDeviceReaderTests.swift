import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// SPEC.md §5.3.5, §13.5 item 13.
    final class StorageDeviceReaderTests {
        private func device(
            _ bsd: String?, product: String? = nil, interconnect: String? = nil, location: String? = nil,
            read: UInt64, written: UInt64
        ) -> StorageDevice {
            StorageDevice(
                bsdName: bsd, productName: product, interconnect: interconnect, location: location,
                bytesRead: read, bytesWritten: written
            )
        }

        @Test
        func testRatesPerDeviceBusiestFirst() throws {
            let previous = [
                device("disk0", product: "APPLE SSD", location: "Internal", read: 1_000, written: 2_000),
                device("disk4", product: "Fast Drive", location: "External", read: 0, written: 0),
            ]
            let current = [
                device("disk0", product: "APPLE SSD", location: "Internal", read: 3_000, written: 2_000),
                device("disk4", product: "Fast Drive", location: "External", read: 40_000, written: 8_000),
            ]

            let rates = StorageDeviceReader.rates(previous: previous, current: current, seconds: 2)

            #expect(rates.map(\.device.bsdName) == ["disk4", "disk0"])
            #expect(rates[0].readBytesPerSecond == 20_000)
            #expect(rates[0].writeBytesPerSecond == 4_000)
            #expect(rates[1].readBytesPerSecond == 1_000)
            #expect(rates[1].writeBytesPerSecond == 0)
        }

        /// §5.0.4: a device plugged in this interval has no earlier counter, and one whose
        /// counter went backwards was replaced. Neither gets a rate this interval.
        @Test
        func testNewAndResetDevicesAreLeftOutForOneInterval() throws {
            let previous = [device("disk0", read: 5_000, written: 5_000), device("disk4", read: 9_000, written: 0)]
            let current = [
                device("disk0", read: 6_000, written: 5_000),
                device("disk4", read: 100, written: 0),
                device("disk5", read: 700, written: 700),
            ]

            let rates = StorageDeviceReader.rates(previous: previous, current: current, seconds: 1)

            #expect(rates.map(\.device.bsdName) == ["disk0"])
        }

        /// The second reference machine's own three drivers (recon of 2026-12-22): the card
        /// reader has no card in it, so it has no BSD name, and it is not a device.
        @Test
        func testADriverWithNoMediaGetsNoRow() throws {
            let previous = [
                device("disk0", product: "APPLE SSD AP1024Z", interconnect: "Apple Fabric", location: "Internal",
                       read: 52_756_328_448, written: 815_401_340_928),
                device(nil, product: "Built In SDXC Reader", interconnect: "Secure Digital", location: "Internal",
                       read: 0, written: 0),
                device("disk4", product: "SANDISK SSD", interconnect: "USB", location: "External",
                       read: 9_798_164_480, written: 3_854_410_240),
            ]
            #expect(previous.map(\.hasMedia) == [true, false, true])

            let rates = StorageDeviceReader.rates(previous: previous, current: previous, seconds: 1)

            #expect(rates.map(\.device.displayName) == ["APPLE SSD AP1024Z", "SANDISK SSD"])
            #expect(DiskProvider.deviceCount(drivers: 3, withMedia: 2) == 2)
            #expect(DiskProvider.deviceCount(drivers: 3, withMedia: 0) == 3, "media unreadable: the drivers, as before")
        }

        @Test
        func testZeroIntervalYieldsNoRates() throws {
            let devices = [device("disk0", read: 1, written: 1)]
            #expect(StorageDeviceReader.rates(previous: devices, current: devices, seconds: 0).isEmpty)
        }

        /// Equal rates keep a stable order, so a list does not shuffle between ticks.
        @Test
        func testEqualRatesOrderByIdentity() throws {
            let previous = [device("disk4", read: 0, written: 0), device("disk0", read: 0, written: 0)]
            let current = [device("disk4", read: 0, written: 0), device("disk0", read: 0, written: 0)]

            let rates = StorageDeviceReader.rates(previous: previous, current: current, seconds: 1)

            #expect(rates.map(\.device.bsdName) == ["disk0", "disk4"])
        }

        @Test
        func testInternalExternalAndUnknown() throws {
            #expect(device("disk0", location: "Internal", read: 0, written: 0).isExternal == false)
            #expect(device("disk4", location: "External", read: 0, written: 0).isExternal == true)
            // The registry not saying is "unknown", never drawn as internal.
            #expect(device("disk9", read: 0, written: 0).isExternal == nil)
            #expect(device("disk7", location: "File", read: 0, written: 0).isExternal == nil)
            #expect(device("disk7", location: "File", read: 0, written: 0).isDiskImage)
        }

        @Test
        func testDisplayNameAndIdentityFallBack() throws {
            #expect(device("disk0", product: "APPLE SSD", read: 0, written: 0).displayName == "APPLE SSD")
            #expect(device("disk0", read: 0, written: 0).displayName == "disk0")
            #expect(device(nil, read: 0, written: 0).displayName == "Disk")
            #expect(device("disk0", product: "APPLE SSD", read: 0, written: 0).identity == "disk0")
            #expect(device(nil, product: "Reader", interconnect: "USB", location: "External", read: 0, written: 0)
                .identity == "Reader|USB|External")
        }

        @Test
        func testTrimming() throws {
            #expect(StorageDeviceReader.trimmed("  APPLE SSD AP1024Z  ") == "APPLE SSD AP1024Z")
            #expect(StorageDeviceReader.trimmed("   ") == nil)
        }

        /// Whatever this machine has, a successful read is a non-empty list with distinct
        /// identities; a failed one is `nil`, never an empty array.
        @Test
        func testLiveReadIsInternallyConsistent() throws {
            guard let devices = StorageDeviceReader.readDevices() else { return }
            #expect(!devices.isEmpty)
            let named = devices.compactMap(\.bsdName)
            #expect(Set(named).count == named.count)
        }
    }
}
