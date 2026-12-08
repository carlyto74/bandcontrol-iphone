import Foundation
import Testing
@testable import BandControlKit

private func hexToData(_ hex: String) -> Data {
    var data = Data(capacity: hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        let byte = UInt8(hex[index..<next], radix: 16)!
        data.append(byte)
        index = next
    }
    return data
}

private func dataToHex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

private struct Vectors: Decodable {
    struct PairingVec: Decodable {
        let secret: String
        let code: String
        let display_code: String
        let name: String
        let url: String
        let service_uuid: String
    }

    struct ProofsVec: Decodable {
        let secret: String
        let client_nonce: String
        let server_nonce: String
        let session_id: UInt8
        let server_proof: String
        let client_proof: String
        let s2c: String
        let c2s: String
    }

    struct AEADVec: Decodable {
        struct UnicastVec: Decodable {
            let plaintext: String
            let ciphertext: String
        }
        struct BroadcastVec: Decodable {
            let counter: UInt64
            let plaintext: String
            let frame: String
        }
        let key: String
        let unicast: [UnicastVec]
        let broadcast: [BroadcastVec]
    }

    struct FramingVec: Decodable {
        let channel: UInt8
        let max_packet: Int
        let message: String
        let packets: [String]
    }

    struct MetersVec: Decodable {
        struct EncodeVec: Decodable {
            let peak: Float
            let byte: UInt8
        }
        struct DecodeVec: Decodable {
            let byte: UInt8
            let db: Float?
        }
        let encode: [EncodeVec]
        let decode: [DecodeVec]
    }

    struct SessionVec: Decodable {
        struct HandshakeStep: Decodable {
            struct EventVec: Decodable {
                struct AuthInfo: Decodable {
                    let session: UInt8
                    let server_name: String
                }
                let authenticated: AuthInfo?
                let message: String?
            }
            let client: [String]
            let server: [String]
            let events: [EventVec]
        }
        struct CommandVec: Decodable {
            let message: String
            let packets: [String]
        }
        let secret: String
        let client_name: String
        let client_nonce: String
        let max_packet: Int
        let handshake: [HandshakeStep]
        let server_packets: [String]
        let messages: [String]
        let commands: [CommandVec]
    }

    let pairing: [PairingVec]
    let proofs: ProofsVec
    let aead: AEADVec
    let framing: [FramingVec]
    let meters: MetersVec
    let session: SessionVec
}

private func loadVectors() throws -> Vectors {
    guard let url = Bundle.module.url(forResource: "test-vectors", withExtension: "json") else {
        throw NSError(domain: "VectorsTests", code: 1)
    }
    let data = try Data(contentsOf: url)
    return try JSONDecoder().decode(Vectors.self, from: data)
}

@Suite("BandControl Official Test Vectors")
struct VectorsTests {
    @Test("Pairing secrets, Base32, URLs and service UUID v8")
    func testPairing() throws {
        let vectors = try loadVectors()
        for v in vectors.pairing {
            let secretBytes = hexToData(v.secret)
            let s1 = try PairingSecret(bytes: secretBytes)
            #expect(s1.code == v.code)
            #expect(s1.displayCode == v.display_code)

            let s2 = try PairingSecret(code: v.code)
            #expect(s2 == s1)
            let s3 = try PairingSecret(code: v.display_code.lowercased())
            #expect(s3 == s1)

            #expect(BandCrypto.serviceUUIDString(s1) == v.service_uuid)

            let info = PairingInfo(secret: s1, name: v.name)
            #expect(info.url == v.url)
            let parsed = try PairingInfo(url: v.url)
            #expect(parsed == info)
        }
    }

    @Test("HKDF session keys and HMAC proofs")
    func testProofs() throws {
        let v = try loadVectors().proofs
        let secret = try PairingSecret(bytes: hexToData(v.secret))
        let auth = AuthKey(secret: secret)
        let clientNonce = hexToData(v.client_nonce)
        let serverNonce = hexToData(v.server_nonce)

        let sp = auth.serverProof(clientNonce: clientNonce, serverNonce: serverNonce, session: v.session_id)
        #expect(dataToHex(sp) == v.server_proof)
        #expect(auth.verifyServerProof(clientNonce: clientNonce, serverNonce: serverNonce, session: v.session_id, proof: sp))

        let cp = auth.clientProof(clientNonce: clientNonce, serverNonce: serverNonce, session: v.session_id)
        #expect(dataToHex(cp) == v.client_proof)

        let keys = auth.sessionKeys(clientNonce: clientNonce, serverNonce: serverNonce)
        #expect(dataToHex(keys.s2c) == v.s2c)
        #expect(dataToHex(keys.c2s) == v.c2s)
    }

