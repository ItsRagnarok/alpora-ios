import SwiftUI
import Supabase
import UIKit

// MARK: - Models

/// What can be booked from the app.
enum BookingItem {
    case stay(StayPartner)
    case guide(GuideService)

    var name: String {
        switch self {
        case .stay(let stay): return stay.name
        case .guide(let service): return service.title
        }
    }
}

enum BookingPayment {
    /// Online payment is not active on the server yet. Turn on together with a pay
    /// button for `pending_payment` bookings.
    static let isAvailable = false
}

/// One row of `public.marketplace_bookings` (RLS: own rows). The embedded name is
/// null when the listing is no longer active.
struct Booking: Decodable, Identifiable {
    struct Stay: Decodable { let name: String }
    struct Tour: Decodable { let title: String }

    let id: UUID
    let bookingType: String
    let startDate: Date
    let endDate: Date?
    let nights: Int?
    let participants: Int?
    let totalAmountCents: Int
    let status: String
    let accommodationPartners: Stay?
    let guideServices: Tour?

    static let columns = "id,booking_type,start_date,end_date,nights,participants,total_amount_cents,status,accommodation_partners(name),guide_services(title)"

    var isTour: Bool { bookingType == "guide_service" }
    var kindLabel: String { isTour ? "Tură cu ghid" : "Cazare" }
    var name: String { accommodationPartners?.name ?? guideServices?.title ?? kindLabel }

    var datesLabel: String {
        guard let endDate else { return CommunityFormat.day(startDate) }
        return "\(CommunityFormat.shortDay.string(from: startDate)) – \(CommunityFormat.day(endDate))"
    }

    var statusLabel: String {
        switch status {
        case "pending_payment": return BookingPayment.isAvailable ? "Așteaptă plata" : "Cerere trimisă"
        case "paid": return "Plătită"
        case "confirmed": return "Confirmată"
        case "cancelled": return "Anulată"
        case "completed": return "Finalizată"
        case "refunded": return "Rambursată"
        default: return status
        }
    }

    var statusColor: Color {
        switch status {
        case "pending_payment": return Brand.warning
        case "paid", "confirmed": return Brand.success
        case "completed": return Brand.primary
        default: return .secondary
        }
    }
}

// MARK: - Service

enum BookingService {
    /// Price and commission are computed on the server. Nil values are left out and
    /// take the defaults of the function.
    private struct CreateParams: Encodable {
        let _booking_type: String
        let _item_id: UUID
        let _start_date: String
        let _end_date: String?
        let _participants: Int?
        let _customer_note: String?
    }

    static func create(_ item: BookingItem, start: Date, end: Date, participants: Int, note: String) async throws {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let customerNote = trimmed.isEmpty ? nil : trimmed
        let startDay = isoDay(start)
        let params: CreateParams
        switch item {
        case .stay(let stay):
            params = CreateParams(_booking_type: "accommodation", _item_id: stay.id, _start_date: startDay,
                                  _end_date: isoDay(end),
                                  _participants: nil, _customer_note: customerNote)
        case .guide(let service):
            params = CreateParams(_booking_type: "guide_service", _item_id: service.id, _start_date: startDay,
                                  _end_date: nil, _participants: participants, _customer_note: customerNote)
        }
        try await supabase.rpc("create_marketplace_booking", params: params).execute()
    }

    /// yyyy-MM-dd in the phone's current time zone. A shared DateFormatter may keep the
    /// zone the app was started in and send the day before after a flight.
    private static func isoDay(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Filtered by user too: RLS lets admins read everybody's bookings.
    static func fetchMine(userId: UUID) async throws -> [Booking] {
        try await supabase
            .from("marketplace_bookings")
            .select(Booking.columns)
            .eq("customer_user_id", value: userId)
            .order("created_at", ascending: false)
            .execute()
            .value
    }

    static func createErrorText(_ error: Error) -> String {
        let fallback = "Nu am putut trimite cererea. Încearcă din nou."
        if let pg = error as? PostgrestError {
            if pg.code == "42501" || pg.code?.hasPrefix("PGRST30") == true || pg.message == "not authenticated" {
                return "Sesiunea a expirat. Autentifică-te din nou ca să poți rezerva."
            }
            // P0001: sentences written in Romanian by the function itself.
            return pg.code == "P0001" ? pg.message : fallback
        }
        // The request may have reached the server: avoid a second booking.
        if let url = error as? URLError, url.code == .timedOut || url.code == .networkConnectionLost {
            return "Conexiunea s-a întrerupt. Înainte să încerci din nou, verifică în Profil › Rezervările mele dacă cererea a ajuns."
        }
        return CommunityErrorText.message(error, fallback: fallback)
    }
}

enum BookingFormat {
    static func nights(_ n: Int) -> String { count(n, one: "1 noapte", many: "nopți") }
    static func people(_ n: Int) -> String { count(n, one: "1 persoană", many: "persoane") }

