import Foundation
import Supabase

/// Network calls for the community posts. Same tables, RPCs and limits as alpora.ro
/// (`src/lib/api/community.functions.ts`).
///
/// The list is read from `community_posts`, not from `community_feed()`: the RPC mixes the
/// posts with expeditions, partner requests and verified members, so a page of it could hold
/// no post at all. The server hides the posts and comments of blocked members in both directions.
enum PostsService {
    static let pageSize = 20
    static let bucket = "post-images"

    struct Page {
        let items: [PostItem]
        let cursor: String?
        /// There may be more posts after it.
        let isFull: Bool
    }

    // MARK: Reading

    /// `cursor`: `created_at` of the last post already shown. That post comes again, so posts
    /// published in the same instant are not skipped.
    static func page(from cursor: String?) async throws -> Page {
        var query = supabase.from("community_posts").select(CommunityPost.columns)
        if let cursor { query = query.lte("created_at", value: cursor) }
        let rows: [CommunityPost] = try await query
            .order("created_at", ascending: false)
            .order("id")
            .limit(pageSize)
            .execute()
            .value
        return Page(items: try await items(rows), cursor: rows.last?.createdAt, isFull: rows.count == pageSize)
    }

    /// Nil: deleted, or hidden because of a block.
    static func item(id: UUID) async throws -> PostItem? {
        guard let found = try await row(id: id) else { return nil }
        return try await items([found]).first
    }

    static func row(id: UUID) async throws -> CommunityPost? {
        let rows: [CommunityPost] = try await supabase
            .from("community_posts")
            .select(CommunityPost.columns)
            .eq("id", value: id)
            .limit(1)
            .execute()
            .value
        return rows.first
    }

    private static func items(_ all: [CommunityPost]) async throws -> [PostItem] {
        let blocked = await ModerationService.blockedIds()
        let rows = all.filter { !blocked.contains($0.userId) }
        guard !rows.isEmpty else { return [] }
        async let peopleTask = people(rows.map(\.userId))
        async let statsTask = stats(rows.map(\.id))
        async let routesTask = routeNames(rows.compactMap(\.routeId))
        let (authors, counts, routes) = try await (peopleTask, statsTask, routesTask)
        return rows.map { row in
            PostItem(post: row, author: authors[row.userId], routeName: row.routeId.flatMap { routes[$0] }, stats: counts[row.id])
        }
    }

    static func people(_ ids: [UUID]) async throws -> [UUID: ExpeditionPerson] {
        let values: [any PostgrestFilterValue] = Set(ids).map { $0 as any PostgrestFilterValue }
        guard !values.isEmpty else { return [:] }
        let rows: [ExpeditionPerson] = try await supabase
            .from("profiles")
            .select(ExpeditionPerson.columns)
            .in("user_id", values: values)
            .execute()
            .value
        var byId: [UUID: ExpeditionPerson] = [:]
        for row in rows { byId[row.userId] = row }
        return byId
    }

    private static func stats(_ ids: [UUID]) async throws -> [UUID: PostStats] {
        struct Params: Encodable { let _post_ids: [UUID] }
        let rows: [PostStats] = try await supabase.rpc("post_stats", params: Params(_post_ids: ids)).execute().value
        var byId: [UUID: PostStats] = [:]
        for row in rows { byId[row.postId] = row }
        return byId
    }

    /// Published trails only. Without the names, the posts are still shown.
    private static func routeNames(_ ids: [UUID]) async -> [UUID: String] {
        struct Params: Encodable { let _route_ids: [UUID] }
        struct Row: Decodable { let id: UUID; let name: String }
        guard !ids.isEmpty else { return [:] }
        do {
            let rows: [Row] = try await supabase.rpc("route_names", params: Params(_route_ids: ids)).execute().value
            var byId: [UUID: String] = [:]
            for row in rows { byId[row.id] = row.name }
            return byId
        } catch {
            print("[Posts] route names failed: \(error)")
            return [:]
        }
    }

    // MARK: Writing a post

    /// What goes in the row. The publication date is not here on purpose: the server sets it.
    struct NewPost {
        /// Chosen by the app, so the same post can be sent again without appearing twice.
        let id: UUID
        let userId: UUID
        let body: String
        let images: [String]
        let mountain: String?
        let activityDate: Date?
    }

    static func upload(_ jpeg: Data, path: String) async throws {
        _ = try await supabase.storage.from(bucket)
            .upload(path, data: jpeg, options: FileOptions(contentType: "image/jpeg", upsert: false))
    }

    /// Runs on its own: the task that asks for it may already be cancelled.
    static func removePhotos(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        Task {
            do {
                _ = try await supabase.storage.from(bucket).remove(paths: paths)
            } catch {
                print("[Posts] photo cleanup failed: \(error)")
            }
        }
    }

    /// At most 20 posts per hour, as on the website.
    static func checkPostLimit() async throws {
        struct Params: Encodable { let _action: String; let _max_count: Int; let _window_seconds: Int }
        let params = Params(_action: "create_community_post", _max_count: 20, _window_seconds: 3600)
        try await supabase.rpc("enforce_rate_limit", params: params).execute()
    }

