import XCTest
@testable import StreamLog

final class StreamLogTests: XCTestCase {
    func testLogEntryEncodingMatchesSpecKeys() throws {
        let entry = LogEntry(
            timestamp: 1.234,
            subsystem: "com.app",
            category: "network",
            level: .info,
            file: "API.swift",
            line: 42,
            function: "fetch()",
            message: "Request completed",
            device: "iPhone",
            deviceId: "a1b2"
        )

        let data = try JSONEncoder().encode(entry)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]

        XCTAssertEqual((json?["ts"] as? Double) ?? 0, 1.234, accuracy: 0.0001)
        XCTAssertEqual(json?["deviceId"] as? String, "a1b2")
        XCTAssertEqual(json?["level"] as? String, "info")
    }
}