    /// "2 nopți", "20 de nopți", "101 nopți".
    private static func count(_ n: Int, one: String, many: String) -> String {
        if n == 1 { return one }
        return (1...19).contains(n % 100) ? "\(n) \(many)" : "\(n) de \(many)"
    }
}

// MARK: - Booking sheet

/// Booking request for a stay or a guided tour.
struct BookingSheet: View {
    let item: BookingItem

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var startDate = BookingSheet.day(1, after: Date())
    @State private var endDate = BookingSheet.day(2, after: Date())
    @State private var participants = 1
    @State private var note = ""
    @State private var isSending = false
    @State private var isSent = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Group {
                if isSent { confirmation } else { form }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isSent ? "Închide" : "Anulează") { dismiss() }
                        .disabled(isSending)
                }
            }
        }
        .interactiveDismissDisabled(isSending)
    }

    private var title: String {
        switch item {
        case .stay: return "Rezervă cazarea"
        case .guide: return "Rezervă tura"
        }
    }

    // MARK: Form

    private var form: some View {
        Form {
            switch item {
            case .stay(let stay): staySections(stay)
            case .guide(let service): guideSections(service)
            }

            if let errorText {
                Section {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Brand.danger)
                        .font(.subheadline)
                }
            }

            Section {
                Button(action: send) {
                    HStack {
                        if isSending { ProgressView().tint(.white) }
                        Text(isSending ? "Se trimite…" : "Trimite cererea de rezervare")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        .onChange(of: startDate) { _, newStart in
            let firstCheckout = Self.day(1, after: newStart)
            if endDate < firstCheckout { endDate = firstCheckout }
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(isSending)
        .environment(\.locale, Locale(identifier: "ro_RO"))
    }

    @ViewBuilder
    private func staySections(_ stay: StayPartner) -> some View {
        Section(stay.name) {
            DatePicker("Check-in", selection: $startDate, in: Self.day(0, after: Date())..., displayedComponents: .date)
            DatePicker("Check-out", selection: $endDate, in: Self.day(1, after: startDate)..., displayedComponents: .date)
        }
        Section {
            LabeledContent("Preț pe noapte", value: CommunityFormat.lei(cents: stay.pricePerNightCents))
            LabeledContent("Durată", value: BookingFormat.nights(nights))
            totalRow(cents: stay.pricePerNightCents * nights)
        } footer: {
            Text(Self.requestNote)
        }
        Section {
            TextField("Mesaj pentru gazdă (opțional)", text: $note, axis: .vertical)
                .lineLimit(2...5)
        }
    }

    @ViewBuilder
    private func guideSections(_ service: GuideService) -> some View {
        Section {
            DatePicker("Data turei", selection: $startDate, in: Self.day(0, after: Date())..., displayedComponents: .date)
            Stepper(value: $participants, in: 1...max(1, service.maxParticipants ?? 99)) {
                LabeledContent("Participanți", value: "\(participants)")
            }
        } header: {
            Text(service.title)
        } footer: {
            if let limit = service.maxParticipants {
                Text("Maximum \(BookingFormat.people(limit)).")
            }
        }
        Section {
            totalRow(cents: service.priceCents)
        } footer: {
            Text("Prețul este pentru toată tura, nu de persoană. " + Self.requestNote)
        }
        Section {
            TextField("Mesaj pentru ghid (opțional)", text: $note, axis: .vertical)
                .lineLimit(2...5)
        }
    }

    private static let requestNote = "Trimiți doar o cerere și nu plătești nimic acum. Echipa Alpora te contactează pentru confirmare."

    private func totalRow(cents: Int) -> some View {
        LabeledContent("Total") {
            Text(CommunityFormat.lei(cents: cents))
                .fontWeight(.bold)
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
    }

    private var nights: Int {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: startDate),
                                           to: calendar.startOfDay(for: endDate)).day ?? 1
        return max(1, days)
    }

    private static func day(_ offset: Int, after date: Date) -> Date {
        let start = Calendar.current.startOfDay(for: date)
        return Calendar.current.date(byAdding: .day, value: offset, to: start) ?? start
    }

    // MARK: Confirmation

    private var confirmation: some View {
        ScrollView {
            VStack(spacing: 20) {
                CommunityMessageView(
                    systemImage: "checkmark.circle.fill",
                    title: "Cerere trimisă",
                    message: "Echipa Alpora te contactează pentru confirmare. Cererea pentru „\(item.name)” este în Profil › Rezervările mele."
                )
                .alporaCard()
                NavigationLink("Vezi rezervările mele") {
                    MyBookingsView()
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            .padding(16)
        }
        .background(Brand.background)
    }

    // MARK: Send

    private func send() {
        guard !isSending, !isSent else { return }
        errorText = nil
        guard appState.isSignedIn else {
            show(error: "Autentifică-te ca să poți rezerva.")
            return
        }
        isSending = true
        Task {
            defer { isSending = false }
            do {
                try await BookingService.create(item, start: startDate, end: endDate, participants: participants, note: note)
                isSent = true
                UIAccessibility.post(notification: .screenChanged, argument: "Cerere trimisă")
            } catch {
                show(error: BookingService.createErrorText(error))
            }
        }
    }

    private func show(error text: String) {
        errorText = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}

// MARK: - My bookings

/// "Rezervările mele": stays and guided tours requested by the signed-in user.
struct MyBookingsView: View {
    @Environment(AppState.self) private var appState
    @State private var bookings: CommunityLoad<[Booking]> = .idle
    @State private var refreshError: String?

    var body: some View {
        ScrollView {
            content
                .padding(16)
        }
        .background(Brand.background)
        .navigationTitle("Rezervările mele")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task(id: appState.userId) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if !appState.isSignedIn {
            CommunityMessageView(
                systemImage: "person.crop.circle",
                title: "Nu ești autentificat",
                message: "Intră în cont ca să îți vezi rezervările."
            )
        } else {
            switch bookings {
            case .idle, .loading:
                CommunityLoadingView(text: "Se încarcă rezervările…")
            case .failed(let message):
                CommunityMessageView(
                    systemImage: "wifi.exclamationmark",
                    title: "Nu am putut încărca",
                    message: message,
                    actionTitle: "Reîncearcă",
                    action: {
                        bookings = .loading
                        Task { await load() }
                    }
                )
            case .loaded(let items):
                VStack(spacing: 12) {
                    if let refreshError {
                        Label(refreshError, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(Brand.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if items.isEmpty {
                        CommunityMessageView(
                            systemImage: "calendar",
                            title: "Nicio rezervare încă",
                            message: "Cazările și turele cu ghid pe care le rezervi apar aici.",
                            actionTitle: "Vezi ghizi și cazări",
                            action: { appState.selectedTab = .community }
                        )
                    } else {
                        ForEach(items) { BookingRow(booking: $0) }
                    }
                }
            }
        }
    }

    private func load() async {
        guard let userId = appState.userId else {
            bookings = .idle
            return
        }
        do {
            let items = try await BookingService.fetchMine(userId: userId)
            guard !Task.isCancelled else { return }
            bookings = .loaded(items)
            refreshError = nil
        } catch {
            guard !Task.isCancelled else { return }
            let message = CommunityErrorText.message(error, fallback: "Nu am putut încărca rezervările.")
            if bookings.value == nil { bookings = .failed(message) } else { refreshError = message }
        }
    }
}

private struct BookingRow: View {
    let booking: Booking

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: booking.isTour ? "figure.hiking" : "bed.double.fill")
                .foregroundStyle(Brand.primary)
                .frame(width: 44, height: 44)
                .background(Brand.primary.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(booking.name)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if booking.name != booking.kindLabel {
                    Text(booking.kindLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(details)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    CommunityTag(text: booking.statusLabel, color: booking.statusColor)
                    Spacer()
                    Text(CommunityFormat.lei(cents: booking.totalAmountCents))
                        .font(.subheadline.weight(.heavy))
                        .monospacedDigit()
                }
                .padding(.top, 2)
            }
        }
        .alporaCard()
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        var parts = [booking.datesLabel]
        if let nights = booking.nights { parts.append(BookingFormat.nights(nights)) }
        if let participants = booking.participants { parts.append(BookingFormat.people(participants)) }
        return parts.joined(separator: " · ")
    }
}
