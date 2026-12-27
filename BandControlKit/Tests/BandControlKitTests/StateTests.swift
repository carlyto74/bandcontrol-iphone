import Foundation
import Testing
@testable import BandControlKit

@Suite("BandState, Selectors, Groups & FaderLaw")
struct StateTests {
    private func sampleSnapshot() -> BandStateSnapshot {
        BandStateSnapshot(
            tracks: [
                Track(id: 1, number: 1, name: "Inputs", volume: 1.0),
                Track(id: 2, number: 2, name: "Kick", color: 0xFF5500, volume: 1.0, parent: 1),
                Track(id: 3, number: 3, name: "Vocals", color: 0x00CCFF, volume: 1.0, parent: 1),
                Track(id: 4, number: 4, name: "Click", volume: 1.0),
                Track(id: 10, number: 5, name: "IEMs", volume: 1.0),
                Track(
                    id: 11,
                    number: 6,
                    name: "Alice IEM",
                    volume: 1.0,
                    output: true,
                    receives: [
                        Receive(src: 2, volume: 0.5, mute: false),
                        Receive(src: 3, volume: 1.0, mute: false),
                        Receive(src: 4, volume: 0.75, mute: true),
                    ],
                    parent: 10
                ),
                Track(id: 20, number: 7, name: "FOH", volume: 1.0),
                Track(id: 21, number: 8, name: "Main L/R", volume: 1.0, output: true, parent: 20),
            ],
            regions: [
                Region(id: 1, name: "Song A", startMs: 0, endMs: 120_000, color: 0x3366FF),
                Region(id: 2, name: "Song B", startMs: 120_000, endMs: 240_000, color: 0x9933FF),
                Region(id: 3, name: "Song C", startMs: 240_000, endMs: 360_000, color: 0xFF8800),
            ],
            markers: [
                Marker(id: 1, name: "Intro", posMs: 0),
                Marker(id: 2, name: "Chorus", posMs: 45_000),
                Marker(id: 3, name: "Verse", posMs: 130_000),
            ],
            regionOrder: [
                RegionOrder(id: 3, disabled: false),
                RegionOrder(id: 1, disabled: false),
                RegionOrder(id: 2, disabled: true),
            ]
        )
    }

    @Test("Setlist ordering, disabled songs, markers and navigation targets")
    func testSelectorsAndNavigation() {
        var state = BandState().applying(.state(sampleSnapshot()), nowMs: 1000)
        #expect(state.loaded)
        #expect(state.hasSetlist())
        #expect(state.defaultRegionView() == .setlist)

        // Setlist order: Song C (3), Song A (1); Song B (2) is disabled
        let setlist = state.regions(in: .setlist)
        #expect(setlist.map(\.id) == [3, 1])

        // Timeline order: 1, 2, 3
        let timeline = state.regions(in: .timeline)
        #expect(timeline.map(\.id) == [1, 2, 3])

        // Current region & marker at 50s (inside Song A, after Chorus at 45s)
        state = state.applying(.transport(TransportStatus(state: .playing, posMs: 50_000)), nowMs: 2000)
        #expect(state.positionMs(nowMs: 2500) == 50_500)
        #expect(state.currentRegion(posMs: 50_000)?.id == 1)
        #expect(state.currentMarker(posMs: 50_000)?.name == "Chorus")

        // Previous from 50s goes back to Chorus (45s)
        let prev = state.previousTarget(posMs: 50_000, graceMs: 2000, view: .setlist)
        #expect(prev?.region.id == 1)
        #expect(prev?.marker?.id == 2)
    }

    @Test("Track groups, receives and GainDelta application")
    func testGroupsAndGains() {
        var state = BandState().applying(.state(sampleSnapshot()), nowMs: 0)
        let groups = state.groups()
        #expect(groups.inputs.map(\.name) == ["Kick", "Vocals"])
        #expect(groups.iemOutputs.map(\.name) == ["Alice IEM"])
        #expect(groups.fohOutputs.map(\.name) == ["Main L/R"])

        let alice = groups.iemOutputs[0]
        let rows = state.receives(of: alice)
        #expect(rows.count == 3)
        #expect(rows[0].source.name == "Kick")
        #expect(rows[2].mute == true)

        // Apply GainDelta to Alice IEM master and receive #0
        let delta = GainDelta(
            tracks: [TrackGain(track: 11, volume: 0.8)],
            receives: [ReceiveGain(track: 11, index: 0, volume: 0.25, mute: true)]
        )
        state = state.applying(.gains(delta), nowMs: 100)
        let updatedAlice = state.track(id: 11)!
        #expect(updatedAlice.volume == 0.8)
        #expect(updatedAlice.receives[0].volume == 0.25)
        #expect(updatedAlice.receives[0].mute == true)

        // Snapshot round-trip
        let snapText = state.toSnapshotString()
        let restored = BandState.fromSnapshotString(snapText)
        #expect(restored?.tracks == state.tracks)
        #expect(restored?.regions == state.regions)
    }

