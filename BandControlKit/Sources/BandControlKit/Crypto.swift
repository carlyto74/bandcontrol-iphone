import CryptoKit
import Foundation

/// Key derivation, proofs and AEAD, identical to `crates/bandcontrol-proto/src/crypto.rs`.
///
/// ```text
/// auth_key     = HKDF-SHA256(ikm = secret, salt = "bandcontrol/v1", info = "auth")
/// service_uuid = HKDF-SHA256(ikm = secret, salt = "bandcontrol/v1", info = "service-uuid")[..16], as UUIDv8
/// server_proof = HMAC-SHA256(auth_key, "server" || client_nonce || server_nonce || session_id)
/// client_proof = HMAC-SHA256(auth_key, "client" || client_nonce || server_nonce || session_id)
/// s2c / c2s    = HKDF-SHA256(ikm = auth_key, salt = client_nonce || server_nonce, info = "s2c" / "c2s")
/// ```
/// ChaCha20-Poly1305, nonce = `counter (u64 LE) || 0u32`, output = `ciphertext || tag` (no nonce prefix).
/// Unicast counters are implicit; broadcast frames carry the counter as a LEB128 prefix.
public enum BandCrypto {
    public static let nonceLength = 16
    public static let keyLength = 32
    static let salt = Data("bandcontrol/v1".utf8)

    static func hkdf(_ ikm: Data, salt: Data, info: String, count: Int) -> Data {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm), salt: salt, info: Data(info.utf8), outputByteCount: count
        ).withUnsafeBytes { Data($0) }
    }

    /// Service UUID bytes (big endian) derived from the pairing secret.
    public static func serviceUUIDBytes(_ secret: PairingSecret) -> Data {
        var uuid = hkdf(secret.bytes, salt: salt, info: "service-uuid", count: 16)
        uuid[6] = (uuid[6] & 0x0f) | 0x80 // version 8
        uuid[8] = (uuid[8] & 0x3f) | 0x80 // RFC 4122 variant
        return uuid
    }

    /// Lower case `8-4-4-4-12` form, usable with `CBUUID(string:)`.
    public static func serviceUUIDString(_ secret: PairingSecret) -> String {
        let hex = serviceUUIDBytes(secret).map { String(format: "%02x", $0) }.joined()
        let c = Array(hex)
        return [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(c[$0]) }.joined(separator: "-")
    }

    /// Fixed GATT characteristic for client → server packets (write / write without response).
    public static let rxCharacteristicUUID = "b4d00001-7e1c-4f2b-9a5e-3c1d2b6f8a01"
    /// Fixed GATT characteristic for server → client packets (notify).
    public static let txCharacteristicUUID = "b4d00002-7e1c-4f2b-9a5e-3c1d2b6f8a01"
}

/// Long term key derived from the pairing secret.
public struct AuthKey: Sendable {
    let key: SymmetricKey

    public init(secret: PairingSecret) {
        key = SymmetricKey(data: BandCrypto.hkdf(secret.bytes, salt: BandCrypto.salt, info: "auth", count: 32))
    }

    private func proofInput(_ role: String, _ clientNonce: Data, _ serverNonce: Data, _ session: UInt8) -> Data {
        var input = Data(role.utf8)
        input.append(clientNonce)
        input.append(serverNonce)
        input.append(session)
        return input
    }

    public func serverProof(clientNonce: Data, serverNonce: Data, session: UInt8) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: proofInput("server", clientNonce, serverNonce, session), using: key))
    }

    public func clientProof(clientNonce: Data, serverNonce: Data, session: UInt8) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: proofInput("client", clientNonce, serverNonce, session), using: key))
    }

    /// Constant time verification of a server proof.
    public func verifyServerProof(clientNonce: Data, serverNonce: Data, session: UInt8, proof: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(
            proof, authenticating: proofInput("server", clientNonce, serverNonce, session), using: key
        )
    }

    /// Directional session keys `(serverToClient, clientToServer)`.
    public func sessionKeys(clientNonce: Data, serverNonce: Data) -> (s2c: Data, c2s: Data) {
        let ikm = key.withUnsafeBytes { Data($0) }
        let salt = clientNonce + serverNonce
        return (BandCrypto.hkdf(ikm, salt: salt, info: "s2c", count: 32),
                BandCrypto.hkdf(ikm, salt: salt, info: "c2s", count: 32))
    }
}

