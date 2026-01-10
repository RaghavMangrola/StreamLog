import Foundation

#if canImport(UIKit)
import UIKit
#endif

#if DEBUG
import Network
#endif

public enum StreamLog {
    public static func configure(
        subsystem: String,
        serviceType: String = "_fieldlog._tcp",
        deviceName: String? = nil
    ) {
        StreamLogCore.shared.configure(
            subsystem: subsystem,
            serviceType: serviceType,
            deviceName: deviceName
        )
    }
}

final class StreamLogCore {
    static let shared = StreamLogCore()

    private(set) var subsystem: String
    private var serviceType: String
    private(set) var deviceName: String
    private(set) var deviceId: String

    #if DEBUG
    private var browser: BonjourBrowser?
    private var streamer: TCPStreamer?
    private var observers: [NSObjectProtocol] = []
    private var isConnecting = false
    private var isConnected = false
    private var heartbeatTask: Task<Void, Never>?
    private var pingTimeoutTask: Task<Void, Never>?
    private var lastConnectedEndpoint: NWEndpoint?
    private var awaitingPong = false
    private var pingSequence = 0
    private var cachedRetryAttempts = 0
    private var isRetryingCachedEndpoint = false
    private var reconnectTask: Task<Void, Never>?
    private var pendingLogEntries: [LogEntry] = []

    private static let pingInterval: TimeInterval = 5.0
    private static let pongTimeout: TimeInterval = 3.0
    private static let cachedRetryLimit = 3
    private static let cachedRetryInterval: TimeInterval = 0.5
    private static let pendingWindow: TimeInterval = 120.0
    private static let pendingMaxEntries = 1000
    #endif

    private init() {
        let bundleId = Bundle.main.bundleIdentifier ?? "com.app"
        subsystem = bundleId
        serviceType = "_fieldlog._tcp"
        let defaults = StreamLogCore.defaultDeviceInfo()
        deviceName = defaults.name
        deviceId = defaults.id
    }

    func configure(subsystem: String, serviceType: String, deviceName: String?) {
        #if DEBUG
        self.subsystem = subsystem
        self.serviceType = serviceType
        let defaults = StreamLogCore.defaultDeviceInfo()
        self.deviceName = deviceName ?? defaults.name
        self.deviceId = defaults.id
        Task { @MainActor [weak self] in
            self?.startStreaming()
        }
        #else
        _ = subsystem
        _ = serviceType
        _ = deviceName
        #endif
    }

    func fileName(from path: String) -> String {
        if let last = path.split(separator: "/").last {
            return String(last)
        }
        return path
    }

    #if DEBUG
    func send(_ entry: LogEntry) {
        Task { @MainActor [weak self] in
            self?.enqueue(entry)
        }
    }

    @MainActor
    private func enqueue(_ entry: LogEntry) {
        trimPendingLogEntries(now: entry.timestamp)
        if isConnected, let streamer = streamer, streamer.canSend {
            streamer.send(entry)
        } else {
            pendingLogEntries.append(entry)
            trimPendingLogEntries(now: entry.timestamp)
        }
    }

    @MainActor
    private func startStreaming() {
        isConnecting = false
        isConnected = false
        stopHeartbeat()
        awaitingPong = false
        pingSequence = 0
        reconnectTask?.cancel()
        reconnectTask = nil

        if let streamer = streamer {
            streamer.onReady = nil
            streamer.onDisconnect = nil
            streamer.onPong = nil
            streamer.stop()
        }
        streamer = nil
        browser?.stop()

        setupObserversIfNeeded()

        beginReconnectSequence()
    }

    @MainActor
    private func connect(to endpoint: NWEndpoint) {
        guard streamer == nil, !isConnecting else { return }
        isConnecting = true
        browser?.stop()

        let streamer = TCPStreamer(endpoint: endpoint)
        streamer.onReady = { [weak self] in
            self?.handleConnectionReady()
        }
        streamer.onPong = { [weak self] in
            self?.handlePong()
        }
        streamer.onDisconnect = { [weak self] in
            self?.handleConnectionDead()
        }
        self.streamer = streamer
        streamer.start()
    }

