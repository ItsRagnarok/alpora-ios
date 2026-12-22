import SwiftUI

enum RoutesSortOption: String, CaseIterable, Identifiable {
    case name, nearby, shortest, longest, elevationGain
    var id: String { rawValue }

    var label: String {
        switch self {
        case .name: return "Alfabetic (pe masive)"
        case .nearby: return "Aproape de mine"
        case .shortest: return "Cele mai scurte"
        case .longest: return "Cele mai lungi"
        case .elevationGain: return "Diferență de nivel"
        }
    }

    var systemImage: String {
        switch self {
        case .name: return "textformat"
        case .nearby: return "location"
        case .shortest: return "arrow.down.right.and.arrow.up.left"
        case .longest: return "arrow.up.left.and.arrow.down.right"
        case .elevationGain: return "arrow.up.right"
        }
    }
}

struct RoutesFilterState: Equatable {
    var massif: String?
    var difficulty: Difficulty?
    var winterOnly = false
    var familyOnly = false
    var sort: RoutesSortOption = .name

    var activeFilterCount: Int {
        (massif == nil ? 0 : 1) + (difficulty == nil ? 0 : 1) + (winterOnly ? 1 : 0) + (familyOnly ? 1 : 0)
    }

    func matches(_ r: Route) -> Bool {
        if let massif, r.mountainGroup != massif { return false }
        if let difficulty, r.difficulty != difficulty { return false }
        if winterOnly, r.isWinterRoute != true { return false }
        if familyOnly, r.familyFriendly != true { return false }
        return true
    }
}

/// Filters + sort for the Trasee list.
struct RoutesFilterSheet: View {
    @Binding var filters: RoutesFilterState
    let massifs: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Sortare") {
                    Picker("Sortează", selection: $filters.sort) {
                        ForEach(RoutesSortOption.allCases) { option in
                            Label(option.label, systemImage: option.systemImage).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section("Masiv") {
                    Picker("Masiv", selection: $filters.massif) {
                        Text("Toate masivele").tag(String?.none)
                        ForEach(massifs, id: \.self) { name in
                            Text(name).tag(String?.some(name))
                        }
                    }
                    .pickerStyle(.navigationLink)
                }

                Section("Dificultate") {
                    Picker("Dificultate", selection: $filters.difficulty) {
                        Text("Toate").tag(Difficulty?.none)
                        ForEach(Difficulty.allCases) { d in
                            Text(d.label).tag(Difficulty?.some(d))
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Toggle(isOn: $filters.winterOnly) {
                        Label("Trasee de iarnă", systemImage: "snowflake")
                    }
                    Toggle(isOn: $filters.familyOnly) {
                        Label("Potrivite pentru familie", systemImage: "figure.and.child.holdinghands")
                    }
                } header: {
                    Text("Altele")
                }

                if filters.activeFilterCount > 0 {
                    Section {
                        Button("Resetează filtrele", role: .destructive) {
                            let sort = filters.sort
                            filters = RoutesFilterState()
                            filters.sort = sort
                        }
                    }
                }
            }
            .navigationTitle("Filtre")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Gata") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
