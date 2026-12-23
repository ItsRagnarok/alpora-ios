import Foundation
import Supabase

// MARK: - Expeditions

/// One row of `public.expeditions` (RLS: readable only by signed-in users).
struct Expedition: Codable, Identifiable, Hashable {
    let id: UUID
    let userId: UUID
    var title: String
    var description: String?
    var mountain: String?
    var route: String?
    var county: String?
    var startLocation: String?
    var startDate: Date?
    var startTime: String?
    var difficulty: Difficulty?
    var maxParticipants: Int?
    var recommendedGear: String?
    var status: String?
    var maxAltitude: Int?
    var elevationGain: Int?
    var accommodationType: String?
    var availableCarSeats: Int?
    var minExperienceLevel: String?
    var routeId: UUID?
    var priceLei: Int?
    var isGuideLed: Bool?

    static let columns = "id,user_id,title,description,mountain,route,county,start_location,start_date,start_time,difficulty,max_participants,recommended_gear,status,max_altitude,elevation_gain,accommodation_type,available_car_seats,min_experience_level,route_id,price_lei,is_guide_led"

    var webURL: URL { Config.siteURL.appendingPathComponent("expeditions/\(id.uuidString.lowercased())") }

    /// Paid, guide-led trips cannot be joined in the app while online payment is off.
    var isPaidGuided: Bool { isGuideLed == true && priceLei != nil }

    var statusLabel: String {
        switch status {
        case "active": return "Activă"
        case "full": return "Completă"
        case "finalized": return "Finalizată"
        case "canceled": return "Anulată"
        default: return status ?? ""
        }
    }

    /// Accepts joins only while active/full (full is checked separately by counting).
    var isOpen: Bool { status == "active" || status == "full" }

    /// "08:30" from "08:30:00".
    var timeLabel: String? {
        guard let t = startTime, !t.isEmpty else { return nil }
        return String(t.prefix(5))
    }

    var minExperienceLabel: String? {
        guard let v = minExperienceLevel, !v.isEmpty else { return nil }
        return Difficulty(rawValue: v)?.label ?? v
    }
}

/// One row of `public.expedition_participants` (only the columns we need).
struct ExpeditionParticipantRow: Codable, Hashable {
    let expeditionId: UUID
    let userId: UUID
}

/// Public subset of a profile, shown as organizer / participant.
struct ExpeditionPerson: Codable, Identifiable, Hashable {
    let userId: UUID
    var fullName: String?
    var avatarUrl: String?
    var city: String?
    var guideVerified: Bool?
    var verified: Bool?

    static let columns = "user_id,full_name,avatar_url,city,guide_verified,verified"

    var id: UUID { userId }
    var displayName: String {
        let n = fullName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? "Membru Alpora" : n
    }
    var initials: String {
        let parts = displayName.split(separator: " ").prefix(2)
        return parts.compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}

/// An expedition with what the screens need around it.
struct ExpeditionItem: Identifiable, Hashable {
    var expedition: Expedition
    var organizer: ExpeditionPerson?
    var participants: [ExpeditionPerson]
    var participantCount: Int
    var isJoined: Bool

    var id: UUID { expedition.id }
    var spotsLeft: Int? {
        guard let max = expedition.maxParticipants else { return nil }
        return Swift.max(0, max - participantCount)
    }
    var isFull: Bool { (spotsLeft ?? 1) == 0 || expedition.status == "full" }

    func isOrganizer(_ userId: UUID?) -> Bool { userId != nil && expedition.userId == userId }
}

// MARK: - Guides

/// Public columns of `public.guide_partners` (never commission / Stripe / contact data).
struct GuidePartnerPublic: Codable, Hashable {
    var fullName: String?
    var bio: String?
    var certificationInfo: String?
    var photoUrl: String?
    var regions: [String]?
}

/// One active row of `public.guide_services`, with its guide embedded.
struct GuideService: Codable, Identifiable, Hashable {
    let id: UUID
    var title: String
    var description: String?
    var region: String?
    var durationLabel: String?
    var difficulty: String?
    var priceCents: Int
    var maxParticipants: Int?
    var guidePartners: GuidePartnerPublic?

    static let columns = "id,title,description,region,duration_label,difficulty,price_cents,max_participants,guide_partners(full_name,bio,certification_info,photo_url,regions)"

    var guideName: String {
        let n = guidePartners?.fullName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? "Ghid Alpora" : n
    }
    var webURL: URL { Config.siteURL.appendingPathComponent("ghizi/\(id.uuidString.lowercased())") }
}

// MARK: - Accommodation

/// One active row of `public.accommodation_partners` (public columns only:
/// never `commission_rate_pct` or `stripe_connect_account_id`).
struct StayPartner: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var description: String?
    var locationLabel: String?
    var region: String?
    var county: String?
    var photoUrls: [String]?
    var amenities: [String]?
    var pricePerNightCents: Int
    var capacity: Int?
    var phone: String?
    var email: String?
    var contactNote: String?

    static let listColumns = "id,name,location_label,region,county,photo_urls,amenities,price_per_night_cents,capacity"
    // Host phone/email are not shown in the app (bookings go through Alpora, like the web).
    static let detailColumns = listColumns + ",description"

    var photoURLs: [URL] { (photoUrls ?? []).compactMap(URL.init(string:)) }
    var webURL: URL { Config.siteURL.appendingPathComponent("cazari/\(id.uuidString.lowercased())") }
    var placeLabel: String? {
        let parts = [locationLabel, region, county].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.first
    }
}

// MARK: - Shared helpers

/// Load state for one list.
enum CommunityLoad<Value> {
    case idle
    case loading
    case loaded(Value)
    case failed(String)

    var value: Value? {
        if case .loaded(let v) = self { return v }
        return nil
    }
}

enum CommunityFormat {
    private static let leiFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "ro_RO")
        f.numberStyle = .decimal
        f.maximumFractionDigits = 2
        f.minimumFractionDigits = 0
        return f
    }()

    static func lei(cents: Int) -> String {
        let value = Double(cents) / 100
        return (leiFormatter.string(from: NSNumber(value: value)) ?? String(format: "%.0f", value)) + " lei"
    }

    static func lei(_ amount: Int) -> String {
        (leiFormatter.string(from: NSNumber(value: amount)) ?? "\(amount)") + " lei"
    }

    static func day(_ date: Date?) -> String {
        guard let date else { return "–" }
        return Format.dayFormatter.string(from: date)
    }

    static let shortDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ro_RO")
        f.dateFormat = "d MMM"
        return f
    }()

    static let isoDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func places(_ n: Int) -> String {
        n == 1 ? "1 loc liber" : "\(n) locuri libere"
    }
}

enum CommunityErrorText {
    static func message(_ error: Error, fallback: String) -> String {
        if let pg = error as? PostgrestError, !pg.message.isEmpty {
            if pg.code == "23505" { return "Ești deja înscris la această expediție." }
            if pg.code == "42501" { return "Nu ai permisiunea pentru această acțiune." }
            return pg.message
        }
        if error is URLError {
            return "Nu există conexiune la internet. Verifică semnalul și încearcă din nou."
        }
        return fallback
    }
}
