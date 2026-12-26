import Foundation

// Swift model of `proto/bandcontrol.proto` (package bandcontrol.v1), hand-written against ProtoWire.
// Field numbers MUST match the .proto file. Every message round-trips with the reference encoder (see the tests).

public protocol ProtoMessage: Equatable, Sendable {
    init(protobuf data: Data) throws
    func encoded() -> Data
}

// MARK: - Handshake (plaintext, channel 127)

public struct Hello: ProtoMessage {
    public var version: UInt32
    public var clientNonce: Data
    public var maxPacket: UInt32
    public var clientName: String

    public init(version: UInt32, clientNonce: Data, maxPacket: UInt32, clientName: String) {
        self.version = version
        self.clientNonce = clientNonce
        self.maxPacket = maxPacket
        self.clientName = clientName
    }

    public init(protobuf data: Data) throws {
        self.init(version: 0, clientNonce: Data(), maxPacket: 0, clientName: "")
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: version = value.uint32
            case 2: clientNonce = value.data
            case 3: maxPacket = value.uint32
            case 4: clientName = try value.string()
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.uint32(1, version)
        w.bytes(2, clientNonce)
        w.uint32(3, maxPacket)
        w.string(4, clientName)
        return w.data
    }
}

public struct Challenge: ProtoMessage {
    public var clientNonce = Data()
    public var sessionID: UInt32 = 0
    public var serverNonce = Data()
    public var serverProof = Data()
    public var serverName = ""

    public init(clientNonce: Data, sessionID: UInt32, serverNonce: Data, serverProof: Data, serverName: String) {
        self.clientNonce = clientNonce
        self.sessionID = sessionID
        self.serverNonce = serverNonce
        self.serverProof = serverProof
        self.serverName = serverName
    }

    public init(protobuf data: Data) throws {
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: clientNonce = value.data
            case 2: sessionID = value.uint32
            case 3: serverNonce = value.data
            case 4: serverProof = value.data
            case 5: serverName = try value.string()
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.bytes(1, clientNonce)
        w.uint32(2, sessionID)
        w.bytes(3, serverNonce)
        w.bytes(4, serverProof)
        w.string(5, serverName)
        return w.data
    }
}

public enum AuthFailure: Equatable, Sendable {
    case unspecified, badProof, unsupportedVersion, tooManyClients, rateLimited
    case unknown(UInt32)

    init(raw: UInt32) {
        switch raw {
        case 0: self = .unspecified
        case 1: self = .badProof
        case 2: self = .unsupportedVersion
        case 3: self = .tooManyClients
        case 4: self = .rateLimited
        default: self = .unknown(raw)
        }
    }

    var raw: UInt32 {
        switch self {
        case .unspecified: return 0
        case .badProof: return 1
        case .unsupportedVersion: return 2
        case .tooManyClients: return 3
        case .rateLimited: return 4
        case let .unknown(v): return v
        }
    }
}

public enum Handshake: ProtoMessage {
    case hello(Hello)
    case challenge(Challenge)
    case auth(clientProof: Data)
    case failed(clientNonce: Data, reason: AuthFailure)
    case unknown

    public init(protobuf data: Data) throws {
        self = .unknown
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: self = .hello(try Hello(protobuf: value.data))
            case 2: self = .challenge(try Challenge(protobuf: value.data))
            case 3:
                var proof = Data()
                try ProtoReader.forEach(value.data) { f, v in if f == 1 { proof = v.data } }
                self = .auth(clientProof: proof)
            case 4:
                var nonce = Data()
                var reason: UInt32 = 0
                try ProtoReader.forEach(value.data) { f, v in
                    if f == 1 { nonce = v.data }
                    if f == 2 { reason = v.uint32 }
                }
                self = .failed(clientNonce: nonce, reason: AuthFailure(raw: reason))
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        switch self {
        case let .hello(m): w.message(1, m.encoded())
        case let .challenge(m): w.message(2, m.encoded())
        case let .auth(proof):
            var inner = ProtoWriter()
            inner.bytes(1, proof)
            w.message(3, inner.data)
        case let .failed(nonce, reason):
            var inner = ProtoWriter()
            inner.bytes(1, nonce)
            inner.uint32(2, reason.raw)
            w.message(4, inner.data)
        case .unknown: break
        }
        return w.data
    }
}

