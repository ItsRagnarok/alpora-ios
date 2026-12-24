import Foundation
import Supabase

/// Written by the app itself, shown as it is.
struct AdminActionError: Error {
    let message: String
}

/// Reads and actions of the admin screens. The app only hides them from everybody else:
/// the server (RLS and the admin functions) checks the role on every request.
enum AdminService {

    // MARK: Access and summary

    static func isAdmin(userId: UUID) async throws -> Bool {
        struct Row: Decodable { let role: String }
        let rows: [Row] = try await supabase
            .from("user_roles")
            .select("role")
            .eq("user_id", value: userId)
            .eq("role", value: "admin")
            .limit(1)
            .execute()
            .value
        return !rows.isEmpty
    }

    static func stats() async throws -> AdminStats {
        let response = try await supabase.rpc("admin_dashboard_stats").execute()
        guard let row = try JSONDecoder().decode([AdminStats].self, from: response.data).first else {
            throw AdminActionError(message: "Cifrele nu sunt disponibile.")
        }
        return row
    }

    static func openFeedbackCount() async throws -> Int {
        let response = try await supabase
            .from("platform_feedback")
            .select("id", head: true, count: .exact)
            .eq("status", value: "open")
            .execute()
        return try unwrap(response.count)
    }

    static func pendingGuidesCount() async throws -> Int {
        let response = try await supabase
            .from("guide_applications")
            .select("id", head: true, count: .exact)
            .eq("status", value: "pending")
            .is("archived_at", value: nil)
            .execute()
        return try unwrap(response.count)
    }

    /// `emergency_shares` can't be read directly, not even by an admin, so a count query
    /// would always say 0. The server closes every share after 12 hours: the active ones
    /// are among the newest.
    static func activeSharesCount() async throws -> Int {
        try await emergencyShares(offset: 0, limit: 100).filter(\.isActive).count
    }

    private static func unwrap(_ count: Int?) throws -> Int {
        guard let count else { throw AdminActionError(message: "Numărul nu este disponibil.") }
        return count
    }

    // MARK: Names

    /// The tables below have no direct link to `profiles`, so names need a second query.
    /// If it fails, the list is still shown.
    private static func people(_ ids: [UUID]) async -> [UUID: ExpeditionPerson] {
        let values: [any PostgrestFilterValue] = Set(ids).map { $0 as any PostgrestFilterValue }
        guard !values.isEmpty else { return [:] }
        do {
            let rows: [ExpeditionPerson] = try await supabase
                .from("profiles")
                .select(ExpeditionPerson.columns)
                .in("user_id", values: values)
                .execute()
                .value
            var byId: [UUID: ExpeditionPerson] = [:]
            for row in rows { byId[row.userId] = row }
            return byId
        } catch {
            print("[Admin] names failed: \(error)")
            return [:]
        }
    }

    // MARK: Feedback

    static func feedback(open: Bool, offset: Int, limit: Int) async throws -> [AdminFeedbackItem] {
        let rows: [AdminFeedback] = try await supabase
            .from("platform_feedback")
            .select(AdminFeedback.columns)
            .eq("status", value: open ? "open" : "reviewed")
            .order("created_at", ascending: false)
            .order("id")
            .range(from: offset, to: offset + limit - 1)
            .execute()
            .value
        let names = await people(rows.map(\.userId))
        return rows.map {
            AdminFeedbackItem(feedback: $0,
                              authorName: names[$0.userId]?.displayName ?? AdminFormat.unknownName,
                              report: AdminReport($0))
        }
    }

    static func markReviewed(feedbackId: UUID) async throws {
        let values: [String: AnyJSON] = [
            "status": .string("reviewed"),
            "reviewed_at": .string(ISO8601DateFormatter().string(from: Date())),
        ]
        let changed: [ChangedRow] = try await supabase
            .from("platform_feedback")
            .update(values)
            .eq("id", value: feedbackId)
            .select("id")
            .execute()
            .value
        try requireChange(changed, "Mesajul nu a putut fi marcat. Trage lista în jos ca să o actualizezi.")
    }

    // MARK: Users

    static func users(search: String, offset: Int, limit: Int) async throws -> [AdminUser] {
        var query = supabase
            .from("profiles")
            .select(AdminUser.columns)
            .is("deleted_at", value: nil)
        if !search.isEmpty { query = query.ilike("full_name", pattern: "%\(escapedPattern(search))%") }
        return try await query
            .order("created_at", ascending: false)
            .order("user_id")
            .range(from: offset, to: offset + limit - 1)
            .execute()
            .value
    }

