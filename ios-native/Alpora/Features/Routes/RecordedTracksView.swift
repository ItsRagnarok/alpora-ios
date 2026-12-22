import SwiftUI

/// "Traseele mele înregistrate": finished GPS recordings kept on this phone.
/// Push it inside a NavigationStack.
struct RecordedTracksView: View {
    @State private var recordings: [TrackingRecording]?
    @State private var pendingDelete: TrackingRecording?

    var body: some View {
        Group {
            if let recordings {
                if recordings.isEmpty {
                    ContentUnavailableView("Nicio înregistrare", systemImage: "record.circle",
                                           description: Text("Deschide un traseu și apasă „Pornește traseul”. Când termini, înregistrarea apare aici."))
                } else {
                    list(recordings)
                }
            } else {
                ProgressView("Se încarcă înregistrările…")
            }
        }
        .navigationTitle("Traseele mele înregistrate")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .confirmationDialog("Ștergi înregistrarea?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingDelete) { recording in
            Button("Șterge", role: .destructive) { delete(recording) }
            Button("Anulează", role: .cancel) {}
        } message: { _ in
            Text("Înregistrarea e doar pe telefonul tău și nu poate fi recuperată.")
        }
    }

    private func list(_ recordings: [TrackingRecording]) -> some View {
        List {
            Section {
                ForEach(recordings) { recording in
                    NavigationLink {
                        RecordedTrackDetailView(recording: recording) { delete(recording) }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(recording.routeName).font(.body.weight(.medium))
                            Text("\(Format.dayFormatter.string(from: recording.startDate)) · \(TrackingFormat.distance(recording.distanceMeters)) · \(TrackingFormat.clock(recording.movingSeconds))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            pendingDelete = recording
                        } label: {
                            Label("Șterge", systemImage: "trash")
                        }
                    }
                }
            } footer: {
                Text("Înregistrările sunt păstrate doar pe acest telefon.")
            }
        }
    }

    private func load() async {
        recordings = await Task.detached(priority: .userInitiated) { TrackingRecordingStore.loadAll() }.value
    }

    private func delete(_ recording: TrackingRecording) {
        TrackingRecordingStore.delete(recording.id)
        recordings?.removeAll { $0.id == recording.id }
    }
}

/// One recording: map, figures, GPX export, delete.
struct RecordedTrackDetailView: View {
    let recording: TrackingRecording
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var gpxURL: URL?
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(recording.routeName).font(.title2.weight(.bold))
                    Text("\(Format.dateTimeFormatter.string(from: recording.startDate)) – \(Format.dateTimeFormatter.string(from: recording.endDate))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Color.clear
                    .frame(height: 320)
                    .overlay {
                        // Drawn as a route line so the map fits it on screen.
                        MapTrailMapPanel(routeSegments: recording.segments.map { $0.map(\.coordinate) },
                                         startCoordinate: recording.points.first?.coordinate,
                                         endCoordinate: recording.points.last?.coordinate,
                                         showsUserLocation: false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    TrackingMetric(title: "Distanță parcursă", value: TrackingFormat.distance(recording.distanceMeters))
                    TrackingMetric(title: "Timp fără pauze", value: TrackingFormat.clock(recording.movingSeconds))
                    TrackingMetric(title: "Urcare (D+)", value: "+\(Int(recording.elevationGain.rounded())) m")
                    TrackingMetric(title: "Altitudine maximă", value: recording.maxAltitude.map { "\(Int($0.rounded())) m" } ?? "–")
                }
                .alporaCard()

                if let gpxURL {
                    ShareLink(item: gpxURL) {
                        Label("Distribuie ca GPX", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }

                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Șterge înregistrarea", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(Brand.danger)
            }
            .padding(16)
        }
        .background(Brand.background)
        .navigationTitle("Înregistrare")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { SOSButton() }
        }
        .task {
            let recording = self.recording
            gpxURL = await Task.detached(priority: .userInitiated) { TrackingRecordingStore.writeGPX(recording) }.value
        }
        .confirmationDialog("Ștergi înregistrarea?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Șterge", role: .destructive) {
                dismiss()
                onDelete()
            }
            Button("Anulează", role: .cancel) {}
        } message: {
            Text("Înregistrarea e doar pe telefonul tău și nu poate fi recuperată.")
        }
    }
}
