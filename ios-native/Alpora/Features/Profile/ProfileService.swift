import Foundation
import Supabase

/// `profiles.experience_level` values and their Romanian labels.
enum ProfileExperienceLevel: String, CaseIterable, Identifiable {
    case beginner, intermediate, advanced, expert
    var id: String { rawValue }
    var label: String {
        switch self {
        case .beginner: return "Începător"
        case .intermediate: return "Intermediar"
        case .advanced: return "Avansat"
        case .expert: return "Expert"
        }
    }
    static func label(for raw: String?) -> String? {
        raw.flatMap(ProfileExperienceLevel.init(rawValue:))?.label
    }
}

/// Romanian counties, same list as `src/lib/counties.ts`.
enum ProfileCounties {
    static let all: [String] = [
        "Alba", "Arad", "Argeș", "Bacău", "Bihor", "Bistrița-Năsăud", "Botoșani", "Brașov", "Brăila",
        "Buzău", "Caraș-Severin", "Călărași", "Cluj", "Constanța", "Covasna", "Dâmbovița", "Dolj",
        "Galați", "Giurgiu", "Gorj", "Harghita", "Hunedoara", "Ialomița", "Iași", "Ilfov", "Maramureș",
        "Mehedinți", "Mureș", "Neamț", "Olt", "Prahova", "Satu Mare", "Sălaj", "Sibiu", "Suceava",
        "Teleorman", "Timiș", "Tulcea", "Vaslui", "Vâlcea", "Vrancea", "București",
    ]
}

/// Editable profile fields (the web "Editează profilul" sheet).
struct ProfileDraft: Equatable {
    var fullName = ""
    var city = ""
    var county = ""
    var phone = ""
    var bio = ""
    var experienceLevel: ProfileExperienceLevel = .beginner
    var favoriteMountains = ""

    init() {}

    init(profile: Profile?, phone: String?) {
        fullName = profile?.fullName ?? ""
        city = profile?.city ?? ""
        county = profile?.county ?? ""
        self.phone = phone ?? ""
        bio = profile?.bio ?? ""
        experienceLevel = profile?.experienceLevel.flatMap(ProfileExperienceLevel.init(rawValue:)) ?? .beginner
        favoriteMountains = profile?.favoriteMountains ?? ""
    }
}

/// The profile was anonymized, but nothing confirms that the login was removed.
struct ProfileDeletionIncompleteError: Error {
    let message = "Datele din profil au fost șterse, dar nu am putut confirma că și contul a fost închis. Verifică conexiunea, autentifică-te din nou dacă e nevoie și apasă iar „Șterge contul”. Dacă problema continuă, scrie-ne la info@alpora.ro."
}

/// Profile reads/writes and account actions, kept out of the views.
enum ProfileService {
    /// `Profile.columns` without `phone`: the `authenticated` role has no SELECT
    /// grant on `profiles.phone`, and asking for it makes the whole query fail
    /// with "permission denied". The own phone is read with `get_my_phone()`.
    static let readableColumns: String = Profile.columns
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { $0 != "phone" }
        .joined(separator: ",")

    static func fetchProfile(userId: UUID) async throws -> Profile? {
        let rows: [Profile] = try await supabase
            .from("profiles")
            .select(readableColumns)
            .eq("user_id", value: userId)
            .limit(1)
            .execute()
            .value
        return rows.first
    }

