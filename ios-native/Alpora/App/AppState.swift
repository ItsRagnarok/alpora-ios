import Foundation
import Observation
import Supabase
import UIKit

/// Global app state: the signed-in user, their profile and Pro status.
/// Injected with `.environment(appState)`; read with `@Environment(AppState.self)`.
@MainActor
@Observable
final class AppState {
    /// The app's one instance; AppDelegate uses it to open notifications.
    static let shared = AppState()

    var session: Session?
    var profile: Profile? {
        didSet { rememberPro() }
    }
    var isLoadingSession = true
    /// Set to true to present the emergency (SOS) screen from anywhere.
    var showEmergency = false
    /// Set to true to present the Pro paywall from anywhere.
    var showPaywall = false
    /// Set to true to present the sign-in screen from anywhere.
    var showAuth = false
    /// Shown on top of the sign-in screen (e.g. the email link could not be used).
    var authNotice: String?
    /// One-button message shown over the whole app.
    var alertMessage: String?
    /// Tab currently selected in RootView.
    var selectedTab: AppTab = AppState.launchTab()
    /// Section selected in the Comunitate tab.
    var communitySegment: CommunitySegment = .posts

    var userId: UUID? { session?.user.id }
    var isSignedIn: Bool { session != nil }
    /// Without a loaded profile (no signal at launch) this is the last known status of
    /// the user. The server checks Pro again for every paid action.
    var isPro: Bool {
        if let profile { return profile.proActive == true }
        return lastKnownPro == true
    }
    /// Signed in, but the Pro status could not be read yet and was never saved here:
    /// show "reîncearcă", not the paywall.
    var isProUnknown: Bool { isSignedIn && profile == nil && lastKnownPro == nil }
    var email: String? { session?.user.email }

    private var lastKnownPro: Bool?
    private var listenTask: Task<Void, Never>?

    func start() {
        guard listenTask == nil else { return }
        listenTask = Task { [weak self] in
            for await (event, session) in supabase.auth.authStateChanges {
                guard let self else { return }
                let previousUserId = self.userId
                self.setSession(session)
                self.isLoadingSession = false
                // Session revoked, account deleted or another account: the running shares
                // can't be updated any more. A nil first session is not a sign-out (before
                // the first unlock after a restart it only means "not readable yet").
                if event == .signedOut || (previousUserId != nil && previousUserId != session?.user.id) {
                    EmergencyLocationManager.shared.sessionEnded()
                }
                // Not awaited: on weak signal it would delay the next event (a sign-out).
                if session != nil {
                    Task { await self.refreshProfile() }
                    PostPhotoCleanup.shared.run()
                }
            }
        }
        ConnectivityMonitor.shared.onReconnect { [weak self] in
            Task { await self?.refreshProfileIfMissing() }
            PostPhotoCleanup.shared.run()
        }
    }

    /// Call when the app comes to the foreground.
    func appBecameActive() {
        // If the app was started before the first unlock, the session was not readable then.
        if !isLoadingSession, session == nil { setSession(supabase.auth.currentSession) }
        EmergencyLocationManager.shared.appBecameActive()
        if isSignedIn {
            Task { await refreshProfile() }
            PostPhotoCleanup.shared.run()
        }
    }

    private func setSession(_ new: Session?) {
        let changed = new?.user.id != userId
        session = new
        guard changed else { return }
        profile = nil
        lastKnownPro = userId.flatMap { UserDefaults.standard.object(forKey: Self.proKey($0)) as? Bool }
    }

    private static func proKey(_ userId: UUID) -> String { "alpora.lastKnownPro.\(userId.uuidString)" }

    private func rememberPro() {
        guard let profile, profile.userId == userId else { return }
        lastKnownPro = profile.proActive == true
        UserDefaults.standard.set(profile.proActive == true, forKey: Self.proKey(profile.userId))
    }

    func refreshProfileIfMissing() async {
        if isSignedIn && profile == nil { await refreshProfile() }
    }

    func refreshProfile() async {
        guard let uid = userId else { profile = nil; return }
        do {
            let rows: [Profile] = try await supabase
                .from("profiles")
                .select(Profile.columns)
                .eq("user_id", value: uid)
                .limit(1)
                .execute()
                .value
            // The user may have changed while the request was running.
            if userId == uid { profile = rows.first }
        } catch {
            print("[AppState] profile load failed: \(error)")
        }
    }

