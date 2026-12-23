import Foundation
import Observation

/// State of the signed-in Profile tab: profile, stats, saved trails, friends.
@MainActor
@Observable
final class ProfileHomeModel {
    var profile: Profile?
    var phone: String?
    /// False until `get_my_phone` has answered; then `phone == nil` means "none saved".
    var phoneLoaded = false
    var checkinCount: Int?

    var savedRoutes: [Route] = []
    var savedRoutesLoaded = false
    var savedRoutesError: String?

    var friends: [FriendsListItem] = []
    var friendRequests: [FriendsIncomingRequest] = []
    var friendsLoaded = false
    var friendsError: String?

    /// The user whose admin role the server has confirmed. Compare it with the signed-in
    /// user: nil while unknown, for everybody else and after an error.
    private(set) var adminUserId: UUID?

    var isLoading = false
    var loadError: String?
    /// Short-lived confirmation / error shown as a banner.
    var toast: String?

    private var busyRequestIds: Set<UUID> = []

    func isBusy(_ requestId: UUID) -> Bool { busyRequestIds.contains(requestId) }

    func reset() {
        profile = nil
        phone = nil
        phoneLoaded = false
        checkinCount = nil
        savedRoutes = []
        savedRoutesLoaded = false
        savedRoutesError = nil
        friends = []
        friendRequests = []
        friendsLoaded = false
        friendsError = nil
        adminUserId = nil
        loadError = nil
        toast = nil
    }

    /// Loads everything in parallel; each part fails independently.
    func load(userId: UUID, appState: AppState) async {
        isLoading = true
        defer { isLoading = false }

        async let profileTask: Void = loadProfile(userId: userId, appState: appState)
        async let phoneTask: Void = loadPhone()
        async let statsTask: Void = loadStats(userId: userId)
        async let routesTask: Void = loadSavedRoutes()
        async let friendsTask: Void = loadFriends()
        async let adminTask: Void = loadAdminRole(userId: userId)
        _ = await (profileTask, phoneTask, statsTask, routesTask, friendsTask, adminTask)
    }

    func loadProfile(userId: UUID, appState: AppState) async {
        do {
            let p = try await ProfileService.fetchProfile(userId: userId)
            profile = p
            loadError = nil
            // Keep the global state in sync (isPro, name in other tabs).
            if let p { appState.profile = p }
        } catch {
            if profile == nil {
                loadError = ProfileService.message(for: error, fallback: "Nu am putut încărca profilul. Verifică conexiunea și trage în jos ca să reîncerci.")
            }
        }
    }

    /// On error the last known phone stays.
    private func loadPhone() async {
        do {
            phone = try await ProfileService.fetchMyPhone()
            phoneLoaded = true
        } catch {
            print("[Profile] phone load failed: \(error)")
        }
    }

    private func loadAdminRole(userId: UUID) async {
        do {
            let isAdmin = try await AdminService.isAdmin(userId: userId)
            guard !Task.isCancelled else { return }
            adminUserId = isAdmin ? userId : nil
        } catch {
            // Cancelled because another screen was opened (maybe the admin one): nothing changed.
            guard !Task.isCancelled else { return }
            adminUserId = nil
        }
    }

    func loadStats(userId: UUID) async {
        do {
            checkinCount = try await ProfileService.fetchCheckinCount(userId: userId)
        } catch {
            print("[Profile] check-in count failed: \(error)")
        }
    }

    func loadSavedRoutes() async {
        do {
            savedRoutes = try await RoutesService.savedRoutes()
            savedRoutesError = nil
        } catch {
            savedRoutesError = "Nu am putut încărca traseele salvate."
        }
        savedRoutesLoaded = true
    }

    func loadFriends() async {
        do {
            async let requestsTask = FriendsService.incomingRequests()
            let list = try await FriendsService.listFriends()
            let requests = try await requestsTask
            friends = list
            friendRequests = requests
            friendsError = nil
        } catch {
            friendsError = FriendsService.message(for: error, fallback: "Nu am putut încărca prietenii.")
        }
        friendsLoaded = true
    }

    func respond(to request: FriendsIncomingRequest, accept: Bool) async {
        busyRequestIds.insert(request.requestId)
        defer { busyRequestIds.remove(request.requestId) }
        do {
            try await FriendsService.respond(requestId: request.requestId, accept: accept)
            friendRequests.removeAll { $0.requestId == request.requestId }
            toast = accept ? "Prieten adăugat." : "Cerere refuzată."
            if accept { await loadFriends() }
        } catch {
            toast = FriendsService.message(for: error, fallback: "Nu am putut răspunde la cerere. Încearcă din nou.")
        }
    }

    /// After blocking someone: hide them now, then read the lists again.
    func didBlock(userId: UUID) {
        friends.removeAll { $0.friendId == userId }
        friendRequests.removeAll { $0.senderId == userId }
        Task { await loadFriends() }
    }

    func remove(_ friend: FriendsListItem) async {
        do {
            try await FriendsService.remove(friendId: friend.friendId)
            friends.removeAll { $0.friendId == friend.friendId }
            toast = "Prieten eliminat."
        } catch {
            toast = FriendsService.message(for: error, fallback: "Nu am putut elimina prietenul. Încearcă din nou.")
        }
    }
}
