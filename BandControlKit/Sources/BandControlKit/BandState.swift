import Foundation

/// A region with its user-defined order and disabled flag.
public struct OrderedRegion: Equatable, Sendable, Identifiable {
    public var id: UInt32 { region.id }
    public var region: Region
    public var disabled: Bool

    public init(region: Region, disabled: Bool) {
        self.region = region
        self.disabled = disabled
    }
}

/// Where previous/next buttons go: a marker inside a region, or the region start when `marker` is `nil`.
public struct NavTarget: Equatable, Sendable {
    public var region: Region
    public var marker: Marker?
    public var posMs: UInt32

    public init(region: Region, marker: Marker?, posMs: UInt32) {
        self.region = region
        self.marker = marker
        self.posMs = posMs
    }
}

/// Resolved receive of an output track (IEM mix) with its source track metadata.
public struct ReceiveRow: Equatable, Sendable, Identifiable {
    public var id: UInt32 { index }
    public var index: UInt32
    public var source: Track
    public var volume: Float
    public var mute: Bool

    public init(index: UInt32, source: Track, volume: Float, mute: Bool) {
        self.index = index
        self.source = source
        self.volume = volume
        self.mute = mute
    }
}

/// How songs are listed and stepped through.
public enum RegionView: String, CaseIterable, Equatable, Sendable {
    /// As they are in the project, by timeline start position; every region.
    case timeline = "Timeline"
    /// The band's order, without the songs switched off.
    case setlist = "Setlist"
}

/// Folder name patterns used to classify REAPER tracks by role without hardcoding instrument names.
public struct FolderRules: Equatable, Sendable, Codable {
    public static let defaultInputsPattern = #"\b(inputs?|rec)\b"#
    public static let defaultBackingPattern = #"\b(backing|backtracks?|bt)\b"#
    public static let defaultFohPattern = #"\b(FOH|PA)\b"#
    public static let defaultIemPattern = #"\bIEM\b|monitor"#
    public static let defaultClickPattern = #"\b(clic|click)\b"#

    public static let `default` = FolderRules()

    public var inputsPattern: String
    public var backingPattern: String
    public var fohPattern: String
    public var iemPattern: String
    public var clickPattern: String

    public init(
        inputsPattern: String = Self.defaultInputsPattern,
        backingPattern: String = Self.defaultBackingPattern,
        fohPattern: String = Self.defaultFohPattern,
        iemPattern: String = Self.defaultIemPattern,
        clickPattern: String = Self.defaultClickPattern
    ) {
        self.inputsPattern = inputsPattern
        self.backingPattern = backingPattern
        self.fohPattern = fohPattern
        self.iemPattern = iemPattern
        self.clickPattern = clickPattern
    }

    /// Builds a word-boundary regex from comma-separated folder names/keywords, or returns `fallback` when blank.
    public static func pattern(fromKeywords text: String, fallback: String) -> String {
        let tokens = text
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { NSRegularExpression.escapedPattern(for: $0) }
        guard !tokens.isEmpty else { return fallback }
        return #"\b("# + tokens.joined(separator: "|") + #")\b"#
    }
}

/// Tracks classified by role from the project's top-level folder layout.
public struct TrackGroups: Equatable, Sendable {
    public var inputs: [Track]
    public var backingTracks: [Track]
    public var iemOutputs: [Track]
    public var fohOutputs: [Track]

    public init(
        inputs: [Track] = [],
        backingTracks: [Track] = [],
        iemOutputs: [Track] = [],
        fohOutputs: [Track] = []
    ) {
        self.inputs = inputs
        self.backingTracks = backingTracks
        self.iemOutputs = iemOutputs
        self.fohOutputs = fohOutputs
    }
}

/// User display preferences for the Inputs tab (persisted by track/group name).
public struct InputDisplayRules: Equatable, Sendable, Codable {
    public static let defaultExcludedKeywords = "plate, reverb, delay, fx, parallel, parallèle"