public enum CryptoError: Error, Equatable {
    case decrypt
    case malformed
    case counterExhausted
}

enum AEAD {
    static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var bytes = Data(count: 12)
        withUnsafeBytes(of: counter.littleEndian) { bytes.replaceSubrange(0..<8, with: $0) }
        // 12 bytes is always a valid ChaChaPoly nonce.
        return try! ChaChaPoly.Nonce(data: bytes)
    }

    static func seal(_ plaintext: Data, key: SymmetricKey, counter: UInt64) -> Data {
        // Sealing with a valid key and nonce cannot fail.
        let box = try! ChaChaPoly.seal(plaintext, using: key, nonce: nonce(counter))
        return box.ciphertext + box.tag
    }

    static func open(_ frame: Data, key: SymmetricKey, counter: UInt64) throws -> Data {
        guard frame.count >= 16 else { throw CryptoError.decrypt }
        let frame = Data(frame)
        do {
            let box = try ChaChaPoly.SealedBox(
                nonce: nonce(counter), ciphertext: frame.prefix(frame.count - 16), tag: frame.suffix(16)
            )
            return try ChaChaPoly.open(box, using: key)
        } catch {
            throw CryptoError.decrypt
        }
    }
}

/// Seals unicast messages with an implicit counter.
public struct Sealer {
    private let key: SymmetricKey
    private(set) var counter: UInt64 = 0

    public init(key: Data) { self.key = SymmetricKey(data: key) }

    public mutating func seal(_ plaintext: Data) throws -> Data {
        guard counter < .max else { throw CryptoError.counterExhausted }
        defer { counter += 1 }
        return AEAD.seal(plaintext, key: key, counter: counter)
    }
}

/// Opens unicast messages with an implicit counter.
public struct Opener {
    private let key: SymmetricKey
    private(set) var counter: UInt64 = 0

    public init(key: Data) { self.key = SymmetricKey(data: key) }

    public mutating func open(_ frame: Data) throws -> Data {
        let plaintext = try AEAD.open(frame, key: key, counter: counter)
        guard counter < .max else { throw CryptoError.counterExhausted }
        counter += 1
        return plaintext
    }
}

/// Seals broadcast frames: `leb128(counter) || ciphertext || tag` (used by tests / simulators).
public struct BroadcastSealer {
    private let key: SymmetricKey
    private var counter: UInt64 = 0

    public init(key: Data) { self.key = SymmetricKey(data: key) }

    public mutating func seal(_ plaintext: Data) throws -> Data {
        guard counter < .max else { throw CryptoError.counterExhausted }
        defer { counter += 1 }
        var w = ProtoWriter()
        w.varint(counter)
        return w.data + AEAD.seal(plaintext, key: key, counter: counter)
    }
}

/// Opens broadcast frames, rejecting counters that are not strictly increasing (replay protection, gaps allowed).
public struct BroadcastOpener {
    private let key: SymmetricKey
    private var next: UInt64 = 0

    public init(key: Data) { self.key = SymmetricKey(data: key) }

    public mutating func open(_ frame: Data) throws -> Data {
        var reader = ProtoReader(frame)
        guard let counter = try? reader.readVarint() else { throw CryptoError.malformed }
        guard counter >= next else { throw CryptoError.decrypt }
        var w = ProtoWriter()
        w.varint(counter)
        let plaintext = try AEAD.open(Data(frame.dropFirst(w.data.count)), key: key, counter: counter)
        guard counter < .max else { throw CryptoError.counterExhausted }
        next = counter + 1
        return plaintext
    }
}
