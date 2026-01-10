#if DEBUG
import Foundation
import Network

final class TCPStreamer {
    private let endpoint: NWEndpoint
    private let queue = DispatchQueue(label: "streamlog.tcp")
    private var connection: NWConnection?
    private var isReady = false

    var onReady: (() -> Void)?
    var onDisconnect: (() -> Void)?

    init(endpoint: NWEndpoint) {
        self.endpoint = endpoint
    }

    func start() {
        stop()

        let connection = NWConnection(to: endpoint, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.isReady = true
                self?.onReady?()
            case .failed, .cancelled:
                self?.isReady = false
                self?.connection = nil
                self?.onDisconnect?()
            case .waiting:
                self?.isReady = false
            default:
                break
            }
        }

        self.connection = connection
        connection.start(queue: queue)
    }

    func stop() {
        connection?.cancel()
        connection = nil
        isReady = false
    }

    func send(_ entry: LogEntry) {
        guard isReady, connection != nil else { return }

        queue.async { [weak self] in
            guard let self = self, self.isReady, let connection = self.connection else { return }

            do {
                var data = try JSONEncoder().encode(entry)
                data.append(0x0A)
                connection.send(content: data, completion: .contentProcessed { error in
                    if error != nil {
                        connection.cancel()
                    }
                })
            } catch {
                return
            }
        }
    }
}
#endif
