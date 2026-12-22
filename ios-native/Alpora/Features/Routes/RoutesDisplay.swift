import SwiftUI
import CoreLocation

/// Display helpers for trails, ported from `src/lib/routes-display.ts` and
/// `src/lib/wikimedia-thumb.ts`. Only real fields are used; nothing invented.
enum RoutesDisplay {
    static func routeTypeLabel(_ raw: String?) -> String? {
        switch raw {
        case nil: return nil
        case "circuit": return "Circuit"
        case "out_and_back": return "Dus-întors"
        case "point_to_point": return "Punct la punct"
        default: return raw
        }
    }

    // MARK: Trail marking (OSM osmc:symbol -> "bandă roșu")

    private static let markColors: [String: String] = [
        "red": "roșu", "blue": "albastru", "yellow": "galben",
        "green": "verde", "black": "negru", "white": "alb",
    ]
    private static let markShapes: [String: String] = [
        "stripe": "bandă", "bar": "bandă", "cross": "cruce", "dot": "punct",
        "circle": "cerc", "triangle": "triunghi", "rectangle": "dreptunghi",
        "diamond": "romb", "x": "cruce", "l": "bandă",
    ]

    /// "yellow:white:yellow_stripe" -> "bandă galben"; anything else is returned as is.
    static func humanizeMarking(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        guard raw.contains(":") else { return raw }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let fg = parts.count > 2 && !parts[2].isEmpty ? parts[2] : (parts.count > 1 ? parts[1] : "")
        if let underscore = fg.firstIndex(of: "_") {
            let colorKey = String(fg[..<underscore])
            let shapeKey = String(fg[fg.index(after: underscore)...])
            if !colorKey.isEmpty, !shapeKey.isEmpty, colorKey.allSatisfy({ $0.isLetter }) {
                let color = markColors[colorKey] ?? colorKey
                let shape = markShapes[shapeKey] ?? shapeKey.replacingOccurrences(of: "_", with: " ")
                return "\(shape) \(color)"
            }
        }
        if let c = markColors[parts[0]] { return "marcaj \(c)" }
        return raw
    }

    /// Colour of the marking symbol (for a small dot), if recognisable.
    static func markingColor(_ raw: String?) -> Color? {
        guard let raw, raw.contains(":") else { return nil }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let fg = parts.count > 2 && !parts[2].isEmpty ? parts[2] : (parts.count > 1 ? parts[1] : "")
        let key = fg.split(separator: "_").first.map(String.init) ?? ""
        switch key {
        case "red": return Color(UIColor(hex: 0xDC2626))
        case "blue": return Color(UIColor(hex: 0x2563EB))
        case "yellow": return Color(UIColor(hex: 0xCA8A04))
        case "green": return Color(UIColor(hex: 0x16A34A))
        case "black": return Color(UIColor(hex: 0x3F3F46))
        case "white": return Color(UIColor(hex: 0xA1A1AA))
        default: return nil
        }
    }

    // MARK: Wikimedia thumbnails

    private static let thumbWidths = [120, 250, 500, 960, 1280, 1920]

