import Foundation
import IOKit

nonisolated enum SMCError: LocalizedError {
    case unavailable
    case io(String, kern_return_t)
    case firmware(String, UInt8)
    case invalidValue(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "这台 Mac 未提供可访问的 AppleSMC 接口。"
        case let .io(key, result): "无法访问 \(key)（IOKit \(String(UInt32(bitPattern: result), radix: 16))）。"
        case let .firmware(key, result): "SMC 拒绝了 \(key) 操作（0x\(String(result, radix: 16))）。"
        case .invalidValue(let key): "SMC 返回了无法识别的 \(key) 数据。"
        }
    }
}

// AppleSMC's 80-byte user-client request, shared by the app and the privileged tool.
// See https://github.com/agoodkind/macos-smc-fan/blob/main/docs/research.md#iokit-communication
nonisolated final class AppleSMC {
    struct Key {
        let name: String
        let code: UInt32
        let size: Int
        let type: UInt32
    }

    private enum Packet {
        static let size = 80
        static let keySize = 28
        static let keyType = 32
        static let result = 40
        static let command = 42
        static let payload = 48
    }

    private let connection: io_connect_t

    init() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw SMCError.unavailable }
        defer { IOObjectRelease(service) }

        var connection: io_connect_t = 0
        let result = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard result == kIOReturnSuccess else { throw SMCError.io("AppleSMC", result) }
        self.connection = connection
    }

    deinit { IOServiceClose(connection) }

    func key(_ name: String) throws -> Key {
        let code = Self.fourCC(name)
        let response = try call(name, code: code, command: 9)
        let size = Int(Self.word(response, at: Packet.keySize))
        guard (1...32).contains(size) else { throw SMCError.invalidValue(name) }
        return Key(name: name, code: code, size: size, type: Self.word(response, at: Packet.keyType))
    }

    func optionalKey(_ name: String) throws -> Key? {
        do {
            return try key(name)
        } catch SMCError.firmware(_, 0x84) {
            return nil
        }
    }

    func read(_ key: Key) throws -> Double {
        let response = try call(key.name, code: key.code, command: 5, size: key.size)
        let bytes = Array(response[Packet.payload ..< Packet.payload + key.size])
        return try Self.decode(bytes, key: key)
    }

    func write(_ value: Int, to key: Key) throws {
        let bytes = try Self.encode(value, key: key)
        _ = try call(key.name, code: key.code, command: 6, size: key.size, bytes: bytes)
    }

    static func decode(_ bytes: [UInt8], key: Key) throws -> Double {
        let value: Double
        switch (key.type, bytes.count) {
        case (fourCC("flt "), 4):
            value = Double(Float(bitPattern: word(bytes, at: 0)))
        case (fourCC("fpe2"), 2):
            value = Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case (fourCC("ui8 "), 1), (fourCC("ui16"), 2), (fourCC("ui32"), 4):
            value = Double(bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        default:
            throw SMCError.invalidValue(key.name)
        }
        guard value.isFinite, value >= 0 else { throw SMCError.invalidValue(key.name) }
        return value
    }

    static func encode(_ value: Int, key: Key) throws -> [UInt8] {
        switch (key.type, key.size) {
        case (fourCC("flt "), 4):
            guard let rpm = Float(exactly: value), rpm >= 0 else { break }
            return withUnsafeBytes(of: rpm.bitPattern.littleEndian) { Array($0) }
        case (fourCC("fpe2"), 2):
            guard (0...Int(UInt16.max / 4)).contains(value) else { break }
            return withUnsafeBytes(of: UInt16(value * 4).bigEndian) { Array($0) }
        case (fourCC("ui8 "), 1):
            if let byte = UInt8(exactly: value) { return [byte] }
        case (fourCC("ui16"), 2):
            if let word = UInt16(exactly: value) {
                return withUnsafeBytes(of: word.bigEndian) { Array($0) }
            }
        default:
            break
        }
        throw SMCError.invalidValue(key.name)
    }

    static func fourCC(_ name: String) -> UInt32 {
        name.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func word(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    private func call(_ name: String, code: UInt32, command: UInt8, size: Int = 0, bytes: [UInt8] = []) throws -> [UInt8] {
        var input = [UInt8](repeating: 0, count: Packet.size)
        input.withUnsafeMutableBytes { buffer in
            buffer.storeBytes(of: code.littleEndian, as: UInt32.self)
            buffer.storeBytes(of: UInt32(size).littleEndian, toByteOffset: Packet.keySize, as: UInt32.self)
        }
        input[Packet.command] = command
        input.replaceSubrange(Packet.payload ..< Packet.payload + bytes.count, with: bytes)

        var output = [UInt8](repeating: 0, count: Packet.size)
        var outputSize = Packet.size
        let result = input.withUnsafeBytes { request in
            output.withUnsafeMutableBytes { response in
                IOConnectCallStructMethod(connection, 2, request.baseAddress, request.count, response.baseAddress, &outputSize)
            }
        }
        guard result == kIOReturnSuccess else { throw SMCError.io(name, result) }
        guard outputSize == Packet.size else { throw SMCError.invalidValue(name) }
        guard output[Packet.result] == 0 else { throw SMCError.firmware(name, output[Packet.result]) }
        return output
    }
}