    public static let `default` = InputDisplayRules()

    /// Sub-folder names under REC/INPUTS unchecked by the user (case-insensitive).
    public var hiddenGroups: Set<String>
    /// Direct leaf track names under REC/INPUTS explicitly opted-in by the user.
    public var includedRootTracks: Set<String>
    /// Comma-separated keywords excluded from displayed inputs (word-boundary, case-insensitive).
    public var excludedKeywords: String
    /// Individual tracks manually hidden by the user, keyed via `trackKey(groupName:trackName:)`.
    public var hiddenTracks: Set<String>

    public init(
        hiddenGroups: Set<String> = [],
        includedRootTracks: Set<String> = [],
        excludedKeywords: String = Self.defaultExcludedKeywords,
        hiddenTracks: Set<String> = []
    ) {
        self.hiddenGroups = hiddenGroups
        self.includedRootTracks = includedRootTracks
        self.excludedKeywords = excludedKeywords
        self.hiddenTracks = hiddenTracks
    }

    public static func trackKey(groupName: String?, trackName: String) -> String {
        if let groupName, !groupName.isEmpty {
            return "\(groupName)/\(trackName)"
        }
        return trackName
    }
}

/// One visual section in the Inputs tab (e.g. "VOICES", "INSTRUS").
public struct InputSection: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var folder: Track?
    public var tracks: [Track]

    public init(id: String, title: String, folder: Track? = nil, tracks: [Track]) {
        self.id = id
        self.title = title
        self.folder = folder
        self.tracks = tracks
    }
}

/// Resolved layout for the Inputs tab and its display configuration sheet.
public struct InputLayout: Equatable, Sendable {
    /// True when the root REC/INPUTS folder contains sub-folders (grouped mode).
    public var hasSubfolders: Bool
    /// Sub-folders detected under REC/INPUTS (shown as checkboxes in Affichage).
    public var groupCandidates: [Track]
    /// Direct leaf tracks under REC/INPUTS outside sub-folders (hidden by default; opt-in in Affichage).
    public var rootLeafCandidates: [Track]
    /// Sections to display in the Inputs tab after applying `InputDisplayRules`.
    public var sections: [InputSection]

    public init(
        hasSubfolders: Bool = false,
        groupCandidates: [Track] = [],
        rootLeafCandidates: [Track] = [],
        sections: [InputSection] = []
    ) {
        self.hasSubfolders = hasSubfolders
        self.groupCandidates = groupCandidates
        self.rootLeafCandidates = rootLeafCandidates
        self.sections = sections
    }

    public var displayedTracks: [Track] {
        sections.flatMap(\.tracks)
    }
}

/// Everything a phone knows about the REAPER project, built from server messages.
/// Mirrors `BandState.kt`, `Selectors.kt`, `Groups.kt`, `Mixes.kt`, and `Snapshot.kt`.
public struct BandState: Equatable, Sendable {
    /// Stop extrapolating when updates stop arriving (they come every second while playing).
    public static let maxExtrapolationMs: Int64 = 3_000
    /// Grace window for the "Previous" button while playing.
    public static let previousGraceMs: Int64 = 2_000

    public var tracks: [Track]
    public var regions: [Region]
    public var markers: [Marker]
    public var regionOrder: [RegionOrder]
    public var transport: TransportStatus
    /// Monotonic timestamp (ms) when `transport` was received, used to extrapolate the playhead.
    public var transportAtMs: Int64
    public var loaded: Bool

    public init(
        tracks: [Track] = [],
        regions: [Region] = [],
        markers: [Marker] = [],
        regionOrder: [RegionOrder] = [],
        transport: TransportStatus = TransportStatus(state: .stopped, posMs: 0),
        transportAtMs: Int64 = 0,
        loaded: Bool = false
    ) {
        self.tracks = tracks
        self.regions = regions
        self.markers = markers
        self.regionOrder = regionOrder
        self.transport = transport
        self.transportAtMs = transportAtMs
        self.loaded = loaded
    }

