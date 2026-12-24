import SwiftUI
import SafariServices
import UIKit

// MARK: - In-app Safari (legal pages and the few pages that exist only on alpora.ro)

struct CommunitySafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let vc = SFSafariViewController(url: url)
        vc.preferredControlTintColor = UIColor(Brand.primary)
        vc.dismissButtonStyle = .close
        return vc
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

/// Identifiable wrapper so a URL can drive `.sheet(item:)`.
struct CommunityWebLink: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

extension View {
    /// Opens `link` in SFSafariViewController when set.
    func communitySafari(_ link: Binding<CommunityWebLink?>) -> some View {
        sheet(item: link) { item in
            CommunitySafariView(url: item.url)
                .ignoresSafeArea()
        }
    }

    /// Web links inside this view open in the app instead of leaving for Safari.
    func opensWebLinksInApp() -> some View { modifier(InAppWebLinks()) }
}

private struct InAppWebLinks: ViewModifier {
    @State private var link: CommunityWebLink?

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "https" else { return .systemAction }
                link = CommunityWebLink(url: url)
                return .handled
            })
            .communitySafari($link)
    }
}

// MARK: - Avatar

struct CommunityAvatar: View {
    let urlString: String?
    let initials: String
    var size: CGFloat = 36

    var body: some View {
        Group {
            if let s = urlString, let url = URL(string: s) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var placeholder: some View {
        Text(initials.isEmpty ? "?" : initials)
            .font(.system(size: size * 0.38, weight: .bold))
            .foregroundStyle(Brand.primary)
            .frame(width: size, height: size)
            .background(Brand.primary.opacity(0.12))
    }
}

// MARK: - States

struct CommunityLoadingView: View {
    var text = "Se încarcă…"
    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

struct CommunityMessageView: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 16)
    }
}

// MARK: - Small pieces

/// Colored capsule label.
struct CommunityTag: View {
    let text: String
    var systemImage: String?
    var color: Color = Brand.primary

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.bold))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color)
    }
}

/// Icon + caption + value, for detail fact grids.
struct CommunityFact: View {
    let systemImage: String
    let caption: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(Brand.primary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(caption).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Section title + card body used on detail screens.
struct CommunitySection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alporaCard()
        }
    }
}

/// Wrapping chips (amenities, regions).
struct CommunityChips: View {
    let items: [String]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self) { item in
                Text(item)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(UIColor.tertiarySystemFill), in: Capsule())
            }
        }
    }
}

/// Remote photo filling its frame, with a neutral placeholder.
struct CommunityRemoteImage: View {
    let url: URL?
    var placeholderSymbol = "photo"
    var onFailure: () -> Void = {}

    var body: some View {
        ZStack {
            Color(UIColor.tertiarySystemFill)
            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure:
                        Image(systemName: placeholderSymbol).foregroundStyle(.secondary)
                            .onAppear(perform: onFailure)
                    default:
                        ProgressView()
                    }
                }
            } else {
                Image(systemName: placeholderSymbol)
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .clipped()
    }
}
