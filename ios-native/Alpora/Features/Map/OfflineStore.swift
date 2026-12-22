import Foundation
import Observation
import CoreLocation

/// A trail downloaded for offline use: the full Route (geometry included)
/// plus the list of map tiles fetched for it.
struct OfflineRouteRecord: Codable, Identifiable {
    var route: Route
    var savedAt: Date
    var tiles: [MapTileKey]
    var bytes: Int64
    var minZoom: Int
    var maxZoom: Int
    var failedTiles: Int
    var id: UUID { route.id }
    /// Part of the map is missing: opens offline, but without full detail.
    var isIncomplete: Bool { failedTiles > 0 }
}

/// Which tiles a route download needs.
struct OfflineTilePlan {
    let tiles: [MapTileKey]
    let minZoom: Int
    let maxZoom: Int
}

/// Offline trails: route JSON in `Application Support/AlporaOfflineRoutes/<id>.json`
/// and map tiles in `Application Support/AlporaTiles/z/x/y`. Works with no network.
///
/// Call the sync methods from the main thread (SwiftUI actions).
@Observable
final class OfflineStore {
    static let shared = OfflineStore()

    /// Upper bound of tiles per trail (512px tiles ≈ 30–80 KB each).
    static let maxTilesPerRoute = 1500
    static let minZoom = 10
    static let preferredMaxZoom = 15
    /// Browsing tiles (not part of a download) are trimmed above this size.
    static let browseCacheLimitBytes: Int64 = 250 * 1024 * 1024

    private(set) var records: [UUID: OfflineRouteRecord] = [:]
    /// 0...1 for routes being downloaded right now.
    private(set) var progress: [UUID: Double] = [:]
    /// Last download problem per route, in Romanian.
    private(set) var messages: [UUID: String] = [:]

    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    /// Tiles of the downloads in progress: they have no record yet, but must not be deleted.
    @ObservationIgnored private var activePlans: [UUID: [MapTileKey]] = [:]

