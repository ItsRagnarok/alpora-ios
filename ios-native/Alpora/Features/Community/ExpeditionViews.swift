import SwiftUI

// MARK: - List

/// The expedition opened from the list, with a message to show at the top.
private struct ExpeditionOpened: Hashable {
    let item: ExpeditionItem
    var notice: String?
}

/// "Expediții" segment: upcoming expeditions (signed-in users only, as on the web: RLS).
struct ExpeditionListView: View {
    @Environment(AppState.self) private var appState
    let store: CommunityStore
    @State private var opened: ExpeditionOpened?
    @State private var created: ExpeditionOpened?
    @State private var showEditor = false

    var body: some View {
        // A real container, not Group: the opened screen and the form must survive a change of state below.
        VStack(spacing: 0) {
            if !appState.isSignedIn {
                CommunityMessageView(
                    systemImage: "person.3.fill",
                    title: "Expediții cu comunitatea",
                    message: "Autentifică-te ca să vezi expedițiile viitoare, cine participă și să te înscrii.",
                    actionTitle: "Autentificare",
                    action: { _ = appState.requireSignIn() }
                )
                .alporaCard()
            } else {
                switch store.expeditions {
                case .idle, .loading:
                    CommunityLoadingView(text: "Se încarcă expedițiile…")
                case .failed(let message):
                    CommunityMessageView(
                        systemImage: "wifi.exclamationmark",
                        title: "Nu am putut încărca",
                        message: message,
                        actionTitle: "Reîncearcă",
                        action: { Task { await store.loadExpeditions(userId: appState.userId, force: true) } }
                    )
                case .loaded(let items):
                    loadedContent(items)
                }
            }
        }
        // Not a link on the card: the screen stays open when the card moves or leaves the list.
        .navigationDestination(item: $opened) { target in
            ExpeditionDetailView(item: target.item, store: store, notice: target.notice)
        }
        .sheet(isPresented: $showEditor, onDismiss: openCreated) {
            ExpeditionEditorView { created = ExpeditionOpened(item: newItem($0), notice: "Expediție creată!") }
        }
    }

    private func organize() {
        if appState.requireSignIn() { showEditor = true }
    }

    /// After the form closes: open the new expedition and refresh the list.
    private func openCreated() {
        guard let target = created else { return }
        created = nil
        opened = target
        let userId = appState.userId
        Task { await store.loadExpeditions(userId: userId, force: true) }
    }

    private func newItem(_ expedition: Expedition) -> ExpeditionItem {
        let me = appState.profile
        return ExpeditionItem(
            expedition: expedition,
            organizer: ExpeditionPerson(userId: expedition.userId, fullName: me?.fullName, avatarUrl: me?.avatarUrl,
                                        city: me?.city, guideVerified: me?.guideVerified, verified: me?.verified),
            participants: [],
            participantCount: 0,
            isJoined: false
        )
    }

    @ViewBuilder
    private func loadedContent(_ items: [ExpeditionItem]) -> some View {
        let me = appState.userId
        let mine = items.filter { $0.isJoined || $0.isOrganizer(me) }
        let others = items.filter { !($0.isJoined || $0.isOrganizer(me)) }
        let past = store.toFinalize
        if items.isEmpty && past.isEmpty {
            CommunityMessageView(
                systemImage: "mountain.2",
                title: "Nicio expediție programată",
                message: "Momentan nu sunt expediții viitoare. Poți organiza tu una.",
                actionTitle: "Organizează o expediție",
                action: organize
            )
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Button(action: organize) {
                    Label("Organizează o expediție", systemImage: "plus")
                }
                .buttonStyle(PrimaryButtonStyle())
                if !past.isEmpty {
                    sectionTitle("De finalizat")
                    ForEach(past) { item in card(item) }
                }
                if !mine.isEmpty {
                    sectionTitle("Înscrierile mele")
                    ForEach(mine) { item in card(item) }
                }
                if !others.isEmpty {
                    sectionTitle(mine.isEmpty ? "Expediții viitoare" : "Alte expediții viitoare")
                    ForEach(others) { item in card(item) }
                }
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.top, 4)
    }

