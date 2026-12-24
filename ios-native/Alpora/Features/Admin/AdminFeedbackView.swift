import SwiftUI

/// "Feedback și raportări": messages of the members and content reports.
struct AdminFeedbackView: View {
    private enum Filter: String, CaseIterable, Identifiable {
        case open = "Noi"
        case reviewed = "Văzute"
        var id: String { rawValue }
    }

    @State private var filter = Filter.open
    @State private var list = AdminList<AdminFeedbackItem>()
    @State private var itemToMark: AdminFeedbackItem?
    @State private var busyId: UUID?
    @State private var errorText: String?

    var body: some View {
        AdminListView(
            list: list,
            cards: true,
            emptyImage: "checkmark.circle",
            emptyTitle: filter == .open ? "Nimic nou" : "Niciun mesaj văzut",
            emptyMessage: filter == .open ? "Ai văzut toate mesajele și raportările." : "Mesajele marcate ca văzute apar aici."
        ) { item in
            card(item)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("Filtru", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Brand.background)
        }
        .navigationTitle("Feedback și raportări")
        .task(id: filter) {
            let open = filter == .open
            await list.show(filter.rawValue) { offset, limit in
                try await AdminService.feedback(open: open, offset: offset, limit: limit)
            }
        }
        .confirmationDialog(
            "Marchezi mesajul ca văzut?",
            isPresented: Binding(get: { itemToMark != nil }, set: { if !$0 { itemToMark = nil } }),
            titleVisibility: .visible,
            presenting: itemToMark
        ) { item in
            Button("Marchează ca văzut") { markReviewed(item) }
            Button("Anulează", role: .cancel) {}
        } message: { _ in
            Text("Mesajul se mută la „Văzute”.")
        }
        .adminError($errorText)
    }

    // MARK: One message

    @ViewBuilder
    private func card(_ item: AdminFeedbackItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.report == nil ? item.authorName : "Raportat de \(item.authorName)")
                        .font(.subheadline.weight(.semibold))
                    Text(AdminFormat.dateTime(item.feedback.createdAt))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                CommunityTag(text: item.categoryLabel, systemImage: item.categoryImage, color: item.categoryColor)
            }
            if let rating = item.feedback.rating {
                stars(rating)
            }
            if let report = item.report {
                Text(report.subject)
                    .font(.subheadline.weight(.semibold))
                    .textSelection(.enabled)
                Text("Motiv: \(report.reason)")
                    .font(.subheadline)
                    .textSelection(.enabled)
            } else {
                Text(item.feedback.message)
                    .font(.subheadline)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)

        if let report = item.report {
            if let expeditionId = report.expeditionId {
                NavigationLink {
                    AdminExpeditionsView(expeditionId: expeditionId)
                } label: {
                    Label("Expediția raportată", systemImage: "mountain.2")
                }
            }
            if let postId = report.postId {
                NavigationLink {
                    AdminReportedPostView(postId: postId, commentId: report.commentId)
                } label: {
                    Label(report.commentId == nil ? "Postarea raportată" : "Comentariul raportat", systemImage: "text.bubble")
                }
            }
            if let userId = report.reportedUserId {
                NavigationLink {
                    AdminUserDetailView(userId: userId)
                } label: {
                    Label("Membrul raportat", systemImage: "person.crop.circle.badge.exclamationmark")
                }
            } else {
                Text("Caută membrul raportat după nume, în Utilizatori.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            NavigationLink {
                AdminUserDetailView(userId: item.feedback.userId)
            } label: {
                Label("Cine a raportat", systemImage: "person.crop.circle")
            }
        }

        if item.isOpen {
            Button {
                itemToMark = item
            } label: {
                HStack(spacing: 8) {
                    if busyId == item.id { ProgressView() }
                    Label("Marchează ca văzut", systemImage: "checkmark")
                }
            }
            .disabled(busyId != nil)
        }
    }

    private func stars(_ rating: Int) -> some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { n in
                Image(systemName: n <= rating ? "star.fill" : "star")
            }
        }
        .font(.caption)
        .foregroundStyle(Brand.warning)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Nota \(rating) din 5")
    }

    private func markReviewed(_ item: AdminFeedbackItem) {
        guard busyId == nil else { return }
        busyId = item.id
        Task {
            defer { busyId = nil }
            do {
                try await AdminService.markReviewed(feedbackId: item.id)
                list.remove(item.id)
            } catch {
                errorText = AdminService.message(error, fallback: "Mesajul nu a putut fi marcat. Încearcă din nou.")
            }
        }
    }
}
