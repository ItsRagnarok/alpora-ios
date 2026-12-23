import SwiftUI
import Observation

/// State of one admin list: the first page, "more" pages, changes after an action.
@MainActor
@Observable
final class AdminList<Item: Identifiable> {
    typealias Fetch = @MainActor (_ offset: Int, _ limit: Int) async throws -> [Item]

    private(set) var items: [Item] = []
    /// False until the first page has arrived.
    private(set) var isLoaded = false
    private(set) var loadedAt = Date()
    private(set) var hasMore = false
    private(set) var isLoadingMore = false
    private(set) var errorText: String?

    /// Nil: everything comes in one request.
    @ObservationIgnored private let pageSize: Int?
    @ObservationIgnored private var key: String?
    @ObservationIgnored private var fetch: Fetch?
    @ObservationIgnored private var offset = 0
    /// Grows with every reload, so that an older answer is ignored.
    @ObservationIgnored private var generation = 0

    init(pageSize: Int? = 50) {
        self.pageSize = pageSize
    }

    /// Call from `.task`. `key` names the search or filter: with the same key, a list that
    /// is already loaded stays as it is (coming back from a detail screen).
    func show(_ key: String = "", fetch: @escaping Fetch) async {
        if self.key == key && isLoaded { return }
        if self.key != key {
            items = []
            isLoaded = false
            hasMore = false
            errorText = nil
        }
        self.key = key
        self.fetch = fetch
        await reload()
    }

    func reload() async {
        guard let fetch else { return }
        generation += 1
        let current = generation
        do {
            let page = try await fetch(0, pageSize ?? 0)
            // Leaving the screen midway must not store a half-loaded page.
            try Task.checkCancellation()
            guard current == generation else { return }
            items = page
            offset = page.count
            hasMore = page.count == pageSize
            loadedAt = Date()
            errorText = nil
            isLoaded = true
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            errorText = AdminService.message(error, fallback: "Nu am putut încărca lista. Încearcă din nou.")
        }
    }

    /// The "Reîncearcă" button.
    func retry() async {
        errorText = nil
        await reload()
    }

    func loadMore() async {
        guard let fetch, let pageSize, hasMore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let current = generation
        do {
            let page = try await fetch(offset, pageSize)
            guard current == generation else { return }
            // New rows push the old ones down: some may come a second time.
            let known = Set(items.map(\.id))
            items += page.filter { !known.contains($0.id) }
            offset += page.count
            hasMore = page.count == pageSize
            errorText = nil
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            errorText = AdminService.message(error, fallback: "Nu am putut încărca restul listei. Încearcă din nou.")
        }
    }

    func replace(_ item: Item) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
    }

    /// The row was deleted, or no longer belongs to this list.
    func remove(_ id: Item.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        offset = max(0, offset - 1)
    }
}

/// Inset grouped list with the states shared by every admin screen.
struct AdminListView<Item: Identifiable, Row: View>: View {
    let list: AdminList<Item>
    /// Each item in its own section (rows made of several parts).
    var cards = false
    let emptyImage: String
    let emptyTitle: String
    let emptyMessage: String
    /// Text above the list.
    var note: String?
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        List {
            if list.isLoaded, let error = list.errorText {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(Brand.danger)
                }
            }
            if let note, !list.items.isEmpty {
                Section {
                    Text(note).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if cards {
                ForEach(list.items) { item in
                    Section { row(item) }
                }
            } else if !list.items.isEmpty {
                Section {
                    ForEach(list.items) { item in row(item) }
                }
            }
            if list.hasMore {
                Section {
                    Button {
                        Task { await list.loadMore() }
                    } label: {
                        HStack(spacing: 8) {
                            if list.isLoadingMore { ProgressView() }
                            Text(list.isLoadingMore ? "Se încarcă…" : "Arată mai multe")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(list.isLoadingMore)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .overlay { stateView }
        .refreshable { await list.reload() }
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var stateView: some View {
        if !list.isLoaded {
            if let error = list.errorText {
                CommunityMessageView(
                    systemImage: "wifi.exclamationmark",
                    title: "Nu am putut încărca",
                    message: error,
                    actionTitle: "Reîncearcă",
                    action: { Task { await list.retry() } }
                )
            } else {
                CommunityLoadingView()
            }
        } else if list.items.isEmpty && !list.hasMore {
            CommunityMessageView(systemImage: emptyImage, title: emptyTitle, message: emptyMessage)
                .allowsHitTesting(false)
        }
    }
}

private struct AdminErrorAlert: ViewModifier {
    @Binding var text: String?

    func body(content: Content) -> some View {
        // On its own view: only one alert or dialog per view is reliable.
        content.background {
            Color.clear
                .alert("Nu s-a putut", isPresented: Binding(get: { text != nil }, set: { if !$0 { text = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(text ?? "")
                }
        }
    }
}

extension View {
    /// Shows why an admin action failed.
    func adminError(_ text: Binding<String?>) -> some View { modifier(AdminErrorAlert(text: text)) }
}
