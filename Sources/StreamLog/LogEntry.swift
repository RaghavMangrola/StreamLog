import Foundation

enum LogLevel: String, Codable, Sendable {
    case debug
    case info
    case notice
    case warning
    case error
}

struct LogEntry: Codable, Sendable, Equatable {
    let timestamp: Double
    let subsystem: String
    let category: String
    let level: LogLevel
    let file: String
    let line: Int
    let function: String
    let message: String
    let device: String
    let deviceId: String

    enum CodingKeys: String, CodingKey {
        case timestamp = "ts"
        case subsystem
        case category
        case level
        case file
        case line
        case function
        case message
        case device
        case deviceId
    }
}
