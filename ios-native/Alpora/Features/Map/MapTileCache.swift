import Foundation
import MapKit
import ImageIO
import CoreGraphics

/// One slippy-map tile (standard XYZ scheme, Mapbox serves it as 512px).
struct MapTileKey: Codable, Hashable {
    let z: Int
    let x: Int
    let y: Int
}

/// Lat/lon bounding box.
struct MapTileBBox {
    var minLat: Double
    var minLon: Double
    var maxLat: Double
    var maxLon: Double

    init?(coordinates: [CLLocationCoordinate2D], paddingDegrees: Double) {
        guard let first = coordinates.first else { return nil }
        var a = first.latitude, b = first.longitude, c = first.latitude, d = first.longitude
        for p in coordinates {
            a = min(a, p.latitude); c = max(c, p.latitude)
            b = min(b, p.longitude); d = max(d, p.longitude)
        }
        minLat = a - paddingDegrees
        minLon = b - paddingDegrees
        maxLat = c + paddingDegrees
        maxLon = d + paddingDegrees
    }
}

/// Disk cache for Mapbox Outdoors raster tiles:
/// `Application Support/AlporaTiles/z/x/y`. Thread-safe (FileManager +
/// atomic writes), used from MapKit's background tile-loading queue.
enum MapTileCache {
    static let tilePixelSize = 512

    static let rootURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        var url = base.appendingPathComponent("AlporaTiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // Tiles can always be downloaded again: keep them out of iCloud backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()

    /// Network session for tiles: our own disk cache replaces URLCache.
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()

    static func fileURL(_ k: MapTileKey) -> URL {
        rootURL
            .appendingPathComponent("\(k.z)", isDirectory: true)
            .appendingPathComponent("\(k.x)", isDirectory: true)
            .appendingPathComponent("\(k.y)", isDirectory: false)
    }

    static func exists(_ k: MapTileKey) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(k).path)
    }

    static func cachedData(_ k: MapTileKey) -> Data? {
        let url = fileURL(k)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try? Data(contentsOf: url)
    }

    static func store(_ data: Data, for k: MapTileKey) {
        let url = fileURL(k)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    static func remove(_ k: MapTileKey) {
        try? FileManager.default.removeItem(at: fileURL(k))
    }

    static func fileSize(_ k: MapTileKey) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL(k).path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Downloads one tile and stores it on disk.
    static func download(_ k: MapTileKey) async throws -> Data {
        let url = Config.outdoorsTileURL(z: k.z, x: k.x, y: k.y)
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else {
            throw URLError(.badServerResponse)
        }
        store(data, for: k)
        return data
    }

    // MARK: Tile math

    static func tileXY(latitude: Double, longitude: Double, zoom: Int) -> (x: Int, y: Int) {
        let n = Double(1 << zoom)
        let lat = min(max(latitude, -85.0511), 85.0511)
        let latRad = lat * .pi / 180
        let x = Int(floor((longitude + 180) / 360 * n))
        let y = Int(floor((1 - log(tan(latRad) + 1 / cos(latRad)) / .pi) / 2 * n))
        let maxIndex = (1 << zoom) - 1
        return (min(max(x, 0), maxIndex), min(max(y, 0), maxIndex))
    }

    static func tileCount(_ bbox: MapTileBBox, minZoom: Int, maxZoom: Int) -> Int {
        guard minZoom <= maxZoom else { return 0 }
        var count = 0
        for z in minZoom...maxZoom {
            let nw = tileXY(latitude: bbox.maxLat, longitude: bbox.minLon, zoom: z)
            let se = tileXY(latitude: bbox.minLat, longitude: bbox.maxLon, zoom: z)
            count += (se.x - nw.x + 1) * (se.y - nw.y + 1)
        }
        return count
    }

    static func tiles(_ bbox: MapTileBBox, minZoom: Int, maxZoom: Int) -> [MapTileKey] {
        guard minZoom <= maxZoom else { return [] }
        var out: [MapTileKey] = []
        for z in minZoom...maxZoom {
            let nw = tileXY(latitude: bbox.maxLat, longitude: bbox.minLon, zoom: z)
            let se = tileXY(latitude: bbox.minLat, longitude: bbox.maxLon, zoom: z)
            for x in nw.x...se.x {
                for y in nw.y...se.y {
                    out.append(MapTileKey(z: z, x: x, y: y))
                }
            }
        }
        return out
    }

    // MARK: Offline over-zoom

    /// When a tile is missing (offline, or zoomed past what was downloaded),
    /// crop and scale the nearest cached ancestor tile so the map is never blank.
    static func ancestorTileData(for k: MapTileKey, maxLevelsUp: Int = 6) -> Data? {
        var dz = 1
        while dz <= maxLevelsUp && k.z - dz >= 0 {
            let factor = 1 << dz
            let parent = MapTileKey(z: k.z - dz, x: k.x / factor, y: k.y / factor)
            if let data = cachedData(parent),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                let sub = CGFloat(cg.width) / CGFloat(factor)
                guard sub >= 4 else { return nil }
                let rect = CGRect(x: CGFloat(k.x % factor) * sub,
                                  y: CGFloat(k.y % factor) * sub,
                                  width: sub, height: sub).integral
                guard let cropped = cg.cropping(to: rect) else { return nil }
                return scaledPNG(cropped, side: tilePixelSize)
            }
            dz += 1
        }
        return nil
    }

    /// Whether `ancestorTileData` has something to work with (no decoding).
    static func hasCachedAncestor(of k: MapTileKey, maxLevelsUp: Int = 6) -> Bool {
        (1...maxLevelsUp).contains { dz in
            k.z - dz >= 0 && exists(MapTileKey(z: k.z - dz, x: k.x >> dz, y: k.y >> dz))
        }
    }

    /// Pure CoreGraphics + ImageIO (thread-safe, no UIKit): scale to a tile and encode as PNG.
    private static func scaledPNG(_ image: CGImage, side: Int) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let scaled = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, scaled, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    // MARK: Housekeeping

    static func directorySize(_ url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in e {
            let v = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
        }
        return total
    }

    /// Deletes the oldest browsing tiles until they take less than `maxBytes`.
    /// Tiles in `keep` (offline downloads) are never deleted and don't count.
    static func prune(maxBytes: Int64, keep: Set<MapTileKey>) {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: keys) else { return }
        var candidates: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for case let file as URL in e {
            guard let v = try? file.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            if let key = tileKey(for: file), keep.contains(key) { continue }
            let size = Int64(v.fileSize ?? 0)
            total += size
            candidates.append((file, size, v.contentModificationDate ?? .distantPast))
        }
        guard total > maxBytes else { return }
        candidates.sort { $0.date < $1.date }
        for c in candidates {
            if total <= maxBytes { break }
            try? FileManager.default.removeItem(at: c.url)
            total -= c.size
        }
    }

    private static func tileKey(for file: URL) -> MapTileKey? {
        let comps = file.pathComponents
        guard comps.count >= 3,
              let y = Int(comps[comps.count - 1]),
              let x = Int(comps[comps.count - 2]),
              let z = Int(comps[comps.count - 3]) else { return nil }
        return MapTileKey(z: z, x: x, y: y)
    }
}

