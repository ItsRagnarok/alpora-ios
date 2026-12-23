import Foundation
import UIKit
import AuthenticationServices

/// "Continuă cu Google" through alpora.ro: Google posts an id_token to
/// `https://alpora.ro/api/auth/google`, which hands it back to the app. Supabase's
/// own OAuth flow would show its project address on Google's screen instead.
/// Same flow as `src/lib/google-auth.ts` on the web.
@MainActor
final class GoogleSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleSignIn()

    private static let clientID = "313052736792-4hleq8lu9947a48mu4bjd72o0o3nflte.apps.googleusercontent.com"
    private static let failure = AuthServiceError.message("Autentificarea cu Google nu s-a terminat. Încearcă din nou.")

    /// Kept alive while Google's sheet is open.
    private var session: ASWebAuthenticationSession?

    /// `rawNonce` never leaves the device before the exchange with Supabase, so an
    /// intercepted id_token is useless without it.
    func idToken() async throws -> (token: String, rawNonce: String) {
        let nonce = AuthNonce.random()
        let state = "ios." + AuthNonce.sha256(AuthNonce.random())

        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        url.queryItems = [
            URLQueryItem(name: "client_id", value: Self.clientID),
            URLQueryItem(name: "redirect_uri", value: "https://alpora.ro/api/auth/google"),
            URLQueryItem(name: "response_type", value: "id_token"),
            URLQueryItem(name: "response_mode", value: "form_post"),
            URLQueryItem(name: "scope", value: "openid email profile"),
            URLQueryItem(name: "nonce", value: AuthNonce.sha256(nonce)),
            URLQueryItem(name: "state", value: state)
        ]

        let callback = try await open(url.url!)
        var answer = URLComponents()
        answer.percentEncodedQuery = callback.fragment(percentEncoded: true)
        let fields = Dictionary((answer.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        guard fields["google_state"] == state else { throw Self.failure }
        if fields["google_error"] == "access_denied" { throw CancellationError() }
        guard let token = fields["google_id_token"], !token.isEmpty else { throw Self.failure }
        return (token, nonce)
    }

    private func open(_ url: URL) async throws -> URL {
        defer { session = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: Config.oauthRedirect.scheme) { @Sendable callback, error in
                if let callback {
                    continuation.resume(returning: callback)
                } else {
                    continuation.resume(throwing: error ?? ASWebAuthenticationSessionError(.canceledLogin))
                }
            }
            session.presentationContextProvider = self
            self.session = session
            // When start() fails it also calls the completion handler with the error.
            session.start()
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first ?? ASPresentationAnchor()
    }
}
