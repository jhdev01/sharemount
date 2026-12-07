import Foundation

/// A Mac/NAS/PC advertising SMB file sharing on the local network.
struct DiscoveredHost: Identifiable, Hashable {
    let id: String        // Bonjour service name, e.g. "Living Room NAS"
    let name: String
    let hostname: String  // resolved, e.g. "living-room-nas.local"
}

/// Finds SMB servers on the local network via Bonjour (`_smb._tcp`).
/// Must be used from the main thread (NetServiceBrowser uses the main run loop).
final class NetworkDiscovery: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {

    @Published private(set) var hosts: [DiscoveredHost] = []
    @Published private(set) var isSearching = false

    private let browser = NetServiceBrowser()
    private var resolving: [String: NetService] = [:]   // keep services alive while resolving

    func start() {
        guard !isSearching else { return }
        hosts = []
        isSearching = true
        browser.delegate = self
        browser.searchForServices(ofType: "_smb._tcp.", inDomain: "local.")
    }

    func stop() {
        browser.stop()
        resolving.values.forEach { $0.stop() }
        resolving = [:]
        isSearching = false
    }

    deinit { browser.stop() }

    // MARK: NetServiceBrowserDelegate

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        resolving[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        resolving[service.name] = nil
        hosts.removeAll { $0.id == service.name }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        isSearching = false
    }

    // MARK: NetServiceDelegate

    func netServiceDidResolveAddress(_ sender: NetService) {
        resolving[sender.name] = nil
        guard var hostname = sender.hostName else { return }
        if hostname.hasSuffix(".") { hostname.removeLast() }

        let host = DiscoveredHost(id: sender.name, name: sender.name, hostname: hostname)
        if let i = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[i] = host
        } else {
            hosts.append(host)
            hosts.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        resolving[sender.name] = nil
    }
}
