import Foundation
import SwiftUI
import BandControlKit
#if canImport(UIKit)
import UIKit
#endif

/// Modèle principal de l'application SwiftUI (iOS / macOS), raccordé à `BandControlKit`.
///
/// - Utilise le vrai modèle REAPER (`BandState`, `Track`, `ReceiveRow`, `Region`, `Marker`, `FaderLaw`).
/// - Gère 3 modes de fonctionnement :
///   1. **Mode Démo** (préchargé avec un vrai `BandStateSnapshot` réaliste pour tester l'interface hors ligne).
///   2. **Connexion Bluetooth LE** (`BleLink`, mode principal sur iPhone).
///   3. **Connexion TCP** (`TcpLink`, pour tester sur Mac ou Simulateur contre REAPER).
/// - Conserve un journal de diagnostic consultable et copiable directement dans l'app (pratique sans Xcode USB).
@MainActor
public final class BandControlStore: ObservableObject {
    public enum ConnectionMode: Equatable {
        case demo
        case connecting(String)
        case connectedBLE(serverName: String)
        case connectedTCP(serverName: String, address: String)
        case disconnected(String)

        public var badgeText: String {
            switch self {
            case .demo: return "Démo hors ligne"
            case let .connecting(s): return s
            case let .connectedBLE(name): return "\(name) (BLE)"
            case let .connectedTCP(name, _): return "\(name) (TCP)"
            case let .disconnected(reason): return reason
            }
        }

        public var isLive: Bool {
            switch self {
            case .connectedBLE, .connectedTCP: return true
            default: return false
            }
        }
    }

    @Published public private(set) var state: BandState
    @Published public private(set) var connectionMode: ConnectionMode = .demo {
        didSet { updateIdleTimer() }
    }
    @Published public var regionView: RegionView = .setlist
    @Published public var selectedMixTrackID: UInt32? {
        didSet {
            if let id = selectedMixTrackID, let name = state.track(id: id)?.name {
                UserDefaults.standard.set(name, forKey: Keys.preferredMixName)
            }
        }
    }
    @Published public var pairingCodeInput: String = ""
    @Published public var pairedServerName: String = "REAPER"
    @Published public var tcpAddressInput: String = "127.0.0.1:47011"
    @Published public var clientName: String
    @Published public var inputsFolderKeywords: String {
        didSet { UserDefaults.standard.set(inputsFolderKeywords, forKey: Keys.inputsFolderKeywords) }
    }
    @Published public var backingFolderKeywords: String {
        didSet { UserDefaults.standard.set(backingFolderKeywords, forKey: Keys.backingFolderKeywords) }
    }
    @Published public var clickTrackKeywords: String {
        didSet { UserDefaults.standard.set(clickTrackKeywords, forKey: Keys.clickTrackKeywords) }
    }
    @Published public var inputDisplayRules: InputDisplayRules {
        didSet { saveInputDisplayRules() }
    }
    @Published public private(set) var diagnosticLogs: [String] = []

    private enum Keys {
        static let clientName = "BandControl.clientName"
        static let pairingCode = "BandControl.pairingCode"
        static let serverName = "BandControl.serverName"
        static let tcpAddress = "BandControl.tcpAddress"
        static let lastSnapshot = "BandControl.lastSnapshot"
        static let preferredMixName = "BandControl.preferredMixName"
        static let inputsFolderKeywords = "BandControl.inputsFolderKeywords"
        static let backingFolderKeywords = "BandControl.backingFolderKeywords"
        static let clickTrackKeywords = "BandControl.clickTrackKeywords"
        static let inputDisplayRules = "BandControl.inputDisplayRules"
        static let rememberedBackingGains = "BandControl.rememberedBackingGains"
        static let rememberedClickGains = "BandControl.rememberedClickGains"
    }

    /// Seuil linéaire au-dessus duquel une piste Backing Track ou Click est considérée active (> -60 dB).
    private static let activeBackingMinGain: Float = 0.001

    private var rememberedBackingGains: [String: Float] = [:]
    private var rememberedClickGains: [String: Float] = [:]
    private var bleLink: BleLink?
    private var tcpLink: TcpLink?
    private var tcpSession: ClientSession?
    private let sessionLock = NSLock()
    private var hasAttemptedAutoConnect = false

