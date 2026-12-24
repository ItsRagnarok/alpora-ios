import SwiftUI
import PhotosUI
import ImageIO
import Supabase

// MARK: - Photos

/// A chosen photo, ready to be sent.
struct PostDraftPhoto: Identifiable {
    let id = UUID()
    let jpeg: Data
    let preview: UIImage

    /// At most 1600 px, as on the website. The photo is drawn again from its pixels, so the file
    /// holds nothing of what the camera wrote in the original (place, date, phone).
    static func make(from data: Data) async -> PostDraftPhoto? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = scaled(source, maxPixels: 1600),
              let small = scaled(source, maxPixels: 320) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let jpeg = UIGraphicsImageRenderer(size: rect.size, format: format).jpegData(withCompressionQuality: 0.82) { context in
            UIColor.white.setFill() // behind transparent pictures
            context.fill(rect)
            UIImage(cgImage: image).draw(in: rect)
        }
        return PostDraftPhoto(jpeg: jpeg, preview: UIImage(cgImage: small))
    }

    /// Turned upright, without opening the full-size picture in memory.
    private static func scaled(_ source: CGImageSource, maxPixels: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

// MARK: - Draft

/// The post being written and its sending. The text and the photos stay here until the post is published.
@MainActor
@Observable
final class PostComposer {
    enum Phase: Equatable {
        case editing
        /// Number of the photo being sent, from 1.
        case uploading(Int)
        case saving
    }

    /// Limits of the website (`CreatePostDialog.tsx`, `communityPostSchema`).
    static let maxPhotos = 6
    static let maxText = 2000
    static let maxMountain = 120

    private struct NotConfirmedError: Error {}

    /// The account the form was opened from.
    let userId: UUID
    var text = ""
    var mountain = ""
    var hasDay = false
    var day = Date()
    private(set) var photos: [PostDraftPhoto] = []
    private(set) var phase = Phase.editing
    private(set) var isPreparing = false
    /// Sent, but the answer was lost: the post may already be public. It can only be sent
    /// again as it is, with the same id.
    private(set) var unconfirmed: PostsService.NewPost?
    var errorText: String?

    @ObservationIgnored private var task: Task<Void, Never>?

    init(userId: UUID) {
        self.userId = userId
    }

    var isBusy: Bool { phase != .editing }
    var isEmpty: Bool { trimmed(text).isEmpty && photos.isEmpty && trimmed(mountain).isEmpty }
    var canPublish: Bool { !isBusy && !isPreparing && (!trimmed(text).isEmpty || !photos.isEmpty) }
    var freePlaces: Int { max(0, Self.maxPhotos - photos.count) }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: Photos

    func add(_ items: [PhotosPickerItem]) async {
        guard !isPreparing, !isBusy else { return }
        isPreparing = true
        defer { isPreparing = false }
        var failed = 0
        for item in items.prefix(freePlaces) {
            if let data = try? await item.loadTransferable(type: Data.self), let photo = await PostDraftPhoto.make(from: data) {
                photos.append(photo)
            } else {
                failed += 1
            }
        }
        if failed > 0 {
            errorText = (failed == 1 ? "O poză nu a putut fi adăugată." : "\(failed) poze nu au putut fi adăugate.")
                + " Dacă sunt păstrate în iCloud, ai nevoie de internet."
        }
    }

    func remove(_ photo: PostDraftPhoto) {
        photos.removeAll { $0.id == photo.id }
    }

    // MARK: Sending

    func publish(onPublished: @escaping @MainActor (CommunityPost) -> Void) {
        guard canPublish else { return }
        errorText = nil
        phase = photos.isEmpty || unconfirmed != nil ? .saving : .uploading(1)
        task = Task {
            do {
                let post = try await send()
                // Stays busy while the sheet closes, so a second tap can't publish twice.
                onPublished(post)
            } catch {
                phase = .editing
                if error is NotConfirmedError {
                    errorText = "Conexiunea s-a întrerupt și nu știm dacă postarea a ajuns la noi. Apasă din nou „Publică”: nu va apărea de două ori."
                } else if !PostsService.isCancelled(error) {
                    errorText = PostsService.message(error, fallback: "Nu am putut publica postarea. Încearcă din nou.")
                }
            }
        }
    }

    /// Only while the photos are sent: once the post itself is on its way, it can't be stopped.
    func cancelUpload() {
        if case .uploading = phase { task?.cancel() }
    }

    private func send() async throws -> CommunityPost {
        if let unconfirmed { return try await save(unconfirmed) }
        let place = trimmed(mountain)
        let new = PostsService.NewPost(
            id: UUID(), userId: userId, body: trimmed(text),
            images: photos.map { _ in "\(userId.uuidString.lowercased())/\(UUID().uuidString.lowercased()).jpg" },
            mountain: place.isEmpty ? nil : place, activityDate: hasDay ? day : nil)
        PostPhotoCleanup.shared.begin(postId: new.id, userId: userId, paths: new.images)
        do {
            for (index, photo) in photos.enumerated() {
                phase = .uploading(index + 1)
                try await PostsService.upload(photo.jpeg, path: new.images[index])
                try Task.checkCancellation()
            }
            phase = .saving
            try await PostsService.checkPostLimit()
        } catch {
            PostPhotoCleanup.shared.abandon(postId: new.id)
            throw error
        }
        return try await save(new)
    }

    private func save(_ new: PostsService.NewPost) async throws -> CommunityPost {
        do {
            let post = try await PostsService.create(new)
            unconfirmed = nil
            PostPhotoCleanup.shared.published(postId: new.id)
            return post
        } catch let error as PostgrestError where error.code != nil && error.code != "23505" {
            // The database refused the post (forbidden words, suspended account).
            unconfirmed = nil
            PostPhotoCleanup.shared.abandon(postId: new.id)
            throw error
        } catch {
            // No answer, an answer of the gateway (no code: the post may have been saved), or
            // the post is already there from the first try (23505).
            unconfirmed = new
            if let found = try? await PostsService.row(id: new.id) {
                unconfirmed = nil
                PostPhotoCleanup.shared.published(postId: new.id)
                return found
            }
            throw NotConfirmedError()
        }
    }

    /// The form was closed without knowing if the post is public: keep the photos only if it is.
    func discard() {
        cancelUpload()
        if let new = unconfirmed { PostPhotoCleanup.shared.abandon(postId: new.id, delay: PostPhotoCleanup.safeDelay) }
    }
}

// MARK: - Screen

/// "Postare nouă". Present it in a sheet.
struct PostEditorView: View {
    let onPublished: (CommunityPost) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var composer: PostComposer
    @State private var picked: [PhotosPickerItem] = []
    @State private var showDiscard = false
    @State private var showAuth = false
    @FocusState private var isWriting: Bool

    init(userId: UUID, onPublished: @escaping (CommunityPost) -> Void) {
        _composer = State(initialValue: PostComposer(userId: userId))
        self.onPublished = onPublished
    }

    /// A post that may already be public can only be sent again as it is.
    private var isLocked: Bool { composer.isBusy || composer.unconfirmed != nil }

    var body: some View {
        NavigationStack {
            Form {
                textSection
                photosSection
                detailsSection
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(isLocked)
            .safeAreaInset(edge: .bottom, spacing: 0) { statusBar }
            .navigationTitle("Postare nouă")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Anulează") {
                        if composer.isEmpty { dismiss() } else { showDiscard = true }
                    }
                    .disabled(composer.isBusy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if composer.isBusy {
                        ProgressView().accessibilityLabel("Se publică…")
                    } else {
                        Button("Publică", action: publish)
                            .fontWeight(.semibold)
                            .disabled(!composer.canPublish)
                    }
                }
            }
            .interactiveDismissDisabled(composer.isBusy || !composer.isEmpty)
            .confirmationDialog("Renunți la postare?", isPresented: $showDiscard, titleVisibility: .visible) {
                Button("Renunță", role: .destructive) {
                    composer.discard()
                    dismiss()
                }
                Button("Continui să scriu", role: .cancel) {}
            } message: {
                Text(composer.unconfirmed == nil
                     ? "Textul și pozele alese se pierd."
                     : "E posibil ca postarea să fie deja publicată. Verifică lista când ai semnal.")
            }
        }
        .onChange(of: composer.text) { _, text in
            let cut = PostFormat.limited(text, to: PostComposer.maxText)
            if cut != text { composer.text = cut }
        }
        .onChange(of: composer.mountain) { _, mountain in
            let cut = PostFormat.limited(mountain, to: PostComposer.maxMountain)
            if cut != mountain { composer.mountain = cut }
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await composer.add(items) }
        }
        .onChange(of: appState.userId) { _, userId in
            guard let userId else { return } // signed out: the text stays, publishing asks to sign in
            showAuth = false
            if userId != composer.userId {
                composer.discard()
                dismiss()
            }
        }
        // The app's own sign-in sheet can't open on top of this one.
        .sheet(isPresented: $showAuth) { AuthView().authNoticeBanner() }
    }

    // MARK: Sections

    private var textSection: some View {
        Section {
            TextField("Ce ai făcut? Ce planuri ai?", text: $composer.text, axis: .vertical)
                .lineLimit(5...14)
                .focused($isWriting)
                .accessibilityLabel("Textul postării")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if composer.text.utf16.count > PostComposer.maxText - 200 {
                    Text("\(composer.text.utf16.count) din \(PostComposer.maxText) de caractere")
                }
                Link("Regulile comunității", destination: ProfileWebLink.rules.url)
                    .font(.footnote)
                    .opensWebLinksInApp()
            }
        }
    }

    private var photosSection: some View {
        Section {
            if !composer.photos.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(composer.photos) { photo in thumbnail(photo) }
                    }
                    .padding(.vertical, 4)
                }
            }
            PhotosPicker(selection: $picked, maxSelectionCount: max(1, composer.freePlaces),
                         selectionBehavior: .ordered, matching: .images) {
                HStack {
                    Label("Adaugă poze (\(composer.photos.count)/\(PostComposer.maxPhotos))", systemImage: "photo.on.rectangle.angled")
                    Spacer()
                    if composer.isPreparing { ProgressView() }
                }
            }
            .disabled(composer.freePlaces == 0 || composer.isPreparing)
        } header: {
            Text("Poze")
        } footer: {
            Text("Cel mult \(PostComposer.maxPhotos) poze. Locul salvat de cameră în poză nu se trimite.")
        }
    }

    private func thumbnail(_ photo: PostDraftPhoto) -> some View {
        Color.clear
            .frame(width: 88, height: 88)
            .overlay { Image(uiImage: photo.preview).resizable().scaledToFill() }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
            .overlay(alignment: .topTrailing) {
                Button {
                    composer.remove(photo)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.6))
                        .frame(width: 36, height: 36, alignment: .topTrailing)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Elimină poza")
            }
    }

    private var detailsSection: some View {
        Section {
            TextField("Munte (ex. Bucegi)", text: $composer.mountain)
                .accessibilityLabel("Munte")
            Toggle("Data turei", isOn: $composer.hasDay)
            if composer.hasDay {
                DatePicker("Ziua turei", selection: $composer.day, in: ...Date(), displayedComponents: .date)
                    .environment(\.locale, Locale(identifier: "ro_RO"))
            }
        } header: {
            Text("Detalii (opțional)")
        } footer: {
            Text("Postarea apare cu data și ora la care o publici.")
        }
    }

    @ViewBuilder
    private var statusBar: some View {
        switch composer.phase {
        case .editing:
            if let error = composer.errorText {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Brand.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(.bar)
            }
        case .uploading(let number):
            HStack(spacing: 16) {
                ProgressView(value: Double(number - 1), total: Double(composer.photos.count)) {
                    Text("Se trimite poza \(number) din \(composer.photos.count)…").font(.subheadline)
                }
                Button("Oprește") { composer.cancelUpload() }
            }
            .padding(16)
            .background(.bar)
        case .saving:
            HStack(spacing: 10) {
                ProgressView()
                Text("Se publică…").font(.subheadline)
            }
            .frame(maxWidth: .infinity)
            .padding(16)
            .background(.bar)
        }
    }

    private func publish() {
        isWriting = false
        guard appState.userId != nil else {
            showAuth = true
            return
        }
        composer.publish { post in
            onPublished(post)
            dismiss()
        }
    }
}
