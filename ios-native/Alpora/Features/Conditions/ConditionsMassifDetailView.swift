import SwiftUI

/// Detaliul unui masiv. Pro: buletinul complet (risc, zăpadă, vânt, azi/mâine,
/// recomandare). Fără Pro: vremea + previzualizare estompată a riscului.
struct ConditionsMassifDetailView: View {
    @Environment(AppState.self) private var appState
    private let initial: ConditionsMassif
    /// Datele Pro încărcate chiar de acest ecran (după o cumpărare făcută de aici).
    @State private var fresh: ConditionsMassif?
    @State private var riskLoadFailed = false
    /// Serverul a răspuns că acest cont nu are Pro.
    @State private var proRejected = false

    init(massif: ConditionsMassif) { initial = massif }

    private var massif: ConditionsMassif { fresh ?? initial }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                ConditionsWeatherTiles(massif: massif)

                if massif.hasProData, let level = massif.riskLevel {
                    riskCard(level: level)
                    section(title: "Strat de zăpadă", icon: "snowflake", text: massif.snowSummary)
                    windAndForecast
                    recommendation
                } else if appState.isPro || (appState.isProUnknown && !proRejected) {
                    todayOnly
                    ConditionsRiskPendingRow(isLoading: !riskLoadFailed) { Task { await loadRisk() } }
                        .alporaCard()
                } else {
                    todayOnly
                    ConditionsBlurredRiskPreview(action: unlock)
                    ConditionsLockedRow(
                        title: "Ce primești cu Alpora Pro",
                        subtitle: "Riscul de avalanșă pe \(massif.shortName), recomandarea Alpora și prognoza de mâine pe creastă",
                        action: unlock
                    )
                }

                footer
            }
            .padding(16)
        }
        .background(Brand.background)
        .navigationTitle(massif.shortName)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(appState.isPro)|\(appState.isProUnknown)") { await loadRisk() }
    }

    private func loadRisk() async {
        guard appState.isPro || appState.isProUnknown, !massif.hasProData else { return }
        riskLoadFailed = false
        do {
            fresh = try await ConditionsService.loadPro().first { $0.id == initial.id }
            riskLoadFailed = fresh?.hasProData != true
        } catch {
            if ConditionsService.isCancellation(error) { return }
            print("[Conditions] risk load failed: \(error)")
            riskLoadFailed = true
            if ConditionsService.isProRequired(error) {
                proRejected = true
                await appState.refreshProfile()
            }
        }
    }

    // MARK: - Secțiuni

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(massif.mountainGroup)
                .font(.title2.weight(.bold))
            if let range = massif.elevationRange {
                Text("Altitudine \(range)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func riskCard(level: Int) -> some View {
        let maxLevel = max(ConditionsRisk.maxLevel, level)
        return VStack(alignment: .leading, spacing: 6) {
            Text(ConditionsRisk.label(level))
                .font(.headline.weight(.heavy))
            Text("Nivel \(level) din \(maxLevel) · valabil următoarele 24–48h")
                .font(.caption)
                .opacity(0.9)
            HStack(spacing: 4) {
                ForEach(1...maxLevel, id: \.self) { n in
                    Capsule()
                        .frame(height: 7)
                        .opacity(n <= level ? 1 : 0.3)
                }
            }
            .padding(.top, 6)
        }
        .foregroundStyle(ConditionsRisk.foreground(level))
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ConditionsRisk.color(level), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Risc de avalanșă: \(ConditionsRisk.label(level)), nivel \(level) din \(maxLevel)")
    }

    @ViewBuilder
    private func section(title: String, icon: String, text: String?) -> some View {
        if let text, !text.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Brand.primary)
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alporaCard()
        }
    }

    private var windAndForecast: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Vânt și temperatură", systemImage: "wind")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Brand.primary)
            if let wind = massif.windSummary, !wind.isEmpty {
                Text(wind)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 8) {
                forecastTile(title: "Azi", value: massif.forecastToday, note: massif.forecastTodayNote)
                forecastTile(title: "Mâine", value: massif.forecastTomorrow, note: massif.forecastTomorrowNote)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alporaCard()
    }

    private func forecastTile(title: String, value: String?, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(.secondary)
            Text(value ?? "–")
                .font(.footnote.weight(.bold))
            if let note, !note.isEmpty {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Brand.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private var recommendation: some View {
        if (massif.recommendation?.isEmpty == false) || !massif.trailStatuses.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("Recomandare Alpora", systemImage: "checkmark.shield.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Brand.primary)
                if let text = massif.recommendation, !text.isEmpty {
                    Text(text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(massif.trailStatuses.enumerated()), id: \.offset) { _, trail in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: trail.isWarning ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(trail.isWarning ? Brand.danger : Brand.success)
                        Text(trail.text)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alporaCard()
        }
    }

    @ViewBuilder
    private var todayOnly: some View {
        if let today = massif.forecastToday {
            VStack(alignment: .leading, spacing: 4) {
                Text("AZI")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.secondary)
                Text(today).font(.subheadline.weight(.bold))
                if let note = massif.forecastTodayNote, !note.isEmpty {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alporaCard()
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Label(massif.sourceLine ?? "Date meteo publice (Open-Meteo)", systemImage: "mappin.and.ellipse")
            if let updated = massif.updatedAt {
                Label("Actualizat \(ConditionsFormat.relative(updated)) (\(Format.dateTimeFormatter.string(from: updated)))",
                      systemImage: "clock")
            }
            ConditionsDisclaimer()
                .padding(.top, 4)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.top, 4)
    }

    private func unlock() {
        guard appState.requireSignIn() else { return }
        appState.showPaywall = true
    }
}
