import Foundation

struct PingMessage: Codable, Sendable {
    let type: String
    let ts: Double
}

struct PongMessage: Codable, Sendable {
    let type: String
    let ts: Double
}
