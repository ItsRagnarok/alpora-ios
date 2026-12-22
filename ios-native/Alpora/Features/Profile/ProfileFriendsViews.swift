import SwiftUI

/// One friend: avatar (ringed when sharing live), name, activity status.
struct FriendsRow: View {
    let friend: FriendsListItem
    var onRemove: (() -> Void)?
    var onBlocked: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            ProfileAvatarView(path: friend.avatarUrl, name: friend.displayName, size: 42)
                .overlay(Circle().stroke(friend.isSharingLive == true ? Brand.danger : Color.clear, lineWidth: 2))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(friend.displayName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if friend.isSharingLive == true {
                        Text("LIVE")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(Brand.danger)
                    }
                }
                Text(friend.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "person.badge.minus")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Elimină din prieteni pe \(friend.displayName)")
            }
            ModerationMenu(userId: friend.friendId, name: friend.displayName, onBlocked: onBlocked)
        }
    }
}

/// Incoming request with accept / decline buttons.
struct FriendsRequestRow: View {
    let request: FriendsIncomingRequest
    let isBusy: Bool
    let onAccept: () -> Void
    let onDecline: () -> Void
    var onBlocked: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            ProfileAvatarView(path: request.avatarUrl, name: request.displayName, size: 38)
            Text(request.displayName)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
            if isBusy {
                ProgressView()
            } else {
                Button(action: onAccept) {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 34, height: 34)
                        .background(Brand.primary, in: Circle())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Acceptă cererea de la \(request.displayName)")
                Button(action: onDecline) {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 34, height: 34)
                        .overlay(Circle().stroke(Color(UIColor.separator)))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Refuză cererea de la \(request.displayName)")
                ModerationMenu(userId: request.senderId, name: request.displayName, onBlocked: onBlocked)
            }
        }
    }
}

/// Every friend and pending request, with swipe-to-remove.
struct ProfileFriendsListView: View {
    let model: ProfileHomeModel
    @State private var showAddFriend = false
    @State private var friendToRemove: FriendsListItem?

    var body: some View {
        List {
            if !model.friendRequests.isEmpty {
                Section("Cereri de prietenie") {
                    ForEach(model.friendRequests) { request in
                        FriendsRequestRow(
                            request: request,
                            isBusy: model.isBusy(request.requestId),
                            onAccept: { Task { await model.respond(to: request, accept: true) } },
                            onDecline: { Task { await model.respond(to: request, accept: false) } },
                            onBlocked: { model.didBlock(userId: request.senderId) }
                        )
                    }
                }
            }
            Section {
                ForEach(model.friends) { friend in
                    FriendsRow(friend: friend, onBlocked: { model.didBlock(userId: friend.friendId) })
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Elimină", role: .destructive) { friendToRemove = friend }
                        }
                        .contextMenu {
                            Button(role: .destructive) { friendToRemove = friend } label: {
                                Label("Elimină din prieteni", systemImage: "person.badge.minus")
                            }
                        }
                }
            } header: {
                Text("Prietenii mei (\(model.friends.count))")
            } footer: {
                Text("Prietenii pot primi locația ta live când pornești partajarea pe traseu.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Prieteni")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if model.friends.isEmpty && model.friendRequests.isEmpty {
                ContentUnavailableView(
                    "Niciun prieten adăugat",
                    systemImage: "person.2",
                    description: Text("Caută colegii de tură după nume și trimite-le o cerere.")
                )
            }
        }
        .refreshable { await model.loadFriends() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddFriend = true
                } label: {
                    Image(systemName: "person.badge.plus")
                }
                .accessibilityLabel("Caută prieteni")
            }
        }
        .sheet(isPresented: $showAddFriend) { FriendsSearchSheet() }
        .confirmationDialog(
            "Elimini prietenul?",
            isPresented: Binding(get: { friendToRemove != nil }, set: { if !$0 { friendToRemove = nil } }),
            titleVisibility: .visible,
            presenting: friendToRemove
        ) { friend in
            Button("Elimină", role: .destructive) {
                Task { await model.remove(friend) }
            }
            Button("Anulează", role: .cancel) {}
        } message: { friend in
            Text("\(friend.displayName) nu va mai apărea în lista ta de prieteni și nu va mai putea vedea locația ta live. Poți trimite din nou o cerere oricând.")
        }
    }
}

