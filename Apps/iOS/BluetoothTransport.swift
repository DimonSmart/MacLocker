import CoreBluetooth
import Foundation
import MacLockerCore

struct BluetoothTransport: RemoteTransport {
    func exchange(_ payload: Data, preferredName: String, validate: @escaping PacketValidator) async throws -> Data {
        let packet = try FrameCodec.frame(payload)
        let operation = BluetoothExchange(packet: packet, validate: validate)
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in operation.start(continuation) }
        }, onCancel: { operation.cancel() })
    }
}

/// One BLE exchange retains its own central and peripherals until completion. The
/// stream has a length prefix, so neither the negotiated ATT MTU nor notification
/// boundaries affect message parsing.
private final class BluetoothExchange: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    private static let serviceId = CBUUID(string: TransportConstants.bleService)
    private static let writeId = CBUUID(string: TransportConstants.bleWrite)
    private static let notifyId = CBUUID(string: TransportConstants.bleNotify)

    private final class Attempt {
        let peripheral: CBPeripheral
        var writeCharacteristic: CBCharacteristic?
        var notifyCharacteristic: CBCharacteristic?
        var decoder = FrameCodec()
        var offset = 0
        var writing = false
        init(_ peripheral: CBPeripheral) { self.peripheral = peripheral }
    }

    private let queue = DispatchQueue(label: "MacLocker.Bluetooth.Exchange")
    private let packet: Data
    private let validate: PacketValidator
    private var central: CBCentralManager?
    private var attempts: [UUID: Attempt] = [:]
    private var tried = Set<UUID>()
    private var continuation: CheckedContinuation<Data, Error>?
    private var finished = false
    private var cancelled = false

    init(packet: Data, validate: @escaping PacketValidator) {
        self.packet = packet
        self.validate = validate
    }

    func start(_ continuation: CheckedContinuation<Data, Error>) {
        queue.async {
            if self.cancelled {
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            self.central = CBCentralManager(delegate: self, queue: self.queue, options: [CBCentralManagerOptionShowPowerAlertKey: false])
            self.queue.asyncAfter(deadline: .now() + 14) { [weak self] in
                self?.finish(.failure(RemoteTransportError.timedOut("Bluetooth")))
            }
        }
    }

    func cancel() {
        queue.async {
            self.cancelled = true
            if self.continuation != nil { self.finish(.failure(CancellationError())) }
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard !finished else { return }
        switch central.state {
        case .poweredOn:
            central.scanForPeripherals(withServices: [Self.serviceId], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        case .unauthorized:
            finish(.failure(RemoteTransportError.unavailable("Allow Bluetooth access in iPhone Settings.")))
        case .poweredOff:
            finish(.failure(RemoteTransportError.unavailable("Bluetooth is turned off.")))
        case .unsupported:
            finish(.failure(RemoteTransportError.unavailable("Bluetooth is not supported on this device.")))
        case .unknown, .resetting: break
        @unknown default: finish(.failure(RemoteTransportError.unavailable("Bluetooth is unavailable.")))
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard !finished, tried.count < 8, tried.insert(peripheral.identifier).inserted else { return }
        attempts[peripheral.identifier] = Attempt(peripheral)
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !finished, attempts[peripheral.identifier] != nil else { return }
        peripheral.discoverServices([Self.serviceId])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        attempts.removeValue(forKey: peripheral.identifier)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        attempts.removeValue(forKey: peripheral.identifier)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard !finished, attempts[peripheral.identifier] != nil else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.serviceId }) else {
            remove(peripheral); return
        }
        peripheral.discoverCharacteristics([Self.writeId, Self.notifyId], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard !finished, let attempt = attempts[peripheral.identifier] else { return }
        guard error == nil,
              let write = service.characteristics?.first(where: { $0.uuid == Self.writeId && $0.properties.contains(.write) }),
              let notify = service.characteristics?.first(where: { $0.uuid == Self.notifyId && ($0.properties.contains(.notify) || $0.properties.contains(.indicate)) }) else {
            remove(peripheral); return
        }
        attempt.writeCharacteristic = write
        attempt.notifyCharacteristic = notify
        peripheral.setNotifyValue(true, for: notify)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard !finished, let attempt = attempts[peripheral.identifier], characteristic.uuid == Self.notifyId else { return }
        guard error == nil, characteristic.isNotifying else { remove(peripheral); return }
        guard !attempt.writing else { return }
        attempt.writing = true
        writeNext(attempt)
    }

    private func writeNext(_ attempt: Attempt) {
        guard attempt.offset < packet.count, let write = attempt.writeCharacteristic else { return }
        let size = attempt.peripheral.maximumWriteValueLength(for: .withResponse)
        guard size > 0 else { remove(attempt.peripheral); return }
        let end = min(packet.count, attempt.offset + size)
        let fragment = packet.subdata(in: attempt.offset..<end)
        attempt.offset = end
        attempt.peripheral.writeValue(fragment, for: write, type: .withResponse)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard !finished, characteristic.uuid == Self.writeId, let attempt = attempts[peripheral.identifier] else { return }
        if error != nil { remove(peripheral); return }
        writeNext(attempt)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard !finished, characteristic.uuid == Self.notifyId, let attempt = attempts[peripheral.identifier] else { return }
        guard error == nil, let fragment = characteristic.value else { remove(peripheral); return }
        do {
            for reply in try attempt.decoder.append(fragment) {
                if validate(reply) { finish(.success(reply)); return }
                remove(peripheral)
                return
            }
        } catch { remove(peripheral) }
    }

    private func remove(_ peripheral: CBPeripheral) {
        attempts.removeValue(forKey: peripheral.identifier)
        central?.cancelPeripheralConnection(peripheral)
    }

    private func finish(_ result: Result<Data, Error>) {
        guard !finished else { return }
        finished = true
        central?.stopScan()
        attempts.values.forEach { central?.cancelPeripheralConnection($0.peripheral) }
        attempts.removeAll()
        central = nil
        let completion = continuation
        continuation = nil
        completion?.resume(with: result)
    }
}
