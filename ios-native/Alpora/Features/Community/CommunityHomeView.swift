import SwiftUI
import Observation

/// Data for the Comunitate tab, kept while switching segments.
@MainActor
@Observable
final class CommunityStore {
    var expeditions: CommunityLoad<[ExpeditionItem]> = .idle
    /// The user's own past expeditions that still wait to be finalized.
    var toFinalize: [ExpeditionItem] = []
    var guides: CommunityLoad<[GuideService]> = .idle
    var stays: CommunityLoad<[StayPartner]> = .idle
    /// User the expeditions were loaded for (joined flags depend on it).
    private var expeditionsUserId: UUID?

    func loadExpeditions(userId: UUID?, force: Bool = false) async {
        guard let userId else {
            expeditions = .idle
            toFinalize = []
            expeditionsUserId = nil
            return
        }
        if !force, expeditionsUserId == userId, expeditions.value != nil { return }
        if expeditionsUserId != userId { toFinalize = [] }
        if expeditions.value == nil || expeditionsUserId != userId { expeditions = .loading }
        do {
            let items = try await CommunityService.fetchUpcomingExpeditions(userId: userId)
            expeditions = .loaded(items)
            expeditionsUserId = userId
            if let past = try? await ExpeditionEditorService.fetchToFinalize(userId: userId), expeditionsUserId == userId {
                toFinalize = past
            }
        } catch {
            if expeditions.value == nil || expeditionsUserId != userId {
                expeditions = .failed(CommunityErrorText.message(error, fallback: "Nu am putut încărca expedițiile."))
            }
        }
    }

    /// Replaces one expedition after join / leave / edit (detail screen).
    func update(_ item: ExpeditionItem) {
        if let index = toFinalize.firstIndex(where: { $0.id == item.id }) {
            if item.expedition.isOpen { toFinalize[index] = item } else { toFinalize.remove(at: index) }
        }
        guard var list = expeditions.value, let index = list.firstIndex(where: { $0.id == item.id }) else { return }
        list[index] = item
        expeditions = .loaded(list)
    }

    /// Takes out a deleted expedition without waiting for the next load.
    func remove(id: UUID) {
        toFinalize.removeAll { $0.id == id }
        if let list = expeditions.value { expeditions = .loaded(list.filter { $0.id != id }) }
    }

    func loadGuides(force: Bool = false) async {
        if !force, guides.value != nil { return }
        if guides.value == nil { guides = .loading }
        do {
            let items = try await CommunityService.fetchGuideServices()
            guides = .loaded(items)
        } catch {
            if guides.value == nil {
                guides = .failed(CommunityErrorText.message(error, fallback: "Nu am putut încărca turele cu ghid."))
            }
        }
    }

    func loadStays(force: Bool = false) async {
        if !force, stays.value != nil { return }
        if stays.value == nil { stays = .loading }
        do {
            let items = try await CommunityService.fetchStays()
            stays = .loaded(items)
        } catch {
            if stays.value == nil {
                stays = .failed(CommunityErrorText.message(error, fallback: "Nu am putut încărca cazările."))
            }
        }
    }
}

enum CommunitySegment: String, CaseIterable, Identifiable {
    case posts, expeditions, guides, stays
    var id: String { rawValue }
    var title: String {
        switch self {
        case .posts: return "Postări"
        case .expeditions: return "Expediții"
        case .guides: return "Ghizi"
        case .stays: return "Cazări"
        }
    }
}

/// "Comunitate" tab: Postări / Expediții / Ghizi / Cazări.
struct CommunityHomeView: View {
    @Environment(AppState.self) private var appState
    @State private var store = CommunityStore()
    @State private var posts = PostsStore()
    @State private var writer: PostWriter?

    private var segment: CommunitySegment { appState.communitySegment }

    var body: some View {
        @Bindable var appState = appState
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if segments.count > 1 {
                        Picker("Secțiune", selection: $appState.communitySegment) {
                            ForEach(segments) { s in
                                Text(s.title).tag(s)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    switch segment {
                    case .posts:
                        PostsListView(store: posts, onWrite: writePost)
                    case .expeditions:
                        ExpeditionListView(store: store)
                    case .guides:
                        GuideListView(store: store)
                    case .stays:
                        StayListView(store: store)
                    }
                }
                .padding(16)
            }
            .background(Brand.background)
            .navigationTitle("Comunitate")
            .refreshable { await Task { await reload(force: true) }.value }
            .task(id: segment) { await reload(force: false) }
            .task {
                async let guides: Void = store.loadGuides()
                async let stays: Void = store.loadStays()
                _ = await (guides, stays)
            }
            .onChange(of: segments) { _, now in
                if !now.contains(segment) { appState.communitySegment = .posts }
            }
            .onChange(of: appState.userId) { _, _ in
                Task { await store.loadExpeditions(userId: appState.userId, force: true) }
                Task { await posts.load(userId: appState.userId, force: true) }
            }
            // Blocked or unblocked anywhere in the app.
            .onReceive(NotificationCenter.default.publisher(for: .alporaUserBlocked)) { note in
                if let id = note.object as? UUID { posts.removeAuthor(id) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .alporaUserUnblocked)) { _ in
                Task { await posts.load(userId: appState.userId, force: true) }
            }
            .sheet(item: $writer) { writer in
                PostEditorView(userId: writer.id, onPublished: published)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        LiveShareView()
                    } label: {
                        Label("Locație live", systemImage: "person.2.wave.2")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    SOSButton()
                }
            }
        }
    }

    /// Ghizi and Cazări show up by themselves once partners have active offers.
    private var segments: [CommunitySegment] {
        CommunitySegment.allCases.filter { s in
            switch s {
            case .posts, .expeditions: return true
            case .guides: return !(store.guides.value ?? []).isEmpty
            case .stays: return !(store.stays.value ?? []).isEmpty
            }
        }
    }

    private func writePost() {
        if appState.requireSignIn(), let userId = appState.userId { writer = PostWriter(id: userId) }
    }

    private func published(_ post: CommunityPost) {
        let me = appState.profile
        let author = ExpeditionPerson(userId: post.userId, fullName: me?.fullName, avatarUrl: me?.avatarUrl,
                                      city: me?.city, guideVerified: me?.guideVerified, verified: me?.verified)
        posts.insert(PostItem(post: post, author: author))
    }

    private func reload(force: Bool) async {
        if force {
            // Pull to refresh also looks for new offers in the hidden sections.
            async let newPosts: Void = posts.load(userId: appState.userId, force: true)
            async let expeditions: Void = store.loadExpeditions(userId: appState.userId, force: true)
            async let guides: Void = store.loadGuides(force: true)
            async let stays: Void = store.loadStays(force: true)
            _ = await (newPosts, expeditions, guides, stays)
            return
        }
        switch segment {
        case .posts: await posts.load(userId: appState.userId)
        case .expeditions: await store.loadExpeditions(userId: appState.userId)
        case .guides: await store.loadGuides()
        case .stays: await store.loadStays()
        }
    }
}
