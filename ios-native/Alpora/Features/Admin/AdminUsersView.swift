import SwiftUI

/// "Utilizatori": newest accounts, search by name.
struct AdminUsersView: View {
    @State private var query = ""
    @State private var list = AdminList<AdminUser>()

    var body: some View {
        AdminListView(
            list: list,
            emptyImage: "person.fill.questionmark",
            emptyTitle: "Niciun utilizator",
            emptyMessage: "Nu am găsit niciun membru cu acest nume."
        ) { user in
            NavigationLink {
                AdminUserDetailView(userId: user.userId, user: user) { list.replace($0) }
            } label: {
                AdminUserRow(user: user)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Caută după nume")
        .autocorrectionDisabled()
        .navigationTitle("Utilizatori")
        .task(id: query) {
            let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
            // Debounce: `.task(id:)` cancels this when the text changes again.
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            await list.show(search) { offset, limit in
                try await AdminService.users(search: search, offset: offset, limit: limit)
            }
        }
    }
}

private struct AdminUserRow: View {
    let user: AdminUser

    var body: some View {
        HStack(spacing: 12) {
            ProfileAvatarView(path: user.avatarUrl, name: user.displayName, size: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text(user.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                AdminUserTags(user: user)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        let joined = user.createdAt.map { "din \(CommunityFormat.day($0))" }
        return [user.placeLabel, joined].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Pro, verified, suspended.
private struct AdminUserTags: View {
    let user: AdminUser

    var body: some View {
        if user.proActive == true || user.verified == true || user.suspension != .active || user.isDeleted {
            HStack(spacing: 6) {
                if user.isDeleted {
                    CommunityTag(text: "Cont șters", color: .secondary)
                }
                if user.suspension != .active {
                    CommunityTag(text: user.suspension.label, systemImage: "nosign", color: Brand.danger)
                }
                if user.verified == true {
                    CommunityTag(text: "Verificat", systemImage: "checkmark.seal.fill")
                }
                if user.proActive == true {
                    CommunityTag(text: "Pro", systemImage: "crown.fill", color: Brand.pro)
                }
            }
        }
    }
}

// MARK: - One member

private enum AdminUserAction {
    case verify, suspend, suspendTotal, reactivate

    var button: String {
        switch self {
        case .verify: return "Verifică membrul"
        case .suspend: return "Suspendă"
        case .suspendTotal: return "Suspendă total"
        case .reactivate: return "Reactivează contul"
        }
    }

    var systemImage: String {
        switch self {
        case .verify: return "checkmark.seal"
        case .suspend: return "pause.circle"
        case .suspendTotal: return "nosign"
        case .reactivate: return "arrow.uturn.backward.circle"
        }
    }

    var isDestructive: Bool { self == .suspend || self == .suspendTotal }

    var question: String {
        switch self {
        case .verify: return "Verifici membrul?"
        case .suspend: return "Suspenzi contul?"
        case .suspendTotal: return "Suspenzi total contul?"
        case .reactivate: return "Reactivezi contul?"
        }
    }

    func explanation(_ name: String) -> String {
        switch self {
        case .verify:
            return "\(name) primește semnul „Verificat”. Îl poți retrage doar de pe alpora.ro."
        case .suspend:
            return "\(name) nu mai poate crea expediții, nu se mai poate înscrie la ele și nu mai poate publica în comunitate. Poți reactiva contul oricând."
        case .suspendTotal:
            return "Pe lângă restricțiile suspendării, \(name) nu mai poate folosi site-ul alpora.ro și nu mai apare în clasament. Poți reactiva contul oricând."
        case .reactivate:
            return "\(name) poate folosi din nou contul fără restricții."
        }
    }
}

/// One member, with the actions of the admin. Without `user` it is loaded by id.
struct AdminUserDetailView: View {
    let userId: UUID
    let onChange: (AdminUser) -> Void

    @Environment(AppState.self) private var appState
    @State private var user: AdminUser?
    /// The actions wait for the current state of the account.
    @State private var isFresh = false
    @State private var loadError: String?
    @State private var action: AdminUserAction?
    @State private var showsAction = false
    @State private var isBusy = false
    @State private var errorText: String?

    init(userId: UUID, user: AdminUser? = nil, onChange: @escaping (AdminUser) -> Void = { _ in }) {
        self.userId = userId
        self.onChange = onChange
        _user = State(initialValue: user)
    }

    private var isSelf: Bool { userId == appState.userId }

    var body: some View {
        List {
            if let user {
                sections(user)
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if user == nil {
                if let loadError {
                    CommunityMessageView(
                        systemImage: "person.fill.questionmark",
                        title: "Nu am putut încărca",
                        message: loadError,
                        actionTitle: "Reîncearcă",
                        action: { Task { await load() } }
                    )
                } else {
                    CommunityLoadingView()
                }
            }
        }
        .navigationTitle("Membru")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .confirmationDialog(
            action?.question ?? "",
            isPresented: $showsAction,
            titleVisibility: .visible,
            presenting: action
        ) { action in
            Button(action.button, role: action.isDestructive ? .destructive : nil) { perform(action) }
            Button("Anulează", role: .cancel) {}
        } message: { action in
            Text(action.explanation(user?.displayName ?? "Membrul"))
        }
        .adminError($errorText)
    }

    @ViewBuilder
    private func sections(_ user: AdminUser) -> some View {
        Section {
            HStack(spacing: 14) {
                ProfileAvatarView(path: user.avatarUrl, name: user.displayName, size: 64)
                VStack(alignment: .leading, spacing: 6) {
                    Text(user.displayName).font(.title3.bold())
                    if let place = user.placeLabel {
                        Label(place, systemImage: "mappin.and.ellipse")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    AdminUserTags(user: user)
                }
            }
            .padding(.vertical, 4)
            if let loadError {
                Label(loadError, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Brand.danger)
            }
        }

        Section("Cont") {
            LabeledContent("Membru din", value: CommunityFormat.day(user.createdAt))
            LabeledContent("Activ ultima dată", value: user.lastActiveAt.map(AdminFormat.dateTime) ?? "–")
            LabeledContent("Abonament", value: user.proActive == true ? "Alpora Pro" : "Gratuit")
            LabeledContent("Ghid verificat", value: user.guideVerified == true ? "Da" : "Nu")
            LabeledContent("Stare", value: user.isDeleted ? "Cont șters" : user.suspension.label)
        }

        if !user.isDeleted {
            Section {
                if user.verified == true {
                    Label("Membru verificat", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(Brand.success)
                } else {
                    actionButton(.verify)
                }
            } header: {
                Text("Verificare")
            } footer: {
                Text("Verificarea se retrage de pe alpora.ro, fiindcă membrul primește atunci și un email.")
            }

            Section {
                if isSelf {
                    Text("Este contul tău. Nu îl poți suspenda.")
                        .foregroundStyle(.secondary)
                } else {
                    if user.suspension != .active { actionButton(.reactivate) }
                    if user.suspension != .suspended { actionButton(.suspend) }
                    if user.suspension != .suspendedPlus { actionButton(.suspendTotal) }
                }
            } header: {
                Text("Acces")
            }
        }
    }

    private func actionButton(_ item: AdminUserAction) -> some View {
        Button(role: item.isDestructive ? .destructive : nil) {
            action = item
            showsAction = true
        } label: {
            Label(item.button, systemImage: item.systemImage)
        }
        .disabled(isBusy || !isFresh)
    }

    private func load() async {
        guard !isBusy else { return }
        let wasFresh = isFresh
        isFresh = false
        do {
            guard let loaded = try await AdminService.user(id: userId) else {
                loadError = "Contul nu mai există."
                return
            }
            user = loaded
            loadError = nil
            isFresh = true
        } catch {
            guard !Task.isCancelled else {
                isFresh = wasFresh
                return
            }
            loadError = AdminService.message(error, fallback: "Nu am putut încărca datele membrului. Încearcă din nou.")
        }
    }

    private func perform(_ action: AdminUserAction) {
        guard !isBusy, isFresh, var changed = user else { return }
        guard action == .verify || !isSelf else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                switch action {
                case .verify:
                    try await AdminService.verify(userId: userId)
                    changed.verified = true
                case .suspend:
                    try await AdminService.setSuspension(.suspended, userId: userId)
                    changed.suspensionStatus = .suspended
                case .suspendTotal:
                    try await AdminService.setSuspension(.suspendedPlus, userId: userId)
                    changed.suspensionStatus = .suspendedPlus
                case .reactivate:
                    try await AdminService.setSuspension(.active, userId: userId)
                    changed.suspensionStatus = .active
                }
                user = changed
                onChange(changed)
            } catch {
                errorText = AdminService.message(error, fallback: "Schimbarea nu s-a salvat. Încearcă din nou.")
            }
        }
    }
}