    @Test("FaderLaw round-trip and formatting")
    func testFaderLaw() {
        #expect(FaderLaw.format(-.infinity) == "-inf")
        #expect(FaderLaw.format(0.0) == "0.0")
        #expect(FaderLaw.format(6.0) == "+6.0")
        #expect(FaderLaw.format(-12.5) == "-12.5")

        #expect(FaderLaw.dbToPosition(-60) == 0.0)
        #expect(FaderLaw.positionToDB(0.0) == -.infinity)

        for db: Float in [-50, -40, -20, -6, 0, 6, 12] {
            let gain = FaderLaw.dbToGain(db)
            let pos = FaderLaw.gainToPosition(gain)
            let backDB = FaderLaw.positionToDB(pos)
            #expect(abs(backDB - db) < 0.01)
        }
    }

    @Test("REC inputs, Backing Tracks exclusion from monitor receives with preserved slot indices, and dynamic updates")
    func testRecInputsAndBackingTracks() {
        let initial = BandStateSnapshot(
            tracks: [
                Track(id: 1, number: 1, name: "REC", volume: 1.0),
                Track(id: 2, number: 2, name: "Drums", volume: 1.0, parent: 1),
                Track(id: 3, number: 3, name: "Bass", volume: 1.0, parent: 1),
                Track(id: 4, number: 4, name: "Vocals", volume: 1.0, parent: 1),
                Track(id: 10, number: 5, name: "Backing Tracks", volume: 1.0),
                Track(id: 11, number: 6, name: "BT Drums", volume: 0.0, parent: 10),
                Track(id: 12, number: 7, name: "BT Bass", volume: 1.0, parent: 10),
                Track(id: 20, number: 8, name: "IEM OUT", volume: 1.0),
                Track(
                    id: 21,
                    number: 9,
                    name: "Singer",
                    volume: 1.0,
                    output: true,
                    receives: [
                        Receive(src: 2, volume: 0.8, mute: false),   // slot 0: Drums
                        Receive(src: 11, volume: 1.0, mute: false),  // slot 1: BT Drums (must be hidden)
                        Receive(src: 3, volume: 0.7, mute: false),   // slot 2: Bass (must keep index 2!)
                        Receive(src: 12, volume: 0.9, mute: false),  // slot 3: BT Bass (must be hidden)
                        Receive(src: 4, volume: 1.0, mute: false),   // slot 4: Vocals (must keep index 4!)
                    ],
                    parent: 20
                ),
            ]
        )

        var state = BandState().applying(.state(initial), nowMs: 0)
        let groups = state.groups()
        #expect(groups.inputs.map(\.name) == ["Drums", "Bass", "Vocals"])
        #expect(groups.backingTracks.map(\.name) == ["BT Drums", "BT Bass"])
        #expect(groups.iemOutputs.map(\.name) == ["Singer"])

        // Monitor receives exclude backing tracks while preserving original REAPER receive indices (0, 2, 4)
        let singer = groups.iemOutputs[0]
        let monitorRows = state.monitorReceives(of: singer)
        #expect(monitorRows.map(\.source.name) == ["Drums", "Bass", "Vocals"])
        #expect(monitorRows.map(\.index) == [0, 2, 4])

        // Dynamic project structure change: add Piano in REC, rename Vocals -> Lead Vocals, remove BT Drums
        var updatedTracks = initial.tracks.filter { $0.id != 11 }
        if let vIdx = updatedTracks.firstIndex(where: { $0.id == 4 }) {
            updatedTracks[vIdx].name = "Lead Vocals"
        }
        updatedTracks.insert(Track(id: 5, number: 5, name: "Piano", volume: 1.0, parent: 1), at: 4)
        state = state.applying(.state(BandStateSnapshot(tracks: updatedTracks)), nowMs: 1000)

        let updatedGroups = state.groups()
        #expect(updatedGroups.inputs.map(\.name) == ["Drums", "Bass", "Lead Vocals", "Piano"])
        #expect(updatedGroups.backingTracks.map(\.name) == ["BT Bass"])

        // Custom folder keywords override
        let customPattern = FolderRules.pattern(fromKeywords: "ENREGISTREMENT, LIVE", fallback: FolderRules.defaultInputsPattern)
        let customRules = FolderRules(inputsPattern: customPattern)
        #expect(state.groups(rules: customRules).inputs.isEmpty)
    }

