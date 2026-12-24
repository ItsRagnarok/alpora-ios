import SwiftUI

/// Chatul nativ cu Sherpa AI, ghidul Alpora.
///
/// Folosire: pune-l într-un `NavigationStack` (push sau sheet). Într-un sheet,
/// trimite `showsCloseButton: true`:
/// ```swift
/// .sheet(isPresented: $showSherpa) { NavigationStack { SherpaChatView(showsCloseButton: true) } }
/// ```
/// Sherpa e inclus în Alpora Pro: conturile fără Pro văd în locul câmpului de
/// scris un buton către abonament.
struct SherpaChatView: View {
    var showsCloseButton: Bool = false

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var webLink: CommunityWebLink?

    @State private var input = ""
    @State private var showAuth = false
    @State private var showPaywall = false
    @State private var showConsent = false
    @State private var showProCheckFailed = false
    @FocusState private var inputFocused: Bool

    private var session: SherpaSession { SherpaSession.shared }
    private let bottomID = "sherpa-bottom"

    var body: some View {
        VStack(spacing: 0) {
            messagesList
            Divider()
            bottomBar
        }
        .background(Brand.background)
        .navigationTitle(SherpaText.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsCloseButton {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Închide") { dismiss() }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    session.reset()
                } label: {
                    Label("Conversație nouă", systemImage: "square.and.pencil")
                }
                .disabled(session.isSending || session.messages.count <= 1)
            }
        }
        .onAppear { session.bind(to: appState.userId) }
        .onChange(of: appState.userId) { _, newValue in session.bind(to: newValue) }
        .onChange(of: appState.isSignedIn) { _, signedIn in if signedIn { showAuth = false } }
        .sheet(isPresented: $showAuth) { AuthView() }
        .communitySafari($webLink)
        .alert("Nu am putut verifica abonamentul", isPresented: $showProCheckFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Încearcă din nou peste câteva momente.")
        }
        // Paywall-ul se închide singur după mesajul de confirmare.
        .sheet(isPresented: $showPaywall) { PaywallView() }
        .sheet(isPresented: $showConsent) {
            if let uid = appState.userId {
                SherpaConsentSheet {
                    session.giveConsent(userId: uid)
                    send()
                }
            }
        }
    }

    // MARK: - Mesaje

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    SherpaHeaderCard()
                    ForEach(session.messages) { message in
                        if message.role == .user {
                            SherpaUserBubble(text: message.content)
                        } else {
                            SherpaAssistantBubble(text: message.content, onLink: open)
                        }
                    }
                    if session.isSending {
                        SherpaTypingIndicator()
                    }
                    Color.clear.frame(height: 1).id(bottomID)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: session.messages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(bottomID, anchor: .bottom) }
            }
            .onChange(of: session.isSending) { _, _ in
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(bottomID, anchor: .bottom) }
            }
            .onAppear { proxy.scrollTo(bottomID, anchor: .bottom) }
        }
    }

    // MARK: - Bara de jos

    @ViewBuilder
    private var bottomBar: some View {
        if !appState.isSignedIn {
            SherpaNoticeCard(
                icon: "person.crop.circle.badge.questionmark",
                title: "Sherpa e inclus în Alpora Pro",
                text: "Autentifică-te ca să vorbești cu Sherpa, dacă ai deja Pro, sau ca să activezi abonamentul.",
                buttonTitle: "Autentifică-te",
                action: { showAuth = true }
            )
        } else if !mayHavePro {
            SherpaNoticeCard(
                icon: "sparkles",
                title: "Sherpa e inclus în Alpora Pro",
                text: "Cu Alpora Pro îl întrebi oricând. Primești și locație de urgență, locație live pentru prieteni și riscul de avalanșă pe masiv.",
                buttonTitle: "Treci la Alpora Pro",
                action: { showPaywall = true }
            )
        } else {
            inputBar
        }
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Scrie mesajul tău…", text: $input, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($inputFocused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Brand.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .onChange(of: input) { _, newValue in
                        if newValue.count > SherpaAPI.maxMessageChars {
                            input = String(newValue.prefix(SherpaAPI.maxMessageChars))
                        }
                    }
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(canSend ? Brand.primary : Color.secondary.opacity(0.5))
                }
                .disabled(!canSend)
                .accessibilityLabel("Trimite")
            }
            Text("Sherpa poate greși. În caz de urgență sună la 112 sau la Salvamont.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(.bar)
    }

    // MARK: - Logică

    private var canSend: Bool {
        !session.isSending && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Nu oprim un cont a cărui stare Pro nu a putut fi citită: atunci decide serverul.
    private var mayHavePro: Bool { appState.isPro || appState.isProUnknown }

    private func send() {
        let text = input
        guard canSend else { return }
        // Mesajul rămâne în câmp până când utilizatorul își dă acordul.
        if let uid = appState.userId, !session.hasConsent(userId: uid) {
            inputFocused = false
            showConsent = true
            return
        }
        input = ""
        Task {
            let result = await session.send(text, userId: appState.userId, mayHavePro: mayHavePro)
            switch result {
            case .proRequired:
                input = text
                // Abonamentul s-a putut încheia între timp: recitim starea lui.
                await appState.refreshProfile()
                if appState.isPro { showProCheckFailed = true } else { showPaywall = true }
            case .notSignedIn: showAuth = true
            case .consentRequired:
                input = text
                showConsent = true
            case .replied, .failed: break
            }
        }
    }

    /// Deschide o pagină sugerată de Sherpa: tab-ul nativ echivalent sau pagina de pe site, în aplicație.
    private func open(_ link: SherpaNavLink) {
        if let tab = SherpaNavigation.tab(for: link.path) {
            if tab == .community {
                appState.communitySegment = link.path.hasPrefix("/expeditions") ? .expeditions : .posts
            }
            appState.selectedTab = tab
            if showsCloseButton { dismiss() }
        } else {
            webLink = CommunityWebLink(url: Config.siteURL.appendingPathComponent(String(link.path.dropFirst())))
        }
    }
}

