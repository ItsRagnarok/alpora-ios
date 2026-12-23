import SwiftUI

/// "Profil" tab. Signed out: benefits + sign-in. Signed in: profile, stats,
/// saved trails, friends, safety and settings.
struct ProfileHomeView: View {
    @Environment(AppState.self) private var appState
    @State private var showDeletedNotice = false
    /// Alpora may still be listed under Sign in with Apple after the deletion.
    @State private var appleAccessRemains = false

    var body: some View {
        Group {
            if appState.isSignedIn {
                ProfileSignedInView(onAccountDeleted: { appleAccess in
                    appleAccessRemains = appleAccess
                    showDeletedNotice = true
                })
                // Another account: nothing opened by the previous one stays on screen.
                .id(appState.userId)
            } else if appState.isLoadingSession {
                ProgressView("Se încarcă…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Brand.background)
            } else {
                ProfileSignedOutView()
            }
        }
        .alert("Contul a fost șters", isPresented: $showDeletedNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Datele tale personale au fost șterse din Alpora. Îți mulțumim că ai fost alături de noi!"
                 + (appleAccessRemains ? "\n\nAlpora poate apărea încă la conectarea cu Apple. O elimini din Setări › numele tău › Conectare cu Apple." : ""))
        }
    }
}

// MARK: - Signed out

private struct ProfileBenefitItem: Identifiable {
    let icon: String
    let title: String
    let text: String
    var id: String { title }
}

private struct ProfileSignedOutView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openURL) private var openURL
    @State private var webLink: ProfileWebLink?

    private let benefits: [ProfileBenefitItem] = [
        ProfileBenefitItem(icon: "bookmark.fill", title: "Trasee salvate", text: "Păstrează traseele preferate și ia-le cu tine offline."),
        ProfileBenefitItem(icon: "person.2.fill", title: "Prieteni de tură", text: "Adaugă prieteni și vezi-le locația live pe munte."),
        ProfileBenefitItem(icon: "cross.case.fill", title: "Siguranță", text: "Suni rapid la 112 sau Salvamont și îți vezi coordonatele exacte."),
        ProfileBenefitItem(icon: "cloud.snow.fill", title: "Condiții montane", text: "Vremea pe creastă și, cu Alpora Pro, riscul de avalanșă pe masiv."),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 12) {
                        Image("AlporaLogo")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 72)
                            .accessibilityLabel("Alpora")
                        Text("Contul tău Alpora")
                            .font(.title.bold())
                        Text("Gratuit, în câteva secunde, cu Apple, Google sau email.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 12)

                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(benefits) { item in
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: item.icon)
                                    .font(.title3)
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                                    .background(Brand.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).font(.headline)
                                    Text(item.text).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .alporaCard()

                    Button("Intră în cont sau creează unul") {
                        appState.showAuth = true
                    }
                    .buttonStyle(PrimaryButtonStyle())

                    HStack(spacing: 18) {
                        Button("Termeni") { webLink = .terms }
                        Button("Confidențialitate") { webLink = .privacy }
                        Button("Contact") {
                            // No mail app: the contact page.
                            openURL(ProfileContact.mail) { opened in if !opened { webLink = .contact } }
                        }
                    }
                    .font(.footnote)
                    .tint(.secondary)
                }
                .padding(20)
            }
            .background(Brand.background)
            .navigationTitle("Profil")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { SOSButton() }
            }
            .sheet(item: $webLink) { link in
                ProfileSafariView(url: link.url).ignoresSafeArea()
            }
        }
    }
}

// MARK: - Signed in

private struct ProfileSignedInView: View {
    let onAccountDeleted: (Bool) -> Void

