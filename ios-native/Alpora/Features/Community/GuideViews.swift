import SwiftUI

// MARK: - List

/// "Ghizi" segment: active tours from verified guides (`guide_services`), public.
struct GuideListView: View {
    let store: CommunityStore

    var body: some View {
        switch store.guides {
        case .idle, .loading:
            CommunityLoadingView(text: "Se încarcă turele cu ghid…")
        case .failed(let message):
            CommunityMessageView(
                systemImage: "wifi.exclamationmark",
                title: "Nu am putut încărca",
                message: message,
                actionTitle: "Reîncearcă",
                action: { Task { await store.loadGuides(force: true) } }
            )
        case .loaded(let items):
            if items.isEmpty {
                CommunityMessageView(
                    systemImage: "figure.hiking",
                    title: "Nicio tură cu ghid",
                    message: "Momentan nu sunt ture cu ghid disponibile. Revino curând."
                )
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(items) { service in
                        NavigationLink {
                            GuideDetailView(service: service)
                        } label: {
                            GuideServiceCard(service: service)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct GuideServiceCard: View {
    let service: GuideService

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            GuidePhoto(urlString: service.guidePartners?.photoUrl, size: 54)
            VStack(alignment: .leading, spacing: 4) {
                Text(service.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let d = service.durationLabel, !d.isEmpty {
                        CommunityTag(text: d, systemImage: "clock", color: Brand.primary)
                    }
                    if let diff = service.difficulty, !diff.isEmpty {
                        CommunityTag(text: diff, color: Brand.warning)
                    }
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 0) {
                Text(CommunityFormat.lei(cents: service.priceCents))
                    .font(.subheadline.weight(.heavy))
                    .monospacedDigit()
                Text("tura")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .alporaCard()
    }

    private var subtitle: String {
        var parts = [service.guideName]
        if let r = service.region, !r.isEmpty { parts.append(r) }
        return parts.joined(separator: " · ")
    }
}

/// Guide photo or a compass placeholder.
struct GuidePhoto: View {
    let urlString: String?
    var size: CGFloat = 54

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
        Image(systemName: "safari.fill")
            .font(.system(size: size * 0.4))
            .foregroundStyle(Brand.primary)
            .frame(width: size, height: size)
            .background(Brand.primary.opacity(0.12))
    }
}

// MARK: - Detail

struct GuideDetailView: View {
    @Environment(AppState.self) private var appState
    let service: GuideService
    @State private var webLink: CommunityWebLink?

    private var guide: GuidePartnerPublic? { service.guidePartners }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    GuidePhoto(urlString: guide?.photoUrl, size: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(service.title)
                            .font(.title2.weight(.heavy))
                            .fixedSize(horizontal: false, vertical: true)
                        Label(service.guideName, systemImage: "person.fill.checkmark")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let r = service.region, !r.isEmpty {
                            Label(r, systemImage: "mappin.and.ellipse")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack(spacing: 8) {
                    GuideStat(value: CommunityFormat.lei(cents: service.priceCents), caption: "Preț tură")
                    GuideStat(value: nonEmpty(service.durationLabel) ?? "–", caption: "Durată")
                    GuideStat(value: nonEmpty(service.difficulty) ?? "–", caption: "Dificultate")
                }

                bookingSection

                if let d = nonEmpty(service.description) {
                    CommunitySection(title: "Despre tură") {
                        Text(d).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let max = service.maxParticipants {
                    CommunitySection(title: "Grup") {
                        CommunityFact(systemImage: "person.3.fill", caption: "Participanți", value: "maximum \(max) persoane")
                    }
                }

                if guide?.bio != nil || guide?.certificationInfo != nil || !(guide?.regions ?? []).isEmpty {
                    CommunitySection(title: "Despre ghid") {
                        if let cert = nonEmpty(guide?.certificationInfo) {
                            Label(cert, systemImage: "checkmark.shield.fill")
                                .font(.subheadline)
                                .foregroundStyle(Brand.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let bio = nonEmpty(guide?.bio) {
                            Text(bio).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        }
                        if let regions = guide?.regions, !regions.isEmpty {
                            Text("Zone").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                            CommunityChips(items: regions)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Brand.background)
        .navigationTitle("Tură cu ghid")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: service.webURL, subject: Text(service.title), message: Text("\(service.title) · \(service.guideName)")) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .communitySafari($webLink)
    }

    private var bookingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                webLink = CommunityWebLink(url: service.webURL)
            } label: {
                Label("Rezervă pe alpora.ro", systemImage: "calendar.badge.plus")
            }
            .buttonStyle(PrimaryButtonStyle())
            Text(appState.isSignedIn
                 ? "Alegi data și numărul de participanți, apoi plătești online pe site. Poate fi nevoie să te autentifici și acolo."
                 : "Alegi data și numărul de participanți, apoi plătești online pe site, cu contul tău Alpora.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }
}

private struct GuideStat: View {
    let value: String
    let caption: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.subheadline.weight(.heavy))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