    public var isPlaying: Bool {
        transport.state == .playing
    }

    public var isRecording: Bool {
        transport.recording
    }

    /// True when the connected server reports per-track record-arm state.
    public var supportsTrackRecArm: Bool {
        tracks.contains { $0.recArm != nil }
    }

    /// True when the connected server reports metronome / count-in state.
    public var supportsCountIn: Bool {
        transport.countInRec != nil || transport.countInPlay != nil
    }

    /// Record-arm state of a track or bus folder.
    public enum ArmState: Equatable, Sendable {
        case disarmed
        case partial
        case armed
    }

    /// Returns the recordable target tracks for `track`: if `track` is a folder containing
    /// child tracks (e.g. a `Drum` bus), returns all leaf descendant tracks; otherwise returns `[track]`.
    public func recordTargetTracks(for track: Track) -> [Track] {
        let childrenByParent = Dictionary(grouping: tracks.compactMap { t -> (UInt32, Track)? in
            guard let p = t.parent else { return nil }
            return (p, t)
        }, by: \.0).mapValues { $0.map(\.1) }

        guard let direct = childrenByParent[track.id], !direct.isEmpty else {
            return [track]
        }
        var leaves: [Track] = []
        var stack = direct.reversed().map { $0 }
        var visited: Set<UInt32> = [track.id]
        while let current = stack.popLast() {
            guard visited.insert(current.id).inserted else { continue }
            if let sub = childrenByParent[current.id], !sub.isEmpty {
                stack.append(contentsOf: sub.reversed())
            } else {
                leaves.append(current)
            }
        }
        return leaves.isEmpty ? [track] : leaves
    }

    /// Aggregate record-arm state of a track or bus folder.
    public func armState(for track: Track) -> ArmState {
        let targets = recordTargetTracks(for: track)
        let armedCount = targets.filter { $0.recArm == true }.count
        if armedCount == 0 { return .disarmed }
        if armedCount == targets.count { return .armed }
        return .partial
    }

    /// Total number of armed tracks across the project.
    public var armedTrackCount: Int {
        tracks.filter { $0.recArm == true }.count
    }

    /// Extrapolated playhead position (ms) between 1 Hz server updates.
    public func positionMs(nowMs: Int64) -> Int64 {
        let base = Int64(transport.posMs)
        guard isPlaying else { return base }
        let elapsed = min(max(nowMs - transportAtMs, 0), Self.maxExtrapolationMs)
        return base + elapsed
    }

    public func track(id: UInt32) -> Track? {
        tracks.first { $0.id == id }
    }

    /// Applies an incoming `ServerMessage` and returns the updated state.
    public func applying(_ message: ServerMessage, nowMs: Int64) -> BandState {
        switch message {
        case let .state(s):
            var next = self
            next.tracks = s.tracks
            next.regions = s.regions
            next.markers = s.markers
            next.regionOrder = s.regionOrder
            next.loaded = true
            return next

        case let .transport(t):
            var next = self
            next.transport = t
            next.transportAtMs = nowMs
            return next

        case let .gains(g):
            return applyingGains(g)

        default:
            return self
        }
    }

    private func applyingGains(_ g: GainDelta) -> BandState {
        if g.tracks.isEmpty && g.receives.isEmpty { return self }
        var trackChanges: [UInt32: TrackGain] = [:]
        for tg in g.tracks { trackChanges[tg.track] = tg }
        let rcvByTrack = Dictionary(grouping: g.receives, by: \.track)

        var next = self
        next.tracks = tracks.map { t in
            let tc = trackChanges[t.id]
            let rcvChanges = rcvByTrack[t.id]
            if tc == nil && rcvChanges == nil { return t }
            var copy = t
            if let tc {
                copy.volume = tc.volume
                if let recArm = tc.recArm {
                    copy.recArm = recArm
                }
            }
            if let rcvChanges {
                copy.receives = t.receives.enumerated().map { idx, r in
                    if let last = rcvChanges.last(where: { $0.index == UInt32(idx) }) {
                        return Receive(src: r.src, volume: last.volume, mute: last.mute)
                    }
                    return r
                }
            }
            return copy
        }
        return next
    }

