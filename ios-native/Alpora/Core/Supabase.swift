import Foundation
import Supabase

/// Decoder for PostgREST rows: snake_case columns map to camelCase properties
/// automatically, so models need no CodingKeys. Dates accept timestamptz with
/// or without fractional seconds, and plain `date` columns (yyyy-MM-dd).
enum AlporaJSON {
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            if let date = parseDate(s) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Dată invalidă: \(s)")
        }
        return d
    }()

    static func parseDate(_ s: String) -> Date? {
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: s) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        if let d = f2.date(from: s) { return d }
        // Postgres sometimes sends "2026-12-14 10:59:48.123+00" style
        let pg = DateFormatter()
        pg.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd HH:mm:ss.SSSSSSXXXXX", "yyyy-MM-dd HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd"] {
            pg.dateFormat = fmt
            if let d = pg.date(from: s) { return d }
        }
        return nil
    }
}

/// The single Supabase client for the whole app.
let supabase = SupabaseClient(
    supabaseURL: Config.supabaseURL,
    supabaseKey: Config.supabasePublishableKey,
    options: SupabaseClientOptions(
        db: .init(decoder: AlporaJSON.decoder),
        auth: .init(redirectToURL: Config.oauthRedirect, flowType: .pkce, emitLocalSessionAsInitialSession: true)
    )
)
