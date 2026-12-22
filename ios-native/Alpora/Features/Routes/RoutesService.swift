import Foundation
import Observation
import Supabase

// IMPORTANT: `public.routes` has an admin-only SELECT policy, so a plain
// `supabase.from("routes")` read returns ZERO rows for normal users. Every
// read goes through the SECURITY DEFINER RPCs the web app uses
// (`list_published_routes`, `get_route_by_slug`, `list_my_saved_routes`).

/// Extra fields returned by `get_route_by_slug` that are not part of `Route`.
struct RoutesDetailExtras: Decodable, Hashable {
    var savedByMe: Bool?
    var expeditionsCount: Int?
    var postsCount: Int?
}

/// One row of the `route_social_stats(_route_ids)` RPC.
struct RoutesSocialStats: Decodable, Hashable {
    let routeId: UUID
    var checkinCount: Int
    var reportCount: Int
    var latestReportAt: Date?
}

enum RoutesServiceError: LocalizedError {
    case notFound
    var errorDescription: String? { "Traseul nu a fost găsit sau nu mai este publicat." }
}

/// Network access for trails (Supabase RPCs + route_saves / route_checkins).
enum RoutesService {
    /// `list_published_routes` clamps `_limit` to 1000 (migration 20261222130000).
    static let rpcPageLimit = 1000

    private struct ListParams: Encodable {
        var _search: String?
        var _mountain: String?
        var _difficulty: String?
        var _limit: Int
    }

    private struct SlugParams: Encodable { let _slug: String }
    private struct StatsParams: Encodable { let _route_ids: [UUID] }
    private struct LocationRow: Decodable { let kind: String; let name: String; let cnt: Int }

    private struct UserRouteRow: Encodable {
        let routeId: UUID
        let userId: UUID
        enum CodingKeys: String, CodingKey {
            case routeId = "route_id"
            case userId = "user_id"
        }
    }

    /// One page (max 200, ordered by name) of published routes.
    static func fetchList(search: String? = nil, mountain: String? = nil, difficulty: String? = nil) async throws -> [Route] {
        let params = ListParams(_search: search, _mountain: mountain, _difficulty: difficulty, _limit: rpcPageLimit)
        let rows: [Route] = try await supabase
            .rpc("list_published_routes", params: params)
            .execute()
            .value
        return rows
    }

