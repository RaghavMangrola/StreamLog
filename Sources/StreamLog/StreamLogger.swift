import Foundation
import os

public struct StreamLogger {
    public let category: String

    public init(category: String) {
        self.category = category
    }

    public func debug(
        _ message: String,
        file: String = #file,
        line: Int = #line,
        function: String = #function
    ) {
        log(.debug, message, file: file, line: line, function: function)
    }

    public func info(
        _ message: String,
        file: String = #file,
        line: Int = #line,
        function: String = #function
    ) {
        log(.info, message, file: file, line: line, function: function)
    }

    public func notice(
        _ message: String,
        file: String = #file,
        line: Int = #line,
        function: String = #function
    ) {
        log(.notice, message, file: file, line: line, function: function)
    }

    public func warning(
        _ message: String,
        file: String = #file,
        line: Int = #line,
        function: String = #function
    ) {
        log(.warning, message, file: file, line: line, function: function)
    }

    public func error(
        _ message: String,
        file: String = #file,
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
        let osLogger = Logger(subsystem: StreamLogCore.shared.subsystem, category: category)

        switch level {
        case .debug:
            osLogger.debug("\(message)")
        case .info:
            osLogger.info("\(message)")
        case .notice:
            osLogger.notice("\(message)")
        case .warning:
            osLogger.error("\(message)")
        case .error:
            osLogger.fault("\(message)")
        }

        #if DEBUG
        let entry = LogEntry(
            timestamp: Date().timeIntervalSince1970,
            subsystem: StreamLogCore.shared.subsystem,
            category: category,
            level: level,
            file: StreamLogCore.shared.fileName(from: file),
            line: line,
            function: function,
            message: message,
            device: StreamLogCore.shared.deviceName,
            deviceId: StreamLogCore.shared.deviceId
        )
        StreamLogCore.shared.send(entry)
        #endif
    }
}
