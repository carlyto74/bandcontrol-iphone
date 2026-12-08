import Foundation
import CoreBluetooth

/// CoreBluetooth GATT central connecting to a BandControl peripheral (REAPER extension or `BandControl.app` on macOS).
///
/// Key CoreBluetooth invariants enforced for reliable iOS operation:
/// - Waits for `didUpdateNotificationStateFor` (`tx.isNotifying == true`) before sending `Hello`, so the server's
///   `Challenge` notification is never lost before CCCD subscription completes.
/// - Uses `peripheral.maximumWriteValueLength(for: .withoutResponse)` as the negotiated `ATT_MTU - 3` reported in
///   `Hello.max_packet` (since `.withResponse` reports 512 for long writes, which would oversize server notifications).
/// - Supports high-throughput `.withoutResponse` writes with flow control (`canSendWriteWithoutResponse` and
///   `peripheralIsReady(toSendWriteWithoutResponse:)`), falling back to `.withResponse` if needed.
/// - Uses a user-configured `clientName` (since iOS 16+ masks `UIDevice.current.name`).
/// - Delegates all framing, authentication, broadcast/unicast decryption and protobuf decoding to `ClientSession`.
public final class BleLink: NSObject {
    public enum Status: Equatable, Sendable {
        case idle
        case bluetoothUnavailable(String)
        case scanning
        case connecting(String)
        case authenticating(String)
        case ready(serverName: String, session: UInt8)
        case disconnected(reason: String, shouldReconnect: Bool)
    }

    public var onStatusChange: ((Status) -> Void)?
    public var onMessage: ((ServerMessage) -> Void)?
    public var onLog: ((String) -> Void)?

    private let secret: PairingSecret
    private let clientName: String
    private let serviceUUID: CBUUID
    private let rxUUID = CBUUID(string: BandCrypto.rxCharacteristicUUID)
    private let txUUID = CBUUID(string: BandCrypto.txCharacteristicUUID)
    private let queue: DispatchQueue

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?
    private var tx: CBCharacteristic?
    private var session: ClientSession?
    private var pendingWrites: [Data] = []
    private var shouldAutoReconnect = true
    private var hasStartedHandshake = false
    private var reconnectWorkItem: DispatchWorkItem?

    public init(secret: PairingSecret, clientName: String, queue: DispatchQueue = .main) {
        self.secret = secret
        self.clientName = clientName
        self.queue = queue
        self.serviceUUID = CBUUID(string: BandCrypto.serviceUUIDString(secret))
        super.init()
        self.central = CBCentralManager(delegate: self, queue: queue)
    }