/// Search members by name and send friend requests (`search_users_for_friend`).
struct FriendsSearchSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var results: [FriendsSearchResult] = []
    @State private var isSearching = false
    @State private var searchError: String?
    @State private var sentIds: Set<UUID> = []
    @State private var busyId: UUID?
    @State private var sendError: String?

    var body: some View {
        NavigationStack {
            List {
                if let sendError {
                    Section {
                        Label(sendError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Brand.danger)
                    }
                }
                Section {
                    ForEach(results) { person in
                        HStack(spacing: 12) {
                            ProfileAvatarView(path: person.avatarUrl, name: person.displayName, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(person.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                                if let city = person.city, !city.isEmpty {
                                    Text(city).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            sendButton(for: person)
                            ModerationMenu(userId: person.userId, name: person.displayName) {
                                results.removeAll { $0.userId == person.userId }
                            }
                        }
                    }
                } footer: {
                    if let uid = appState.userId {
                        ShareLink(item: Config.siteURL.appendingPathComponent("community/\(uid.uuidString.lowercased())")) {
                            Label("Trimite linkul profilului tău unui prieten", systemImage: "square.and.arrow.up")
                                .font(.footnote.weight(.semibold))
                        }
                        .padding(.top, 8)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay { overlayContent }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Caută după nume")
            .autocorrectionDisabled()
            .navigationTitle("Caută prieteni")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Gata") { dismiss() }
                }
            }
            .task(id: query) { await runSearch() }
        }
    }

    @ViewBuilder
    private var overlayContent: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 2 {
            ContentUnavailableView(
                "Găsește-ți colegii de tură",
                systemImage: "magnifyingglass",
                description: Text("Scrie cel puțin 2 litere din numele lor.")
            )
        } else if isSearching && results.isEmpty {
            ProgressView()
        } else if let searchError {
            ContentUnavailableView(
                "Căutarea a eșuat",
                systemImage: "wifi.exclamationmark",
                description: Text(searchError)
            )
        } else if results.isEmpty {
            ContentUnavailableView(
                "Niciun rezultat",
                systemImage: "person.fill.questionmark",
                description: Text("Nu am găsit membri cu acest nume. Prietenii existenți și cererile în așteptare nu apar aici.")
            )
        }
    }

    @ViewBuilder
    private func sendButton(for person: FriendsSearchResult) -> some View {
        if sentIds.contains(person.userId) {
            Label("Trimisă", systemImage: "checkmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Brand.success)
        } else if busyId == person.userId {
            ProgressView()
        } else {
            Button {
                send(to: person)
            } label: {
                Label("Adaugă", systemImage: "person.badge.plus")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Brand.primary, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(busyId != nil)
        }
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else {
            results = []
            searchError = nil
            return
        }
        // Debounce: `.task(id:)` cancels this when the text changes again.
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let rows = try await FriendsService.search(q)
            guard !Task.isCancelled else { return }
            results = rows
            searchError = nil
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            searchError = FriendsService.message(for: error, fallback: "Verifică conexiunea și încearcă din nou.")
        }
    }

    private func send(to person: FriendsSearchResult) {
        busyId = person.userId
        sendError = nil
        Task {
            defer { busyId = nil }
            do {
                try await FriendsService.sendRequest(to: person.userId)
                sentIds.insert(person.userId)
            } catch {
                sendError = FriendsService.message(for: error, fallback: "Nu am putut trimite cererea. Încearcă din nou.")
            }
        }
    }
}
