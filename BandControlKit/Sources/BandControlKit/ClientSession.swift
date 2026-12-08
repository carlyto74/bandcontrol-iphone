import Foundation

public let protocolVersion: UInt32 = 1

public enum ClientEvent: Equatable, Sendable {
    /// Packets to write to the server.
    case send([Data])
    case authenticated(session: UInt8, serverName: String)
    case message(ServerMessage)
}

public enum ClientError: Error, Equatable, Sendable {
    case authFailed(AuthFailure)
    case badServerProof
    case protocolViolation(String)
    case notReady
}

/// Sans-IO client side of the session protocol.
/// Mirrors `crates/bandcontrol-proto/src/client.rs` and `android/core/.../ClientSession.kt`.
public final class ClientSession {
    private enum Phase {
        case new
        case awaitChallenge
        case awaitWelcome(session: UInt8, sealer: Sealer, opener: Opener, serverName: String)
        case ready(session: UInt8, sealer: Sealer, opener: Opener, group: BroadcastOpener)
        case failed
    }

    private let authKey: AuthKey
    private let name: String
    private let clientNonce: Data
    private let maxPacket: Int
    private var reassembler = Reassembler()
    private var phase: Phase = .new

    public init(secret: PairingSecret, name: String, maxPacket: Int = Framing.minPacket, clientNonce: Data? = nil) {
        self.authKey = AuthKey(secret: secret)
        self.name = name
        self.maxPacket = max(maxPacket, Framing.minPacket)
        if let clientNonce, clientNonce.count == BandCrypto.nonceLength {
            self.clientNonce = Data(clientNonce)
        } else {
            self.clientNonce = Data((0..<BandCrypto.nonceLength).map { _ in UInt8.random(in: 0...255) })
        }
    }

    public var isReady: Bool {
        if case .ready = phase { return true }
        return false
    }

    public var session: UInt8? {
        switch phase {
        case let .awaitWelcome(session, _, _, _), let .ready(session, _, _, _):
            return session
        default:
            return nil
        }
    }

    /// Packets of the initial `Hello`.
    public func hello() -> [Data] {
        phase = .awaitChallenge
        let msg = Handshake.hello(Hello(
            version: protocolVersion,
            clientNonce: clientNonce,
            maxPacket: UInt32(clamping: maxPacket),
            clientName: name
        ))
        return Framing.fragment(channel: Framing.handshakeChannel, message: msg.encoded(), maxPacket: maxPacket)
    }

    /// Encrypts and fragments a command.
    public func send(_ msg: ClientMessage) throws -> [Data] {
        guard case .ready(let session, var sealer, let opener, let group) = phase else {
            throw ClientError.notReady
        }
        guard let frame = try? sealer.seal(msg.encoded()) else {
            phase = .failed
            throw ClientError.protocolViolation("counter exhausted")
        }
        phase = .ready(session: session, sealer: sealer, opener: opener, group: group)
        return Framing.fragment(channel: session, message: frame, maxPacket: maxPacket)
    }

    /// Handles a packet notified by the server. Errors are fatal for the session.
    public func receive(_ packet: Data) throws -> [ClientEvent] {
        guard let channel = Framing.channel(of: packet) else {
            return []
        }
        let wanted: Bool
        switch phase {
        case .awaitChallenge:
            wanted = (channel == Framing.handshakeChannel)
        case let .awaitWelcome(session, _, _, _):
            wanted = (channel == session)
        case let .ready(session, _, _, _):
            wanted = (channel == session || channel == Framing.broadcastChannel)
        case .new, .failed:
            wanted = false
        }
        guard wanted else { return [] }

        let message: Data
        do {
            guard let completed = try reassembler.push(packet) else {
                return []
            }
            message = completed.message
        } catch {
            if channel == Framing.broadcastChannel || channel == Framing.handshakeChannel {
                return []
            }
            return try fail(.protocolViolation("oversized message"))
        }

        switch channel {
        case Framing.handshakeChannel:
            return try onHandshake(message)
        case Framing.broadcastChannel:
            return onBroadcast(message)
        case 1...Framing.maxSessionChannel:
            return try onUnicast(message)
        default:
            return []
        }
    }