// MARK: - Server -> client (encrypted)

public struct Receive: ProtoMessage {
    /// Source track id.
    public var src: UInt32 = 0
    /// Linear gain, 1.0 = 0 dB.
    public var volume: Float = 0
    public var mute = false

    public init(src: UInt32, volume: Float, mute: Bool) {
        self.src = src
        self.volume = volume
        self.mute = mute
    }

    public init(protobuf data: Data) throws {
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: src = value.uint32
            case 2: volume = value.float
            case 3: mute = value.bool
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.uint32(1, src)
        w.float(2, volume)
        w.bool(3, mute)
        return w.data
    }
}

public struct Track: ProtoMessage, Identifiable {
    /// Stable id assigned by the server.
    public var id: UInt32 = 0
    /// 1-based position in REAPER, display only.
    public var number: UInt32 = 0
    public var name = ""
    /// 0xRRGGBB, nil = theme default.
    public var color: UInt32?
    /// Linear gain, 1.0 = 0 dB.
    public var volume: Float = 0
    /// Has a hardware output and at least one receive: an IEM mix.
    public var output = false
    /// Receives of output tracks; the position is the receive index.
    public var receives: [Receive] = []
    /// Containing folder track.
    public var parent: UInt32?
    /// Record-arm state; `nil` when the server does not report remote arm support.
    public var recArm: Bool?

    public init(id: UInt32, number: UInt32, name: String, color: UInt32? = nil, volume: Float,
                output: Bool = false, receives: [Receive] = [], parent: UInt32? = nil, recArm: Bool? = nil) {
        self.id = id
        self.number = number
        self.name = name
        self.color = color
        self.volume = volume
        self.output = output
        self.receives = receives
        self.parent = parent
        self.recArm = recArm
    }

    public init(protobuf data: Data) throws {
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: id = value.uint32
            case 2: number = value.uint32
            case 3: name = try value.string()
            case 4: color = value.uint32
            case 5: volume = value.float
            case 6: output = value.bool
            case 7: receives.append(try Receive(protobuf: value.data))
            case 8: parent = value.uint32
            case 9: recArm = value.bool
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.uint32(1, id)
        w.uint32(2, number)
        w.string(3, name)
        w.optUInt32(4, color)
        w.float(5, volume)
        w.bool(6, output)
        for r in receives { w.message(7, r.encoded()) }
        w.optUInt32(8, parent)
        w.optBool(9, recArm)
        return w.data
    }
}

public struct Region: ProtoMessage, Identifiable {
    public var id: UInt32 = 0
    public var name = ""
    public var startMs: UInt32 = 0
    public var endMs: UInt32 = 0
    public var color: UInt32?

    public init(id: UInt32, name: String, startMs: UInt32, endMs: UInt32, color: UInt32? = nil) {
        self.id = id
        self.name = name
        self.startMs = startMs
        self.endMs = endMs
        self.color = color
    }

    public init(protobuf data: Data) throws {
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: id = value.uint32
            case 2: name = try value.string()
            case 3: startMs = value.uint32
            case 4: endMs = value.uint32
            case 5: color = value.uint32
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.uint32(1, id)
        w.string(2, name)
        w.uint32(3, startMs)
        w.uint32(4, endMs)
        w.optUInt32(5, color)
        return w.data
    }
}

public struct Marker: ProtoMessage, Identifiable {
    public var id: UInt32 = 0
    public var name = ""
    public var posMs: UInt32 = 0
    public var color: UInt32?

    public init(id: UInt32, name: String, posMs: UInt32, color: UInt32? = nil) {
        self.id = id
        self.name = name
        self.posMs = posMs
        self.color = color
    }

    public init(protobuf data: Data) throws {
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: id = value.uint32
            case 2: name = try value.string()
            case 3: posMs = value.uint32
            case 4: color = value.uint32
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.uint32(1, id)
        w.string(2, name)
        w.uint32(3, posMs)
        w.optUInt32(4, color)
        return w.data
    }
}

