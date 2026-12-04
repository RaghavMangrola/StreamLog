import Foundation
import Network
import XCTest
@testable import StreamLog

/// Minimal stand-in for the TUI: advertises over Bonjour, collects messages, answers pings.
@MainActor
final class TestListener {
    private let listener: NWListener
    private var connections: [NWConnection] = []
    private(set) var messages: [String] = []
    private(set) var isReady: Bool = false

    init(serviceType: String, serviceName: String) throws {
        listener = try NWListener(using: .tcp)
        listener.service = NWListener.Service(name: serviceName, type: serviceType)
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                if case .ready = state {
                    self?.isReady = true
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                self?.accept(connection)
            }
        }
        listener.start(queue: .main)
    }

    func cancel() {
        listener.cancel()
        for connection in connections {
            connection.cancel()
        }
        connections.removeAll()
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: .main)
        receive(on: connection, buffer: LineBuffer())
    }

    private func receive(on connection: NWConnection, buffer: LineBuffer) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                var buffer: LineBuffer = buffer
                if let data = data {
                    for line in buffer.append(data) {
                        self.handle(line: line, on: connection)
                    }
                }
                if error == nil && !isComplete {
                    self.receive(on: connection, buffer: buffer)
                }
            }
        }
    }

    private func handle(line: Data, on connection: NWConnection) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        if object["type"] as? String == "ping" {
            var pong: Data = Data("{\"type\":\"pong\",\"ts\":0}".utf8)
            pong.append(0x0A)
            connection.send(content: pong, completion: .idempotent)
        } else if let message = object["message"] as? String {
            messages.append(message)
        }
    }
}

final class StreamLogIntegrationTests: XCTestCase {
    /// Deterministic: nothing listens on the port, so the connection is refused.
    /// NWConnection parks in `.waiting` for that; StreamLog must report a disconnect, not hang.
    @MainActor
    func testRefusedConnectionReportsDisconnectPromptly() async throws {
        let probe: NWListener = try NWListener(using: .tcp, on: .any)
        probe.start(queue: .main)
        try await waitUntil(timeout: 5, "probe listener port") { probe.port != nil }
        let port: NWEndpoint.Port = probe.port!
        probe.cancel()
        try await Task.sleep(nanoseconds: 200_000_000)

        let streamer: TCPStreamer = TCPStreamer(endpoint: .hostPort(host: "127.0.0.1", port: port))
        var didDisconnect: Bool = false
        streamer.onDisconnect = {
            didDisconnect = true
        }
        let startedAt: Date = Date()
        streamer.start()
        try await waitUntil(timeout: 2, "onDisconnect for refused connection") { didDisconnect }
        print("[StreamLogIntegration] refused connection reported after \(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s")
        streamer.stop()
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval,
        _ description: String,
        condition: () -> Bool
    ) async throws {
        let deadline: Date = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out waiting for: \(description)")
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Run with: STREAMLOG_INTEGRATION=1 swift test
    @MainActor
    func testStreamsInOrderAndReconnectsAfterListenerRestart() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["STREAMLOG_INTEGRATION"] == "1",
            "Set STREAMLOG_INTEGRATION=1 to run the Bonjour/TCP integration test"
        )

        let serviceType: String = "_sltest\(Int.random(in: 1000...9999))._tcp"
        let firstListener: TestListener = try TestListener(serviceType: serviceType, serviceName: "StreamLogTest-A")
        try await waitUntil(timeout: 5, "first listener ready") { firstListener.isReady }

        StreamLog.configure(subsystem: "com.streamlog.tests", serviceType: serviceType, deviceName: "Tests")
        let log: StreamLogger = StreamLogger(category: "integration")

        let expected: [String] = (0..<200).map { "message \($0)" }
        for message in expected {
            log.info(message)
        }
        try await waitUntil(timeout: 15, "200 messages delivered") { firstListener.messages.count >= expected.count }
        XCTAssertEqual(firstListener.messages, expected, "messages must arrive in the order they were logged")

        // Kill the listener, log while it is down, then bring it back.
        firstListener.cancel()
        try await Task.sleep(nanoseconds: 1_000_000_000)
        log.info("logged while disconnected")
        try await Task.sleep(nanoseconds: 2_000_000_000)

        // A different service name means the cached endpoint never comes back, so recovery must go
        // cached retries fail -> Bonjour browse -> new listener.
        let restartedAt: Date = Date()
        let secondListener: TestListener = try TestListener(serviceType: serviceType, serviceName: "StreamLogTest-B")
        try await waitUntil(timeout: 40, "reconnect to a new listener and flush buffered entry") {
            secondListener.messages.contains("logged while disconnected")
        }
        print("[StreamLogIntegration] recovered \(String(format: "%.1f", Date().timeIntervalSince(restartedAt)))s after listener restart")

        log.info("after reconnect")
        try await waitUntil(timeout: 5, "live message after reconnect") {
            secondListener.messages.contains("after reconnect")
        }
        secondListener.cancel()
    }
}
