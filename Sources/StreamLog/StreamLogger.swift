import Foundation
import os

/// Drop-in for `os.Logger`: writes to OSLog and, in debug builds, streams to the listener.
/// Safe to store in a global or static `let` and call from any thread.
public struct StreamLogger: Sendable {
    public let category: String

    public init(category: String) {
        self.category = category
    }

    public func debug(
        _ message: String,
        file: String = #fileID,
        line: Int = #line,
        function: String = #function
    ) {
        log(.debug, message, file: file, line: line, function: function)
    }

    public func info(
        _ message: String,
        file: String = #fileID,
        line: Int = #line,
        function: String = #function
    ) {
        log(.info, message, file: file, line: line, function: function)
    }

    public func notice(
        _ message: String,
        file: String = #fileID,
        line: Int = #line,
        function: String = #function
    ) {
        log(.notice, message, file: file, line: line, function: function)
    }

    public func warning(
        _ message: String,
        file: String = #fileID,
        line: Int = #line,
        function: String = #function
    ) {
        log(.warning, message, file: file, line: line, function: function)
    }

    public func error(
        _ message: String,
        file: String = #fileID,
        line: Int = #line,
        function: String = #function
    ) {
        log(.error, message, file: file, line: line, function: function)
    }

    private func log(
        _ level: LogLevel,
        _ message: String,
        file: String,
        line: Int,
        function: String
    ) {
        let configuration: StreamLogConfiguration = StreamLogConfigurationStore.shared.current
        let osLogger: Logger = Logger(subsystem: configuration.subsystem, category: category)

        // `message` is a runtime String, which OSLog redacts as <private> by default.
        // It is already fully formatted, so mark it public or Console.app shows nothing useful.
        switch level {
        case .debug:
            osLogger.debug("\(message, privacy: .public)")
        case .info:
            osLogger.info("\(message, privacy: .public)")
        case .notice:
            osLogger.notice("\(message, privacy: .public)")
        case .warning:
            osLogger.warning("\(message, privacy: .public)")
        case .error:
            osLogger.error("\(message, privacy: .public)")
        }

        #if DEBUG
        let entry: LogEntry = LogEntry(
            timestamp: Date().timeIntervalSince1970,
            subsystem: configuration.subsystem,
            category: category,
            level: level,
            file: fileName(fromFileID: file),
            line: line,
            function: function,
            message: message,
            device: configuration.deviceName,
            deviceId: configuration.deviceId
        )
        LogPipeline.shared.submit(entry)
        #endif
    }
}
