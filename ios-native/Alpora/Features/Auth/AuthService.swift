import Foundation
import UIKit
import CryptoKit
import AuthenticationServices
import Supabase

/// Every sign-in / sign-up call of the app, kept out of the views.
/// Mirrors `src/routes/auth.tsx` and `src/lib/native-oauth.ts` from the web app.
enum AuthService {
    /// Where the password-reset email sends the user (web page, implicit flow).
    static let resetPasswordRedirect = URL(string: "https://alpora.ro/reset-password")!

    enum SignUpOutcome {
        /// The account exists and the user is already signed in.
        case signedIn
        /// The account was created but the email must be confirmed first.
        case needsEmailConfirmation
    }

    // MARK: Apple

    /// Signs in with the identity token from Sign in with Apple.
    /// `rawNonce` is the un-hashed nonce whose SHA256 was put on the Apple request.
    /// Apple only sends the user's name on the very first authorization, so it is
    /// saved right away (auth metadata + `profiles.full_name` when still empty).
    static func signInWithApple(idToken: String, rawNonce: String, fullName: PersonNameComponents?) async throws {
        let session = try await supabase.auth.signInWithIdToken(
            credentials: OpenIDConnectCredentials(provider: .apple, idToken: idToken, nonce: rawNonce)
        )
        guard let name = formattedName(fullName) else { return }
        // Best effort: a failure here must not undo a successful sign-in.
        do {
            _ = try await supabase.auth.update(user: UserAttributes(data: ["full_name": .string(name)]))
        } catch {
            print("[Auth] Apple name metadata update failed: \(error)")
        }
        do {
            try await supabase
                .from("profiles")
                .update(["full_name": AnyJSON.string(name)], returning: .minimal)
                .eq("user_id", value: session.user.id)
                .eq("full_name", value: "")
                .execute()
        } catch {
            print("[Auth] Apple name profile update failed: \(error)")
        }
    }

