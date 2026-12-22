import SwiftUI

/// Icon + value, used in cards.
struct RoutesStatLabel: View {
    let systemImage: String
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption)
                .foregroundStyle(Brand.primary)
            Text(text)
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
        }
        .lineLimit(1)
    }
}

/// Full-width trail card for the Trasee list.
struct RoutesCard: View {
    let route: Route
    var distanceText: String? = nil
    var isDownloaded: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(height: 150)
                .frame(maxWidth: .infinity)
                .overlay { RoutesCoverImage(urlString: route.coverImageUrl, width: 960) }
                .clipped()
                .overlay(alignment: .topLeading) {
                    if let d = route.difficulty {
                        Text(d.label)
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(d.color, in: Capsule())
                            .foregroundStyle(.white)
                            .padding(10)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isDownloaded {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.white, Brand.success)
                            .padding(10)
                            .accessibilityLabel("Descărcat pentru offline")
                    }
                }

            VStack(alignment: .leading, spacing: 6) {
                Text(route.name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 4) {
                    Image(systemName: "mountain.2")
                    Text(locationText)
                        .lineLimit(1)
                    if let distanceText {
                        Text("·")
                        Text(distanceText).lineLimit(1)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)

                HStack(spacing: 14) {
                    RoutesStatLabel(systemImage: "arrow.left.and.right", text: Format.km(route.distanceKm))
                    RoutesStatLabel(systemImage: "clock", text: Format.duration(minutes: route.durationMinutes))
                    RoutesStatLabel(systemImage: "arrow.up.right", text: route.elevationGainM.map { "+\($0) m" } ?? "–")
                }
                .foregroundStyle(.primary)
            }
            .padding(12)
        }
        .background(Brand.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var locationText: String {
        let massif = Massifs.displayName(route.mountainGroup)
        if let county = route.county, !county.isEmpty { return "\(massif), \(county)" }
        return massif
    }
}

/// Compact card for the "Descărcate pentru offline" strip.
struct RoutesOfflineMiniCard: View {
    let record: OfflineRouteRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .frame(width: 170, height: 90)
                .overlay { RoutesCoverImage(urlString: record.route.coverImageUrl, width: 500) }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    Image(systemName: record.isIncomplete ? "exclamationmark.circle.fill" : "arrow.down.circle.fill")
                        .foregroundStyle(.white, record.isIncomplete ? Brand.warning : Brand.success)
                        .padding(6)
                        .accessibilityLabel(record.isIncomplete ? "Descărcare incompletă" : "Descărcat")
                }
            Text(record.route.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
            Text("\(Format.km(record.route.distanceKm)) · \(OfflineFormat.bytes(record.bytes))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(width: 170, alignment: .leading)
    }
}
