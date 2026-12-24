import Foundation
import Supabase

/// Removes from the server the photos of posts that do not exist: never published, refused or
/// deleted. The paths are remembered on the phone, because the usual reason for a failed post
/// is a lost connection, and then the photos can't be removed right away either.
///
/// One rule for every case: before removing anything, the server is asked if the post exists.
@MainActor
final class PostPhotoCleanup {
    static let shared = PostPhotoCleanup()

    private struct Entry: Codable {
        /// The account that may remove them. For another one the server would silently do nothing.
        let userId: UUID
        let postId: UUID
        let paths: [String]
        var notBefore: Date
    }

    /// A post sent without an answer could still arrive after this check. Not after so long.
    static let safeDelay: TimeInterval = 600
    private static let key = "alpora.postPhotosToRemove"

    private var entries: [Entry]
    /// Posts of the form that is open now.
    private var inProgress: Set<UUID> = []
    private var isRunning = false

    private init() {
        entries = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    private func save() {
        if entries.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    // MARK: Writing a post

    /// Before the first upload, so the photos are found even if the app is closed midway.
    func begin(postId: UUID, userId: UUID, paths: [String]) {
        guard !paths.isEmpty else { return }
        inProgress.insert(postId)
        entries.append(Entry(userId: userId, postId: postId, paths: paths, notBefore: Date().addingTimeInterval(Self.safeDelay)))
        save()
    }

    func published(postId: UUID) {
        inProgress.remove(postId)
        forget(postId)
    }

    /// The post will not be sent again. `delay`: when its fate is not known.
    func abandon(postId: UUID, delay: TimeInterval = 0) {
        inProgress.remove(postId)
        guard let index = entries.firstIndex(where: { $0.postId == postId }) else { return }
        entries[index].notBefore = Date().addingTimeInterval(delay)
        save()
        run()
    }

    // MARK: Deleted posts

    /// Call after the post was deleted, by its author or by an admin.
    func postDeleted(id: UUID, author: UUID, images: [String]) {
        // `images` is written by the author: a path from the folder of somebody else is not theirs.
        let folder = author.uuidString.lowercased() + "/"
        let paths = images.filter { $0.hasPrefix(folder) }
        guard !paths.isEmpty, let userId = supabase.auth.currentUser?.id else { return }
        entries.append(Entry(userId: userId, postId: id, paths: paths, notBefore: Date()))
        save()
        run()
    }

    // MARK: Removing

    /// Also called when the app opens, after sign-in and when the connection is back.
    func run() {
        guard !isRunning, !entries.isEmpty, let userId = supabase.auth.currentUser?.id else { return }
        isRunning = true
        Task {
            var tried: Set<UUID> = []
            while supabase.auth.currentUser?.id == userId, let entry = next(for: userId, except: tried) {
                tried.insert(entry.postId)
                do {
                    if try await PostsService.row(id: entry.postId) == nil {
                        _ = try await supabase.storage.from(PostsService.bucket).remove(paths: entry.paths)
                    }
                    forget(entry.postId)
                } catch {
                    print("[Posts] photo cleanup failed: \(error)") // tried again later
                }
            }
            isRunning = false
        }
    }

    private func next(for userId: UUID, except tried: Set<UUID>) -> Entry? {
        entries.first {
            $0.userId == userId && $0.notBefore <= Date() && !inProgress.contains($0.postId) && !tried.contains($0.postId)
        }
    }

    private func forget(_ postId: UUID) {
        entries.removeAll { $0.postId == postId }
        save()
    }
}