    private static func formattedName(_ components: PersonNameComponents?) -> String? {
        guard let components else { return nil }
        let parts = [components.givenName, components.middleName, components.familyName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let name = parts.joined(separator: " ")
        return name.isEmpty ? nil : name
    }

    // MARK: Google

    /// Google refuses embedded web views, so supabase-swift opens an
    /// `ASWebAuthenticationSession` and catches `ro.alpora.app://auth-callback` (PKCE).
    static func signInWithGoogle() async throws {
        _ = try await supabase.auth.signInWithOAuth(
            provider: .google,
            redirectTo: Config.oauthRedirect,
            configure: { _ in }
        )
    }

    // MARK: Email + password

    static func signIn(email: String, password: String) async throws {
        _ = try await supabase.auth.signIn(email: normalized(email), password: password)
    }

    /// Same metadata as the web signup: `full_name` and `terms_accepted_at`
    /// (the `handle_new_user` trigger copies both into `profiles`).
    /// The confirmation link comes back into the app (PKCE code exchanged by
    /// `AlporaApp.onOpenURL`); the email is confirmed server-side either way.
    static func signUp(fullName: String, email: String, password: String) async throws -> SignUpOutcome {
        let now = ISO8601DateFormatter().string(from: Date())
        let response = try await supabase.auth.signUp(
            email: normalized(email),
            password: password,
            data: [
                "full_name": .string(fullName.trimmingCharacters(in: .whitespacesAndNewlines)),
                "terms_accepted_at": .string(now),
            ],
            redirectTo: Config.oauthRedirect
        )
        switch response {
        case .session: return .signedIn
        case .user(let user):
            // For an email that already has an account the server sends no email and
            // returns a placeholder user with an empty identities list.
            if user.identities?.isEmpty == true {
                throw AuthServiceError.message("Există deja un cont cu acest email. Autentifică-te cu Google, Apple sau resetează parola.")
            }
            return .needsEmailConfirmation
        }
    }

    /// Sends the "reset password" email that opens https://alpora.ro/reset-password.
    ///
    /// Not `supabase.auth.resetPasswordForEmail`: this client runs the PKCE flow,
    /// so that call would attach a code challenge whose verifier lives only on
    /// this iPhone, and the web page (implicit flow) could never use the link.
    /// Calling GoTrue's `/recover` without a challenge gives the same link the
    /// website sends.
    static func sendPasswordReset(email: String) async throws {
        var components = URLComponents(
            url: Config.supabaseURL.appendingPathComponent("auth/v1/recover"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "redirect_to", value: resetPasswordRedirect.absoluteString)]
        guard let url = components?.url else { throw AuthServiceError.message("Nu am putut pregăti cererea.") }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Config.supabasePublishableKey, forHTTPHeaderField: "apikey")
        request.httpBody = try JSONEncoder().encode(["email": normalized(email)])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            struct Body: Decodable { let errorCode: String?; let msg: String?; let message: String? }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let body = try? decoder.decode(Body.self, from: data)
            if http.statusCode == 429 || body?.errorCode == "over_email_send_rate_limit" {
                throw AuthServiceError.message("Ai cerut prea multe emailuri într-un timp scurt. Încearcă din nou peste câteva minute.")
            }
            throw AuthServiceError.message(translate(raw: body?.msg ?? body?.message ?? "")
                ?? "Nu am putut trimite emailul de resetare. Încearcă din nou.")
        }
    }

    private static func normalized(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: Errors

    /// True when the user simply closed the Apple / Google sheet.
    static func isCancellation(_ error: Error) -> Bool {
        if let e = error as? ASAuthorizationError, e.code == .canceled { return true }
        if let e = error as? ASWebAuthenticationSessionError, e.code == .canceledLogin { return true }
        if error is CancellationError { return true }
        return false
    }

    /// Romanian message for any auth error.
    static func message(for error: Error) -> String {
        if let e = error as? AuthServiceError { return e.message }
        if let e = error as? AuthError {
            switch e.errorCode {
            case .invalidCredentials:
                return "Email sau parolă greșită."
            case .emailNotConfirmed:
                return "Contul nu e confirmat încă. Deschide linkul din emailul de confirmare."
            case .userAlreadyExists, .emailExists:
                return "Există deja un cont cu acest email. Autentifică-te sau resetează parola."
            case .weakPassword:
                return "Parola e prea slabă. Folosește cel puțin 6 caractere, cu litere și cifre."
            case .overEmailSendRateLimit:
                return "Ai cerut prea multe emailuri într-un timp scurt. Încearcă din nou peste câteva minute."
            case .overRequestRateLimit:
                return "Prea multe încercări. Așteaptă puțin și încearcă din nou."
            case .userBanned:
                return "Acest cont este suspendat sau a fost șters."
            case .signupDisabled:
                return "Crearea de conturi noi este oprită momentan."
            case .providerDisabled, .oauthProviderNotSupported, .emailProviderDisabled:
                return "Această metodă de autentificare nu este configurată. Contactează suportul."
            case .validationFailed:
                return translate(raw: e.message) ?? "Datele introduse nu sunt valide."
            case .samePassword:
                return "Parola nouă trebuie să fie diferită de cea veche."
            default:
                return translate(raw: e.message) ?? "Autentificarea a eșuat. Încearcă din nou."
            }
        }
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost:
                return "Nu ai conexiune la internet. Încearcă din nou când ai semnal."
            default:
                return "Problemă de conexiune. Încearcă din nou."
            }
        }
        if error is ASAuthorizationError {
            return "Autentificarea cu Apple a eșuat. Încearcă din nou."
        }
        if error is ASWebAuthenticationSessionError {
            return "Autentificarea cu Google a eșuat. Încearcă din nou."
        }
        return translate(raw: error.localizedDescription) ?? "Ceva nu a mers bine. Încearcă din nou."
    }

    /// Maps the most common English GoTrue messages; nil when unknown.
    private static func translate(raw: String) -> String? {
        let m = raw.lowercased()
        if m.isEmpty { return nil }
        if m.contains("invalid login credentials") { return "Email sau parolă greșită." }
        if m.contains("email not confirmed") { return "Contul nu e confirmat încă. Deschide linkul din emailul de confirmare." }
        if m.contains("already registered") || m.contains("already exists") {
            return "Există deja un cont cu acest email. Autentifică-te sau resetează parola."
        }
        if m.contains("password should be at least") || m.contains("password is too weak") || m.contains("weak password") {
            return "Parola trebuie să aibă cel puțin 6 caractere."
        }
        if m.contains("unable to validate email") || m.contains("invalid format") || m.contains("email address") && m.contains("invalid") {
            return "Adresa de email nu este validă."
        }
        if m.contains("rate limit") || m.contains("too many") {
            return "Prea multe încercări. Așteaptă puțin și încearcă din nou."
        }
        if m.contains("provider is not enabled") || m.contains("unsupported provider") {
            return "Această metodă de autentificare nu este configurată. Contactează suportul."
        }
        if m.contains("nonce") || m.contains("id token") || m.contains("id_token") {
            return "Apple nu a putut confirma identitatea. Încearcă din nou."
        }
        if m.contains("banned") { return "Acest cont este suspendat sau a fost șters." }
        if m.contains("network") || m.contains("offline") || m.contains("internet") {
            return "Nu ai conexiune la internet. Încearcă din nou când ai semnal."
        }
        return nil
    }
}

