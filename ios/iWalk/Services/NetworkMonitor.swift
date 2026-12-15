import Foundation
import Network

/// Tracks whether the device has a usable internet path, and whether Low Data Mode is on.
@Observable
final class NetworkMonitor {
    private(set) var isOnline = true
    /// Low Data Mode is on, so big downloads (offline maps) wait.
    private(set) var isConstrained = false
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { @Sendable [weak self] path in
            var online = path.status == .satisfied
            #if DEBUG
            // Launch with -iwalkOffline to try the offline screens without turning Wi-Fi off.
            if ProcessInfo.processInfo.arguments.contains("-iwalkOffline") { online = false }
            #endif
            let constrained = path.isConstrained
            Task { @MainActor in
                self?.isOnline = online
                self?.isConstrained = constrained
            }
        }
        monitor.start(queue: DispatchQueue(label: "iwalk.network"))
    }
}
