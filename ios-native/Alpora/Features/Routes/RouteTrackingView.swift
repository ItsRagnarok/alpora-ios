import SwiftUI
import UIKit
import CoreLocation

/// GPS recording on a trail: live position, trail line, distance, time,
/// altitude, D+, remaining distance and an off-route warning (> 80 m).
/// Pushed inside a NavigationStack (not a modal), so the global SOS works.
/// If another trail is already being recorded, that recording is shown.
struct RouteTrackingView: View {
    private let requestedRoute: Route

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var tracker = TrackingManager.shared
    @State private var hasAppeared = false
    @State private var isDone = false
    @State private var camera: MapCameraRequest?
    @State private var showFinishDialog = false
    @State private var keepScreenOn = true
    @State private var checkin: TrackingCheckinState = .idle

    init(route: Route) {
        requestedRoute = route
    }

    private var isActive: Bool { tracker.isActive }
    private var route: Route {
        tracker.phase == .idle ? requestedRoute : (tracker.activeRoute ?? requestedRoute)
    }

    var body: some View {
        Group {
            if tracker.phase == .finished && hasAppeared {
                TrackingSummaryView(route: route, tracker: tracker, checkin: checkin,
                                    onCheckIn: { Task { await performCheckIn(force: true) } },
                                    onSignIn: { _ = appState.requireSignIn() },
                                    onRetrySave: { tracker.saveRecording() },
                                    onDone: {
                                        isDone = true
                                        dismiss()
                                    })
            } else {
                trackingContent
            }
        }
        .navigationTitle(route.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isActive)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { SOSButton() }
        }
        .onAppear {
            if !hasAppeared {
                // A summary left open earlier: start fresh. (Coming back from a
                // covering screen also calls onAppear and keeps the summary.)
                tracker.reset()
                hasAppeared = true
            }
            tracker.configure(route: requestedRoute)
            if isActive {
                UIApplication.shared.isIdleTimerDisabled = keepScreenOn
                if camera == nil { camera = MapCameraRequest(kind: .followUser) }
            }
        }
        .onDisappear {
            // Covering screens (SOS, sign-in) also trigger onDisappear: a
            // recording stops only via "Termină".
            if isDone { tracker.reset() }
            if !isActive {
                tracker.stopViewing()
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
        .onChange(of: tracker.phase) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = keepScreenOn && (phase == .recording || phase == .paused)
            if phase == .recording, tracker.track.isEmpty {
                camera = MapCameraRequest(kind: .followUser)
            }
            if phase == .finished {
                Task { await performCheckIn(force: false) }
            }
        }
        .onChange(of: keepScreenOn) { _, on in
            UIApplication.shared.isIdleTimerDisabled = on && isActive
        }
        .onChange(of: appState.isSignedIn) { _, signedIn in
            if signedIn, checkin == .needsAccount {
                Task { await performCheckIn(force: true) }
            }
        }
        .confirmationDialog("Termini traseul?", isPresented: $showFinishDialog, titleVisibility: .visible) {
            Button("Termină și salvează") { tracker.finish() }
            Button("Renunță la înregistrare", role: .destructive) {
                tracker.discard()
                // The discarded recording may have been on another trail than this screen's.
                tracker.configure(route: requestedRoute)
            }
            Button("Continuă", role: .cancel) {}
        } message: {
            Text("Înregistrarea se salvează pe telefon, în „Traseele mele înregistrate”, și marcăm traseul ca „Am fost aici” în profilul tău.")
        }
    }

    // MARK: Live screen