public struct RegionOrder: ProtoMessage {
    public var id: UInt32 = 0
    public var disabled = false

    public init(id: UInt32, disabled: Bool = false) {
        self.id = id
        self.disabled = disabled
    }

    public init(protobuf data: Data) throws {
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: id = value.uint32
            case 2: disabled = value.bool
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.uint32(1, id)
        w.bool(2, disabled)
        return w.data
    }
}

/// Full snapshot of everything that changes rarely. Replaces the previous one completely.
public struct BandStateSnapshot: ProtoMessage {
    public var tracks: [Track] = []
    public var regions: [Region] = []
    public var markers: [Marker] = []
    public var regionOrder: [RegionOrder] = []

    public init(tracks: [Track] = [], regions: [Region] = [], markers: [Marker] = [], regionOrder: [RegionOrder] = []) {
        self.tracks = tracks
        self.regions = regions
        self.markers = markers
        self.regionOrder = regionOrder
    }

    public init(protobuf data: Data) throws {
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: tracks.append(try Track(protobuf: value.data))
            case 2: regions.append(try Region(protobuf: value.data))
            case 3: markers.append(try Marker(protobuf: value.data))
            case 4: regionOrder.append(try RegionOrder(protobuf: value.data))
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        for t in tracks { w.message(1, t.encoded()) }
        for r in regions { w.message(2, r.encoded()) }
        for m in markers { w.message(3, m.encoded()) }
        for o in regionOrder { w.message(4, o.encoded()) }
        return w.data
    }
}

public enum PlayState: Equatable, Sendable {
    case stopped, playing, paused
    case unknown(UInt32)

    init(raw: UInt32) {
        switch raw {
        case 0: self = .stopped
        case 1: self = .playing
        case 2: self = .paused
        default: self = .unknown(raw)
        }
    }

    var raw: UInt32 {
        switch self {
        case .stopped: return 0
        case .playing: return 1
        case .paused: return 2
        case let .unknown(v): return v
        }
    }
}

public struct TransportStatus: ProtoMessage {
    public var state: PlayState = .stopped
    public var posMs: UInt32 = 0
    public var repeatOn = false
    public var recording = false
    /// Metronome / count-in states; `nil` on stock servers.
    public var metronome: Bool?
    public var countInRec: Bool?
    public var countInPlay: Bool?

    public init(
        state: PlayState,
        posMs: UInt32,
        repeatOn: Bool = false,
        recording: Bool = false,
        metronome: Bool? = nil,
        countInRec: Bool? = nil,
        countInPlay: Bool? = nil
    ) {
        self.state = state
        self.posMs = posMs
        self.repeatOn = repeatOn
        self.recording = recording
        self.metronome = metronome
        self.countInRec = countInRec
        self.countInPlay = countInPlay
    }

    public init(protobuf data: Data) throws {
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: state = PlayState(raw: value.uint32)
            case 2: posMs = value.uint32
            case 3: repeatOn = value.bool
            case 4: recording = value.bool
            case 5: metronome = value.bool
            case 6: countInRec = value.bool
            case 7: countInPlay = value.bool
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.uint32(1, state.raw)
        w.uint32(2, posMs)
        w.bool(3, repeatOn)
        w.bool(4, recording)
        w.optBool(5, metronome)
        w.optBool(6, countInRec)
        w.optBool(7, countInPlay)
        return w.data
    }
}

public struct TrackGain: ProtoMessage {
    public var track: UInt32 = 0
    public var volume: Float = 0
    public var recArm: Bool?

    public init(track: UInt32, volume: Float, recArm: Bool? = nil) {
        self.track = track
        self.volume = volume
        self.recArm = recArm
    }

    public init(protobuf data: Data) throws {
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: track = value.uint32
            case 2: volume = value.float
            case 3: recArm = value.bool
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.uint32(1, track)
        w.float(2, volume)
        w.optBool(3, recArm)
        return w.data
    }
}

public struct ReceiveGain: ProtoMessage {
    public var track: UInt32 = 0
    public var index: UInt32 = 0
    public var volume: Float = 0
    public var mute = false

