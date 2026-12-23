import SwiftUI
import Observation

/// Numbers of the admin home screen. Each one loads on its own.
@MainActor
@Observable
final class AdminHomeModel {
    private(set) var stats: AdminStats?
    private(set) var openFeedback: Int?
    private(set) var activeShares: Int?
    private(set) var pendingGuides: Int?
    private(set) var isLoaded = false
    private(set) var someFailed = false
    /// Sample data for the CI screenshots: nothing is loaded.
    @ObservationIgnored private var isSample = false

    func load() async {
        if isSample { return }
        async let statsTask = try? AdminService.stats()
        async let feedbackTask = try? AdminService.openFeedbackCount()
        async let sharesTask = try? AdminService.activeSharesCount()
        async let guidesTask = try? AdminService.pendingGuidesCount()
        let (newStats, feedback, shares, guides) = await (statsTask, feedbackTask, sharesTask, guidesTask)
        guard !Task.isCancelled else { return }
        // What could not be loaded keeps its last value.
        if let newStats { stats = newStats }
        if let feedback { openFeedback = feedback }
        if let shares { activeShares = shares }
        if let guides { pendingGuides = guides }
        someFailed = newStats == nil || feedback == nil || shares == nil || guides == nil
        isLoaded = true
    }

    #if DEBUG
    static func sample() -> AdminHomeModel {
        let model = AdminHomeModel()
        model.isSample = true
        model.isLoaded = true
        model.stats = AdminStats(totalUsers: 1284, newUsers7d: 37, activeUsers7d: 412, totalExpeditions: 96)
        model.openFeedback = 3
        model.activeShares = 1
        model.pendingGuides = 2
        return model
    }
    #endif
}

/// "Administrare": opened from the profile, only for accounts with the admin role.
struct AdminHomeView: View {
    @State private var model = AdminHomeModel()

    init() {}

    #if DEBUG
    init(sample: AdminHomeModel) { _model = State(initialValue: sample) }
    #endif

    private enum Badge {
        case none
        case count(Int?, color: Color)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if model.someFailed {
                    Label("Unele cifre nu s-au încărcat. Trage în jos ca să reîncerci.", systemImage: "wifi.exclamationmark")
                        .font(.subheadline)
                        .foregroundStyle(Brand.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .alporaCard()
                }
                tiles
                rows
                Text(verbatim: "Blogul, emailurile către membri și statisticile detaliate sunt pe alpora.ro/admin.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Brand.background)
        .navigationTitle("Administrare")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.load() }
        // Runs again when coming back from a list, so the badges stay right.
        .task { await model.load() }
    }

    // MARK: Numbers

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            tile("Utilizatori", model.stats?.totalUsers, icon: "person.2.fill")
            tile("Noi în 7 zile", model.stats?.newUsers7d, icon: "person.badge.plus")
            tile("Activi în 7 zile", model.stats?.activeUsers7d, icon: "figure.hiking")
            tile("Expediții", model.stats?.totalExpeditions, icon: "mountain.2.fill")
        }
    }

    private func tile(_ title: String, _ value: Int?, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(Brand.primary)
                .frame(height: 22)
                .accessibilityHidden(true)
            Text(value.map(AdminFormat.number) ?? "–")
                .font(.title2.bold())
                .monospacedDigit()
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alporaCard()
        .redacted(reason: value == nil && !model.isLoaded ? .placeholder : [])
        .accessibilityElement(children: .combine)
    }

    // MARK: Screens

    private var rows: some View {
        VStack(spacing: 12) {
            row("Feedback și raportări", icon: "text.bubble.fill", hint: "Ce scriu și ce raportează membrii",
                badge: .count(model.openFeedback, color: Brand.danger)) { AdminFeedbackView() }
            Divider()
            row("Utilizatori", icon: "person.2.fill", hint: "Caută, verifică sau suspendă conturi") { AdminUsersView() }
            Divider()
            row("Rezervări", icon: "calendar", hint: "Cereri de cazare și ture cu ghid") { AdminBookingsView() }
            Divider()
            row("Expediții", icon: "mountain.2.fill", hint: "Expedițiile create de membri") { AdminExpeditionsView() }
            Divider()
            row("Locații de urgență", icon: "location.fill", hint: "Cine are locația live pornită acum",
                badge: .count(model.activeShares, color: Brand.danger)) { AdminEmergencyView() }
            Divider()
            row("Cereri de ghid", icon: "checkmark.shield.fill", hint: "Ghizi care așteaptă aprobarea",
                badge: .count(model.pendingGuides, color: Brand.warning)) { AdminGuidesView() }
            Divider()
            row("Emailuri trimise", icon: "envelope.fill", hint: "Cui au plecat și dacă au ajuns") { AdminEmailsView() }
            Divider()
            row("Verificare sistem", icon: "waveform.path.ecg", hint: "Baza de date, emailurile și notificările") { AdminHealthView() }
        }
        .alporaCard()
    }

    private func row<Destination: View>(
        _ title: String,
        icon: String,
        hint: String,
        badge: Badge = .none,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(Brand.primary)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                badgeView(badge)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Nothing for 0; "–" when the number could not be loaded.
    @ViewBuilder
    private func badgeView(_ badge: Badge) -> some View {
        if case .count(let count, let color) = badge {
            if let count {
                if count > 0 {
                    Text("\(count)")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(color, in: Capsule())
                }
            } else if model.isLoaded {
                Text("–").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
