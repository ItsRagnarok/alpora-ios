import Foundation
import Observation
import Supabase

enum SherpaRole: String, Codable {
    case user, assistant
}

struct SherpaChatMessage: Identifiable, Equatable {
    let id = UUID()
    let role: SherpaRole
    let content: String
    /// Mesajele locale (salutul, erorile) nu se trimit la server ca istoric.
    var isLocal = false
}

/// Un link de navigare sugerat de Sherpa: marcajul `[[nav:/cale|Etichetă]]` din răspuns.
struct SherpaNavLink: Hashable {
    let path: String
    let label: String
}

enum SherpaText {
    static let name = "Sherpa AI"
    static let tagline = "Ghidul tău prin Alpora"
    static let greeting = "Salut! 👋\nEu sunt Sherpa.\nDacă ai întrebări despre Alpora sau nu găsești ceva prin aplicație, sunt aici să te ajut."
    static let offline = "Se pare că am rămas fără semnal pe traseu. 📵 Mai încearcă o dată în câteva secunde."
    static let empty = "Hmm, mi s-a pierdut gândul pe creastă. Mai încearcă o dată? 🏔"

    private static let navRegex = try? NSRegularExpression(
        pattern: #"\[\[nav:(/[a-z0-9\-/]*)\|([^\]]+)\]\]"#,
        options: [.caseInsensitive]
    )

    /// Scoate marcajele de navigare din răspuns (cel mult 2), ca pe web.
    static func parseNavMarkers(_ reply: String) -> (text: String, links: [SherpaNavLink]) {
        guard let regex = navRegex else { return (reply, []) }
        let ns = reply as NSString
        var links: [SherpaNavLink] = []
        for match in regex.matches(in: reply, range: NSRange(location: 0, length: ns.length)) where links.count < 2 {
            let path = ns.substring(with: match.range(at: 1))
            let label = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            links.append(SherpaNavLink(path: path, label: label))
        }
        var text = regex.stringByReplacingMatches(in: reply, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), links)
    }
}

/// Limita de întrebări pentru conturile fără Pro.
///
/// Pe web, Pro promite „Sherpa AI nelimitat – fără plafon zilnic”, dar funcția
/// `sherpa-ai` nu impune încă nicio limită pe server. Aplicația aplică local o
/// limită zilnică (pe cont și pe zi calendaristică); limita reală trebuie pusă și
/// pe server ca să nu poată fi ocolită.
enum SherpaUsage {
    static let freeDailyLimit = 10

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Bucharest")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func key(_ userId: UUID, _ date: Date = Date()) -> String {
        "alpora.sherpa.used.\(userId.uuidString).\(dayFormatter.string(from: date))"
    }

    static func usedToday(userId: UUID) -> Int {
        UserDefaults.standard.integer(forKey: key(userId))
    }

    static func remainingToday(userId: UUID) -> Int {
        max(0, freeDailyLimit - usedToday(userId: userId))
    }

    static func recordUse(userId: UUID) {
        let k = key(userId)
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: k) + 1, forKey: k)
    }
}

/// Acordul pentru trimiterea datelor către Anthropic (App Store 5.1.2(i)),
/// păstrat pe acest iPhone, separat pentru fiecare cont.
enum SherpaConsent {
    private static func key(_ userId: UUID) -> String { "alpora.sherpa.consent.anthropic.\(userId.uuidString)" }

    static func isGiven(userId: UUID) -> Bool { UserDefaults.standard.bool(forKey: key(userId)) }
    static func set(_ given: Bool, userId: UUID) { UserDefaults.standard.set(given, forKey: key(userId)) }
}

enum SherpaSendResult: Equatable {
    case consentRequired
    case replied
    case failed
    case limitReached
    case notSignedIn
}

/// Istoricul conversației cu Sherpa, păstrat în memorie cât timp rulează aplicația
/// (ca `sessionStorage` pe web). Se golește la schimbarea contului.
@MainActor
@Observable
final class SherpaSession {
    static let shared = SherpaSession()

    private(set) var messages: [SherpaChatMessage] = [SherpaChatMessage(role: .assistant, content: SherpaText.greeting, isLocal: true)]
    private(set) var isSending = false
    /// Crește la fiecare răspuns primit, ca ecranul să recitească limita.
    private(set) var usageVersion = 0
    /// Se schimbă când acordul e dat sau retras, ca ecranele să îl recitească.
    private var consentVersion = 0
    @ObservationIgnored private var ownerId: UUID?