    static func create(_ new: NewPost) async throws -> CommunityPost {
        let values: [String: AnyJSON] = [
            "id": .string(new.id.uuidString.lowercased()),
            "user_id": .string(new.userId.uuidString.lowercased()),
            "body": .string(new.body),
            "images": .array(new.images.map { AnyJSON.string($0) }),
            "mountain": new.mountain.map { AnyJSON.string($0) } ?? .null,
            "activity_date": new.activityDate.map { AnyJSON.string(CommunityFormat.isoDay.string(from: $0)) } ?? .null,
        ]
        return try await supabase
            .from("community_posts")
            .insert(values)
            .select(CommunityPost.columns)
            .single()
            .execute()
            .value
    }

    /// Also removes the photos: nothing else shows them.
    static func delete(_ post: CommunityPost) async throws {
        try await supabase
            .from("community_posts")
            .delete(returning: .minimal)
            .eq("id", value: post.id)
            .eq("user_id", value: post.userId)
            .execute()
        let folder = post.userId.uuidString.lowercased() + "/"
        removePhotos(post.images.filter { $0.hasPrefix(folder) })
    }

    // MARK: Likes

    private struct LikeRow: Encodable { let post_id: UUID; let user_id: UUID }

    static func setLiked(_ liked: Bool, postId: UUID, userId: UUID) async throws {
        if liked {
            do {
                try await supabase
                    .from("post_likes")
                    .insert(LikeRow(post_id: postId, user_id: userId), returning: .minimal)
                    .execute()
            } catch let error as PostgrestError where error.code == "23505" {
                // Already liked: nothing to do.
            }
        } else {
            try await supabase
                .from("post_likes")
                .delete(returning: .minimal)
                .eq("post_id", value: postId)
                .eq("user_id", value: userId)
                .execute()
        }
    }

    // MARK: Comments

    static func comments(postId: UUID) async throws -> [PostComment] {
        let all: [PostComment.Row] = try await supabase
            .from("post_comments")
            .select(PostComment.Row.columns)
            .eq("post_id", value: postId)
            .order("created_at")
            .execute()
            .value
        let blocked = await ModerationService.blockedIds()
        let rows = all.filter { !blocked.contains($0.userId) }
        let authors = try await people(rows.map(\.userId))
        return rows.map { PostComment(row: $0, author: authors[$0.userId]) }
    }

    /// With the same `id`, a comment sent again after a lost answer is not saved twice.
    static func addComment(id: UUID, postId: UUID, userId: UUID, body: String) async throws -> PostComment.Row {
        struct Values: Encodable { let id: UUID; let post_id: UUID; let user_id: UUID; let body: String }
        do {
            return try await supabase
                .from("post_comments")
                .insert(Values(id: id, post_id: postId, user_id: userId, body: body))
                .select(PostComment.Row.columns)
                .single()
                .execute()
                .value
        } catch let error as PostgrestError where error.code == "23505" {
            return try await supabase
                .from("post_comments")
                .select(PostComment.Row.columns)
                .eq("id", value: id)
                .single()
                .execute()
                .value
        }
    }

    static func deleteComment(id: UUID, userId: UUID) async throws {
        try await supabase
            .from("post_comments")
            .delete(returning: .minimal)
            .eq("id", value: id)
            .eq("user_id", value: userId)
            .execute()
    }

    // MARK: Errors

    static func isCancelled(_ error: Error) -> Bool { RoutesErrorText.isCancelled(error) }

    /// Romanian text for an error; sentences raised by the database (forbidden words, too
    /// many posts) are shown as they are.
    static func message(_ error: Error, fallback: String) -> String {
        if let pg = error as? PostgrestError {
            switch pg.code {
            case "P0001": return pg.message
            case "42501": return "Nu ai permisiunea pentru această acțiune. Contul tău poate fi suspendat."
            case "23503": return "Postarea nu mai există."
            case "PGRST301", "PGRST303": return "Sesiunea a expirat. Autentifică-te din nou."
            default: return fallback
            }
        }
        return CommunityErrorText.message(error, fallback: fallback)
    }
}

/// Signed links for the private bucket `post-images`, in the large size of alpora.ro
/// ("full" in `src/lib/post-images.ts`). The small one, 480 px, would be blurry here: the
/// photos fill the width of the screen.
actor PostImageCache {
    static let shared = PostImageCache()

    private var cache: [String: (url: URL, expires: Date)] = [:]

    func url(for path: String) async -> URL? {
        guard !path.isEmpty else { return nil }
        if let hit = cache[path], hit.expires > Date().addingTimeInterval(60) { return hit.url }
        do {
            let url = try await supabase.storage
                .from(PostsService.bucket)
                .createSignedURL(
                    path: path,
                    expiresIn: 3600,
                    transform: TransformOptions(width: 1600, height: 1600, resize: .contain, quality: 82)
                )
            cache[path] = (url, Date().addingTimeInterval(3600))
            return url
        } catch {
            return nil
        }
    }
}