/// Asks Apple for a fresh authorization code, used only when the account is
/// deleted: the server exchanges it and revokes Alpora's Sign in with Apple access.
/// The code expires after about 5 minutes, so it can't be kept from sign-in.
@MainActor
final class AuthAppleReauthorizer: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    static let shared = AuthAppleReauthorizer()

    private var continuation: CheckedContinuation<String?, Never>?
    private var controller: ASAuthorizationController?

    /// nil when the user cancels or Apple fails; the caller must carry on anyway.
    func authorizationCode() async -> String? {
        guard continuation == nil else { return nil }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let controller = ASAuthorizationController(authorizationRequests: [ASAuthorizationAppleIDProvider().createRequest()])
            controller.delegate = self
            controller.presentationContextProvider = self
            self.controller = controller
            controller.performRequests()
        }
    }

    private func finish(_ code: String?) {
        continuation?.resume(returning: code)
        continuation = nil
        controller = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        let credential = authorization.credential as? ASAuthorizationAppleIDCredential
        finish(credential?.authorizationCode.flatMap { String(data: $0, encoding: .utf8) })
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        print("[Auth] Apple reauthorization failed: \(error)")
        finish(nil)
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first ?? ASPresentationAnchor()
    }
}

/// Validation / local errors raised by the auth flow, already in Romanian.
enum AuthServiceError: LocalizedError {
    case message(String)
    var message: String {
        switch self { case .message(let m): return m }
    }
    var errorDescription: String? { message }
}

/// Nonce helpers for Sign in with Apple: the SHA256 goes on the Apple request,
/// the raw value goes to Supabase, which checks they match.
enum AuthNonce {
    static func random(length: Int = 32) -> String {
        let charset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var result = ""
        result.reserveCapacity(length)
        var generator = SystemRandomNumberGenerator()
        while result.count < length {
            var byte: UInt8 = 0
            let status = SecRandomCopyBytes(kSecRandomDefault, 1, &byte)
            if status != errSecSuccess {
                byte = UInt8.random(in: 0...255, using: &generator)
            }
            // Rejection sampling keeps the distribution uniform.
            if Int(byte) < charset.count * (256 / charset.count) {
                result.append(charset[Int(byte) % charset.count])
            }
        }
        return result
    }

    static func sha256(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
