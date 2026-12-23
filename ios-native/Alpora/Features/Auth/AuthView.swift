import SwiftUI
import AuthenticationServices

/// Sign-in / sign-up / password reset. Presented as a sheet by RootView when
/// `appState.showAuth` is true; RootView closes it as soon as a session exists.
struct AuthView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private enum Mode { case login, signup, forgot }
    private enum Field: Hashable { case name, email, password }

    @State private var mode: Mode = .login
    @State private var fullName = ""
    @State private var email = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var acceptedTerms = false

    @State private var isWorking = false
    @State private var isGoogleWorking = false
    @State private var errorMessage: String?
    @State private var infoMessage: String?
    @State private var currentNonce: String?
    @FocusState private var focused: Field?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    header

                    if mode != .forgot {
                        socialButtons
                        divider
                    }

                    form

                    messages

                    Button(action: submit) {
                        ZStack {
                            Text(ctaTitle).opacity(isWorking ? 0 : 1)
                            if isWorking { ProgressView().tint(.white) }
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(isBusy)

                    footer
                }
                .padding(.horizontal, 22)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(UIColor.systemBackground))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Închide") { dismiss() }
                }
            }
            .animation(.snappy, value: mode)
            .onChange(of: mode) { _, _ in
                errorMessage = nil
            }
            .interactiveDismissDisabled(isBusy)
        }
        .opensWebLinksInApp()
    }

    // MARK: Sections

    private var header: some View {
        VStack(spacing: 10) {
            Image("AlporaLogo")
                .resizable()
                .scaledToFit()
                .frame(height: 64)
                .accessibilityLabel("Alpora")
            Text(title)
                .font(.title.bold())
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 4)
    }

    private var socialButtons: some View {
        VStack(spacing: 12) {
            SignInWithAppleButton(mode == .signup ? .signUp : .continue) { request in
                let nonce = AuthNonce.random()
                currentNonce = nonce
                request.requestedScopes = [.fullName, .email]
                request.nonce = AuthNonce.sha256(nonce)
            } onCompletion: { result in
                handleApple(result)
            }
            .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
            .frame(height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .disabled(isBusy)
            .id(colorScheme) // re-render the UIKit-backed button when the style changes

            Button(action: signInWithGoogle) {
                HStack(spacing: 10) {
                    if isGoogleWorking {
                        ProgressView()
                    } else {
                        AuthGoogleMark()
                        Text(mode == .signup ? "Creează cont cu Google" : "Continuă cu Google")
                            .font(.headline)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .foregroundStyle(.primary)
                .background(Color(UIColor.systemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color(UIColor.separator), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(isBusy)

            // Apple și Google pot crea contul și din „Autentificare”, deci textul apare mereu.
            Text("Continuând, ești de acord cu [Termenii](https://alpora.ro/info/termeni?app=ios) și [Politica de Confidențialitate](https://alpora.ro/info/confidentialitate?app=ios).")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .tint(Brand.primary)
                .multilineTextAlignment(.center)
        }
    }

    private var divider: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Color(UIColor.separator)).frame(height: 1)
            Text(mode == .signup ? "sau creează cont cu email" : "sau continuă cu email")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .fixedSize()
            Rectangle().fill(Color(UIColor.separator)).frame(height: 1)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            if mode == .signup {
                AuthFieldLabel("Nume complet")
                TextField("Ex.: Andrei Popescu", text: $fullName)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.next)
                    .focused($focused, equals: .name)
                    .onSubmit { focused = .email }
                    .modifier(AuthFieldStyle())
            }

            AuthFieldLabel("Email")
            TextField("nume@exemplu.ro", text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(mode == .forgot ? .send : .next)
                .focused($focused, equals: .email)
                .onSubmit {
                    if mode == .forgot { submit() } else { focused = .password }
                }
                .modifier(AuthFieldStyle())

            if mode != .forgot {
                HStack {
                    AuthFieldLabel("Parolă")
                    Spacer()
                    if mode == .login {
                        Button("Ai uitat parola?") {
                            infoMessage = nil
                            mode = .forgot
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.primary)
                    }
                }
                HStack(spacing: 8) {
                    Group {
                        if showPassword {
                            TextField("Minimum 6 caractere", text: $password)
                        } else {
                            SecureField("Minimum 6 caractere", text: $password)
                        }
                    }
                    .textContentType(mode == .signup ? .newPassword : .password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focused, equals: .password)
                    .onSubmit(submit)

                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(showPassword ? "Ascunde parola" : "Arată parola")
                }
                .modifier(AuthFieldStyle())
            }

            if mode == .signup {
                HStack(alignment: .top, spacing: 10) {
                    Button {
                        acceptedTerms.toggle()
                    } label: {
                        Image(systemName: acceptedTerms ? "checkmark.square.fill" : "square")
                            .font(.title3)
                            .foregroundStyle(acceptedTerms ? Brand.primary : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Accept Termenii și Politica de Confidențialitate")
                    .accessibilityValue(acceptedTerms ? "bifat" : "nebifat")

                    Text("Sunt de acord cu [Termenii și Condițiile](https://alpora.ro/info/termeni?app=ios) și [Politica de Confidențialitate](https://alpora.ro/info/confidentialitate?app=ios).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .tint(Brand.primary)
                }
                .padding(.top, 6)
            }
        }
    }

    @ViewBuilder
    private var messages: some View {
        if let errorMessage {
            AuthMessageBanner(text: errorMessage, systemImage: "exclamationmark.triangle.fill", color: Brand.danger)
        }
        if let infoMessage {
            AuthMessageBanner(text: infoMessage, systemImage: "envelope.badge.fill", color: Brand.success)
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            switch mode {
            case .login:
                Text("Nu ai cont?").foregroundStyle(.secondary)
                Button("Înregistrează-te") { infoMessage = nil; mode = .signup }
                    .fontWeight(.semibold)
            case .signup:
                Text("Ai deja cont?").foregroundStyle(.secondary)
                Button("Autentifică-te") { infoMessage = nil; mode = .login }
                    .fontWeight(.semibold)
            case .forgot:
                Button("Înapoi la autentificare") { mode = .login }
                    .fontWeight(.semibold)
            }
        }
        .font(.subheadline)
        .tint(Brand.primary)
    }

    // MARK: Texts

    private var title: String {
        switch mode {
        case .login: return "Bine ai revenit"
        case .signup: return "Creează-ți contul"
        case .forgot: return "Resetează parola"
        }
    }

    private var subtitle: String {
        switch mode {
        case .login: return "Autentifică-te pentru a-ți continua aventura."
        case .signup: return "Alătură-te comunității outdoor din România."
        case .forgot: return "Îți trimitem un link de resetare pe email."
        }
    }

    private var ctaTitle: String {
        switch mode {
        case .login: return "Autentificare"
        case .signup: return "Creează cont"
        case .forgot: return "Trimite linkul"
        }
    }

    private var isBusy: Bool { isWorking || isGoogleWorking }

    // MARK: Actions

    private func submit() {
        guard !isBusy else { return }
        errorMessage = nil
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanEmail.contains("@"), cleanEmail.contains(".") else {
            errorMessage = "Introdu o adresă de email validă."
            return
        }
        if mode != .forgot && password.count < 6 {
            errorMessage = "Parola trebuie să aibă cel puțin 6 caractere."
            return
        }
        if mode == .signup {
            if fullName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errorMessage = "Te rugăm să introduci numele complet."
                return
            }
            if !acceptedTerms {
                errorMessage = "Trebuie să accepți Termenii și Politica de Confidențialitate."
                return
            }
        }

        focused = nil
        isWorking = true
        let currentMode = mode
        let currentName = fullName
        let currentPassword = password
        Task {
            defer { isWorking = false }
            do {
                switch currentMode {
                case .login:
                    try await AuthService.signIn(email: cleanEmail, password: currentPassword)
                case .signup:
                    let outcome = try await AuthService.signUp(fullName: currentName, email: cleanEmail, password: currentPassword)
                    if case .needsEmailConfirmation = outcome {
                        infoMessage = "Bun venit în Alpora! Ți-am trimis un email de confirmare la \(cleanEmail). Deschide linkul de pe acest iPhone ca să intri direct în aplicație."
                        password = ""
                        mode = .login
                    }
                case .forgot:
                    try await AuthService.sendPasswordReset(email: cleanEmail)
                    infoMessage = "Linkul de resetare a fost trimis. Verifică emailul, setează parola nouă și apoi autentifică-te aici."
                    mode = .login
                }
            } catch {
                errorMessage = AuthService.message(for: error)
            }
        }
    }

    private func handleApple(_ result: Result<ASAuthorization, Error>) {
        errorMessage = nil
        switch result {
        case .failure(let error):
            if !AuthService.isCancellation(error) {
                errorMessage = AuthService.message(for: error)
            }
        case .success(let authorization):
            guard
                let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                let tokenData = credential.identityToken,
                let idToken = String(data: tokenData, encoding: .utf8),
                let nonce = currentNonce
            else {
                errorMessage = "Apple nu a trimis datele de autentificare. Încearcă din nou."
                return
            }
            let name = credential.fullName
            isWorking = true
            // Unstructured task: it must keep running after RootView closes this sheet
            // (that happens as soon as the session appears, before the name is saved).
            Task {
                defer { isWorking = false }
                do {
                    try await AuthService.signInWithApple(idToken: idToken, rawNonce: nonce, fullName: name)
                    await appState.refreshProfile()
                } catch {
                    errorMessage = AuthService.message(for: error)
                }
            }
        }
    }

    private func signInWithGoogle() {
        guard !isBusy else { return }
        errorMessage = nil
        isGoogleWorking = true
        Task {
            defer { isGoogleWorking = false }
            do {
                try await AuthService.signInWithGoogle()
            } catch {
                if !AuthService.isCancellation(error) {
                    errorMessage = AuthService.message(for: error)
                }
            }
        }
    }
}

// MARK: - Small building blocks

private struct AuthFieldLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.subheadline.weight(.semibold))
    }
}

private struct AuthFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14)
            .frame(height: 50)
            .background(Color(UIColor.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct AuthMessageBanner: View {
    let text: String
    let systemImage: String
    let color: Color
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.footnote)
        .foregroundStyle(color)
        .padding(12)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .transition(.opacity)
    }
}

/// Google "G" drawn with text (no third-party asset needed).
private struct AuthGoogleMark: View {
    var body: some View {
        Text("G")
            .font(.system(size: 20, weight: .bold, design: .rounded))
            .foregroundStyle(
                LinearGradient(
                    colors: [Color(UIColor(hex: 0x4285F4)), Color(UIColor(hex: 0xEA4335)),
                             Color(UIColor(hex: 0xFBBC05)), Color(UIColor(hex: 0x34A853))],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
            .accessibilityHidden(true)
    }
}
