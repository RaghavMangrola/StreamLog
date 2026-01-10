#if DEBUG
import Foundation
import Network

final class BonjourBrowser {
    private let serviceType: String
    private let queue = DispatchQueue(label: "streamlog.bonjour")
    private var browser: NWBrowser?

    var onService: (@MainActor (NWEndpoint) -> Void)?

    init(serviceType: String) {
        self.serviceType = serviceType
    }

    func start() {
        stop()

        let parameters = NWParameters.tcp
        let descriptor = NWBrowser.Descriptor.bonjour(type: serviceType, domain: nil)
        let browser = NWBrowser(for: descriptor, using: parameters)

        browser.browseResultsChangedHandler = { [weak self] _, changes in
            for change in changes {
                if case let .added(result) = change {
                    self?.handle(result: result)
                }
            }
        }

        browser.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.stop()
            }
        }

        self.browser = browser
        browser.start(queue: queue)
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    private func handle(result: NWBrowser.Result) {
        guard case .service = result.endpoint else { return }
        Task { @MainActor [weak self] in
            self?.onService?(result.endpoint)
        }
    }
}
#endif
