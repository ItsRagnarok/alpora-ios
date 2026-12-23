import SwiftUI

// MARK: - List

/// "Cazări" segment: partner accommodation (`accommodation_partners`, active rows), public.
struct StayListView: View {
    let store: CommunityStore

    var body: some View {
        switch store.stays {
        case .idle, .loading:
            CommunityLoadingView(text: "Se încarcă cazările…")
        case .failed(let message):
            CommunityMessageView(
                systemImage: "wifi.exclamationmark",
                title: "Nu am putut încărca",
                message: message,
                actionTitle: "Reîncearcă",
                action: { Task { await store.loadStays(force: true) } }
            )
        case .loaded(let items):
            if items.isEmpty {
                CommunityMessageView(
                    systemImage: "bed.double",
                    title: "Nicio cazare disponibilă",
                    message: "Momentan nu sunt cazări partenere. Revino curând."
                )
            } else {
                LazyVStack(spacing: 14) {
                    ForEach(items) { stay in
                        NavigationLink {
                            StayDetailView(stay: stay)
                        } label: {
                            StayCard(stay: stay)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct StayCard: View {
    let stay: StayPartner

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CommunityRemoteImage(url: stay.photoURLs.first, placeholderSymbol: "bed.double.fill")
                .frame(height: 160)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(stay.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(CommunityFormat.lei(cents: stay.pricePerNightCents))
                            .font(.subheadline.weight(.heavy))
                            .monospacedDigit()
                        Text("/ noapte")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if let place = stay.placeLabel {
                    Label(place, systemImage: "mappin.and.ellipse")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let cap = stay.capacity {
                        CommunityTag(text: "max \(cap) pers.", systemImage: "person.2.fill", color: Brand.primary)
                    }
                    ForEach(Array((stay.amenities ?? []).prefix(2)), id: \.self) { amenity in
                        CommunityTag(text: amenity, color: Brand.success)
                    }
                }
            }
            .padding(14)
        }
        .background(Brand.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Detail

struct StayDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openURL) private var openURL
    @State private var stay: StayPartner
    @State private var showBooking = false
    @State private var didLoadDetail = false

    /// The web page doesn't show the partner's phone / email (bookings go through
    /// the marketplace). Set to false to hide direct contact the same way.
    private static let showsDirectContact = false

    init(stay: StayPartner) {
        _stay = State(initialValue: stay)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                gallery
                VStack(alignment: .leading, spacing: 6) {
                    Text(stay.name)
                        .font(.title2.weight(.heavy))
                        .fixedSize(horizontal: false, vertical: true)
                    if let loc = stay.locationLabel, !loc.isEmpty {
                        Label(loc, systemImage: "mappin.and.ellipse")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    let area = [stay.region, stay.county].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    if !area.isEmpty {
                        Label(area, systemImage: "map")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(alignment: .firstTextBaseline) {
                    (Text(CommunityFormat.lei(cents: stay.pricePerNightCents)).font(.title3.weight(.heavy))
                     + Text(" / noapte").font(.subheadline).foregroundColor(.secondary))
                    Spacer()
                    if let cap = stay.capacity {
                        Label("max \(cap) persoane", systemImage: "person.2.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .alporaCard()

                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        if appState.requireSignIn() { showBooking = true }
                    } label: {
                        Label("Rezervă", systemImage: "calendar.badge.plus")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    Text(appState.isSignedIn
                         ? "Alegi datele de check-in și check-out și trimiți cererea de rezervare."
                         : "Alegi datele de check-in și check-out și trimiți cererea de rezervare, cu contul tău Alpora.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let d = stay.description, !d.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    CommunitySection(title: "Despre cazare") {
                        Text(d).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let amenities = stay.amenities, !amenities.isEmpty {
                    CommunitySection(title: "Facilități") {
                        CommunityChips(items: amenities)
                    }
                }

                if Self.showsDirectContact { contactSection }
            }
            .padding(16)
        }
        .background(Brand.background)
        .navigationTitle("Cazare")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: stay.webURL, subject: Text(stay.name), message: Text(stay.name)) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .task {
            guard !didLoadDetail else { return }
            if let full = try? await CommunityService.fetchStay(id: stay.id) {
                stay = full
            }
            didLoadDetail = true
        }
        .sheet(isPresented: $showBooking) { BookingSheet(item: .stay(stay)) }
    }

    @ViewBuilder
    private var gallery: some View {
        let urls = stay.photoURLs
        if urls.isEmpty {
            CommunityRemoteImage(url: nil, placeholderSymbol: "bed.double.fill")
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            TabView {
                ForEach(urls, id: \.self) { url in
                    CommunityRemoteImage(url: url, placeholderSymbol: "photo")
                }
            }
            .tabViewStyle(.page(indexDisplayMode: urls.count > 1 ? .automatic : .never))
            .frame(height: 240)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    @ViewBuilder
    private var contactSection: some View {
        let phone = stay.phone?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let email = stay.email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let note = stay.contactNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !phone.isEmpty || !email.isEmpty || !note.isEmpty {
            CommunitySection(title: "Contact") {
                if !phone.isEmpty {
                    Button {
                        let digits = phone.filter { $0.isNumber || $0 == "+" }
                        if let url = URL(string: "tel://\(digits)") { openURL(url) }
                    } label: {
                        Label(phone, systemImage: "phone.fill")
                    }
                }
                if !email.isEmpty {
                    Button {
                        if let url = URL(string: "mailto:\(email)") { openURL(url) }
                    } label: {
                        Label(email, systemImage: "envelope.fill")
                    }
                }
                if !note.isEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
