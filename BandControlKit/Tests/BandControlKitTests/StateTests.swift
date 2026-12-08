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
}