    /// Every published route. The RPC has no offset, so when the first page is
    /// full we also fetch per massif and per difficulty and merge by id.
    static func fetchAllPublished() async throws -> [Route] {
        let first = try await fetchList()
        if first.count < rpcPageLimit { return first }

        var byId: [UUID: Route] = [:]
        for r in first { byId[r.id] = r }

        var mountainNames: [String] = []
        do {
            let rows: [LocationRow] = try await supabase.rpc("list_route_locations").execute().value
            mountainNames = rows.filter { $0.kind == "mountain" }.map(\.name)
        } catch {
            // Without the facets we still have the difficulty partitions.
        }

        let difficulties = Difficulty.allCases.map(\.rawValue)
        try await withThrowingTaskGroup(of: [Route].self) { group in
            for d in difficulties {
                group.addTask { try await RoutesService.fetchList(difficulty: d) }
            }
            for m in mountainNames {
                group.addTask { try await RoutesService.fetchList(mountain: m) }
            }
            for try await batch in group {
                for r in batch { byId[r.id] = r }
            }
        }
        return byId.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Full detail (geometry, elevation profile, texts) by slug.
    static func fetchDetail(slug: String) async throws -> (route: Route, extras: RoutesDetailExtras) {
        let response = try await supabase
            .rpc("get_route_by_slug", params: SlugParams(_slug: slug))
            .execute()
        let routes = try AlporaJSON.decoder.decode([Route].self, from: response.data)
        guard let route = routes.first else { throw RoutesServiceError.notFound }
        let extras = (try? AlporaJSON.decoder.decode([RoutesDetailExtras].self, from: response.data))?.first
        return (route, extras ?? RoutesDetailExtras())
    }

    /// A published route by id, for other modules (e.g. an expedition's
    /// `route_id`). There is no RPC by id and `routes` can't be read directly,
    /// so this uses the cached catalogue (loading it if needed) or a download.
    /// Push `RouteDetailView(route:)` with the result for the full detail.
    @MainActor
    static func route(id: UUID) async -> Route? {
        let catalog = RoutesCatalog.shared
        if let r = catalog.route(id: id) { return r }
        if let r = OfflineStore.shared.route(id) { return r }
        await catalog.load(force: true)
        return catalog.route(id: id)
    }

    /// Check-in and condition-report counts (public, no personal data).
    static func socialStats(routeIds: [UUID]) async throws -> [UUID: RoutesSocialStats] {
        guard !routeIds.isEmpty else { return [:] }
        let rows: [RoutesSocialStats] = try await supabase
            .rpc("route_social_stats", params: StatsParams(_route_ids: routeIds))
            .execute()
            .value
        var out: [UUID: RoutesSocialStats] = [:]
        for r in rows { out[r.routeId] = r }
        return out
    }

    /// The signed-in user's saved routes (most recently saved first).
    static func savedRoutes() async throws -> [Route] {
        let rows: [Route] = try await supabase.rpc("list_my_saved_routes").execute().value
        return rows
    }

    /// Saves / unsaves a route for the user (route_saves insert / delete).
    static func setSaved(_ saved: Bool, routeId: UUID, userId: UUID) async throws {
        if saved {
            do {
                try await supabase
                    .from("route_saves")
                    .insert(UserRouteRow(routeId: routeId, userId: userId))
                    .execute()
            } catch let error as PostgrestError where error.code == "23505" {
                // Already saved: nothing to do.
            }
        } else {
            try await supabase
                .from("route_saves")
                .delete(returning: .minimal)
                .eq("route_id", value: routeId)
                .eq("user_id", value: userId)
                .execute()
        }
    }

    /// "Am fost aici" check-in, exactly like the web (`route_checkins` insert;
    /// the DB trigger awards the points). Returns false if it already existed.
    @discardableResult
    static func checkIn(routeId: UUID, userId: UUID) async throws -> Bool {
        do {
            try await supabase
                .from("route_checkins")
                .insert(UserRouteRow(routeId: routeId, userId: userId))
                .execute()
            return true
        } catch let error as PostgrestError where error.code == "23505" {
            return false
        }
    }

    /// Whether the user already checked in on this route.
    static func hasCheckedIn(routeId: UUID, userId: UUID) async -> Bool {
        struct Row: Decodable { let routeId: UUID }
        do {
            let rows: [Row] = try await supabase
                .from("route_checkins")
                .select("route_id")
                .eq("route_id", value: routeId)
                .eq("user_id", value: userId)
                .limit(1)
                .execute()
                .value
            return !rows.isEmpty
        } catch {
            return false
        }
    }
}

/// Romanian, user-facing error messages.
enum RoutesErrorText {
    static func message(for error: Error) -> String {
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return "Nu ai conexiune la internet."
            case .timedOut:
                return "Serverul răspunde greu. Încearcă din nou."
            default:
                break
            }
        }
        if let e = error as? RoutesServiceError { return e.errorDescription ?? "Eroare." }
        return "Nu am putut încărca datele. Încearcă din nou."
    }

    /// The view went away; not a real failure.
    static func isCancelled(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    static func isOffline(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .cannotFindHost, .cannotConnectToHost, .timedOut].contains(e.code)
    }
}

/// Shared in-memory (and on-disk cached) list of every published route, used
/// by the Trasee list and the Hartă tab. The disk cache lets the list open
/// instantly and without internet.
@Observable
final class RoutesCatalog {
    static let shared = RoutesCatalog()

    private(set) var routes: [Route] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var lastLoaded: Date?

    /// The load in progress. Not tied to a view: leaving the screen that
    /// started it must not cancel it for the others.
    @ObservationIgnored private var inFlight: Task<Void, Never>?

    init() {
        routes = Self.readCache()
    }

    /// Distinct massifs (by name) that have published routes.
    var massifs: [String] {
        let names = Set(routes.compactMap { $0.mountainGroup }.filter { !$0.isEmpty })
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    @MainActor
    func load(force: Bool = false) async {
        if !force, let last = lastLoaded, Date().timeIntervalSince(last) < 600, !routes.isEmpty { return }
        if let inFlight {
            await inFlight.value
            return
        }
        let task = Task { @MainActor in
            await fetch()
            inFlight = nil
        }
        inFlight = task
        await task.value
    }

    @MainActor
    private func fetch() async {
        isLoading = true
        errorMessage = nil
        do {
            let fresh = try await RoutesService.fetchAllPublished()
            routes = fresh
            lastLoaded = Date()
            Self.writeCache(fresh)
        } catch {
            errorMessage = RoutesErrorText.message(for: error)
        }
        isLoading = false
    }

    func route(id: UUID) -> Route? { routes.first { $0.id == id } }

    // MARK: Disk cache (Caches/AlporaRoutesCatalog.json)

    private static var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AlporaRoutesCatalog.json")
    }

    private static func readCache() -> [Route] {
        guard let url = cacheURL, let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Route].self, from: data)) ?? []
    }

    private static func writeCache(_ routes: [Route]) {
        guard let url = cacheURL, let data = try? JSONEncoder().encode(routes) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
