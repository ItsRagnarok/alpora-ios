import SwiftUI
import StoreKit

/// Ecranul Alpora Pro (abonament App Store). Prezentat ca sheet din RootView
/// (`appState.showPaywall`) sau local de alte ecrane: `PaywallView()`.
struct PaywallView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    private var store: ProStore { ProStore.shared }
    @State private var selectedID: String = Config.proYearlyProductID
    @State private var showAuth = false
    @State private var showManageSubscriptions = false

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    benefits
                    if appState.isPro {
                        activeCard
                    } else {
                        plans
                    }
                    legal
                }
                .padding(20)
            }
            .background(Brand.background)
            .safeAreaInset(edge: .bottom) {
                if !appState.isPro { purchaseBar }
            }
            .navigationTitle("Alpora Pro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Închide") { dismiss() }
                }
            }
            .task {
                store.attach(appState)
                if isAccountUnchecked { Task { await appState.refreshProfile() } }
                await store.loadProducts()
                if let first = store.products.first, !store.products.contains(where: { $0.id == selectedID }) {
                    selectedID = first.id
                }
            }
            .alert(item: $store.notice) { notice in
                Alert(
                    title: Text(noticeTitle(notice.kind)),
                    message: Text(notice.text),
                    dismissButton: .default(Text("OK")) {
                        if notice.kind == .success { dismiss() }
                    }
                )
            }
            .sheet(isPresented: $showAuth) { AuthView() }
            .manageSubscriptionsSheet(isPresented: $showManageSubscriptions)
            .onChange(of: appState.isSignedIn) { _, signedIn in
                if signedIn {
                    showAuth = false
                    Task { await store.syncWithServer() }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                // Pro poate fi activat între timp de pe alt dispozitiv.
                guard phase == .active else { return }
                Task { await appState.refreshProfile() }
                Task { await store.loadProducts() }
            }
        }
        // Rezultatul plății apare aici, deci ecranul nu se închide din greșeală înainte.
        .interactiveDismissDisabled(store.isBusy)
        .opensWebLinksInApp()
        // Un mesaj neconfirmat nu trebuie să apară la următoarea deschidere.
        .onDisappear { store.notice = nil }
    }

    // MARK: - Secțiuni

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("ALPORA PRO", systemImage: "crown.fill")
                .font(.caption.weight(.heavy))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Brand.gradient, in: Capsule())
                .foregroundStyle(.white)
            Text("Vezi mai mult munte,\ncară mai puțină grijă.")
                .font(.title2.weight(.bold))
            Text("Când pornești locația de urgență, contactele cu adresă de email sunt anunțate automat dacă poziția ta nu se mai actualizează. În plus: asistentul Sherpa AI, locația ta live pentru prieteni și riscul de avalanșă pe fiecare masiv.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var benefits: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(ProBenefit.all.enumerated()), id: \.element.title) { index, benefit in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: benefit.icon)
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .foregroundStyle(benefit.essential ? Brand.danger : Brand.primary)
                        .background((benefit.essential ? Brand.danger : Brand.primary).opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(benefit.title).font(.subheadline.weight(.semibold))
                            if benefit.essential {
                                Text("ESENȚIAL")
                                    .font(.system(size: 9, weight: .heavy))
                                    .foregroundStyle(Brand.danger)
                            }
                        }
                        Text(benefit.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10)
                if index < ProBenefit.all.count - 1 { Divider() }
            }
        }
        .alporaCard()
    }

    private var activeCard: some View {
        VStack(spacing: 12) {
            Label("Pro e activ pe contul tău", systemImage: "checkmark.seal.fill")
                .font(.headline)
                .foregroundStyle(Brand.success)
            Text("Dacă ai cumpărat abonamentul din aplicație, îl gestionezi sau îl anulezi din App Store. Pentru alte întrebări despre abonament, scrie-ne din Profil › Setări › Contact și suport.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Gestionează abonamentul App Store") { showManageSubscriptions = true }
                .font(.subheadline.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
        .alporaCard()
    }

    @ViewBuilder
    private var plans: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ALEGE RITMUL DE PLATĂ")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            if store.isLoadingProducts && store.products.isEmpty {
                HStack { Spacer(); ProgressView("Se încarcă prețurile…"); Spacer() }
                    .padding(.vertical, 24)
            } else if store.products.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "bag.badge.questionmark")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(store.productsLoadFailed
                         ? "Nu am putut contacta App Store. Verifică conexiunea la internet."
                         : "Prețurile nu s-au putut încărca din App Store. Încearcă din nou.")
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    Button("Încearcă din nou") { Task { await store.loadProducts(force: true) } }
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .alporaCard()
            } else {
                ForEach(store.products, id: \.id) { product in
                    Button {
                        selectedID = product.id
                    } label: {
                        ProPlanCard(
                            product: product,
                            isSelected: product.id == selectedID,
                            isRecommended: product.id == Config.proYearlyProductID,
                            savings: product.id == Config.proYearlyProductID ? yearlySavingsText : nil,
                            introOffer: store.introOfferEligible.contains(product.id) ? introOfferText(product) : nil
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.top, product.id == Config.proYearlyProductID ? 8 : 0)
                }
            }
        }
    }

    private var purchaseBar: some View {
        VStack(spacing: 8) {
            if !appState.isSignedIn {
                Text("Abonamentul se leagă de contul tău Alpora, ca să îl ai pe orice dispozitiv pe care te autentifici.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    showAuth = true
                } label: {
                    Label("Autentifică-te ca să continui", systemImage: "person.crop.circle")
                }
                .buttonStyle(PrimaryButtonStyle())
            } else {
                if isAccountUnchecked {
                    HStack(spacing: 6) {
                        Text("Nu am putut verifica încă dacă ai deja Pro.")
                            .foregroundStyle(.secondary)
                        Button("Reîncearcă") { Task { await appState.refreshProfile() } }
                            .fontWeight(.semibold)
                    }
                    .font(.caption)
                }
                Button {
                    guard let product = selectedProduct else { return }
                    Task { await store.purchase(product) }
                } label: {
                    HStack(spacing: 8) {
                        if store.purchasingProductID != nil {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "crown.fill")
                        }
                        Text(ctaTitle)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(selectedProduct == nil || store.isBusy || isAccountUnchecked)
                .opacity(selectedProduct == nil || isAccountUnchecked ? 0.6 : 1)
            }

            Button {
                Task { await store.restore() }
            } label: {
                if store.isRestoring {
                    ProgressView()
                } else {
                    Text("Restaurează achizițiile")
                }
            }
            .font(.footnote.weight(.semibold))
            .disabled(store.isBusy || !appState.isSignedIn)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(.bar)
    }

    private var legal: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Abonamentul se reînnoiește automat la sfârșitul fiecărei perioade, la prețul afișat, dacă nu îl anulezi cu cel puțin 24 de ore înainte. Plata se face prin contul tău Apple ID la confirmarea cumpărării. Îl gestionezi sau îl anulezi oricând din Setări › numele tău › Abonamente.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(spacing: 14) {
                Link("Termeni", destination: ProLegal.terms)
                Link("Confidențialitate", destination: ProLegal.privacy)
                Link("Termeni de utilizare (EULA)", destination: ProLegal.appleEULA)
            }
            .font(.caption.weight(.semibold))
        }
        .padding(.bottom, 8)
    }

    // MARK: - Ajutătoare

    /// Profilul nu s-a încărcat, deci contul ar putea avea deja Pro: nu vindem încă nimic.
    private var isAccountUnchecked: Bool {
        appState.isSignedIn && appState.profile == nil && !appState.isPro
    }

    private var selectedProduct: Product? {
        store.products.first { $0.id == selectedID } ?? store.products.first
    }

    private var ctaTitle: String {
        guard let product = selectedProduct else { return "Abonamente indisponibile" }
        let unit = product.id == Config.proYearlyProductID ? "an" : "lună"
        return "Continuă – \(product.displayPrice)/\(unit)"
    }

    /// „-25% față de lunar” calculat din prețurile reale din App Store.
    private var yearlySavingsText: String? {
        guard let yearly = store.yearly, let monthly = store.monthly else { return nil }
        let y = NSDecimalNumber(decimal: yearly.price).doubleValue
        let m = NSDecimalNumber(decimal: monthly.price).doubleValue
        guard m > 0, y > 0, y < m * 12 else { return nil }
        let percent = Int(((1 - y / (m * 12)) * 100).rounded())
        guard percent > 0 else { return nil }
        return "-\(percent)% față de plata lunară"
    }

    private func introOfferText(_ product: Product) -> String? {
        guard let offer = product.subscription?.introductoryOffer else { return nil }
        let period = ProPeriodFormat.text(offer.period)
        if offer.paymentMode == .freeTrial { return "Primele \(period) gratuit" }
        return "Ofertă de început: \(offer.displayPrice) pentru \(period)"
    }

    private func noticeTitle(_ kind: ProStoreNotice.Kind) -> String {
        switch kind {
        case .success: return "Gata!"
        case .info: return "Alpora Pro"
        case .error: return "Ceva n-a mers"
        }
    }
}

