import SwiftUI
import Charts

struct RoutesElevationPoint: Identifiable {
    let id: Int
    let km: Double
    let elevation: Double
}

/// Distance-vs-altitude chart (Swift Charts) from `elevation_profile`
/// ([[distance_m, elevation_m], ...]). Drag on it to read a point.
/// Renders nothing when there is no data — never fabricates it.
struct RoutesElevationChart: View {
    let profile: [[Double]]
    @State private var selectedKm: Double?

    private var points: [RoutesElevationPoint] {
        var out: [RoutesElevationPoint] = []
        for (i, p) in profile.enumerated() where p.count >= 2 && p[0].isFinite && p[1].isFinite {
            out.append(RoutesElevationPoint(id: i, km: p[0] / 1000, elevation: p[1]))
        }
        return out
    }

    var body: some View {
        let pts = points
        if pts.count >= 2 {
            let minE = pts.map(\.elevation).min() ?? 0
            let maxE = pts.map(\.elevation).max() ?? 0
            let lower = max(0, ((minE - 60) / 100).rounded(.down) * 100)
            let upper = ((maxE + 60) / 100).rounded(.up) * 100
            let selected = nearest(to: selectedKm, in: pts)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let selected {
                        Text("\(Format.km(selected.km)) · \(Int(selected.elevation.rounded())) m")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                    } else {
                        Text("Între \(Int(minE.rounded())) m și \(Int(maxE.rounded())) m")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                Chart {
                    ForEach(pts) { p in
                        AreaMark(x: .value("Distanță", p.km),
                                 yStart: .value("Bază", lower),
                                 yEnd: .value("Altitudine", p.elevation))
                            .foregroundStyle(
                                LinearGradient(colors: [Brand.primary.opacity(0.35), Brand.primary.opacity(0.05)],
                                               startPoint: .top, endPoint: .bottom)
                            )
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Distanță", p.km),
                                 y: .value("Altitudine", p.elevation))
                            .foregroundStyle(Brand.primary)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .interpolationMethod(.monotone)
                    }
                    if let selected {
                        RuleMark(x: .value("Distanță", selected.km))
                            .foregroundStyle(Color.secondary.opacity(0.6))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        PointMark(x: .value("Distanță", selected.km),
                                  y: .value("Altitudine", selected.elevation))
                            .foregroundStyle(Brand.primary)
                            .symbolSize(60)
                    }
                }
                .chartYScale(domain: lower...upper)
                .chartXAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let km = value.as(Double.self) {
                                Text(km == km.rounded() ? "\(Int(km)) km" : String(format: "%.1f km", km))
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let m = value.as(Double.self) { Text("\(Int(m)) m") }
                        }
                    }
                }
                .chartXSelection(value: $selectedKm)
                .frame(height: 190)
                .accessibilityLabel("Profil altimetric, între \(Int(minE.rounded())) și \(Int(maxE.rounded())) metri")
            }
        }
    }

    private func nearest(to km: Double?, in pts: [RoutesElevationPoint]) -> RoutesElevationPoint? {
        guard let km else { return nil }
        return pts.min { abs($0.km - km) < abs($1.km - km) }
    }
}
