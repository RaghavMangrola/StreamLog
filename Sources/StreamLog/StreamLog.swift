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
    private var heartbeatTimer: Timer?
    private var lastPongTime: Date?
    private var lastConnectedEndpoint: NWEndpoint?
    private var awaitingPong = false
    private var pingSequence = 0
    private var cachedRetryAttempts = 0
    private var isRetryingCachedEndpoint = false
    private var reconnectWorkItem: DispatchWorkItem?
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
        startStreaming()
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
        let sendBlock = { [weak self] in
            guard let self = self else { return }
            self.trimPendingLogEntries(now: entry.timestamp)
            if self.isConnected, let streamer = self.streamer, streamer.canSend {
                streamer.send(entry)
            } else {
                self.pendingLogEntries.append(entry)
                self.trimPendingLogEntries(now: entry.timestamp)
            }
        }

        if Thread.isMainThread {
            sendBlock()
        } else {
            DispatchQueue.main.async(execute: sendBlock)
        }
    }

    private func startStreaming() {
        isConnecting = false
        isConnected = false
        stopHeartbeat()
        awaitingPong = false
        lastPongTime = nil
        pingSequence = 0
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil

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

    private func connect(to endpoint: NWEndpoint) {
        guard streamer == nil, !isConnecting else { return }
        isConnecting = true
        browser?.stop()

        let streamer = TCPStreamer(endpoint: endpoint)
        streamer.onReady = { [weak self] in
            guard let self = self else { return }
            self.isConnecting = false
            self.isConnected = true
            self.lastConnectedEndpoint = endpoint
            self.lastPongTime = Date()
            self.awaitingPong = false
            self.isRetryingCachedEndpoint = false
            self.cachedRetryAttempts = 0
            self.startHeartbeat()
            self.flushPendingLogEntries()
        }
        streamer.onPong = { [weak self] in
            guard let self = self else { return }
            self.lastPongTime = Date()
            self.awaitingPong = false
        }
        streamer.onDisconnect = { [weak self] in
            self?.handleConnectionDead()
        }
        self.streamer = streamer
        streamer.start()
    }

    private func setupObserversIfNeeded() {
        #if canImport(UIKit)
        guard observers.isEmpty else { return }
        let token = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.startStreaming()
        }
        observers.append(token)
        #endif
    }

    private func beginReconnectSequence() {
        cachedRetryAttempts = 0
        isRetryingCachedEndpoint = false
        if let endpoint = lastConnectedEndpoint {
            attemptCachedConnect(to: endpoint)
        } else {
            startBrowsing()
        }
    }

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

    private func scheduleCachedRetry() {
        guard let endpoint = lastConnectedEndpoint else {
            isRetryingCachedEndpoint = false
            startBrowsing()
            return
        }

        guard cachedRetryAttempts < StreamLogCore.cachedRetryLimit else {
            isRetryingCachedEndpoint = false
            startBrowsing()
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            self?.attemptCachedConnect(to: endpoint)
        }
        reconnectWorkItem?.cancel()
        reconnectWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + StreamLogCore.cachedRetryInterval, execute: workItem)
    }

    private func startBrowsing() {
        let browser = BonjourBrowser(serviceType: serviceType)
        browser.onService = { [weak self] endpoint in
            self?.connect(to: endpoint)
        }
        self.browser = browser
        browser.start()
    }

    private func startHeartbeat() {
        let startBlock = { [weak self] in
            guard let self = self else { return }
            self.heartbeatTimer?.invalidate()
            self.heartbeatTimer = Timer.scheduledTimer(
                withTimeInterval: StreamLogCore.pingInterval,
                repeats: true
            ) { [weak self] _ in
                self?.sendPing()
            }
        }

        if Thread.isMainThread {
            startBlock()
        } else {
            DispatchQueue.main.async(execute: startBlock)
        }
    }

    private func stopHeartbeat() {
        let stopBlock = { [weak self] in
            self?.heartbeatTimer?.invalidate()
            self?.heartbeatTimer = nil
        }

        if Thread.isMainThread {
            stopBlock()
        } else {
            DispatchQueue.main.async(execute: stopBlock)
        }
    }

    private func sendPing() {
        guard streamer != nil else { return }

        if awaitingPong {
            handleConnectionDead()
            return
        }

        awaitingPong = true
        pingSequence += 1
        let pingId = pingSequence
        let ping = PingMessage(type: "ping", ts: Date().timeIntervalSince1970)
        streamer?.send(ping)

        DispatchQueue.main.asyncAfter(deadline: .now() + StreamLogCore.pongTimeout) { [weak self] in
            guard let self = self else { return }
            guard self.awaitingPong, self.pingSequence == pingId else { return }
            self.handleConnectionDead()
        }
    }

    private func handleConnectionDead() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.handleConnectionDead()
            }
            return
        }

        stopHeartbeat()
        awaitingPong = false
        lastPongTime = nil
        pingSequence = 0
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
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
