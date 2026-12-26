import Foundation
import Network
import CoreBluetooth
import MacLockerCore

typealias HostPacketHandler = @Sendable (Data) async -> Data?
typealias HostStateHandler = @Sendable (String) -> Void

/// One authenticated request/response per TCP connection. No listening socket runs as root.
final class WiFiHost: @unchecked Sendable {
    private final class Peer {
        let connection: NWConnection
        var codec = FrameCodec()
        var handling = false
        init(_ connection: NWConnection) { self.connection = connection }
    }

    private let queue = DispatchQueue(label: "MacLocker.WiFi.Host")
    private let name: String
    private let handle: HostPacketHandler
    private let changed: HostStateHandler
    private var listener: NWListener?
    private var peers = [UUID: Peer]()

    init(name: String, handle: @escaping HostPacketHandler, changed: @escaping HostStateHandler) {
        self.name = name
        self.handle = handle
        self.changed = changed
    }

    func start() {
        queue.async {
            guard self.listener == nil else { return }
            do {
                let listener = try NWListener(using: .tcp, on: .any)
                self.listener = listener
                listener.service = .init(name: self.name, type: TransportConstants.bonjourType)
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready: self.changed("Advertising")
                    case .failed(let error): self.changed("Failed: \(error.localizedDescription)"); self.stop()
                    case .waiting(let error): self.changed("Waiting: \(error.localizedDescription)")
                    case .cancelled: break
                    default: self.changed("Starting…")
                    }
                }
                listener.newConnectionHandler = { [weak self] in self?.accept($0) }
                listener.start(queue: self.queue)
            } catch { self.changed("Unavailable: \(error.localizedDescription)") }
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.peers.values.forEach { $0.connection.cancel() }
            self.peers.removeAll()
            self.changed("Stopped")
        }
    }

    private func accept(_ connection: NWConnection) {
        guard peers.count < 16 else { connection.cancel(); return }
        let id = UUID()
        let peer = Peer(connection)
        peers[id] = peer
        connection.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self, let peer else { return }
            switch state {
            case .ready: self.read(peer, id)
            case .failed, .cancelled: self.close(id)
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in self?.close(id) }
    }

    private func read(_ peer: Peer, _ id: UUID) {
        guard !peer.handling else { return }
        peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self, weak peer] data, _, complete, error in
            guard let self, let peer, self.peers[id] != nil else { return }
            guard error == nil else { self.close(id); return }
            do {
                let packets = try peer.codec.append(data ?? Data())
                guard packets.count <= 1 else { self.close(id); return }
                if let packet = packets.first {
                    peer.handling = true
                    Task {
                        let reply = await self.handle(packet)
                        self.queue.async {
                            guard self.peers[id] != nil, let reply, let framed = try? FrameCodec.frame(reply) else {
                                self.close(id); return
                            }
                            peer.connection.send(content: framed, completion: .contentProcessed { [weak self] _ in
                                self?.close(id)
                            })
                        }
                    }
                } else if complete { self.close(id) }
                else { self.read(peer, id) }
            } catch { self.close(id) }
        }
    }

    private func close(_ id: UUID) { peers.removeValue(forKey: id)?.connection.cancel() }
}

/// BLE peripheral: a stream of length-prefixed secure packets over two GATT
/// characteristics. State is per subscriber, and reply notifications are directed
/// only at the central that submitted a request.
final class BluetoothHost: NSObject, CBPeripheralManagerDelegate, @unchecked Sendable {
    static let serviceID = CBUUID(string: TransportConstants.bleService)
    static let writeID = CBUUID(string: TransportConstants.bleWrite)
    static let notifyID = CBUUID(string: TransportConstants.bleNotify)

    private final class Peer {
        let central: CBCentral
        var codec = FrameCodec()
        var busy = false
        var outgoing = Data()
        var generation = UUID()
        init(_ central: CBCentral) { self.central = central }
    }

    private let queue = DispatchQueue(label: "MacLocker.Bluetooth.Host")
    private let name: String
    private let handle: HostPacketHandler
    private let changed: HostStateHandler
    private var manager: CBPeripheralManager?
    private var notify: CBMutableCharacteristic?
    private var peers = [UUID: Peer]()

    init(name: String, handle: @escaping HostPacketHandler, changed: @escaping HostStateHandler) {
        self.name = name
        self.handle = handle
        self.changed = changed
        super.init()
    }