    public init() {
        #if os(macOS)
        let defaultName = Host.current().localizedName ?? "Mac BandControl"
        #else
        let defaultName = "iPhone Musicien"
        #endif

        self.clientName = UserDefaults.standard.string(forKey: Keys.clientName) ?? defaultName
        self.pairedServerName = UserDefaults.standard.string(forKey: Keys.serverName) ?? "REAPER"
        self.inputsFolderKeywords = UserDefaults.standard.string(forKey: Keys.inputsFolderKeywords) ?? ""
        self.backingFolderKeywords = UserDefaults.standard.string(forKey: Keys.backingFolderKeywords) ?? ""
        self.clickTrackKeywords = UserDefaults.standard.string(forKey: Keys.clickTrackKeywords) ?? ""
        if let rawRules = UserDefaults.standard.data(forKey: Keys.inputDisplayRules),
           let decoded = try? JSONDecoder().decode(InputDisplayRules.self, from: rawRules) {
            self.inputDisplayRules = decoded
        } else {
            self.inputDisplayRules = .default
        }
        if let savedGains = UserDefaults.standard.dictionary(forKey: Keys.rememberedBackingGains) as? [String: Double] {
            self.rememberedBackingGains = savedGains.mapValues { Float($0) }
        }
        if let savedClickGains = UserDefaults.standard.dictionary(forKey: Keys.rememberedClickGains) as? [String: Double] {
            self.rememberedClickGains = savedClickGains.mapValues { Float($0) }
        }

        let envSecret = ProcessInfo.processInfo.environment["BANDCONTROL_SECRET"]
        let envTCP = ProcessInfo.processInfo.environment["BANDCONTROL_TCP"]
        var initialCode = envSecret ?? UserDefaults.standard.string(forKey: Keys.pairingCode) ?? ""
        var initialTCP = envTCP ?? UserDefaults.standard.string(forKey: Keys.tcpAddress) ?? "127.0.0.1:47011"

        // Arguments CLI sur macOS (`swift run BandControlApp --secret <CODE>`)
        let args = Array(CommandLine.arguments.dropFirst())
        for (idx, a) in args.enumerated() {
            if (a == "--secret" || a == "-s"), idx + 1 < args.count {
                initialCode = args[idx + 1]
            } else if (a == "--tcp" || a == "-t"), idx + 1 < args.count {
                initialTCP = args[idx + 1]
            } else if !a.hasPrefix("-"), a.count >= 26 {
                initialCode = a
            }
        }
        self.pairingCodeInput = initialCode
        self.tcpAddressInput = initialTCP

        // Si on a déjà vu un projet REAPER, on l'affiche en attendant la reconnexion ; sinon mode démo.
        let initialRules = FolderRules(
            inputsPattern: FolderRules.pattern(
                fromKeywords: UserDefaults.standard.string(forKey: Keys.inputsFolderKeywords) ?? "",
                fallback: FolderRules.defaultInputsPattern
            ),
            backingPattern: FolderRules.pattern(
                fromKeywords: UserDefaults.standard.string(forKey: Keys.backingFolderKeywords) ?? "",
                fallback: FolderRules.defaultBackingPattern
            ),
            clickPattern: FolderRules.pattern(
                fromKeywords: UserDefaults.standard.string(forKey: Keys.clickTrackKeywords) ?? "",
                fallback: FolderRules.defaultClickPattern
            )
        )
        if let saved = BandState.fromSnapshotString(UserDefaults.standard.string(forKey: Keys.lastSnapshot)),
           !initialCode.isEmpty {
            self.state = saved
            self.regionView = saved.defaultRegionView()
            self.selectedMixTrackID = Self.pickInitialMixID(in: saved, rules: initialRules)
            self.connectionMode = .disconnected("Hors ligne (dernier état)")
        } else {
            let demo = Self.makeDemoState()
            self.state = demo
            self.selectedMixTrackID = demo.groups(rules: initialRules).iemOutputs.first?.id ?? demo.outputs().first?.id
        }
        captureActiveBackingGains()
        captureActiveClickGain()
    }

