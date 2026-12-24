import SwiftUI

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase

    private var showsAlert: Binding<Bool> {
        Binding(get: { appState.alertMessage != nil }, set: { if !$0 { appState.alertMessage = nil } })
    }

    var body: some View {
        @Bindable var appState = appState
        TabView(selection: $appState.selectedTab) {
            RoutesHomeView()
                .tabItem { Label("Trasee", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                .tag(AppTab.routes)
            MapHomeView()
                .tabItem { Label("Hartă", systemImage: "map") }
                .tag(AppTab.map)
            ConditionsHomeView()
                .tabItem { Label("Condiții", systemImage: "cloud.snow") }
                .tag(AppTab.conditions)
            CommunityHomeView()
                .tabItem { Label("Comunitate", systemImage: "person.3") }
                .tag(AppTab.community)
            ProfileHomeView()
                .tabItem { Label("Profil", systemImage: "person.crop.circle") }
                .tag(AppTab.profile)
        }
        .sheet(isPresented: $appState.showAuth) { AuthView().authNoticeBanner() }
        .sheet(isPresented: $appState.showPaywall) { PaywallView() }
        .fullScreenCover(isPresented: $appState.showEmergency) { EmergencyHomeView() }
        .alert("Alpora", isPresented: showsAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(appState.alertMessage ?? "")
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { appState.appBecameActive() }
        }
        #if DEBUG
        .task {
            // `-AlporaPaywall YES`: opens the Pro screen for the CI screenshots.
            if UserDefaults.standard.bool(forKey: "AlporaPaywall") { appState.showPaywall = true }
        }
        .modifier(CaptureForms())
        #endif
        .task(id: appState.userId) {
            // The session was just loaded or changed: check the live shares with the server.
            if appState.userId != nil { await EmergencyLocationManager.shared.resumeActiveSessions() }
        }
        .onChange(of: appState.isSignedIn) { _, signedIn in
            if signedIn {
                appState.showAuth = false
                Task {
                    await PushRegistration.shared.requestPermission()
                    await PushRegistration.shared.saveIfPossible()
                    await ProStore.shared.syncWithServer()
                }
            }
        }
    }
}

/// Shows `AppState.authNotice` above the sign-in screen until it is closed.
private struct AuthNoticeBanner: ViewModifier {
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if let notice = appState.authNotice {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "envelope.badge")
                        Text(notice)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            appState.authNotice = nil
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("Închide mesajul")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(14)
                    .background(Brand.primary)
                }
            }
            .onDisappear { appState.authNotice = nil }
    }
}

extension View {
    func authNoticeBanner() -> some View { modifier(AuthNoticeBanner()) }
}

/// Red SOS button that opens the emergency screen. Put it in toolbars/overlays.
struct SOSButton: View {
    @Environment(AppState.self) private var appState
    var body: some View {
        Button {
            appState.showEmergency = true
        } label: {
            Text("SOS")
                .font(.caption.weight(.heavy))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Brand.danger, in: Capsule())
                .foregroundStyle(.white)
        }
        .accessibilityLabel("Urgență")
    }
}

#if DEBUG
/// `-AlporaForm stay|guide|expedition|admin|postari|postare-noua`: opens a screen with sample data for the CI screenshots.
private struct CaptureForms: ViewModifier {
    @State private var form = UserDefaults.standard.string(forKey: "AlporaForm")

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { form != nil }, set: { if !$0 { form = nil } })) {
            switch form {
            case "stay":
                BookingSheet(item: .stay(StayPartner(id: UUID(), name: "Cabana Exemplu", pricePerNightCents: 25_000)))
            case "guide":
                BookingSheet(item: .guide(GuideService(id: UUID(), title: "Tură exemplu", priceCents: 40_000, maxParticipants: 8)))
            case "admin":
                NavigationStack { AdminHomeView(sample: .sample()) }
            case "postari":
                PostsSampleView()
            case "postare-noua":
                PostEditorView(userId: UUID()) { _ in }
            default:
                ExpeditionEditorView { _ in }
            }
        }
    }
}
#endif