    func start() {
        queue.async {
            guard self.manager == nil else { return }
            self.manager = CBPeripheralManager(delegate: self, queue: self.queue)
            self.changed("Starting…")
        }
    }

    func stop() {
        queue.async {
            self.manager?.stopAdvertising()
            self.manager?.removeAllServices()
            self.manager?.delegate = nil
            self.manager = nil
            self.notify = nil
            self.peers.removeAll()
            self.changed("Stopped")
        }
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        peripheral.stopAdvertising()
        peripheral.removeAllServices()
        peers.removeAll()
        notify = nil
        guard peripheral.state == .poweredOn else {
            switch peripheral.state {
            case .poweredOff: changed("Bluetooth is off")
            case .unauthorized: changed("Permission denied")
            case .unsupported: changed("BLE peripheral unsupported")
            default: changed("Waiting for Bluetooth")
            }
            return
        }
        let write = CBMutableCharacteristic(type: Self.writeID, properties: .write, value: nil, permissions: .writeable)
        let notify = CBMutableCharacteristic(type: Self.notifyID, properties: .notify, value: nil, permissions: [])
        let service = CBMutableService(type: Self.serviceID, primary: true)
        service.characteristics = [write, notify]
        self.notify = notify
        peripheral.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard peripheral === manager else { return }
        guard error == nil else { changed("Service failed: \(error!.localizedDescription)"); return }
        // Discovery identifiers are not secrets. The authenticated channel confirms identity.
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Self.serviceID],
                                     CBAdvertisementDataLocalNameKey: name])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard peripheral === manager else { return }
        if let error { changed("Advertising failed: \(error.localizedDescription)") }
        else { changed("Advertising") }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard peripheral === manager, characteristic.uuid == Self.notifyID, peers.count < 16 else { return }
        peers[central.identifier] = Peer(central)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        peers.removeValue(forKey: central.identifier)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        let id = first.central.identifier
        guard peripheral === manager, let peer = peers[id], !peer.busy,
              requests.allSatisfy({ $0.central.identifier == id && $0.characteristic.uuid == Self.writeID && $0.offset == 0 && $0.value != nil })
        else {
            peripheral.respond(to: first, withResult: .requestNotSupported)
            return
        }
        do {
            var packets: [Data] = []
            for request in requests { packets.append(contentsOf: try peer.codec.append(request.value!)) }
            guard packets.count <= 1 else { throw InvalidBLEFrame() }
            peripheral.respond(to: first, withResult: .success)
            if let packet = packets.first {
                peer.busy = true
                let generation = UUID()
                peer.generation = generation
                Task {
                    let reply = await self.handle(packet)
                    self.queue.async {
                        guard let current = self.peers[id], current === peer, current.generation == generation else { return }
                        guard let reply, let framed = try? FrameCodec.frame(reply) else {
                            self.reset(peer); return
                        }
                        peer.outgoing = framed
                        self.drain()
                    }
                }
            }
            // Incomplete/abandoned fragmented packets must not poison future attempts forever.
            let generation = UUID()
            if !peer.busy { peer.generation = generation }
            else {
                let pending = peer.generation
                queue.asyncAfter(deadline: .now() + 15) { [weak self, weak peer] in
                    guard let self, let peer, peer.generation == pending else { return }
                    self.reset(peer)
                }
                return
            }
            queue.asyncAfter(deadline: .now() + 15) { [weak self, weak peer] in
                guard let self, let peer, peer.generation == generation else { return }
                self.reset(peer)
            }
        } catch {
            reset(peer)
            peripheral.respond(to: first, withResult: .invalidAttributeValueLength)
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        drain()
    }

    private func drain() {
        guard let manager, let notify else { return }
        for peer in peers.values where !peer.outgoing.isEmpty {
            while !peer.outgoing.isEmpty {
                let length = min(peer.outgoing.count, max(1, peer.central.maximumUpdateValueLength))
                let fragment = Data(peer.outgoing.prefix(length))
                guard manager.updateValue(fragment, for: notify, onSubscribedCentrals: [peer.central]) else { return }
                peer.outgoing.removeFirst(length)
            }
            if peer.busy { reset(peer) }
        }
    }

    private func reset(_ peer: Peer) {
        peer.codec = FrameCodec()
        peer.outgoing = Data()
        peer.busy = false
        peer.generation = UUID()
    }

    private struct InvalidBLEFrame: Error {}
}
