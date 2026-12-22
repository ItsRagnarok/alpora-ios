import SwiftUI

/// Downloaded trails: open, delete, see storage used, clear the map cache.
struct RoutesOfflineManagerView: View {
    @State private var offline = OfflineStore.shared
    @State private var storage: (downloads: Int64, total: Int64)?
    @State private var isClearing = false
    @State private var pendingDelete: OfflineRouteRecord?

    var body: some View {
        List {
            Section {
                if offline.records.isEmpty {
                    Text("Nu ai descărcat încă niciun traseu. Deschide un traseu și apasă „Descarcă offline” înainte să pleci pe munte.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(offline.sortedRecords) { record in
                        NavigationLink(value: record.route) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.route.name).font(.body.weight(.medium))
                                Text("\(Massifs.displayName(record.route.mountainGroup)) · \(OfflineFormat.bytes(record.bytes)) · \(Format.dayFormatter.string(from: record.savedAt))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let p = offline.progress[record.id] {
                                    ProgressView(value: p)
                                } else if record.isIncomplete {
                                    Text("Incomplet: harta nu e detaliată peste tot")
                                        .font(.caption)
                                        .foregroundStyle(Brand.warning)
                                }
                            }
                        }
                        .swipeActions(edge: .leading) {
                            if record.isIncomplete && !offline.isDownloading(record.id) {
                                Button {
                                    offline.startDownload(route: record.route)
                                } label: {
                                    Label("Reia", systemImage: "arrow.clockwise")
                                }
                                .tint(Brand.warning)
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                pendingDelete = record
                            } label: {
                                Label("Șterge", systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                Text("Trasee descărcate")
            } footer: {
                Text("Traseele descărcate (hartă, descriere, profil altimetric) merg fără semnal. GPS-ul funcționează și fără internet. Pentru un traseu incomplet, trage spre dreapta și apasă „Reia”.")
            }

            Section("Spațiu ocupat") {
                LabeledContent("Trasee descărcate") {
                    Text(storage.map { OfflineFormat.bytes($0.downloads) } ?? "…")
                }
                LabeledContent("Total (cu cache-ul hărții)") {
                    Text(storage.map { OfflineFormat.bytes($0.total) } ?? "…")
                }
                Button {
                    Task {
                        isClearing = true
                        await offline.pruneBrowseCache(maxBytes: 0)
                        storage = await offline.storageBytes()
                        isClearing = false
                    }
                } label: {
                    HStack {
                        Text("Golește cache-ul hărții")
                        if isClearing { Spacer(); ProgressView() }
                    }
                }
                .disabled(isClearing)
            }
        }
        .navigationTitle("Offline")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: offline.records.count) { storage = await offline.storageBytes() }
        .confirmationDialog("Ștergi traseul descărcat?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingDelete) { record in
            Button("Șterge „\(record.route.name)”", role: .destructive) {
                offline.delete(record.id)
            }
            Button("Anulează", role: .cancel) {}
        } message: { _ in
            Text("Harta și datele traseului vor fi șterse de pe telefon.")
        }
    }
}