    @Test("ChaCha20-Poly1305 unicast & broadcast AEAD + replay protection")
    func testAEAD() throws {
        let v = try loadVectors().aead
        let key = hexToData(v.key)

        var sealer = Sealer(key: key)
        var opener = Opener(key: key)
        for u in v.unicast {
            let pt = hexToData(u.plaintext)
            let ct = try sealer.seal(pt)
            #expect(dataToHex(ct) == u.ciphertext)
            let opened = try opener.open(ct)
            #expect(opened == pt)
        }

        var bOpener = BroadcastOpener(key: key)
        for b in v.broadcast {
            let frame = hexToData(b.frame)
            let pt = hexToData(b.plaintext)
            let opened = try bOpener.open(frame)
            #expect(opened == pt)
            // Replay of the same frame must fail.
            #expect(throws: CryptoError.decrypt) {
                _ = try bOpener.open(frame)
            }
        }
    }

    @Test("Packet fragmentation and reassembly")
    func testFraming() throws {
        let vectors = try loadVectors().framing
        for v in vectors {
            let message = hexToData(v.message)
            let packets = Framing.fragment(channel: v.channel, message: message, maxPacket: v.max_packet)
            #expect(packets.map(dataToHex) == v.packets)

            var reassembler = Reassembler()
            var completed: (channel: UInt8, message: Data)?
            for p in packets {
                completed = try reassembler.push(p)
            }
            #expect(completed?.channel == v.channel)
            #expect(completed?.message == message)
        }
    }

    @Test("Meter level encoding and decoding")
    func testMeters() throws {
        let v = try loadVectors().meters
        for e in v.encode {
            #expect(MeterLevel.encode(e.peak) == e.byte)
        }
        for d in v.decode {
            #expect(MeterLevel.decode(d.byte) == d.db)
        }
    }

    @Test("Recorded full session: handshake, state, transport, gains, meters and commands")
    func testSession() throws {
        let v = try loadVectors().session
        let secret = try PairingSecret(bytes: hexToData(v.secret))
        let client = ClientSession(
            secret: secret,
            name: v.client_name,
            maxPacket: v.max_packet,
            clientNonce: hexToData(v.client_nonce)
        )

        var clientPackets = client.hello()
        for step in v.handshake {
            #expect(clientPackets.map(dataToHex) == step.client)
            var nextClientPackets: [Data] = []
            var stepEvents: [ClientEvent] = []
            for sp in step.server {
                let events = try client.receive(hexToData(sp))
                for ev in events {
                    if case let .send(pkts) = ev {
                        nextClientPackets.append(contentsOf: pkts)
                    } else {
                        stepEvents.append(ev)
                    }
                }
            }
            #expect(stepEvents.count == step.events.count)
            for (actual, expected) in zip(stepEvents, step.events) {
                if let auth = expected.authenticated {
                    #expect(actual == .authenticated(session: auth.session, serverName: auth.server_name))
                }
            }
            clientPackets = nextClientPackets
        }
        #expect(client.isReady)

        var decodedMessages: [ServerMessage] = []
        for sp in v.server_packets {
            let events = try client.receive(hexToData(sp))
            for ev in events {
                if case let .message(m) = ev {
                    decodedMessages.append(m)
                }
            }
        }
        #expect(decodedMessages.count == v.messages.count)
        for (msg, expectedHex) in zip(decodedMessages, v.messages) {
            // Re-encoding the decoded Swift struct must produce the exact canonical protobuf bytes!
            #expect(dataToHex(msg.encoded()) == expectedHex)
        }

        for cmd in v.commands {
            let msgBytes = hexToData(cmd.message)
            let decodedCmd = try ClientMessage(protobuf: msgBytes)
            #expect(decodedCmd.encoded() == msgBytes)
            let packets = try client.send(decodedCmd)
            #expect(packets.map(dataToHex) == cmd.packets)
        }
    }

    @Test("TCP framing round-trip with recorded session over connected socket pair")
    func testTcpLoopbackSession() throws {
        let v = try loadVectors().session
        let secret = try PairingSecret(bytes: hexToData(v.secret))

        var fds: [Int32] = [-1, -1]
        #expect(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        let clientFD = fds[0]
        let serverFD = fds[1]

        // Fake server thread replaying the recorded server packets with u16 big-endian length framing
        let serverDone = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            defer {
                Darwin.close(serverFD)
                serverDone.signal()
            }
            func readPkt() -> Data? {
                var lb = [UInt8](repeating: 0, count: 2)
                guard Darwin.recv(serverFD, &lb, 2, MSG_WAITALL) == 2 else { return nil }
                let n = Int(lb[0]) << 8 | Int(lb[1])
                var buf = [UInt8](repeating: 0, count: n)
                guard Darwin.recv(serverFD, &buf, n, MSG_WAITALL) == n else { return nil }
                return Data(buf)
            }
            func writePkt(_ d: Data) {
                var frame = Data([UInt8(d.count >> 8), UInt8(d.count & 0xff)])
                frame.append(d)
                _ = frame.withUnsafeBytes { Darwin.send(serverFD, $0.baseAddress!, frame.count, 0) }
            }

            for step in v.handshake {
                for _ in step.client { _ = readPkt() }
                for sp in step.server { writePkt(hexToData(sp)) }
            }
            for sp in v.server_packets { writePkt(hexToData(sp)) }
        }

        let link = TcpLink(connectedSocket: clientFD, maxPacket: v.max_packet)
        defer { link.close() }

        let client = ClientSession(
            secret: secret,
            name: v.client_name,
            maxPacket: v.max_packet,
            clientNonce: hexToData(v.client_nonce)
        )
        try link.send(client.hello())

        var receivedMessages: [ServerMessage] = []
        while receivedMessages.count < v.messages.count {
            let pkt = try link.receivePacket()
            for ev in try client.receive(pkt) {
                switch ev {
                case let .send(pkts): try link.send(pkts)
                case let .message(m): receivedMessages.append(m)
                case .authenticated: break
                }
            }
        }
        #expect(client.isReady)
        #expect(receivedMessages.count == 4)
        _ = serverDone.wait(timeout: .now() + 2.0)
    }
}