    /// The signed-in user's phone (RPC `get_my_phone`); nil when empty. It throws on
    /// error, so a failed request is never mistaken for "no phone saved".
    static func fetchMyPhone() async throws -> String? {
        let phone: String? = try await supabase.rpc("get_my_phone").execute().value
        let trimmed = phone?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Number of route check-ins ("Am fost aici"), RPC `user_checkin_count`.
    static func fetchCheckinCount(userId: UUID) async throws -> Int {
        struct Params: Encodable { let _user_id: UUID }
        let count: Int = try await supabase.rpc("user_checkin_count", params: Params(_user_id: userId)).execute().value
        return count
    }

    /// Same update as the web profile page, but only with the fields that differ
    /// from `original`. The phone is sent only when it was loaded (`phoneLoaded`).
    /// `returning: .minimal` matters: the default would select `*` back, which
    /// includes the unreadable `phone`.
    static func updateProfile(userId: UUID, draft: ProfileDraft, original: ProfileDraft, phoneLoaded: Bool) async throws {
        func nullable(_ s: String) -> AnyJSON {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? .null : .string(t)
        }
        func text(_ s: String) -> AnyJSON { .string(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        var values: [String: AnyJSON] = [:]
        if draft.fullName != original.fullName { values["full_name"] = text(draft.fullName) }
        if draft.city != original.city { values["city"] = text(draft.city) }
        if draft.county != original.county { values["county"] = nullable(draft.county) }
        if phoneLoaded && draft.phone != original.phone { values["phone"] = nullable(draft.phone) }
        if draft.bio != original.bio { values["bio"] = text(draft.bio) }
        if draft.experienceLevel != original.experienceLevel {
            values["experience_level"] = .string(draft.experienceLevel.rawValue)
        }
        if draft.favoriteMountains != original.favoriteMountains {
            values["favorite_mountains"] = nullable(draft.favoriteMountains)
        }
        guard !values.isEmpty else { return }
        try await supabase
            .from("profiles")
            .update(values, returning: .minimal)
            .eq("user_id", value: userId)
            .execute()
    }

    /// Account deletion (GDPR / App Store 5.1.1(v)), same steps the website runs:
    /// 1. RPC `anonymize_my_account()` scrubs the profile, sets `deleted_at`
    ///    (a trigger then purges emergency contacts, GPS shares, push tokens…)
    ///    and deletes the member's posts, comments, scores and roles.
    /// 2. Edge function `delete-account` removes what needs the service role: storage
    ///    files, subscriptions, Sign in with Apple access and the login itself.
    /// The account counts as deleted only after a 2xx from step 2. Both steps can be
    /// run again after a failure. The caller signs out afterwards.
    ///
    /// Returns true when Alpora may still be listed under Sign in with Apple.
    static func deleteAccount(appleAuthorizationCode: String?, hasAppleIdentity: Bool) async throws -> Bool {
        struct Body: Encodable { let appleAuthorizationCode: String? }
        struct Reply: Decodable { let ok: Bool?; let appleRevoked: Bool? }

        try await supabase.rpc("anonymize_my_account").execute()
        do {
            let reply: Reply = try await supabase.functions.invoke(
                "delete-account",
                options: FunctionInvokeOptions(
                    body: Body(appleAuthorizationCode: appleAuthorizationCode),
                    timeoutInterval: 120
                ),
                decoder: AlporaJSON.decoder
            )
            return hasAppleIdentity && reply.appleRevoked != true
        } catch {
            print("[Profile] delete-account failed: \(error)")
            // The answer may have been lost after the server finished the job.
            // A 401 is a real answer: the session had already ended before the request.
            var answerLost = true
            if case FunctionsError.httpError(let code, _) = error, code == 401 { answerLost = false }
            guard await loginWasRemoved(answerLost: answerLost) else { throw ProfileDeletionIncompleteError() }
            return hasAppleIdentity
        }
    }

    /// True only when the server says this login no longer exists. An account kept as an
    /// anonymous placeholder still exists, but its sessions were deleted: that counts only
    /// when the session was valid until the lost answer (`answerLost`).
    private static func loginWasRemoved(answerLost: Bool) async -> Bool {
        do {
            _ = try await supabase.auth.user()
            return false
        } catch let error as AuthError {
            return error.errorCode == .userNotFound || (answerLost && error.errorCode == .sessionNotFound)
        } catch {
            return false
        }
    }

    /// The check after a failed deletion can end the session on this phone.
    static var hasSession: Bool { supabase.auth.currentSession != nil }

    /// True when the account can sign in with Apple.
    static func hasAppleIdentity(_ user: User?) async -> Bool {
        var identities = user?.identities ?? []
        if identities.isEmpty { identities = (try? await supabase.auth.user())?.identities ?? [] }
        return identities.contains { $0.provider == "apple" }
    }

    /// Romanian message for a profile error.
    static func message(for error: Error, fallback: String) -> String {
        if let e = error as? ProfileDeletionIncompleteError { return e.message }
        if let e = error as? PostgrestError {
            let m = e.message
            if m.range(of: "[ăâîșțĂÂÎȘȚ]", options: .regularExpression) != nil { return m }
            if e.code == "42501" { return "Nu ai permisiunea pentru această acțiune." }
            return fallback
        }
        if error is URLError { return "Nu ai conexiune la internet. Încearcă din nou." }
        return fallback
    }

    /// Points-based level, same curve as `src/lib/level.ts` (250 points per level).
    static func level(forScore score: Int) -> (level: Int, progress: Double, pointsToNext: Int) {
        let perLevel = 250
        let s = max(0, score)
        let into = s % perLevel
        return (s / perLevel + 1, Double(into) / Double(perLevel), perLevel - into)
    }
}

/// Resolves `profiles.avatar_url` into a displayable URL. The column holds either
/// a full URL (Google / OAuth photo) or a path in the private `avatars` bucket
/// that must be signed, exactly like `src/lib/avatar.ts`.
actor ProfileAvatarCache {
    static let shared = ProfileAvatarCache()
    private var cache: [String: (url: URL, expires: Date)] = [:]

    func url(for path: String?) async -> URL? {
        guard let path, !path.isEmpty else { return nil }
        let lower = path.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return URL(string: path) }
        if let hit = cache[path], hit.expires > Date().addingTimeInterval(60) { return hit.url }
        do {
            let url = try await supabase.storage
                .from("avatars")
                .createSignedURL(
                    path: path,
                    expiresIn: 3600,
                    transform: TransformOptions(width: 256, height: 256, resize: .contain, quality: 80)
                )
            cache[path] = (url, Date().addingTimeInterval(3600))
            return url
        } catch {
            return nil
        }
    }
}