/// Traduce căile web sugerate de Sherpa în tab-urile aplicației.
enum SherpaNavigation {
    static func tab(for path: String) -> AppTab? {
        switch path {
        case "/dashboard", "/expeditions/trasee", "/expeditions/trasee-salvate":
            return .routes
        case "/profile":
            return .profile
        // Există doar pe site, nu în tab-ul Comunitate.
        case "/community/map", "/community/saved":
            return nil
        default:
            if path.hasPrefix("/community") || path.hasPrefix("/expeditions") {
                return .community
            }
            return nil
        }
    }
}

// MARK: - Acordul pentru Anthropic

/// Cere acordul înainte ca primul mesaj să plece către Anthropic.
struct SherpaConsentSheet: View {
    let onAccept: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SherpaHeaderCard()
                    Text("Înainte să vorbești cu Sherpa")
                        .font(.title2.weight(.bold))
                    Text("Sherpa este asistentul AI al Alpora. Ca să îți răspundă, folosește doar datele de mai jos.")
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Mesajele pe care i le scrii lui Sherpa", systemImage: "text.bubble")
                        Label("Conversația curentă, ca să înțeleagă contextul", systemImage: "clock.arrow.circlepath")
                        Label("Prenumele din profilul tău", systemImage: "person")
                    }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .alporaCard()
                    // App Store 5.1.2(i): who receives the data must be named here, before the first message.
                    Text("Datele sunt trimise pentru procesare la furnizorul nostru de servicii AI, Anthropic (SUA). Nu scrie date sensibile, cum ar fi parole sau informații medicale. Îți poți retrage acordul oricând din Profil › Setări › Sherpa AI.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Link("Politica de confidențialitate", destination: ProLegal.privacy)
                        .opensWebLinksInApp()
                        .font(.footnote.weight(.semibold))
                }
                .padding(20)
            }
            .background(Brand.background)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    Button("Sunt de acord") {
                        dismiss()
                        onAccept()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    Button("Nu acum") { dismiss() }
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
            }
            .navigationTitle("Acordul tău")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - Componente

struct SherpaAvatar: View {
    var size: CGFloat = 30
    var body: some View {
        Image(systemName: "mountain.2.fill")
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Brand.gradient, in: Circle())
            .accessibilityHidden(true)
    }
}

struct SherpaHeaderCard: View {
    var body: some View {
        HStack(spacing: 12) {
            SherpaAvatar(size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(SherpaText.name).font(.headline)
                Text(SherpaText.tagline).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.bottom, 4)
    }
}

struct SherpaUserBubble: View {
    let text: String
    var body: some View {
        HStack {
            Spacer(minLength: 48)
            Text(text)
                .font(.body)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Brand.primary, in: SherpaBubbleShape(isUser: true))
                .textSelection(.enabled)
        }
    }
}

struct SherpaAssistantBubble: View {
    let text: String
    let onLink: (SherpaNavLink) -> Void

    var body: some View {
        let parsed = SherpaText.parseNavMarkers(text)
        HStack(alignment: .bottom, spacing: 8) {
            SherpaAvatar(size: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text(Self.attributed(parsed.text))
                    .font(.body)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Brand.card, in: SherpaBubbleShape(isUser: false))
                    .textSelection(.enabled)
                if !parsed.links.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(parsed.links, id: \.self) { link in
                            Button {
                                onLink(link)
                            } label: {
                                Text("\(link.label) →")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Brand.primary.opacity(0.12), in: Capsule())
                                    .foregroundStyle(Brand.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            Spacer(minLength: 32)
        }
    }

    /// Markdown simplu (bold, italic, linkuri), păstrând rândurile noi.
    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// Indicatorul „Sherpa scrie…”: trei puncte care pulsează.
struct SherpaTypingIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            SherpaAvatar(size: 28)
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                HStack(spacing: 5) {
                    ForEach(0..<3) { i in
                        let phase = max(0, sin(t * 5 - Double(i) * 0.7))
                        Circle()
                            .fill(Color.secondary)
                            .frame(width: 7, height: 7)
                            .opacity(reduceMotion ? 0.6 : 0.35 + 0.65 * phase)
                            .offset(y: reduceMotion ? 0 : -3 * phase)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(Brand.card, in: SherpaBubbleShape(isUser: false))
            }
            Spacer()
        }
        .accessibilityElement()
        .accessibilityLabel("Sherpa scrie")
    }
}

/// Bulă cu colțul de jos „lipit” spre vorbitor.
struct SherpaBubbleShape: Shape {
    let isUser: Bool

    func path(in rect: CGRect) -> Path {
        let big: CGFloat = 18
        let small: CGFloat = 5
        let radii = RectangleCornerRadii(
            topLeading: big,
            bottomLeading: isUser ? big : small,
            bottomTrailing: isUser ? small : big,
            topTrailing: big
        )
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect)
    }
}

/// Card afișat în locul câmpului de scris (logare necesară / limită atinsă).
struct SherpaNoticeCard: View {
    let icon: String
    let title: String
    let text: String
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.bold))
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(buttonTitle, action: action)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, 2)
        }
        .padding(14)
        .background(.bar)
    }
}
