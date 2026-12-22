import SwiftUI
import UIKit
import CoreLocation

/// Tab "Trasee": search, filters, sort and every published trail, plus the
/// trails downloaded for offline use (works with no internet).
struct RoutesHomeView: View {
    @State private var catalog = RoutesCatalog.shared
    @State private var offline = OfflineStore.shared
    @State private var location = MapLocationProvider.shared
    @State private var searchText = ""
    @State private var filters = RoutesFilterState()
    @State private var showFilters = false
    @State private var tracker = TrackingManager.shared
    @State private var recordingRoute: Route?
    @State private var showRecording = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if tracker.isActive, let route = tracker.activeRoute {
                        Button {
                            recordingRoute = route
                            showRecording = true
                        } label: {
                            RoutesRecordingBanner(tracker: tracker)
                        }
                        .buttonStyle(.plain)
                    }

                    chipsRow

                    if searchText.isEmpty && filters.activeFilterCount == 0 {
                        recordedTracksLink
                    }

                    if searchText.isEmpty && filters.activeFilterCount == 0 && !offline.records.isEmpty {
                        offlineSection
                    }

                    if let error = catalog.errorMessage {
                        RoutesInlineBanner(
                            systemImage: "wifi.exclamationmark",
                            text: catalog.routes.isEmpty
                                ? (offline.records.isEmpty ? error : "\(error) Traseele descărcate merg și fără internet.")
                                : "\(error) Afișez lista salvată.",
                            actionTitle: "Reîncearcă"
                        ) {
                            Task { await catalog.load(force: true) }
                        }
                    }

