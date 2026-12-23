import SwiftUI
import SafariServices

/// Round avatar: signed photo from `profiles.avatar_url`, or the initials.
struct ProfileAvatarView: View {
    let path: String?
    let name: String
    var size: CGFloat = 44

    @State private var url: URL?

    var body: some View {
        ZStack {
            Circle().fill(Brand.gradient)
            Text(initials)
                .font(.system(size: size * 0.38, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Color.clear
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: path) {
            url = await ProfileAvatarCache.shared.url(for: path)
        }
        .accessibilityHidden(true)
    }

    private var initials: String {
        let parts = name.split(whereSeparator: { $0 == " " || $0 == "-" }).filter { !$0.isEmpty }
        guard let first = parts.first?.first else { return "?" }
        if parts.count == 1 { return String(parts[0].prefix(2)).uppercased() }
        let last = parts.last?.first.map(String.init) ?? ""
        return (String(first) + last).uppercased()
    }
}

/// A web page opened in-app with SFSafariViewController.
struct ProfileWebLink: Identifiable {
    let url: URL
    var id: String { url.absoluteString }

    static let terms = ProfileWebLink(url: URL(string: "https://alpora.ro/info/termeni?app=ios")!)
    static let privacy = ProfileWebLink(url: URL(string: "https://alpora.ro/info/confidentialitate?app=ios")!)
    static let rules = ProfileWebLink(url: URL(string: "https://alpora.ro/info/reguli-comunitate?app=ios")!)
    static let contact = ProfileWebLink(url: URL(string: "https://alpora.ro/info/contact?app=ios")!)
}

enum ProfileContact {
    /// Same address as alpora.ro/info/contact.
    static let mail = URL(string: "mailto:contact@alpora.ro?subject=Suport")!
}

struct ProfileSafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let vc = SFSafariViewController(url: url)
        vc.preferredControlTintColor = UIColor(Brand.primary)
        return vc
    }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

/// Section title used above the profile cards.
struct ProfileSectionTitle: View {
    let title: String
    var systemImage: String?

    init(_ title: String, systemImage: String? = nil) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage).foregroundStyle(Brand.primary)
            }
            Text(title).font(.headline)
            Spacer()
        }
    }
}

/// Gold "PRO" pill.
struct ProfileProBadge: View {
    var body: some View {
        Label("PRO", systemImage: "crown.fill")
            .font(.caption.weight(.heavy))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Brand.pro, in: Capsule())
            .foregroundStyle(.white)
            .accessibilityLabel("Membru Alpora Pro")
    }
}

/// Small coloured chip (experience level, founder, verified…).
struct ProfileChip: View {
    let text: String
    var systemImage: String?
    var color: Color = Brand.primary

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color)
    }
}

/// One saved trail: cover, name, place, distance/duration, difficulty.
struct ProfileRouteRow: View {
    let route: Route
    /// Off inside a `List`, where NavigationLink already draws one.
    var showsChevron = true

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Brand.gradient)
                Image(systemName: "mountain.2.fill").foregroundStyle(.white.opacity(0.85))
                if let url = route.coverURL {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Color.clear
                        }
                    }
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(route.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let place = placeText {
                    Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 10) {
                    Label(Format.km(route.distanceKm), systemImage: "arrow.left.and.right")
                    Label(Format.duration(minutes: route.durationMinutes), systemImage: "clock")
                    if let difficulty = route.difficulty {
                        Text(difficulty.label)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(difficulty.color.opacity(0.15), in: Capsule())
                            .foregroundStyle(difficulty.color)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            }
            Spacer(minLength: 0)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    private var placeText: String? {
        let parts = [route.mountainGroup, route.county].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Full list of saved trails.
struct ProfileSavedRoutesView: View {
    let routes: [Route]

    var body: some View {
        List(routes) { route in
            NavigationLink {
                RouteDetailView(route: route)
            } label: {
                ProfileRouteRow(route: route, showsChevron: false)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Trasee salvate")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if routes.isEmpty {
                ContentUnavailableView(
                    "Niciun traseu salvat",
                    systemImage: "bookmark",
                    description: Text("Apasă pe semnul de salvare de pe un traseu ca să-l găsești rapid aici.")
                )
            }
        }
    }
}