    // MARK: - Selectors (Regions, Setlist, Markers, Navigation)

    /// Regions in the user-defined order; regions missing from `regionOrder` are appended by id.
    public func sortedRegions() -> [OrderedRegion] {
        var orderMap: [UInt32: (pos: Int, disabled: Bool)] = [:]
        for (i, o) in regionOrder.enumerated() {
            orderMap[o.id] = (i, o.disabled)
        }
        let unorderedBase = 10_000
        return regions
            .sorted { a, b in
                let ka = orderMap[a.id]?.pos ?? (unorderedBase + Int(a.id))
                let kb = orderMap[b.id]?.pos ?? (unorderedBase + Int(b.id))
                return ka < kb
            }
            .map { r in
                OrderedRegion(region: r, disabled: orderMap[r.id]?.disabled ?? false)
            }
    }

    public func enabledRegions() -> [Region] {
        sortedRegions().filter { !$0.disabled }.map(\.region)
    }

    public func regions(in view: RegionView) -> [Region] {
        switch view {
        case .timeline:
            return regions.sorted { ($0.startMs, $0.id) < ($1.startMs, $1.id) }
        case .setlist:
            return enabledRegions()
        }
    }

    public func hasSetlist() -> Bool {
        let sorted = sortedRegions()
        if sorted.contains(where: \.disabled) { return true }
        return sorted.map(\.region.id) != regions.map(\.id).sorted()
    }

    public func defaultRegionView() -> RegionView {
        hasSetlist() ? .setlist : .timeline
    }

    /// Markers inside `[region.startMs, region.endMs)`.
    public func markers(in region: Region) -> [Marker] {
        markers.filter { $0.posMs >= region.startMs && $0.posMs < region.endMs }
    }

    /// The region containing `posMs` (with whole-second tolerance like the Android & web clients).
    public func currentRegion(posMs: Int64) -> Region? {
        let t = max(posMs, 0)
        let candidates = regions.filter { r in
            let floorStart = Int64(r.startMs / 1000) * 1000
            let ceilEnd = (Int64(r.endMs) + 999) / 1000 * 1000
            return t >= floorStart && t <= ceilEnd
        }
        let started = candidates.filter { Int64($0.startMs) <= t }
        return started.max(by: { $0.startMs < $1.startMs }) ?? candidates.first
    }

    /// The last marker of the current region at or before `posMs`.
    public func currentMarker(posMs: Int64) -> Marker? {
        guard let region = currentRegion(posMs: posMs) else { return nil }
        return markers(in: region).last { posMs - Int64($0.posMs) > -1 }
    }

    private func navigationTargets(in region: Region) -> [NavTarget] {
        let mks = markers(in: region).map { NavTarget(region: region, marker: $0, posMs: $0.posMs) }
        let startsWithMarker: Bool
        if let first = mks.first {
            startsWithMarker = abs(Int64(first.posMs) - Int64(region.startMs)) < 10
        } else {
            startsWithMarker = false
        }
        if startsWithMarker {
            return mks
        }
        return [NavTarget(region: region, marker: nil, posMs: region.startMs)] + mks
    }

    public func previousTarget(posMs: Int64, graceMs: Int64 = 100, view: RegionView = .setlist) -> NavTarget? {
        guard let current = currentRegion(posMs: posMs) else { return nil }
        if let target = navigationTargets(in: current).last(where: { posMs - Int64($0.posMs) > graceMs }) {
            return target
        }
        let list = regions(in: view)
        guard let idx = list.firstIndex(where: { $0.id == current.id }), idx > 0 else { return nil }
        return navigationTargets(in: list[idx - 1]).last
    }

