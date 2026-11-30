import Foundation
import Network

/// Tells open chats when the device comes back online, so messages waiting in the outbox go at once rather than
/// at the next retry.
@MainActor
enum ChatReachability {
    static let didBecomeOnline = Notification.Name("StupidChatKit.didBecomeOnline")

    private static var monitor: NWPathMonitor?
    private static var isOnline = true

    /// Starts watching the network path, once.
    static func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            Task { @MainActor in
                let cameOnline = online && !isOnline
                isOnline = online
                if cameOnline {
                    NotificationCenter.default.post(name: didBecomeOnline, object: nil)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "StupidChatKit.reachability"))
        self.monitor = monitor
    }
}
