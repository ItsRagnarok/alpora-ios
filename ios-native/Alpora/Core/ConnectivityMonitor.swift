import Foundation
import Network
import UIKit

/// Tells the app when an internet connection comes back, so failed work can be retried.
/// The system can report "connected" on a mountain cell that carries no data, so
/// callers must also retry on their own (foreground, timers).
@MainActor
final class ConnectivityMonitor {
    static let shared = ConnectivityMonitor()

    private let monitor = NWPathMonitor()
    private var wasOnline: Bool?
    private var handlers: [() -> Void] = []

    private init() {
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            Task { @MainActor in ConnectivityMonitor.shared.update(online: online) }
        }
        monitor.start(queue: DispatchQueue(label: "ro.alpora.connectivity"))
    }

    /// `handler` runs on the main actor every time the connection returns after being lost.
    func onReconnect(_ handler: @escaping () -> Void) {
        handlers.append(handler)
    }

    private func update(online: Bool) {
        let returned = online && wasOnline == false
        wasOnline = online
        if returned { handlers.forEach { $0() } }
    }
}

/// Keeps the app running for a short while after it goes to the background
/// (`beginBackgroundTask`), so a small network request can finish.
@MainActor
final class BackgroundActivity {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    static func run(_ name: String, _ work: () async -> Void) async {
        let activity = BackgroundActivity()
        activity.begin(name)
        await work()
        activity.end()
    }

    private func begin(_ name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
            // Out of time: iOS terminates the app if the task is not ended here.
            self.end()
        }
    }

    private func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

/// Waits for `work` at most `seconds`. When time is up the caller goes on and the
/// work continues on its own: a request without signal can hang for a minute.
@MainActor
func waitAtMost(_ seconds: Double, for work: @escaping @MainActor () async -> Void) async {
    let task = Task { @MainActor in await work() }
    let gate = WaitGate()
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        gate.continuation = continuation
        Task { @MainActor in
            await task.value
            gate.open()
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            gate.open()
        }
    }
}

@MainActor
private final class WaitGate {
    var continuation: CheckedContinuation<Void, Never>?

    func open() {
        continuation?.resume()
        continuation = nil
    }
}