    private func fail<T>(_ error: ClientError) throws -> T {
        phase = .failed
        throw error
    }

    private func onHandshake(_ message: Data) throws -> [ClientEvent] {
        // Other clients' handshakes may be visible on broadcast transports; ignore anything not addressed to us.
        guard let hs = try? Handshake(protobuf: message) else {
            return []
        }
        switch hs {
        case let .challenge(c) where c.clientNonce == clientNonce:
            return try onChallenge(c)
        case let .failed(nonce, reason) where nonce == clientNonce:
            return try fail(.authFailed(reason))
        default:
            return []
        }
    }

    private func onChallenge(_ c: Challenge) throws -> [ClientEvent] {
        guard (1...UInt32(Framing.maxSessionChannel)).contains(c.sessionID) else {
            return try fail(.protocolViolation("invalid session id"))
        }
        let session = UInt8(c.sessionID)
        guard c.serverNonce.count == BandCrypto.nonceLength else {
            return try fail(.badServerProof)
        }
        guard authKey.verifyServerProof(
            clientNonce: clientNonce, serverNonce: c.serverNonce, session: session, proof: c.serverProof
        ) else {
            return try fail(.badServerProof)
        }
        let proof = authKey.clientProof(clientNonce: clientNonce, serverNonce: c.serverNonce, session: session)
        let (s2c, c2s) = authKey.sessionKeys(clientNonce: clientNonce, serverNonce: c.serverNonce)
        reassembler.reset(session)
        phase = .awaitWelcome(
            session: session,
            sealer: Sealer(key: c2s),
            opener: Opener(key: s2c),
            serverName: c.serverName
        )
        let auth = Handshake.auth(clientProof: proof)
        return [.send(Framing.fragment(channel: Framing.handshakeChannel, message: auth.encoded(), maxPacket: maxPacket))]
    }

    private func onUnicast(_ message: Data) throws -> [ClientEvent] {
        switch phase {
        case .awaitWelcome(let session, let sealer, var opener, let serverName):
            phase = .failed
            guard let plaintext = try? opener.open(message) else {
                return try fail(.protocolViolation("unicast frame failed authentication"))
            }
            guard let msg = try? ServerMessage(protobuf: plaintext) else {
                return try fail(.protocolViolation("malformed server message"))
            }
            guard case let .welcome(groupKey) = msg else {
                return try fail(.protocolViolation("expected welcome"))
            }
            guard groupKey.count == BandCrypto.keyLength else {
                return try fail(.protocolViolation("invalid group key"))
            }
            reassembler.reset(Framing.broadcastChannel)
            phase = .ready(
                session: session,
                sealer: sealer,
                opener: opener,
                group: BroadcastOpener(key: groupKey)
            )
            return [.authenticated(session: session, serverName: serverName)]

        case .ready(let session, let sealer, var opener, let group):
            phase = .failed
            guard let plaintext = try? opener.open(message) else {
                return try fail(.protocolViolation("unicast frame failed authentication"))
            }
            guard let msg = try? ServerMessage(protobuf: plaintext) else {
                return try fail(.protocolViolation("malformed server message"))
            }
            phase = .ready(session: session, sealer: sealer, opener: opener, group: group)
            return Self.messageEvent(msg)

        default:
            return []
        }
    }

    private func onBroadcast(_ message: Data) -> [ClientEvent] {
        guard case .ready(let session, let sealer, let opener, var group) = phase else {
            return []
        }
        // Broadcast frames can be truncated when we started listening mid-message; drop them silently.
        guard let plaintext = try? group.open(message) else {
            return []
        }
        phase = .ready(session: session, sealer: sealer, opener: opener, group: group)
        guard let msg = try? ServerMessage(protobuf: plaintext) else {
            return []
        }
        return Self.messageEvent(msg)
    }

    private static func messageEvent(_ msg: ServerMessage) -> [ClientEvent] {
        switch msg {
        case .unknown, .welcome:
            return []
        default:
            return [.message(msg)]
        }
    }
}