// MARK: - Componente

/// Cardul unui plan de abonament (lunar / anual).
struct ProPlanCard: View {
    let product: Product
    let isSelected: Bool
    let isRecommended: Bool
    let savings: String?
    let introOffer: String?

    private var isYearly: Bool { product.id == Config.proYearlyProductID }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isYearly ? "crown.fill" : "calendar")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 34, height: 34)
                .foregroundStyle(isSelected ? .white : Brand.primary)
                .background(isSelected ? Brand.primary : Brand.primary.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(isYearly ? "Vârf · anual" : "Tabără de bază · lunar")
                    .font(.subheadline.weight(.bold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let introOffer {
                    Text(introOffer)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.success)
                }
                if let savings {
                    Text(savings)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Brand.success)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(product.displayPrice)
                    .font(.headline.monospacedDigit())
                Text(isYearly ? "pe an" : "pe lună")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(isSelected ? Brand.primary : Color.secondary)
        }
        .padding(14)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(isSelected ? Brand.primary : Color.secondary.opacity(0.25), lineWidth: isSelected ? 2 : 1)
        )
        .overlay(alignment: .topLeading) {
            if isRecommended {
                Text("RECOMANDAT")
                    .font(.system(size: 9.5, weight: .heavy))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Brand.success, in: Capsule())
                    .foregroundStyle(.white)
                    .offset(x: 14, y: -9)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var subtitle: String {
        if isYearly {
            let perMonth = (product.price / 12).formatted(product.priceFormatStyle)
            return "Facturat anual · \(perMonth)/lună"
        }
        return "Facturat lunar · anulezi oricând"
    }
}