    @Environment(AppState.self) private var appState
    @State private var model = ProfileHomeModel()
    @State private var showEdit = false
    @State private var showAddFriend = false
    @State private var friendToRemove: FriendsListItem?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let toast = model.toast {
                        toastBanner(toast)
                    }
                    if let error = model.loadError, model.profile == nil {
                        errorCard(error)
                    }
                    headerCard
                    if !appState.isPro && !appState.isProUnknown {
                        proCard
                    }
                    if let userId = appState.userId, model.adminUserId == userId {
                        adminCard
                    }
                    statsRow
                    if !model.friendRequests.isEmpty {
                        requestsCard
                    }
                    savedRoutesCard
                    friendsCard
                    bookingsCard
                    safetyCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Brand.background)
            .navigationTitle("Profil")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SOSButton() }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        ProfileSettingsView(onAccountDeleted: onAccountDeleted)
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Setări")
                }
            }
            .refreshable { await reload() }
            .task(id: appState.userId) { await reload() }
            .sheet(isPresented: $showEdit) {
                ProfileEditView(profile: profile, phone: model.phone, phoneLoaded: model.phoneLoaded) {
                    Task { await reload() }
                }
            }
            .sheet(isPresented: $showAddFriend) {
                FriendsSearchSheet()
            }
            .confirmationDialog(
                "Elimini prietenul?",
                isPresented: Binding(get: { friendToRemove != nil }, set: { if !$0 { friendToRemove = nil } }),
                titleVisibility: .visible,
                presenting: friendToRemove
            ) { friend in
                Button("Elimină", role: .destructive) {
                    Task { await model.remove(friend) }
                }
                Button("Anulează", role: .cancel) {}
            } message: { friend in
                Text("\(friend.displayName) nu va mai apărea în lista ta de prieteni și nu va mai putea vedea locația ta live.")
            }
            .onChange(of: model.toast) { _, newValue in
                guard newValue != nil else { return }
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    model.toast = nil
                }
            }
        }
    }

    private func reload() async {
        guard let uid = appState.userId else { return }
        await model.load(userId: uid, appState: appState)
    }

    /// `appState.profile` comes first: every load and save writes it, including the
    /// name saved right after the first Sign in with Apple.
    private var profile: Profile? { appState.profile ?? model.profile }

    // MARK: Header

    private var headerCard: some View {
        VStack(spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    ProfileAvatarView(path: profile?.avatarUrl, name: profile?.displayName ?? "Alpora", size: 84)
                        .overlay(Circle().stroke(appState.isPro ? Brand.pro : Color.clear, lineWidth: 3))
                    if profile?.verified == true || profile?.guideVerified == true {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.title3)
                            .foregroundStyle(Color.white, Brand.primary)
                            .background(Circle().fill(Color(UIColor.systemBackground)).padding(2))
                            .accessibilityLabel("Verificat")
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(profile?.displayName ?? "Profilul tău")
                            .font(.title3.bold())
                            .lineLimit(2)
                        if appState.isPro { ProfileProBadge() }
                    }
                    if let place = placeText {
                        Label(place, systemImage: "mappin.and.ellipse")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let email = appState.email {
                        Text(email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }

            if hasChips {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if let level = ProfileExperienceLevel.label(for: profile?.experienceLevel) {
                            ProfileChip(text: level, systemImage: "figure.hiking")
                        }
                        if profile?.guideVerified == true {
                            ProfileChip(text: "Ghid verificat", systemImage: "checkmark.shield.fill", color: Brand.success)
                        }
                        if profile?.founderMember == true {
                            ProfileChip(
                                text: profile?.founderNumber.map { "Membru fondator #\($0)" } ?? "Membru fondator",
                                systemImage: "star.fill",
                                color: Brand.pro
                            )
                        }
                    }
                }
            }

            if let bio = profile?.bio, !bio.isEmpty {
                Text(bio)
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let mountains = profile?.favoriteMountains, !mountains.isEmpty {
                Label("Munți preferați: \(mountains)", systemImage: "mountain.2")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                showEdit = true
            } label: {
                Label("Editează profilul", systemImage: "pencil")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Brand.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(Brand.primary)
            }
            .buttonStyle(.plain)
            .disabled(profile == nil)
        }
        .alporaCard()
        .redacted(reason: profile == nil && model.isLoading ? .placeholder : [])
    }

    private var hasChips: Bool {
        ProfileExperienceLevel.label(for: profile?.experienceLevel) != nil
            || profile?.guideVerified == true || profile?.founderMember == true
    }

    private var placeText: String? {
        let parts = [profile?.city, profile?.county].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    // MARK: Pro

    private var proCard: some View {
        Button {
            appState.showPaywall = true
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "crown.fill")
                    .font(.title2)
                    .foregroundStyle(Brand.pro)
                    .frame(width: 48, height: 48)
                    .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Treci la Alpora Pro").font(.headline)
                    Text("Risc de avalanșă pe masiv, locație live cu prietenii și asistentul Sherpa AI.")
                        .font(.caption)
                        .opacity(0.9)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(16)
            .background(Brand.gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: Admin

    private var adminCard: some View {
        NavigationLink {
            AdminHomeView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(Brand.primary)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Administrare").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text("Feedback, utilizatori, rezervări și starea sistemului.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .alporaCard()
    }

    // MARK: Stats

    private var statsRow: some View {
        let score = profile?.scoreTotal ?? 0
        let level = ProfileService.level(forScore: score)
        return VStack(spacing: 12) {
            HStack(spacing: 0) {
                statItem(value: model.checkinCount.map { "\($0)" } ?? "–", label: "Check-in-uri")
                Divider().frame(height: 34)
                statItem(value: "\(score)", label: "Puncte")
                Divider().frame(height: 34)
                statItem(value: "\(level.level)", label: "Nivel")
                Divider().frame(height: 34)
                statItem(value: model.friendsLoaded ? "\(model.friends.count)" : "–", label: "Prieteni")
            }
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: level.progress)
                    .tint(Brand.primary)
                Text("Încă \(level.pointsToNext) puncte până la nivelul \(level.level + 1)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .alporaCard()
    }

    private func statItem(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title3.bold())
                .monospacedDigit()
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: Friend requests

    private var requestsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProfileSectionTitle("Cereri de prietenie", systemImage: "person.badge.plus")
            ForEach(model.friendRequests) { request in
                FriendsRequestRow(
                    request: request,
                    isBusy: model.isBusy(request.requestId),
                    onAccept: { Task { await model.respond(to: request, accept: true) } },
                    onDecline: { Task { await model.respond(to: request, accept: false) } },
                    onBlocked: { model.didBlock(userId: request.senderId) }
                )
            }
        }
        .alporaCard()
    }

    // MARK: Saved routes

    private var savedRoutesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                ProfileSectionTitle("Trasee salvate", systemImage: "bookmark.fill")
                if model.savedRoutes.count > 3 {
                    NavigationLink("Vezi toate (\(model.savedRoutes.count))") {
                        ProfileSavedRoutesView(routes: model.savedRoutes)
                    }
                    .font(.subheadline.weight(.semibold))
                    .fixedSize()
                }
            }

            if !model.savedRoutesLoaded {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
            } else if let error = model.savedRoutesError {
                inlineError(error) { Task { await model.loadSavedRoutes() } }
            } else if model.savedRoutes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Nu ai salvat încă niciun traseu. Salvează-le pe cele care îți plac ca să le găsești rapid aici.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("Descoperă trasee") { appState.selectedTab = .routes }
                        .font(.subheadline.weight(.semibold))
                }
            } else {
                ForEach(Array(model.savedRoutes.prefix(3))) { route in
                    NavigationLink {
                        RouteDetailView(route: route)
                    } label: {
                        ProfileRouteRow(route: route)
                    }
                    .buttonStyle(.plain)
                    if route.id != model.savedRoutes.prefix(3).last?.id { Divider() }
                }
            }
        }
        .alporaCard()
    }

    // MARK: Friends

    private var friendsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                ProfileSectionTitle("Prietenii mei", systemImage: "person.2.fill")
                Button {
                    showAddFriend = true
                } label: {
                    Label("Caută", systemImage: "person.badge.plus")
                        .font(.subheadline.weight(.semibold))
                }
                .fixedSize()
            }

            if !model.friendsLoaded {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
            } else if let error = model.friendsError {
                inlineError(error) { Task { await model.loadFriends() } }
            } else if model.friends.isEmpty {
                Text("Niciun prieten adăugat. Adaugă colegi de tură ca să poți partaja locația live cu ei pe traseu, pentru siguranță.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(model.friends.prefix(5))) { friend in
                    FriendsRow(friend: friend, onRemove: { friendToRemove = friend }, onBlocked: { model.didBlock(userId: friend.friendId) })
                    if friend.id != model.friends.prefix(5).last?.id { Divider() }
                }
                if model.friends.count > 5 {
                    NavigationLink {
                        ProfileFriendsListView(model: model)
                    } label: {
                        Text("Toți prietenii (\(model.friends.count))")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
        }
        .alporaCard()
    }

    // MARK: Bookings

    private var bookingsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProfileSectionTitle("Rezervări", systemImage: "calendar")
            NavigationLink {
                MyBookingsView()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "bed.double.fill")
                        .foregroundStyle(Brand.primary)
                        .frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Rezervările mele").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Text("Cazările și turele cu ghid rezervate prin Alpora.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .alporaCard()
    }

    // MARK: Safety

    private var safetyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProfileSectionTitle("Siguranță", systemImage: "cross.case.fill")
            NavigationLink {
                EmergencyContactsView()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "phone.badge.waveform.fill")
                        .foregroundStyle(Brand.danger)
                        .frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Contacte de urgență").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Text("Cine primește linkul când pornești locația live de urgență.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .alporaCard()
    }

    // MARK: Helpers

    private func toastBanner(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Brand.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .foregroundStyle(Brand.primary)
            .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func errorCard(_ text: String) -> some View {
        Label(text, systemImage: "wifi.exclamationmark")
            .font(.subheadline)
            .foregroundStyle(Brand.danger)
            .frame(maxWidth: .infinity, alignment: .leading)
            .alporaCard()
    }

    private func inlineError(_ text: String, retry: @escaping () -> Void) -> some View {
        HStack {
            Text(text).font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Button("Reîncearcă", action: retry).font(.subheadline.weight(.semibold))
        }
    }
}