    public func nextTarget(posMs: Int64, view: RegionView = .setlist) -> NavTarget? {
        guard let current = currentRegion(posMs: posMs) else { return nil }
        if let target = navigationTargets(in: current).first(where: { Int64($0.posMs) - posMs > 10 }) {
            return target
        }
        let list = regions(in: view)
        guard let idx = list.firstIndex(where: { $0.id == current.id }), idx + 1 < list.count else { return nil }
        return navigationTargets(in: list[idx + 1]).first
    }

    // MARK: - Tracks, Mixes, Groups

    public func outputs() -> [Track] {
        tracks.filter(\.output)
    }

    public func receives(of output: Track) -> [ReceiveRow] {
        output.receives.enumerated().compactMap { idx, r in
            guard let srcTrack = track(id: r.src) else { return nil }
            return ReceiveRow(index: UInt32(idx), source: srcTrack, volume: r.volume, mute: r.mute)
        }
    }

    /// Receives of `output` excluding backing tracks, preserving each receive's original REAPER slot `index`.
    public func monitorReceives(of output: Track, rules: FolderRules = .default) -> [ReceiveRow] {
        let backingIDs = Set(groups(rules: rules).backingTracks.map(\.id))
        guard !backingIDs.isEmpty else { return receives(of: output) }
        return receives(of: output).filter { !backingIDs.contains($0.source.id) }
    }

    /// Finds the dedicated Click/Clic track anywhere in the project (excluding folders and output buses).
    public func clickTrack(rules: FolderRules = .default) -> Track? {
        guard !rules.clickPattern.isEmpty else { return nil }
        let folderIDs = Set(tracks.compactMap(\.parent))
        return tracks.first { t in
            guard !folderIDs.contains(t.id), !t.output else { return false }
            if let range = t.name.range(of: rules.clickPattern, options: [.regularExpression, .caseInsensitive]) {
                return !range.isEmpty
            }
            return false
        }
    }

