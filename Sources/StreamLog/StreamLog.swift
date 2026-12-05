import Foundation
import os

#if canImport(UIKit)
import UIKit
#endif

#if DEBUG
import Network
#endif

public enum StreamLog {
    /// Call once at launch, from the main thread (e.g. in your App or AppDelegate init).
    /// In release builds this only sets the OSLog subsystem; nothing is streamed.
    @MainActor
    public static func configure(
        subsystem: String,
        serviceType: String = "_fieldlog._tcp",
        deviceName: String? = nil
    ) {
        let device: (name: String, id: String) = StreamLog.defaultDeviceInfo()
        let configuration: StreamLogConfiguration = StreamLogConfiguration(
            subsystem: subsystem,
            serviceType: serviceType,
            deviceName: deviceName ?? device.name,
            deviceId: device.id
        )
        StreamLogConfigurationStore.shared.update(configuration)

        #if DEBUG
        StreamLogCore.shared.start(serviceType: serviceType)
        #endif
    }

    @MainActor
    private static func defaultDeviceInfo() -> (name: String, id: String) {
        #if canImport(UIKit)
        let name: String = UIDevice.current.name
        let rawId: String = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        #else
        let name: String = Host.current().localizedName ?? "Device"
        let rawId: String = ProcessInfo.processInfo.globallyUniqueString
        #endif

        let compact: String = rawId.replacingOccurrences(of: "-", with: "")
        let suffix: String = String(compact.suffix(4))
        return (name: name, id: suffix.isEmpty ? "0000" : suffix)
    }
}

/// StreamLog's own problems (e.g. missing Local Network permission) go to the Xcode console.
enum StreamLogDiagnostics {
    private static let logger: Logger = Logger(subsystem: "StreamLog", category: "StreamLog")

    static func warn(_ message: String) {
        logger.warning("[StreamLog] \(message, privacy: .public)")
    }
}

#if DEBUG
/// Thread-safe, ordered hand-off from any logging thread to the main actor.
/// `yield` is synchronous, so entries keep the order they were logged in.
final class LogPipeline: Sendable {
    static let shared: LogPipeline = LogPipeline()
    static let bufferLimit: Int = 5000

    let stream: AsyncStream<LogEntry>
    private let continuation: AsyncStream<LogEntry>.Continuation

    private init() {
        var captured: AsyncStream<LogEntry>.Continuation?
        stream = AsyncStream(bufferingPolicy: .bufferingNewest(LogPipeline.bufferLimit)) { continuation in
            captured = continuation
        }
        continuation = captured!
    }

    func submit(_ entry: LogEntry) {
        continuation.yield(entry)
    }
}

@MainActor
final class StreamLogCore {
    static let shared: StreamLogCore = StreamLogCore()

    private static let pingInterval: TimeInterval = 5.0
    private static let pongTimeout: TimeInterval = 3.0
    private static let cachedRetryLimit: Int = 3
    private static let reconnectDelay: TimeInterval = 0.5
    /// A cached Bonjour endpoint whose listener is gone sits in `.preparing` until the
    /// connect timeout fires, so keep cached attempts short before falling back to browsing.
    private static let cachedConnectTimeout: TimeInterval = 2.0
    private static let browseRestartDelay: TimeInterval = 2.0
    private static let browseRestartMaxDelay: TimeInterval = 30.0
    private static let pendingWindow: TimeInterval = 120.0
    private static let pendingMaxEntries: Int = 1000

    private var serviceType: String = StreamLogConfiguration.defaultServiceType
    private var isStarted: Bool = false
    private var consumerTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    private var browser: BonjourBrowser?
    private var streamer: TCPStreamer?
    private var lastConnectedEndpoint: NWEndpoint?
    private var cachedRetryAttempts: Int = 0
    private var isRetryingCachedEndpoint: Bool = false
    private var reconnectTask: Task<Void, Never>?
    private var consecutiveBrowseFailures: Int = 0

    private var heartbeatTask: Task<Void, Never>?
    private var pongTimeoutTask: Task<Void, Never>?
    private var awaitingPong: Bool = false

    private var pending: PendingLogBuffer = PendingLogBuffer(
        window: StreamLogCore.pendingWindow,
        maxEntries: StreamLogCore.pendingMaxEntries
    )

    private init() {}

    func start(serviceType: String) {
        if serviceType != self.serviceType {
            lastConnectedEndpoint = nil
        }
        self.serviceType = serviceType

        if !isStarted {
            isStarted = true
            startConsumingEntries()
            setupObservers()
        }
        restartConnection()
    }

    // MARK: - Log entries

    private func startConsumingEntries() {
        let stream: AsyncStream<LogEntry> = LogPipeline.shared.stream
        consumerTask = Task { @MainActor [weak self] in
            for await entry in stream {
                self?.enqueue(entry)
            }
        }
    }

    private func enqueue(_ entry: LogEntry) {
        if pending.isEmpty, let streamer = streamer, streamer.canSendLogs {
            streamer.send(entry)
            return
        }
        pending.append(entry, now: Date().timeIntervalSince1970)
        flushPending()
    }

    private func flushPending() {
        guard let streamer = streamer, streamer.canSendLogs, !pending.isEmpty else { return }
        let now: TimeInterval = Date().timeIntervalSince1970
        let entries: [LogEntry] = pending.drain(now: now)
        var index: Int = 0
        while index < entries.count && streamer.canSendLogs {
            streamer.send(entries[index])
            index += 1
        }
        if index < entries.count {
            pending.prepend(Array(entries[index...]), now: now)
        }
    }

