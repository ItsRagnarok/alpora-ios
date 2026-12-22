import Foundation
import SwiftUI
import UIKit
import Supabase

/// Recomandare pe un traseu dintr-un masiv (doar Pro).
struct ConditionsTrailStatus: Decodable, Hashable {
    /// "ok" sau "warn".
    let status: String
    let text: String
    var isWarning: Bool { status == "warn" }
}

/// Condițiile pe un masiv. Câmpurile meteo vin pentru toată lumea
/// (`get_mountain_conditions_public`, fără cont); riscul de avalanșă,
/// rezumatele, prognoza de mâine și recomandările vin doar din
/// `get_mountain_conditions`, care cere Alpora Pro.
struct ConditionsMassif: Decodable, Identifiable, Hashable {
    let mountainGroup: String
    let elevationRange: String?
    let tempC: Double?
    let windKmh: Double?
    let snowfall24hCm: Double?
    let forecastToday: String?
    let forecastTodayNote: String?
    let weatherUpdatedAt: Date?

    // Doar Pro
    let riskLevel: Int?
    let snowSummary: String?
    let windSummary: String?
    let forecastTomorrow: String?
    let forecastTomorrowNote: String?
    let recommendation: String?
    let trailStatuses: [ConditionsTrailStatus]
    let sourceLine: String?
    let bulletinAt: Date?

    var id: String { mountainGroup }
    /// True dacă rândul vine din RPC-ul Pro (are risc de avalanșă).
    var hasProData: Bool { riskLevel != nil }
    /// Numele scurt, fără „Munții ”.
    var shortName: String {
        mountainGroup.hasPrefix("Munții ") ? String(mountainGroup.dropFirst("Munții ".count)) : mountainGroup
    }
    /// Cea mai recentă oră de actualizare cunoscută.
    var updatedAt: Date? { weatherUpdatedAt ?? bulletinAt }

    // Cheile JSON sunt explicite: `snowfall_24h_cm` nu se convertește sigur cu
    // .convertFromSnakeCase („24h” → „24H”), așa că decodăm cu un decoder simplu.
    private enum CodingKeys: String, CodingKey {
        case mountainGroup = "mountain_group"
        case elevationRange = "elevation_range"
        case tempC = "temp_c"
        case windKmh = "wind_kmh"
        case snowfall24hCm = "snowfall_24h_cm"
        case forecastToday = "forecast_today"
        case forecastTodayNote = "forecast_today_note"
        case weatherUpdatedAt = "weather_updated_at"
        case riskLevel = "risk_level"
        case snowSummary = "snow_summary"
        case windSummary = "wind_summary"
        case forecastTomorrow = "forecast_tomorrow"
        case forecastTomorrowNote = "forecast_tomorrow_note"
        case recommendation
        case trailStatuses = "trail_statuses"
        case sourceLine = "source_line"
        case bulletinAt = "bulletin_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mountainGroup = try c.decode(String.self, forKey: .mountainGroup)
        elevationRange = try? c.decodeIfPresent(String.self, forKey: .elevationRange)
        tempC = Self.number(c, .tempC)
        windKmh = Self.number(c, .windKmh)
        snowfall24hCm = Self.number(c, .snowfall24hCm)
        forecastToday = try? c.decodeIfPresent(String.self, forKey: .forecastToday)
        forecastTodayNote = try? c.decodeIfPresent(String.self, forKey: .forecastTodayNote)
        weatherUpdatedAt = Self.date(c, .weatherUpdatedAt)
        riskLevel = Self.number(c, .riskLevel).map { Int($0.rounded()) }
        snowSummary = try? c.decodeIfPresent(String.self, forKey: .snowSummary)
        windSummary = try? c.decodeIfPresent(String.self, forKey: .windSummary)
        forecastTomorrow = try? c.decodeIfPresent(String.self, forKey: .forecastTomorrow)
        forecastTomorrowNote = try? c.decodeIfPresent(String.self, forKey: .forecastTomorrowNote)
        recommendation = try? c.decodeIfPresent(String.self, forKey: .recommendation)
        trailStatuses = (try? c.decodeIfPresent([ConditionsTrailStatus].self, forKey: .trailStatuses)) ?? []
        sourceLine = try? c.decodeIfPresent(String.self, forKey: .sourceLine)
        bulletinAt = Self.date(c, .bulletinAt)
    }

