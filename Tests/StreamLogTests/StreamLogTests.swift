import Foundation
import Network
import XCTest
@testable import StreamLog

final class StreamLogTests: XCTestCase {
    private func makeEntry(timestamp: Double, message: String = "m") -> LogEntry {
        return LogEntry(
            timestamp: timestamp,
            subsystem: "com.app",
            category: "network",
            level: .info,
            file: "API.swift",
            line: 42,
            function: "fetch()",
            message: message,
            device: "iPhone",
            deviceId: "a1b2"
        )
    }

    // MARK: - Wire format

    func testLogEntryEncodingMatchesSpecKeys() throws {
        let entry: LogEntry = makeEntry(timestamp: 1.234, message: "Request completed")

        let data: Data = try JSONEncoder().encode(entry)
        let json: [String: Any]? = try JSONSerialization.jsonObject(with: data) as? [String: Any]

        XCTAssertEqual((json?["ts"] as? Double) ?? 0, 1.234, accuracy: 0.0001)
        XCTAssertEqual(json?["deviceId"] as? String, "a1b2")
        XCTAssertEqual(json?["level"] as? String, "info")
        XCTAssertNil(json?["timestamp"])
    }

    func testFileNameStripsModulePrefix() {
        XCTAssertEqual(fileName(fromFileID: "MyApp/Networking/API.swift"), "API.swift")
        XCTAssertEqual(fileName(fromFileID: "API.swift"), "API.swift")
    }

    func testStreamLoggerIsSendable() {
        let logger: any Sendable = StreamLogger(category: "network")
        XCTAssertNotNil(logger)
    }

    func testConfigurationStoreRoundTrips() {
        let store: StreamLogConfigurationStore = StreamLogConfigurationStore()
        let configuration: StreamLogConfiguration = StreamLogConfiguration(
            subsystem: "com.test",
            serviceType: "_test._tcp",
            deviceName: "Test Device",
            deviceId: "abcd"
        )
        store.update(configuration)
        XCTAssertEqual(store.current, configuration)
    }

    // MARK: - PendingLogBuffer

    func testPendingBufferDropsEntriesOlderThanWindow() {
        var buffer: PendingLogBuffer = PendingLogBuffer(window: 120, maxEntries: 1000)
        buffer.append(makeEntry(timestamp: 0, message: "old"), now: 0)
        buffer.append(makeEntry(timestamp: 100, message: "recent"), now: 100)

        let drained: [LogEntry] = buffer.drain(now: 150)

        XCTAssertEqual(drained.map { $0.message }, ["recent"])
        XCTAssertTrue(buffer.isEmpty)
    }

    func testPendingBufferCapsEntriesKeepingNewest() {
        var buffer: PendingLogBuffer = PendingLogBuffer(window: 120, maxEntries: 3)
        for index in 0..<5 {
            buffer.append(makeEntry(timestamp: Double(index), message: "\(index)"), now: Double(index))
        }

        XCTAssertEqual(buffer.entries.map { $0.message }, ["2", "3", "4"])
    }

    func testPendingBufferPrependKeepsOrder() {
        var buffer: PendingLogBuffer = PendingLogBuffer(window: 120, maxEntries: 10)
        buffer.append(makeEntry(timestamp: 3, message: "c"), now: 3)
        buffer.prepend([makeEntry(timestamp: 1, message: "a"), makeEntry(timestamp: 2, message: "b")], now: 3)

        XCTAssertEqual(buffer.drain(now: 3).map { $0.message }, ["a", "b", "c"])
    }

    // MARK: - LineBuffer

    func testLineBufferJoinsLinesSplitAcrossChunks() {
        var buffer: LineBuffer = LineBuffer()

        XCTAssertEqual(buffer.append(Data("{\"type\":\"po".utf8)), [])
        let lines: [Data] = buffer.append(Data("ng\"}\n\n{\"a\":1}\n{\"b\"".utf8))

        XCTAssertEqual(lines.map { String(decoding: $0, as: UTF8.self) }, ["{\"type\":\"pong\"}", "{\"a\":1}"])
        XCTAssertEqual(buffer.append(Data(":2}\n".utf8)).map { String(decoding: $0, as: UTF8.self) }, ["{\"b\":2}"])
    }

    func testIsPongLine() {
        XCTAssertTrue(isPongLine(Data("{\"type\":\"pong\",\"ts\":1.5}".utf8)))
        XCTAssertFalse(isPongLine(Data("{\"type\":\"ping\",\"ts\":1.5}".utf8)))
        XCTAssertFalse(isPongLine(Data("not json".utf8)))
    }

    // MARK: - Connection state handling

    @MainActor
    func testBrowseRestartBacksOffAndCaps() {
        let delays: [TimeInterval] = (1...7).map { StreamLogCore.browseRestartDelay(afterFailures: $0) }
        XCTAssertEqual(delays, [2, 4, 8, 16, 30, 30, 30])
    }

    func testWaitingIsTreatedAsFailure() {
        let refused: NWConnection.State = .waiting(NWError.posix(.ECONNREFUSED))
        XCTAssertEqual(connectionStateAction(for: refused), .fail)
    }

    func testConnectionStateActions() {
        XCTAssertEqual(connectionStateAction(for: .ready), .ready)
        XCTAssertEqual(connectionStateAction(for: .failed(NWError.posix(.ECONNRESET))), .fail)
        XCTAssertEqual(connectionStateAction(for: .cancelled), .fail)
        XCTAssertEqual(connectionStateAction(for: .preparing), .ignore)
        XCTAssertEqual(connectionStateAction(for: .setup), .ignore)
    }
}
