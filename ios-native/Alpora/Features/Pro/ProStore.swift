import Foundation
import Observation
import StoreKit
import Supabase

/// Mesaj afișat utilizatorului după o cumpărare sau o restaurare.
struct ProStoreNotice: Identifiable, Equatable {
    enum Kind: Equatable { case success, info, error }
    let id = UUID()
    let kind: Kind
    let text: String
}

/// Rezultatul procesării unei tranzacții App Store.
enum ProTransactionOutcome: Equatable {
    /// Serverul a primit tranzacția; `proActive` e starea de după sincronizare.
    case activated(proActive: Bool)
    /// Semnătura StoreKit nu a putut fi verificată pe dispozitiv.
    case unverified
    /// `willRetry` = o problemă trecătoare; aplicația retrimite singură tranzacția.
    case failed(String, willRetry: Bool)
}

/// Alpora Pro prin App Store (StoreKit 2).
///
/// - Încarcă produsele `Config.proMonthlyProductID` / `Config.proYearlyProductID`.
/// - Cumpără cu `appAccountToken` = id-ul utilizatorului Supabase, ca serverul să
///   lege abonamentul de contul Alpora.
/// - Fiecare tranzacție verificată e trimisă (JWS) la funcția edge `apple-iap`, care
///   o verifică cu certificatele Apple și setează `profiles.pro_active`. Abia apoi
///   tranzacția e marcată `finish()`; la orice altă eroare în afară de „produs
///   necunoscut” rămâne neterminată și e retrimisă la următoarea pornire.
/// - Ascultă `Transaction.updates` (reînnoiri, Ask to Buy, cumpărări de pe alt dispozitiv).
///
/// Trebuie pornit o singură dată, la lansare: `ProStore.shared.start(appState: appState)`.
@MainActor
@Observable
final class ProStore {
    static let shared = ProStore()

    /// Ordinea de afișare: anual (recomandat), apoi lunar.
    static let productIDs: [String] = [Config.proYearlyProductID, Config.proMonthlyProductID]

    private(set) var products: [Product] = []
    private(set) var isLoadingProducts = false
    private(set) var productsLoadFailed = false
    /// Produsele pentru care utilizatorul poate primi oferta introductivă.
    private(set) var introOfferEligible: Set<String> = []
    private(set) var purchasingProductID: String?
    private(set) var isRestoring = false
    var notice: ProStoreNotice?

    @ObservationIgnored private weak var appState: AppState?
    @ObservationIgnored private var updatesTask: Task<Void, Never>?

    private init() {}

    var yearly: Product? { products.first { $0.id == Config.proYearlyProductID } }
    var monthly: Product? { products.first { $0.id == Config.proMonthlyProductID } }
    var isBusy: Bool { purchasingProductID != nil || isRestoring }

    // MARK: - Pornire

    /// Pornește ascultarea `Transaction.updates` și resincronizează abonamentul cu serverul.
    /// Apel sigur de mai multe ori; doar primul pornește ascultătorul.
    func start(appState: AppState? = nil) {
        if let appState { self.appState = appState }
        guard updatesTask == nil else { return }
        updatesTask = Task {
            for await update in Transaction.updates {
                await self.process(update)
            }
        }
        Task { await self.syncWithServer() }
    }

    /// Leagă starea globală (pentru `refreshProfile()`). Ecranele Pro o apelează la apariție.
    func attach(_ appState: AppState) {
        self.appState = appState
    }

    // MARK: - Produse

    func loadProducts(force: Bool = false) async {
        guard !isLoadingProducts else { return }
        if !force, !products.isEmpty { return }
        isLoadingProducts = true
        productsLoadFailed = false
        defer { isLoadingProducts = false }
        do {
            var loaded = try await Product.products(for: Self.productIDs)
            // App Store poate răspunde gol la prima deschidere: mai încercăm de două ori.
            for seconds in [1, 3] where loaded.isEmpty {
                try await Task.sleep(for: .seconds(seconds))
                loaded = try await Product.products(for: Self.productIDs)
            }
            products = loaded.sorted { a, b in
                (Self.productIDs.firstIndex(of: a.id) ?? 99) < (Self.productIDs.firstIndex(of: b.id) ?? 99)
            }
            var eligible = Set<String>()
            for product in loaded {
                if let subscription = product.subscription,
                   subscription.introductoryOffer != nil,
                   await subscription.isEligibleForIntroOffer {
                    eligible.insert(product.id)
                }
            }
            introOfferEligible = eligible
        } catch {
            print("[ProStore] products load failed: \(error)")
            productsLoadFailed = true
        }
    }

    // MARK: - Cumpărare și restaurare

