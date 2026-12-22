import SwiftUI
import Supabase
import UserNotifications

@main
struct AlporaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appState)
                .tint(Brand.primary)
                .task {
                    appState.start()
                    ProStore.shared.start(appState: appState)
                }
                .onOpenURL { url in
                    Task { await appState.handleAuthCallback(url) }
                }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // The app may have been relaunched by iOS while a recording or a live location was
        // running. Restart location updates right here, before any network request: iOS
        // gives a background launch only a few seconds.
        TrackingManager.resumeInterruptedRecordingIfNeeded()
        if !EmergencyShareStore.load().isEmpty {
            let locator = EmergencyLocationManager.shared // restores the saved share and starts GPS
            Task { await locator.resumeActiveSessions() }
        }
        return true
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        PushRegistration.shared.didReceive(apnsToken: token)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("[Push] registration failed: \(error)")
    }

    /// First unlock after a restart: the saved session can be read now.
    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        guard !EmergencyShareStore.load().isEmpty else { return }
        Task { await EmergencyLocationManager.shared.resumeActiveSessions() }
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// Notifications are also shown while the app is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // "Alpora nu mai rulează" makes no sense while the app is on screen.
        let isWatchdog = notification.request.identifier == EmergencyAlerts.watchdogId
        completionHandler(isWatchdog ? [] : [.banner, .sound, .list])
    }

    /// Tapped: open the screen named by "url".
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let path = response.notification.request.content.userInfo["url"] as? String {
            Task { @MainActor in AppState.shared.openNotification(path) }
        }
        completionHandler()
    }
}

/// Saves the APNs token for the signed-in user (RPC `save_native_push_token`).
@MainActor
final class PushRegistration {
    static let shared = PushRegistration()
    private(set) var lastToken: String?

    nonisolated func didReceive(apnsToken: String) {
        Task { @MainActor in
            self.lastToken = apnsToken
            await self.saveIfPossible()
        }
    }

    func saveIfPossible() async {
        guard let token = lastToken, supabase.auth.currentUser != nil else { return }
        struct Params: Encodable { let _token: String; let _platform: String }
        do {
            try await supabase.rpc("save_native_push_token", params: Params(_token: token, _platform: "ios")).execute()
        } catch {
            print("[Push] save failed: \(error)")
        }
    }

    func requestPermission() async {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        // Without an account there is nobody to send pushes to.
        if granted && supabase.auth.currentUser != nil { UIApplication.shared.registerForRemoteNotifications() }
    }

    /// Before sign-out: this phone must stop receiving the notifications of the account.
    /// If the server can't be reached, unregistering makes the token invalid anyway.
    func unregister() async {
        if let token = lastToken {
            struct Params: Encodable { let _token: String }
            await waitAtMost(3) {
                _ = try? await supabase.rpc("remove_native_push_token", params: Params(_token: token)).execute()
            }
        }
        lastToken = nil // the next sign-in registers again and gets a new one
        UIApplication.shared.unregisterForRemoteNotifications()
    }
}