    public func start() {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        shouldAutoReconnect = true

        if central.state == .unknown || central.state == .resetting {
            log("Bluetooth en cours d'initialisation (\(describeState(central.state)))…")
            onStatusChange?(.scanning)
            return
        }
        guard central.state == .poweredOn else {
            let reason = describeState(central.state)
            log("Bluetooth indisponible : \(reason)")
            onStatusChange?(.bluetoothUnavailable(reason))
            return
        }
        log("Scan BLE pour service \(serviceUUID.uuidString)")
        onStatusChange?(.scanning)
        central.scanForPeripherals(
            withServices: [serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    public func stop() {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        shouldAutoReconnect = false
        hasStartedHandshake = false
        pendingWrites.removeAll()
        if central.state == .poweredOn && central.isScanning {
            central.stopScan()
        }
        if let peripheral {
            central.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        rx = nil
        tx = nil
        session = nil
        log("BLE arrêté")
        onStatusChange?(.idle)
    }

    public func send(_ command: ClientMessage) {
        guard let session, session.isReady else { return }
        guard let packets = try? session.send(command) else { return }
        enqueueWrites(packets)
    }

    private func log(_ text: String) {
        onLog?(text)
    }

    private func scheduleReconnect(delay: TimeInterval = 1.5) {
        guard shouldAutoReconnect else { return }
        reconnectWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.shouldAutoReconnect, self.peripheral == nil else { return }
            self.start()
        }
        reconnectWorkItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func enqueueWrites(_ packets: [Data]) {
        pendingWrites.append(contentsOf: packets)
        flushWrites()
    }

    private func flushWrites() {
        guard let peripheral, let rx else { return }
        let supportsWithoutResponse = rx.properties.contains(.writeWithoutResponse)

        while !pendingWrites.isEmpty {
            if supportsWithoutResponse {
                guard peripheral.canSendWriteWithoutResponse else {
                    // CoreBluetooth will call peripheralIsReady(toSendWriteWithoutResponse:) when ready.
                    return
                }
                let packet = pendingWrites.removeFirst()
                peripheral.writeValue(packet, for: rx, type: .withoutResponse)
            } else {
                let packet = pendingWrites.removeFirst()
                peripheral.writeValue(packet, for: rx, type: .withResponse)
            }
        }
    }

    private func beginHandshakeIfReady() {
        guard !hasStartedHandshake, let peripheral, let rx, let tx, tx.isNotifying else { return }
        hasStartedHandshake = true

        // `.withoutResponse` reflects the actual negotiated ATT_MTU - 3 on CoreBluetooth.
        let attPayload = peripheral.maximumWriteValueLength(for: .withoutResponse)
        let maxPacket = max(Framing.minPacket, min(attPayload, 512))
        let mode = rx.properties.contains(.writeWithoutResponse) ? "withoutResponse" : "withResponse"
        log("Notifications TX actives · MTU utile=\(maxPacket) o · écriture=\(mode) → envoi Hello")

        let clientSession = ClientSession(secret: secret, name: clientName, maxPacket: maxPacket)
        self.session = clientSession
        onStatusChange?(.authenticating(peripheral.name ?? "REAPER"))
        enqueueWrites(clientSession.hello())
    }

    private func handleNotification(_ packet: Data) {
        guard let session else { return }
        do {
            let events = try session.receive(packet)
            for event in events {
                switch event {
                case let .send(packets):
                    log("Envoi réponse Auth (\(packets.count) paquet(s))")
                    enqueueWrites(packets)
                case let .authenticated(sid, serverName):
                    log("Authentifié sur « \(serverName) » (session #\(sid))")
                    onStatusChange?(.ready(serverName: serverName, session: sid))
                case let .message(msg):
                    if case .goodbye = msg {
                        log("Reçu Goodbye du serveur — arrêt reconnexion auto")
                        shouldAutoReconnect = false
                        if let peripheral {
                            central.cancelPeripheralConnection(peripheral)
                        }
                        onStatusChange?(.disconnected(reason: "Déconnecté depuis l'ordinateur", shouldReconnect: false))
                        return
                    }
                    onMessage?(msg)
                }
            }
        } catch {
            log("Erreur protocole : \(error)")
            shouldAutoReconnect = false
            if let peripheral {
                central.cancelPeripheralConnection(peripheral)
            }
            onStatusChange?(.disconnected(reason: "Erreur protocole : \(error)", shouldReconnect: false))
        }
    }

    private func describeState(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "Bluetooth activé"
        case .poweredOff: return "Bluetooth désactivé"
        case .unauthorized: return "Autorisation Bluetooth refusée"
        case .unsupported: return "Bluetooth LE non pris en charge"
        case .resetting: return "Bluetooth en réinitialisation"
        case .unknown: return "État Bluetooth inconnu"
        @unknown default: return "Bluetooth indisponible"
        }
    }
}

extension BleLink: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log("État CBCentralManager : \(describeState(central.state))")
        if central.state == .poweredOn {
            if shouldAutoReconnect && peripheral == nil {
                start()
            }
        } else {
            onStatusChange?(.bluetoothUnavailable(describeState(central.state)))
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        self.peripheral = peripheral
        peripheral.delegate = self
        central.stopScan()
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "REAPER"
        log("Trouvé « \(name) » (RSSI \(RSSI) dBm) → connexion…")
        onStatusChange?(.connecting(name))
        central.connect(peripheral, options: nil)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        log("Connecté GATT → découverte du service BandControl")
        hasStartedHandshake = false
        peripheral.discoverServices([serviceUUID])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let reason = error?.localizedDescription ?? "Échec de connexion"
        log("Échec connexion GATT : \(reason)")
        self.peripheral = nil
        onStatusChange?(.disconnected(reason: reason, shouldReconnect: shouldAutoReconnect))
        scheduleReconnect()
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let reason = error?.localizedDescription ?? "Déconnecté"
        log("Déconnecté GATT : \(reason)")
        self.peripheral = nil
        self.rx = nil
        self.tx = nil
        self.session = nil
        self.hasStartedHandshake = false
        self.pendingWrites.removeAll()
        onStatusChange?(.disconnected(reason: reason, shouldReconnect: shouldAutoReconnect))
        scheduleReconnect()
    }
}

extension BleLink: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            log("Erreur découverte services : \(error.localizedDescription)")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            log("Service BandControl introuvable sur le périphérique")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        log("Service trouvé → découverte caractéristiques RX/TX")
        peripheral.discoverCharacteristics([rxUUID, txUUID], for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            log("Erreur découverte caractéristiques : \(error.localizedDescription)")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        rx = service.characteristics?.first(where: { $0.uuid == rxUUID })
        tx = service.characteristics?.first(where: { $0.uuid == txUUID })
        guard let tx, rx != nil else {
            log("Caractéristiques RX/TX introuvables")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        log("Activation des notifications sur TX…")
        peripheral.setNotifyValue(true, for: tx)
        // If already notifying (cached), start right away; otherwise wait for didUpdateNotificationStateFor.
        if tx.isNotifying {
            beginHandshakeIfReady()
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == txUUID else { return }
        if let error {
            log("Erreur activation notifications TX : \(error.localizedDescription)")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        if characteristic.isNotifying {
            beginHandshakeIfReady()
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            log("Erreur écriture GATT : \(error.localizedDescription)")
        }
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        flushWrites()
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            log("Erreur réception notification TX : \(error.localizedDescription)")
            return
        }
        guard characteristic.uuid == txUUID, let value = characteristic.value else { return }
        handleNotification(value)
    }
}
