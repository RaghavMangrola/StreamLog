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
        streamer?.send(entry)
    }

    private func startStreaming() {
        isConnecting = false
        streamer?.stop()
        streamer = nil
        browser?.stop()

        setupObserversIfNeeded()

        let browser = BonjourBrowser(serviceType: serviceType)
        browser.onService = { [weak self] endpoint in
            self?.connect(to: endpoint)
        }
        self.browser = browser
        browser.start()
    }

    private func connect(to endpoint: NWEndpoint) {
        guard streamer == nil, !isConnecting else { return }
        isConnecting = true
        browser?.stop()

        let streamer = TCPStreamer(endpoint: endpoint)
        streamer.onReady = { [weak self] in
            self?.isConnecting = false
        }
        streamer.onDisconnect = { [weak self] in
            guard let self = self else { return }
            self.isConnecting = false
            self.streamer = nil
            self.startStreaming()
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