    /// Call before an action that needs an account; opens sign-in if needed.
    func requireSignIn() -> Bool {
        if isSignedIn { return true }
        showAuth = true
        return false
    }

    /// Call before a Pro-only action; opens the paywall if needed.
    func requirePro() -> Bool {
        guard requireSignIn() else { return false }
        if isPro { return true }
        guard isProUnknown else {
            showPaywall = true
            return false
        }
        // Ask the server before showing a paywall to somebody who may already pay.
        Task {
            await refreshProfile()
            if isProUnknown {
                alertMessage = "Nu am putut verifica abonamentul. Verifică semnalul și încearcă din nou."
            } else if !isPro {
                showPaywall = true
            }
        }
        return false
    }

    /// Order matters: the shares and the push token can only be closed on the server
    /// while the session is still valid. Every step has a time limit, for no signal.
    func signOut() async {
        let sosClosed = await EmergencyLocationManager.shared.stopAllShares()
        await PushRegistration.shared.unregister()
        let uid = userId
        // Removes the session from the phone first, then tells the server.
        await waitAtMost(5) { _ = try? await supabase.auth.signOut() }
        setSession(nil)
        if let uid { UserDefaults.standard.removeObject(forKey: Self.proKey(uid)) }
        if !sosClosed {
            alertMessage = "Locația de urgență s-a oprit pe telefon, dar nu am putut anunța serverul. Contactele tale pot primi o alertă: spune-le că ești bine. Când te autentifici din nou, o închidem automat."
        }
    }

    // MARK: Links

    /// Return link of the confirmation email: ro.alpora.app://auth-callback?code=...
    func handleAuthCallback(_ url: URL) async {
        guard url.scheme?.lowercased() == Config.oauthRedirect.scheme,
              url.host()?.lowercased() == Config.oauthRedirect.host() else { return }
        do {
            _ = try await supabase.auth.session(from: url)
        } catch {
            print("[Auth] link failed: \(error)")
            guard supabase.auth.currentSession == nil else { return }
            // The auth server puts its answer in the query or in the fragment.
            let answer = [url.query(), url.fragment()].compactMap { $0 }.joined(separator: "&")
            let keys = Set(answer.split(separator: "&").compactMap { $0.split(separator: "=").first.map(String.init) })
            if !keys.isDisjoint(with: ["error", "error_code", "error_description"]) {
                authNotice = "Linkul a expirat sau a fost deja folosit. Dacă ai confirmat deja emailul, autentifică-te cu parola."
            } else if error is URLError {
                authNotice = "Emailul e confirmat, dar nu ai conexiune la internet. Autentifică-te cu parola când ai semnal."
            } else if keys.contains("code") {
                authNotice = "Emailul e confirmat. Autentifică-te cu parola."
            } else {
                authNotice = "Linkul nu este valid. Autentifică-te cu parola."
            }
            showAuth = true
        }
    }

    /// Opens what a tapped notification is about. `path` is the "url" of the push: a
    /// path of alpora.ro ("/profile") or one used by the app itself ("/sos").
    func openNotification(_ path: String) {
        let first = path.split(separator: "/").first.map(String.init) ?? ""
        switch path.hasPrefix("/") ? first : "" {
        case "sos":
            showAuth = false
            showPaywall = false
            showEmergency = true
        case "profile":
            show(.profile)
        case "expeditions":
            communitySegment = .expeditions
            show(.community)
        case "dashboard", "community", "cazari", "ghizi":
            show(.community)
        case "trasee":
            show(.routes)
        case "conditii-montane":
            show(.conditions)
        default:
            // Not a screen of the app (messages, news): open the website.
            guard path != "/", let url = URL(string: path, relativeTo: Config.siteURL)?.absoluteURL,
                  url.scheme == "https" else { return }
            UIApplication.shared.open(url)
        }
    }

    private func show(_ tab: AppTab) {
        showAuth = false
        showPaywall = false
        showEmergency = false
        selectedTab = tab
    }
}

enum AppTab: String, Hashable {
    case routes, map, conditions, community, profile
}

extension AppState {
    /// `-AlporaTab map` launch argument (used by CI screenshots) picks the first tab.
    static func launchTab() -> AppTab {
        UserDefaults.standard.string(forKey: "AlporaTab").flatMap(AppTab.init(rawValue:)) ?? .routes
    }
}
