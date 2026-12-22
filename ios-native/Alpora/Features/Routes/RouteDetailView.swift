import SwiftUI
import MapKit
import UIKit

/// Trail detail. PUBLIC: other modules push it with any `Route` (only `id`,
/// `slug` and `name` are required); the full detail is loaded by slug via the
/// `get_route_by_slug` RPC. Works offline from the downloaded copy.
/// Must be shown inside a NavigationStack (it pushes the GPS screen).
struct RouteDetailView: View {
    let route: Route

    @Environment(AppState.self) private var appState
    @State private var offline = OfflineStore.shared
    @State private var detail: Route?
    @State private var extras = RoutesDetailExtras()
    @State private var stats: RoutesSocialStats?
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var showingOfflineCopy = false
    @State private var isSaved = false
    @State private var isSaving = false
    @State private var showFullMap = false
    @State private var showTracking = false
    @State private var alertMessage: String?
    @State private var confirmDeleteDownload = false
    @State private var tracker = TrackingManager.shared
    @State private var checkins = RoutesCheckinQueue.shared
    @State private var hasCheckedIn = false
    @State private var isCheckingIn = false

    private var current: Route { detail ?? route }
    private var hasGeometry: Bool { !(current.geojson?.segments.isEmpty ?? true) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                cover

                VStack(alignment: .leading, spacing: 16) {
                    titleBlock
                    if showingOfflineCopy { offlineNotice }
                    if let loadError, detail == nil {
                        RoutesInlineBanner(systemImage: "wifi.exclamationmark", text: loadError, actionTitle: "Reîncearcă") {
                            Task { await load() }
                        }
                    }
                    statsGrid
                    actionRow
                    offlineStatus
                    startButton
                    checkinButton
                    if isLoading && detail == nil {
                        HStack { Spacer(); ProgressView("Se încarcă detaliile…"); Spacer() }
                            .padding(.vertical, 20)
                    }
                    if hasGeometry { mapCard }
                    if let profile = current.elevationProfile, profile.count >= 2 {
                        sectionCard(title: "Profil altimetric", systemImage: "chart.xyaxis.line") {
                            RoutesElevationChart(profile: profile)
                        }
                    }
                    textSections
                    footer
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
        }
        .background(Brand.background)
        .navigationTitle(current.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: current.webURL, subject: Text(current.name), message: Text("\(current.name) pe Alpora")) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Distribuie")
                SOSButton()
            }
        }
        .task(id: appState.userId) { await load() }
        .onChange(of: checkins.isPending(routeId: route.id, userId: appState.userId)) { _, isPending in
            // A check-in kept on the phone was sent (or dropped): show what the server has.
            guard !isPending, !hasCheckedIn, let uid = appState.userId else { return }
            Task { hasCheckedIn = await RoutesService.hasCheckedIn(routeId: route.id, userId: uid) }
        }
        .navigationDestination(isPresented: $showTracking) {
            RouteTrackingView(route: current)
        }
        .sheet(isPresented: $showFullMap) {
            RoutesFullMapSheet(route: current)
        }
        .alert("Alpora", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .confirmationDialog("Ștergi traseul descărcat?", isPresented: $confirmDeleteDownload, titleVisibility: .visible) {
            Button("Șterge descărcarea", role: .destructive) { offline.delete(route.id) }
            Button("Anulează", role: .cancel) {}
        }
    }

    // MARK: Loading

    private func load() async {
        if detail == nil {
            if let stored = offline.route(route.id) {
                detail = stored
                showingOfflineCopy = true
            } else if route.geojson != nil {
                detail = route
            }
        }
        isLoading = true
        do {
            let result = try await RoutesService.fetchDetail(slug: route.slug)
            detail = result.route
            extras = result.extras
            isSaved = result.extras.savedByMe ?? false
            showingOfflineCopy = false
            loadError = nil
            offline.refreshStoredRoute(result.route)
            isLoading = false
            if let uid = appState.userId {
                hasCheckedIn = await RoutesService.hasCheckedIn(routeId: route.id, userId: uid)
            } else {
                hasCheckedIn = false
            }
            if let s = try? await RoutesService.socialStats(routeIds: [route.id]) {
                stats = s[route.id]
            }
        } catch {
            isLoading = false
            if detail == nil && !RoutesErrorText.isCancelled(error) {
                loadError = RoutesErrorText.message(for: error)
            }
        }
    }

    // MARK: Sections

    private var cover: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear
                .frame(height: 240)
                .frame(maxWidth: .infinity)
                .overlay { RoutesCoverImage(urlString: current.coverImageUrl, width: 1280) }
                .clipped()
            if let attribution = current.coverAttribution, !attribution.isEmpty {
                Text("Foto: \(attribution)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 16)
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(current.name)
                .font(.title2.weight(.bold))
            HStack(spacing: 6) {
                Image(systemName: "mountain.2")
                Text([Massifs.displayName(current.mountainGroup), current.county].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                RoutesDifficultyBadge(difficulty: current.difficulty)
                if let type = RoutesDisplay.routeTypeLabel(current.routeType) {
                    Text(type)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                if current.isWinterRoute == true {
                    Label("Iarnă", systemImage: "snowflake").font(.caption.weight(.semibold)).foregroundStyle(.blue)
                }
                if current.familyFriendly == true {
                    Label("Familie", systemImage: "figure.and.child.holdinghands").font(.caption.weight(.semibold))
                }
            }
            if let stats, stats.checkinCount > 0 || stats.reportCount > 0 {
                HStack(spacing: 12) {
                    if stats.checkinCount > 0 {
                        Label(stats.checkinCount == 1 ? "1 drumeț a fost aici" : "\(stats.checkinCount) drumeți au fost aici",
                              systemImage: "figure.hiking")
                    }
                    if stats.reportCount > 0 {
                        Label(stats.reportCount == 1 ? "1 raport de condiții" : "\(stats.reportCount) rapoarte de condiții",
                              systemImage: "text.bubble")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var offlineNotice: some View {
        Label("Vezi varianta descărcată pe telefon (fără internet).", systemImage: "arrow.down.circle.fill")
            .font(.footnote.weight(.medium))
            .foregroundStyle(Brand.success)
    }

    private var statsGrid: some View {
        let r = current
        let items: [RoutesStatItem] = [
            RoutesStatItem(title: "Distanță", value: Format.km(r.distanceKm), systemImage: "arrow.left.and.right"),
            RoutesStatItem(title: "Durată", value: Format.duration(minutes: r.durationMinutes), systemImage: "clock"),
            RoutesStatItem(title: "Urcare", value: r.elevationGainM.map { "+\($0) m" } ?? "–", systemImage: "arrow.up.right"),
            RoutesStatItem(title: "Coborâre", value: r.elevationLossM.map { "−\($0) m" } ?? "–", systemImage: "arrow.down.right"),
            RoutesStatItem(title: "Alt. maximă", value: Format.meters(r.maxElevationM), systemImage: "mountain.2"),
            RoutesStatItem(title: "Alt. minimă", value: Format.meters(r.minElevationM), systemImage: "arrow.down.to.line"),
        ]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 12) {
            ForEach(items) { item in
                VStack(spacing: 4) {
                    Image(systemName: item.systemImage).font(.caption).foregroundStyle(Brand.primary)
                    Text(item.value).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    Text(item.title).font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .alporaCard()
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            RoutesActionButton(title: isSaved ? "Salvat" : "Salvează",
                               systemImage: isSaved ? "heart.fill" : "heart",
                               tint: isSaved ? Brand.danger : Brand.primary,
                               isBusy: isSaving) {
                toggleSave()
            }
            downloadButton
            RoutesActionButton(title: "Hărți Apple", systemImage: "car.fill", tint: Brand.primary) {
                openInAppleMaps()
            }
            .disabled(current.startCoordinate == nil)
        }
    }

    @ViewBuilder
    private var downloadButton: some View {
        if let p = offline.progress[route.id] {
            RoutesActionButton(title: "\(Int(p * 100))% · Oprește", systemImage: "xmark.circle", tint: Brand.warning) {
                offline.cancelDownload(route.id)
            }
        } else if let rec = offline.record(route.id), rec.isIncomplete {
            RoutesActionButton(title: "Incomplet · Reia", systemImage: "arrow.clockwise.circle", tint: Brand.warning) {
                offline.startDownload(route: detail ?? rec.route)
            }
        } else if let rec = offline.record(route.id) {
            RoutesActionButton(title: "Descărcat · \(OfflineFormat.bytes(rec.bytes))", systemImage: "checkmark.circle.fill", tint: Brand.success) {
                confirmDeleteDownload = true
            }
        } else {
            RoutesActionButton(title: "Descarcă offline", systemImage: "arrow.down.circle", tint: Brand.primary) {
                guard let full = detail, full.geojson != nil else {
                    alertMessage = "Așteaptă să se încarce traseul, apoi încearcă din nou."
                    return
                }
                offline.startDownload(route: full)
            }
            .disabled(detail?.geojson == nil)
        }
    }

    @ViewBuilder
    private var offlineStatus: some View {
        if let p = offline.progress[route.id] {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: p)
                    .tint(Brand.primary)
                Text("Descarc harta traseului pentru folosire fără semnal…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        if let message = offline.messages[route.id] {
            RoutesInlineBanner(systemImage: "exclamationmark.triangle", text: message, actionTitle: "OK") {
                offline.clearMessage(route.id)
            }
        }
    }

    private var startButton: some View {
        Button {
            showTracking = true
        } label: {
            Label(tracker.isActive ? "Vezi înregistrarea în curs" : "Pornește traseul",
                  systemImage: tracker.isActive ? "record.circle" : "location.north.circle.fill")
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(detail == nil && route.geojson == nil && isLoading)
    }

    private var checkinButton: some View {
        let isPending = !hasCheckedIn && appState.isSignedIn && checkins.isPending(routeId: route.id, userId: appState.userId)
        return Button {
            checkIn()
        } label: {
            HStack {
                if isCheckingIn { ProgressView() }
                Label(hasCheckedIn ? "Ai fost aici" : (isPending ? "Am fost aici · se trimite când ai semnal" : "Am fost aici"),
                      systemImage: hasCheckedIn ? "checkmark.seal.fill" : "mappin.and.ellipse")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
        .tint(hasCheckedIn ? Brand.success : Brand.primary)
        .disabled(hasCheckedIn || isCheckingIn)
    }

    private var mapCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Harta traseului", systemImage: "map").font(.headline)
                Spacer()
                Button {
                    showFullMap = true
                } label: {
                    Label("Ecran complet", systemImage: "arrow.up.left.and.arrow.down.right")
                        .labelStyle(.iconOnly)
                        .font(.headline)
                }
                .accessibilityLabel("Hartă pe tot ecranul")
            }
            Color.clear
                .frame(height: 240)
                .overlay {
                    MapTrailMapPanel(routeSegments: current.geojson?.segments ?? [],
                                     startCoordinate: current.startCoordinate,
                                     endCoordinate: endCoordinate,
                                     showsUserLocation: MapLocationProvider.shared.isAuthorized,
                                     isInteractive: false,
                                     showsControls: false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { showFullMap = true }
        }
        .alporaCard()
    }

    private var endCoordinate: CLLocationCoordinate2D? {
        guard let a = current.endLat, let b = current.endLng else { return nil }
        return CLLocationCoordinate2D(latitude: a, longitude: b)
    }

    @ViewBuilder
    private var textSections: some View {
        let r = current
        let description = nonEmpty(r.description) ?? nonEmpty(r.shortDescription) ?? (detail != nil ? RoutesDisplay.factualDescription(r) : nil)
        if let description {
            sectionCard(title: "Despre traseu", systemImage: "text.alignleft") {
                Text(description).font(.body)
            }
        }
        if let marking = RoutesDisplay.humanizeMarking(r.trailMarking) {
            sectionCard(title: "Marcaj", systemImage: "signpost.right") {
                HStack(spacing: 8) {
                    if let color = RoutesDisplay.markingColor(r.trailMarking) {
                        Circle().fill(color).frame(width: 14, height: 14)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.2)))
                    }
                    Text(marking.prefix(1).uppercased() + String(marking.dropFirst()))
                }
            }
        }
        if let access = nonEmpty(r.accessInfo) {
            sectionCard(title: "Acces", systemImage: "car") { Text(access) }
        }
        if let seasons = RoutesDisplay.seasonsText(r) {
            sectionCard(title: "Sezon recomandat", systemImage: "calendar") { Text(seasons.prefix(1).uppercased() + String(seasons.dropFirst())) }
        }
        if detail != nil {
            sectionCard(title: "Recomandări", systemImage: "lightbulb") {
                Text(nonEmpty(r.recommendations) ?? RoutesDisplay.safetyFallback(r))
            }
            sectionCard(title: "Echipament", systemImage: "backpack") {
                if let gear = nonEmpty(r.gearNotes) {
                    Text(gear)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(RoutesDisplay.gearFallback(r), id: \.self) { item in
                            Label(item, systemImage: "checkmark")
                                .labelStyle(RoutesBulletLabelStyle())
                        }
                    }
                }
            }
        }
        if let warnings = nonEmpty(r.warnings) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Avertismente", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(Brand.danger)
                Text(warnings)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Brand.danger.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Datele traseelor provin din surse deschise (OpenStreetMap) și pot conține erori. Verifică mereu marcajul pe teren și condițiile meteo.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private func sectionCard<Content: View>(title: String, systemImage: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .foregroundStyle(Brand.primary)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alporaCard()
    }

    private func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    // MARK: Actions

    private func toggleSave() {
        guard appState.requireSignIn(), let uid = appState.userId else { return }
        let target = !isSaved
        isSaved = target
        isSaving = true
        Task {
            do {
                try await RoutesService.setSaved(target, routeId: route.id, userId: uid)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } catch {
                isSaved = !target
                alertMessage = RoutesErrorText.isOffline(error)
                    ? "Nu ai internet. Încearcă din nou când ai semnal."
                    : "Nu am putut salva traseul. Încearcă din nou."
            }
            isSaving = false
        }
    }

    private func checkIn() {
        guard appState.requireSignIn(), let uid = appState.userId else { return }
        isCheckingIn = true
        Task {
            switch await checkins.submit(routeId: route.id, userId: uid) {
            case .done:
                hasCheckedIn = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .queued:
                alertMessage = "Nu am putut trimite acum „Am fost aici”. L-am păstrat pe telefon și îl trimitem automat când revine conexiunea."
            case .failed:
                alertMessage = "Traseul nu mai este publicat."
            }
            isCheckingIn = false
        }
    }

    private func openInAppleMaps() {
        guard let c = current.startCoordinate else { return }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: c))
        item.name = "Start: \(current.name)"
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }
}

struct RoutesStatItem: Identifiable {
    let title: String
    let value: String
    let systemImage: String
    var id: String { title }
}

/// Square-ish action button (Salvează / Descarcă / Hărți).
struct RoutesActionButton: View {
    let title: String
    let systemImage: String
    var tint: Color = Brand.primary
    var isBusy: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                if isBusy {
                    ProgressView().frame(height: 22)
                } else {
                    Image(systemName: systemImage).font(.title3).frame(height: 22)
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .padding(.vertical, 6)
            .foregroundStyle(tint)
            .background(Brand.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct RoutesBulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.font(.caption.weight(.bold)).foregroundStyle(Brand.success)
            configuration.title
        }
    }
}

/// Full-screen interactive map of one trail.
struct RoutesFullMapSheet: View {
    let route: Route
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            MapTrailMapPanel(routeSegments: route.geojson?.segments ?? [],
                             startCoordinate: route.startCoordinate,
                             endCoordinate: endCoordinate,
                             showsUserLocation: true)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(route.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Gata") { dismiss() }
                    }
                }
                .onAppear { MapLocationProvider.shared.requestAuthorizationIfNeeded() }
        }
    }

    private var endCoordinate: CLLocationCoordinate2D? {
        guard let a = route.endLat, let b = route.endLng else { return nil }
        return CLLocationCoordinate2D(latitude: a, longitude: b)
    }
}
