import Foundation
import Supabase

/// One accepted friend, as returned by the `list_my_friends` RPC.
struct FriendsListItem: Decodable, Identifiable, Hashable {
    let friendId: UUID
    var fullName: String?
    var avatarUrl: String?
    var city: String?
    var lastActiveAt: Date?
    var isSharingLive: Bool?
    var liveLabel: String?

    var id: UUID { friendId }
    var displayName: String { (fullName?.isEmpty == false ? fullName : nil) ?? "Membru Alpora" }

    /// Same wording as the web Friends section.
    var statusText: String {
        if isSharingLive == true {
            if let label = liveLabel, !label.isEmpty { return "Partajează locația · \(label)" }
            return "Partajează locația"
        }
        guard let lastActiveAt else { return "Niciodată activ" }
        let diff = Date().timeIntervalSince(lastActiveAt)
        if diff < 3600 { return "Activ acum" }
        if diff < 86_400 { return "Activ acum \(Int(diff / 3600)) h" }
        if diff < 86_400 * 7 { return "Offline de \(Int(diff / 86_400)) zile" }
        return "Offline de peste o săptămână"
    }
}

/// A pending friend request sent to the current user (`list_incoming_friend_requests`).
struct FriendsIncomingRequest: Decodable, Identifiable, Hashable {
    let requestId: UUID
    let senderId: UUID
    var fullName: String?
    var avatarUrl: String?
    var createdAt: Date?

    var id: UUID { requestId }
    var displayName: String { (fullName?.isEmpty == false ? fullName : nil) ?? "Membru Alpora" }
}

/// A member found by name who can receive a request (`search_users_for_friend`).
struct FriendsSearchResult: Decodable, Identifiable, Hashable {
    let userId: UUID
    var fullName: String?
    var avatarUrl: String?
    var city: String?

    var id: UUID { userId }
    var displayName: String { (fullName?.isEmpty == false ? fullName : nil) ?? "Membru Alpora" }
}

/// Friends RPCs (same as `src/lib/friends.ts`). PUBLIC: used by the Emergency module.
enum FriendsService {
    private struct QueryParams: Encodable { let _query: String }
    private struct ReceiverParams: Encodable { let _receiver_id: UUID }
    private struct RespondParams: Encodable { let _request_id: UUID; let _accept: Bool }
    private struct FriendParams: Encodable { let _friend_id: UUID }

    /// The current user's accepted friends as full `Profile` rows, in the order
    /// `list_my_friends` returns them (live sharers first, then by name).
    /// Deleted (anonymized) accounts are left out.
    static func fetchFriends() async throws -> [Profile] {
        guard supabase.auth.currentUser != nil else { return [] }
        let items = try await listFriends()
        let ids = items.map(\.friendId)
        guard !ids.isEmpty else { return [] }
        let rows: [Profile] = try await supabase
            .from("profiles")
            .select(ProfileService.readableColumns)
            .in("user_id", values: ids.map { $0 as any PostgrestFilterValue })
            .is("deleted_at", value: nil)
            .execute()
            .value
        let byUser = Dictionary(rows.map { ($0.userId, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byUser[$0] }
    }

    /// Friends with live-sharing status, for the Profile screen.
    static func listFriends() async throws -> [FriendsListItem] {
        let rows: [FriendsListItem] = try await supabase.rpc("list_my_friends").execute().value
        return rows
    }

    static func incomingRequests() async throws -> [FriendsIncomingRequest] {
        let rows: [FriendsIncomingRequest] = try await supabase.rpc("list_incoming_friend_requests").execute().value
        return rows
    }

    /// Members whose name contains `query` (min. 2 characters, max. 20 results).
    /// Existing friends and pending requests (both directions) are excluded server-side.
    static func search(_ query: String) async throws -> [FriendsSearchResult] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return [] }
        let rows: [FriendsSearchResult] = try await supabase
            .rpc("search_users_for_friend", params: QueryParams(_query: q))
            .execute()
            .value
        return rows
    }

    static func sendRequest(to receiverId: UUID) async throws {
        try await supabase.rpc("send_friend_request", params: ReceiverParams(_receiver_id: receiverId)).execute()
    }

    static func respond(requestId: UUID, accept: Bool) async throws {
        try await supabase.rpc("respond_friend_request", params: RespondParams(_request_id: requestId, _accept: accept)).execute()
    }

    static func remove(friendId: UUID) async throws {
        try await supabase.rpc("remove_friend", params: FriendParams(_friend_id: friendId)).execute()
    }

    /// Romanian message for a friends error (server messages are already in Romanian).
    static func message(for error: Error, fallback: String) -> String {
        if let e = error as? PostgrestError, !e.message.isEmpty {
            let m = e.message
            // Messages raised by our SQL functions are Romanian; Postgres/PostgREST ones are not.
            if m.range(of: "[ăâîșțĂÂÎȘȚ]", options: .regularExpression) != nil { return m }
            return fallback
        }
        if error is URLError { return "Nu ai conexiune la internet. Încearcă din nou." }
        return fallback
    }
}
