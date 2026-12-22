import Foundation
import IOKit

/// The System Management Controller's key-read wire format. SPEC.md §5.11.1 -- **private**.
///
/// `IOServiceOpen` and `IOConnectCallStructMethod` are public IOKit calls; the selector, the
/// 80-byte structure and every key name are not in any public header. This mirrors the C
/// `SMCKeyData_t` field for field. Swift embeds a nested struct at its *size*, not its
/// stride, so `keyInfo` (9 bytes) is followed by an explicit `padding` word to land `result`
/// at byte 40, where the C layout puts it. `layoutIsValid` proves the layout before any call
/// is made with it.
struct SMCKeyData {
    struct Version {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    struct PowerLimit {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }

    typealias Bytes = (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    )

    var key: UInt32 = 0
    var vers = Version()
    var pLimitData = PowerLimit()
    var keyInfo = KeyInfo()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: Bytes = (
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    )

    /// The offsets the kernel expects. A toolchain that laid this struct out differently
    /// would make every call read garbage, so the reader refuses to call at all.
    static let layoutIsValid: Bool =
        MemoryLayout<SMCKeyData>.size == 80
        && MemoryLayout<SMCKeyData>.offset(of: \.keyInfo) == 28
        && MemoryLayout<SMCKeyData>.offset(of: \.result) == 40
        && MemoryLayout<SMCKeyData>.offset(of: \.data8) == 42
        && MemoryLayout<SMCKeyData>.offset(of: \.data32) == 44
        && MemoryLayout<SMCKeyData>.offset(of: \.bytes) == 48
}

/// One open connection to `AppleSMC`, read-only. A class so the connection closes exactly
/// once, in `deinit`; `@unchecked Sendable` because the only state is an immutable port and
/// the readers that hold it are used from one actor at a time (§5.0.1).
final class SMCConnection: @unchecked Sendable {
    /// `kSMCHandleYPCEvent`: the one selector the user client answers.
    private static let selector: UInt32 = 2
    private static let readBytesCommand: UInt8 = 5
    private static let readKeyInfoCommand: UInt8 = 9

    private let connection: io_connect_t

    /// `nil` under §13.7.3's blackout, when no `AppleSMC` service exists, or when it refuses
    /// to open. Never throws, never traps.
    init?() {
        guard !PrivateAPI.disabled, SMCKeyData.layoutIsValid else { return nil }
        guard let matching = IOServiceMatching("AppleSMC") else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var opened: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &opened) == KERN_SUCCESS, opened != 0 else {
            return nil
        }
        connection = opened
    }

    deinit {
        IOServiceClose(connection)
    }

    /// One key's type and raw bytes, or `nil` when the key is absent or the call fails.
    func read(_ key: String) -> (type: String, bytes: [UInt8])? {
        guard let code = Self.fourCharacterCode(key) else { return nil }

        var infoRequest = SMCKeyData()
        infoRequest.key = code
        infoRequest.data8 = Self.readKeyInfoCommand
        guard let info = call(infoRequest) else { return nil }
        let size = Int(info.keyInfo.dataSize)
        guard size > 0, size <= 32 else { return nil }

        var readRequest = SMCKeyData()
        readRequest.key = code
        readRequest.keyInfo.dataSize = info.keyInfo.dataSize
        readRequest.data8 = Self.readBytesCommand
        guard let value = call(readRequest) else { return nil }

        let all = withUnsafeBytes(of: value.bytes) { Array($0) }
        return (Self.typeName(info.keyInfo.dataType), Array(all.prefix(size)))
    }

    private func call(_ request: SMCKeyData) -> SMCKeyData? {
        var input = request
        var output = SMCKeyData()
        var outputSize = MemoryLayout<SMCKeyData>.stride
        let status = IOConnectCallStructMethod(
            connection, Self.selector, &input, MemoryLayout<SMCKeyData>.stride, &output, &outputSize
        )
        // `result` is the controller's own status byte: zero is success, anything else
        // (0x84 "key not found" most often) is a refusal that leaves `bytes` meaningless.
        guard status == KERN_SUCCESS, output.result == 0 else { return nil }
        return output
    }

    /// `"FNum"` -> `0x464E756D`. Keys are exactly four ASCII bytes.
    static func fourCharacterCode(_ key: String) -> UInt32? {
        let bytes = Array(key.utf8)
        guard bytes.count == 4 else { return nil }
        return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    /// The inverse, for a key's data type: `0x666C7420` -> `"flt "`.
    static func typeName(_ code: UInt32) -> String {
        let bytes = [UInt8(truncatingIfNeeded: code >> 24), UInt8(truncatingIfNeeded: code >> 16),
                     UInt8(truncatingIfNeeded: code >> 8), UInt8(truncatingIfNeeded: code)]
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The numeric types the fan keys use. `flt ` is a little-endian 32-bit float (Apple
    /// Silicon); `fpe2` is big-endian unsigned 14.2 fixed point (Intel-era controllers);
    /// the `ui` types are big-endian unsigned integers. Anything else is not a number this
    /// reader understands, and reads as `nil` rather than being guessed at.
    static func decodeNumber(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "flt ":
            guard bytes.count == 4 else { return nil }
            let bits = UInt32(truncatingIfNeeded: bigEndian(bytes.reversed()))
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil
        case "fpe2":
            guard bytes.count == 2 else { return nil }
            return Double(bigEndian(bytes)) / 4
        case "ui8 ":
            guard bytes.count == 1 else { return nil }
            return Double(bigEndian(bytes))
        case "ui16":
            guard bytes.count == 2 else { return nil }
            return Double(bigEndian(bytes))
        case "ui32":
            guard bytes.count == 4 else { return nil }
            return Double(bigEndian(bytes))
        default:
            return nil
        }
    }

    /// Most significant byte first. Callers bound the length to four bytes.
    static func bigEndian(_ bytes: [UInt8]) -> UInt64 {
        var value: UInt64 = 0
        for byte in bytes {
            value = (value << 8) | UInt64(byte)
        }
        return value
    }

    func number(_ key: String) -> Double? {
        guard let value = read(key) else { return nil }
        return Self.decodeNumber(type: value.type, bytes: value.bytes)
    }
}