    public func groups(rules: FolderRules = .default) -> TrackGroups {
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })

        func ancestors(of track: Track) -> [Track] {
            var chain: [Track] = []
            var currentParent = track.parent.flatMap { byID[$0] }
            while let p = currentParent, !chain.contains(where: { $0.id == p.id }) {
                chain.append(p)
                currentParent = p.parent.flatMap { byID[$0] }
            }
            return chain
        }

        let folderIDs = Set(tracks.compactMap(\.parent))
        let topFolders = tracks.filter { folderIDs.contains($0.id) && $0.parent == nil }

        func matches(_ name: String, pattern: String) -> Bool {
            if let range = name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                return !range.isEmpty
            }
            return false
        }

        let backingFolderIDs = Set(
            tracks.filter { folderIDs.contains($0.id) && matches($0.name, pattern: rules.backingPattern) }.map(\.id)
        )
        let backingTracks = tracks.filter { t in
            !folderIDs.contains(t.id)
                && !t.output
                && ancestors(of: t).contains(where: { backingFolderIDs.contains($0.id) })
        }
        let backingTrackIDs = Set(backingTracks.map(\.id))

        let inputFolderIDs = Set(
            topFolders
                .filter { matches($0.name, pattern: rules.inputsPattern) && !backingFolderIDs.contains($0.id) }
                .map(\.id)
        )
        let fohFolderIDs = Set(topFolders.filter { matches($0.name, pattern: rules.fohPattern) }.map(\.id))

        let inputs = tracks.filter { t in
            (t.parent.map(inputFolderIDs.contains) ?? false)
                && !backingFolderIDs.contains(t.id)
                && !backingTrackIDs.contains(t.id)
        }
        let fohOutputs = tracks.filter { $0.parent.map(fohFolderIDs.contains) ?? false }

        let nonFohOutputs = tracks.filter { t in
            t.output && !ancestors(of: t).contains(where: { fohFolderIDs.contains($0.id) })
        }
        let monitored = nonFohOutputs.filter { t in
            ancestors(of: t).contains { matches($0.name, pattern: rules.iemPattern) }
        }
        return TrackGroups(
            inputs: inputs,
            backingTracks: backingTracks,
            iemOutputs: monitored.isEmpty ? nonFohOutputs : monitored,
            fohOutputs: fohOutputs
        )
    }

    /// Computes grouped sections and filter candidates for the Inputs tab.
    ///
    /// - When the root `REC` / `INPUTS` folder contains sub-folders (e.g. `VOICES`, `INSTRUS`),
    ///   only direct children of enabled sub-folders are shown (so nested sub-tracks like drum mics
    ///   stay collapsed under `Drum`, and root-level FX tracks like `Plate`/`Reverb` stay hidden
    ///   unless explicitly opted-in via `display.includedRootTracks`).
    /// - When the root folder has no sub-folders (classic BandControl flat layout), direct children
    ///   are shown in a single section after keyword/manual exclusions.
    public func inputLayout(
        rules: FolderRules = .default,
        display: InputDisplayRules = .default
    ) -> InputLayout {
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })

        func ancestors(of track: Track) -> [Track] {
            var chain: [Track] = []
            var currentParent = track.parent.flatMap { byID[$0] }
            while let p = currentParent, !chain.contains(where: { $0.id == p.id }) {
                chain.append(p)
                currentParent = p.parent.flatMap { byID[$0] }
            }
            return chain
        }

        func matches(_ name: String, pattern: String) -> Bool {
            guard !pattern.isEmpty else { return false }
            if let range = name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                return !range.isEmpty
            }
            return false
        }

        let folderIDs = Set(tracks.compactMap(\.parent))
        let topFolders = tracks.filter { folderIDs.contains($0.id) && $0.parent == nil }

        let backingFolderIDs = Set(
            tracks.filter { folderIDs.contains($0.id) && matches($0.name, pattern: rules.backingPattern) }.map(\.id)
        )
        let backingTrackIDs = Set(
            tracks.filter { t in
                !folderIDs.contains(t.id)
                    && !t.output
                    && ancestors(of: t).contains(where: { backingFolderIDs.contains($0.id) })
            }.map(\.id)
        )

        let inputFolderIDs = Set(
            topFolders
                .filter { matches($0.name, pattern: rules.inputsPattern) && !backingFolderIDs.contains($0.id) }
                .map(\.id)
        )

        let directChildren = tracks.filter { t in
            (t.parent.map(inputFolderIDs.contains) ?? false)
                && !backingFolderIDs.contains(t.id)
                && !backingTrackIDs.contains(t.id)
        }

        let subfolders = directChildren.filter { folderIDs.contains($0.id) }
        let rootLeaves = directChildren.filter { !folderIDs.contains($0.id) }

        let excludedPattern = FolderRules.pattern(fromKeywords: display.excludedKeywords, fallback: "")
        let hiddenGroupsLower = Set(display.hiddenGroups.map { $0.lowercased() })
        let includedRootLower = Set(display.includedRootTracks.map { $0.lowercased() })
        let hiddenTracksLower = Set(display.hiddenTracks.map { $0.lowercased() })

        func isExcludedByKeyword(_ name: String) -> Bool {
            matches(name, pattern: excludedPattern)
        }

        func isManuallyHidden(groupName: String?, trackName: String) -> Bool {
            hiddenTracksLower.contains(InputDisplayRules.trackKey(groupName: groupName, trackName: trackName).lowercased())
        }

        if !subfolders.isEmpty {
            var sections: [InputSection] = []
            for folder in subfolders {
                if hiddenGroupsLower.contains(folder.name.lowercased()) {
                    continue
                }
                let children = tracks.filter { t in
                    t.parent == folder.id
                        && !backingFolderIDs.contains(t.id)
                        && !backingTrackIDs.contains(t.id)
                        && !isExcludedByKeyword(t.name)
                        && !isManuallyHidden(groupName: folder.name, trackName: t.name)
                }
                if !children.isEmpty {
                    sections.append(InputSection(id: "folder-\(folder.id)", title: folder.name, folder: folder, tracks: children))
                }
            }

            let optedInRoot = rootLeaves.filter { t in
                includedRootLower.contains(t.name.lowercased())
                    && !isManuallyHidden(groupName: nil, trackName: t.name)
            }
            if !optedInRoot.isEmpty {
                sections.append(InputSection(id: "root-opted-in", title: "Autres (racine)", folder: nil, tracks: optedInRoot))
            }

            return InputLayout(
                hasSubfolders: true,
                groupCandidates: subfolders,
                rootLeafCandidates: rootLeaves,
                sections: sections
            )
        }

        let flatTracks = rootLeaves.filter { t in
            !isExcludedByKeyword(t.name)
                && !isManuallyHidden(groupName: nil, trackName: t.name)
        }
        let flatSections = flatTracks.isEmpty
            ? []
            : [InputSection(id: "flat-inputs", title: "Inputs", folder: nil, tracks: flatTracks)]

        return InputLayout(
            hasSubfolders: false,
            groupCandidates: [],
            rootLeafCandidates: [],
            sections: flatSections
        )
    }

    // MARK: - Snapshot persistence (offline preview while connecting)

    private static let snapshotVersion = "1"

    public func toSnapshotString() -> String {
        let stateMsg = BandStateSnapshot(tracks: tracks, regions: regions, markers: markers, regionOrder: regionOrder)
        let transMsg = TransportStatus(state: .stopped, posMs: transport.posMs, repeatOn: transport.repeatOn, recording: false)
        return [
            Self.snapshotVersion,
            stateMsg.encoded().base64EncodedString(),
            transMsg.encoded().base64EncodedString(),
        ].joined(separator: ":")
    }

    public static func fromSnapshotString(_ text: String?) -> BandState? {
        guard let parts = text?.split(separator: ":", omittingEmptySubsequences: false),
              parts.count == 3,
              parts[0] == Substring(snapshotVersion),
              let stateData = Data(base64Encoded: String(parts[1])),
              let transData = Data(base64Encoded: String(parts[2])),
              let s = try? BandStateSnapshot(protobuf: stateData),
              let t = try? TransportStatus(protobuf: transData) else {
            return nil
        }
        return BandState(
            tracks: s.tracks,
            regions: s.regions,
            markers: s.markers,
            regionOrder: s.regionOrder,
            transport: TransportStatus(state: .stopped, posMs: t.posMs, repeatOn: t.repeatOn, recording: false),
            loaded: true
        )
    }
}

/// Highest level (dBFS) seen per track since its last reset, with 0 dBFS clip indicator.
public struct PeakHolds: Equatable, Sendable {
    public static let clipDB: Float = 0.0
    public private(set) var maxByTrack: [UInt32: Float]

    public init(maxByTrack: [UInt32: Float] = [:]) {
        self.maxByTrack = maxByTrack
    }

    public func adding(_ levels: [UInt32: Float?]) -> PeakHolds {
        var next = maxByTrack
        var changed = false
        for (track, level) in levels {
            if let level, level > (next[track] ?? -.infinity) {
                next[track] = level
                changed = true
            }
        }
        return changed ? PeakHolds(maxByTrack: next) : self
    }

    public func resetting(track: UInt32) -> PeakHolds {
        var next = maxByTrack
        next.removeValue(forKey: track)
        return PeakHolds(maxByTrack: next)
    }

    public func clipped(track: UInt32) -> Bool {
        (maxByTrack[track] ?? -.infinity) >= Self.clipDB
    }
}
