import Foundation
import Darwin

public enum TcpLinkError: Error, CustomStringConvertible {
    case invalidAddress(String)
    case connectionFailed(String)
    case closed
    case packetTooLarge(Int)

    public var description: String {
        switch self {
        case let .invalidAddress(a): return "Adresse TCP invalide : \(a)"
        case let .connectionFailed(m): return "Échec de connexion TCP : \(m)"
        case .closed: return "Connexion TCP fermée"
        case let .packetTooLarge(n): return "Paquet trop grand : \(n) octets"
        }
    }
}

/// TCP transport for development and tests: every packet is prefixed with a big-endian `UInt16` length.
/// Matches `crates/bandcontrol-server/src/tcp.rs` and `android/core/.../TcpLink.kt`.
public final class TcpLink: @unchecked Sendable {
    public let maxPacket: Int
    private var fd: Int32
    private let writeLock = NSLock()

    public init(host: String, port: UInt16, maxPacket: Int = 512) throws {
        self.maxPacket = maxPacket
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP

        var res: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &res)
        guard status == 0, let first = res else {
            throw TcpLinkError.connectionFailed("\(host):\(port) (getaddrinfo=\(status))")
        }
        defer { freeaddrinfo(res) }

        var connectedFD: Int32 = -1
        var ptr: UnsafeMutablePointer<addrinfo>? = first
        while let info = ptr?.pointee {
            let s = socket(info.ai_family, info.ai_socktype, info.ai_protocol)
            if s >= 0 {
                var one: Int32 = 1
                setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
                if Darwin.connect(s, info.ai_addr, info.ai_addrlen) == 0 {
                    connectedFD = s
                    break
                }
                Darwin.close(s)
            }
            ptr = info.ai_next
        }
        guard connectedFD >= 0 else {
            throw TcpLinkError.connectionFailed("Impossible de joindre \(host):\(port)")
        }
        self.fd = connectedFD
    }

    /// Wraps an already connected socket or pipe descriptor (for tests).
    public init(connectedSocket fd: Int32, maxPacket: Int = 512) {
        self.fd = fd
        self.maxPacket = maxPacket
    }

    public convenience init(address: String, maxPacket: Int = 512) throws {
        guard let colon = address.lastIndex(of: ":"),
              let port = UInt16(address[address.index(after: colon)...]) else {
            throw TcpLinkError.invalidAddress(address)
        }
        let host = String(address[..<colon])
        guard !host.isEmpty else { throw TcpLinkError.invalidAddress(address) }
        try self.init(host: host, port: port, maxPacket: maxPacket)
    }

    deinit {
        close()
    }

    public func send(_ packet: Data) throws {
        guard packet.count <= Int(UInt16.max) else {
            throw TcpLinkError.packetTooLarge(packet.count)
        }
        var frame = Data(capacity: 2 + packet.count)
        let len = UInt16(packet.count).bigEndian
        withUnsafeBytes(of: len) { frame.append(contentsOf: $0) }
        frame.append(packet)

        writeLock.lock()
        defer { writeLock.unlock() }
        try writeAll(frame)
    }

    public func send(_ packets: [Data]) throws {
        for p in packets {
            try send(p)
        }
    }

    /// Blocking read of the next length-prefixed packet.
    public func receivePacket() throws -> Data {
        let lenBytes = try readExact(2)
        let length = Int(lenBytes[0]) << 8 | Int(lenBytes[1])
        if length == 0 { return Data() }
        return try readExact(length)
    }

    public func close() {
        writeLock.lock()
        defer { writeLock.unlock() }
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
            fd = -1
        }
    }

    private func readExact(_ count: Int) throws -> Data {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let n = data.withUnsafeMutableBytes { buf -> Int in
                guard let base = buf.baseAddress else { return -1 }
                return Darwin.recv(fd, base.advanced(by: offset), count - offset, 0)
            }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { throw TcpLinkError.closed }
            offset += n
        }
        return data
    }

    private func writeAll(_ data: Data) throws {
        var offset = 0
        while offset < data.count {
            let n = data.withUnsafeBytes { buf -> Int in
                guard let base = buf.baseAddress else { return -1 }
                return Darwin.send(fd, base.advanced(by: offset), data.count - offset, 0)
            }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { throw TcpLinkError.closed }
            offset += n
        }
    }
}
