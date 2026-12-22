import Foundation
import CoreLocation
import Supabase

// MARK: - Emergency contacts

/// One row of `public.emergency_contacts` (RLS: only the owner can read it).
struct EmergencyContact: Codable, Identifiable, Hashable {
    let id: UUID
    var fullName: String
    var phone: String
    var email: String?
    var relationship: String?
    var createdAt: Date?

    static let columns = "id,full_name,phone,email,relationship,created_at"
    /// Same cap as `add_emergency_contact()` on the server.
    static let maxCount = 5

    var initials: String {
        let parts = fullName.split(separator: " ").prefix(2)
        let value = parts.compactMap { $0.first.map(String.init) }.joined().uppercased()
        return value.isEmpty ? "?" : value
    }
}

/// What the add/edit form sends.
struct EmergencyContactInput: Hashable {
    var fullName: String
    var phone: String
    var email: String
    var relationship: String

    var trimmedName: String { fullName.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedPhone: String { phone.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedEmail: String? {
        let v = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }
    var trimmedRelationship: String? {
        let v = relationship.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }
}

// MARK: - Emergency live share (public tracking link)

/// Row returned by `start_emergency_share(_label)`.
struct EmergencyStartResult: Codable, Hashable {
    let id: UUID
    let publicToken: String
}

/// Row returned by `get_my_active_emergency_share()`.
struct EmergencyActiveShare: Codable, Identifiable, Hashable {
    let id: UUID
    var label: String?
    let publicToken: String
    var startedAt: Date
    var lastUpdatedAt: Date?
    var distanceKm: Double?
    var lastElevationM: Double?

    /// Public page anyone can open without an account.
    var trackingURL: URL {
        URL(string: "https://alpora.ro/urgenta/\(publicToken)") ?? Config.siteURL
    }

    /// Same text the web app pre-fills for SMS / WhatsApp.
    var shareMessage: String {
        "Mi-am pornit locația live de urgență pe Alpora. Urmărește-mă aici: \(trackingURL.absoluteString)"
    }
}

/// Row returned by `get_my_emergency_share_track(_id)`.
struct EmergencyTrackPoint: Codable, Hashable {
    let lat: Double
    let lng: Double
    let recordedAt: Date?

    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
}

/// "Online / Offline / Se conectează" indicator, same 90 s threshold as the web app
/// (updates are sent every ~30 s, so 3 missed beats = offline).
enum EmergencyOnlineStatus {
    case online, offline, waiting

    static func from(lastUpdatedAt: Date?, now: Date = Date()) -> EmergencyOnlineStatus {
        guard let last = lastUpdatedAt else { return .waiting }
        return now.timeIntervalSince(last) <= 90 ? .online : .offline
    }
}

// MARK: - Live location with friends

/// Row returned by `get_shared_locations_for_me()`: a friend sharing their location with me.
struct LiveShareFriendLocation: Codable, Identifiable, Hashable {
    let shareId: UUID
    let sharerId: UUID
    var sharerName: String?
    var sharerAvatarUrl: String?
    var label: String?
    var startedAt: Date?
    var lastLat: Double?
    var lastLng: Double?
    var lastUpdatedAt: Date?
    var distanceKm: Double?
    var lastElevationM: Double?

    var id: UUID { shareId }
    var displayName: String {
        let n = sharerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? "Prieten Alpora" : n
    }
    var firstName: String { displayName.split(separator: " ").first.map(String.init) ?? displayName }
    var coordinate: CLLocationCoordinate2D? {
        guard let a = lastLat, let b = lastLng else { return nil }
        return .init(latitude: a, longitude: b)
    }
}

/// Row returned by `get_my_active_share()`: my own active share with friends.
struct LiveShareMine: Codable, Identifiable, Hashable {
    let id: UUID
    var label: String?
    var startedAt: Date?
    var recipientIds: [UUID]?
}

// MARK: - Helpers

enum EmergencyErrorText {
    /// Server errors raised by our SQL functions are already in Romanian; anything
    /// else becomes a clear, generic message.
    static func message(_ error: Error, fallback: String = "A apărut o eroare. Încearcă din nou.") -> String {
        if let pg = error as? PostgrestError, !pg.message.isEmpty {
            if pg.message == "not authenticated" { return "Trebuie să fii autentificat." }
            return pg.message
        }
        if error is URLError {
            return "Nu există conexiune la internet. Verifică semnalul și încearcă din nou."
        }
        return fallback
    }
}

enum EmergencyTimeText {
    /// "sub 1 min", "4 min", "1 h 12 min" — for "ultima actualizare".
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let mins = max(0, Int(now.timeIntervalSince(date) / 60))
        if mins < 1 { return "sub 1 min" }
        if mins < 60 { return "\(mins) min" }
        let h = mins / 60, m = mins % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// "de 14 min" — for "ACTIVĂ de …".
    static func elapsed(since date: Date, now: Date = Date()) -> String {
        let label = ago(date, now: now)
        return label == "sub 1 min" ? "de sub 1 min" : "de \(label)"
    }

    static func km(_ v: Double?) -> String {
        let value = v ?? 0
        return String(format: "%.1f km", value).replacingOccurrences(of: ".", with: ",")
    }
}

enum EmergencyCoordinateText {
    /// "45.598312, 25.462140" — dot decimal, the format Salvamont / 112 / Google Maps accept.
    static func decimal(_ c: CLLocationCoordinate2D) -> String {
        String(format: "%.6f, %.6f", c.latitude, c.longitude)
    }

    /// "45°35'53.9\" N, 25°27'43.7\" E"
    static func dms(_ c: CLLocationCoordinate2D) -> String {
        "\(dmsComponent(c.latitude, positive: "N", negative: "S")), \(dmsComponent(c.longitude, positive: "E", negative: "V"))"
    }

    private static func dmsComponent(_ value: Double, positive: String, negative: String) -> String {
        let hemisphere = value >= 0 ? positive : negative
        let absolute = abs(value)
        var degrees = Int(absolute)
        var minutes = Int((absolute - Double(degrees)) * 60)
        var seconds = (absolute - Double(degrees) - Double(minutes) / 60) * 3600
        if seconds >= 59.95 { seconds = 0; minutes += 1 }
        if minutes >= 60 { minutes = 0; degrees += 1 }
        return String(format: "%d°%02d'%04.1f\" %@", degrees, minutes, seconds, hemisphere)
    }

    /// Full text for copy / share.
    static func shareText(for location: CLLocation) -> String {
        let c = location.coordinate
        var lines = ["Coordonatele mele (Alpora):", decimal(c), dms(c)]
        if location.verticalAccuracy > 0 {
            lines.append("Altitudine: \(Int(location.altitude.rounded())) m")
        }
        if location.horizontalAccuracy >= 0 {
            lines.append("Precizie: ±\(Int(location.horizontalAccuracy.rounded())) m")
        }
        lines.append("https://maps.google.com/?q=\(String(format: "%.6f,%.6f", c.latitude, c.longitude))")
        return lines.joined(separator: "\n")
    }
}
