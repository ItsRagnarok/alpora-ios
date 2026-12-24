import Foundation
import Observation

/// One row of `public.community_posts` (RLS: readable only by signed-in users).
struct CommunityPost: Decodable, Identifiable {
    struct LinkedExpedition: Decodable { let title: String? }

    let id: UUID
    let userId: UUID
    let body: String
    let images: [String]
    let activityType: String?
    let mountain: String?
    let county: String?
    let activityDate: Date?
    let difficulty: Difficulty?
    let routeId: UUID?
    /// Kept as text: the next page starts exactly here, and `Date` would lose the microseconds.
    let createdAt: String
    let expeditions: LinkedExpedition?

    static let columns = "id,user_id,body,images,activity_type,mountain,county,activity_date,difficulty,route_id,created_at,expeditions(title)"

    var placeLabel: String? {
        let parts = [mountain, county].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// A post with what the screens need around it. The list and the opened post share the same
/// object, so a like or a new comment shows in both.
@Observable
final class PostItem: Identifiable {
    private(set) var post: CommunityPost
    private(set) var author: ExpeditionPerson?
    private(set) var routeName: String?
    private(set) var publishedAt: Date?
    private(set) var likeCount: Int
    private(set) var isLiked: Bool
    var commentCount: Int
    @ObservationIgnored private var isLiking = false
    @ObservationIgnored private var likeChangedAt = Date.distantPast

    var id: UUID { post.id }
    var authorName: String { author?.displayName ?? "Membru Alpora" }

    init(post: CommunityPost, author: ExpeditionPerson?, routeName: String? = nil, stats: PostStats? = nil) {
        self.post = post
        self.author = author
        self.routeName = routeName
        publishedAt = AlporaJSON.parseDate(post.createdAt)
        likeCount = stats?.likeCount ?? 0
        isLiked = stats?.likedByMe ?? false
        commentCount = stats?.commentCount ?? 0
    }

    /// Takes the newly loaded values into the object already on screen. A like given since
    /// `loadStarted` stays: the loaded numbers may be from before it.
    @MainActor
    func update(from fresh: PostItem, loadStarted: Date) {
        post = fresh.post
        author = fresh.author
        routeName = fresh.routeName
        publishedAt = fresh.publishedAt
        commentCount = fresh.commentCount
        guard !isLiking, likeChangedAt < loadStarted else { return }
        likeCount = fresh.likeCount
        isLiked = fresh.isLiked
    }

    /// The heart changes right away and goes back if the server refuses.
    @MainActor
    func toggleLike(userId: UUID) async throws {
        guard !isLiking else { return }
        isLiking = true
        defer {
            isLiking = false
            likeChangedAt = Date()
        }
        let liked = !isLiked
        show(liked: liked)
        do {
            try await PostsService.setLiked(liked, postId: post.id, userId: userId)
        } catch {
            show(liked: !liked)
            throw error
        }
    }

    private func show(liked: Bool) {
        isLiked = liked
        likeCount = max(0, likeCount + (liked ? 1 : -1))
    }
}

/// By identity: needed to open a post with `navigationDestination(item:)`.
extension PostItem: Hashable {
    static func == (a: PostItem, b: PostItem) -> Bool { a === b }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// One row of `post_stats(_post_ids)`.
struct PostStats: Decodable {
    let postId: UUID
    let likeCount: Int
    let commentCount: Int
    let likedByMe: Bool
}

struct PostComment: Identifiable {
    struct Row: Decodable {
        let id: UUID
        let userId: UUID
        let body: String
        let createdAt: Date

        static let columns = "id,user_id,body,created_at"
    }

    let row: Row
    let author: ExpeditionPerson?

    var id: UUID { row.id }
    var authorName: String { author?.displayName ?? "Membru Alpora" }
}

enum PostFormat {
    /// "acum 12 min", "acum 3 h", "acum 2 zile", then the full date with the year.
    static func published(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "–" }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "acum" }
        if seconds < 3600 { return "acum \(Int(seconds / 60)) min" }
        if seconds < 86_400 { return "acum \(Int(seconds / 3600)) h" }
        let days = Int(seconds / 86_400)
        if days == 1 { return "acum o zi" }
        if days < 7 { return "acum \(days) zile" }
        return Format.dayFormatter.string(from: date)
    }

    static func comments(_ n: Int) -> String { count(n, one: "comentariu", many: "comentarii") }
    static func likes(_ n: Int) -> String { count(n, one: "apreciere", many: "aprecieri") }

    /// "1 comentariu", "3 comentarii", "20 de comentarii".
    private static func count(_ n: Int, one: String, many: String) -> String {
        if n == 1 { return "1 \(one)" }
        return n == 0 || (1...19).contains(n % 100) ? "\(n) \(many)" : "\(n) de \(many)"
    }

    /// Text cut at a limit of the website, which counts UTF-16 units.
    static func limited(_ text: String, to limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        var result = ""
        var used = 0
        for character in text {
            used += character.utf16.count
            if used > limit { break }
            result.append(character)
        }
        return result
    }
}

/// Posts of the "Postări" segment, newest first, page by page.
@MainActor
@Observable
final class PostsStore {
    private(set) var posts: CommunityLoad<[PostItem]> = .idle
    private(set) var hasMore = false
    private(set) var moreFailed = false
    /// Why the posts on screen could not be refreshed.
    private(set) var refreshError: String?
    /// Where the next page starts; also names the "load more" row in the list.
    private(set) var cursor: String?
    /// Grows with every refresh, so that the photos that failed to load are tried again.
    private(set) var reloads = 0