    /// `%` and `_` are wildcards of LIKE. `*` is one too (PostgREST) and can't be escaped:
    /// `_` stands for exactly one character.
    private static func escapedPattern(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
            .replacingOccurrences(of: "*", with: "_")
    }

    static func user(id: UUID) async throws -> AdminUser? {
        let rows: [AdminUser] = try await supabase
            .from("profiles")
            .select(AdminUser.columns)
            .eq("user_id", value: id)
            .limit(1)
            .execute()
            .value
        return rows.first
    }

    /// Only grants the badge. The website also emails the member when it takes it back.
    static func verify(userId: UUID) async throws {
        struct Params: Encodable { let _user_id: UUID; let _verified: Bool }
        try await supabase.rpc("admin_set_verified", params: Params(_user_id: userId, _verified: true)).execute()
    }

    static func setSuspension(_ status: AdminSuspension, userId: UUID) async throws {
        struct Params: Encodable { let _user_id: UUID; let _status: String }
        try await supabase.rpc("admin_set_suspension_status", params: Params(_user_id: userId, _status: status.rawValue)).execute()
    }

    // MARK: Bookings

    static func bookings(offset: Int, limit: Int) async throws -> [AdminBookingItem] {
        let rows: [AdminBooking] = try await supabase
            .from("marketplace_bookings")
            .select(AdminBooking.columns)
            .order("created_at", ascending: false)
            .order("id")
            .range(from: offset, to: offset + limit - 1)
            .execute()
            .value
        let names = await people(rows.map(\.customerUserId))
        return rows.map {
            AdminBookingItem(details: $0, customerName: names[$0.customerUserId]?.displayName ?? AdminFormat.unknownName)
        }
    }

    // MARK: Expeditions

    /// `id`: only that expedition (opened from a report).
    static func expeditions(id: UUID?, offset: Int, limit: Int) async throws -> [AdminExpeditionItem] {
        var query = supabase
            .from("expeditions")
            .select(AdminExpeditionItem.columns)
        if let id { query = query.eq("id", value: id) }
        let rows: [Expedition] = try await query
            .order("created_at", ascending: false)
            .order("id")
            .range(from: offset, to: offset + limit - 1)
            .execute()
            .value
        let names = await people(rows.map(\.userId))
        return rows.map {
            AdminExpeditionItem(expedition: $0, organizerName: names[$0.userId]?.displayName ?? AdminFormat.unknownName)
        }
    }

    static func deleteExpedition(id: UUID) async throws {
        let deleted: [ChangedRow] = try await supabase
            .from("expeditions")
            .delete()
            .eq("id", value: id)
            .select("id")
            .execute()
            .value
        try requireChange(deleted, "Expediția nu a putut fi ștearsă. Poate a fost ștearsă deja: trage lista în jos ca să o actualizezi.")
    }

    // MARK: Posts

    /// The reported comment, if any, then the post.
    static func reportedPosts(postId: UUID, commentId: UUID?) async throws -> [AdminPostItem] {
        let posts: [CommunityPost] = try await supabase
            .from("community_posts")
            .select(CommunityPost.columns)
            .eq("id", value: postId)
            .limit(1)
            .execute()
            .value
        var comments: [PostComment.Row] = []
        if let commentId {
            comments = try await supabase
                .from("post_comments")
                .select(PostComment.Row.columns)
                .eq("id", value: commentId)
                .limit(1)
                .execute()
                .value
        }
        let names = await people(posts.map(\.userId) + comments.map(\.userId))
        return comments.map {
            AdminPostItem(id: $0.id, isComment: true, body: $0.body, images: [], userId: $0.userId,
                          authorName: names[$0.userId]?.displayName ?? AdminFormat.unknownName, createdAt: $0.createdAt)
        } + posts.map {
            AdminPostItem(id: $0.id, isComment: false, body: $0.body, images: $0.images, userId: $0.userId,
                          authorName: names[$0.userId]?.displayName ?? AdminFormat.unknownName,
                          createdAt: AlporaJSON.parseDate($0.createdAt))
        }
    }

