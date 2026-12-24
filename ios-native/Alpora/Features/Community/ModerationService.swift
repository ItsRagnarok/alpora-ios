import SwiftUI
import Supabase

/// A user blocked by the signed-in user (`list_my_blocked_users`).
struct ModerationBlockedUser: Decodable, Identifiable, Hashable {
    let userId: UUID
    var fullName: String?
    var avatarUrl: String?

    var id: UUID { userId }
    var displayName: String {
        let n = fullName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? "Membru Alpora" : n
    }
    var initials: String {
        displayName.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}

extension Notification.Name {
    /// `object` is the user's id. Lists already on screen take out the posts of a blocked user.
    static let alporaUserBlocked = Notification.Name("alporaUserBlocked")
    static let alporaUserUnblocked = Notification.Name("alporaUserUnblocked")
}

/// Blocking and reporting users and their content.
enum ModerationService {
    private struct UserParams: Encodable { let _user_id: UUID }
    private struct ReportParams: Encodable {
        let _kind: String
        let _target_id: UUID
        let _target_user_id: UUID
        let _reason: String
    }

    static func block(userId: UUID) async throws {
        try await supabase.rpc("block_user", params: UserParams(_user_id: userId)).execute()
        await MainActor.run { NotificationCenter.default.post(name: .alporaUserBlocked, object: userId) }
    }

    static func unblock(userId: UUID) async throws {
        try await supabase.rpc("unblock_user", params: UserParams(_user_id: userId)).execute()
        await MainActor.run { NotificationCenter.default.post(name: .alporaUserUnblocked, object: userId) }
    }

    static func blockedUsers() async throws -> [ModerationBlockedUser] {
        let me = supabase.auth.currentUser?.id
        let users: [ModerationBlockedUser] = try await supabase.rpc("list_my_blocked_users").execute().value
        await ModerationCache.shared.store(Set(users.map(\.userId)), for: me)
        return users
    }

    /// `kind` is "profile", "expedition", "post" or "comment"; `targetId` is the profile's user
    /// id, or the id of the expedition, post or comment.
    static func report(kind: String, targetId: UUID, targetUserId: UUID, reason: String) async throws {
        let params = ReportParams(_kind: kind, _target_id: targetId, _target_user_id: targetUserId, _reason: reason)
        try await supabase.rpc("report_content", params: params).execute()
    }

    /// Ids to hide in lists. If the server can't be asked, the last known ones.
    static func blockedIds() async -> Set<UUID> {
        if let users = try? await blockedUsers() { return Set(users.map(\.userId)) }
        return await ModerationCache.shared.ids(for: supabase.auth.currentUser?.id)
    }
}

/// Last known blocked users, per signed-in user.
private actor ModerationCache {
    static let shared = ModerationCache()
    private var owner: UUID?
    private var blocked: Set<UUID> = []

    func store(_ ids: Set<UUID>, for user: UUID?) {
        owner = user
        blocked = ids
    }

    func ids(for user: UUID?) -> Set<UUID> { owner == user ? blocked : [] }
}

/// "…" menu with Raportează / Blochează for another user or their content.
/// Shows nothing for the signed-in user's own profile.
struct ModerationMenu: View {
    let userId: UUID
    let name: String
    var kind: String
    var targetId: UUID?
    var onBlocked: () -> Void

    @Environment(AppState.self) private var appState
    @State private var showReport = false
    @State private var showBlock = false
    @State private var isBusy = false
    @State private var resultText: String?

    init(userId: UUID, name: String, kind: String = "profile", targetId: UUID? = nil, onBlocked: @escaping () -> Void = {}) {
        self.userId = userId
        self.name = name
        self.kind = kind
        self.targetId = targetId
        self.onBlocked = onBlocked
    }

    private static let reasons = [
        "Conținut ofensator sau hărțuire",
        "Spam sau înșelătorie",
        "Informații false sau periculoase",
        "Profil fals",
        "Alt motiv",
    ]

    private var reasons: [String] {
        kind == "post" || kind == "comment" ? Self.reasons.filter { $0 != "Profil fals" } : Self.reasons
    }

    private var reportTitle: String {
        switch kind {
        case "expedition": return "Raportează expediția"
        case "post": return "Raportează postarea"
        case "comment": return "Raportează comentariul"
        default: return "Raportează"
        }
    }