    func purchase(_ product: Product) async {
        guard let userId = appState?.userId ?? supabase.auth.currentUser?.id else {
            notice = ProStoreNotice(kind: .error, text: "Autentifică-te în contul Alpora ca abonamentul să fie legat de el.")
            return
        }
        guard !isBusy else { return }
        purchasingProductID = product.id
        defer { purchasingProductID = nil }

        // Contul poate avea deja Pro (de exemplu activat de pe alt dispozitiv):
        // verificăm la server chiar înainte de plată, ca nimeni să nu plătească de două ori.
        do {
            guard let profile = try await ProfileService.fetchProfile(userId: userId) else {
                notice = ProStoreNotice(kind: .error, text: "Nu am găsit profilul tău Alpora, așa că nu am pornit plata.")
                return
            }
            if appState?.userId == userId { appState?.profile = profile }
            if profile.proActive == true {
                notice = ProStoreNotice(kind: .info, text: "Alpora Pro e deja activ pe contul tău. Nu ai nimic de plătit.")
                return
            }
        } catch {
            print("[ProStore] account check failed: \(error)")
            notice = ProStoreNotice(kind: .error, text: "Nu am putut verifica contul tău, așa că nu am pornit plata. Verifică conexiunea și încearcă din nou.")
            return
        }

        do {
            let result = try await product.purchase(options: [.appAccountToken(userId)])
            switch result {
            case .success(let verification):
                switch await process(verification) {
                case .activated(let proActive):
                    notice = proActive
                        ? ProStoreNotice(kind: .success, text: "Bun venit în Alpora Pro! 🏔")
                        : ProStoreNotice(kind: .info, text: "Plata a fost înregistrată. Activarea Pro poate dura câteva momente.")
                case .failed(let message, willRetry: true):
                    notice = ProStoreNotice(kind: .error, text: "Plata a reușit, dar activarea Pro a întârziat: \(message) Reîncercăm automat; poți apăsa și „Restaurează achizițiile”.")
                case .failed(let message, willRetry: false):
                    notice = ProStoreNotice(kind: .error, text: "App Store a înregistrat cumpărarea, dar Pro nu a fost activat: \(message) Dacă ai nevoie de ajutor, scrie-ne din Profil › Setări › Contact și suport.")
                case .unverified:
                    notice = ProStoreNotice(kind: .error, text: "App Store nu a putut confirma tranzacția. Încearcă „Restaurează achizițiile” în câteva minute.")
                }
            case .userCancelled:
                break
            case .pending:
                notice = ProStoreNotice(kind: .info, text: "Cumpărarea așteaptă aprobarea (de exemplu „Cere permisiunea” din Partajarea familială). Pro se activează automat după aprobare.")
            @unknown default:
                break
            }
        } catch {
            notice = ProStoreNotice(kind: .error, text: "Cumpărarea nu a putut fi finalizată. \(error.localizedDescription)")
        }
    }

    /// „Restaurează achizițiile”: sincronizează cu App Store și retrimite abonamentele active la server.
    func restore() async {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }

        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return
        } catch {
            notice = ProStoreNotice(kind: .error, text: "Nu am putut contacta App Store. Verifică conexiunea și încearcă din nou.")
            return
        }

        var found = false
        var activated = false
        var lastError: String?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  Self.productIDs.contains(transaction.productID) else { continue }
            found = true
            switch await process(result) {
            case .activated(let proActive): activated = activated || proActive
            case .failed(let message, _): lastError = message
            default: break
            }
        }
        await appState?.refreshProfile()

        if activated || appState?.isPro == true {
            notice = ProStoreNotice(kind: .success, text: "Alpora Pro a fost restaurat pe contul tău.")
        } else if let lastError {
            notice = ProStoreNotice(kind: .error, text: lastError)
        } else if !found {
            notice = ProStoreNotice(kind: .info, text: "Nu am găsit niciun abonament Alpora Pro activ pe acest Apple ID.")
        } else {
            notice = ProStoreNotice(kind: .info, text: "Abonamentul a fost găsit, dar nu mai e activ.")
        }
    }

    /// Retrimite la server tranzacțiile neterminate și abonamentele active (la pornire / după logare).
    func syncWithServer() async {
        guard (try? await supabase.auth.session) != nil else { return }
        for await result in Transaction.unfinished {
            await process(result)
        }
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, Self.productIDs.contains(transaction.productID) {
                await process(result)
            }
        }
    }

    // MARK: - Procesare

    @discardableResult
    private func process(_ result: VerificationResult<Transaction>) async -> ProTransactionOutcome {
        guard case .verified(let transaction) = result else {
            print("[ProStore] unverified transaction ignored")
            return .unverified
        }
        do {
            let reply = try await ProServer.activate(signedTransaction: result.jwsRepresentation)
            await transaction.finish()
            await appState?.refreshProfile()
            return .activated(proActive: reply.proActive == true)
        } catch let error as ProServerError {
            // Terminăm fără succes doar un produs care nu e al nostru. La „alt cont”,
            // contul potrivit trebuie să poată revendica tranzacția mai târziu.
            if error.code == "unknown_product" { await transaction.finish() }
            return .failed(error.message, willRetry: error.isTransient)
        } catch {
            return .failed("Serverul Alpora nu răspunde.", willRetry: true)
        }
    }
}

// MARK: - Server (funcția edge `apple-iap`)

struct ProServerError: Error {
    let message: String
    /// Codul funcției `apple-iap`: invalid_transaction, unknown_product, other_account,
    /// verifier_unavailable. nil pentru erorile de rețea.
    let code: String?

    var isTransient: Bool {
        !["invalid_transaction", "unknown_product", "other_account"].contains(code)
    }
}

enum ProServer {
    struct Reply: Decodable {
        let ok: Bool?
        let proActive: Bool?
        let status: String?
        let expiresAt: String?
        let error: String?
        let code: String?
    }

    private struct Body: Encodable {
        let signedTransaction: String
    }

    static func activate(signedTransaction: String) async throws -> Reply {
        do {
            let reply: Reply = try await supabase.functions.invoke(
                "apple-iap",
                options: FunctionInvokeOptions(body: Body(signedTransaction: signedTransaction)),
                decoder: AlporaJSON.decoder
            )
            return reply
        } catch FunctionsError.httpError(let code, let data) {
            let reply = try? AlporaJSON.decoder.decode(Reply.self, from: data)
            throw ProServerError(
                message: reply?.error ?? "Serverul Alpora a răspuns cu eroarea \(code).",
                code: reply?.code
            )
        } catch let error as ProServerError {
            throw error
        } catch {
            throw ProServerError(message: "Nu am putut contacta serverul Alpora.", code: nil)
        }
    }
}