    private var trackingContent: some View {
        MapTrailMapPanel(routeSegments: route.geojson?.segments ?? [],
                         startCoordinate: route.startCoordinate,
                         endCoordinate: endCoordinate,
                         trackCoordinates: tracker.track,
                         showsUserLocation: true,
                         camera: $camera)
            .safeAreaInset(edge: .top) {
                VStack(spacing: 8) {
                    if tracker.isOffRoute {
                        offRouteBanner
                            .transition(.move(edge: .top).combined(with: .opacity))
                    } else if tracker.isInMissingSection {
                        infoBanner("Porțiune fără date pe hartă. Urmează marcajul de pe teren.", systemImage: "questionmark.diamond")
                    } else if tracker.phase == .recording, !tracker.hasBeenOnRoute,
                              let d = tracker.distanceFromRoute, d > TrackingManager.offRouteThreshold {
                        infoBanner("Ești la \(TrackingFormat.distance(d)) de traseu.", systemImage: "figure.walk")
                    }
                    if tracker.phase == .recording, let since = tracker.gpsWeakSince {
                        TimelineView(.periodic(from: .now, by: 5)) { context in
                            if context.date.timeIntervalSince(since) >= 30 {
                                infoBanner("Semnal GPS slab. Distanța se măsoară din nou când revine semnalul.",
                                           systemImage: "antenna.radiowaves.left.and.right.slash")
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 12) {
                    if tracker.permissionDenied {
                        permissionCard("Alpora nu are acces la localizare. Activeaz-o din Setări ca să înregistrezi traseul.")
                    } else if tracker.needsPreciseLocation {
                        permissionCard("Activează „Locație precisă” pentru Alpora din Setări. Fără ea, distanța și traseul nu pot fi înregistrate.")
                    }
                    metricsCard
                    controls
                }
                .padding(12)
                .background(.regularMaterial)
            }
            .animation(.easeInOut(duration: 0.25), value: tracker.isOffRoute)
    }

    private var endCoordinate: CLLocationCoordinate2D? {
        guard let a = route.endLat, let b = route.endLng else { return nil }
        return CLLocationCoordinate2D(latitude: a, longitude: b)
    }

    private var offRouteBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Ai ieșit de pe traseu").font(.headline)
                if let d = tracker.distanceFromRoute {
                    Text("Ești la ~\(TrackingFormat.distance(d)) de linia traseului. Verifică marcajul.")
                        .font(.footnote)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .foregroundStyle(.white)
        .background(Brand.danger, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func infoBanner(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.footnote.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var metricsCard: some View {
        VStack(spacing: 10) {
            HStack {
                TrackingMetric(title: "Distanță", value: TrackingFormat.distance(tracker.distanceMeters))
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    TrackingMetric(title: "Timp", value: TrackingFormat.clock(tracker.elapsed(at: context.date)))
                }
                TrackingMetric(title: "Rămas (estimat)", value: tracker.remainingMeters.map { TrackingFormat.distance($0) } ?? "–")
            }
            HStack {
                TrackingMetric(title: "Altitudine", value: tracker.altitude.map { "\(Int($0.rounded())) m" } ?? "–")
                TrackingMetric(title: "Urcare (D+)", value: "+\(Int(tracker.elevationGain.rounded())) m")
                TrackingMetric(title: "Față de traseu",
                               value: tracker.hasRouteLine ? (tracker.distanceFromRoute.map { TrackingFormat.distance($0) } ?? "–") : "–",
                               tint: tracker.isOffRoute ? Brand.danger : nil)
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch tracker.phase {
        case .idle:
            VStack(spacing: 8) {
                Button {
                    tracker.start()
                } label: {
                    Label("Pornește înregistrarea", systemImage: "record.circle")
                }
                .buttonStyle(PrimaryButtonStyle())
                Toggle("Ține ecranul aprins", isOn: $keepScreenOn)
                    .font(.footnote)
                Text("Înregistrarea continuă și cu ecranul blocat. Pentru siguranță, alege „Permite întotdeauna” la localizare.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .recording, .paused:
            HStack(spacing: 10) {
                if tracker.phase == .recording {
                    Button {
                        tracker.pause()
                    } label: {
                        Label("Pauză", systemImage: "pause.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle(color: Brand.warning))
                } else {
                    Button {
                        tracker.resume()
                    } label: {
                        Label("Continuă", systemImage: "play.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle(color: Brand.success))
                }
                Button {
                    showFinishDialog = true
                } label: {
                    Label("Termină", systemImage: "stop.fill")
                }
                .buttonStyle(PrimaryButtonStyle(color: Brand.danger))
            }
        case .finished:
            EmptyView()
        }
    }

    private func permissionCard(_ text: String) -> some View {
        RoutesInlineBanner(systemImage: "location.slash",
                           text: text,
                           actionTitle: "Setări") {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
    }

    // MARK: Check-in ("Am fost aici"), same as the web: route_checkins insert

    private func performCheckIn(force: Bool) async {
        switch checkin {
        case .sending, .done: return
        default: break
        }
        if !force && tracker.distanceMeters < 100 {
            checkin = .tooShort
            return
        }
        guard let uid = appState.userId else {
            RoutesCheckinQueue.shared.addWithoutAccount(routeId: route.id)
            checkin = .needsAccount
            return
        }
        checkin = .sending
        switch await RoutesCheckinQueue.shared.submit(routeId: route.id, userId: uid) {
        case .done(let isNew): checkin = .done(isNew: isNew)
        case .queued: checkin = .queued
        case .failed: checkin = .failed("Traseul nu mai este publicat, așa că nu am putut salva „Am fost aici”.")
        }
    }
}

enum TrackingCheckinState: Equatable {
    case idle
    case tooShort
    case needsAccount
    case sending
    case done(isNew: Bool)
    /// Kept on the phone, sent automatically later.
    case queued
    case failed(String)
}

struct TrackingMetric: View {
    let title: String
    let value: String
    var tint: Color? = nil

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(tint ?? Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// End-of-hike summary + check-in status.
struct TrackingSummaryView: View {
    let route: Route
    let tracker: TrackingManager
    let checkin: TrackingCheckinState
    let onCheckIn: () -> Void
    let onSignIn: () -> Void
    let onRetrySave: () -> Void
    let onDone: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    Image(systemName: "flag.checkered.2.crossed")
                        .font(.system(size: 44))
                        .foregroundStyle(Brand.primary)
                    Text("Bravo! Ai terminat traseul")
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text(route.name)
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 12)

                Color.clear
                    .frame(height: 220)
                    .overlay {
                        MapTrailMapPanel(routeSegments: route.geojson?.segments ?? [],
                                         startCoordinate: route.startCoordinate,
                                         trackCoordinates: tracker.track,
                                         showsUserLocation: false,
                                         isInteractive: false,
                                         showsControls: false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    TrackingMetric(title: "Distanță parcursă", value: TrackingFormat.distance(tracker.distanceMeters))
                    TrackingMetric(title: "Timp în mișcare", value: TrackingFormat.clock(tracker.elapsed(at: Date())))
                    TrackingMetric(title: "Urcare (D+)", value: "+\(Int(tracker.elevationGain.rounded())) m")
                    TrackingMetric(title: "Altitudine maximă", value: tracker.maxAltitude.map { "\(Int($0.rounded())) m" } ?? "–")
                }
                .alporaCard()

                saveStatus

                checkinCard

                Button("Gata", action: onDone)
                    .buttonStyle(PrimaryButtonStyle())
            }
            .padding(16)
        }
        .background(Brand.background)
    }

    @ViewBuilder
    private var saveStatus: some View {
        switch tracker.saveState {
        case .none:
            EmptyView()
        case .saved:
            Label("Înregistrarea e salvată pe telefon, în Trasee › Traseele mele înregistrate.", systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(Brand.success)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .tooShort:
            Label("Înregistrarea e prea scurtă ca să fie salvată.", systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .failed:
            RoutesInlineBanner(systemImage: "exclamationmark.triangle",
                               text: "Nu am putut salva înregistrarea. Eliberează spațiu pe telefon și încearcă din nou.",
                               actionTitle: "Reîncearcă", action: onRetrySave)
        }
    }

    @ViewBuilder
    private var checkinCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(iconColor)
            VStack(alignment: .leading, spacing: 8) {
                Text(message).font(.subheadline)
                switch checkin {
                case .needsAccount:
                    Button("Intră în cont", action: onSignIn).font(.subheadline.weight(.semibold))
                case .tooShort:
                    Button("Marchează „Am fost aici” oricum", action: onCheckIn).font(.subheadline.weight(.semibold))
                case .queued:
                    Button("Reîncearcă acum", action: onCheckIn).font(.subheadline.weight(.semibold))
                case .sending:
                    ProgressView()
                default:
                    EmptyView()
                }
            }
            Spacer(minLength: 0)
        }
        .alporaCard()
    }

    private var icon: String {
        switch checkin {
        case .done: return "checkmark.seal.fill"
        case .queued: return "clock.arrow.circlepath"
        case .failed: return "exclamationmark.triangle.fill"
        default: return "mappin.and.ellipse"
        }
    }

    private var iconColor: Color {
        switch checkin {
        case .done: return Brand.success
        case .failed: return Brand.warning
        default: return Brand.primary
        }
    }

    private var message: String {
        switch checkin {
        case .idle, .sending: return "Marcăm traseul ca „Am fost aici”…"
        case .tooShort: return "Înregistrarea e foarte scurtă, așa că nu am marcat traseul automat."
        case .needsAccount: return "Intră în cont ca să marchezi traseul ca „Am fost aici” și să primești punctele. Îl păstrăm pe telefon până atunci."
        case .done(let isNew):
            return isNew ? "Traseul a fost adăugat în profilul tău la „Am fost aici”."
                         : "Traseul era deja marcat ca „Am fost aici” în profilul tău."
        case .queued:
            return "Nu am putut trimite acum „Am fost aici”. L-am păstrat pe telefon și îl trimitem automat când revine conexiunea."
        case .failed(let text): return text
        }
    }
}
