import Foundation
import IOKit

/// SPEC.md §5.3.5. One block storage device's cumulative counters and what it is.
///
/// The §5.3 provider sums every device into one flat sample on purpose (§6.4). This is the
/// same registry walk kept per device, read at 1 Hz for the Disks tile's detail, so an
/// external Thunderbolt drive is visible as itself rather than as a share of one number.
public struct StorageDevice: Sendable, Codable, Equatable {
    /// `disk0`. The whole-disk BSD name from the driver's `IOMedia` child; `nil` when the
    /// driver has no media attached (an empty card reader).
    public let bsdName: String?
    /// `Device Characteristics`' `Product Name`, trimmed. `nil` when absent.
    public let productName: String?
    /// `Protocol Characteristics`' `Physical Interconnect`, e.g. `Apple Fabric`, `USB`.
    public let interconnect: String?
    /// `Protocol Characteristics`' `Physical Interconnect Location`: `Internal`, `External`
    /// or `File` (a mounted disk image).
    public let location: String?
    public let bytesRead: UInt64
    public let bytesWritten: UInt64

    public init(
        bsdName: String?, productName: String?, interconnect: String?, location: String?,
        bytesRead: UInt64, bytesWritten: UInt64
    ) {
        self.bsdName = bsdName
        self.productName = productName
        self.interconnect = interconnect
        self.location = location
        self.bytesRead = bytesRead
        self.bytesWritten = bytesWritten
    }

    /// Stable across samples for one attached device; what the rate arithmetic keys on.
    public var identity: String {
        bsdName ?? "\(productName ?? "device")|\(interconnect ?? "")|\(location ?? "")"
    }

    /// The name a tile shows: the product, else the BSD name, else a plain word.
    public var displayName: String {
        if let productName, !productName.isEmpty { return productName }
        return bsdName ?? "Disk"
    }

    /// `nil` when the registry does not say, so "unknown" is never drawn as "internal".
    public var isExternal: Bool? {
        guard let location else { return nil }
        if location.caseInsensitiveCompare("External") == .orderedSame { return true }
        if location.caseInsensitiveCompare("Internal") == .orderedSame { return false }
        return nil
    }

    public var isDiskImage: Bool {
        location?.caseInsensitiveCompare("File") == .orderedSame
    }

    /// §5.3.5: a driver with no whole-disk media under it is a slot with nothing in it,
    /// such as the second reference machine's built-in card reader with no card. It is
    /// still read, so the probe shows it, and it is not a device anyone has attached.
    public var hasMedia: Bool {
        bsdName != nil
    }
}

/// One device's throughput over one interval.
public struct StorageDeviceRate: Sendable, Codable, Equatable {
    public let device: StorageDevice
    public let readBytesPerSecond: Double
    public let writeBytesPerSecond: Double

    public init(device: StorageDevice, readBytesPerSecond: Double, writeBytesPerSecond: Double) {
        self.device = device
        self.readBytesPerSecond = readBytesPerSecond
        self.writeBytesPerSecond = writeBytesPerSecond
    }

    public var totalBytesPerSecond: Double { readBytesPerSecond + writeBytesPerSecond }
}

/// SPEC.md §5.3.5 -- **public** (interface) / **uncertain** (keys), the same tags as §5.3.1.
public enum StorageDeviceReader {
    /// How many ancestors to search for the two characteristics dictionaries. The driver's
    /// own parent carries them on every device observed; the margin covers USB bridges.
    static let ancestorDepth = 6

    /// Every `IOBlockStorageDriver` with a `Statistics` dictionary. `nil` when the registry
    /// cannot be walked at all; an empty array is not returned for "no disks".
    public static func readDevices() -> [StorageDevice]? {
        guard let matching = IOServiceMatching("IOBlockStorageDriver") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var devices: [StorageDevice] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let statistics = dictionary(service, "Statistics") else { continue }

            let device = ancestorDictionary(service, "Device Characteristics")
            let transport = ancestorDictionary(service, "Protocol Characteristics")
            devices.append(StorageDevice(
                bsdName: childBSDName(service),
                productName: (device?["Product Name"] as? String).flatMap(trimmed),
                interconnect: (transport?["Physical Interconnect"] as? String).flatMap(trimmed),
                location: (transport?["Physical Interconnect Location"] as? String).flatMap(trimmed),
                bytesRead: (statistics["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0,
                bytesWritten: (statistics["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            ))
        }
        guard !devices.isEmpty else { return nil }
        return devices
    }

    /// Pure: per-device rates from two readings. A device present in only one reading, or
    /// whose counter went backwards (unplugged and replaced, §5.0.4), is left out for this
    /// interval rather than reported with a nonsense rate. A driver with no media is not a
    /// device and never gets a row. Busiest first.
    public static func rates(previous: [StorageDevice], current: [StorageDevice], seconds: Double) -> [StorageDeviceRate] {
        guard seconds > 0 else { return [] }
        var before: [String: StorageDevice] = [:]
        for device in previous { before[device.identity] = device }

        var result: [StorageDeviceRate] = []
        for device in current where device.hasMedia {
            guard let earlier = before[device.identity],
                  device.bytesRead >= earlier.bytesRead,
                  device.bytesWritten >= earlier.bytesWritten
            else { continue }
            result.append(StorageDeviceRate(
                device: device,
                readBytesPerSecond: Double(device.bytesRead - earlier.bytesRead) / seconds,
                writeBytesPerSecond: Double(device.bytesWritten - earlier.bytesWritten) / seconds
            ))
        }
        return result.sorted {
            if $0.totalBytesPerSecond != $1.totalBytesPerSecond {
                return $0.totalBytesPerSecond > $1.totalBytesPerSecond
            }
            return $0.device.identity < $1.device.identity
        }
    }

    static func trimmed(_ text: String) -> String? {
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func dictionary(_ entry: io_registry_entry_t, _ key: String) -> [String: Any]? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
    }

    /// `key` on the nearest ancestor that has it. Each parent is released before the next
    /// is fetched; the starting entry belongs to the caller and is never released here.
    private static func ancestorDictionary(_ entry: io_registry_entry_t, _ key: String) -> [String: Any]? {
        if let own = dictionary(entry, key) { return own }
        var current = entry
        var owned: io_registry_entry_t = 0
        defer { if owned != 0 { IOObjectRelease(owned) } }

        for _ in 0..<ancestorDepth {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, "IOService", &parent) == KERN_SUCCESS, parent != 0 else {
                return nil
            }
            if owned != 0 { IOObjectRelease(owned) }
            owned = parent
            current = parent
            if let found = dictionary(parent, key) { return found }
        }
        return nil
    }

    /// The whole-disk `IOMedia` directly under the driver. `nil` when the driver has no
    /// media, which is also how `DiskProvider` tells a device from an empty slot.
    static func childBSDName(_ entry: io_registry_entry_t) -> String? {
        var child: io_registry_entry_t = 0
        guard IORegistryEntryGetChildEntry(entry, "IOService", &child) == KERN_SUCCESS, child != 0 else {
            return nil
        }
        defer { IOObjectRelease(child) }
        let name = IORegistryEntryCreateCFProperty(child, "BSD Name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
        return name.flatMap(trimmed)
    }
}
