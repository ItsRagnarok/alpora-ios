import SwiftUI
import CoreLocation

// MARK: - Bookings

/// "Rezervări": every request for a stay or a guided tour. Read only.
struct AdminBookingsView: View {
    @State private var list = AdminList<AdminBookingItem>()

    var body: some View {
        AdminListView(
            list: list,
            cards: true,
            emptyImage: "calendar",
            emptyTitle: "Nicio rezervare încă",
            emptyMessage: "Cererile de cazare și de ture cu ghid apar aici."
        ) { item in
            AdminBookingRow(item: item)
        }
        .navigationTitle("Rezervări")
        .task {
            await list.show { offset, limit in try await AdminService.bookings(offset: offset, limit: limit) }
        }
    }
}

private struct AdminBookingRow: View {
    let item: AdminBookingItem

    private var booking: Booking { item.booking }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: booking.isTour ? "figure.hiking" : "bed.double.fill")
                    .foregroundStyle(Brand.primary)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(booking.name).font(.headline)
                    if booking.name != booking.kindLabel {
                        Text(booking.kindLabel).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text("Client: \(item.customerName)").font(.subheadline)
            Text(details)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let note = item.details.customerNote, !note.isEmpty {
                Text("Mesaj: \(note)")
                    .font(.subheadline)
                    .textSelection(.enabled)
            }
            HStack {
                CommunityTag(text: booking.statusLabel, color: booking.statusColor)
                Spacer()
                Text(CommunityFormat.lei(cents: booking.totalAmountCents))
                    .font(.subheadline.weight(.heavy))
                    .monospacedDigit()
            }
            Text("Trimisă pe \(AdminFormat.dateTime(item.details.createdAt))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private var details: String {
        var parts = [booking.datesLabel]
        if let nights = booking.nights { parts.append(BookingFormat.nights(nights)) }
        if let participants = booking.participants { parts.append(BookingFormat.people(participants)) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Expeditions

/// "Expediții": newest first, with delete. `expeditionId`: only that one (from a report).
struct AdminExpeditionsView: View {
    var expeditionId: UUID?

    @State private var list = AdminList<AdminExpeditionItem>()
    @State private var itemToDelete: AdminExpeditionItem?
    @State private var busyId: UUID?
    @State private var errorText: String?

    var body: some View {
        AdminListView(
            list: list,
            emptyImage: "mountain.2",
            emptyTitle: "Nicio expediție",
            emptyMessage: expeditionId == nil ? "Expedițiile create de membri apar aici." : "Expediția a fost ștearsă."
        ) { item in
            row(item)
        }
        .navigationTitle(expeditionId == nil ? "Expediții" : "Expediția raportată")
        .task {
            let id = expeditionId
            await list.show { offset, limit in
                try await AdminService.expeditions(id: id, offset: offset, limit: limit)
            }
        }
        .confirmationDialog(
            "Ștergi expediția?",
            isPresented: Binding(get: { itemToDelete != nil }, set: { if !$0 { itemToDelete = nil } }),
            titleVisibility: .visible,
            presenting: itemToDelete
        ) { item in
            Button("Șterge expediția", role: .destructive) { delete(item) }
            Button("Anulează", role: .cancel) {}
        } message: { item in
            Text("„\(item.expedition.title)” se șterge definitiv. Dispare și pentru participanții înscriși.")
        }
        .adminError($errorText)
    }

    private func row(_ item: AdminExpeditionItem) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.expedition.title)
                    .font(.subheadline.weight(.semibold))
                Text(details(item.expedition))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Organizator: \(item.organizerName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                CommunityTag(text: item.expedition.statusLabel, color: item.expedition.isOpen ? Brand.success : .secondary)
            }
            Spacer(minLength: 8)
            if busyId == item.id {
                ProgressView()
            } else {
                Button {
                    itemToDelete = item
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(busyId == nil ? Brand.danger : Color.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(busyId != nil)
                .accessibilityLabel("Șterge expediția \(item.expedition.title)")
            }
        }
    }

    private func details(_ expedition: Expedition) -> String {
        let mountain = expedition.mountain.flatMap { $0.isEmpty ? nil : $0 }
        return [mountain, CommunityFormat.day(expedition.startDate)].compactMap { $0 }.joined(separator: " · ")
    }

    private func delete(_ item: AdminExpeditionItem) {
        guard busyId == nil else { return }
        busyId = item.id
        Task {
            defer { busyId = nil }
            do {
                try await AdminService.deleteExpedition(id: item.id)
                list.remove(item.id)
            } catch {
                errorText = AdminService.message(error, fallback: "Expediția nu a putut fi ștearsă. Încearcă din nou.")
            }
        }
    }
}

// MARK: - Reported posts

/// The post from a report, or the comment and its post, with delete.
struct AdminReportedPostView: View {
    let postId: UUID
    let commentId: UUID?

    @State private var list = AdminList<AdminPostItem>(pageSize: nil)
    @State private var itemToDelete: AdminPostItem?
    @State private var busyId: UUID?
    @State private var errorText: String?

    var body: some View {
        AdminListView(
            list: list,
            cards: true,
            emptyImage: "text.bubble",
            emptyTitle: "Nu mai există",
            emptyMessage: commentId == nil ? "Postarea a fost ștearsă." : "Comentariul a fost șters.",
            note: commentId != nil && !list.items.contains(where: \.isComment)
                ? "Comentariul raportat nu mai există. Mai jos e postarea la care a fost scris." : nil
        ) { item in
            card(item)
        }
        .navigationTitle(commentId == nil ? "Postarea raportată" : "Comentariul raportat")
        .environment(\.postPhotoReloads, Int(list.loadedAt.timeIntervalSince1970))
        .task {
            let (postId, commentId) = (postId, commentId)
            await list.show { _, _ in try await AdminService.reportedPosts(postId: postId, commentId: commentId) }
        }
        .confirmationDialog(
            itemToDelete?.isComment == true ? "Ștergi comentariul?" : "Ștergi postarea?",
            isPresented: Binding(get: { itemToDelete != nil }, set: { if !$0 { itemToDelete = nil } }),
            titleVisibility: .visible,
            presenting: itemToDelete
        ) { item in
            Button(item.isComment ? "Șterge comentariul" : "Șterge postarea", role: .destructive) { delete(item) }
            Button("Anulează", role: .cancel) {}
        } message: { item in
            Text(item.isComment ? "Se șterge definitiv." : "Se șterge definitiv, cu tot cu comentariile ei.")
        }
        .adminError($errorText)
    }

    @ViewBuilder
    private func card(_ item: AdminPostItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.authorName).font(.subheadline.weight(.semibold))
                    if let date = item.createdAt {
                        Text(AdminFormat.dateTime(date)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                CommunityTag(text: item.isComment ? "Comentariu" : "Postare")
            }
            if !item.body.isEmpty {
                Text(item.body).font(.subheadline).textSelection(.enabled)
            }
            ForEach(item.images, id: \.self) { path in
                PostPhoto(path: path)
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityLabel("Poză din postare")
            }
        }
        .padding(.vertical, 4)

        NavigationLink {
            AdminUserDetailView(userId: item.userId)
        } label: {
            Label("Autorul", systemImage: "person.crop.circle")
        }
        Button(role: .destructive) {
            itemToDelete = item
        } label: {
            HStack(spacing: 8) {
                if busyId == item.id { ProgressView() }
                Label(item.isComment ? "Șterge comentariul" : "Șterge postarea", systemImage: "trash")
            }
        }
        .disabled(busyId != nil)
    }

    private func delete(_ item: AdminPostItem) {
        guard busyId == nil else { return }
        busyId = item.id
        Task {
            defer { busyId = nil }
            do {
                try await AdminService.deletePost(item)
                list.remove(item.id)
                // The comments go away with their post.
                if !item.isComment { await list.reload() }
            } catch {
                errorText = AdminService.message(error, fallback: "Ștergerea nu a reușit. Încearcă din nou.")
            }
        }
    }
}

// MARK: - Emergency shares

/// "Locații de urgență": who shares the live location now, then the ended ones. Read only.
struct AdminEmergencyView: View {
    @State private var list = AdminList<AdminEmergencyShare>()

    var body: some View {
        AdminListView(
            list: list,
            cards: true,
            emptyImage: "location.slash",
            emptyTitle: "Nicio locație de urgență",
            emptyMessage: "Când un membru pornește locația de urgență, apare aici.",
            note: "Actualizat la \(AdminFormat.dateTime(list.loadedAt)). Trage în jos pentru pozițiile noi."
        ) { share in
            card(share)
        }
        .navigationTitle("Locații de urgență")
        .task {
            await list.show { offset, limit in try await AdminService.emergencyShares(offset: offset, limit: limit) }
        }
    }

    @ViewBuilder
    private func card(_ share: AdminEmergencyShare) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(share.displayName).font(.headline)
                Spacer(minLength: 8)
                statusTag(share)
            }
            if let email = share.sharerEmail, !email.isEmpty {
                Text(email)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Text("Pornită: \(AdminFormat.dateTime(share.startedAt))").font(.subheadline)
            if let stopped = share.stoppedAt {
                Text("Oprită: \(AdminFormat.dateTime(stopped))").font(.subheadline)
            }
            Text(lastPosition(share)).font(.subheadline)
            Text(track(share))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let coordinate = coordinate(share) {
                Text(EmergencyCoordinateText.decimal(coordinate))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)

        if let coordinate = coordinate(share), let url = mapsURL(coordinate, name: share.sharerName) {
            Link(destination: url) {
                Label("Deschide în Hărți", systemImage: "map")
            }
        }
    }

    private func statusTag(_ share: AdminEmergencyShare) -> CommunityTag {
        guard share.isActive else { return CommunityTag(text: "Încheiată", color: .secondary) }
        switch EmergencyOnlineStatus.from(lastUpdatedAt: share.lastUpdatedAt, now: list.loadedAt) {
        case .online: return CommunityTag(text: "Activă", systemImage: "dot.radiowaves.left.and.right", color: Brand.success)
        case .offline: return CommunityTag(text: "Activă, fără semnal", systemImage: "wifi.slash", color: Brand.danger)
        case .waiting: return CommunityTag(text: "Activă, fără poziție", systemImage: "location.slash", color: Brand.warning)
        }
    }

    private func lastPosition(_ share: AdminEmergencyShare) -> String {
        guard let date = share.lastUpdatedAt else { return "Nicio poziție primită" }
        let text = "Ultima poziție: \(AdminFormat.dateTime(date))"
        guard share.isActive else { return text }
        return "\(text) (acum \(EmergencyTimeText.ago(date, now: list.loadedAt)))"
    }

    private func track(_ share: AdminEmergencyShare) -> String {
        var parts = [EmergencyTimeText.km(share.distanceKm)]
        if let points = share.pointCount { parts.append(points == 1 ? "1 poziție" : "Poziții: \(points)") }
        if let elevation = share.lastElevationM { parts.append("\(Int(elevation.rounded())) m altitudine") }
        return parts.joined(separator: " · ")
    }

    private func coordinate(_ share: AdminEmergencyShare) -> CLLocationCoordinate2D? {
        guard let lat = share.lastLat, let lng = share.lastLng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    private func mapsURL(_ coordinate: CLLocationCoordinate2D, name: String?) -> URL? {
        var components = URLComponents(string: "https://maps.apple.com/")
        components?.queryItems = [
            URLQueryItem(name: "ll", value: String(format: "%.6f,%.6f", coordinate.latitude, coordinate.longitude)),
            URLQueryItem(name: "q", value: name ?? "Locație de urgență"),
        ]
        return components?.url
    }
}
