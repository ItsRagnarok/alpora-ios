import SwiftUI
import MapKit
import CoreLocation
import Observation

/// State of the "Locație live cu prietenii" screen.
@MainActor
@Observable
final class LiveShareViewModel {
    var friends: [Profile] = []
    var friendsLoaded = false
    var friendsError: String?
    var sharedWithMe: [LiveShareFriendLocation] = []
    var sharedLoaded = false
    var sharedError: String?
    var mine: LiveShareMine?
    var mineLoaded = false
    var selected: Set<UUID> = []
    var label = ""
    var isBusy = false
    var actionError: String?

    private var locator: EmergencyLocationManager { .shared }

    var locatedFriends: [LiveShareFriendLocation] { sharedWithMe.filter { $0.coordinate != nil } }

    func load(signedIn: Bool) async {
        guard signedIn else {
            friends = []
            sharedWithMe = []
            mine = nil
            friendsLoaded = false
            sharedLoaded = false
            mineLoaded = false
            // Sharing itself is stopped by AppState on sign-out, not here: at launch
            // the session may simply not be loaded yet.
            return
        }
        // The share saved on the phone is shown at once, so it can be stopped even while
        // the requests below hang on weak signal.
        if mine == nil, let local = locator.share(.live) {
            mine = LiveShareMine(id: local.id, label: nil, startedAt: local.startedAt, recipientIds: nil)
        }
        let before = mine?.id
        let localBefore = locator.liveShareId
        async let friendsTask = FriendsService.fetchFriends()
        async let mineTask = LiveShareService.myActiveShare()
        await refreshShared()
        do {
            friends = try await friendsTask
            friendsLoaded = true
            friendsError = nil
        } catch {
            if !friendsLoaded {
                friendsError = EmergencyErrorText.message(error, fallback: "Nu am putut încărca lista de prieteni.")
            }
        }
        do {
            serverAnswered(try await mineTask, before: before, localBefore: localBefore)
        } catch {
            // Keep the last known state when offline.
        }
        mineLoaded = true
    }

    func refreshShared() async {
        do {
            sharedWithMe = try await LiveShareService.sharedWithMe()
            sharedLoaded = true
            sharedError = nil
        } catch {
            if !sharedLoaded {
                sharedError = EmergencyErrorText.message(error, fallback: "Nu am putut încărca locațiile prietenilor.")
            }
        }
    }

    /// Server stops a share after 6 h: re-check so the UI and uploads follow.
    func refreshMine() async {
        if let current = mine, locator.isStopped(current.id) { mine = nil }
        guard let before = mine?.id else { return }
        let localBefore = locator.liveShareId
        do {
            serverAnswered(try await LiveShareService.myActiveShare(), before: before, localBefore: localBefore)
        } catch {
            // Network error: keep the current state.
        }
    }

    func toggle(_ friend: Profile) {
        if selected.contains(friend.userId) {
            selected.remove(friend.userId)
        } else {
            selected.insert(friend.userId)
        }
    }

    func start() async {
        guard !isBusy else { return }
        guard !selected.isEmpty else {
            actionError = "Alege cel puțin un prieten."
            return
        }
        isBusy = true
        actionError = nil
        defer { isBusy = false }
        guard await locator.requestAuthorizationAndWait() else {
            actionError = "Accesul la locație e oprit. Pornește-l din Setări ca prietenii să te vadă."
            return
        }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let recipients = Array(selected)
        do {
            let id = try await LiveShareService.start(recipientIds: recipients, label: trimmed.isEmpty ? nil : trimmed)
            let fresh = LiveShareMine(id: id, label: trimmed.isEmpty ? nil : trimmed, startedAt: Date(), recipientIds: recipients)
            show(fresh)
            locator.startUploads(.live, shareId: id, startedAt: fresh.startedAt)
            Task { await locator.requestNotificationPermission() }
        } catch {
            actionError = EmergencyErrorText.message(error, fallback: "Nu am putut porni partajarea locației.")
        }
    }

