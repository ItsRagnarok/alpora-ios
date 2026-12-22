import SwiftUI
import MapKit

/// Tab "Hartă": every published trail as a clustered pin on the Mapbox
/// Outdoors map. Tap a pin -> short card -> RouteDetailView.
struct MapHomeView: View {
    @State private var catalog = RoutesCatalog.shared
    @State private var offline = OfflineStore.shared
    @State private var selectedId: UUID?
    @State private var selectedDetail: Route?
    @State private var massif: String?
    @State private var camera: MapCameraRequest?

    private var visibleRoutes: [Route] {
        let all = catalog.routes.isEmpty ? offline.sortedRecords.map(\.route) : catalog.routes
        guard let massif else { return all }
        return all.filter { $0.mountainGroup == massif }
    }

    private var pins: [MapRoutePin] { visibleRoutes.compactMap(MapRoutePin.init(route:)) }

    private var selectedRoute: Route? {
        guard let selectedId else { return nil }
        return catalog.route(id: selectedId) ?? offline.route(selectedId)
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                MapTrailMapPanel(routeSegments: selectedDetail?.geojson?.segments ?? [],
                                 startCoordinate: selectedDetail?.startCoordinate,
                                 endCoordinate: endCoordinate(selectedDetail),
                                 pins: pins,
                                 showsUserLocation: MapLocationProvider.shared.isAuthorized,
                                 camera: $camera,
                                 onSelectPin: { id in
                                     withAnimation(.spring(duration: 0.3)) { selectedId = id }
                                 })

                VStack(spacing: 10) {
                    if catalog.isLoading && catalog.routes.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Se încarcă traseele…").font(.subheadline)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                    } else if let error = catalog.errorMessage, catalog.routes.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "wifi.exclamationmark")
                            Text(offline.records.isEmpty ? error : "\(error) Afișez traseele descărcate.")
                                .font(.footnote)
                            Button("Reîncearcă") { Task { await catalog.load(force: true) } }
                                .font(.footnote.weight(.semibold))
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    if let route = selectedRoute {
                        MapRoutePreviewCard(route: route, isDownloaded: offline.isDownloaded(route.id)) {
                            withAnimation(.spring(duration: 0.3)) { selectedId = nil }
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 28)
            }
            .navigationTitle("Hartă")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SOSButton() }
                ToolbarItem(placement: .topBarTrailing) { massifMenu }
            }
            .navigationDestination(for: Route.self) { RouteDetailView(route: $0) }
            .task {
                // Location is asked for only when the user taps "locația mea".
                await catalog.load()
                await offline.pruneBrowseCache()
            }
            .task(id: selectedId) { await loadSelectedDetail() }
            .onChange(of: massif) { _, _ in
                selectedId = nil
                camera = MapCameraRequest(kind: .fitContent)
            }
        }
    }

    private var massifMenu: some View {
        Menu {
            Button {
                massif = nil
            } label: {
                if massif == nil { Label("Toate masivele", systemImage: "checkmark") } else { Text("Toate masivele") }
            }
            Divider()
            ForEach(catalog.massifs, id: \.self) { name in
                Button {
                    massif = name
                } label: {
                    if massif == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
        } label: {
            Label(massif ?? "Masiv", systemImage: massif == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("Filtrează după masiv")
    }

    private func endCoordinate(_ r: Route?) -> CLLocationCoordinate2D? {
        guard let r, let a = r.endLat, let b = r.endLng else { return nil }
        return CLLocationCoordinate2D(latitude: a, longitude: b)
    }

    /// Loads the geometry of the selected route so its line shows on the map.
    private func loadSelectedDetail() async {
        guard let id = selectedId else {
            selectedDetail = nil
            return
        }
        if let stored = offline.route(id) {
            selectedDetail = stored
            return
        }
        guard let route = selectedRoute else { return }
        selectedDetail = nil
        if let res = try? await RoutesService.fetchDetail(slug: route.slug), selectedId == id {
            selectedDetail = res.route
        }
    }
}

/// Bottom card for the selected pin.
struct MapRoutePreviewCard: View {
    let route: Route
    var isDownloaded: Bool = false
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Color.clear
                    .frame(width: 72, height: 72)
                    .overlay { RoutesCoverImage(urlString: route.coverImageUrl, width: 250) }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text(route.name)
                        .font(.headline)
                        .lineLimit(2)
                    Text(Massifs.displayName(route.mountainGroup))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        RoutesDifficultyBadge(difficulty: route.difficulty)
                        if isDownloaded {
                            Label("Offline", systemImage: "arrow.down.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Brand.success)
                        }
                    }
                }
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Închide")
            }

            HStack(spacing: 14) {
                RoutesStatLabel(systemImage: "arrow.left.and.right", text: Format.km(route.distanceKm))
                RoutesStatLabel(systemImage: "clock", text: Format.duration(minutes: route.durationMinutes))
                RoutesStatLabel(systemImage: "arrow.up.right", text: route.elevationGainM.map { "+\($0) m" } ?? "–")
            }

            NavigationLink(value: route) {
                Text("Vezi traseul")
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
    }
}