    /// Wikimedia Commons covers are 1920px originals; ask Commons for a
    /// thumbnail sized for where the image is shown. Other URLs are unchanged.
    static func thumbURL(_ raw: String?, width: Int) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        let snapped = thumbWidths.first { $0 >= width } ?? 1920
        let prefix = "https://upload.wikimedia.org/wikipedia/commons/"
        guard raw.hasPrefix(prefix) else { return URL(string: raw) }
        let rest = String(raw.dropFirst(prefix.count))
        let parts = rest.split(separator: "/").map(String.init)
        if parts.first == "thumb", parts.count >= 5 {
            // thumb/a/ab/File.jpg/960px-File.jpg
            let last = parts[parts.count - 1]
            if let dash = last.range(of: "px-") {
                let file = String(last[dash.upperBound...])
                let base = parts.dropLast().joined(separator: "/")
                return URL(string: "\(prefix)\(base)/\(snapped)px-\(file)")
            }
            return URL(string: raw)
        }
        if parts.count == 3 {
            let file = parts[2]
            return URL(string: "\(prefix)thumb/\(parts[0])/\(parts[1])/\(file)/\(snapped)px-\(file)")
        }
        return URL(string: raw)
    }

    // MARK: Fallback texts (same rules as the web)

    /// General gear checklist keyed to the route's real altitude / season.
    static func gearFallback(_ r: Route) -> [String] {
        var items = [
            "Bocanci de drumeție cu talpă aderentă",
            "Jachetă impermeabilă / de vânt",
            "Apă (min. 1,5–2 L) și hrană energetică",
            "Telefon încărcat + baterie externă",
        ]
        let gain = r.elevationGainM ?? 0
        let maxAlt = r.maxElevationM ?? 0
        if gain >= 1000 { items.append("Bețe de trekking") }
        if maxAlt >= 1800 { items.append("Strat termic (fleece) — la altitudine vremea se schimbă rapid") }
        if maxAlt >= 2200 { items.append("Căciulă și mănuși subțiri, chiar și vara") }
        let winter = r.isWinterRoute == true || (r.recommendedSeasons ?? []).contains("iarnă")
        if winter { items.append("Colțari/rachete și echipament de iarnă, în funcție de condiții") }
        return items
    }

    static func safetyFallback(_ r: Route) -> String {
        var bits = ["Verifică prognoza montană înainte de plecare și anunță pe cineva traseul + ora estimată de întoarcere."]
        if (r.maxElevationM ?? 0) >= 2000 {
            bits.append("La altitudine și pe creastă, întoarce-te la primele semne de vreme rea (ceață densă, furtună, descărcări electrice).")
        }
        bits.append("Pornește devreme ca să cobori înainte de lăsarea întunericului.")
        return bits.joined(separator: " ")
    }

    /// Factual description built only from real fields.
    static func factualDescription(_ r: Route) -> String {
        var sentences: [String] = []
        var s1 = "Traseu de drumeție"
        let place = [r.mountainGroup, r.county].compactMap { $0 }.filter { !$0.isEmpty }
        if !place.isEmpty { s1 += ", în " + place.joined(separator: ", județul ") }
        sentences.append(s1 + ".")
        var facts: [String] = []
        if let d = r.distanceKm, d > 0 { facts.append("lungime \(Format.km(d))") }
        if let m = r.durationMinutes, m > 0 { facts.append("durată estimată \(Format.duration(minutes: m))") }
        if let g = r.elevationGainM { facts.append("diferență de nivel +\(g) m") }
        if let a = r.maxElevationM { facts.append("altitudine maximă \(a) m") }
        if !facts.isEmpty {
            let joined = facts.joined(separator: ", ")
            let capitalized: String = joined.prefix(1).uppercased() + String(joined.dropFirst())
            sentences.append(capitalized + ".")
        }
        var extra: [String] = []
        if let mark = humanizeMarking(r.trailMarking) { extra.append("Marcaj: \(mark)") }
        if let t = routeTypeLabel(r.routeType) { extra.append("tip traseu: \(t.lowercased())") }
        if !extra.isEmpty { sentences.append(extra.joined(separator: ", ") + ".") }
        return sentences.joined(separator: " ")
    }

    static func seasonsText(_ r: Route) -> String? {
        guard let s = r.recommendedSeasons, !s.isEmpty else { return nil }
        return s.joined(separator: ", ")
    }

    /// "1,2 km" / "230 m" distance from the user, for cards.
    static func distanceFromUser(_ r: Route, location: CLLocation?) -> String? {
        guard let location, let c = r.startCoordinate else { return nil }
        let meters = location.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
        if meters < 1000 { return "la \(Int(meters.rounded())) m" }
        return "la " + Format.km(meters / 1000)
    }

    /// Diacritic- and case-insensitive search key.
    static func searchKey(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "ro_RO"))
    }
}

/// Small coloured difficulty capsule.
struct RoutesDifficultyBadge: View {
    let difficulty: Difficulty?
    var body: some View {
        if let difficulty {
            Text(difficulty.label)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(difficulty.color.opacity(0.15), in: Capsule())
                .foregroundStyle(difficulty == .expert ? Color.primary : difficulty.color)
        }
    }
}

/// Placeholder shown while a cover loads, or when a route has none.
struct RoutesCoverPlaceholder: View {
    var body: some View {
        ZStack {
            Brand.gradient
            Image(systemName: "mountain.2.fill")
                .font(.system(size: 34))
                .foregroundStyle(.white.opacity(0.7))
        }
    }
}

/// Route cover from a remote URL with a branded placeholder.
struct RoutesCoverImage: View {
    let urlString: String?
    var width: Int = 500

    var body: some View {
        if let url = RoutesDisplay.thumbURL(urlString, width: width) {
            AsyncImage(url: url, transaction: Transaction(animation: .easeInOut(duration: 0.2))) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    RoutesCoverPlaceholder()
                }
            }
        } else {
            RoutesCoverPlaceholder()
        }
    }
}
