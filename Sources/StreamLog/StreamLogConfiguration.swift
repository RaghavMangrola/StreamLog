import Foundation

/// Immutable snapshot of the settings every log call needs.
/// Read from any thread via `StreamLogConfigurationStore.shared.current`.
struct StreamLogConfiguration: Sendable, Equatable {
    var subsystem: String
    var serviceType: String
    var deviceName: String
    var deviceId: String

    static let defaultServiceType: String = "_fieldlog._tcp"

    static func initial() -> StreamLogConfiguration {
        return StreamLogConfiguration(
            subsystem: Bundle.main.bundleIdentifier ?? "com.app",
            serviceType: StreamLogConfiguration.defaultServiceType,
            deviceName: "Device",
            deviceId: "0000"
        )
    }
}

/// Lock-protected holder so `StreamLogger` can read the configuration
/// from any thread while `StreamLog.configure` writes it.
final class StreamLogConfigurationStore: @unchecked Sendable {
    static let shared: StreamLogConfigurationStore = StreamLogConfigurationStore()

    private let lock: NSLock = NSLock()
    private var value: StreamLogConfiguration = StreamLogConfiguration.initial()

    var current: StreamLogConfiguration {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func update(_ configuration: StreamLogConfiguration) {
        lock.lock()
        value = configuration
        lock.unlock()
    }
}

func fileName(fromFileID fileID: String) -> String {
    if let last = fileID.split(separator: "/").last {
        return String(last)
    }
    return fileID
}