    private func card(_ item: ExpeditionItem) -> some View {
        Button {
            opened = ExpeditionOpened(item: item)
        } label: {
            ExpeditionCard(item: item, isMine: item.isOrganizer(appState.userId))
        }
        .buttonStyle(.plain)
    }
}

/// Card for one expedition in the list.
struct ExpeditionCard: View {
    let item: ExpeditionItem
    var isMine = false

    private var exp: Expedition { item.expedition }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                ExpeditionDateBadge(date: exp.startDate)
                VStack(alignment: .leading, spacing: 3) {
                    Text(exp.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                    Text([exp.mountain, exp.county].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let time = exp.timeLabel {
                        Label("Plecare la \(time)", systemImage: "clock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            HStack(spacing: 6) {
                if let d = exp.difficulty {
                    CommunityTag(text: d.label, color: d.color)
                }
                if exp.isGuideLed == true {
                    CommunityTag(text: "Cu ghid", systemImage: "crown.fill", color: Brand.pro)
                }
                if let price = exp.priceLei, exp.isGuideLed == true {
                    CommunityTag(text: CommunityFormat.lei(price), color: Brand.primary)
                }
                if item.isJoined {
                    CommunityTag(text: "Înscris", systemImage: "checkmark", color: Brand.success)
                } else if isMine {
                    CommunityTag(text: "Organizator", systemImage: "star.fill", color: Brand.primary)
                } else if item.isFull {
                    CommunityTag(text: "Completă", color: Brand.danger)
                }
            }
            HStack(spacing: 8) {
                if let org = item.organizer {
                    CommunityAvatar(urlString: org.avatarUrl, initials: org.initials, size: 24)
                    Text(org.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Label(participantsText, systemImage: "person.2.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .alporaCard()
    }

    private var participantsText: String {
        if let max = exp.maxParticipants { return "\(item.participantCount)/\(max)" }
        return "\(item.participantCount)"
    }
}

/// Day + short month block.
struct ExpeditionDateBadge: View {
    let date: Date?

    var body: some View {
        VStack(spacing: 0) {
            if let date {
                Text(dayNumber(date))
                    .font(.title3.weight(.heavy))
                Text(month(date).uppercased())
                    .font(.caption2.weight(.bold))
            } else {
                Image(systemName: "calendar")
            }
        }
        .foregroundStyle(Brand.primary)
        .frame(width: 50, height: 52)
        .background(Brand.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func dayNumber(_ d: Date) -> String {
        String(Calendar.current.component(.day, from: d))
    }

    private func month(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ro_RO")
        f.dateFormat = "MMM"
        return f.string(from: d).replacingOccurrences(of: ".", with: "")
    }
}

// MARK: - Detail

struct ExpeditionDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let store: CommunityStore
    @State private var item: ExpeditionItem
    @State private var linkedRoute: Route?
    @State private var isBusy = false
    @State private var errorText: String?
    @State private var infoText: String?
    @State private var showLeaveConfirm = false
    @State private var showFinalizeConfirm = false
    @State private var showDeleteConfirm = false
    @State private var showEditor = false
    /// The user's payment for a paid trip was recorded (nil: not known yet).
    @State private var paid: Bool?

    init(item: ExpeditionItem, store: CommunityStore, notice: String? = nil) {
        _item = State(initialValue: item)
        _infoText = State(initialValue: notice)
        self.store = store
    }

    private var exp: Expedition { item.expedition }
    private var isOrganizer: Bool { item.isOrganizer(appState.userId) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                actionSection
                if let org = item.organizer { organizerSection(org) }
                if let d = exp.description, !d.isEmpty {
                    CommunitySection(title: "Descriere") {
                        Text(d).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                }
                routeSection
                detailsSection
                if let gear = exp.recommendedGear, !gear.isEmpty {
                    CommunitySection(title: "Echipament recomandat") {
                        Text(gear).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                }
                participantsSection
            }
            .padding(16)
        }
        .background(Brand.background)
        .navigationTitle("Expediție")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: exp.webURL,
                          subject: Text(exp.title),
                          message: Text("\(exp.title) · \(CommunityFormat.day(exp.startDate))")) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
            if !isOrganizer {
                ToolbarItem(placement: .topBarTrailing) {
                    ModerationMenu(userId: exp.userId, name: item.organizer?.displayName ?? "organizatorul",
                                   kind: "expedition", targetId: exp.id, onBlocked: organizerBlocked)
                }
            }
        }
        .refreshable { await reload() }
        .task {
            if let rid = exp.routeId, linkedRoute == nil {
                linkedRoute = try? await CommunityService.fetchRoute(id: rid)
            }
        }
        .task { await loadPaid() }
        .sheet(isPresented: $showEditor) {
            ExpeditionEditorView(expedition: exp, onSaved: edited)
        }
        .confirmationDialog("Renunți la participare?", isPresented: $showLeaveConfirm, titleVisibility: .visible) {
            Button("Renunță", role: .destructive) { Task { await leave() } }
            Button("Rămân înscris", role: .cancel) {}
        }
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let d = exp.difficulty { CommunityTag(text: d.label, color: d.color) }
                if !exp.statusLabel.isEmpty {
                    CommunityTag(text: exp.statusLabel, color: exp.status == "active" ? Brand.success : Brand.warning)
                }
                if exp.isGuideLed == true {
                    CommunityTag(text: "Excursie cu ghid", systemImage: "crown.fill", color: Brand.pro)
                }
            }
            Text(exp.title)
                .font(.title2.weight(.heavy))
                .fixedSize(horizontal: false, vertical: true)
            if let m = exp.mountain, !m.isEmpty {
                Label(m, systemImage: "mountain.2.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if exp.isGuideLed == true, let price = exp.priceLei {
                (Text(CommunityFormat.lei(price)).font(.title3.weight(.heavy))
                 + Text(" / persoană").font(.caption).foregroundColor(.secondary))
            }
            VStack(alignment: .leading, spacing: 10) {
                CommunityFact(systemImage: "calendar", caption: "Data", value: CommunityFormat.day(exp.startDate))
                if let t = exp.timeLabel {
                    CommunityFact(systemImage: "clock", caption: "Ora de plecare", value: t)
                }
                if let loc = exp.startLocation, !loc.isEmpty {
                    CommunityFact(systemImage: "mappin.and.ellipse", caption: "Locul de plecare", value: loc)
                }
                if let county = exp.county, !county.isEmpty {
                    CommunityFact(systemImage: "map", caption: "Județ", value: county)
                }
                CommunityFact(systemImage: "person.2.fill", caption: "Locuri", value: placesText)
            }
            .alporaCard()
        }
    }

    private var placesText: String {
        guard let max = exp.maxParticipants else { return "\(item.participantCount) înscriși" }
        let left = item.spotsLeft ?? 0
        return "\(item.participantCount) din \(max) ocupate · \(CommunityFormat.places(left))"
    }

    @ViewBuilder
    private var actionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Brand.danger)
            }
            if let infoText {
                Label(infoText, systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Brand.success)
            }
            if isOrganizer {
                organizerTools
            } else if item.isJoined {
                if exp.isPaidGuided {
                    if paid == true {
                        Label("Plată înregistrată, loc confirmat", systemImage: "checkmark.seal.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Brand.success)
                    } else {
                        Text(paid == nil ? "Loc rezervat." : "Loc rezervat. Plata nu este înregistrată încă.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Label("Ești înscris. Ne vedem pe munte!", systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Brand.success)
                }
                Button(role: .destructive) {
                    showLeaveConfirm = true
                } label: {
                    HStack {
                        if isBusy { ProgressView() }
                        Text("Renunță la participare")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(Brand.danger)
                .disabled(isBusy)
            } else if !exp.isOpen {
                disabledButton("Expediția este \(exp.statusLabel.lowercased())")
            } else if item.isFull {
                disabledButton("Expediția este completă")
            } else {
                Button {
                    Task { await join() }
                } label: {
                    HStack {
                        if isBusy { ProgressView().tint(.white) }
                        Text(joinTitle)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isBusy)
                if exp.isPaidGuided {
                    Text("Îți rezervi doar locul. În aplicație nu se face nicio plată.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var organizerTools: some View {
        HStack {
            Label("Ești organizatorul acestei expediții.", systemImage: "star.fill")
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
            if isBusy { ProgressView() }
        }
        if ExpeditionEditorService.canFinalize(exp) {
            Button {
                showFinalizeConfirm = true
            } label: {
                Label("Marchează ca finalizată", systemImage: "checkmark.circle")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isBusy)
            .confirmationDialog("Finalizezi expediția?", isPresented: $showFinalizeConfirm, titleVisibility: .visible) {
                Button("Finalizează") { Task { await finalize() } }
                Button("Anulează", role: .cancel) {}
            } message: {
                Text("Expediția va fi marcată ca finalizată, iar tu și participanții veți primi puncte în Scorul Alpora. Această acțiune nu poate fi anulată.")
            }
        }
        HStack(spacing: 10) {
            Button {
                showEditor = true
            } label: {
                Label("Editează expediția", systemImage: "pencil")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Image(systemName: "trash")
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .tint(Brand.danger)
            .accessibilityLabel("Șterge expediția")
            .confirmationDialog("Ștergi expediția?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("Șterge", role: .destructive) { Task { await delete() } }
                Button("Anulează", role: .cancel) {}
            } message: {
                Text("Această acțiune nu poate fi anulată.")
            }
        }
        .disabled(isBusy)
    }

    private var joinTitle: String {
        let verb = exp.isGuideLed == true ? "Rezervă" : "Particip"
        if let left = item.spotsLeft { return "\(verb) (\(CommunityFormat.places(left)))" }
        return verb
    }

    private func disabledButton(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .foregroundStyle(.secondary)
            .background(Color(UIColor.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func organizerSection(_ org: ExpeditionPerson) -> some View {
        CommunitySection(title: "Organizator") {
            HStack(spacing: 12) {
                CommunityAvatar(urlString: org.avatarUrl, initials: org.initials, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(org.displayName).font(.subheadline.weight(.semibold))
                        if org.guideVerified == true {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(Brand.pro)
                                .accessibilityLabel("Ghid verificat")
                        } else if org.verified == true {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(Brand.primary)
                                .accessibilityLabel("Verificat")
                        }
                    }
                    if let city = org.city, !city.isEmpty {
                        Text(city).font(.caption).foregroundStyle(.secondary)
                    }
                    if org.guideVerified == true {
                        Text("Ghid verificat").font(.caption2.weight(.bold)).foregroundStyle(Brand.pro)
                    }
                }
                Spacer()
                ModerationMenu(userId: org.userId, name: org.displayName, onBlocked: organizerBlocked)
            }
        }
    }

    @ViewBuilder
    private var routeSection: some View {
        let routeText = exp.route?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !routeText.isEmpty || linkedRoute != nil {
            CommunitySection(title: "Traseu") {
                if !routeText.isEmpty {
                    Label(routeText, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let route = linkedRoute {
                    NavigationLink {
                        RouteDetailView(route: route)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "map.fill")
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Brand.primary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(route.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text("\(Format.km(route.distanceKm)) · \(Format.duration(minutes: route.durationMinutes))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var detailsSection: some View {
        let hasDetails = exp.maxAltitude != nil || exp.elevationGain != nil
            || !(exp.accommodationType ?? "").isEmpty || exp.availableCarSeats != nil
            || exp.minExperienceLabel != nil
        if hasDetails {
            CommunitySection(title: "Detalii expediție") {
                if let alt = exp.maxAltitude {
                    CommunityFact(systemImage: "arrow.up.to.line", caption: "Altitudine maximă", value: "\(alt) m")
                }
                if let gain = exp.elevationGain {
                    CommunityFact(systemImage: "chart.line.uptrend.xyaxis", caption: "Diferență de nivel", value: "\(gain) m")
                }
                if let acc = exp.accommodationType, !acc.isEmpty {
                    CommunityFact(systemImage: "bed.double.fill", caption: "Cazare", value: acc)
                }
                if let seats = exp.availableCarSeats {
                    CommunityFact(systemImage: "car.fill", caption: "Locuri în mașină", value: "\(seats)")
                }
                if let lvl = exp.minExperienceLevel, !lvl.isEmpty {
                    CommunityFact(systemImage: "figure.hiking", caption: "Experiență minimă", value: ExpeditionMinLevel.label(lvl))
                }
            }
        }
    }

    private var participantsSection: some View {
        CommunitySection(title: "Participanți (\(item.participantCount))") {
            if item.participants.isEmpty && item.participantCount > 0 {
                Text("Participanții înscriși nu pot fi afișați.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if item.participants.isEmpty {
                Text("Încă nu s-a înscris nimeni. Fii primul!")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(item.participants) { p in
                    HStack(spacing: 10) {
                        CommunityAvatar(urlString: p.avatarUrl, initials: p.initials, size: 32)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(p.displayName).font(.subheadline)
                            if let city = p.city, !city.isEmpty {
                                Text(city).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        ModerationMenu(userId: p.userId, name: p.displayName) {
                            Task {
                                await reload()
                                await store.loadExpeditions(userId: appState.userId, force: true)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Actions

    private func join() async {
        guard !isBusy else { return }
        guard let uid = appState.userId else {
            _ = appState.requireSignIn()
            return
        }
        isBusy = true
        errorText = nil
        infoText = nil
        // Someone may have taken the last place since this screen was loaded.
        await reload()
        guard exp.isOpen, !item.isFull else {
            errorText = item.isFull ? "Expediția este completă." : "Expediția nu mai primește înscrieri."
            isBusy = false
            return
        }
        do {
            try await CommunityService.join(expeditionId: exp.id, userId: uid)
            infoText = "Te-ai înscris la expediție!"
        } catch {
            errorText = CommunityErrorText.message(error, fallback: "Nu am putut să te înscriu.")
        }
        await reload()
        isBusy = false
    }

    private func leave() async {
        guard !isBusy, let uid = appState.userId else { return }
        isBusy = true
        errorText = nil
        infoText = nil
        do {
            try await CommunityService.leave(expeditionId: exp.id, userId: uid)
            infoText = "Te-ai dezînscris."
        } catch {
            errorText = CommunityErrorText.message(error, fallback: "Nu am putut să te dezînscriu.")
        }
        await reload()
        isBusy = false
    }

    private func edited(_ saved: Expedition) {
        item.expedition = saved
        errorText = nil
        infoText = "Expediție actualizată."
        store.update(item)
        refreshList()
    }

    private func finalize() async {
        guard !isBusy else { return }
        isBusy = true
        errorText = nil
        infoText = nil
        do {
            try await ExpeditionEditorService.finalize(id: exp.id)
            item.expedition.status = "finalized"
            infoText = "Expediția a fost marcată ca finalizată."
            refreshList()
        } catch {
            errorText = ExpeditionEditorService.message(error, fallback: "Nu am putut finaliza expediția.")
        }
        await reload()
        isBusy = false
    }

    private func delete() async {
        guard !isBusy else { return }
        isBusy = true
        errorText = nil
        infoText = nil
        do {
            try await ExpeditionEditorService.delete(id: exp.id)
            store.remove(id: exp.id)
            refreshList()
            dismiss()
        } catch {
            errorText = ExpeditionEditorService.message(error, fallback: "Nu am putut șterge expediția.")
        }
        isBusy = false
    }

    private func refreshList() {
        let userId = appState.userId
        Task { await store.loadExpeditions(userId: userId, force: true) }
    }

    private func loadPaid() async {
        guard let uid = appState.userId, item.isJoined, exp.isPaidGuided else { return }
        if let value = try? await ExpeditionEditorService.isPaid(expeditionId: exp.id, userId: uid) { paid = value }
    }

    private func organizerBlocked() {
        refreshList()
        dismiss()
    }

    private func reload() async {
        guard let uid = appState.userId else { return }
        if let fresh = try? await CommunityService.fetchExpedition(id: exp.id, userId: uid) {
            item = fresh
            store.update(fresh)
            await loadPaid()
        }
    }
}