    // MARK: - Connection lifecycle

    private func setupObservers() {
        #if canImport(UIKit)
        guard observers.isEmpty else { return }
        let token: NSObjectProtocol = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleDidBecomeActive()
            }
        }
        observers.append(token)
        #endif
    }

    /// Only reconnect if we are not already connected; a live connection just gets
    /// an immediate heartbeat so a socket that died in the background is noticed quickly.
    private func handleDidBecomeActive() {
        if let streamer = streamer {
            if streamer.isReady {
                sendPing()
            }
            // Still connecting: TCPStreamer's connect timeout covers it.
            return
        }
        restartConnection()
    }

    private func restartConnection() {
        tearDownConnection()
        cachedRetryAttempts = 0
        isRetryingCachedEndpoint = false
        reconnectStep()
    }

    private func tearDownConnection() {
        stopHeartbeat()
        reconnectTask?.cancel()
        reconnectTask = nil
        streamer?.stop()
        streamer = nil
        browser?.stop()
        browser = nil
    }

    /// Try the last known listener a few times (fast path after a blip), then fall back to Bonjour.
    private func reconnectStep() {
        if let endpoint = lastConnectedEndpoint, cachedRetryAttempts < StreamLogCore.cachedRetryLimit {
            cachedRetryAttempts += 1
            connect(to: endpoint, viaCache: true)
        } else {
            isRetryingCachedEndpoint = false
            startBrowsing()
        }
    }

    private func scheduleReconnect(after delay: TimeInterval) {
        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self = self, !Task.isCancelled else { return }
            self.reconnectTask = nil
            self.reconnectStep()
        }
    }

    private func startBrowsing() {
        browser?.stop()
        let browser: BonjourBrowser = BonjourBrowser(serviceType: serviceType)
        browser.onService = { [weak self] endpoint in
            self?.connect(to: endpoint, viaCache: false)
        }
        browser.onFailure = { [weak self] in
            guard let self = self else { return }
            self.browser = nil
            self.consecutiveBrowseFailures += 1
            self.scheduleReconnect(after: StreamLogCore.browseRestartDelay(afterFailures: self.consecutiveBrowseFailures))
        }
        self.browser = browser
        browser.start()
    }

    /// 2s, 4s, 8s, 16s, then 30s: a misconfigured Info.plist fails every time, so don't spin.
    static func browseRestartDelay(afterFailures failures: Int) -> TimeInterval {
        let exponent: Int = max(0, min(failures - 1, 10))
        let delay: TimeInterval = StreamLogCore.browseRestartDelay * pow(2.0, Double(exponent))
        return min(delay, StreamLogCore.browseRestartMaxDelay)
    }

    private func connect(to endpoint: NWEndpoint, viaCache: Bool) {
        guard streamer == nil else { return }
        browser?.stop()
        browser = nil
        isRetryingCachedEndpoint = viaCache

        let streamer: TCPStreamer = TCPStreamer(
            endpoint: endpoint,
            connectTimeout: viaCache ? StreamLogCore.cachedConnectTimeout : TCPStreamer.defaultConnectTimeout
        )
        streamer.onReady = { [weak self] in
            self?.handleConnectionReady()
        }
        streamer.onPong = { [weak self] in
            self?.handlePong()
        }
        streamer.onWritable = { [weak self] in
            self?.flushPending()
        }
        streamer.onDisconnect = { [weak self] in
            self?.handleDisconnect()
        }
        self.streamer = streamer
        streamer.start()
    }

    private func handleConnectionReady() {
        guard let streamer = streamer else { return }
        lastConnectedEndpoint = streamer.connectionEndpoint
        consecutiveBrowseFailures = 0
        cachedRetryAttempts = 0
        isRetryingCachedEndpoint = false
        startHeartbeat()
        flushPending()
    }

    private func handleDisconnect() {
        stopHeartbeat()
        streamer?.stop()
        streamer = nil
        if !isRetryingCachedEndpoint {
            // We were connected (or found via Bonjour): start a fresh round of cached retries.
            cachedRetryAttempts = 0
        }
        scheduleReconnect(after: StreamLogCore.reconnectDelay)
    }

    // MARK: - Heartbeat

    private func startHeartbeat() {
        stopHeartbeat()
        heartbeatTask = Task { @MainActor [weak self] in
            let interval: UInt64 = UInt64(StreamLogCore.pingInterval * 1_000_000_000)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard let self = self, !Task.isCancelled else { return }
                self.sendPing()
            }
        }
    }

    private func stopHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        pongTimeoutTask?.cancel()
        pongTimeoutTask = nil
        awaitingPong = false
    }

    private func sendPing() {
        guard let streamer = streamer, streamer.isReady, !awaitingPong else { return }

        awaitingPong = true
        streamer.send(PingMessage(type: "ping", ts: Date().timeIntervalSince1970))

        pongTimeoutTask?.cancel()
        pongTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(StreamLogCore.pongTimeout * 1_000_000_000))
            guard let self = self, !Task.isCancelled, self.awaitingPong else { return }
            self.handleDisconnect()
        }
    }

    private func handlePong() {
        awaitingPong = false
        pongTimeoutTask?.cancel()
        pongTimeoutTask = nil
    }
}
#endif