    /// Postgres `numeric` poate ajunge ca număr sau ca text.
    private static func number(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return v }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Double(s) }
        return nil
    }

    private static func date(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Date? {
        guard let s = try? c.decodeIfPresent(String.self, forKey: key) else { return nil }
        return AlporaJSON.parseDate(s)
    }
}

/// Ce afișăm în locul riscului de avalanșă.
enum ConditionsRiskAccess {
    /// Contul nu are Pro: lacăt și buton spre paywall.
    case locked
    case loading
    /// Contul are Pro, dar datele nu s-au încărcat: mesaj și reîncercare, niciodată lacăt.
    case failed
    case available
}

/// Nivelurile de risc de avalanșă (estimare Alpora, 1–4, ca pe web).
enum ConditionsRisk {
    static let maxLevel = 4

    static func label(_ level: Int) -> String {
        switch level {
        case ...1: return "Risc redus"
        case 2: return "Risc moderat"
        case 3: return "Risc ridicat"
        default: return "Risc foarte ridicat"
        }
    }

    static func color(_ level: Int) -> Color {
        switch level {
        case ...1: return Brand.success
        case 2: return Brand.warning
        case 3: return Color(UIColor(hex: 0xEA580C))
        default: return Brand.danger
        }
    }

    /// Culoarea textului pe fundalul plin al nivelului (galbenul cere text închis).
    static func foreground(_ level: Int) -> Color {
        level == 2 ? Color(UIColor(hex: 0x3B2A05)) : .white
    }
}

enum ConditionsFormat {
    /// Rotunjire ca `Math.round` din web (−2,5 → −2).
    private static func round(_ v: Double) -> Int { Int((v + 0.5).rounded(.down)) }

    static func temp(_ v: Double?) -> String {
        guard let v else { return "–" }
        return "\(round(v))°C"
    }

    static func wind(_ v: Double?) -> String {
        guard let v else { return "–" }
        return "\(round(v)) km/h"
    }

    static func snow(_ v: Double?) -> String {
        guard let v else { return "–" }
        if v < 0.5 { return "0 cm" }
        return "\(round(v)) cm"
    }

    /// „acum 12 min”, „acum 3 h”, „acum 2 zile” (ca pe alpora.ro).
    static func relative(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "–" }
        let diff = max(0, now.timeIntervalSince(date))
        if diff < 3600 { return "acum \(max(1, Int(diff / 60))) min" }
        if diff < 86400 { return "acum \(Int(diff / 3600)) h" }
        return "acum \(Int(diff / 86400)) zile"
    }
}

enum ConditionsService {
    private static let decoder = JSONDecoder()

    /// Condițiile pentru toată lumea (fără cont): vreme, fără risc de avalanșă.
    static func loadPublic() async throws -> [ConditionsMassif] {
        let response = try await supabase.rpc("get_mountain_conditions_public").execute()
        return try decoder.decode([ConditionsMassif].self, from: response.data)
    }

    /// Condițiile complete. RPC-ul cere cont și Alpora Pro (altfel aruncă eroare).
    static func loadPro() async throws -> [ConditionsMassif] {
        let response = try await supabase.rpc("get_mountain_conditions").execute()
        return try decoder.decode([ConditionsMassif].self, from: response.data)
    }

    /// Serverul spune că acest cont nu are Alpora Pro (orice altă eroare e trecătoare).
    static func isProRequired(_ error: Error) -> Bool {
        (error as? PostgrestError)?.message.hasPrefix("Disponibil doar pentru abonații Alpora Pro") == true
    }

    /// Cerere întreruptă de o reîncărcare; URLSession o raportează ca URLError.
    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
    }
}