/// Beneficiile Alpora Pro. Doar ce există în aplicația iOS (App Store 2.3.1).
struct ProBenefit {
    let icon: String
    let title: String
    let detail: String
    var essential = false

    static let all: [ProBenefit] = [
        ProBenefit(icon: "exclamationmark.shield.fill", title: "Locație de urgență",
                   detail: "Contactele de încredere cu email sunt alertate automat dacă locația ta live nu se mai actualizează",
                   essential: true),
        ProBenefit(icon: "sparkles", title: "Sherpa AI",
                   detail: "Asistentul Alpora: îl întrebi oricând despre trasee și aplicație"),
        ProBenefit(icon: "location.circle.fill", title: "Locație live cu prietenii",
                   detail: "Prietenii aleși de tine îți văd poziția pe hartă, în timp real"),
        ProBenefit(icon: "snowflake", title: "Risc de avalanșă pe masiv",
                   detail: "Estimarea riscului, recomandare pe masiv și prognoza de mâine pe creastă"),
        ProBenefit(icon: "crown.fill", title: "Insignă Pro",
                   detail: "Inel distinct pe avatar și insignă Pro pe profil"),
    ]
}

/// Linkurile legale cerute de App Store pentru abonamente.
enum ProLegal {
    static let terms = URL(string: "https://alpora.ro/info/termeni?app=ios")!
    static let privacy = URL(string: "https://alpora.ro/info/confidentialitate?app=ios")!
    static let appleEULA = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
}

/// Formatează o perioadă StoreKit în română („7 zile”, „1 lună”).
enum ProPeriodFormat {
    static func text(_ period: Product.SubscriptionPeriod) -> String {
        let n = period.value
        switch period.unit {
        case .day: return n == 1 ? "1 zi" : "\(n) zile"
        case .week: return n == 1 ? "1 săptămână" : "\(n) săptămâni"
        case .month: return n == 1 ? "1 lună" : "\(n) luni"
        case .year: return n == 1 ? "1 an" : "\(n) ani"
        @unknown default: return "\(n)"
        }
    }
}
