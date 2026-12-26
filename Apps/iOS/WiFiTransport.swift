import Foundation
import Network
import MacLockerCore

struct WiFiTransport: RemoteTransport {
    func exchange(_ payload: Data, preferredName: String, validate: @escaping PacketValidator) async throws -> Data {
        let packet = try FrameCodec.frame(payload)
        let operation = WiFiExchange(packet: packet, preferredName: preferredName, validate: validate)
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in operation.start(continuation) }
        }, onCancel: { operation.cancel() })
    }
}

/// The browser and every connection callback execute on the same queue. Sending the
/// same encrypted packet to discovered candidates is safe: only the paired Mac can
/// authenticate it, and that Mac deduplicates the request across all links.
private final class WiFiExchange: @unchecked Sendable {
    private final class Attempt {
        let connection: NWConnection
        var decoder = FrameCodec()
        var sent = false
        init(_ connection: NWConnection) { self.connection = connection }
    }

    private let queue = DispatchQueue(label: "MacLocker.WiFi.Exchange")
    private let packet: Data
    private let preferredName: String
    private let validate: PacketValidator
    private var continuation: CheckedContinuation<Data, Error>?
    private var browser: NWBrowser?
    private var attempts: [NWEndpoint: Attempt] = [:]
    private var tried = Set<NWEndpoint>()
    private var finished = false
    private var cancelled = false

    init(packet: Data, preferredName: String, validate: @escaping PacketValidator) {
        self.packet = packet
        self.preferredName = preferredName
        self.validate = validate
    }

    func start(_ continuation: CheckedContinuation<Data, Error>) {
        queue.async {
            if self.cancelled {
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            let browser = NWBrowser(for: .bonjour(type: TransportConstants.bonjourType, domain: nil), using: .tcp)
            self.browser = browser
            browser.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                if case .failed(let error) = state { self.finish(.failure(error)) }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self, !self.finished else { return }
                let ordered = results.sorted { self.isPreferred($0.endpoint) && !self.isPreferred($1.endpoint) }
                for result in ordered where self.tried.count < 16 {
                    if self.tried.insert(result.endpoint).inserted { self.connect(result.endpoint) }
                }
            }
            browser.start(queue: self.queue)
            self.queue.asyncAfter(deadline: .now() + 6) { [weak self] in
                self?.finish(.failure(RemoteTransportError.timedOut("Wi-Fi")))
            }
        }
    }

    func cancel() {
        queue.async {
            self.cancelled = true
            if self.continuation != nil { self.finish(.failure(CancellationError())) }
        }
    }

    private func isPreferred(_ endpoint: NWEndpoint) -> Bool {
        if case let .service(name, _, _, _) = endpoint { return name == preferredName }
        return false
    }

    private func connect(_ endpoint: NWEndpoint) {
        let connection = NWConnection(to: endpoint, using: .tcp)
        let attempt = Attempt(connection)
        attempts[endpoint] = attempt
        connection.stateUpdateHandler = { [weak self, weak attempt] state in
            guard let self, let attempt, !self.finished else { return }
            switch state {
            case .ready where !attempt.sent:
                attempt.sent = true
                self.send(attempt, endpoint: endpoint)
            case .failed, .cancelled: self.remove(endpoint)
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func send(_ attempt: Attempt, endpoint: NWEndpoint) {
        attempt.connection.send(content: packet, completion: .contentProcessed { [weak self, weak attempt] error in
            guard let self, let attempt, !self.finished else { return }
            if error != nil { self.remove(endpoint); return }
            self.receive(attempt, endpoint: endpoint)
        })
    }

    private func receive(_ attempt: Attempt, endpoint: NWEndpoint) {
        attempt.connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self, weak attempt] data, _, complete, error in
            guard let self, let attempt, !self.finished else { return }
            if error != nil { self.remove(endpoint); return }
            do {
                if let data {
                    for reply in try attempt.decoder.append(data) {
                        if self.validate(reply) { self.finish(.success(reply)); return }
                        self.remove(endpoint)
                        return
                    }
                }
                if complete { self.remove(endpoint); return }
                self.receive(attempt, endpoint: endpoint)
            } catch { self.remove(endpoint) }
        }
    }

    private func remove(_ endpoint: NWEndpoint) {
        attempts.removeValue(forKey: endpoint)?.connection.cancel()
    }

    private func finish(_ result: Result<Data, Error>) {
        guard !finished else { return }
        finished = true
        browser?.cancel()
        browser = nil
        attempts.values.forEach { $0.connection.cancel() }
        attempts.removeAll()
        let completion = continuation
        continuation = nil
        completion?.resume(with: result)
    }
}
