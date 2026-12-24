import SwiftUI

// MARK: - List

/// What a tap in the list opens.
private enum PostDestination: Hashable {
    case post(PostItem)
    case route(Route)
}

/// The account a new post is written from. The form belongs to the Comunitate tab, not to this
/// segment: it stays open when a notification changes the segment.
struct PostWriter: Identifiable { let id: UUID }

/// "Postări" segment: what the members write, newest first (signed-in users only, as on the web: RLS).
struct PostsListView: View {
    @Environment(AppState.self) private var appState
    let store: PostsStore
    let onWrite: () -> Void
    @State private var opened: PostDestination?

    var body: some View {
        // A real container, not Group: the opened screen must survive a change of state below.
        VStack(spacing: 0) {
            if !appState.isSignedIn {
                CommunityMessageView(
                    systemImage: "photo.on.rectangle.angled",
                    title: "Postările comunității",
                    message: "Autentifică-te ca să vezi poze și povești de pe munte și să scrii și tu.",
                    actionTitle: "Autentificare",
                    action: { _ = appState.requireSignIn() }
                )
                .alporaCard()
            } else {
                switch store.posts {
                case .idle, .loading:
                    CommunityLoadingView(text: "Se încarcă postările…")
                case .failed(let message):
                    CommunityMessageView(
                        systemImage: "wifi.exclamationmark",
                        title: "Nu am putut încărca",
                        message: message,
                        actionTitle: "Reîncearcă",
                        action: { Task { await store.load(userId: appState.userId, force: true) } }
                    )
                case .loaded(let items):
                    loadedContent(items)
                }
            }
        }
        .environment(\.postPhotoReloads, store.reloads)
        .navigationDestination(item: $opened) { target in
            switch target {
            case .post(let item): PostDetailView(item: item, store: store)
            case .route(let route): RouteDetailView(route: route)
            }
        }
    }

    @ViewBuilder
    private func loadedContent(_ items: [PostItem]) -> some View {
        if items.isEmpty && !store.hasMore {
            CommunityMessageView(
                systemImage: "photo.on.rectangle.angled",
                title: "Nicio postare încă",
                message: "Fii primul care povestește o tură.",
                actionTitle: "Scrie o postare",
                action: onWrite
            )
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if let error = store.refreshError {
                    Label(error, systemImage: "wifi.exclamationmark")
                        .font(.subheadline)
                        .foregroundStyle(Brand.danger)
                }
                PostsFeed(items: items, onWrite: onWrite, onOpen: { opened = .post($0) },
                          onOpenRoute: { opened = .route($0) }, onDeleted: { store.remove(id: $0.id) })
                if store.hasMore { moreRow }
            }
        }
    }

    @ViewBuilder
    private var moreRow: some View {
        if store.moreFailed {
            Button("Arată mai multe") { loadMore() }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        } else {
            // Lazy, so that it appears only at the end of the list; a new id for every page.
            LazyVStack {
                ProgressView()
                    .padding(.vertical, 16)
                    .id(store.cursor)
                    .onAppear(perform: loadMore)
            }
        }
    }

    private func loadMore() {
        Task { await store.loadMore() }
    }
}

/// The button and the cards of the list.
private struct PostsFeed: View {
    let items: [PostItem]
    let onWrite: () -> Void
    let onOpen: (PostItem) -> Void
    let onOpenRoute: (Route) -> Void
    let onDeleted: (PostItem) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Button(action: onWrite) {
                Label("Scrie o postare", systemImage: "square.and.pencil")
            }
            .buttonStyle(PrimaryButtonStyle())
            ForEach(items) { item in
                PostCard(item: item, onOpen: { onOpen(item) }, onOpenRoute: onOpenRoute, onDeleted: { onDeleted(item) })
            }
        }
    }
}

#if DEBUG
/// The list with sample posts, for the CI screenshots.
struct PostsSampleView: View {
    @State private var items = PostItem.samples()

