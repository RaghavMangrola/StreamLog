import Foundation

/// Holds log entries while there is no connection (or the socket is backed up).
/// Keeps at most `maxEntries`, and drops anything older than `window` seconds.
struct PendingLogBuffer: Sendable {
    let window: TimeInterval
    let maxEntries: Int
    private(set) var entries: [LogEntry] = []

    init(window: TimeInterval, maxEntries: Int) {
        self.window = window
        self.maxEntries = maxEntries
    }

    var isEmpty: Bool {
        return entries.isEmpty
    }

    mutating func append(_ entry: LogEntry, now: TimeInterval) {
        entries.append(entry)
        trim(now: now)
    }

    /// Removes and returns every entry still inside the window, oldest first.
    mutating func drain(now: TimeInterval) -> [LogEntry] {
        trim(now: now)
        let drained: [LogEntry] = entries
        entries.removeAll(keepingCapacity: false)
        return drained
    }

    /// Puts entries back at the front (used when a flush is interrupted).
    mutating func prepend(_ remaining: [LogEntry], now: TimeInterval) {
        entries.insert(contentsOf: remaining, at: 0)
        trim(now: now)
    }

    mutating func trim(now: TimeInterval) {
        guard !entries.isEmpty else { return }
        let cutoff: TimeInterval = now - window
        entries.removeAll(where: { $0.timestamp < cutoff })
        let overflow: Int = entries.count - maxEntries
        if overflow > 0 {
            entries.removeFirst(overflow)
        }
    }
}

/// Splits a TCP byte stream into newline-delimited lines.
struct LineBuffer: Sendable {
    private var storage: Data = Data()

    /// Appends bytes and returns every complete, non-empty line (without the newline).
    mutating func append(_ data: Data) -> [Data] {
        storage.append(data)
        var lines: [Data] = []
        while let newlineIndex = storage.firstIndex(of: 0x0A) {
            let line: Data = storage.subdata(in: storage.startIndex..<newlineIndex)
            storage.removeSubrange(storage.startIndex...newlineIndex)
            if !line.isEmpty {
                lines.append(line)
            }
        }
        return lines
    }

    mutating func reset() {
        storage.removeAll(keepingCapacity: false)
    }
}

func isPongLine(_ line: Data) -> Bool {
    guard let pong = try? JSONDecoder().decode(PongMessage.self, from: line) else {
        return false
    }
    return pong.type == "pong"
}
