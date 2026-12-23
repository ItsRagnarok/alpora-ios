import SwiftUI

/// Tab-ul „Condiții”: vremea pe creastă în principalele masive. Riscul de avalanșă,
/// recomandarea pe masiv și prognoza de mâine sunt doar pentru Alpora Pro
/// (pentru ceilalți: lacăt + buton spre paywall, ca pe alpora.ro/conditii-montane).
struct ConditionsHomeView: View {
    @Environment(AppState.self) private var appState

    @State private var items: [ConditionsMassif] = []
    @State private var riskAccess: ConditionsRiskAccess = .locked
    /// Reîmprospătarea a eșuat și afișăm în continuare datele de dinainte.
    @State private var refreshFailed = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var hasLoaded = false
    @State private var showSherpa = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    intro
                    content
                    if !mayHavePro && !items.isEmpty {
                        ConditionsProPromoCard(isSignedIn: appState.isSignedIn, action: unlock)
                    }
                    howToRead
                    ConditionsEmergencyCard()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Brand.background)
            .navigationTitle("Condiții montane")
            .navigationDestination(for: ConditionsMassif.self) { massif in
                ConditionsMassifDetailView(massif: items.first { $0.id == massif.id } ?? massif)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SOSButton() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSherpa = true
                    } label: {
                        Label("Întreabă-l pe Sherpa", systemImage: "bubble.left.and.text.bubble.right.fill")
                    }
                }
            }
            // Task separat: SwiftUI poate anula gestul de reîmprospătare la o redesenare.
            .refreshable { await Task { await load() }.value }
            // Reîncarcă când se schimbă contul sau starea Pro (ex. după cumpărare).
            .task(id: "\(appState.userId?.uuidString ?? "-")|\(appState.isPro)|\(appState.isProUnknown)") { await load() }
            .sheet(isPresented: $showSherpa) {
                NavigationStack { SherpaChatView(showsCloseButton: true) }
            }
        }
    }

    // MARK: - Secțiuni

    private var intro: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Cât de frig e sus, cât bate vântul și câtă zăpadă nouă a căzut în ultimele 24 de ore, la altitudinea vârfurilor principale.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let updated = items.compactMap(\.updatedAt).max() {
                Label("Actualizat \(ConditionsFormat.relative(updated)) · se reîmprospătează la fiecare 2 ore",
                      systemImage: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !hasLoaded && isLoading {
            HStack {
                Spacer()
                ProgressView("Se încarcă condițiile…")
                Spacer()
            }
            .padding(.vertical, 40)
        } else if let errorMessage, items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text(errorMessage)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button("Încearcă din nou") { Task { await load() } }
                    .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .alporaCard()
        } else if items.isEmpty && hasLoaded {
            VStack(spacing: 8) {
                Image(systemName: "cloud.sun")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("Datele meteo nu sunt disponibile acum. Revino în câteva minute.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .alporaCard()
        } else {
            if refreshFailed {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.exclamationmark")
                    Text("Nu am putut actualiza condițiile. Vezi ultimele date încărcate.")
                    Spacer(minLength: 4)
                    Button("Reîncearcă") { Task { await load() } }
                        .fontWeight(.semibold)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .alporaCard()
            }
            ForEach(items) { massif in
                ConditionsMassifCard(
                    massif: massif,
                    risk: displayedRisk,
                    onUnlock: unlock,
                    onRetry: { Task { await load() } }
                )
            }
            ConditionsSourceCredit()
        }
    }

    private var howToRead: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cum citești condițiile de pe creastă")
                .font(.headline)
            Text("Temperatura e dată la altitudinea vârfului principal din fiecare masiv, nu în stațiune. Vântul face ca frigul resimțit să fie mult mai mare: la −5°C și 40 km/h, pe creastă se simte ca la −14°C.")
            Text("Zăpada nouă din ultimele 24 de ore contează mai mult decât grosimea stratului. Dacă vezi peste 20–30 cm de zăpadă nouă și vânt puternic, evită văile și pantele înclinate.")
            Text("Datele sunt informative și nu înlocuiesc buletinul nivometeorologic oficial ANM (meteoromania.ro) și nici evaluarea ta la fața locului. Iarna, întreabă la Salvamont înainte de o tură pe creastă.")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.top, 6)
    }

    // MARK: - Acțiuni

    private func unlock() {
        guard appState.requireSignIn() else { return }
        appState.showPaywall = true
    }

    /// Cont Pro sau cu starea Pro necunoscută încă; în al doilea caz decide serverul.
    private var mayHavePro: Bool { appState.isPro || appState.isProUnknown }

    /// Lacătul apare doar pentru cine nu are Pro, indiferent ce s-a încărcat înainte.
    private var displayedRisk: ConditionsRiskAccess {
        guard mayHavePro else { return .locked }
        return appState.isPro && riskAccess == .locked ? .loading : riskAccess
    }

    private func load() async {
        isLoading = true
        do {
            if mayHavePro {
                try await loadWithRisk()
            } else {
                let publicItems = try await ConditionsService.loadPublic()
                // Contul a primit Pro între timp: datele le aduce reîncărcarea pornită de schimbare.
                if mayHavePro { return }
                items = publicItems
                riskAccess = .locked
            }
            refreshFailed = false
            errorMessage = nil
        } catch {
            // Reîncărcare întreruptă de o alta: aceea termină treaba.
            if ConditionsService.isCancellation(error) { return }
            print("[Conditions] load failed: \(error)")
            if riskAccess == .loading { riskAccess = .failed }
            refreshFailed = !items.isEmpty
            errorMessage = "Nu am putut încărca condițiile montane. Verifică conexiunea și trage în jos pentru a reîncerca."
        }
        isLoading = false
        hasLoaded = true
    }

    private func loadWithRisk() async throws {
        if riskAccess != .available { riskAccess = .loading }
        do {
            items = try await ConditionsService.loadPro()
            riskAccess = .available
        } catch {
            // Dacă avem deja riscul pe ecran, îl păstrăm și anunțăm doar eroarea.
            let proRequired = ConditionsService.isProRequired(error)
            if ConditionsService.isCancellation(error) || (riskAccess == .available && !proRequired) { throw error }
            print("[Conditions] Pro data failed: \(error)")
            items = try await ConditionsService.loadPublic()
            riskAccess = .failed
            if proRequired {
                await appState.refreshProfile()
                if !appState.isPro { riskAccess = .locked }
            }
        }
    }
}