    @MainActor
    private func setupObserversIfNeeded() {
        #if canImport(UIKit)
        guard observers.isEmpty else { return }
        let token = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.startStreaming()
            }
        }
        observers.append(token)
        #endif
    }

    @MainActor
    private func beginReconnectSequence() {
        cachedRetryAttempts = 0
        isRetryingCachedEndpoint = false
        if let endpoint = lastConnectedEndpoint {
            attemptCachedConnect(to: endpoint)
        } else {
            startBrowsing()
        }
    }

    @MainActor
    private func attemptCachedConnect(to endpoint: NWEndpoint) {
        guard cachedRetryAttempts < StreamLogCore.cachedRetryLimit else {
            isRetryingCachedEndpoint = false
            startBrowsing()
            return
        }

        isRetryingCachedEndpoint = true
        cachedRetryAttempts += 1
        connect(to: endpoint)
    }

    @MainActor
    private func scheduleCachedRetry() {
        guard lastConnectedEndpoint != nil else {
            isRetryingCachedEndpoint = false
            startBrowsing()
            return
        }

        guard cachedRetryAttempts < StreamLogCore.cachedRetryLimit else {
            isRetryingCachedEndpoint = false
            startBrowsing()
            return
        }

        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let delay = UInt64(StreamLogCore.cachedRetryInterval * 1_000_000_000)
            try? await Task.sleep(nanoseconds: delay)
            if Task.isCancelled {
                return
            }
            guard let endpoint = self.lastConnectedEndpoint else {
                self.isRetryingCachedEndpoint = false
                self.startBrowsing()
                return
            }
            self.attemptCachedConnect(to: endpoint)
        }
    }

    @MainActor
    private func startBrowsing() {
        browser?.stop()
        let browser = BonjourBrowser(serviceType: serviceType)
        browser.onService = { [weak self] endpoint in
            self?.connect(to: endpoint)
        }
        self.browser = browser
        browser.start()
    }

    @MainActor
    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let interval = UInt64(StreamLogCore.pingInterval * 1_000_000_000)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                if Task.isCancelled {
                    return
                }
                self.sendPing()
            }
        }
    }

    @MainActor
    private func stopHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        pingTimeoutTask?.cancel()
        pingTimeoutTask = nil
    }

    @MainActor
    private func handleConnectionReady() {
        isConnecting = false
        isConnected = true
        if let endpoint = streamer?.connectionEndpoint {
            lastConnectedEndpoint = endpoint
        }
        awaitingPong = false
        isRetryingCachedEndpoint = false
        cachedRetryAttempts = 0
        startHeartbeat()
        flushPendingLogEntries()
    }

    @MainActor
    private func handlePong() {
        awaitingPong = false
        pingTimeoutTask?.cancel()
        pingTimeoutTask = nil
    }

    @MainActor
    private func sendPing() {
        guard isConnected, let streamer = streamer, streamer.canSend else { return }

        if awaitingPong {
            handleConnectionDead()
            return
        }

        awaitingPong = true
        pingSequence += 1
        let pingId = pingSequence
        let ping = PingMessage(type: "ping", ts: Date().timeIntervalSince1970)
        streamer.send(ping)

        pingTimeoutTask?.cancel()
        pingTimeoutTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let timeout = UInt64(StreamLogCore.pongTimeout * 1_000_000_000)
            try? await Task.sleep(nanoseconds: timeout)
            if Task.isCancelled {
                return
            }
            guard self.awaitingPong, self.pingSequence == pingId else { return }
            self.handleConnectionDead()
        }
    }

    @MainActor
    private func handleConnectionDead() {
        stopHeartbeat()
        awaitingPong = false
        pingSequence = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        isConnected = false

        if let streamer = streamer {
            streamer.onReady = nil
            streamer.onDisconnect = nil
            streamer.onPong = nil
            streamer.stop()
        }
        streamer = nil
        isConnecting = false

        if isRetryingCachedEndpoint {
            scheduleCachedRetry()
        } else {
            beginReconnectSequence()
        }
    }

    @MainActor
    private func flushPendingLogEntries() {
        guard isConnected, let streamer = streamer, streamer.canSend else { return }
        let now = Date().timeIntervalSince1970
        trimPendingLogEntries(now: now)
        guard !pendingLogEntries.isEmpty else { return }
        let entries = pendingLogEntries
        pendingLogEntries.removeAll(keepingCapacity: false)
        for entry in entries {
            streamer.send(entry)
        }
    }

    @MainActor
    private func trimPendingLogEntries(now: TimeInterval) {
        guard !pendingLogEntries.isEmpty else { return }
        let cutoff = now - StreamLogCore.pendingWindow
        pendingLogEntries.removeAll { $0.timestamp < cutoff }
        let overflow = pendingLogEntries.count - StreamLogCore.pendingMaxEntries
        if overflow > 0 {
            pendingLogEntries.removeFirst(overflow)
        }
    }
    #endif

    private static func defaultDeviceInfo() -> (name: String, id: String) {
        #if canImport(UIKit)
        let name = UIDevice.current.name
        let rawId = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        #else
        let name = Host.current().localizedName ?? "Device"
        let rawId = ProcessInfo.processInfo.globallyUniqueString
        #endif

        let compact = rawId.replacingOccurrences(of: "-", with: "")
        let suffix = String(compact.suffix(4))
        return (name: name, id: suffix.isEmpty ? "0000" : suffix)
    }
}
