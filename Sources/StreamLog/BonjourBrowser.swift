#if DEBUG
import Foundation
import Network
import dnssd

/// Browses for the listener's Bonjour service. All callbacks are delivered on the main queue.
@MainActor
final class BonjourBrowser {
    private let serviceType: String
    private var browser: NWBrowser?
    private var lastReportedProblem: String?

    var onService: (@MainActor (NWEndpoint) -> Void)?
    /// Called when browsing fails outright; the owner should restart it later.
    var onFailure: (@MainActor () -> Void)?

    init(serviceType: String) {
        self.serviceType = serviceType
    }

    func start() {
        stop()

        let descriptor: NWBrowser.Descriptor = .bonjour(type: serviceType, domain: nil)
        let browser: NWBrowser = NWBrowser(for: descriptor, using: .tcp)

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                self?.handle(results: results)
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                self?.handle(state: state)
            }
        }

        self.browser = browser
        browser.start(queue: .main)
    }

    func stop() {
        browser?.browseResultsChangedHandler = nil
        browser?.stateUpdateHandler = nil
        browser?.cancel()
        browser = nil
    }

    private func handle(results: Set<NWBrowser.Result>) {
        guard let result = results.first(where: { result in
            if case .service = result.endpoint { return true }
            return false
        }) else { return }
        onService?(result.endpoint)
    }

    private func handle(state: NWBrowser.State) {
        switch state {
        case .ready:
            lastReportedProblem = nil
        case .waiting(let error):
            report(error: error)
        case .failed(let error):
            report(error: error)
            stop()
            onFailure?()
        default:
            break
        }
    }

    private func report(error: NWError) {
        let message: String
        if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
            message = "Local network access denied. Add NSLocalNetworkUsageDescription and "
                + "NSBonjourServices (containing \(serviceType)) to Info.plist, and allow "
                + "Local Network access in Settings."
        } else {
            message = "Bonjour browse for \(serviceType) failed: \(error)"
        }
        guard message != lastReportedProblem else { return }
        lastReportedProblem = message
        StreamLogDiagnostics.warn(message)
    }
}
#endif