    @Test("Grouped Inputs layout: subfolders, Drum bus without grandchildren, FX exclusions, root opt-in and flat fallback")
    func testInputLayoutGroupedAndFlat() {
        let groupedSnap = BandStateSnapshot(
            tracks: [
                Track(id: 1, number: 1, name: "REC", volume: 1.0),
                Track(id: 10, number: 2, name: "VOICES", volume: 1.0, parent: 1),
                Track(id: 11, number: 3, name: "Lead Vocal", volume: 1.0, parent: 10),
                Track(id: 12, number: 4, name: "Back Vocal", volume: 1.0, parent: 10),
                Track(id: 20, number: 5, name: "INSTRUS", volume: 1.0, parent: 1),
                Track(id: 21, number: 6, name: "Drum complete", volume: 1.0, parent: 20),
                Track(id: 22, number: 7, name: "Drum", volume: 1.0, parent: 20),
                Track(id: 23, number: 8, name: "Caisse claire", volume: 1.0, parent: 22),
                Track(id: 24, number: 9, name: "Grosse caisse", volume: 1.0, parent: 22),
                Track(id: 25, number: 10, name: "Bass", volume: 1.0, parent: 20),
                Track(id: 26, number: 11, name: "Parallel Comp", volume: 1.0, parent: 20),
                Track(id: 30, number: 12, name: "Plate", volume: 1.0, parent: 1),
                Track(id: 31, number: 13, name: "Reverb", volume: 1.0, parent: 1),
            ]
        )

        var state = BandState().applying(.state(groupedSnap), nowMs: 0)
        let defaultLayout = state.inputLayout()
        #expect(defaultLayout.hasSubfolders)
        #expect(defaultLayout.groupCandidates.map(\.name) == ["VOICES", "INSTRUS"])
        #expect(defaultLayout.rootLeafCandidates.map(\.name) == ["Plate", "Reverb"])
        #expect(defaultLayout.sections.map(\.title) == ["VOICES", "INSTRUS"])
        #expect(defaultLayout.sections[0].tracks.map(\.name) == ["Lead Vocal", "Back Vocal"])
        // Drum appears, its children (Caisse claire, Grosse caisse) do NOT, and Parallel Comp is excluded by keyword
        #expect(defaultLayout.sections[1].tracks.map(\.name) == ["Drum complete", "Drum", "Bass"])

        // Uncheck VOICES, manually hide INSTRUS/Bass, and opt-in root track Plate
        let customDisplay = InputDisplayRules(
            hiddenGroups: ["VOICES"],
            includedRootTracks: ["Plate"],
            excludedKeywords: InputDisplayRules.defaultExcludedKeywords,
            hiddenTracks: [InputDisplayRules.trackKey(groupName: "INSTRUS", trackName: "Bass")]
        )
        let customLayout = state.inputLayout(display: customDisplay)
        #expect(customLayout.sections.map(\.title) == ["INSTRUS", "Autres (racine)"])
        #expect(customLayout.sections[0].tracks.map(\.name) == ["Drum complete", "Drum"])
        #expect(customLayout.sections[1].tracks.map(\.name) == ["Plate"])

        // Flat layout compatibility (classic INPUTS with no subfolders)
        state = BandState().applying(.state(sampleSnapshot()), nowMs: 0)
        let flatLayout = state.inputLayout()
        #expect(!flatLayout.hasSubfolders)
        #expect(flatLayout.sections.count == 1)
        #expect(flatLayout.sections[0].tracks.map(\.name) == ["Kick", "Vocals"])
    }

