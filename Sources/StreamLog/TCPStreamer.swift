#if DEBUG
import Foundation
import Network

enum ConnectionStateAction: Equatable {
    case ready
    case fail
    case ignore
}

/// `.waiting` is treated as a failure: NWConnection parks there indefinitely when the
/// listener is gone (connection refused, service unresolvable), which would otherwise
/// leave StreamLog stuck "connecting" forever.
func connectionStateAction(for state: NWConnection.State) -> ConnectionStateAction {
    switch state {
    case .ready:
        return .ready
    case .waiting, .failed, .cancelled:
        return .fail
    default:
        return .ignore
    }
}

/// One TCP connection to a listener. All callbacks are delivered on the main queue.
/// Once it disconnects it is spent; StreamLogCore creates a new one to reconnect.
@MainActor
final class TCPStreamer {
    static let defaultConnectTimeout: TimeInterval = 5.0
    static let maxInFlightSends: Int = 500

    private let endpoint: NWEndpoint
    private let connectTimeout: TimeInterval
    private let encoder: JSONEncoder = JSONEncoder()
    private var connection: NWConnection?
    private var lineBuffer: LineBuffer = LineBuffer()
    private var connectTimeoutTask: Task<Void, Never>?
    private var inFlightSends: Int = 0
    private var hasDisconnected: Bool = false
    private(set) var isReady: Bool = false

    var onReady: (@MainActor () -> Void)?
    var onDisconnect: (@MainActor () -> Void)?
    var onPong: (@MainActor () -> Void)?
    /// Called when a backed-up socket drains enough to accept more log entries.
    var onWritable: (@MainActor () -> Void)?

    /// True when connected and the socket is not backed up.
    var canSendLogs: Bool {
        return isReady && inFlightSends < TCPStreamer.maxInFlightSends
    }

    var connectionEndpoint: NWEndpoint {
        return endpoint
    }

    init(endpoint: NWEndpoint, connectTimeout: TimeInterval = TCPStreamer.defaultConnectTimeout) {
        self.endpoint = endpoint
        self.connectTimeout = connectTimeout
    }

    func start() {
        guard connection == nil, !hasDisconnected else { return }

        let connection: NWConnection = NWConnection(to: endpoint, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                self?.handleStateUpdate(state)
            }
        }
        self.connection = connection
        connection.start(queue: .main)

        let timeout: TimeInterval = connectTimeout
        connectTimeoutTask = Task { @MainActor [weak self] in
            let delay: UInt64 = UInt64(timeout * 1_000_000_000)
            try? await Task.sleep(nanoseconds: delay)
            guard let self = self, !Task.isCancelled, !self.isReady else { return }
            self.fail()
        }
    }

    /// Tears down without calling `onDisconnect`.
    func stop() {
        hasDisconnected = true
        teardown()
    }

    func send<T: Encodable>(_ message: T) {
        guard isReady, let connection = connection else { return }

        let encoded: Data
        do {
            encoded = try encoder.encode(message)
        } catch {
            return
        }

        var data: Data = encoded
        data.append(0x0A)
        inFlightSends += 1
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                self?.handleSendCompleted(error: error)
            }
        })
    }

    private func handleSendCompleted(error: NWError?) {
        inFlightSends = max(0, inFlightSends - 1)
        if error != nil {
            fail()
            return
        }
        if isReady && inFlightSends == TCPStreamer.maxInFlightSends / 2 {
            onWritable?()
        }
    }

    private func handleStateUpdate(_ state: NWConnection.State) {
        guard !hasDisconnected else { return }
        switch connectionStateAction(for: state) {
        case .ready:
            isReady = true
            connectTimeoutTask?.cancel()
            connectTimeoutTask = nil
            receiveNext()
            onReady?()
        case .fail:
            fail()
        case .ignore:
            break
        }
    }

    private func receiveNext() {
        guard let connection = connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                self?.handleReceive(data: data, isComplete: isComplete, error: error)
            }
        }
    }

    private func handleReceive(data: Data?, isComplete: Bool, error: NWError?) {
        guard !hasDisconnected else { return }

        if let data = data, !data.isEmpty {
            for line in lineBuffer.append(data) {
                if isPongLine(line) {
                    onPong?()
                }
            }
        }

        if error != nil || isComplete {
            fail()
            return
        }
        receiveNext()
    }

    private func fail() {
        guard !hasDisconnected else { return }
        hasDisconnected = true
        teardown()
        onDisconnect?()
    }

    private func teardown() {
        isReady = false
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        lineBuffer.reset()
    }
}
#endif