    var body: some View {
        NavigationStack {
            ScrollView {
                PostsFeed(items: items, onWrite: {}, onOpen: { _ in }, onOpenRoute: { _ in }, onDeleted: { _ in })
                    .padding(16)
            }
            .background(Brand.background)
            .navigationTitle("Comunitate")
        }
    }
}
#endif

// MARK: - Card

/// One post, in the list and at the top of its own screen.
struct PostCard: View {
    let item: PostItem
    /// Nil on the screen of the post.
    var onOpen: (() -> Void)?
    /// Nil: the trail is shown separately.
    var onOpenRoute: ((Route) -> Void)?
    let onDeleted: () -> Void
    var onBlocked: () -> Void = {}
    /// A tap on a photo; without it, the photo opens the post.
    var onPhoto: ((Int) -> Void)?

    @Environment(AppState.self) private var appState

    private var post: CommunityPost { item.post }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            details
            if !post.body.isEmpty {
                Text(post.body)
                    .font(.subheadline)
                    .lineLimit(onOpen == nil ? nil : 8)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { onOpen?() }
            }
            if !post.images.isEmpty {
                PostPhotos(paths: post.images) { index in
                    if let onPhoto { onPhoto(index) } else { onOpen?() }
                }
            }
            footer
        }
        .alporaCard()
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            ProfileAvatarView(path: item.author?.avatarUrl, name: item.authorName, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(item.authorName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if item.author?.guideVerified == true {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(Brand.pro)
                            .font(.caption)
                            .accessibilityLabel("Ghid verificat")
                    } else if item.author?.verified == true {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(Brand.primary)
                            .font(.caption)
                            .accessibilityLabel("Verificat")
                    }
                }
                Text(PostFormat.published(item.publishedAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if post.userId == appState.userId {
                PostDeleteMenu(title: "Șterge postarea", question: "Ștergi postarea?") {
                    try await PostsService.delete(post)
                    onDeleted()
                }
            } else {
                ModerationMenu(userId: post.userId, name: item.authorName, kind: "post", targetId: post.id, onBlocked: onBlocked)
            }
        }
    }

    @ViewBuilder
    private var details: some View {
        let activity = post.activityType ?? ""
        let expedition = post.expeditions?.title ?? ""
        if !activity.isEmpty || post.difficulty != nil {
            HStack(spacing: 6) {
                if !activity.isEmpty { CommunityTag(text: activity.prefix(1).uppercased() + activity.dropFirst()) }
                if let difficulty = post.difficulty { CommunityTag(text: difficulty.label, color: difficulty.color) }
            }
        }
        if post.placeLabel != nil || post.activityDate != nil || !expedition.isEmpty || item.routeName != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let place = post.placeLabel { Label(place, systemImage: "mountain.2.fill") }
                if let day = post.activityDate { Label("Tura: \(Format.dayFormatter.string(from: day))", systemImage: "calendar") }
                if !expedition.isEmpty { Label("Expediție: \(expedition)", systemImage: "person.3.fill") }
                if let name = item.routeName, let routeId = post.routeId {
                    if let onOpenRoute {
                        PostRouteButton(routeId: routeId, name: name, onOpen: onOpenRoute)
                    } else {
                        Label(name, systemImage: PostRouteButton.symbol)
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 20) {
            Button(action: like) {
                HStack(spacing: 5) {
                    Image(systemName: item.isLiked ? "heart.fill" : "heart")
                        .foregroundStyle(item.isLiked ? Brand.danger : Color.secondary)
                    if item.likeCount > 0 { Text("\(item.likeCount)").monospacedDigit() }
                }
                .frame(minWidth: 32, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(item.isLiked ? "Retrage aprecierea" : "Apreciază")
            .accessibilityValue(PostFormat.likes(item.likeCount))
            if let onOpen {
                Button(action: onOpen) { commentsLabel }
                    .accessibilityLabel("Deschide postarea, \(PostFormat.comments(item.commentCount))")
            } else {
                commentsLabel
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(PostFormat.comments(item.commentCount))
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.plain)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.secondary)
    }

    private var commentsLabel: some View {
        HStack(spacing: 5) {
            Image(systemName: "bubble.right")
            if item.commentCount > 0 { Text("\(item.commentCount)").monospacedDigit() }
        }
        .frame(minWidth: 32, minHeight: 32, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func like() {
        guard appState.requireSignIn(), let userId = appState.userId else { return }
        Task {
            do {
                try await item.toggleLike(userId: userId)
            } catch {
                appState.alertMessage = PostsService.message(error, fallback: "Aprecierea nu a putut fi salvată. Încearcă din nou.")
            }
        }
    }
}

/// The trail of a post. Trails are read from the catalogue, which may have to be downloaded first.
private struct PostRouteButton: View {
    static let symbol = "point.topleft.down.to.point.bottomright.curvepath"

    let routeId: UUID
    let name: String
    let onOpen: (Route) -> Void

    @Environment(AppState.self) private var appState
    @State private var isLoading = false

    var body: some View {
        Button {
            isLoading = true
            Task {
                let route = await RoutesService.route(id: routeId)
                isLoading = false
                if let route {
                    onOpen(route)
                } else {
                    appState.alertMessage = "Traseul nu a putut fi deschis. Verifică semnalul și încearcă din nou."
                }
            }
        } label: {
            HStack(spacing: 6) {
                Label(name, systemImage: Self.symbol)
                    .multilineTextAlignment(.leading)
                if isLoading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                }
            }
            .fontWeight(.semibold)
            .foregroundStyle(Brand.primary)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .accessibilityHint("Deschide traseul")
    }
}

/// "…" menu of the user's own post or comment.
private struct PostDeleteMenu: View {
    let title: String
    let question: String
    let delete: () async throws -> Void

    @State private var showConfirm = false
    @State private var isBusy = false
    @State private var errorText: String?

    var body: some View {
        Menu {
            Button(role: .destructive) {
                showConfirm = true
            } label: {
                Label(title, systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(Rectangle())
        }
        .disabled(isBusy)
        .accessibilityLabel("Mai multe opțiuni")
        .confirmationDialog(question, isPresented: $showConfirm, titleVisibility: .visible) {
            Button("Șterge", role: .destructive, action: run)
            Button("Anulează", role: .cancel) {}
        } message: {
            Text("Această acțiune nu poate fi anulată.")
        }
        // On its own view: only one alert per view is reliable.
        .background {
            Color.clear
                .alert("Alpora", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(errorText ?? "")
                }
        }
    }

    private func run() {
        guard !isBusy else { return }
        isBusy = true
        Task {
            do {
                try await delete()
            } catch {
                errorText = PostsService.message(error, fallback: "Ștergerea nu a reușit. Încearcă din nou.")
            }
            isBusy = false
        }
    }
}

// MARK: - Photos

/// The photos of a post, one at a time, with swipe.
private struct PostPhotos: View {
    let paths: [String]
    let onTap: (Int) -> Void

    @State private var index = 0

    var body: some View {
        Color(UIColor.tertiarySystemFill)
            .aspectRatio(4 / 3, contentMode: .fit)
            .overlay {
                if paths.count == 1 {
                    PostPhoto(path: paths[0])
                } else {
                    TabView(selection: $index) {
                        ForEach(paths.indices, id: \.self) { i in
                            PostPhoto(path: paths[i]).tag(i)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .always))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { onTap(index) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(paths.count == 1 ? "Poză" : "Poza \(index + 1) din \(paths.count)")
            .accessibilityAddTraits([.isImage, .isButton])
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: index = min(index + 1, paths.count - 1)
                case .decrement: index = max(index - 1, 0)
                @unknown default: break
                }
            }
    }
}

private struct PostPhotoReloadsKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    /// Changes with every pull to refresh of the screen that shows the photos.
    var postPhotoReloads: Int {
        get { self[PostPhotoReloadsKey.self] }
        set { self[PostPhotoReloadsKey.self] = newValue }
    }
}

/// One photo from the private bucket, filling exactly the space it is given.
struct PostPhoto: View {
    let path: String

    @Environment(\.postPhotoReloads) private var reloads
    @State private var url: URL?
    @State private var hasFailed = false
    /// A new number makes a failed photo load again; the others stay as they are.
    @State private var attempt = 0

    var body: some View {
        Color.clear
            .overlay { image }
            .clipped()
            // Runs again when the photo comes back on screen, so an expired link is renewed, and
            // after a refresh.
            .task(id: "\(path)#\(reloads)") {
                if hasFailed {
                    hasFailed = false
                    attempt += 1
                }
                // Without signal, the photo already shown stays.
                if let signed = await PostImageCache.shared.url(for: path) { url = signed }
            }
    }

    @ViewBuilder
    private var image: some View {
        #if DEBUG
        if path.hasPrefix("sample-") {
            ZStack {
                Brand.gradient
                Image(systemName: "mountain.2.fill").font(.system(size: 64)).foregroundStyle(.white.opacity(0.85))
            }
        } else {
            remote
        }
        #else
        remote
        #endif
    }

    private var remote: some View {
        CommunityRemoteImage(url: url, onFailure: { hasFailed = true })
            .id(attempt)
    }
}

/// The photo opened from the post, over the whole screen.
private struct PostPhotoOpened: Identifiable { let id: Int }

/// Whole photos on black: the card crops them.
private struct PostPhotoViewer: View {
    let paths: [String]
    @State private var index: Int
    @Environment(\.dismiss) private var dismiss

    init(paths: [String], start: Int) {
        self.paths = paths
        _index = State(initialValue: start)
    }

    var body: some View {
        TabView(selection: $index) {
            ForEach(paths.indices, id: \.self) { i in
                WholePhoto(path: paths[i])
                    .accessibilityLabel("Poza \(i + 1) din \(paths.count)")
                    .tag(i)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: paths.count > 1 ? .always : .never))
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.5))
                    .frame(width: 44, height: 44)
            }
            .padding(8)
            .accessibilityLabel("Închide")
        }
    }

    private struct WholePhoto: View {
        let path: String
        @State private var url: URL?
        @State private var isLoaded = false

        var body: some View {
            Group {
                if let url {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image): image.resizable().scaledToFit()
                        case .failure: unavailable
                        default: ProgressView().tint(.white)
                        }
                    }
                } else if isLoaded {
                    unavailable
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: path) {
                url = await PostImageCache.shared.url(for: path)
                isLoaded = true
            }
        }

        private var unavailable: some View {
            Label("Poza nu a putut fi încărcată.", systemImage: "wifi.exclamationmark")
                .foregroundStyle(.white)
        }
    }
}

// MARK: - Detail

/// A post with its comments.
struct PostDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let item: PostItem
    let store: PostsStore
    @State private var comments: CommunityLoad<[PostComment]> = .idle
    @State private var route: Route?
    @State private var isGone = false
    @State private var photo: PostPhotoOpened?
    @State private var draft = ""
    /// The id under which this text is sent, kept until it is saved.
    @State private var sending: (id: UUID, text: String)?
    @State private var isSending = false
    @State private var errorText: String?
    @FocusState private var isWriting: Bool

    private static let maxComment = 500

    var body: some View {
        ScrollView {
            if isGone {
                CommunityMessageView(systemImage: "text.badge.xmark", title: "Postarea nu mai este disponibilă",
                                     message: "Poate a fost ștearsă între timp.")
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    PostCard(item: item, onDeleted: deleted, onBlocked: { dismiss() }, onPhoto: { photo = PostPhotoOpened(id: $0) })
                    if let route {
                        CommunitySection(title: "Traseu") {
                            NavigationLink {
                                RouteDetailView(route: route)
                            } label: {
                                ProfileRouteRow(route: route)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    commentsSection
                }
                .padding(16)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Brand.background)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isGone { inputBar }
        }
        .navigationTitle("Postare")
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.postPhotoReloads, store.reloads)
        .refreshable {
            store.retryPhotos()
            await Task { await load() }.value
        }
        .task { await load() }
        .task(id: item.post.routeId) {
            guard let id = item.post.routeId, route?.id != id else { return }
            route = await RoutesService.route(id: id)
        }
        .fullScreenCover(item: $photo) { PostPhotoViewer(paths: item.post.images, start: $0.id) }
        // Another account sees other posts, and must not send the text written by this one.
        .onChange(of: appState.userId) { _, _ in dismiss() }
    }

    // MARK: Comments

    private var commentsSection: some View {
        CommunitySection(title: "Comentarii") {
            switch comments {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
            case .failed(let message):
                Text(message).font(.subheadline).foregroundStyle(.secondary)
                Button("Reîncearcă") { Task { await load() } }
                    .font(.subheadline.weight(.semibold))
            case .loaded(let list) where list.isEmpty:
                Text("Încă nu a comentat nimeni.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            case .loaded(let list):
                ForEach(list) { comment in
                    row(comment)
                    if comment.id != list.last?.id { Divider() }
                }
            }
        }
    }

    private func row(_ comment: PostComment) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ProfileAvatarView(path: comment.author?.avatarUrl, name: comment.authorName, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(comment.authorName).font(.subheadline.weight(.semibold))
                Text(comment.row.body)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(PostFormat.published(comment.row.createdAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let userId = appState.userId, comment.row.userId == userId {
                PostDeleteMenu(title: "Șterge comentariul", question: "Ștergi comentariul?") {
                    try await PostsService.deleteComment(id: comment.id, userId: userId)
                    keepComments { $0.id != comment.id }
                }
            } else {
                ModerationMenu(userId: comment.row.userId, name: comment.authorName, kind: "comment", targetId: comment.id) {
                    keepComments { $0.row.userId != comment.row.userId }
                    if comment.row.userId == item.post.userId { dismiss() }
                }
            }
        }
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Brand.danger)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Scrie un comentariu…", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($isWriting)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Brand.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .disabled(isSending)
                    .onChange(of: draft) { _, text in
                        let cut = PostFormat.limited(text, to: Self.maxComment)
                        if cut != text { draft = cut }
                    }
                if isSending {
                    ProgressView().frame(width: 34, height: 40)
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(canSend ? Brand.primary : Color.secondary.opacity(0.5))
                    }
                    .disabled(!canSend)
                    .accessibilityLabel("Trimite comentariul")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: Actions

    private var canSend: Bool {
        !isSending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func load() async {
        if comments.value == nil { comments = .loading }
        let id = item.id
        let started = Date()
        do {
            async let freshTask = PostsService.item(id: id)
            async let commentsTask = PostsService.comments(postId: id)
            let (fresh, list) = try await (freshTask, commentsTask)
            guard let fresh else {
                isGone = true
                store.remove(id: id)
                return
            }
            // The same object as in the list, so both show the new values.
            item.update(from: fresh, loadStarted: started)
            showComments(list)
        } catch {
            if PostsService.isCancelled(error) || comments.value != nil { return }
            comments = .failed(PostsService.message(error, fallback: "Nu am putut încărca comentariile."))
        }
    }

    private func showComments(_ list: [PostComment]) {
        comments = .loaded(list)
        item.commentCount = list.count
    }

    private func keepComments(_ isKept: (PostComment) -> Bool) {
        if let list = comments.value { showComments(list.filter(isKept)) }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, let userId = appState.userId else { return }
        if sending?.text != text { sending = (UUID(), text) }
        guard let id = sending?.id else { return }
        isSending = true
        errorText = nil
        Task {
            do {
                let row = try await PostsService.addComment(id: id, postId: item.id, userId: userId, body: text)
                let me = appState.profile
                let author = ExpeditionPerson(userId: userId, fullName: me?.fullName, avatarUrl: me?.avatarUrl)
                if let list = comments.value {
                    showComments(list.filter { $0.id != row.id } + [PostComment(row: row, author: author)])
                } else {
                    await load()
                }
                sending = nil
                draft = ""
                isWriting = false
            } catch {
                errorText = PostsService.message(error, fallback: "Comentariul nu a putut fi trimis. Încearcă din nou.")
            }
            isSending = false
        }
    }

    private func deleted() {
        store.remove(id: item.id)
        dismiss()
    }
}