    /// Appelé à l'apparition de la vue principale : sur iOS, reconnecte automatiquement en BLE si un code est enregistré.
    public func autoConnectIfPaired() {
        guard !hasAttemptedAutoConnect else { return }
        hasAttemptedAutoConnect = true
        #if os(iOS)
        if !pairingCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            appendLog("Reconnexion Bluetooth automatique au lancement…")
            connectBLE()
        }
        #endif
    }

    /// Gère l'ouverture d'un lien `bandcontrol://pair?s=...&n=...` (ex. scanné par l'app Appareil photo iOS).
    public func handleIncomingURL(_ url: URL) {
        let raw = url.absoluteString
        guard raw.hasPrefix("bandcontrol://pair?") else { return }
        applyScannedPairingPayload(raw)
    }

    /// Traite un QR code ou un code Base32 scanné et lance immédiatement la connexion BLE (ou TCP si `&t=` présent).
    public func applyScannedPairingPayload(_ payload: String) {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("bandcontrol://") {
            do {
                let info = try PairingInfo(url: trimmed)
                pairingCodeInput = info.secret.displayCode
                if !info.name.isEmpty { pairedServerName = info.name }
                if let t = info.tcp, !t.isEmpty {
                    tcpAddressInput = t
                    appendLog("QR code scanné (« \(pairedServerName) », TCP \(t))")
                    connectTCP()
                } else {
                    appendLog("QR code scanné (« \(pairedServerName) »)")
                    connectBLE()
                }
                return
            } catch {
                appendLog("QR code non reconnu : \(error)")
                connectionMode = .disconnected("QR code invalide")
                return
            }
        }
        // Sinon, tentative comme code Base32 brut
        if let secret = try? PairingSecret(code: trimmed) {
            pairingCodeInput = secret.displayCode
            appendLog("Code d'appairage scanné")
            connectBLE()
        } else {
            connectionMode = .disconnected("Code d'appairage invalide")
        }
    }

    /// URL `bandcontrol://pair?...` prête à être affichée en QR code pour appairer un autre musicien du groupe.
    public var sharePairingURL: String? {
        guard let secret = try? parsePairingInput() else { return nil }
        return PairingInfo(secret: secret, name: pairedServerName).url
    }

    public var copyableLogs: String {
        diagnosticLogs.joined(separator: "\n")
    }

    public func clearLogs() {
        diagnosticLogs.removeAll()
    }

    // MARK: - Sélecteurs pour la vue SwiftUI

    public var folderRules: FolderRules {
        FolderRules(
            inputsPattern: FolderRules.pattern(
                fromKeywords: inputsFolderKeywords,
                fallback: FolderRules.defaultInputsPattern
            ),
            backingPattern: FolderRules.pattern(
                fromKeywords: backingFolderKeywords,
                fallback: FolderRules.defaultBackingPattern
            ),
            clickPattern: FolderRules.pattern(
                fromKeywords: clickTrackKeywords,
                fallback: FolderRules.defaultClickPattern
            )
        )
    }

    public var iemMixes: [Track] {
        let g = state.groups(rules: folderRules).iemOutputs
        return g.isEmpty ? state.outputs() : g
    }

    public var backingTracks: [Track] {
        state.groups(rules: folderRules).backingTracks
    }

    public var inputTracks: [Track] {
        inputLayout.displayedTracks
    }

    public var inputLayout: InputLayout {
        state.inputLayout(rules: folderRules, display: inputDisplayRules)
    }

    public var inputSections: [InputSection] {
        inputLayout.sections
    }

    /// Vrai dès qu'un dossier `REC` / `INPUTS` contenant au moins une piste existe (garde l'onglet accessible même si tout est masqué).
    public var hasRawInputs: Bool {
        !state.groups(rules: folderRules).inputs.isEmpty
    }

    public var isRecording: Bool {
        state.isRecording
    }

    public var supportsTrackRecArm: Bool {
        state.supportsTrackRecArm
    }

    public var supportsCountIn: Bool {
        state.supportsCountIn
    }

    public var countInBeforeRec: Bool {
        state.transport.countInRec == true
    }

    public var countInBeforePlay: Bool {
        state.transport.countInPlay == true
    }

    /// Piste dédiée Click/Clic détectée dans le projet REAPER.
    public var clickTrack: Track? {
        state.clickTrack(rules: folderRules)
    }

    /// Vrai lorsque le volume de la piste Click est au-dessus du seuil audible (> -60 dB).
    public var isClickTrackAudible: Bool {
        (clickTrack?.volume ?? 0) >= Self.activeBackingMinGain
    }

    /// État unifié « Précompte & Clic (PLAY / REC) ».
    public var isClickAndCountInEnabled: Bool {
        if supportsCountIn {
            return countInBeforeRec || countInBeforePlay
        }
        return isClickTrackAudible
    }

    public var armedTrackCount: Int {
        state.armedTrackCount
    }

    public func armState(for track: Track) -> BandState.ArmState {
        state.armState(for: track)
    }

    public var currentMix: Track? {
        if let id = selectedMixTrackID, let t = state.track(id: id), t.output {
            return t
        }
        return iemMixes.first
    }

    /// Sources du mix IEM sélectionné, sans les pistes de Backing Tracks (gérées dans leur onglet dédié).
    public var currentMixReceives: [ReceiveRow] {
        guard let mix = currentMix else { return [] }
        return state.monitorReceives(of: mix, rules: folderRules)
    }

    public var displayedRegions: [Region] {
        state.regions(in: regionView)
    }

    public var activeRegion: Region? {
        state.currentRegion(posMs: Int64(state.transport.posMs))
    }

    public var activeMarker: Marker? {
        state.currentMarker(posMs: Int64(state.transport.posMs))
    }

    // MARK: - Actions de transport & setlist

    public func togglePlayback() {
        guard !isRecording else { return }
        let action: TransportAction = state.isPlaying ? .pause : .play
        if connectionMode == .demo {
            var t = state.transport
            t.state = state.isPlaying ? .paused : .playing
            state = state.applying(.transport(t), nowMs: Self.nowMs())
        } else {
            send(.transport(action))
        }
    }

    public func stop() {
        if connectionMode == .demo {
            var t = state.transport
            t.state = .stopped
            t.recording = false
            state = state.applying(.transport(t), nowMs: Self.nowMs())
        } else {
            send(.transport(.stop))
        }
    }

    public func startRecording() {
        guard !isRecording else { return }
        if connectionMode == .demo {
            var t = state.transport
            t.state = .playing
            t.recording = true
            state = state.applying(.transport(t), nowMs: Self.nowMs())
        } else {
            send(.transport(.record))
        }
        appendLog("Enregistrement démarré")
    }

    public func stopRecording() {
        guard isRecording else { return }
        stop()
        appendLog("Enregistrement arrêté")
    }

    public func toggleTrackRecArm(_ track: Track) {
        guard !isRecording else { return }
        let targets = state.recordTargetTracks(for: track)
        let shouldArm = state.armState(for: track) != .armed
        let delta = GainDelta(
            tracks: targets.map { TrackGain(track: $0.id, volume: $0.volume, recArm: shouldArm) }
        )
        state = state.applying(.gains(delta), nowMs: Self.nowMs())
        if connectionMode != .demo {
            for target in targets {
                send(.setTrackRecArm(track: target.id, armed: shouldArm))
            }
        }
        let actionLabel = shouldArm ? "armé" : "désarmé"
        if targets.count > 1 {
            appendLog("\(track.name) (\(targets.count) pistes) \(actionLabel)")
        } else {
            appendLog("\(track.name) \(actionLabel)")
        }
    }

    /// Bascule le mode unifié Précompte (PLAY + REC) et piste Click (volume mémorisé ↔ 0.0 / -inf).
    public func setClickAndCountInEnabled(_ enabled: Bool) {
        guard !isRecording else { return }
        if supportsCountIn {
            var t = state.transport
            t.countInRec = enabled
            t.countInPlay = enabled
            t.metronome = enabled
            state = state.applying(.transport(t), nowMs: Self.nowMs())
            if connectionMode != .demo {
                if enabled {
                    send(.setMetronome(enabled: nil, countInRec: true, countInPlay: true))
                } else {
                    send(.setMetronome(enabled: false, countInRec: false, countInPlay: false))
                }
            }
        }
        if let click = clickTrack {
            if enabled {
                let restored = rememberedClickGains[click.name].flatMap { $0 >= Self.activeBackingMinGain ? $0 : nil } ?? 1.0
                rememberClickGain(restored, forTrackNamed: click.name)
                setTrackGain(restored, trackID: click.id)
            } else {
                if click.volume >= Self.activeBackingMinGain {
                    rememberClickGain(click.volume, forTrackNamed: click.name)
                }
                setTrackGain(0.0, trackID: click.id)
            }
        }
        appendLog("Précompte & Clic \(enabled ? "activé" : "désactivé")")
    }

    /// Ajuste le fader de volume de la piste Click (`0.0...1.0` selon `FaderLaw`) et mémorise son niveau ON.
    public func setClickTrackFaderPosition(_ position: Float) {
        guard let click = clickTrack else { return }
        let gain = FaderLaw.positionToGain(position)
        if gain >= Self.activeBackingMinGain {
            rememberClickGain(gain, forTrackNamed: click.name)
        }
        setTrackGain(gain, trackID: click.id)
    }

    public func toggleRepeat() {
        if connectionMode == .demo {
            var t = state.transport
            t.repeatOn.toggle()
            state = state.applying(.transport(t), nowMs: Self.nowMs())
        } else {
            send(.transport(.toggleRepeat))
        }
    }

    public func selectRegion(_ region: Region, marker: Marker? = nil) {
        guard !isRecording else { return }
        if connectionMode == .demo {
            var t = state.transport
            t.posMs = marker?.posMs ?? region.startMs
            state = state.applying(.transport(t), nowMs: Self.nowMs())
        } else {
            send(.goto(region: region.id, marker: marker?.id))
        }
    }

    public func stepPrevious() {
        guard !isRecording else { return }
        let pos = Int64(state.transport.posMs)
        let grace = state.isPlaying ? BandState.previousGraceMs : 100
        if let target = state.previousTarget(posMs: pos, graceMs: grace, view: regionView) {
            selectRegion(target.region, marker: target.marker)
        }
    }

    public func stepNext() {
        guard !isRecording else { return }
        let pos = Int64(state.transport.posMs)
        if let target = state.nextTarget(posMs: pos, view: regionView) {
            selectRegion(target.region, marker: target.marker)
        }
    }

    // MARK: - Actions de mixage IEM (avec FaderLaw)

    /// Met à jour la position du fader (`0.0...1.0` selon `FaderLaw`) d'un receive du mix IEM sélectionné.
    public func setReceiveFaderPosition(_ position: Float, row: ReceiveRow) {
        guard let mix = currentMix else { return }
        let gain = FaderLaw.positionToGain(position)
        let delta = GainDelta(
            tracks: [],
            receives: [ReceiveGain(track: mix.id, index: row.index, volume: gain, mute: row.mute)]
        )
        state = state.applying(.gains(delta), nowMs: Self.nowMs())
        if connectionMode.isLive {
            send(.setReceive(track: mix.id, index: row.index, src: row.source.id, volume: gain, mute: nil))
        }
    }

    public func toggleReceiveMute(row: ReceiveRow) {
        guard let mix = currentMix else { return }
        let newMute = !row.mute
        let delta = GainDelta(
            tracks: [],
            receives: [ReceiveGain(track: mix.id, index: row.index, volume: row.volume, mute: newMute)]
        )
        state = state.applying(.gains(delta), nowMs: Self.nowMs())
        if connectionMode.isLive {
            send(.setReceive(track: mix.id, index: row.index, src: row.source.id, volume: nil, mute: newMute))
        }
    }

    /// Met à jour le fader Master du mix IEM sélectionné (`0.0...1.0` selon `FaderLaw`).
    public func setMasterFaderPosition(_ position: Float) {
        guard let mix = currentMix else { return }
        setTrackGain(FaderLaw.positionToGain(position), trackID: mix.id)
    }

    // MARK: - Actions Backing Tracks & Inputs (REC)

    /// Indique si une piste de Backing Track est actuellement active (audible, au-dessus de -60 dB).
    public func isBackingTrackOn(_ track: Track) -> Bool {
        track.volume >= Self.activeBackingMinGain
    }

    /// Bascule une piste de Backing Track entre OFF (`-inf dB`) et ON (dernier niveau mémorisé, `0.0 dB` par défaut).
    public func setBackingTrackEnabled(_ enabled: Bool, track: Track) {
        if enabled {
            let restored = rememberedBackingGains[track.name].flatMap { $0 >= Self.activeBackingMinGain ? $0 : nil } ?? 1.0
            rememberBackingGain(restored, forTrackNamed: track.name)
            setTrackGain(restored, trackID: track.id)
        } else {
            if track.volume >= Self.activeBackingMinGain {
                rememberBackingGain(track.volume, forTrackNamed: track.name)
            }
            setTrackGain(0.0, trackID: track.id)
        }
    }

    /// Ajuste le fader d'une piste de Backing Track (`0.0...1.0` selon `FaderLaw`) et mémorise son niveau ON.
    public func setBackingTrackFaderPosition(_ position: Float, track: Track) {
        let gain = FaderLaw.positionToGain(position)
        if gain >= Self.activeBackingMinGain {
            rememberBackingGain(gain, forTrackNamed: track.name)
        }
        setTrackGain(gain, trackID: track.id)
    }

    /// Ajuste le fader de gain d'une piste Input (`REC` / `INPUTS`, `0.0...1.0` selon `FaderLaw`).
    public func setInputTrackFaderPosition(_ position: Float, track: Track) {
        setTrackGain(FaderLaw.positionToGain(position), trackID: track.id)
    }

    // MARK: - Réglages d'affichage de l'onglet Inputs

    public func isInputGroupEnabled(_ folderName: String) -> Bool {
        !inputDisplayRules.hiddenGroups.contains { $0.caseInsensitiveCompare(folderName) == .orderedSame }
    }

    public func setInputGroupEnabled(_ enabled: Bool, folderName: String) {
        var next = inputDisplayRules
        next.hiddenGroups = next.hiddenGroups.filter { $0.caseInsensitiveCompare(folderName) != .orderedSame }
        if !enabled {
            next.hiddenGroups.insert(folderName)
        }
        inputDisplayRules = next
    }

    public func isRootInputTrackIncluded(_ trackName: String) -> Bool {
        inputDisplayRules.includedRootTracks.contains { $0.caseInsensitiveCompare(trackName) == .orderedSame }
    }

    public func setRootInputTrackIncluded(_ included: Bool, trackName: String) {
        var next = inputDisplayRules
        next.includedRootTracks = next.includedRootTracks.filter { $0.caseInsensitiveCompare(trackName) != .orderedSame }
        if included {
            next.includedRootTracks.insert(trackName)
        }
        inputDisplayRules = next
    }

    public func hideInputTrack(_ track: Track, groupName: String?) {
        let key = InputDisplayRules.trackKey(groupName: groupName, trackName: track.name)
        var next = inputDisplayRules
        next.hiddenTracks.insert(key)
        inputDisplayRules = next
    }

    public func unhideInputTrack(key: String) {
        var next = inputDisplayRules
        next.hiddenTracks.remove(key)
        inputDisplayRules = next
    }

    public func resetInputDisplayRules() {
        inputDisplayRules = .default
    }

    private func saveInputDisplayRules() {
        if let encoded = try? JSONEncoder().encode(inputDisplayRules) {
            UserDefaults.standard.set(encoded, forKey: Keys.inputDisplayRules)
        }
    }

    private func setTrackGain(_ gain: Float, trackID: UInt32) {
        let delta = GainDelta(tracks: [TrackGain(track: trackID, volume: gain)], receives: [])
        state = state.applying(.gains(delta), nowMs: Self.nowMs())
        if connectionMode.isLive {
            send(.setTrackVolume(track: trackID, volume: gain))
        }
    }

    private func rememberBackingGain(_ gain: Float, forTrackNamed name: String) {
        guard !name.isEmpty, gain >= Self.activeBackingMinGain else { return }
        rememberedBackingGains[name] = gain
        UserDefaults.standard.set(rememberedBackingGains.mapValues { Double($0) }, forKey: Keys.rememberedBackingGains)
    }

    private func captureActiveBackingGains() {
        var changed = false
        for bt in backingTracks where bt.volume >= Self.activeBackingMinGain {
            if rememberedBackingGains[bt.name] != bt.volume {
                rememberedBackingGains[bt.name] = bt.volume
                changed = true
            }
        }
        if changed {
            UserDefaults.standard.set(rememberedBackingGains.mapValues { Double($0) }, forKey: Keys.rememberedBackingGains)
        }
    }

    private func rememberClickGain(_ gain: Float, forTrackNamed name: String) {
        guard !name.isEmpty, gain >= Self.activeBackingMinGain else { return }
        rememberedClickGains[name] = gain
        UserDefaults.standard.set(rememberedClickGains.mapValues { Double($0) }, forKey: Keys.rememberedClickGains)
    }

    private func captureActiveClickGain() {
        guard let click = clickTrack, click.volume >= Self.activeBackingMinGain else { return }
        if rememberedClickGains[click.name] != click.volume {
            rememberedClickGains[click.name] = click.volume
            UserDefaults.standard.set(rememberedClickGains.mapValues { Double($0) }, forKey: Keys.rememberedClickGains)
        }
    }

    // MARK: - Connexion Bluetooth LE & TCP

    public func parsePairingInput() throws -> PairingSecret {
        let trimmed = pairingCodeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("bandcontrol://") {
            let info = try PairingInfo(url: trimmed)
            if let t = info.tcp { tcpAddressInput = t }
            if !info.name.isEmpty { pairedServerName = info.name }
            return info.secret
        }
        return try PairingSecret(code: trimmed)
    }

    public func connectBLE() {
        disconnect()
        do {
            let secret = try parsePairingInput()
            savePreferences()
            appendLog("Démarrage BLE (UUID \(BandCrypto.serviceUUIDString(secret)))")
            let link = BleLink(secret: secret, clientName: clientName)
            link.onLog = { [weak self] msg in
                Task { @MainActor in
                    self?.appendLog(msg)
                }
            }
            link.onStatusChange = { [weak self] status in
                Task { @MainActor in
                    self?.handleBLEStatus(status)
                }
            }
            link.onMessage = { [weak self] msg in
                Task { @MainActor in
                    self?.applyServerMessage(msg)
                }
            }
            self.bleLink = link
            link.start()
        } catch {
            appendLog("Code d'appairage invalide")
            connectionMode = .disconnected("Code d'appairage invalide")
        }
    }

    public func connectTCP() {
        disconnect()
        let secret: PairingSecret
        do {
            secret = try parsePairingInput()
        } catch {
            appendLog("Code d'appairage invalide")
            connectionMode = .disconnected("Code d'appairage invalide")
            return
        }
        savePreferences()
        let address = tcpAddressInput.trimmingCharacters(in: .whitespacesAndNewlines)
        connectionMode = .connecting("Connexion TCP à \(address)…")
        appendLog("Connexion TCP à \(address)…")

        let name = clientName
        Thread.detachNewThread { [weak self] in
            let link: TcpLink
            do {
                link = try TcpLink(address: address)
            } catch {
                Task { @MainActor in
                    self?.appendLog("TCP injoignable : \(error)")
                    self?.connectionMode = .disconnected("TCP injoignable (\(address))")
                }
                return
            }

            let session = ClientSession(secret: secret, name: name, maxPacket: link.maxPacket)
            Task { @MainActor in
                self?.tcpLink = link
                self?.tcpSession = session
            }

            do {
                try link.send(session.hello())
            } catch {
                Task { @MainActor in
                    self?.appendLog("Erreur envoi Hello TCP")
                    self?.connectionMode = .disconnected("Erreur d'envoi Hello TCP")
                }
                return
            }

            while true {
                guard let packet = try? link.receivePacket() else {
                    Task { @MainActor in
                        if case .connectedTCP = self?.connectionMode {
                            self?.appendLog("Connexion TCP fermée")
                            self?.connectionMode = .disconnected("Connexion TCP fermée")
                        }
                    }
                    break
                }

                guard let self else { break }
                self.sessionLock.lock()
                let events = try? session.receive(packet)
                self.sessionLock.unlock()

                guard let events else {
                    link.close()
                    Task { @MainActor in
                        self.appendLog("Erreur d'authentification TCP")
                        self.connectionMode = .disconnected("Erreur d'authentification")
                    }
                    break
                }

                for event in events {
                    switch event {
                    case let .send(packets):
                        try? link.send(packets)
                    case let .authenticated(_, serverName):
                        Task { @MainActor in
                            self.pairedServerName = serverName
                            UserDefaults.standard.set(serverName, forKey: Keys.serverName)
                            self.appendLog("Authentifié TCP sur « \(serverName) »")
                            self.connectionMode = .connectedTCP(serverName: serverName, address: address)
                        }
                    case let .message(msg):
                        Task { @MainActor in
                            self.applyServerMessage(msg)
                        }
                    }
                }
            }
        }
    }

    public func disconnect() {
        bleLink?.stop()
        bleLink = nil
        tcpLink?.close()
        tcpLink = nil
        tcpSession = nil
    }

    public func switchToDemo() {
        disconnect()
        let demo = Self.makeDemoState()
        state = demo
        selectedMixTrackID = demo.groups(rules: folderRules).iemOutputs.first?.id ?? demo.outputs().first?.id
        captureActiveBackingGains()
        captureActiveClickGain()
        connectionMode = .demo
    }

    private func send(_ command: ClientMessage) {
        if let bleLink {
            bleLink.send(command)
        } else if let tcpLink, let tcpSession {
            sessionLock.lock()
            let packets = try? tcpSession.send(command)
            sessionLock.unlock()
            if let packets {
                try? tcpLink.send(packets)
            }
        }
    }

    private func applyServerMessage(_ msg: ServerMessage) {
        if case .goodbye = msg {
            disconnect()
            connectionMode = .disconnected("Déconnecté par REAPER")
            return
        }
        let wasLoaded = state.loaded
        state = state.applying(msg, nowMs: Self.nowMs())
        captureActiveBackingGains()
        captureActiveClickGain()
        if case .state = msg {
            if !wasLoaded {
                regionView = state.defaultRegionView()
            }
            UserDefaults.standard.set(state.toSnapshotString(), forKey: Keys.lastSnapshot)
            appendLog("État reçu : \(state.tracks.count) pistes, \(state.regions.count) morceaux")
        }
        if selectedMixTrackID == nil || state.track(id: selectedMixTrackID!) == nil {
            selectedMixTrackID = Self.pickInitialMixID(in: state, rules: folderRules)
        }
    }

    private func handleBLEStatus(_ status: BleLink.Status) {
        switch status {
        case .idle:
            break
        case let .bluetoothUnavailable(reason):
            connectionMode = .disconnected(reason)
        case .scanning:
            connectionMode = .connecting("Recherche Bluetooth REAPER…")
        case let .connecting(name):
            connectionMode = .connecting("Connexion à \(name)…")
        case let .authenticating(name):
            connectionMode = .connecting("Authentification \(name)…")
        case let .ready(serverName, _):
            pairedServerName = serverName
            UserDefaults.standard.set(serverName, forKey: Keys.serverName)
            connectionMode = .connectedBLE(serverName: serverName)
        case let .disconnected(reason, _):
            connectionMode = .disconnected(reason)
        }
    }

    private func updateIdleTimer() {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = connectionMode.isLive
        #endif
    }

    private func appendLog(_ message: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        diagnosticLogs.append("[\(f.string(from: Date()))] \(message)")
        if diagnosticLogs.count > 60 {
            diagnosticLogs.removeFirst(diagnosticLogs.count - 60)
        }
    }

    private func savePreferences() {
        UserDefaults.standard.set(clientName, forKey: Keys.clientName)
        UserDefaults.standard.set(pairingCodeInput, forKey: Keys.pairingCode)
        UserDefaults.standard.set(pairedServerName, forKey: Keys.serverName)
        UserDefaults.standard.set(tcpAddressInput, forKey: Keys.tcpAddress)
    }

    private static func pickInitialMixID(in state: BandState, rules: FolderRules = .default) -> UInt32? {
        let grouped = state.groups(rules: rules).iemOutputs
        let mixes = grouped.isEmpty ? state.outputs() : grouped
        if let preferredName = UserDefaults.standard.string(forKey: Keys.preferredMixName),
           let match = mixes.first(where: { $0.name == preferredName }) {
            return match.id
        }
        return mixes.first?.id
    }

    private static func nowMs() -> Int64 {
        Int64(ProcessInfo.processInfo.systemUptime * 1000.0)
    }

    // MARK: - Projet REAPER de démonstration réaliste

    public static func makeDemoState() -> BandState {
        let snapshot = BandStateSnapshot(
            tracks: [
                Track(id: 1, number: 1, name: "REC", volume: 1.0, recArm: false),
                Track(id: 100, number: 2, name: "VOICES", volume: 1.0, parent: 1, recArm: false),
                Track(id: 6, number: 3, name: "Voix Lead", color: 0xFF006E, volume: 1.0, parent: 100, recArm: true),
                Track(id: 101, number: 4, name: "Chœurs", color: 0xFF5D8F, volume: FaderLaw.dbToGain(-3.0), parent: 100, recArm: false),
                Track(id: 110, number: 5, name: "INSTRUS", volume: 1.0, parent: 1, recArm: false),
                Track(id: 111, number: 6, name: "Drum complete", color: 0xFF6B35, volume: 1.0, parent: 110, recArm: false),
                Track(id: 2, number: 7, name: "Drum", color: 0xFF8C42, volume: 1.0, parent: 110, recArm: false),
                Track(id: 112, number: 8, name: "Caisse claire", color: 0xFF8C42, volume: 1.0, parent: 2, recArm: true),
                Track(id: 113, number: 9, name: "Grosse caisse", color: 0xFF8C42, volume: 1.0, parent: 2, recArm: true),
                Track(id: 3, number: 10, name: "Basse", color: 0x3A86FF, volume: 1.0, parent: 110, recArm: true),
                Track(id: 4, number: 11, name: "Guitare", color: 0x8338EC, volume: 1.0, parent: 110, recArm: false),
                Track(id: 5, number: 12, name: "Piano", color: 0x06D6A0, volume: 1.0, parent: 110, recArm: false),
                Track(id: 120, number: 13, name: "Plate", color: 0x6C757D, volume: 1.0, parent: 1, recArm: false),
                Track(id: 121, number: 14, name: "Reverb", color: 0x6C757D, volume: 1.0, parent: 1, recArm: false),
                Track(id: 8, number: 15, name: "Clic", color: 0xADB5BD, volume: 1.0, recArm: false),
                Track(id: 10, number: 16, name: "Backing Tracks", volume: 1.0),
                Track(id: 11, number: 17, name: "BT Batterie", color: 0xFF6B35, volume: 0.0, parent: 10),
                Track(id: 12, number: 18, name: "BT Basse", color: 0x3A86FF, volume: 0.0, parent: 10),
                Track(id: 13, number: 19, name: "BT Guitare", color: 0x8338EC, volume: 0.0, parent: 10),
                Track(id: 14, number: 20, name: "BT Piano", color: 0x06D6A0, volume: FaderLaw.dbToGain(-2.0), parent: 10),
                Track(id: 15, number: 21, name: "BT Voix", color: 0xFF006E, volume: 0.0, parent: 10),
                Track(id: 20, number: 22, name: "IEM OUT", volume: 1.0),
                Track(
                    id: 21,
                    number: 15,
                    name: "Mon Retour (IEM 1)",
                    volume: 1.0, // 0.0 dB
                    output: true,
                    receives: [
                        Receive(src: 2, volume: FaderLaw.dbToGain(-2.0), mute: false),
                        Receive(src: 3, volume: FaderLaw.dbToGain(-4.5), mute: false),
                        Receive(src: 4, volume: FaderLaw.dbToGain(-3.0), mute: false),
                        Receive(src: 5, volume: FaderLaw.dbToGain(-5.0), mute: false),
                        Receive(src: 6, volume: FaderLaw.dbToGain(+1.5), mute: false),
                        Receive(src: 11, volume: 1.0, mute: false),
                        Receive(src: 12, volume: 1.0, mute: false),
                        Receive(src: 13, volume: 1.0, mute: false),
                        Receive(src: 14, volume: 1.0, mute: false),
                        Receive(src: 15, volume: 1.0, mute: false),
                        Receive(src: 8, volume: FaderLaw.dbToGain(-10.0), mute: false),
                    ],
                    parent: 20
                ),
                Track(
                    id: 22,
                    number: 16,
                    name: "Batteur (IEM 2)",
                    volume: FaderLaw.dbToGain(-1.5),
                    output: true,
                    receives: [
                        Receive(src: 2, volume: FaderLaw.dbToGain(0.0), mute: false),
                        Receive(src: 3, volume: FaderLaw.dbToGain(-1.0), mute: false),
                        Receive(src: 6, volume: FaderLaw.dbToGain(-4.0), mute: false),
                        Receive(src: 14, volume: 1.0, mute: false),
                        Receive(src: 8, volume: FaderLaw.dbToGain(+3.0), mute: false),
                    ],
                    parent: 20
                ),
            ],
            regions: [
                Region(id: 1, name: "01 · Ouverture", startMs: 0, endMs: 195_000, color: 0x3A86FF),
                Region(id: 2, name: "02 · Horizon Nocturne", startMs: 200_000, endMs: 410_000, color: 0x8338EC),
                Region(id: 3, name: "03 · Rappel Final", startMs: 420_000, endMs: 630_000, color: 0xFF6B35),
            ],
            markers: [
                Marker(id: 1, name: "Intro", posMs: 0),
                Marker(id: 2, name: "Couplet 1", posMs: 32_000),
                Marker(id: 3, name: "Refrain", posMs: 78_000),
                Marker(id: 4, name: "Intro", posMs: 200_000),
                Marker(id: 5, name: "Pont", posMs: 310_000),
                Marker(id: 6, name: "Solo", posMs: 500_000),
            ],
            regionOrder: [
                RegionOrder(id: 1, disabled: false),
                RegionOrder(id: 2, disabled: false),
                RegionOrder(id: 3, disabled: false),
            ]
        )
        return BandState()
            .applying(.state(snapshot), nowMs: 0)
            .applying(
                .transport(
                    TransportStatus(
                        state: .stopped,
                        posMs: 0,
                        metronome: true,
                        countInRec: true,
                        countInPlay: true
                    )
                ),
                nowMs: 0
            )
    }
}
