import Foundation

/// Packet framing: `header (1 byte) || chunk`.
///
/// The top bit of the header says that more fragments of the same message follow, the low 7 bits are the channel:
/// - `0`: broadcast frames (encrypted with the group key).
/// - `1...126`: session id / unicast channel.
/// - `127`: plaintext handshake frames.
public enum Framing {
    public static let broadcastChannel: UInt8 = 0
    public static let handshakeChannel: UInt8 = 127
    public static let maxSessionChannel: UInt8 = 126
    /// BLE default MTU (23) minus the ATT header (3).
    public static let minPacket = 20
    /// Upper bound of a reassembled message.
    public static let maxMessage = 64 * 1024

    static let moreBit: UInt8 = 0x80
    static let channelMask: UInt8 = 0x7f

    /// Splits `message` into packets of at most `maxPacket` bytes (header included) for `channel`.
    public static func fragment(channel: UInt8, message: Data, maxPacket: Int) -> [Data] {
        let ch = channel & channelMask
        let chunk = max(maxPacket, minPacket) - 1
        if message.isEmpty { return [Data([ch])] }
        var packets: [Data] = []
        var offset = message.startIndex
        while offset < message.endIndex {
            let end = min(offset + chunk, message.endIndex)
            let more: UInt8 = end < message.endIndex ? moreBit : 0
            var packet = Data(capacity: (end - offset) + 1)
            packet.append(ch | more)
            packet.append(message[offset..<end])
            packets.append(packet)
            offset = end
        }
        return packets
    }

    /// Peeks at the channel of a packet without consuming it.
    public static func channel(of packet: Data) -> UInt8? {
        packet.first.map { $0 & channelMask }
    }
}

public enum FramingError: Error, Equatable {
    case empty
    case tooLarge(UInt8)
}

/// Reassembles messages from packets, independently per channel.
public struct Reassembler {
    private var partial: [UInt8: Data] = [:]

    public init() {}

    /// Feeds one packet. Returns `(channel, message)` when the packet completes a message.
    public mutating func push(_ packet: Data) throws -> (channel: UInt8, message: Data)? {
        guard let header = packet.first else { throw FramingError.empty }
        let channel = header & Framing.channelMask
        let more = (header & Framing.moreBit) != 0
        var buffer = partial[channel] ?? Data()
        let chunk = packet.dropFirst()
        if buffer.count + chunk.count > Framing.maxMessage {
            partial.removeValue(forKey: channel)
            throw FramingError.tooLarge(channel)
        }
        buffer.append(chunk)
        if more {
            partial[channel] = buffer
            return nil
        }
        partial.removeValue(forKey: channel)
        return (channel, buffer)
    }

    /// Drops a partially received message of `channel`.
    public mutating func reset(_ channel: UInt8) {
        partial.removeValue(forKey: channel)
    }
}