    public init(track: UInt32, index: UInt32, volume: Float, mute: Bool) {
        self.track = track
        self.index = index
        self.volume = volume
        self.mute = mute
    }

    public init(protobuf data: Data) throws {
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: track = value.uint32
            case 2: index = value.uint32
            case 3: volume = value.float
            case 4: mute = value.bool
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.uint32(1, track)
        w.uint32(2, index)
        w.float(3, volume)
        w.bool(4, mute)
        return w.data
    }
}

/// Only the gains that changed since the previous update.
public struct GainDelta: ProtoMessage {
    public var tracks: [TrackGain] = []
    public var receives: [ReceiveGain] = []

    public init(tracks: [TrackGain] = [], receives: [ReceiveGain] = []) {
        self.tracks = tracks
        self.receives = receives
    }

    public init(protobuf data: Data) throws {
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: tracks.append(try TrackGain(protobuf: value.data))
            case 2: receives.append(try ReceiveGain(protobuf: value.data))
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        for t in tracks { w.message(1, t.encoded()) }
        for r in receives { w.message(2, r.encoded()) }
        return w.data
    }
}

public struct Meters: ProtoMessage {
    /// Echo of `SubscribeMeters.subscription`.
    public var subscription: UInt32 = 0
    /// One byte per subscribed track, see `MeterLevel`.
    public var peaks = Data()

    public init(subscription: UInt32, peaks: Data) {
        self.subscription = subscription
        self.peaks = peaks
    }

    public init(protobuf data: Data) throws {
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: subscription = value.uint32
            case 2: peaks = value.data
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.uint32(1, subscription)
        w.bytes(2, peaks)
        return w.data
    }
}

public enum ServerMessage: ProtoMessage {
    case welcome(groupKey: Data)
    case state(BandStateSnapshot)
    case transport(TransportStatus)
    case gains(GainDelta)
    case meters(Meters)
    /// The user disconnected this phone on the computer; do not reconnect automatically.
    case goodbye
    /// Unknown or missing oneof variant: must be ignored.
    case unknown

    public init(protobuf data: Data) throws {
        self = .unknown
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1:
                var key = Data()
                try ProtoReader.forEach(value.data) { f, v in if f == 1 { key = v.data } }
                self = .welcome(groupKey: key)
            case 2: self = .state(try BandStateSnapshot(protobuf: value.data))
            case 3: self = .transport(try TransportStatus(protobuf: value.data))
            case 4: self = .gains(try GainDelta(protobuf: value.data))
            case 5: self = .meters(try Meters(protobuf: value.data))
            case 6: self = .goodbye
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        switch self {
        case let .welcome(key):
            var inner = ProtoWriter()
            inner.bytes(1, key)
            w.message(1, inner.data)
        case let .state(m): w.message(2, m.encoded())
        case let .transport(m): w.message(3, m.encoded())
        case let .gains(m): w.message(4, m.encoded())
        case let .meters(m): w.message(5, m.encoded())
        case .goodbye: w.message(6, Data())
        case .unknown: break
        }
        return w.data
    }
}

// MARK: - Client -> server (encrypted)

public enum TransportAction: UInt32, Sendable {
    case unspecified = 0, play, pause, stop, record, toggleRepeat
}

public enum ClientMessage: ProtoMessage {
    case transport(TransportAction)
    /// Select a region and move the cursor to a marker inside it (or to the region start).
    case goto(region: UInt32, marker: UInt32?)
    case setTrackVolume(track: UInt32, volume: Float)
    /// `src` must match the receive's source track, otherwise the server ignores the command.
    case setReceive(track: UInt32, index: UInt32, src: UInt32, volume: Float?, mute: Bool?)
    case setRegionOrder([RegionOrder])
    /// Replaces the session's meter subscription; no tracks stops the meters.
    case subscribeMeters(subscription: UInt32, tracks: [UInt32])
    case setTrackRecArm(track: UInt32, armed: Bool)
    case setMetronome(enabled: Bool?, countInRec: Bool?, countInPlay: Bool?)
    case unknown

