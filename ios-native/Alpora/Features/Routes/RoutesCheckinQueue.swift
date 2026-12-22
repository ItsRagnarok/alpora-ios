import Foundation
import Network
import Observation
import Supabase
import UIKit

/// "Am fost aici" check-ins that could not be sent yet (no signal, expired
/// session, no account). Kept in UserDefaults and retried at launch, when the
/// app comes to the foreground, when the connection returns and after sign-in.
@MainActor
@Observable
final class RoutesCheckinQueue {
    static let shared = RoutesCheckinQueue()

    enum Outcome: Equatable {
        case done(isNew: Bool)
        /// Kept on the phone; sent automatically later.
        case queued
        /// The route no longer exists: retrying can't help.
        case failed
    }

    struct Entry: Codable, Hashable {
        let routeId: UUID
        /// nil = recorded without an account; attached to the next signed-in user.
        let userId: UUID?
    }

    private(set) var entries: [Entry] = []

    @ObservationIgnored private let defaultsKey = "alpora.pendingCheckins"
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var isFlushing = false
    @ObservationIgnored private var inFlight: Set<Entry> = []
    @ObservationIgnored private var sentNow: Set<Entry> = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        }
    }

    /// Starts the automatic retries. Safe to call more than once.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        Task {
            // Emits the stored session at launch, then every sign-in / token refresh.
            for await (_, session) in supabase.auth.authStateChanges where session != nil {
                await flush()
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { _ in
            Task { @MainActor in await RoutesCheckinQueue.shared.flush() }
        }
        pathMonitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in await RoutesCheckinQueue.shared.flush() }
        }
        pathMonitor.start(queue: DispatchQueue(label: "ro.alpora.checkins.path"))
    }

    func isPending(routeId: UUID, userId: UUID?) -> Bool {
        entries.contains { $0.routeId == routeId && ($0.userId == nil || $0.userId == userId) }
    }

    /// Remembers a hike finished without an account.
    func addWithoutAccount(routeId: UUID) {
        guard !entries.contains(where: { $0.routeId == routeId }) else { return }
        entries.append(Entry(routeId: routeId, userId: nil))
        persist()
    }

    /// Saves the check-in on the phone first, then tries to send it.
    func submit(routeId: UUID, userId: UUID) async -> Outcome {
        let entry = Entry(routeId: routeId, userId: userId)
        entries.removeAll { $0.routeId == routeId && $0.userId == nil }
        if !entries.contains(entry) { entries.append(entry) }
        persist()
        let outcome = await send(entry, userId: userId)
        // The automatic retry may have sent it a moment earlier.
        let wasSentNow = sentNow.remove(entry) != nil
        if outcome == .done(isNew: false), wasSentNow { return .done(isNew: true) }
        return outcome
    }

    func flush() async {
        guard !isFlushing, !entries.isEmpty, let uid = supabase.auth.currentUser?.id else { return }
        isFlushing = true
        defer { isFlushing = false }
        if entries.contains(where: { $0.userId == nil }) {
            var attached: [Entry] = []
            for e in entries {
                let entry = Entry(routeId: e.routeId, userId: e.userId ?? uid)
                if !attached.contains(entry) { attached.append(entry) }
            }
            entries = attached
            persist()
        }
        for entry in entries where entry.userId == uid && !inFlight.contains(entry) {
            _ = await send(entry, userId: uid)
        }
    }

    private func send(_ entry: Entry, userId: UUID) async -> Outcome {
        inFlight.insert(entry)
        defer { inFlight.remove(entry) }
        do {
            let isNew = try await RoutesService.checkIn(routeId: entry.routeId, userId: userId)
            if isNew { sentNow.insert(entry) }
            remove(entry)
            return .done(isNew: isNew)
        } catch let error as PostgrestError where error.code == "23503" {
            remove(entry)
            return .failed
        } catch {
            // Offline, or a session that could not be refreshed yet: keep it.
            return .queued
        }
    }

    private func remove(_ entry: Entry) {
        entries.removeAll { $0 == entry }
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: defaultsKey)
    }
}
