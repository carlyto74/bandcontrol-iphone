import SwiftUI
import BandControlKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public struct ContentView: View {
    private enum AppTab: Hashable {
        case setlist
        case mix
        case backing
        case inputs
        case connection
    }

    @ObservedObject private var store: BandControlStore
    @State private var selectedTab: AppTab = .mix
    @State private var showQRScanner = false
    @State private var showQRShare = false
    @State private var showInputsDisplay = false
    @State private var showFolderRules = false
    @State private var showAdvancedTCP = false
    @State private var showLogs = false
    @State private var isPressingRecButton = false
    @State private var isPressingStopRec = false

    public init(store: BandControlStore) {
        self.store = store
    }

    private var showBackingTab: Bool {
        !store.state.loaded || !store.backingTracks.isEmpty
    }

    private var showInputsTab: Bool {
        !store.state.loaded || store.hasRawInputs || store.clickTrack != nil
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            TabView(selection: $selectedTab) {
                setlistView
                    .tabItem { Label("Setlist", systemImage: "list.number") }
                    .tag(AppTab.setlist)
                mixView
                    .tabItem { Label("Mon retour", systemImage: "slider.horizontal.3") }
                    .tag(AppTab.mix)
                if showBackingTab {
                    backingView
                        .tabItem { Label("Backing tracks", systemImage: "waveform") }
                        .tag(AppTab.backing)
                }
                if showInputsTab {
                    inputsView
                        .tabItem { Label("Inputs", systemImage: "mic.fill") }
                        .tag(AppTab.inputs)
                }
                connectionView
                    .tabItem { Label("Connexion", systemImage: "dot.radiowaves.left.and.right") }
                    .tag(AppTab.connection)
            }
        }
        .onChange(of: store.state.tracks) { _ in
            if selectedTab == .backing && !showBackingTab {
                selectedTab = .mix
            } else if selectedTab == .inputs && !showInputsTab {
                selectedTab = .mix
            }
        }
        .preferredColorScheme(.dark)
        .tint(.cyan)
        #if os(iOS)
        .sheet(isPresented: $showQRScanner) {
            QRScannerSheet { scanned in
                store.applyScannedPairingPayload(scanned)
            }
        }
        #endif
        .sheet(isPresented: $showQRShare) {
            if let shareURL = store.sharePairingURL {
                QRShareView(urlString: shareURL, serverName: store.pairedServerName)
            }
        }
        .sheet(isPresented: $showInputsDisplay) {
            inputsDisplaySheet
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("BANDCONTROL").font(.caption.weight(.bold)).tracking(1.8).foregroundStyle(.cyan)
                Text(store.currentMix?.name ?? "Retour personnel")
                    .font(.title3.bold())
                    .lineLimit(1)
            }
            Spacer()
            if store.isRecording {
                Button {
                    selectedTab = .inputs
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 7, height: 7)
                        Text("REC")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.red, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Button {
                selectedTab = .connection
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                    Text(store.connectionMode.badgeText)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.white.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .background(Color.black)
    }

    private var statusColor: Color {
        switch store.connectionMode {
        case .connectedBLE, .connectedTCP: return .green
        case .connecting: return .cyan
        case .demo: return .orange
        case .disconnected: return .red
        }
    }

    // MARK: - Onglet Setlist & Transport

    private var setlistView: some View {
        NavigationStack {
            List {
                if store.isRecording {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: "record.circle.fill")
                                .foregroundStyle(.red)
                            Text("Enregistrement en cours — changement de morceau bloqué.")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.red)
                        }
                    }
                }
                if store.state.hasSetlist() {
                    Section {
                        Picker("Affichage", selection: $store.regionView) {
                            ForEach(RegionView.allCases, id: \.self) { v in
                                Text(v.rawValue).tag(v)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                Section("MORCEAUX (\(store.displayedRegions.count))") {
                    ForEach(store.displayedRegions) { region in
                        let markers = store.state.markers(in: region)
                        let isCurrent = store.activeRegion?.id == region.id
                        Button {
                            store.selectRegion(region)
                        } label: {
                            HStack {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(color(fromRGB: region.color))
                                    .frame(width: 5, height: 42)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(region.name)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    let subtitle = markers.isEmpty
                                        ? formatDuration(ms: region.endMs - region.startMs)
                                        : markers.map(\.name).joined(separator: " · ")
                                    Text(subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if isCurrent {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.cyan)
                                }
                            }
                        }
                        .disabled(store.isRecording)
                        .opacity(store.isRecording ? 0.55 : 1.0)
                    }
                }
                Section {
                    transportControls
                }
            }
            .navigationTitle("Setlist")
        }
    }

    // MARK: - Onglet Mix IEM (avec FaderLaw en dB)

    private var mixView: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    transportControls

                    if store.iemMixes.count > 1 {
                        HStack {
                            Text("MON BUS IEM")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("Mix IEM", selection: $store.selectedMixTrackID) {
                                ForEach(store.iemMixes) { mix in
                                    Text(mix.name).tag(Optional(mix.id))
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                    }

                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("SOURCES DU MIX").font(.caption.bold()).tracking(1.4).foregroundStyle(.cyan)
                            Spacer()
                            Text("GAIN (dB)").font(.caption2.bold()).foregroundStyle(.secondary)
                        }
                        if store.currentMixReceives.isEmpty {
                            Text("Aucune source reçue pour ce bus IEM.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(store.currentMixReceives) { row in
                                receiveRow(row)
                            }
                        }
                    }
                    .padding()
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))

                    if let mix = store.currentMix {
                        masterSection(mix)
                    }
                }
                .padding()
            }
            .navigationTitle("Mon retour")
        }
    }

    private func receiveRow(_ row: ReceiveRow) -> some View {
        let db = FaderLaw.gainToDB(row.volume)
        let dbText = row.mute ? "MUET" : "\(FaderLaw.format(db)) dB"
        return VStack(spacing: 7) {
            HStack(spacing: 8) {
                Circle()
                    .fill(color(fromRGB: row.source.color))
                    .frame(width: 8, height: 8)
                Text(row.source.name)
                    .font(.body.weight(.medium))
                Spacer()
                Text(dbText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(row.mute ? .red : .secondary)
                Button {
                    store.toggleReceiveMute(row: row)
                } label: {
                    Image(systemName: row.mute ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 38, height: 34)
                        .background(row.mute ? Color.red.opacity(0.25) : Color.white.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
            Slider(
                value: Binding(
                    get: { Double(FaderLaw.gainToPosition(row.volume)) },
                    set: { store.setReceiveFaderPosition(Float($0), row: row) }
                ),
                in: 0...1
            )
            .disabled(row.mute)
        }
    }

    private func masterSection(_ mix: Track) -> some View {
        let db = FaderLaw.gainToDB(mix.volume)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("MASTER — \(mix.name.uppercased())")
                    .font(.caption.bold())
                    .tracking(1.2)
                Spacer()
                Text("\(FaderLaw.format(db)) dB")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(FaderLaw.gainToPosition(mix.volume)) },
                    set: { store.setMasterFaderPosition(Float($0)) }
                ),
                in: 0...1
            )
        }
        .padding()
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
    }

    private var transportControls: some View {
        HStack(spacing: 10) {
            Button { store.stepPrevious() } label: {
                Image(systemName: "backward.end.fill")
                    .font(.body)
                    .frame(width: 40, height: 50)
                    .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(store.isRecording)
            .opacity(store.isRecording ? 0.35 : 1.0)

            if store.isRecording {
                VStack(spacing: 2) {
                    Image(systemName: "stop.fill")
                        .font(.body)
                    Text("MAINT.")
                        .font(.system(size: 8, weight: .bold))
                }
                .foregroundStyle(.white)
                .frame(width: 48, height: 50)
                .background(
                    isPressingStopRec ? Color.red : Color.red.opacity(0.75),
                    in: RoundedRectangle(cornerRadius: 12)
                )
                .scaleEffect(isPressingStopRec ? 0.94 : 1.0)
                .contentShape(RoundedRectangle(cornerRadius: 12))
                .onLongPressGesture(minimumDuration: 0.7, maximumDistance: 24) {
                    triggerHaptic()
                    store.stopRecording()
                } onPressingChanged: { pressing in
                    isPressingStopRec = pressing
                }
            } else {
                Button { store.stop() } label: {
                    Image(systemName: "stop.fill")
                        .font(.title3)
                        .frame(width: 48, height: 50)
                        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                }
            }

            Button { store.togglePlayback() } label: {
                Image(systemName: store.isRecording ? "record.circle.fill" : (store.state.isPlaying ? "pause.fill" : "play.fill"))
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(store.isRecording ? Color.red.opacity(0.28) : Color.cyan, in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(store.isRecording ? .red : .black)
            }
            .disabled(store.isRecording)

            Button { store.stepNext() } label: {
                Image(systemName: "forward.end.fill")
                    .font(.body)
                    .frame(width: 40, height: 50)
                    .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(store.isRecording)
            .opacity(store.isRecording ? 0.35 : 1.0)

            VStack(alignment: .leading, spacing: 3) {
                Text(store.isRecording ? "● REC" : playStateLabel(store.state.transport.state))
                    .font(.caption.bold())
                    .foregroundStyle(store.isRecording ? .red : .primary)
                Text(store.activeRegion?.name ?? "Aucun morceau")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let mk = store.activeMarker {
                    Text(mk.name)
                        .font(.caption2)
                        .foregroundStyle(.cyan)
                        .lineLimit(1)
                }
            }
            .frame(width: 94, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding()
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - Onglet Backing tracks

    private var backingView: some View {
        let activeCount = store.backingTracks.filter { store.isBackingTrackOn($0) }.count
        return NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    transportControls

                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("PISTES BACKING (\(activeCount)/\(store.backingTracks.count) ON)")
                                .font(.caption.bold())
                                .tracking(1.4)
                                .foregroundStyle(.cyan)
                            Spacer()
                            Text("VOLUME (dB)")
                                .font(.caption2.bold())
                                .foregroundStyle(.secondary)
                        }
                        if store.backingTracks.isEmpty {
                            Text("Aucune piste trouvée dans le dossier Backing Tracks.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(store.backingTracks) { track in
                                backingTrackRow(track)
                            }
                        }
                    }
                    .padding()
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
                }
                .padding()
            }
            .navigationTitle("Backing tracks")
        }
    }

    private func backingTrackRow(_ track: Track) -> some View {
        let isOn = store.isBackingTrackOn(track)
        let db = FaderLaw.gainToDB(track.volume)
        let dbText = isOn ? "\(FaderLaw.format(db)) dB" : "OFF"
        return VStack(spacing: 7) {
            HStack(spacing: 8) {
                Circle()
                    .fill(color(fromRGB: track.color))
                    .frame(width: 8, height: 8)
                    .opacity(isOn ? 1.0 : 0.4)
                Text(track.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(isOn ? .primary : .secondary)
                Spacer()
                Text(dbText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isOn ? .cyan : .secondary)
                Button {
                    store.setBackingTrackEnabled(!isOn, track: track)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        Text(isOn ? "ON" : "OFF")
                            .font(.caption.bold())
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .foregroundStyle(isOn ? .black : .secondary)
                    .background(
                        isOn ? Color.cyan : Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                }
                .buttonStyle(.plain)
            }
            Slider(
                value: Binding(
                    get: { Double(FaderLaw.gainToPosition(track.volume)) },
                    set: { store.setBackingTrackFaderPosition(Float($0), track: track) }
                ),
                in: 0...1
            )
            .disabled(!isOn)
        }
    }

    // MARK: - Onglet Inputs (groupes REC / INPUTS, filtrage & enregistrement)

    private var inputsView: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    transportControls
                    recordingControlCard

                    if store.inputSections.isEmpty {
                        VStack(spacing: 12) {
                            Text("Aucune piste affichée.")
                                .font(.subheadline.weight(.medium))
                            Text("Touche ⚙︎ en haut à droite pour choisir les groupes affichés ou vérifier les exclusions.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button {
                                showInputsDisplay = true
                            } label: {
                                Label("Configurer l'affichage", systemImage: "gearshape")
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
                    } else {
                        ForEach(store.inputSections) { section in
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    Text("\(section.title.uppercased()) (\(section.tracks.count))")
                                        .font(.caption.bold())
                                        .tracking(1.4)
                                        .foregroundStyle(.cyan)
                                    Spacer()
                                    Text("GAIN PISTE (dB)")
                                        .font(.caption2.bold())
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(section.tracks) { track in
                                    inputTrackRow(track, groupName: section.folder?.name)
                                }
                            }
                            .padding()
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Inputs")
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button {
                        showInputsDisplay = true
                    } label: {
                        Label("Affichage", systemImage: "gearshape")
                    }
                }
            }
        }
    }

    private var recordingControlCard: some View {
        let recording = store.isRecording
        let armedCount = store.armedTrackCount
        let subtitle: String = {
            if recording {
                return "Maintenir 0,7 s pour arrêter la prise"
            }
            if store.supportsTrackRecArm {
                if armedCount == 0 {
                    return "Maintenir 0,7 s · Aucune piste armée"
                }
                let plural = armedCount > 1 ? "s" : ""
                return "Maintenir 0,7 s · \(armedCount) piste\(plural) armée\(plural)"
            }
            return "Maintenir 0,7 s · pistes armées dans REAPER"
        }()

        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: recording ? "stop.circle.fill" : "record.circle")
                    .font(.title2.bold())
                VStack(alignment: .leading, spacing: 2) {
                    Text(recording ? "ARRÊTER L'ENREGISTREMENT" : "ENREGISTRER (REC)")
                        .font(.subheadline.bold())
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(
                            !recording && store.supportsTrackRecArm && armedCount == 0
                                ? Color.orange
                                : (recording ? Color.white : Color.red)
                        )
                        .opacity(0.9)
                }
                Spacer()
            }
            .foregroundStyle(recording ? .white : .red)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(
                recording
                    ? (isPressingRecButton ? Color.red.opacity(0.85) : Color.red)
                    : (isPressingRecButton ? Color.red.opacity(0.28) : Color.red.opacity(0.14)),
                in: RoundedRectangle(cornerRadius: 14)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.red.opacity(recording ? 0.0 : 0.6), lineWidth: 1.2)
            )
            .scaleEffect(isPressingRecButton ? 0.98 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .onLongPressGesture(minimumDuration: 0.7, maximumDistance: 24) {
                triggerHaptic()
                if recording {
                    store.stopRecording()
                } else {
                    store.startRecording()
                }
            } onPressingChanged: { pressing in
                isPressingRecButton = pressing
            }

            if store.supportsCountIn || store.clickTrack != nil {
                clickAndCountInCard
            }
        }
    }

    private var clickAndCountInCard: some View {
        let isOn = store.isClickAndCountInEnabled
        let click = store.clickTrack
        let subtitle: String = {
            if isOn {
                if store.supportsCountIn, let click {
                    return "Précompte 1-2-3-4 puis piste « \(click.name) »"
                }
                if store.supportsCountIn {
                    return "Précompte 1-2-3-4 en lecture et enregistrement"
                }
                if let click {
                    return "Piste « \(click.name) » active"
                }
                return "Actif"
            } else {
                if store.supportsCountIn, let click {
                    return "Précompte et piste « \(click.name) » coupés"
                }
                if store.supportsCountIn {
                    return "Précompte coupé en lecture et enregistrement"
                }
                if let click {
                    return "Piste « \(click.name) » coupée"
                }
                return "Coupé"
            }
        }()

        return VStack(spacing: 10) {
            Toggle(
                isOn: Binding(
                    get: { store.isClickAndCountInEnabled },
                    set: { store.setClickAndCountInEnabled($0) }
                )
            ) {
                HStack(spacing: 10) {
                    Image(systemName: "metronome.fill")
                        .foregroundStyle(isOn ? .cyan : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Précompte & Clic (PLAY / REC)")
                            .font(.subheadline.weight(.medium))
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(store.isRecording)

            if let click {
                let audible = isOn && store.isClickTrackAudible
                let db = FaderLaw.gainToDB(click.volume)
                let dbText = audible ? "\(FaderLaw.format(db)) dB" : "OFF"
                Divider().opacity(0.25)
                VStack(spacing: 7) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(color(fromRGB: click.color))
                            .frame(width: 8, height: 8)
                            .opacity(audible ? 1.0 : 0.4)
                        Text(click.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(audible ? .primary : .secondary)
                        Spacer()
                        Text(dbText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(audible ? .cyan : .secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(FaderLaw.gainToPosition(click.volume)) },
                            set: { store.setClickTrackFaderPosition(Float($0)) }
                        ),
                        in: 0...1
                    )
                    .disabled(!isOn || store.isRecording)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private func inputTrackRow(_ track: Track, groupName: String?) -> some View {
        let db = FaderLaw.gainToDB(track.volume)
        let armState = store.armState(for: track)
        return VStack(spacing: 7) {
            HStack(spacing: 8) {
                Circle()
                    .fill(color(fromRGB: track.color))
                    .frame(width: 8, height: 8)
                Text(track.name)
                    .font(.body.weight(.medium))
                Spacer()
                Text("\(FaderLaw.format(db)) dB")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if store.supportsTrackRecArm {
                    Button {
                        store.toggleTrackRecArm(track)
                    } label: {
                        Text("R")
                            .font(.caption.bold())
                            .frame(width: 34, height: 30)
                            .foregroundStyle(armState == .armed ? .white : (armState == .partial ? .orange : .secondary))
                            .background(
                                armState == .armed
                                    ? Color.red
                                    : (armState == .partial ? Color.orange.opacity(0.22) : Color.white.opacity(0.08)),
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(armState == .partial ? Color.orange.opacity(0.8) : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isRecording)
                    .opacity(store.isRecording ? 0.45 : 1.0)
                }
            }
            Slider(
                value: Binding(
                    get: { Double(FaderLaw.gainToPosition(track.volume)) },
                    set: { store.setInputTrackFaderPosition(Float($0), track: track) }
                ),
                in: 0...1
            )
        }
        .contextMenu {
            Button(role: .destructive) {
                store.hideInputTrack(track, groupName: groupName)
            } label: {
                Label("Masquer cette piste", systemImage: "eye.slash")
            }
        }
    }

    private var inputsDisplaySheet: some View {
        let layout = store.inputLayout
        let hiddenKeys = store.inputDisplayRules.hiddenTracks.sorted()
        return NavigationStack {
            Form {
                if layout.hasSubfolders {
                    Section {
                        ForEach(layout.groupCandidates) { folder in
                            Toggle(
                                folder.name,
                                isOn: Binding(
                                    get: { store.isInputGroupEnabled(folder.name) },
                                    set: { store.setInputGroupEnabled($0, folderName: folder.name) }
                                )
                            )
                        }
                    } header: {
                        Text("GROUPES D'INSTRUMENTS")
                    } footer: {
                        Text("Seuls les enfants directs des groupes cochés sont affichés (par ex. le bus Drum sans ses sous-pistes).")
                    }

                    if !layout.rootLeafCandidates.isEmpty {
                        Section {
                            ForEach(layout.rootLeafCandidates) { track in
                                Toggle(
                                    track.name,
                                    isOn: Binding(
                                        get: { store.isRootInputTrackIncluded(track.name) },
                                        set: { store.setRootInputTrackIncluded($0, trackName: track.name) }
                                    )
                                )
                            }
                        } header: {
                            Text("PISTES HORS GROUPE (RACINE)")
                        } footer: {
                            Text("Masquées par défaut (traitements parallèles, réverbes, etc.). Active uniquement celles que tu souhaites voir dans Inputs.")
                        }
                    }
                }

                Section {
                    TextField("plate, reverb, delay, fx, parallel", text: $store.inputDisplayRules.excludedKeywords)
                        .autocorrectionDisabled()
                } header: {
                    Text("MOTS-CLÉS D'EXCLUSION")
                } footer: {
                    Text("Les pistes dont le nom contient un de ces mots (séparés par des virgules) sont masquées automatiquement.")
                }

                if !hiddenKeys.isEmpty {
                    Section {
                        ForEach(hiddenKeys, id: \.self) { key in
                            HStack {
                                Text(key)
                                    .font(.subheadline)
                                Spacer()
                                Button("Réafficher") {
                                    store.unhideInputTrack(key: key)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    } header: {
                        Text("PISTES MASQUÉES MANUELLEMENT (\(hiddenKeys.count))")
                    } footer: {
                        Text("Maintiens une piste dans l'onglet Inputs pour la masquer.")
                    }
                }

                if store.inputDisplayRules != .default {
                    Section {
                        Button(role: .destructive) {
                            store.resetInputDisplayRules()
                        } label: {
                            Label("Réinitialiser l'affichage par défaut", systemImage: "arrow.counterclockwise")
                        }
                    }
                }
            }
            .navigationTitle("Affichage Inputs")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") {
                        showInputsDisplay = false
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(.cyan)
    }

    // MARK: - Onglet Connexion (BLE + QR + TCP + Logs)

    private var connectionView: some View {
        NavigationStack {
            Form {
                Section("ÉTAT ACTUEL") {
                    HStack {
                        Image(systemName: store.connectionMode.isLive ? "checkmark.seal.fill" : "dot.radiowaves.left.and.right")
                            .foregroundStyle(statusColor)
                        Text(store.connectionMode.badgeText)
                            .font(.headline)
                    }
                    if store.connectionMode != .demo {
                        Button(role: .destructive) {
                            store.switchToDemo()
                        } label: {
                            Label("Déconnecter / Mode démo", systemImage: "xmark.circle")
                        }
                    }
                }

                Section("IDENTITÉ & APPAIRAGE") {
                    TextField("Nom de cet appareil (ex. iPhone Charles)", text: $store.clientName)
                    HStack {
                        TextField("Code Base32 (26 car.) ou URL bandcontrol://", text: $store.pairingCodeInput)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.characters)
                            #endif
                        Button {
                            pasteFromClipboard()
                        } label: {
                            Image(systemName: "doc.on.clipboard")
                        }
                        .buttonStyle(.bordered)
                    }

                    #if os(iOS)
                    Button {
                        showQRScanner = true
                    } label: {
                        Label("Scanner le QR code REAPER", systemImage: "qrcode.viewfinder")
                            .font(.headline)
                    }
                    #endif

                    if store.sharePairingURL != nil {
                        Button {
                            showQRShare = true
                        } label: {
                            Label("Partager le QR code au groupe", systemImage: "qrcode")
                        }
                    }
                }

                #if os(iOS)
                Section {
                    Button {
                        store.connectBLE()
                    } label: {
                        Label("Se connecter en Bluetooth LE", systemImage: "antenna.radiowaves.left.and.right")
                            .font(.headline)
                    }
                } header: {
                    Text("BLUETOOTH LE (REAPER)")
                } footer: {
                    Text("Lance REAPER sur l'ordinateur (avec BandControl.app dans la barre de menu macOS), puis touche « Se connecter ».")
                }

                Section {
                    DisclosureGroup("Connexion TCP (Debug / Réseau local)", isExpanded: $showAdvancedTCP) {
                        TextField("Adresse TCP (hôte:port)", text: $store.tcpAddressInput)
                            .autocorrectionDisabled()
                        Button {
                            store.connectTCP()
                        } label: {
                            Label("Se connecter en TCP", systemImage: "network")
                        }
                    }
                }
                #else
                Section {
                    TextField("Adresse TCP (hôte:port)", text: $store.tcpAddressInput)
                        .autocorrectionDisabled()
                    Button {
                        store.connectTCP()
                    } label: {
                        Label("Se connecter en TCP à REAPER", systemImage: "network")
                            .font(.headline)
                    }
                } header: {
                    Text("CONNEXION TCP (SUR LE MÊME MAC)")
                } footer: {
                    Text("Lance REAPER dans un Terminal avec : BANDCONTROL_TCP=127.0.0.1:47011 /Applications/REAPER.app/Contents/MacOS/REAPER")
                }

                Section {
                    Button {
                        store.connectBLE()
                    } label: {
                        Label("Se connecter en Bluetooth LE", systemImage: "antenna.radiowaves.left.and.right")
                    }
                } header: {
                    Text("CONNEXION BLUETOOTH LE (2e ORDINATEUR)")
                }
                #endif

                Section {
                    DisclosureGroup("Dossiers REAPER", isExpanded: $showFolderRules) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Dossier Inputs (par défaut : REC, INPUT, INPUTS)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("REC, INPUTS", text: $store.inputsFolderKeywords)
                                .autocorrectionDisabled()
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Dossier Backing tracks (par défaut : Backing Tracks, BT)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Backing Tracks, BT", text: $store.backingFolderKeywords)
                                .autocorrectionDisabled()
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Piste Click (par défaut : Clic, Click)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Clic, Click", text: $store.clickTrackKeywords)
                                .autocorrectionDisabled()
                        }
                        if !store.inputsFolderKeywords.isEmpty || !store.backingFolderKeywords.isEmpty || !store.clickTrackKeywords.isEmpty {
                            Button("Réinitialiser les noms par défaut") {
                                store.inputsFolderKeywords = ""
                                store.backingFolderKeywords = ""
                                store.clickTrackKeywords = ""
                            }
                            .font(.caption)
                        }
                    }
                } footer: {
                    Text("Laisse vide pour reconnaître automatiquement les dossiers « REC » / « INPUTS », « Backing Tracks » / « BT » et la piste « Clic » / « Click ».")
                }

                Section {
                    DisclosureGroup("Journal de diagnostic (\(store.diagnosticLogs.count))", isExpanded: $showLogs) {
                        if store.diagnosticLogs.isEmpty {
                            Text("Aucun événement enregistré.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            HStack {
                                Button {
                                    copyToClipboard(store.copyableLogs)
                                } label: {
                                    Label("Copier", systemImage: "doc.on.doc")
                                }
                                .buttonStyle(.bordered)
                                Spacer()
                                Button(role: .destructive) {
                                    store.clearLogs()
                                } label: {
                                    Label("Effacer", systemImage: "trash")
                                }
                                .buttonStyle(.bordered)
                            }
                            ForEach(Array(store.diagnosticLogs.reversed().enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Connexion")
        }
    }

    // MARK: - Helpers

    private func playStateLabel(_ s: PlayState) -> String {
        switch s {
        case .stopped: return "ARRÊTÉ"
        case .playing: return "LECTURE"
        case .paused: return "PAUSE"
        case .unknown: return "—"
        }
    }

    private func color(fromRGB rgb: UInt32?) -> Color {
        guard let rgb else { return .cyan }
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    private func formatDuration(ms: UInt32) -> String {
        let totalSec = Int(ms / 1000)
        return String(format: "%d:%02d", totalSec / 60, totalSec % 60)
    }

    private func pasteFromClipboard() {
        #if os(macOS)
        if let str = NSPasteboard.general.string(forType: .string) {
            store.pairingCodeInput = str.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #elseif canImport(UIKit)
        if let str = UIPasteboard.general.string {
            store.pairingCodeInput = str.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #endif
    }

    private func copyToClipboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
    }

    private func triggerHaptic() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif
    }
}