    public init(protobuf data: Data) throws {
        self = .unknown
        try ProtoReader.forEach(data) { field, value in
            switch field {
            case 1: self = .transport(TransportAction(rawValue: value.uint32) ?? .unspecified)
            case 2:
                var region: UInt32 = 0
                var marker: UInt32?
                try ProtoReader.forEach(value.data) { f, v in
                    if f == 1 { region = v.uint32 }
                    if f == 2 { marker = v.uint32 }
                }
                self = .goto(region: region, marker: marker)
            case 3:
                var track: UInt32 = 0
                var volume: Float = 0
                try ProtoReader.forEach(value.data) { f, v in
                    if f == 1 { track = v.uint32 }
                    if f == 2 { volume = v.float }
                }
                self = .setTrackVolume(track: track, volume: volume)
            case 4:
                var track: UInt32 = 0, index: UInt32 = 0, src: UInt32 = 0
                var volume: Float?
                var mute: Bool?
                try ProtoReader.forEach(value.data) { f, v in
                    switch f {
                    case 1: track = v.uint32
                    case 2: index = v.uint32
                    case 3: src = v.uint32
                    case 4: volume = v.float
                    case 5: mute = v.bool
                    default: break
                    }
                }
                self = .setReceive(track: track, index: index, src: src, volume: volume, mute: mute)
            case 5:
                var order: [RegionOrder] = []
                try ProtoReader.forEach(value.data) { f, v in
                    if f == 1 { order.append(try RegionOrder(protobuf: v.data)) }
                }
                self = .setRegionOrder(order)
            case 6:
                var subscription: UInt32 = 0
                var tracks: [UInt32] = []
                try ProtoReader.forEach(value.data) { f, v in
                    if f == 1 { subscription = v.uint32 }
                    if f == 2 { tracks += try v.uint32s() }
                }
                self = .subscribeMeters(subscription: subscription, tracks: tracks)
            case 7:
                var track: UInt32 = 0
                var armed = false
                try ProtoReader.forEach(value.data) { f, v in
                    if f == 1 { track = v.uint32 }
                    if f == 2 { armed = v.bool }
                }
                self = .setTrackRecArm(track: track, armed: armed)
            case 8:
                var enabled: Bool?
                var countInRec: Bool?
                var countInPlay: Bool?
                try ProtoReader.forEach(value.data) { f, v in
                    if f == 1 { enabled = v.bool }
                    if f == 2 { countInRec = v.bool }
                    if f == 3 { countInPlay = v.bool }
                }
                self = .setMetronome(enabled: enabled, countInRec: countInRec, countInPlay: countInPlay)
            default: break
            }
        }
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        switch self {
        case let .transport(action):
            w.optUInt32(1, action.rawValue)
        case let .goto(region, marker):
            var inner = ProtoWriter()
            inner.uint32(1, region)
            inner.optUInt32(2, marker)
            w.message(2, inner.data)
        case let .setTrackVolume(track, volume):
            var inner = ProtoWriter()
            inner.uint32(1, track)
            inner.float(2, volume)
            w.message(3, inner.data)
        case let .setReceive(track, index, src, volume, mute):
            var inner = ProtoWriter()
            inner.uint32(1, track)
            inner.uint32(2, index)
            inner.uint32(3, src)
            inner.optFloat(4, volume)
            inner.optBool(5, mute)
            w.message(4, inner.data)
        case let .setRegionOrder(order):
            var inner = ProtoWriter()
            for o in order { inner.message(1, o.encoded()) }
            w.message(5, inner.data)
        case let .subscribeMeters(subscription, tracks):
            var inner = ProtoWriter()
            inner.uint32(1, subscription)
            inner.packedUInt32(2, tracks)
            w.message(6, inner.data)
        case let .setTrackRecArm(track, armed):
            var inner = ProtoWriter()
            inner.uint32(1, track)
            inner.bool(2, armed)
            w.message(7, inner.data)
        case let .setMetronome(enabled, countInRec, countInPlay):
            var inner = ProtoWriter()
            inner.optBool(1, enabled)
            inner.optBool(2, countInRec)
            inner.optBool(3, countInPlay)
            w.message(8, inner.data)
        case .unknown: break
        }
        return w.data
    }
}
