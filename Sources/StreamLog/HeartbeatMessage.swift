import Foundation

struct PingMessage: Codable {
    let type: String
    let ts: Double
}

struct PongMessage: Codable {
    let type: String
    let ts: Double
}