    @Test("v0.4.0 protocol extensions: rec_arm, count-in, GainDelta rec_arm, bus arm propagation, and backwards compatibility")
    func testRecArmAndCountInProtocol() throws {
        // 1. Backwards compatibility: stock snapshot without recArm / countIn reports false capabilities
        let stockState = BandState().applying(.state(sampleSnapshot()), nowMs: 0)
        #expect(!stockState.supportsTrackRecArm)
        #expect(!stockState.supportsCountIn)

        // 2. Track with recArm + Transport with countIn round-trip
        let track = Track(id: 22, number: 7, name: "Drum", volume: 1.0, parent: 20, recArm: false)
        let decodedTrack = try Track(protobuf: track.encoded())
        #expect(decodedTrack == track)
        #expect(decodedTrack.recArm == false)

        let transport = TransportStatus(
            state: .stopped,
            posMs: 12_000,
            repeatOn: false,
            recording: false,
            metronome: true,
            countInRec: true,
            countInPlay: false
        )
        let decodedTransport = try TransportStatus(protobuf: transport.encoded())
        #expect(decodedTransport == transport)
        #expect(decodedTransport.metronome == true)
        #expect(decodedTransport.countInRec == true)
        #expect(decodedTransport.countInPlay == false)

        // 3. ClientMessage round-trip for SetTrackRecArm & SetMetronome
        let armMsg = ClientMessage.setTrackRecArm(track: 23, armed: true)
        #expect(try ClientMessage(protobuf: armMsg.encoded()) == armMsg)

        let metroMsg = ClientMessage.setMetronome(enabled: nil, countInRec: true, countInPlay: false)
        #expect(try ClientMessage(protobuf: metroMsg.encoded()) == metroMsg)

        // 4. Bus folder arm propagation (Drum -> Kick, Snare) + GainDelta recArm update
        let snap = BandStateSnapshot(
            tracks: [
                Track(id: 1, number: 1, name: "REC", volume: 1.0, recArm: false),
                Track(id: 20, number: 2, name: "INSTRUS", volume: 1.0, parent: 1, recArm: false),
                Track(id: 22, number: 3, name: "Drum", volume: 1.0, parent: 20, recArm: false),
                Track(id: 23, number: 4, name: "Kick", volume: 1.0, parent: 22, recArm: true),
                Track(id: 24, number: 5, name: "Snare", volume: 1.0, parent: 22, recArm: false),
                Track(id: 25, number: 6, name: "Bass", volume: 1.0, parent: 20, recArm: true),
            ]
        )
        var state = BandState()
            .applying(.state(snap), nowMs: 0)
            .applying(.transport(transport), nowMs: 0)

        #expect(state.supportsTrackRecArm)
        #expect(state.supportsCountIn)
        #expect(state.armedTrackCount == 2)

        let drum = state.track(id: 22)!
        #expect(state.recordTargetTracks(for: drum).map(\.id) == [23, 24])
        #expect(state.armState(for: drum) == .partial)

        let bass = state.track(id: 25)!
        #expect(state.recordTargetTracks(for: bass).map(\.id) == [25])
        #expect(state.armState(for: bass) == .armed)

        // Apply GainDelta arming Snare -> Drum becomes fully armed
        let delta = GainDelta(tracks: [TrackGain(track: 24, volume: 1.0, recArm: true)])
        let decodedDelta = try GainDelta(protobuf: delta.encoded())
        state = state.applying(.gains(decodedDelta), nowMs: 100)
        #expect(state.armState(for: state.track(id: 22)!) == .armed)
        #expect(state.armedTrackCount == 3)
    }

    @Test("v0.4.1 Click track detection, monitor receive preservation, and unified PLAY/REC count-in messages")
    func testClickTrackAndUnifiedCountIn() throws {
        // 1. Root Click track in sampleSnapshot is detected and stays visible in IEM monitorReceives
        let state = BandState().applying(.state(sampleSnapshot()), nowMs: 0)
        #expect(state.clickTrack()?.id == 4)
        #expect(state.clickTrack()?.name == "Click")

        let alice = state.groups().iemOutputs[0]
        let monitorNames = state.monitorReceives(of: alice).map(\.source.name)
        #expect(monitorNames.contains("Click"))

        // 2. French "Clic" track inside a folder, ignoring a folder named "Click Bus" and output tracks
        let nestedSnap = BandStateSnapshot(
            tracks: [
                Track(id: 1, number: 1, name: "Click Bus", volume: 1.0),
                Track(id: 2, number: 2, name: "Clic", volume: 0.75, parent: 1),
                Track(id: 3, number: 3, name: "Click Out", volume: 1.0, output: true),
            ]
        )
        let nestedState = BandState().applying(.state(nestedSnap), nowMs: 0)
        #expect(nestedState.clickTrack()?.id == 2)

        // 3. Custom click pattern override
        let customRules = FolderRules(
            clickPattern: FolderRules.pattern(fromKeywords: "Metronome, Tempo", fallback: FolderRules.defaultClickPattern)
        )
        #expect(nestedState.clickTrack(rules: customRules) == nil)

        let metroSnap = BandStateSnapshot(
            tracks: [
                Track(id: 9, number: 1, name: "Metronome Guide", volume: 1.0),
            ]
        )
        let metroState = BandState().applying(.state(metroSnap), nowMs: 0)
        #expect(metroState.clickTrack(rules: customRules)?.id == 9)

        // 4. Unified ON & OFF SetMetronome round-trips (both PLAY and REC count-in)
        let unifiedOn = ClientMessage.setMetronome(enabled: nil, countInRec: true, countInPlay: true)
        #expect(try ClientMessage(protobuf: unifiedOn.encoded()) == unifiedOn)

        let unifiedOff = ClientMessage.setMetronome(enabled: false, countInRec: false, countInPlay: false)
        #expect(try ClientMessage(protobuf: unifiedOff.encoded()) == unifiedOff)
    }
}