    /// Without a penalty in the score of the author, unlike `admin_remove_post_for_spam`.
    static func deletePost(_ item: AdminPostItem) async throws {
        let deleted: [ChangedRow] = try await supabase
            .from(item.isComment ? "post_comments" : "community_posts")
            .delete()
            .eq("id", value: item.id)
            .select("id")
            .execute()
            .value
        try requireChange(deleted, item.isComment
            ? "Comentariul nu a putut fi șters. Poate a fost șters deja: trage lista în jos ca să o actualizezi."
            : "Postarea nu a putut fi ștearsă. Poate a fost ștearsă deja: trage lista în jos ca să o actualizezi.")
        if !item.isComment {
            await PostPhotoCleanup.shared.postDeleted(id: item.id, author: item.userId, images: item.images)
        }
    }

    // MARK: Emergency shares

    /// Newest first from the server; the active ones are moved to the top.
    static func emergencyShares(offset: Int, limit: Int) async throws -> [AdminEmergencyShare] {
        struct Params: Encodable { let _limit: Int; let _offset: Int }
        let rows: [AdminEmergencyShare] = try await supabase
            .rpc("admin_list_emergency_shares", params: Params(_limit: limit, _offset: offset))
            .execute()
            .value
        return rows.filter(\.isActive) + rows.filter { !$0.isActive }
    }

    // MARK: Guide applications

    /// Pending first (all of them), then the newest reviewed ones. Like on the website,
    /// the ones deleted there are left out.
    static func guideApplications() async throws -> [AdminGuideItem] {
        let pending: [AdminGuideApplication] = try await supabase
            .from("guide_applications")
            .select(AdminGuideApplication.columns)
            .is("archived_at", value: nil)
            .eq("status", value: "pending")
            .order("created_at", ascending: false)
            .execute()
            .value
        let reviewed: [AdminGuideApplication] = try await supabase
            .from("guide_applications")
            .select(AdminGuideApplication.columns)
            .is("archived_at", value: nil)
            .neq("status", value: "pending")
            .order("created_at", ascending: false)
            .limit(50)
            .execute()
            .value
        let rows = pending + reviewed
        let names = await people(rows.map(\.userId))
        return rows.map { AdminGuideItem(application: $0, person: names[$0.userId]) }
    }

    static func reviewGuide(applicationId: UUID, approve: Bool, note: String) async throws {
        struct Params: Encodable { let _application_id: UUID; let _approve: Bool; let _note: String? }
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let params = Params(_application_id: applicationId, _approve: approve, _note: text.isEmpty ? nil : text)
        try await supabase.rpc("admin_review_guide_application", params: params).execute()
    }

    /// Private file: the link works for one minute, as on the website.
    static func certificateURL(path: String) async throws -> URL {
        try await supabase.storage.from("guide-certificates").createSignedURL(path: path, expiresIn: 60)
    }

    // MARK: Emails

    static func emails(search: String, offset: Int, limit: Int) async throws -> [AdminEmail] {
        struct Params: Encodable { let _search: String?; let _limit: Int; let _offset: Int }
        let params = Params(_search: search.isEmpty ? nil : search, _limit: limit, _offset: offset)
        return try await supabase.rpc("admin_search_email_log", params: params).execute().value
    }

    // MARK: Health check

    static func healthCheck() async throws -> [AdminCheck] {
        let rows: [AdminCheck] = try await supabase.rpc("admin_health_check").execute().value
        return rows.sorted { ($0.order, $0.checkName) < ($1.order, $1.checkName) }
    }

    // MARK: Results and errors

    private struct ChangedRow: Decodable { let id: UUID }

    /// Without the right to change a row, the server answers "ok" and changes nothing.
    private static func requireChange(_ rows: [ChangedRow], _ message: String) throws {
        if rows.isEmpty { throw AdminActionError(message: message) }
    }

    static func message(_ error: Error, fallback: String) -> String {
        if let e = error as? AdminActionError { return e.message }
        if let e = error as? PostgrestError {
            // P0001: sentences written in Romanian by our own functions.
            if e.code == "P0001" { return e.message }
            if e.code == "42501" { return "Nu ai permisiunea pentru această acțiune." }
            if e.code?.hasPrefix("PGRST30") == true { return "Sesiunea a expirat. Autentifică-te din nou." }
            return fallback
        }
        if let e = error as? URLError {
            // The request may have reached the server.
            if e.code == .timedOut || e.code == .networkConnectionLost {
                return "Conexiunea s-a întrerupt. Actualizează lista înainte să încerci din nou."
            }
            return "Nu ai conexiune la internet. Încearcă din nou."
        }
        return fallback
    }
}