    private var reportQuestion: String {
        switch kind {
        case "expedition": return "De ce raportezi expediția?"
        case "post": return "De ce raportezi postarea?"
        case "comment": return "De ce raportezi comentariul?"
        default: return "De ce raportezi profilul?"
        }
    }

    var body: some View {
        if userId != appState.userId {
            Menu {
                Button {
                    if appState.requireSignIn() { showReport = true }
                } label: {
                    Label(reportTitle, systemImage: "flag")
                }
                Button(role: .destructive) {
                    if appState.requireSignIn() { showBlock = true }
                } label: {
                    Label("Blochează utilizatorul", systemImage: "hand.raised")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .disabled(isBusy)
            .accessibilityLabel("Raportează sau blochează: \(name)")
            .confirmationDialog(reportQuestion,
                                isPresented: $showReport, titleVisibility: .visible) {
                ForEach(reasons, id: \.self) { reason in
                    Button(reason) { report(reason) }
                }
                Button("Anulează", role: .cancel) {}
            } message: {
                Text("Echipa Alpora verifică raportul în cel mult 24 de ore. Persoana nu află cine a raportat.")
            }
            .alert("Blochezi pe \(name)?", isPresented: $showBlock) {
                Button("Blochează", role: .destructive) { block() }
                Button("Anulează", role: .cancel) {}
            } message: {
                Text("Nu vei mai vedea profilul, postările, comentariile și expedițiile acestei persoane. O poți debloca oricând din setările profilului.")
            }
            // On its own view: only one alert per view is reliable.
            .background {
                Color.clear
                    .alert("Alpora", isPresented: Binding(get: { resultText != nil }, set: { if !$0 { resultText = nil } })) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text(resultText ?? "")
                    }
            }
        }
    }

    private func report(_ reason: String) {
        isBusy = true
        Task {
            do {
                try await ModerationService.report(kind: kind, targetId: targetId ?? userId, targetUserId: userId, reason: reason)
                resultText = "Mulțumim. Am primit raportul și îl verificăm în cel mult 24 de ore."
            } catch {
                resultText = CommunityErrorText.message(error, fallback: "Nu am putut trimite raportul. Încearcă din nou.")
            }
            isBusy = false
        }
    }

    private func block() {
        isBusy = true
        Task {
            do {
                try await ModerationService.block(userId: userId)
                onBlocked()
            } catch {
                resultText = CommunityErrorText.message(error, fallback: "Nu am putut bloca utilizatorul. Încearcă din nou.")
            }
            isBusy = false
        }
    }
}

/// "Utilizatori blocați": list with unblock. Push it inside a NavigationStack.
struct ModerationBlockedUsersView: View {
    @State private var users: CommunityLoad<[ModerationBlockedUser]> = .idle
    @State private var busyId: UUID?
    @State private var errorText: String?

    init() {}

    var body: some View {
        Group {
            switch users {
            case .idle, .loading:
                ProgressView("Se încarcă…")
            case .failed(let message):
                ContentUnavailableView {
                    Label("Nu am putut încărca", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Reîncearcă") { Task { await load() } }
                }
            case .loaded(let list) where list.isEmpty:
                ContentUnavailableView("Niciun utilizator blocat", systemImage: "hand.raised",
                                       description: Text("Poți bloca pe cineva din meniul „…” de lângă numele lui."))
            case .loaded(let list):
                List(list) { user in
                    HStack(spacing: 12) {
                        CommunityAvatar(urlString: user.avatarUrl, initials: user.initials, size: 36)
                        Text(user.displayName)
                        Spacer()
                        Button("Deblochează") { unblock(user) }
                            .buttonStyle(.bordered)
                            .disabled(busyId != nil)
                    }
                }
            }
        }
        .navigationTitle("Utilizatori blocați")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .alert("Alpora", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    private func load() async {
        if users.value == nil { users = .loading }
        do {
            users = .loaded(try await ModerationService.blockedUsers())
        } catch {
            if users.value == nil {
                users = .failed(CommunityErrorText.message(error, fallback: "Nu am putut încărca lista."))
            }
        }
    }

    private func unblock(_ user: ModerationBlockedUser) {
        busyId = user.id
        Task {
            do {
                try await ModerationService.unblock(userId: user.userId)
                await load()
            } catch {
                errorText = CommunityErrorText.message(error, fallback: "Nu am putut debloca utilizatorul.")
            }
            busyId = nil
        }
    }
}
