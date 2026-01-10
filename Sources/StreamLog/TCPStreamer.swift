#if DEBUG
import Foundation
import Network

@MainActor
final class TCPStreamer {
    private let endpoint: NWEndpoint
    private let queue = DispatchQueue(label: "streamlog.tcp")
    private var connection: NWConnection?
    private var isReady = false
    private var receiveBuffer = Data()
    private var receiveTask: Task<Void, Never>?

    var onReady: (@MainActor () -> Void)?
    var onDisconnect: (@MainActor () -> Void)?
    var onPong: (@MainActor () -> Void)?

    var canSend: Bool {
        isReady && connection != nil
    }

    var connectionEndpoint: NWEndpoint {
        endpoint
    }

    init(endpoint: NWEndpoint) {
        self.endpoint = endpoint
    }

    func start() {
        stop()

        let connection = NWConnection(to: endpoint, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                self?.handleStateUpdate(state)
            }
        }

        self.connection = connection
        connection.start(queue: queue)
    }

    func stop() {
        receiveTask?.cancel()
        receiveTask = nil
        connection?.cancel()
        connection = nil
        isReady = false
        receiveBuffer.removeAll(keepingCapacity: false)
    }

    func send<T: Encodable>(_ message: T) {
        guard isReady, let connection = connection else { return }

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

    private func startReceiving() {
        receiveTask?.cancel()
        receiveTask = Task { @MainActor [weak self] in
            await self?.receiveLoop()
        }
    }

    private func handleStateUpdate(_ state: NWConnection.State) {
        switch state {
        case .ready:
            isReady = true
            startReceiving()
            onReady?()
        case .failed, .cancelled:
            isReady = false
            connection = nil
            receiveTask?.cancel()
            receiveTask = nil
            onDisconnect?()
        case .waiting:
            isReady = false
        default:
            break
        }
    }

    private func receiveLoop() async {
        while !Task.isCancelled {
            let (data, isComplete, error) = await receiveChunk()
            if Task.isCancelled {
                return
            }

            if let data, !data.isEmpty {
                receiveBuffer.append(data)
                handleReceiveBuffer()
            }

            if error != nil || isComplete {
                connection?.cancel()
                return
            }
        }
    }

    private func receiveChunk() async -> (Data?, Bool, NWError?) {
        guard let connection = connection else {
            return (nil, true, nil)
        }

        return await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, isComplete, error in
                continuation.resume(returning: (data, isComplete, error))
            }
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