    /// Works without signal too: the phone stops at once and the server stop is retried later.
    func stop() async {
        guard let id = mine?.id, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        _ = await locator.stopShare(.live, id: id)
        mine = nil
    }

    func recipientNames() -> String {
        guard let ids = mine?.recipientIds, !ids.isEmpty else { return "" }
        let names = ids.compactMap { id in friends.first { $0.userId == id }?.displayName }
        if names.isEmpty { return ids.count == 1 ? "1 prieten" : "\(ids.count) prieteni" }
        return names.joined(separator: ", ")
    }

    /// `before` / `localBefore` = what was active when the question was sent. An answer
    /// that arrives after a start or a stop is out of date and is ignored.
    private func serverAnswered(_ share: LiveShareMine?, before: UUID?, localBefore: UUID?) {
        guard mine?.id == before else { return }
        locator.serverAnswered(.live, id: share?.id, startedAt: share?.startedAt, localBefore: localBefore)
        if let share, !locator.isStopped(share.id) {
            show(share)
        } else {
            mine = nil
        }
    }

    private func show(_ share: LiveShareMine) {
        mine = share
        selected = Set(share.recipientIds ?? [])
        if let l = share.label { label = l }
    }
}

/// "Locație live cu prietenii": see on a map the friends sharing their location
/// with you (free, needs an account) and share yours with chosen friends (Pro).
/// Reachable from the SOS screen and from Comunitate. No NavigationStack of its own.
struct LiveShareView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = LiveShareViewModel()
    @State private var gate: EmergencyGateSheet?
    @State private var mapPosition: MapCameraPosition = .automatic
    @State private var showStopConfirm = false

    private var locator: EmergencyLocationManager { .shared }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !appState.isSignedIn {
                    signedOutCard
                } else {
                    friendsMapCard
                    myShareCard
                }
            }
            .padding(16)
        }
        .background(Brand.background)
        .navigationTitle("Locație live")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .onAppear { locator.beginViewing() }
        .onDisappear { locator.endViewing() }
        .task(id: appState.userId) {
            await load()
            // Friends' positions refresh every 30 s while the screen is open.
            while !Task.isCancelled && appState.isSignedIn {
                try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
                if Task.isCancelled { break }
                await model.refreshShared()
                await model.refreshMine()
            }
        }
        .confirmationDialog("Oprești partajarea locației?", isPresented: $showStopConfirm, titleVisibility: .visible) {
            Button("Oprește", role: .destructive) { Task { await model.stop() } }
            Button("Anulează", role: .cancel) {}
        } message: {
            Text("Prietenii nu îți vor mai vedea poziția.")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } }
        }
        .emergencyGate($gate)
    }

    private func load() async {
        async let profile: Void = appState.refreshProfileIfMissing()
        await model.load(signedIn: appState.isSignedIn)
        await profile
    }

    // MARK: Cards

    private var signedOutCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.2.wave.2.fill")
                .font(.system(size: 40))
                .foregroundStyle(Brand.primary)
            Text("Locație live cu prietenii")
                .font(.headline)
            Text("Autentifică-te ca să vezi pe hartă prietenii care îți arată locația și ca să le-o trimiți pe a ta.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Autentificare") { gate = .auth }
                .buttonStyle(PrimaryButtonStyle())
        }
        .frame(maxWidth: .infinity)
        .alporaCard()
    }

    private var friendsMapCard: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            VStack(alignment: .leading, spacing: 12) {
                Label("Prietenii pe hartă", systemImage: "map.fill")
                    .font(.headline)
                Map(position: $mapPosition) {
                    UserAnnotation()
                    ForEach(model.locatedFriends) { friend in
                        Annotation(friend.firstName, coordinate: friend.coordinate ?? CLLocationCoordinate2D()) {
                            LiveShareFriendPin(friend: friend)
                        }
                    }
                }
                .mapControls {
                    MapUserLocationButton()
                    MapCompass()
                }
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                if !model.sharedLoaded {
                    if let error = model.sharedError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                            .foregroundStyle(Brand.danger)
                    } else {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    }
                } else if model.sharedWithMe.isEmpty {
                    Text("Niciun prieten nu îți partajează locația acum. Când o face, îl vezi aici și pe hartă.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.sharedWithMe) { friend in
                        friendRow(friend, now: context.date)
                        if friend.id != model.sharedWithMe.last?.id { Divider() }
                    }
                }
            }
            .alporaCard()
        }
    }

    private func friendRow(_ friend: LiveShareFriendLocation, now: Date) -> some View {
        HStack(alignment: .center, spacing: 12) {
            LiveShareFriendPin(friend: friend)
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.displayName).font(.subheadline.weight(.semibold))
                if let label = friend.label, !label.isEmpty {
                    Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(statusLine(friend, now: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let coordinate = friend.coordinate {
                Button {
                    withAnimation {
                        mapPosition = .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 1500, longitudinalMeters: 1500))
                    }
                } label: {
                    Image(systemName: "scope")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Arată pe hartă")
                Button {
                    if let url = mapsURL(for: friend, coordinate: coordinate) { openURL(url) }
                } label: {
                    Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Deschide în Hărți")
            }
        }
    }

    @ViewBuilder
    private var myShareCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Trimite locația mea", systemImage: "location.circle.fill")
                    .font(.headline)
                Spacer()
                EmergencyProBadge()
            }
            if let error = model.actionError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Brand.danger)
            }
            if model.mine == nil && locator.hasPendingStop(.live, userId: appState.userId) {
                EmergencyPendingStopNote(people: "Prietenii")
            }
            if let mine = model.mine {
                activeContent(mine)
            } else if !model.mineLoaded {
                HStack { Spacer(); ProgressView(); Spacer() }
            } else if appState.isProUnknown {
                EmergencyRetryRow(text: "Nu am putut verifica abonamentul. Verifică semnalul și încearcă din nou.") { await load() }
            } else if !appState.isPro {
                Text("Prietenii aleși îți văd poziția live pe hartă, actualizată la fiecare 30 de secunde, chiar și cu ecranul blocat, cât timp Alpora rămâne deschisă în fundal.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button {
                    gate = .paywall
                } label: {
                    Label("Activează Alpora Pro", systemImage: "crown.fill")
                }
                .buttonStyle(PrimaryButtonStyle(color: Brand.pro))
            } else {
                pickerContent
            }
        }
        .alporaCard()
    }

    @ViewBuilder
    private var pickerContent: some View {
        if let error = model.friendsError {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(Brand.danger)
        } else if !model.friendsLoaded {
            HStack { Spacer(); ProgressView(); Spacer() }
        } else if model.friends.isEmpty {
            Text("Nu ai încă prieteni în Alpora. Adaugă-i din Profil, apoi revino aici ca să le trimiți locația.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else {
            Text("ALEGE PRIETENII")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(model.friends) { friend in
                    Button {
                        model.toggle(friend)
                    } label: {
                        HStack(spacing: 12) {
                            LiveShareAvatar(urlString: friend.avatarUrl, initials: friend.initials, size: 34)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(friend.displayName).font(.subheadline.weight(.semibold))
                                if let city = friend.city, !city.isEmpty {
                                    Text(city).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: model.selected.contains(friend.userId) ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(model.selected.contains(friend.userId) ? Brand.primary : Color.secondary)
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            TextField("Pe ce traseu ești? (opțional)", text: $model.label)
                .textFieldStyle(.roundedBorder)
            Button {
                Task { await model.start() }
            } label: {
                HStack {
                    if model.isBusy { ProgressView().tint(.white) }
                    Text(model.selected.isEmpty ? "Alege cel puțin un prieten" : "Pornește locația live")
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(model.isBusy || model.selected.isEmpty)
            .opacity(model.selected.isEmpty ? 0.6 : 1)
            if locator.isDenied { EmergencySettingsButton() }
            Text("Se oprește automat după 6 ore. Prietenii primesc o notificare. Locația se trimite și cu ecranul blocat, dar nu și dacă închizi Alpora din lista de aplicații recente.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func activeContent(_ mine: LiveShareMine) -> some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    HStack(spacing: 6) {
                        Circle().fill(.white).frame(width: 7, height: 7)
                        Text("LIVE").font(.caption.weight(.heavy))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Brand.success, in: Capsule())
                    .foregroundStyle(.white)
                    Spacer()
                    if let started = mine.startedAt {
                        Text(EmergencyTimeText.elapsed(since: started, now: context.date))
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                    }
                }
                let names = model.recipientNames()
                if !names.isEmpty {
                    Label("Văd locația: \(names)", systemImage: "person.2.fill")
                        .font(.subheadline)
                }
                if let label = mine.label, !label.isEmpty {
                    Label(label, systemImage: "mappin.and.ellipse")
                        .font(.subheadline)
                }
                if locator.isDenied {
                    Label("Accesul la locație e oprit. Pornește-l din Setări ca prietenii să te vadă.", systemImage: "location.slash.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.danger)
                } else if let error = locator.uploadError {
                    Label(error, systemImage: "wifi.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(Brand.warning)
                } else if let sent = locator.lastLiveUpload {
                    Text("Ultima trimitere: acum \(EmergencyTimeText.ago(sent, now: context.date))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Se așteaptă prima poziție GPS…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                EmergencyKeepOpenNotice(locator: locator)
                Button(role: .destructive) {
                    showStopConfirm = true
                } label: {
                    HStack {
                        if model.isBusy { ProgressView() }
                        Text("Oprește partajarea")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(Brand.danger)
                .disabled(model.isBusy)
            }
        }
    }

    // MARK: Helpers

    private func statusLine(_ friend: LiveShareFriendLocation, now: Date) -> String {
        var parts: [String] = []
        if let updated = friend.lastUpdatedAt {
            parts.append("actualizat acum \(EmergencyTimeText.ago(updated, now: now))")
        } else {
            parts.append("se așteaptă prima poziție")
        }
        if let km = friend.distanceKm, km > 0 { parts.append(EmergencyTimeText.km(km)) }
        if let ele = friend.lastElevationM { parts.append("\(Int(ele.rounded())) m alt.") }
        return parts.joined(separator: " · ")
    }

    private func mapsURL(for friend: LiveShareFriendLocation, coordinate: CLLocationCoordinate2D) -> URL? {
        var components = URLComponents(string: "https://maps.apple.com/")
        components?.queryItems = [
            URLQueryItem(name: "ll", value: String(format: "%.6f,%.6f", coordinate.latitude, coordinate.longitude)),
            URLQueryItem(name: "q", value: friend.displayName)
        ]
        return components?.url
    }
}

/// Avatar (photo or initials) used on the map and in the friend list.
struct LiveShareAvatar: View {
    let urlString: String?
    let initials: String
    var size: CGFloat = 36

    var body: some View {
        Group {
            if let s = urlString, let url = URL(string: s) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        EmergencyInitialsBadge(initials: initials, size: size)
                    }
                }
            } else {
                EmergencyInitialsBadge(initials: initials, size: size)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// Map pin for a friend: avatar with a green (online) or amber (stale) ring.
struct LiveShareFriendPin: View {
    let friend: LiveShareFriendLocation

    private var initials: String {
        let parts = friend.displayName.split(separator: " ").prefix(2)
        return parts.compactMap { $0.first.map(String.init) }.joined().uppercased()
    }

    var body: some View {
        let online = EmergencyOnlineStatus.from(lastUpdatedAt: friend.lastUpdatedAt) == .online
        LiveShareAvatar(urlString: friend.sharerAvatarUrl, initials: initials, size: 34)
            .overlay(Circle().stroke(online ? Brand.success : Brand.warning, lineWidth: 3))
            .background(Circle().fill(Color(UIColor.systemBackground)).padding(-3))
            .shadow(radius: 2, y: 1)
    }
}
