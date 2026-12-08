import Foundation
import BandControlKit

/// Outil CLI pour tester le protocole BandControl en direct sur macOS contre REAPER (`BANDCONTROL_TCP=127.0.0.1:47011`)
/// ou le simulateur `bandctl sim --tcp 127.0.0.1:47011`.
@main
struct BandControlCLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || args.contains("-h") {
            printUsage()
            return
        }

        var secretCode = ProcessInfo.processInfo.environment["BANDCONTROL_SECRET"]
        var tcpAddr = ProcessInfo.processInfo.environment["BANDCONTROL_TCP"] ?? "127.0.0.1:47011"
        var clientName = Host.current().localizedName ?? "iPhone-Mac-CLI"
        var interactive = true

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--secret", "-s":
                if i + 1 < args.count { secretCode = args[i + 1]; i += 1 }
            case "--tcp", "-t":
                if i + 1 < args.count { tcpAddr = args[i + 1]; i += 1 }
            case "--url", "-u":
                if i + 1 < args.count {
                    do {
                        let info = try PairingInfo(url: args[i + 1])
                        secretCode = info.secret.code
                        if let t = info.tcp { tcpAddr = t }
                    } catch {
                        fputs("Erreur URL d'appairage : \(error)\n", stderr)
                        exit(1)
                    }
                    i += 1
                }
            case "--name", "-n":
                if i + 1 < args.count { clientName = args[i + 1]; i += 1 }
            case "--once":
                interactive = false
            case "--info":
                let code = secretCode ?? "AAAAAAAAAAAAAAAAAAAAAAAAAA"
                do {
                    let s = try PairingSecret(code: code)
                    print("Code Base32    : \(s.code)")
                    print("Code affiché   : \(s.displayCode)")
                    print("Service UUIDv8 : \(BandCrypto.serviceUUIDString(s))")
                    print("URL appairage  : \(PairingInfo(secret: s, name: "REAPER", tcp: tcpAddr).url)")
                    return
                } catch {
                    fputs("Code invalide : \(error)\n", stderr)
                    exit(1)
                }
            default:
                if arg.hasPrefix("bandcontrol://") {
                    if let info = try? PairingInfo(url: arg) {
                        secretCode = info.secret.code
                        if let t = info.tcp { tcpAddr = t }
                    }
                } else if secretCode == nil {
                    secretCode = arg
                }
            }
            i += 1
        }

        guard let code = secretCode else {
            printUsage()
            exit(1)
        }

        let secret: PairingSecret
        do {
            secret = try PairingSecret(code: code)
        } catch {
            fputs("Code d'appairage invalide (\(code)) : \(error)\n", stderr)
            exit(1)
        }

        print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
        print("BandControl Swift CLI")
        print("• Serveur TCP    : \(tcpAddr)")
        print("• Code appairage : \(secret.displayCode)")
        print("• Service UUID   : \(BandCrypto.serviceUUIDString(secret))")
        print("• Nom du client  : \(clientName)")
        print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")

        let link: TcpLink
        do {
            link = try TcpLink(address: tcpAddr)
        } catch {
            fputs("❌ \(error)\n", stderr)
            fputs("Astuce : lance REAPER avec BANDCONTROL_TCP=\(tcpAddr) BANDCONTROL_SECRET=\(secret.code)\n", stderr)
            exit(1)
        }

        let session = ClientSession(secret: secret, name: clientName, maxPacket: link.maxPacket)
        let lock = NSLock()
        var latestState = BandStateSnapshot()

        do {
            try link.send(session.hello())
        } catch {
            fputs("❌ Erreur d'envoi Hello : \(error)\n", stderr)
            exit(1)
        }

        // Thread de lecture des paquets serveur
        let readerDone = DispatchSemaphore(value: 0)
        let gotFirstState = DispatchSemaphore(value: 0)
        var didSignalFirstState = false

        Thread.detachNewThread {
            defer { readerDone.signal() }
            while true {
                let packet: Data
                do {
                    packet = try link.receivePacket()
                } catch {
                    print("\n🔌 Connexion fermée.")
                    break
                }

                lock.lock()
                let events: [ClientEvent]
                do {
                    events = try session.receive(packet)
                } catch {
                    lock.unlock()
                    fputs("\n❌ Erreur protocole : \(error)\n", stderr)
                    link.close()
                    break
                }
                lock.unlock()

                for event in events {
                    switch event {
                    case let .send(packets):
                        try? link.send(packets)
                    case let .authenticated(sid, serverName):
                        print("✅ Authentifié auprès de « \(serverName) » (session #\(sid))")
                    case let .message(msg):
                        switch msg {
                        case let .state(state):
                            lock.lock()
                            latestState = state
                            lock.unlock()
                            printState(state)
                            if !didSignalFirstState {
                                didSignalFirstState = true
                                gotFirstState.signal()
                            }
                        case let .transport(t):
                            let stateStr: String
                            switch t.state {
                            case .stopped: stateStr = "⏹ Arrêté"
                            case .playing: stateStr = "▶️ Lecture"
                            case .paused:  stateStr = "⏸ Pause"
                            case let .unknown(v): stateStr = "?(\(v))"
                            }
                            let sec = Double(t.posMs) / 1000.0
                            print(String(format: "⏱ Transport : %@ | %.1fs | repeat=%@ | rec=%@",
                                         stateStr, sec,
                                         t.repeatOn ? "oui" : "non",
                                         t.recording ? "oui" : "non"))
                        case let .gains(delta):
                            for tg in delta.tracks {
                                let db = FaderLaw.format(FaderLaw.gainToDB(tg.volume))
                                print("🎚 Piste #\(tg.track) → \(db) dB")
                            }
                            for rg in delta.receives {
                                let db = FaderLaw.format(FaderLaw.gainToDB(rg.volume))
                                print("🎧 Receive piste #\(rg.track)[\(rg.index)] → \(db) dB\(rg.mute ? " (MUET)" : "")")
                            }
                        case let .meters(m):
                            let levels = m.peaks.map { b -> String in
                                if let db = MeterLevel.decode(b) {
                                    return String(format: "%.1fdB", db)
                                }
                                return "-inf"
                            }.joined(separator: ", ")
                            print("📊 Vumètres (sub \(m.subscription)) : [\(levels)]")
                        case .goodbye:
                            print("👋 Le serveur a déconnecté cette session (Goodbye).")
                            link.close()
                        case .welcome, .unknown:
                            break
                        }
                    }
                }
            }
        }

        if !interactive {
            _ = gotFirstState.wait(timeout: .now() + 5.0)
            link.close()
            _ = readerDone.wait(timeout: .now() + 1.0)
            return
        }

        print("\nCommandes interactives : play | pause | stop | repeat | goto <regionID> [markerID] | vol <trackID> <dB> | state | quit")
        while let line = readLine() {
            let parts = line.split(separator: " ").map(String.init)
            guard let cmd = parts.first?.lowercased() else { continue }
            var clientMsg: ClientMessage?

            switch cmd {
            case "play":
                clientMsg = .transport(.play)
            case "pause":
                clientMsg = .transport(.pause)
            case "stop":
                clientMsg = .transport(.stop)
            case "rec", "record":
                clientMsg = .transport(.record)
            case "repeat":
                clientMsg = .transport(.toggleRepeat)
            case "goto":
                if parts.count >= 2, let reg = UInt32(parts[1]) {
                    let mk = parts.count >= 3 ? UInt32(parts[2]) : nil
                    clientMsg = .goto(region: reg, marker: mk)
                } else {
                    print("Usage : goto <regionID> [markerID]")
                }
            case "vol":
                if parts.count >= 3, let tr = UInt32(parts[1]), let db = Float(parts[2]) {
                    clientMsg = .setTrackVolume(track: tr, volume: FaderLaw.dbToGain(db))
                } else {
                    print("Usage : vol <trackID> <dB>")
                }
            case "state":
                lock.lock()
                let st = latestState
                lock.unlock()
                printState(st)
            case "quit", "exit", "q":
                link.close()
                return
            default:
                print("Commande inconnue : \(cmd)")
            }

            if let msg = clientMsg {
                lock.lock()
                let packets = try? session.send(msg)
                lock.unlock()
                if let packets {
                    try? link.send(packets)
                } else {
                    print("⚠️ Session non prête.")
                }
            }
        }
        link.close()
        _ = readerDone.wait(timeout: .now() + 1.0)
    }

    private static func printState(_ state: BandStateSnapshot) {
        print("\n📋 État REAPER reçu (\(state.tracks.count) pistes, \(state.regions.count) régions/morceaux, \(state.markers.count) marqueurs)")
        if !state.regions.isEmpty {
            print("  🎵 Setlist / Régions :")
            for r in state.regions {
                let dur = Double(r.endMs - r.startMs) / 1000.0
                print(String(format: "     • [%d] %@ (%.1fs)", r.id, r.name, dur))
            }
        }
        let mixes = state.tracks.filter { $0.output }
        if !mixes.isEmpty {
            print("  🎧 Mixes IEM (pistes avec sortie matérielle + receives) :")
            let namesByID = Dictionary(uniqueKeysWithValues: state.tracks.map { ($0.id, $0.name) })
            for mix in mixes {
                let db = FaderLaw.format(FaderLaw.gainToDB(mix.volume))
                print("     • [id=\(mix.id) #\(mix.number)] \(mix.name) — Master \(db) dB (\(mix.receives.count) sources)")
                for (idx, rcv) in mix.receives.enumerated() {
                    let srcName = namesByID[rcv.src] ?? "Track \(rcv.src)"
                    let rdb = FaderLaw.format(FaderLaw.gainToDB(rcv.volume))
                    print("         [\(idx)] ← \(srcName) (src=\(rcv.src)) : \(rdb) dB\(rcv.mute ? " [MUET]" : "")")
                }
            }
        }
    }

    private static func printUsage() {
        print("""
        Usage :
          bandcontrol-cli --secret <CODE_BASE32> [--tcp 127.0.0.1:47011] [--once]
          bandcontrol-cli --url "bandcontrol://pair?s=<CODE>&n=REAPER&t=127.0.0.1:47011"
          bandcontrol-cli --info --secret <CODE_BASE32>
        """)
    }
}