/// Mapbox Outdoors raster overlay that replaces Apple's base map. Reads the
/// disk cache first; otherwise downloads, stores and returns the tile; if the
/// network fails it over-zooms a cached ancestor tile.
final class MapCachedTileOverlay: MKTileOverlay {
    static func make() -> MapCachedTileOverlay {
        let overlay = MapCachedTileOverlay(urlTemplate: nil)
        overlay.canReplaceMapContent = true
        overlay.tileSize = CGSize(width: MapTileCache.tilePixelSize, height: MapTileCache.tilePixelSize)
        overlay.minimumZ = 3
        overlay.maximumZ = 19
        return overlay
    }

    override func url(forTilePath path: MKTileOverlayPath) -> URL {
        Config.outdoorsTileURL(z: path.z, x: path.x, y: path.y)
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        let key = MapTileKey(z: path.z, x: path.x, y: path.y)
        if let data = MapTileCache.cachedData(key) {
            result(data, nil)
            return
        }
        let url = Config.outdoorsTileURL(z: key.z, x: key.x, y: key.y)
        let task = MapTileCache.session.dataTask(with: url) { data, response, error in
            if let data, !data.isEmpty, (response as? HTTPURLResponse)?.statusCode == 200 {
                MapTileCache.store(data, for: key)
                result(data, nil)
                return
            }
            if let fallback = MapTileCache.ancestorTileData(for: key) {
                result(fallback, nil)
                return
            }
            result(nil, error ?? URLError(.badServerResponse))
        }
        task.resume()
        // On a barely usable signal don't wait for the 20 s timeout when there is
        // a downloaded tile to scale: cancelling makes the handler return it.
        if MapTileCache.hasCachedAncestor(of: key) {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4) { [weak task] in task?.cancel() }
        }
    }
}
