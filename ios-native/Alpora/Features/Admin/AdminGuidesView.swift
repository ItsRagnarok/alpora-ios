import SwiftUI

/// "Cereri de ghid": approve or reject, with an optional note.
struct AdminGuidesView: View {
    private struct Review {
        let item: AdminGuideItem
        let approve: Bool
    }

    @State private var list = AdminList<AdminGuideItem>(pageSize: nil)
    @State private var review: Review?
    @State private var showsReview = false
    @State private var note = ""
    @State private var busyId: UUID?
    @State private var openingCertificateId: UUID?
    @State private var errorText: String?
    @State private var certificate: ProfileWebLink?

    var body: some View {
        AdminListView(
            list: list,
            cards: true,
            emptyImage: "checkmark.shield",
            emptyTitle: "Nicio cerere",
            emptyMessage: "Cererile de ghid verificat apar aici."
        ) { item in
            card(item)
        }
        .navigationTitle("Cereri de ghid")
        .task {
            await list.show { _, _ in try await AdminService.guideApplications() }
        }
        .alert(
            review?.approve == true ? "Aprobi ghidul?" : "Respingi cererea?",
            isPresented: $showsReview,
            presenting: review
        ) { review in
            TextField(review.approve ? "Notă (opțional)" : "Motiv (opțional)", text: $note)
            Button(review.approve ? "Aprobă" : "Respinge", role: review.approve ? nil : .destructive) { send(review) }
            Button("Anulează", role: .cancel) {}
        } message: { review in
            Text(review.approve
                 ? "\(review.item.name) primește semnul „Ghid verificat” și poate publica ture plătite."
                 : "\(review.item.name) vede pe alpora.ro că cererea a fost respinsă și motivul scris aici.")
        }
        .adminError($errorText)
        .sheet(item: $certificate) { link in
            ProfileSafariView(url: link.url).ignoresSafeArea()
        }
    }

    // MARK: One application

    @ViewBuilder
    private func card(_ item: AdminGuideItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.headline)
                    Text(subtitle(item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                CommunityTag(text: item.statusLabel, color: item.statusColor)
            }
            Text("Experiență: \(years(item.application.yearsExperience))")
                .font(.subheadline)
            if let zones = item.application.expertiseZones, !zones.isEmpty {
                Text("Zone: \(zones.joined(separator: ", "))")
                    .font(.subheadline)
            }
            if let note = item.application.adminNote, !note.isEmpty {
                Text("Notă: \(note)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)

        if let path = item.application.certificatePath, !path.isEmpty {
            Button {
                openCertificate(path, of: item)
            } label: {
                Label("Vezi certificatul", systemImage: "doc.text")
            }
            .disabled(busyId != nil || openingCertificateId != nil)
        } else {
            Label("Nu a trimis niciun certificat", systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(Brand.warning)
        }

        // Like on the website: a reviewed application is not reviewed again.
        if item.isPending {
            if busyId == item.id {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Se trimite…").foregroundStyle(.secondary)
                }
            } else {
                Button {
                    open(item, approve: true)
                } label: {
                    Label("Aprobă", systemImage: "checkmark")
                }
                .disabled(busyId != nil || openingCertificateId != nil)
                Button(role: .destructive) {
                    open(item, approve: false)
                } label: {
                    Label("Respinge", systemImage: "xmark")
                }
                .disabled(busyId != nil || openingCertificateId != nil)
            }
        }
    }

    private func subtitle(_ item: AdminGuideItem) -> String {
        let city = item.person?.city.flatMap { $0.isEmpty ? nil : $0 }
        return [city, AdminFormat.dateTime(item.application.createdAt)].compactMap { $0 }.joined(separator: " · ")
    }

    /// "1 an", "5 ani", "20 de ani".
    private func years(_ n: Int?) -> String {
        guard let n else { return "–" }
        if n == 1 { return "1 an" }
        return n == 0 || (1...19).contains(n % 100) ? "\(n) ani" : "\(n) de ani"
    }

    // MARK: Actions

    private func open(_ item: AdminGuideItem, approve: Bool) {
        note = ""
        review = Review(item: item, approve: approve)
        showsReview = true
    }

    private func send(_ review: Review) {
        guard busyId == nil else { return }
        let text = note
        busyId = review.item.id
        Task {
            defer { busyId = nil }
            do {
                try await AdminService.reviewGuide(applicationId: review.item.id, approve: review.approve, note: text)
                await list.reload()
            } catch {
                errorText = AdminService.message(error, fallback: "Răspunsul nu s-a salvat. Încearcă din nou.")
            }
        }
    }

    private func openCertificate(_ path: String, of item: AdminGuideItem) {
        guard busyId == nil, openingCertificateId == nil else { return }
        openingCertificateId = item.id
        Task {
            defer { openingCertificateId = nil }
            do {
                certificate = ProfileWebLink(url: try await AdminService.certificateURL(path: path))
            } catch {
                errorText = AdminService.message(error, fallback: "Nu am putut deschide certificatul. Încearcă din nou.")
            }
        }
    }
}
