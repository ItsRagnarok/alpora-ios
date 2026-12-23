import SwiftUI

/// Cele trei valori meteo de pe creastă: acum, vânt, zăpadă nouă 24h.
struct ConditionsWeatherTiles: View {
    let massif: ConditionsMassif

    var body: some View {
        HStack(spacing: 8) {
            ConditionsStatTile(icon: "thermometer.medium", label: "Acum", value: ConditionsFormat.temp(massif.tempC))
            ConditionsStatTile(icon: "wind", label: "Vânt", value: ConditionsFormat.wind(massif.windKmh))
            ConditionsStatTile(icon: "snowflake", label: "24h", value: ConditionsFormat.snow(massif.snowfall24hCm))
        }
    }
}

struct ConditionsStatTile: View {
    let icon: String
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label.uppercased(), systemImage: icon)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
            Text(value)
                .font(.headline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Brand.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Pastila cu nivelul de risc de avalanșă (Pro).
struct ConditionsRiskBadge: View {
    let level: Int

    var body: some View {
        Label(ConditionsRisk.label(level), systemImage: "exclamationmark.triangle.fill")
            .font(.caption.weight(.bold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(ConditionsRisk.color(level).opacity(0.16), in: Capsule())
            .foregroundStyle(ConditionsRisk.color(level))
            .accessibilityLabel("Risc de avalanșă: \(ConditionsRisk.label(level)), nivel \(level) din \(ConditionsRisk.maxLevel)")
    }
}

/// Rândul blocat pentru cine nu are Pro: riscul e ascuns sub blur + lacăt (ca pe web).
struct ConditionsLockedRow: View {
    var title = "Risc de avalanșă și recomandare pe masiv"
    var subtitle = "Nivelul de risc, recomandarea pentru masiv și prognoza de mâine, cu Alpora Pro"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .foregroundStyle(Brand.primary)
                    .background(Brand.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "crown.fill")
                    .foregroundStyle(Brand.pro)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(Color.secondary.opacity(0.4))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Deschide Alpora Pro")
    }
}

/// Pentru un cont Pro: riscul se încarcă sau nu s-a putut încărca.
struct ConditionsRiskPendingRow: View {
    let isLoading: Bool
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if isLoading {
                ProgressView()
                Text("Se încarcă riscul de avalanșă…")
            } else {
                Image(systemName: "exclamationmark.triangle")
                Text("Riscul de avalanșă nu s-a putut încărca.")
                Spacer(minLength: 4)
                Button("Reîncearcă", action: onRetry)
                    .fontWeight(.semibold)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Imaginea „estompată” a cardului de risc, sub lacăt, în detaliul unui masiv.
struct ConditionsBlurredRiskPreview: View {
    let action: () -> Void

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 6) {
                Text("Risc moderat").font(.headline.weight(.bold))
                Text("Nivel 2 din 4 · estimare Alpora, nu buletin oficial").font(.caption)
                HStack(spacing: 4) {
                    ForEach(1...4, id: \.self) { n in
                        Capsule().frame(height: 7).opacity(n <= 2 ? 1 : 0.3)
                    }
                }
                Text("Zăpadă nouă și vânt pe creastă. Evită văile și pantele înclinate.")
                    .font(.caption)
            }
            .foregroundStyle(.white)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.warning, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .blur(radius: 7)
            .accessibilityHidden(true)

            Button(action: action) {
                Label("Deblochează cu Alpora Pro", systemImage: "lock.fill")
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Cardul de promovare Pro de sub lista de masive (pentru cine nu are Pro).
struct ConditionsProPromoCard: View {
    let isSignedIn: Bool
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("ALPORA PRO", systemImage: "crown.fill")
                .font(.caption.weight(.heavy))
                .opacity(0.9)
            Text("Vezi riscul estimat înainte să pleci")
                .font(.title3.weight(.bold))
            VStack(alignment: .leading, spacing: 3) {
                Text("· estimarea riscului de avalanșă pe fiecare masiv")
                Text("· recomandarea Alpora pentru fiecare masiv")
                Text("· prognoza de mâine pe creastă")
                Text("· locație live de urgență trimisă contactelor tale")
            }
            .font(.footnote)
            .opacity(0.95)
            Button(action: action) {
                Text(isSignedIn ? "Activează Alpora Pro" : "Vezi Alpora Pro")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(Brand.primary)
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
        }
        .foregroundStyle(.white)
        .padding(18)
        .background(Brand.gradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Numerele de urgență pe munte.
struct ConditionsEmergencyCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Urgențe pe munte", systemImage: "cross.case.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Brand.danger)
            Text("Sună la 112 sau la dispeceratul Salvamont, 0SALVAMONT.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                if let url = URL(string: "tel:\(Config.emergencyPhone)") {
                    Link(destination: url) {
                        Label("112", systemImage: "phone.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Brand.danger, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(.white)
                    }
                }
                if let url = URL(string: "tel:\(Config.salvamontPhone)") {
                    Link(destination: url) {
                        Label("Salvamont", systemImage: "phone.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Brand.danger.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(Brand.danger)
                    }
                }
            }
        }
        .alporaCard()
    }
}

/// Sursa datelor meteo, cu linkuri, lângă valori: o cer licențele datelor.
struct ConditionsSourceCredit: View {
    var body: some View {
        Text("Sursa datelor meteo: [Open-Meteo](https://open-meteo.com/), [Deutscher Wetterdienst](https://www.dwd.de/), [ANM, Meteo România](https://opendata.geo.meteoromania.ro/), [MET Norway](https://www.met.no/en), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/deed.ro). Valorile sunt prelucrate de Alpora.")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .opensWebLinksInApp()
    }
}

/// Avertismentul de la finalul ecranelor de condiții.
struct ConditionsDisclaimer: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ConditionsSourceCredit()
            Text("Nivelul de risc e o estimare Alpora bazată pe vânt și ninsoare recentă, nu buletinul oficial de avalanșă ANM/Salvamont. Informativ, nu înlocuiește evaluarea la fața locului.")
                .font(.caption2)
                .italic()
                .foregroundStyle(.secondary)
        }
    }
}
