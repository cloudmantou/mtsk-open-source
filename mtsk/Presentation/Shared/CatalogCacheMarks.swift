import Combine
import SwiftUI

/// One in-flight integrity scan per catalog request. Completed results are not
/// permanently memoized: reopening the catalog must observe downloads/deletions.
@MainActor
final class ReaderCatalogCacheRefreshCoordinator {
    struct Request: Equatable {
        let bookID: String
        let sourceID: String
        let generation: UUID
        var bookURL: String? = nil
        var offsets: [Int]? = nil
    }

    private var request: Request?
    private var generation: UInt64 = 0
    private var task: Task<Void, Never>?

    func refresh(
        _ request: Request,
        load: @escaping () async -> Set<String>,
        receive: @escaping (Set<String>) -> Void
    ) {
        guard self.request != request || task == nil else { return }
        cancel()
        self.request = request
        let generation = self.generation
        task = Task { [weak self] in
            let cached = await load()
            guard let self, !Task.isCancelled, self.generation == generation else { return }
            self.task = nil
            receive(cached)
        }
    }

    func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
        request = nil
    }

    deinit { task?.cancel() }
}

/// 目录缓存标记控件的窄环境依赖（B29 / D07b）：
/// 具体 SQLite 仓储、通知对象身份校验与来源过滤收回环境装配层，叶子控件只消费查询动作与已过滤变化流。
struct CatalogCacheMarksDependencies: Sendable {
    let loadCachedChapterIDs: @Sendable (
        _ sourceID: String,
        _ chapters: [ChapterItem],
        _ fallbackBookURL: String?
    ) async -> Set<String>
    let changesPublisher: @MainActor @Sendable (_ sourceID: String) -> AnyPublisher<Void, Never>
}

private struct CatalogCacheMarksDependenciesKey: EnvironmentKey {
    static let defaultValue: CatalogCacheMarksDependencies? = nil
}

extension EnvironmentValues {
    var catalogCacheMarksDependencies: CatalogCacheMarksDependencies? {
        get { self[CatalogCacheMarksDependenciesKey.self] }
        set { self[CatalogCacheMarksDependenciesKey.self] = newValue }
    }
}

/// Observes the persisted content of a visible catalog, including catalogs populated in stages.
struct CatalogCacheMarks: ViewModifier {
    let snapshot: ChapterCatalogSnapshot
    let bookID: String
    let sourceID: String
    let bookURL: String?
    var offsets: [Int]? = nil
    @Binding var cachedIDs: Set<String>
    @Environment(\.catalogCacheMarksDependencies) private var dependencies
    @State private var coordinator = ReaderCatalogCacheRefreshCoordinator()
    @State private var isVisible = false

    private var request: ReaderCatalogCacheRefreshCoordinator.Request {
        .init(bookID: bookID, sourceID: sourceID, generation: snapshot.generation, bookURL: bookURL, offsets: offsets)
    }

    func body(content: Content) -> some View {
        let changePublisher = (
            dependencies?.changesPublisher(sourceID)
            ?? Empty<Void, Never>(completeImmediately: false).eraseToAnyPublisher()
        )
        .debounce(for: .milliseconds(200), scheduler: RunLoop.main)

        return content
            .task(id: request) {
                guard !Task.isCancelled else { return }
                isVisible = true
                cachedIDs = []
                refresh()
            }
            .onDisappear {
                isVisible = false
                coordinator.cancel()
            }
            .onReceive(changePublisher) { _ in
                guard isVisible else { return }
                coordinator.cancel()
                refresh()
            }
    }

    private func refresh() {
        guard let dependencies, snapshot.chapterIDsBySource[sourceID] != nil else {
            coordinator.cancel()
            cachedIDs = []
            return
        }
        let chapters = offsets.map { $0.map { snapshot.chapters[$0] } } ?? snapshot.chapters
        let targetSourceID = sourceID
        let targetBookURL = bookURL
        coordinator.refresh(request, load: {
            await dependencies.loadCachedChapterIDs(targetSourceID, chapters, targetBookURL)
        }, receive: { marks in
            if cachedIDs != marks { cachedIDs = marks }
        })
    }
}
