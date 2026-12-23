import SwiftUI
import StoreKit
import UserNotifications

/// Settings: notifications, subscription, legal links, sign out, delete account.
struct ProfileSettingsView: View {
    /// Called after a complete deletion; true when Alpora may still be listed
    /// under Sign in with Apple.
    let onAccountDeleted: (Bool) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var notificationStatus: UNAuthorizationStatus?
    @State private var webLink: ProfileWebLink?
    @State private var showSignOutConfirm = false
    @State private var isSigningOut = false
    @State private var showDeleteStep1 = false
    @State private var showDeleteStep2 = false
    @State private var deleteConfirmText = ""
    @State private var isDeleting = false
    @State private var errorMessage: String?
    @State private var hasAppleLogin = false
    @State private var showSherpaConsent = false

    private static let deleteWord = "ȘTERGE"

    var body: some View {
        List {
            notificationsSection
            subscriptionSection
            sherpaSection
            communitySection
            infoSection
            accountSection
            dangerSection
            Section {
                EmptyView()
            } footer: {
                Text(versionText)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Setări")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(isDeleting)
        .overlay {
            if isDeleting {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    ProgressView("Se șterge contul…")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        }
        .task {
            await refreshNotificationStatus()
            hasAppleLogin = await ProfileService.hasAppleIdentity(appState.session?.user)
        }
        .sheet(isPresented: $showSherpaConsent) {
            if let uid = appState.userId {
                SherpaConsentSheet { SherpaSession.shared.giveConsent(userId: uid) }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshNotificationStatus() } }
        }
        .sheet(item: $webLink) { link in
            ProfileSafariView(url: link.url).ignoresSafeArea()
        }
        .confirmationDialog("Te deconectezi?", isPresented: $showSignOutConfirm, titleVisibility: .visible) {
            Button("Deconectare", role: .destructive) {
                Task {
                    isSigningOut = true
                    await appState.signOut()
                    isSigningOut = false
                }
            }
            Button("Anulează", role: .cancel) {}
        } message: {
            Text(EmergencyLocationManager.shared.emergencyShareId == nil
                ? "Dacă ai o locație live pornită, se oprește. Traseele descărcate offline rămân pe telefon."
                : "SOS-ul tău e activ! Dacă te deconectezi, contactele de urgență nu îți mai văd locația.")
        }
        .alert("Ștergi contul?", isPresented: $showDeleteStep1) {
            Button("Continuă", role: .destructive) {
                deleteConfirmText = ""
                showDeleteStep2 = true
            }
            Button("Anulează", role: .cancel) {}
        } message: {
            Text("Profilul, postările, comentariile, punctele, contactele de urgență și istoricul locațiilor tale vor fi șterse definitiv. Expedițiile viitoare la care s-au înscris alți membri se anulează. Acțiunea nu poate fi anulată.")
        }
        .alert("Confirmare finală", isPresented: $showDeleteStep2) {
            TextField(Self.deleteWord, text: $deleteConfirmText)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Button("Șterge definitiv", role: .destructive, action: deleteAccount)
            Button("Anulează", role: .cancel) {}
        } message: {
            Text("Scrie \(Self.deleteWord) ca să confirmi ștergerea contului."
                 + (hasAppleLogin ? " Apple îți va cere apoi o confirmare, ca să retragem accesul Alpora la contul tău Apple. Contul Alpora se șterge și dacă anulezi confirmarea Apple." : ""))
        }
        .alert(
            "A apărut o problemă",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: Sections

    private var notificationsSection: some View {
        Section {
            HStack {
                Label("Notificări", systemImage: "bell.badge")
                Spacer()
                Text(notificationStatusText)
                    .foregroundStyle(.secondary)
            }
            switch notificationStatus {
            case .notDetermined?:
                Button("Activează notificările") {
                    Task {
                        await PushRegistration.shared.requestPermission()
                        await PushRegistration.shared.saveIfPossible()
                        await refreshNotificationStatus()
                    }
                }
            case .denied?:
                Button("Deschide Setările iPhone") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            case .some:
                Button("Setări notificări în iPhone") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            case nil:
                EmptyView()
            }
        } footer: {
            Text("Permite notificările ca să le poți primi pe cele legate de prieteni și de contul tău. Pot întârzia sau pot lipsi, așa că nu te baza pe ele într-o urgență: sună la 112.")
        }
    }

    private var subscriptionSection: some View {
        Section {
            if appState.isPro {
                HStack {
                    Label("Alpora Pro", systemImage: "crown.fill")
                        .foregroundStyle(Brand.pro)
                    Spacer()
                    Text("Activ").foregroundStyle(.secondary)
                }
            } else if appState.isProUnknown {
                HStack {
                    Label("Alpora Pro", systemImage: "crown.fill")
                        .foregroundStyle(Brand.pro)
                    Spacer()
                    Button("Verifică din nou") { Task { await appState.refreshProfile() } }
                }
            } else {
                Button {
                    appState.showPaywall = true
                } label: {
                    Label("Treci la Alpora Pro", systemImage: "crown.fill")
                        .foregroundStyle(Brand.pro)
                }
            }
            Button {
                Task { await manageSubscriptions() }
            } label: {
                Label("Gestionează abonamentul", systemImage: "creditcard")
            }
        } header: {
            Text("Abonament")
        }
    }

    private var sherpaSection: some View {
        Section {
            if let uid = appState.userId, SherpaSession.shared.hasConsent(userId: uid) {
                Button("Retrage acordul pentru Sherpa AI", role: .destructive) {
                    SherpaSession.shared.revokeConsent(userId: uid)
                }
            } else {
                Button("Vezi și acceptă condițiile Sherpa AI") { showSherpaConsent = true }
            }
        } header: {
            Text("Sherpa AI")
        } footer: {
            Text("Sherpa este asistentul AI al Alpora. Mesajele tale, conversația curentă și prenumele sunt procesate de furnizorul nostru de servicii AI, Anthropic. Fără acordul tău nu trimitem nimic.")
        }
    }

    private var communitySection: some View {
        Section("Comunitate") {
            NavigationLink {
                ModerationBlockedUsersView()
            } label: {
                Label("Utilizatori blocați", systemImage: "person.crop.circle.badge.xmark")
            }
            Button { webLink = .rules } label: {
                Label("Regulile comunității", systemImage: "text.badge.checkmark")
            }
        }
    }

    private var infoSection: some View {
        Section("Informații") {
            Button { webLink = .terms } label: {
                Label("Termeni și condiții", systemImage: "doc.text")
            }
            Button { webLink = .privacy } label: {
                Label("Politica de confidențialitate", systemImage: "hand.raised")
            }
            Button {
                // No mail app: the contact page.
                openURL(ProfileContact.mail) { opened in if !opened { webLink = .contact } }
            } label: {
                Label("Contact și suport", systemImage: "envelope")
            }
        }
    }

    private var accountSection: some View {
        Section {
            if let email = appState.email {
                HStack {
                    Label("Email", systemImage: "at")
                    Spacer()
                    Text(email)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Button {
                showSignOutConfirm = true
            } label: {
                HStack {
                    Label("Deconectare", systemImage: "rectangle.portrait.and.arrow.right")
                    if isSigningOut { Spacer(); ProgressView() }
                }
            }
            .disabled(isSigningOut)
        } header: {
            Text("Cont")
        }
    }

    private var dangerSection: some View {
        Section {
            Button(role: .destructive) {
                showDeleteStep1 = true
            } label: {
                Label("Șterge contul", systemImage: "trash")
                    .foregroundStyle(Brand.danger)
            }
        } footer: {
            Text("Ștergerea îți elimină datele personale din Alpora. Dacă ai un abonament Pro prin App Store, anulează-l separat din „Gestionează abonamentul”.")
        }
    }

    // MARK: Helpers

    private var notificationStatusText: String {
        switch notificationStatus {
        case .authorized?, .provisional?, .ephemeral?: return "Activate"
        case .denied?: return "Oprite"
        case .notDetermined?: return "Neconfigurate"
        default: return ""
        }
    }

    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return "Alpora \(version) (\(build))"
    }

    private func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationStatus = settings.authorizationStatus
    }

    private func manageSubscriptions() async {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard let scene else {
            errorMessage = "Nu am putut deschide abonamentele. Încearcă din nou."
            return
        }
        do {
            try await AppStore.showManageSubscriptions(in: scene)
        } catch {
            errorMessage = "Nu am putut deschide abonamentele App Store. Le găsești și în Setări › numele tău › Abonamente."
        }
    }

    private func deleteAccount() {
        let typed = deleteConfirmText.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let accepted = [Self.deleteWord, "STERGE"]
        guard accepted.contains(typed) else {
            errorMessage = "Nu ai scris \(Self.deleteWord), așa că nu am șters contul."
            return
        }
        let user = appState.session?.user
        isDeleting = true
        Task {
            do {
                // A fresh code lets the server revoke the Apple login. If the user
                // cancels or Apple fails, the deletion continues without it.
                let hasApple = await ProfileService.hasAppleIdentity(user)
                var appleCode: String?
                if hasApple { appleCode = await AuthAppleReauthorizer.shared.authorizationCode() }
                let appleAccessRemains = try await ProfileService.deleteAccount(
                    appleAuthorizationCode: appleCode,
                    hasAppleIdentity: hasApple
                )
                if let uid = user?.id { SherpaSession.shared.revokeConsent(userId: uid) }
                await appState.signOut()
                isDeleting = false
                onAccountDeleted(appleAccessRemains)
            } catch {
                isDeleting = false
                let message = ProfileService.message(for: error, fallback: "Ștergerea contului a eșuat. Verifică conexiunea și încearcă din nou.")
                // Without a session this screen closes, so the message goes over the whole app.
                if ProfileService.hasSession { errorMessage = message } else { appState.alertMessage = message }
            }
        }
    }
}
