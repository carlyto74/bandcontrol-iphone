import Foundation

/// The 16 byte secret every paired phone knows, shown as 26 characters of RFC 4648 base32 (no padding).
public struct PairingSecret: Equatable, Hashable, Sendable, CustomStringConvertible {
    public static let length = 16
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)

    public let bytes: Data

    public init(bytes: Data) throws {
        guard bytes.count == Self.length else { throw PairingError.invalidCode }
        self.bytes = Data(bytes)
    }

    /// Parses a code, ignoring case, whitespace and dashes (strict base32: canonical trailing bits).
    public init(code: String) throws {
        let normalized = code.unicodeScalars
            .filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0)) }
            .map { UInt8(ascii: $0) }
            .map { ($0 >= 97 && $0 <= 122) ? $0 - 32 : $0 }
        guard normalized.count == 26 else { throw PairingError.invalidCode }
        var acc: UInt32 = 0
        var bits = 0
        var out = Data()
        for c in normalized {
            guard let v = Self.alphabet.firstIndex(of: c) else { throw PairingError.invalidCode }
            acc = (acc << 5) | UInt32(v)
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8(truncatingIfNeeded: acc >> UInt32(bits)))
            }
            acc &= (1 << UInt32(bits)) - 1
        }
        guard acc == 0, out.count == Self.length else { throw PairingError.invalidCode }
        bytes = out
    }

    /// 26 characters of base32.
    public var code: String {
        var out = [UInt8]()
        var acc: UInt32 = 0
        var bits = 0
        for b in bytes {
            acc = (acc << 8) | UInt32(b)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(Self.alphabet[Int((acc >> UInt32(bits)) & 31)])
            }
            acc &= (1 << UInt32(bits)) - 1
        }
        if bits > 0 { out.append(Self.alphabet[Int((acc << UInt32(5 - bits)) & 31)]) }
        return String(decoding: out, as: UTF8.self)
    }

    /// Human friendly code: groups of 4 characters separated by dashes.
    public var displayCode: String {
        let chars = Array(code)
        return stride(from: 0, to: chars.count, by: 4)
            .map { String(chars[$0..<min($0 + 4, chars.count)]) }
            .joined(separator: "-")
    }

    public var description: String { "PairingSecret(..)" }
}

public enum PairingError: Error, Equatable {
    case invalidCode
    case invalidURL
}

/// Contents of the pairing QR code: `bandcontrol://pair?s=<code>&n=<name>[&t=host:port]`.
public struct PairingInfo: Equatable, Hashable, Sendable {
    static let prefix = "bandcontrol://pair?"

    public var secret: PairingSecret
    /// Computer name shown in the app.
    public var name: String
    /// Development extension: connect over TCP to `host:port` instead of Bluetooth.
    public var tcp: String?

    public init(secret: PairingSecret, name: String, tcp: String? = nil) {
        self.secret = secret
        self.name = name
        self.tcp = tcp
    }

    public init(url: String) throws {
        guard url.hasPrefix(Self.prefix) else { throw PairingError.invalidURL }
        var secret: PairingSecret?
        var name = ""
        var tcp: String?
        for pair in url.dropFirst(Self.prefix.count).split(separator: "&", omittingEmptySubsequences: false) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = parts[0]
            let value = parts.count > 1 ? String(parts[1]) : ""
            switch key {
            case "s": secret = try PairingSecret(code: value)
            case "n": name = try Self.percentDecode(value)
            case "t": tcp = try Self.percentDecode(value)
            default: break
            }
        }
        guard let secret else { throw PairingError.invalidURL }
        self.init(secret: secret, name: name, tcp: tcp)
    }

    public var url: String {
        var s = "\(Self.prefix)s=\(secret.code)&n=\(Self.percentEncode(name))"
        if let tcp { s += "&t=\(Self.percentEncode(tcp))" }
        return s
    }

    static func percentEncode(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            let c = Character(Unicode.Scalar(b))
            if (b < 0x80 && (c.isLetter || c.isNumber)) || "-._~".utf8.contains(b) {
                out.append(c)
            } else {
                out += String(format: "%%%02X", b)
            }
        }
        return out
    }

    static func percentDecode(_ s: String) throws -> String {
        var out = [UInt8]()
        var it = Array(s.utf8).makeIterator()
        while let b = it.next() {
            switch b {
            case UInt8(ascii: "%"):
                guard let hi = it.next().flatMap(Self.hex), let lo = it.next().flatMap(Self.hex) else {
                    throw PairingError.invalidURL
                }
                out.append(hi << 4 | lo)
            case UInt8(ascii: "+"): out.append(UInt8(ascii: " "))
            default: out.append(b)
            }
        }
        guard let str = String(bytes: out, encoding: .utf8) else { throw PairingError.invalidURL }
        return str
    }

    private static func hex(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: return nil
        }
    }
}