/// Cardul unui masiv în listă.
struct ConditionsMassifCard: View {
    let massif: ConditionsMassif
    let risk: ConditionsRiskAccess
    let onUnlock: () -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: massif) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(massif.mountainGroup)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 6)
                        if let range = massif.elevationRange {
                            Text(range)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    ConditionsWeatherTiles(massif: massif)
                    if let today = massif.forecastToday {
                        (Text("Azi: ").bold().foregroundColor(.primary)
                         + Text(today + (massif.forecastTodayNote.map { ", \($0)" } ?? "")))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            switch risk {
            case .locked:
                ConditionsLockedRow(action: onUnlock)
            case .loading, .failed:
                ConditionsRiskPendingRow(isLoading: risk == .loading, onRetry: onRetry)
            case .available:
                if let level = massif.riskLevel {
                    riskRow(level: level)
                }
            }
        }
        .alporaCard()
    }

    private func riskRow(level: Int) -> some View {
        HStack {
            ConditionsRiskBadge(level: level)
            Spacer()
            if !massif.trailStatuses.isEmpty {
                let warnings = massif.trailStatuses.filter(\.isWarning).count
                Text(warnings == 0 ? "Trasee: fără avertizări" : "Trasee: \(warnings) de evitat")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(warnings == 0 ? Brand.success : Brand.danger)
            }
        }
    }
}