    static let routesDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let url = base.appendingPathComponent("AlporaOfflineRoutes", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    init() {
        records = Self.readAll()
    }

    // MARK: Queries

    var sortedRecords: [OfflineRouteRecord] {
        records.values.sorted { $0.savedAt > $1.savedAt }
    }

    /// Fully downloaded (an incomplete download still has a `record`).
    func isDownloaded(_ id: UUID) -> Bool { records[id]?.isIncomplete == false }
    func isDownloading(_ id: UUID) -> Bool { progress[id] != nil }
    func record(_ id: UUID) -> OfflineRouteRecord? { records[id] }

    /// The stored route (with geometry) if downloaded.
    func route(_ id: UUID) -> Route? { records[id]?.route }

    static func plan(for route: Route) -> OfflineTilePlan {
        var coords = route.geojson?.allCoordinates ?? []
        if coords.isEmpty, let s = route.startCoordinate { coords = [s] }
        guard let bbox = MapTileBBox(coordinates: coords, paddingDegrees: 0.015) else {
            return OfflineTilePlan(tiles: [], minZoom: minZoom, maxZoom: minZoom)
        }
        var maxZ = preferredMaxZoom
        while maxZ > 12 && MapTileCache.tileCount(bbox, minZoom: minZoom, maxZoom: maxZ) > maxTilesPerRoute {
            maxZ -= 1
        }
        return OfflineTilePlan(tiles: MapTileCache.tiles(bbox, minZoom: minZoom, maxZoom: maxZ),
                               minZoom: minZoom, maxZoom: maxZ)
    }

    // MARK: Download

    /// Starts downloading map tiles + route JSON. `route` must be the full
    /// detail (with `geojson`).
    func startDownload(route: Route) {
        let id = route.id
        guard tasks[id] == nil else { return }
        guard route.geojson != nil else {
            messages[id] = "Traseul nu are geometrie pentru hartă."
            return
        }
        let plan = Self.plan(for: route)
        guard !plan.tiles.isEmpty else {
            messages[id] = "Traseul nu are geometrie pentru hartă."
            return
        }
        messages[id] = nil
        progress[id] = 0
        activePlans[id] = plan.tiles
        tasks[id] = Task { @MainActor [weak self] in
            await self?.runDownload(route: route, plan: plan)
        }
    }

    func cancelDownload(_ id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        activePlans[id] = nil
        progress[id] = nil
    }

    @MainActor
    private func runDownload(route: Route, plan: OfflineTilePlan) async {
        let id = route.id
        let tiles = plan.tiles
        let total = tiles.count
        var done = 0
        var failed = 0
        var next = 0

        await withTaskGroup(of: Bool.self) { group in
            let width = min(6, total)
            while next < width {
                let k = tiles[next]
                next += 1
                group.addTask { await Self.fetchIfNeeded(k) }
            }
            while let ok = await group.next() {
                done += 1
                if !ok { failed += 1 }
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if done % 4 == 0 || done == total {
                    self.progress[id] = Double(done) / Double(max(total, 1))
                }
                if next < total {
                    let k = tiles[next]
                    next += 1
                    group.addTask { await Self.fetchIfNeeded(k) }
                }
            }
        }

        // `cancelDownload` already cleaned up (and a new download may be running).
        if Task.isCancelled { return }
        if failed == total {
            finishDownload(id)
            messages[id] = "Nu am putut descărca harta. Verifică conexiunea la internet și încearcă din nou."
            return
        }

        // Counted on disk, so a tile deleted meanwhile is not reported as downloaded.
        let (bytes, missing) = await Task.detached(priority: .utility) { () -> (Int64, Int) in
            (tiles.reduce(Int64(0)) { $0 + MapTileCache.fileSize($1) },
             tiles.filter { !MapTileCache.exists($0) }.count)
        }.value
        if Task.isCancelled { return }

        let record = OfflineRouteRecord(route: route, savedAt: Date(), tiles: tiles, bytes: bytes,
                                        minZoom: plan.minZoom, maxZoom: plan.maxZoom, failedTiles: missing)
        Self.write(record)
        records[id] = record
        finishDownload(id)
        if missing > 0 {
            messages[id] = "Descărcarea nu e completă: harta poate fi neclară pe alocuri. Apasă „Incomplet · Reia” când ai semnal bun."
        }
    }

    private func finishDownload(_ id: UUID) {
        tasks[id] = nil
        activePlans[id] = nil
        progress[id] = nil
    }

    /// Every tile that must stay on disk: finished and running downloads.
    private var protectedTiles: Set<MapTileKey> {
        Set(records.values.flatMap { $0.tiles }).union(activePlans.values.flatMap { $0 })
    }

    private static func fetchIfNeeded(_ k: MapTileKey) async -> Bool {
        if MapTileCache.exists(k) { return true }
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000) }
            if Task.isCancelled { return false }
            do {
                _ = try await MapTileCache.download(k)
                return true
            } catch {
                // No connection at all: retrying each tile would only make the user wait.
                if RoutesErrorText.isOffline(error) && (error as? URLError)?.code != .networkConnectionLost { return false }
            }
        }
        return false
    }

    /// Keeps the stored copy fresh when the detail is loaded online again.
    func refreshStoredRoute(_ route: Route) {
        guard var rec = records[route.id], route.geojson != nil else { return }
        rec.route = route
        records[route.id] = rec
        Self.write(rec)
    }

    // MARK: Delete / storage

    func delete(_ id: UUID) {
        cancelDownload(id)
        messages[id] = nil
        guard let rec = records.removeValue(forKey: id) else { return }
        try? FileManager.default.removeItem(at: Self.fileURL(id))
        let stillNeeded = protectedTiles
        let toRemove = rec.tiles.filter { !stillNeeded.contains($0) }
        Task.detached(priority: .utility) {
            for k in toRemove { MapTileCache.remove(k) }
        }
    }

    func clearMessage(_ id: UUID) { messages[id] = nil }

    /// Total bytes used by downloads + map cache.
    func storageBytes() async -> (downloads: Int64, total: Int64) {
        let downloads = records.values.reduce(Int64(0)) { $0 + $1.bytes }
        let total = await Task.detached(priority: .utility) { () -> Int64 in
            MapTileCache.directorySize(MapTileCache.rootURL) + MapTileCache.directorySize(OfflineStore.routesDirectory)
        }.value
        return (downloads, total)
    }

    /// Trims browsing tiles, never touching downloaded ones.
    func pruneBrowseCache(maxBytes: Int64 = OfflineStore.browseCacheLimitBytes) async {
        let keep = protectedTiles
        await Task.detached(priority: .background) {
            MapTileCache.prune(maxBytes: maxBytes, keep: keep)
        }.value
    }

    // MARK: Files

    private static func fileURL(_ id: UUID) -> URL {
        routesDirectory.appendingPathComponent("\(id.uuidString.lowercased()).json")
    }

    private static func write(_ record: OfflineRouteRecord) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(record) else { return }
        try? data.write(to: fileURL(record.id), options: .atomic)
    }

    private static func readAll() -> [UUID: OfflineRouteRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let files = try? FileManager.default.contentsOfDirectory(at: routesDirectory, includingPropertiesForKeys: nil) else { return [:] }
        var out: [UUID: OfflineRouteRecord] = [:]
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file), let rec = try? decoder.decode(OfflineRouteRecord.self, from: data) {
                out[rec.id] = rec
            }
        }
        return out
    }
}

enum OfflineFormat {
    static func bytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
}