    @ObservationIgnored private var userId: UUID?
    @ObservationIgnored private var isLoadingMore = false
    /// Grows with every reload, so that an older answer is ignored.
    @ObservationIgnored private var generation = 0

    func load(userId: UUID?, force: Bool = false) async {
        if userId != self.userId {
            self.userId = userId
            generation += 1
            posts = .idle
            hasMore = false
            refreshError = nil
        }
        guard userId != nil, force || posts.value == nil else { return }
        if posts.value == nil { posts = .loading }
        if force { retryPhotos() }
        generation += 1
        let current = generation
        let started = Date()
        do {
            let page = try await PostsService.page(from: nil)
            guard current == generation else { return }
            // The posts already on screen keep their object: the opened one is shared with the list.
            let shown = posts.value ?? []
            posts = .loaded(page.items.map { fresh in
                guard let old = shown.first(where: { $0.id == fresh.id }) else { return fresh }
                old.update(from: fresh, loadStarted: started)
                return old
            })
            cursor = page.cursor
            hasMore = page.isFull
            moreFailed = false
            refreshError = nil
        } catch {
            guard current == generation else { return }
            let text = PostsService.message(error, fallback: "Nu am putut încărca postările.")
            if posts.value != nil {
                if !PostsService.isCancelled(error) { refreshError = text }
            } else {
                // Left the screen midway: the next visit loads again.
                posts = PostsService.isCancelled(error) ? .idle : .failed(text)
            }
        }
    }

    func loadMore() async {
        guard hasMore, !isLoadingMore, let start = cursor else { return }
        isLoadingMore = true
        moreFailed = false
        defer { isLoadingMore = false }
        let current = generation
        do {
            let page = try await PostsService.page(from: start)
            guard current == generation, let shown = posts.value else { return }
            // The page starts with the last post already shown.
            let known = Set(shown.map(\.id))
            posts = .loaded(shown + page.items.filter { !known.contains($0.id) })
            hasMore = page.isFull && page.cursor != start
            cursor = page.cursor
        } catch {
            if current == generation { moreFailed = true }
        }
    }

    func insert(_ item: PostItem) {
        guard item.post.userId == userId, let shown = posts.value, !shown.contains(where: { $0.id == item.id }) else { return }
        posts = .loaded([item] + shown)
    }

    func retryPhotos() { reloads += 1 }

    func remove(id: UUID) {
        if let shown = posts.value { posts = .loaded(shown.filter { $0.id != id }) }
    }

    func removeAuthor(_ userId: UUID) {
        if let shown = posts.value { posts = .loaded(shown.filter { $0.post.userId != userId }) }
    }
}

#if DEBUG
extension PostItem {
    /// For the CI screenshots.
    static func samples() -> [PostItem] {
        func item(_ name: String, body: String, images: [String] = [], mountain: String, day: String,
                  published: TimeInterval, route: String? = nil, stats: (likes: Int, comments: Int, liked: Bool)) -> PostItem {
            let id = UUID()
            let user = UUID()
            let post = CommunityPost(id: id, userId: user, body: body, images: images, activityType: nil, mountain: mountain, county: nil,
                                     activityDate: AlporaJSON.parseDate(day), difficulty: nil, routeId: route == nil ? nil : UUID(),
                                     createdAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-published)), expeditions: nil)
            return PostItem(post: post, author: ExpeditionPerson(userId: user, fullName: name), routeName: route,
                            stats: PostStats(postId: id, likeCount: stats.likes, commentCount: stats.comments, likedByMe: stats.liked))
        }
        return [
            item("Exemplu Unu", body: "Zi senină pe creastă, cu zăpadă doar la umbră. Am plecat devreme și am avut poteca numai pentru noi.",
                 images: ["sample-1", "sample-2", "sample-3"], mountain: "Munții Bucegi", day: "2026-12-19",
                 published: 3 * 3600, route: "Traseu exemplu", stats: (12, 3, true)),
            item("Exemplu Doi", body: "Merge cineva în Piatra Craiului sâmbăta viitoare? Caut o tură ușoară, de o zi.",
                 mountain: "Piatra Craiului", day: "2026-12-12", published: 2 * 86_400, stats: (4, 1, false)),
        ]
    }
}
#endif
