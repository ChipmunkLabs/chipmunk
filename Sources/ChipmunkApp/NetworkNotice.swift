import Network
import SwiftUI

/// Passive macOS path updates only. A usable path does not prove a specific
/// service is reachable, and a VPN may start on demand. Keep manual retry
/// available and let the service report its actual error.
@MainActor
final class ServiceConnectivity: ObservableObject {
    static let shared = ServiceConnectivity()
    @Published private(set) var offline = false
    private let monitor: NWPathMonitor?

    init(observe: Bool = true) {
        monitor = observe ? NWPathMonitor() : nil
        monitor?.pathUpdateHandler = { [weak self] path in
            let status = path.status
            Task { @MainActor [weak self] in self?.update(status) }
        }
        monitor?.start(queue: DispatchQueue(label: "com.chipmunk.connectivity"))
    }

    func update(_ status: NWPath.Status) {
        let disconnected = status == .unsatisfied
        if offline != disconnected { offline = disconnected }
    }

    deinit { monitor?.cancel() }
}

struct NetworkNotice: View {
    let service: String
    @ObservedObject private var connection: ServiceConnectivity

    init(_ service: String, connection: ServiceConnectivity? = nil) {
        self.service = service
        self.connection = connection ?? ServiceConnectivity.shared
    }

    var body: some View {
        if connection.offline {
            Label("Mac offline · \(service) requires a network connection.", systemImage: "wifi.slash")
                .font(.callout.weight(.medium)).foregroundStyle(Color.warmAccent)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
