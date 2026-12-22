import Foundation
import CoreLocation

/// One row of `public.routes` (published trails). Properties are camelCase,
/// decoded from snake_case columns by `AlporaJSON.decoder`.
struct Route: Codable, Identifiable, Hashable {
    let id: UUID
    let slug: String
    let name: String
    var shortDescription: String?
    var description: String?
    var county: String?
    var mountainGroup: String?
    var region: String?
    var difficulty: Difficulty?
    var routeType: String?
    var distanceKm: Double?
    var durationMinutes: Int?
    var elevationGainM: Int?
    var elevationLossM: Int?
    var minElevationM: Int?
    var maxElevationM: Int?
    var startLat: Double?
    var startLng: Double?
    var endLat: Double?
    var endLng: Double?
    var centerLat: Double?
    var centerLng: Double?
    var trailMarking: String?
    var recommendedSeasons: [String]?
    var isWinterRoute: Bool?
    var familyFriendly: Bool?
    var coverImageUrl: String?
    var coverAttribution: String?
    var accessInfo: String?
    var recommendations: String?
    var gearNotes: String?
    var warnings: String?
    /// GeoJSON Feature (LineString or MultiLineString). Only selected on detail screens.
    var geojson: GeoJSONFeature?
    /// [[distance_m, elevation_m], ...]
    var elevationProfile: [[Double]]?

    static func == (a: Route, b: Route) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// Columns for list screens (light, no geometry).
    static let listColumns = "id,slug,name,short_description,county,mountain_group,region,difficulty,route_type,distance_km,duration_minutes,elevation_gain_m,max_elevation_m,start_lat,start_lng,center_lat,center_lng,trail_marking,is_winter_route,family_friendly,cover_image_url"
    /// Every column a detail screen needs, geometry included.
    static let detailColumns = listColumns + ",description,elevation_loss_m,min_elevation_m,end_lat,end_lng,recommended_seasons,cover_attribution,access_info,recommendations,gear_notes,warnings,geojson,elevation_profile"

    var startCoordinate: CLLocationCoordinate2D? {
        if let a = startLat, let b = startLng { return .init(latitude: a, longitude: b) }
        if let a = centerLat, let b = centerLng { return .init(latitude: a, longitude: b) }
        return nil
    }
    var coverURL: URL? { coverImageUrl.flatMap(URL.init(string:)) }
    var webURL: URL { Config.siteURL.appendingPathComponent("trasee/\(slug)") }
}

/// Minimal GeoJSON Feature decoder for trail geometry.
struct GeoJSONFeature: Codable, Hashable {
    struct Geometry: Codable, Hashable {
        let type: String
        let coordinates: AnyCoordinates
    }
    let type: String?
    let geometry: Geometry?

    /// All line segments as coordinate arrays (LineString -> 1 segment).
    var segments: [[CLLocationCoordinate2D]] {
        guard let g = geometry else { return [] }
        switch g.coordinates {
        case .line(let pts): return [pts.compactMap(Self.coord)]
        case .multiLine(let lines): return lines.map { $0.compactMap(Self.coord) }
        case .point: return []
        }
    }
    var allCoordinates: [CLLocationCoordinate2D] { segments.flatMap { $0 } }

    private static func coord(_ p: [Double]) -> CLLocationCoordinate2D? {
        guard p.count >= 2 else { return nil }
        return CLLocationCoordinate2D(latitude: p[1], longitude: p[0])
    }
}

enum AnyCoordinates: Codable, Hashable {
    case point([Double])
    case line([[Double]])
    case multiLine([[[Double]]])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode([[[Double]]].self) { self = .multiLine(v); return }
        if let v = try? c.decode([[Double]].self) { self = .line(v); return }
        self = .point(try c.decode([Double].self))
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .point(let v): try c.encode(v)
        case .line(let v): try c.encode(v)
        case .multiLine(let v): try c.encode(v)
        }
    }
}

/// Romanian massifs in the order the web app shows them.
enum Massifs {
    static func displayName(_ group: String?) -> String {
        guard let g = group, !g.isEmpty else { return "Altele" }
        return g
    }
}