                    if filters.sort == .nearby && location.isDenied {
                        RoutesInlineBanner(
                            systemImage: "location.slash",
                            text: "Localizarea e oprită pentru Alpora. Activeaz-o din Setări ca să vezi traseele din apropiere.",
                            actionTitle: "Setări"
                        ) {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }

                    content
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Brand.background)
            .navigationTitle("Trasee")
            .searchable(text: $searchText, prompt: "Caută traseu, masiv sau județ")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SOSButton() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showFilters = true
                    } label: {
                        Image(systemName: filters.activeFilterCount > 0
                              ? "line.3.horizontal.decrease.circle.fill"
                              : "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityLabel("Filtre și sortare")
                }
            }
            .navigationDestination(for: Route.self) { RouteDetailView(route: $0) }
            .navigationDestination(isPresented: $showRecording) {
                if let recordingRoute { RouteTrackingView(route: recordingRoute) }
            }
            .refreshable { await catalog.load(force: true) }
            .task {
                // Normally done at launch; repeated here in case the phone was still locked then.
                TrackingManager.resumeInterruptedRecordingIfNeeded()
                await catalog.load()
            }
            .sheet(isPresented: $showFilters) {
                RoutesFilterSheet(filters: $filters, massifs: catalog.massifs)
            }
            .onChange(of: filters.sort) { _, sort in
                if sort == .nearby { location.requestLocation() }
            }
        }
    }

    // MARK: Data

    private var filteredRoutes: [Route] {
        let query = RoutesDisplay.searchKey(searchText.trimmingCharacters(in: .whitespacesAndNewlines))
        let base = catalog.routes.filter { filters.matches($0) }
        guard !query.isEmpty else { return base }
        return base.filter { r in
            let haystack = [r.name, r.mountainGroup ?? "", r.county ?? "", r.region ?? ""].joined(separator: " ")
            return RoutesDisplay.searchKey(haystack).contains(query)
        }
    }

    private var sortedRoutes: [Route] {
        let list = filteredRoutes
        switch filters.sort {
        case .name:
            return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .nearby:
            guard let here = location.location else {
                return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
            return list.sorted { distance($0, from: here) < distance($1, from: here) }
        case .shortest:
            return list.sorted { ($0.distanceKm ?? .greatestFiniteMagnitude) < ($1.distanceKm ?? .greatestFiniteMagnitude) }
        case .longest:
            return list.sorted { ($0.distanceKm ?? -1) > ($1.distanceKm ?? -1) }
        case .elevationGain:
            return list.sorted { ($0.elevationGainM ?? -1) > ($1.elevationGainM ?? -1) }
        }
    }

    private func distance(_ r: Route, from here: CLLocation) -> CLLocationDistance {
        guard let c = r.startCoordinate else { return .greatestFiniteMagnitude }
        return here.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
    }

    /// Group by massif only for the alphabetical view of the whole catalogue.
    private var groupsByMassif: Bool {
        filters.sort == .name && filters.massif == nil && searchText.isEmpty
    }

    private var massifGroups: [RoutesMassifGroup] {
        let grouped = Dictionary(grouping: sortedRoutes) { Massifs.displayName($0.mountainGroup) }
        return grouped
            .map { RoutesMassifGroup(name: $0.key, routes: $0.value) }
            .sorted { a, b in
                if a.name == "Altele" { return false }
                if b.name == "Altele" { return true }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    // MARK: Sections

    @ViewBuilder
    private var content: some View {
        let routes = sortedRoutes
        if catalog.routes.isEmpty && catalog.isLoading {
            HStack {
                Spacer()
                ProgressView("Se încarcă traseele…")
                Spacer()
            }
            .padding(.vertical, 60)
        } else if catalog.routes.isEmpty {
            if catalog.errorMessage == nil {
                ContentUnavailableView("Niciun traseu", systemImage: "map",
                                       description: Text("Nu am găsit trasee publicate."))
            }
        } else if routes.isEmpty {
            if !searchText.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                ContentUnavailableView {
                    Label("Niciun traseu", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("Niciun traseu nu se potrivește filtrelor alese.")
                } actions: {
                    Button("Resetează filtrele") {
                        let sort = filters.sort
                        filters = RoutesFilterState()
                        filters.sort = sort
                    }
                }
            }
        } else {
            Text(RoutesCountText.trails(routes.count))
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if groupsByMassif {
                ForEach(massifGroups) { group in
                    Section {
                        ForEach(group.routes) { route in card(route) }
                    } header: {
                        HStack(alignment: .firstTextBaseline) {
                            Text(group.name).font(.title3.weight(.bold))
                            Spacer()
                            Text(RoutesCountText.trails(group.routes.count))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 8)
                    }
                }
            } else {
                ForEach(routes) { route in card(route) }
            }
        }
    }

    private func card(_ route: Route) -> some View {
        NavigationLink(value: route) {
            RoutesCard(route: route,
                       distanceText: filters.sort == .nearby ? RoutesDisplay.distanceFromUser(route, location: location.location) : nil,
                       isDownloaded: offline.isDownloaded(route.id))
        }
        .buttonStyle(.plain)
    }

    private var recordedTracksLink: some View {
        NavigationLink {
            RecordedTracksView()
        } label: {
            HStack {
                Label("Traseele mele înregistrate", systemImage: "figure.hiking")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .alporaCard()
        }
        .buttonStyle(.plain)
    }

    private var chipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Picker("Sortează", selection: $filters.sort) {
                        ForEach(RoutesSortOption.allCases) { option in
                            Label(option.label, systemImage: option.systemImage).tag(option)
                        }
                    }
                } label: {
                    RoutesChip(title: filters.sort == .name ? "Sortare" : filters.sort.label,
                               systemImage: "arrow.up.arrow.down", isActive: filters.sort != .name)
                }

                Menu {
                    Picker("Masiv", selection: $filters.massif) {
                        Text("Toate masivele").tag(String?.none)
                        ForEach(catalog.massifs, id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                } label: {
                    RoutesChip(title: filters.massif ?? "Masiv", systemImage: "mountain.2", isActive: filters.massif != nil)
                }

                Menu {
                    Picker("Dificultate", selection: $filters.difficulty) {
                        Text("Toate").tag(Difficulty?.none)
                        ForEach(Difficulty.allCases) { Text($0.label).tag(Difficulty?.some($0)) }
                    }
                } label: {
                    RoutesChip(title: filters.difficulty?.label ?? "Dificultate", systemImage: "gauge.with.dots.needle.33percent",
                               isActive: filters.difficulty != nil)
                }

                Button { filters.winterOnly.toggle() } label: {
                    RoutesChip(title: "Iarnă", systemImage: "snowflake", isActive: filters.winterOnly)
                }
                Button { filters.familyOnly.toggle() } label: {
                    RoutesChip(title: "Familie", systemImage: "figure.and.child.holdinghands", isActive: filters.familyOnly)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var offlineSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Descărcate pentru offline", systemImage: "arrow.down.circle.fill")
                    .font(.headline)
                    .foregroundStyle(Brand.primary)
                Spacer()
                NavigationLink {
                    RoutesOfflineManagerView()
                } label: {
                    Text("Gestionează").font(.subheadline)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(offline.sortedRecords) { record in
                        NavigationLink(value: record.route) {
                            RoutesOfflineMiniCard(record: record)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .alporaCard()
    }
}

/// "Înregistrare în curs". Its own view, so a new GPS point redraws only this
/// and not the whole list.
struct RoutesRecordingBanner: View {
    let tracker: TrackingManager

    var body: some View {
        let isPaused = tracker.phase == .paused
        HStack(spacing: 12) {
            Image(systemName: isPaused ? "pause.circle.fill" : "record.circle")
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text(isPaused ? "Înregistrare în pauză" : "Înregistrare în curs")
                    .font(.headline)
                Text("\(tracker.activeRoute?.name ?? "Traseu") · \(TrackingFormat.distance(tracker.distanceMeters))")
                    .font(.footnote)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.bold))
        }
        .padding(14)
        .foregroundStyle(.white)
        .background(isPaused ? Brand.warning : Brand.success,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct RoutesMassifGroup: Identifiable {
    let name: String
    let routes: [Route]
    var id: String { name }
}

/// Filter chip.
struct RoutesChip: View {
    let title: String
    let systemImage: String
    var isActive: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage).font(.caption)
            Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(isActive ? Brand.primary : Brand.card, in: Capsule())
        .foregroundStyle(isActive ? Color.white : Color.primary)
        .overlay(Capsule().strokeBorder(Color.primary.opacity(isActive ? 0 : 0.08)))
    }
}

/// Small banner with an action (errors, permissions).
struct RoutesInlineBanner: View {
    let systemImage: String
    let text: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(Brand.warning)
            Text(text)
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.footnote.weight(.semibold))
            }
        }
        .padding(12)
        .background(Brand.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Romanian plural for trail counts.
enum RoutesCountText {
    static func trails(_ n: Int) -> String {
        if n == 0 { return "Niciun traseu" }
        if n == 1 { return "1 traseu" }
        let lastTwo = n % 100
        if n < 20 || (lastTwo >= 1 && lastTwo <= 19) { return "\(n) trasee" }
        return "\(n) de trasee"
    }
}
