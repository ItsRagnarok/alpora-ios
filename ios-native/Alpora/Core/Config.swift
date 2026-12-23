import Foundation

/// Public, client-side configuration. Everything here is already public in
/// the web app's bundle (publishable key, public Mapbox token): no secrets.
enum Config {
    static let supabaseURL = URL(string: "https://cgtobgxhyrxfghqjvezb.supabase.co")!
    static let supabasePublishableKey = "sb_publishable_TPqCW6zGRQ-2P3XJnyKKzg_-z70TRur"
    static let siteURL = URL(string: "https://alpora.ro")!
    /// Custom URL scheme callback, already allowed in Supabase Auth (used by the Android app too).
    static let oauthRedirect = URL(string: "ro.alpora.app://auth-callback")!
    /// Set at build time from the MAPBOX_TOKEN build setting (see project.yml).
    static let mapboxToken = Bundle.main.object(forInfoDictionaryKey: "MapboxToken") as? String ?? ""

    /// Mapbox Outdoors raster tiles (512px), the same map style as alpora.ro.
    static func outdoorsTileURL(z: Int, x: Int, y: Int) -> URL {
        URL(string: "https://api.mapbox.com/styles/v1/mapbox/outdoors-v12/tiles/\(z)/\(x)/\(y)?access_token=\(mapboxToken)")!
    }

    static let salvamontPhone = "+40725826668"
    static let salvamontPhoneDisplay = "0725 826 668"
    static let emergencyPhone = "112"

    /// StoreKit product ids for Alpora Pro (create them in App Store Connect).
    static let proMonthlyProductID = "ro.alpora.pro.monthly"
    static let proYearlyProductID = "ro.alpora.pro.yearly"
}
