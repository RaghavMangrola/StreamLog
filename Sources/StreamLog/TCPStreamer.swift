#if DEBUG
import Foundation
import Network

final class TCPStreamer {
    private let endpoint: NWEndpoint
    private let queue = DispatchQueue(label: "streamlog.tcp")
    private var connection: NWConnection?
    private var isReady = false
    private var receiveBuffer = Data()

    var onReady: (() -> Void)?
    var onDisconnect: (() -> Void)?
    var onPong: (() -> Void)?

    var canSend: Bool {
        isReady && connection != nil
    }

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
                self?.startReceiving()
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
        receiveBuffer.removeAll(keepingCapacity: false)
    }

    func send<T: Encodable>(_ message: T) {
        guard isReady, connection != nil else { return }

        queue.async { [weak self] in
            guard let self = self, self.isReady, let connection = self.connection else { return }

            do {
                var data = try JSONEncoder().encode(message)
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

    private func startReceiving() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }

            if let data, !data.isEmpty {
                self.receiveBuffer.append(data)
                self.handleReceiveBuffer()
            }

            if error != nil || isComplete {
                self.connection?.cancel()
                return
            }

            self.startReceiving()
        }
    }

    private func handleReceiveBuffer() {
        let newline = Data([0x0A])
        while let range = receiveBuffer.range(of: newline) {
            let line = receiveBuffer.subdata(in: receiveBuffer.startIndex..<range.lowerBound)
            receiveBuffer.removeSubrange(receiveBuffer.startIndex..<range.upperBound)
            guard !line.isEmpty else { continue }
            if let pong = try? JSONDecoder().decode(PongMessage.self, from: line), pong.type == "pong" {
                onPong?()
            }
        }
    }
}
#endif
