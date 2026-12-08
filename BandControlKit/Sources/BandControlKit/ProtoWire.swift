import Foundation

/// Minimal protobuf (proto3) wire format, enough for `bandcontrol.proto`.
///
/// Encoding follows prost's (the Rust reference) byte for byte: fields in number order, proto3 defaults omitted,
/// `optional` and oneof fields emitted whenever set, repeated scalars packed. Decoding accepts packed and unpacked
/// repeated scalars and skips unknown fields, as the protocol's compatibility rules require.
public enum ProtoError: Error, Equatable {
    case truncated
    case malformedVarint
    case invalidWireType(UInt8)
    case invalidUTF8
}

struct ProtoWriter {
    private(set) var data = Data()

    mutating func varint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8(truncatingIfNeeded: v) | 0x80)
            v >>= 7
        }
        data.append(UInt8(v))
    }

    private mutating func tag(_ field: Int, _ wire: UInt8) {
        varint(UInt64(field) << 3 | UInt64(wire))
    }

    // Singular proto3 fields: omitted when equal to the default value.
    mutating func uint32(_ field: Int, _ value: UInt32) {
        if value != 0 { optUInt32(field, value) }
    }

    mutating func bool(_ field: Int, _ value: Bool) {
        if value { optBool(field, value) }
    }

    mutating func float(_ field: Int, _ value: Float) {
        if value != 0 { optFloat(field, value) }
    }

    mutating func bytes(_ field: Int, _ value: Data) {
        if !value.isEmpty { forceBytes(field, value) }
    }

    mutating func string(_ field: Int, _ value: String) {
        bytes(field, Data(value.utf8))
    }

    // `optional` / oneof fields: emitted whenever present.
    mutating func optUInt32(_ field: Int, _ value: UInt32?) {
        guard let value else { return }
        tag(field, 0)
        varint(UInt64(value))
    }

    mutating func optBool(_ field: Int, _ value: Bool?) {
        guard let value else { return }
        tag(field, 0)
        varint(value ? 1 : 0)
    }

    mutating func optFloat(_ field: Int, _ value: Float?) {
        guard let value else { return }
        tag(field, 5)
        withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
    }

    /// Length delimited field, always emitted (sub-messages, oneof variants).
    mutating func forceBytes(_ field: Int, _ value: Data) {
        tag(field, 2)
        varint(UInt64(value.count))
        data.append(value)
    }

    mutating func message(_ field: Int, _ value: Data) {
        forceBytes(field, value)
    }

    mutating func packedUInt32(_ field: Int, _ values: [UInt32]) {
        guard !values.isEmpty else { return }
        var inner = ProtoWriter()
        for v in values { inner.varint(UInt64(v)) }
        forceBytes(field, inner.data)
    }
}

enum ProtoValue {
    case varint(UInt64)
    case fixed64(UInt64)
    case bytes(Data)
    case fixed32(UInt32)

    var uint32: UInt32 {
        switch self {
        case let .varint(v): return UInt32(truncatingIfNeeded: v)
        case let .fixed32(v): return v
        case let .fixed64(v): return UInt32(truncatingIfNeeded: v)
        case .bytes: return 0
        }
    }

    var bool: Bool { uint32 != 0 }

    var float: Float {
        if case let .fixed32(v) = self { return Float(bitPattern: v) }
        return 0
    }

    var data: Data {
        if case let .bytes(d) = self { return d }
        return Data()
    }

    func string() throws -> String {
        guard let s = String(data: data, encoding: .utf8) else { throw ProtoError.invalidUTF8 }
        return s
    }

    /// Repeated uint32, packed (bytes) or not (single varint).
    func uint32s() throws -> [UInt32] {
        switch self {
        case let .bytes(d):
            var reader = ProtoReader(d)
            var out: [UInt32] = []
            while !reader.isAtEnd { out.append(UInt32(truncatingIfNeeded: try reader.readVarint())) }
            return out
        default:
            return [uint32]
        }
    }
}

struct ProtoReader {
    private let bytes: [UInt8]
    private var cursor = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    var isAtEnd: Bool { cursor >= bytes.count }

    mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard cursor < bytes.count else { throw ProtoError.truncated }
            guard shift < 64 else { throw ProtoError.malformedVarint }
            let byte = bytes[cursor]
            cursor += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
    }

    private mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, cursor + count <= bytes.count else { throw ProtoError.truncated }
        defer { cursor += count }
        return bytes[cursor..<(cursor + count)]
    }

    mutating func next() throws -> (field: Int, value: ProtoValue)? {
        guard !isAtEnd else { return nil }
        let tag = try readVarint()
        let field = Int(truncatingIfNeeded: tag >> 3)
        switch UInt8(tag & 7) {
        case 0:
            return (field, .varint(try readVarint()))
        case 1:
            let b = try take(8)
            return (field, .fixed64(b.reversed().reduce(0) { $0 << 8 | UInt64($1) }))
        case 2:
            let length = try readVarint()
            guard length <= UInt64(bytes.count) else { throw ProtoError.truncated }
            return (field, .bytes(Data(try take(Int(length)))))
        case 5:
            let b = try take(4)
            return (field, .fixed32(b.reversed().reduce(0) { $0 << 8 | UInt32($1) }))
        case let wire:
            throw ProtoError.invalidWireType(wire)
        }
    }

    /// Iterates over all fields of `data`.
    static func forEach(_ data: Data, _ body: (Int, ProtoValue) throws -> Void) throws {
        var reader = ProtoReader(data)
        while let (field, value) = try reader.next() {
            try body(field, value)
        }
    }
}