    private init() {}

    /// Golește conversația dacă s-a schimbat contul.
    func bind(to userId: UUID?) {
        if ownerId != userId {
            ownerId = userId
            reset()
        }
    }

    func reset() {
        messages = [SherpaChatMessage(role: .assistant, content: SherpaText.greeting, isLocal: true)]
    }

    func hasConsent(userId: UUID) -> Bool {
        _ = consentVersion
        return SherpaConsent.isGiven(userId: userId)
    }

    func giveConsent(userId: UUID) {
        SherpaConsent.set(true, userId: userId)
        consentVersion += 1
    }

    /// Retrage acordul și șterge conversația de pe telefon.
    func revokeConsent(userId: UUID) {
        SherpaConsent.set(false, userId: userId)
        consentVersion += 1
        reset()
    }

    func send(_ rawText: String, userId: UUID?, isPro: Bool) async -> SherpaSendResult {
        let text = String(rawText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SherpaAPI.maxMessageChars))
        guard !text.isEmpty, !isSending else { return .failed }
        guard let userId else { return .notSignedIn }
        guard SherpaConsent.isGiven(userId: userId) else { return .consentRequired }
        if !isPro && SherpaUsage.remainingToday(userId: userId) <= 0 { return .limitReached }

        let history = messages
            .filter { !$0.isLocal }
            .suffix(SherpaAPI.maxHistory)
            .map { SherpaAPI.Turn(role: $0.role.rawValue, content: $0.content) }

        messages.append(SherpaChatMessage(role: .user, content: text))
        isSending = true
        defer { isSending = false }

        do {
            let reply = try await SherpaAPI.ask(text, conversation: Array(history))
            // Contul s-a schimbat sau acordul a fost retras: conversația a fost deja golită.
            guard ownerId == userId, SherpaConsent.isGiven(userId: userId) else { return .failed }
            messages.append(SherpaChatMessage(role: .assistant, content: reply.isEmpty ? SherpaText.empty : reply))
            if !isPro { SherpaUsage.recordUse(userId: userId) }
            usageVersion += 1
            return .replied
        } catch SherpaAPIError.unauthorized {
            messages.append(SherpaChatMessage(role: .assistant, content: "Sesiunea ta a expirat. Autentifică-te din nou ca să continuăm. 🔑", isLocal: true))
            return .notSignedIn
        } catch {
            print("[Sherpa] request failed: \(error)")
            messages.append(SherpaChatMessage(role: .assistant, content: SherpaText.offline, isLocal: true))
            return .failed
        }
    }
}

enum SherpaAPIError: Error {
    case unauthorized
    case server(String)
}

/// Contractul funcției edge `sherpa-ai`:
/// cerere `{ user_text, conversation: [{role, content}], page?, client? }`,
/// răspuns `{ ok, reply, conversation }` sau `{ error }`.
enum SherpaAPI {
    static let maxMessageChars = 1500
    static let maxHistory = 20

    struct Turn: Encodable {
        let role: String
        let content: String
    }

    private struct Body: Encodable {
        let userText: String
        let conversation: [Turn]
        let page: String
        /// Spune serverului să răspundă cu ecranele aplicației iOS, nu cu cele de pe site.
        let client = "ios"

        enum CodingKeys: String, CodingKey {
            case userText = "user_text"
            case conversation
            case page
            case client
        }
    }

    private struct Reply: Decodable {
        let ok: Bool?
        let reply: String?
        let error: String?
    }

    static func ask(_ text: String, conversation: [Turn]) async throws -> String {
        do {
            let reply: Reply = try await supabase.functions.invoke(
                "sherpa-ai",
                // `page` e folosit doar pentru context; aplicația iOS nu are rute web.
                options: FunctionInvokeOptions(body: Body(userText: text, conversation: conversation, page: "/ios")),
                decoder: AlporaJSON.decoder
            )
            if let error = reply.error { throw SherpaAPIError.server(error) }
            return (reply.reply ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        } catch FunctionsError.httpError(let code, let data) {
            if code == 401 { throw SherpaAPIError.unauthorized }
            let reply = try? AlporaJSON.decoder.decode(Reply.self, from: data)
            throw SherpaAPIError.server(reply?.error ?? "HTTP \(code)")
        }
    }
}
