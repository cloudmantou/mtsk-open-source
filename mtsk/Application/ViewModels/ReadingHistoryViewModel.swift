//
//  ReadingHistoryViewModel.swift
//  mtsk
//
//  阅读足迹（阅读历史）：统一聚合在线书籍（含已在书架与未入书架试读、网文/漫画/听书/短剧）
//  与本地导入书籍的阅读记录，按最近阅读时间分组展示「读过哪本书」与「看到哪里」。
//

import Combine
import Foundation

enum ReadingHistoryFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case notInBookshelf
    case inBookshelf

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            return String(localized: "全部")
        case .notInBookshelf:
            return String(localized: "未入书架")
        case .inBookshelf:
            return String(localized: "已在书架")
        }
    }
}

enum ReadingHistoryBucket: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case today
    case yesterday
    case lastSevenDays
    case earlier

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .today:
            return String(localized: "今天")
        case .yesterday:
            return String(localized: "昨天")
        case .lastSevenDays:
            return String(localized: "近 7 天")
        case .earlier:
            return String(localized: "更早")
        }
    }

    static func bucket(for date: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> Self {
        if calendar.isDate(date, inSameDayAs: now) {
            return .today
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return .yesterday
        }
        let startOfToday = calendar.startOfDay(for: now)
        if let sevenDaysAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday),
           date >= sevenDaysAgo {
            return .lastSevenDays
        }
        return .earlier
    }
}

struct ReadingHistorySection: Identifiable, Hashable, Sendable {
    let bucket: ReadingHistoryBucket
    let items: [ReadingHistoryItem]

    var id: ReadingHistoryBucket { bucket }
    var title: String { bucket.title }
}

struct ReadingHistoryItem: Identifiable, Hashable, Sendable, Codable {
    enum Origin: Hashable, Sendable, Codable {
        case online(
            bookID: String,
            sourceID: String,
            sourceName: String,
            detailURL: String?,
            chapterURL: String,
            chapterTitle: String,
            locator: ReaderLocator?
        )
        case local(bookID: String, format: LocalBook.Format)
    }

    let id: String
    let title: String
    let author: String
    let coverURL: String?
    let localCoverPath: String?
    let sourceType: String?
    let sourceLabel: String
    let isInBookshelf: Bool
    let isLocal: Bool
    let progressSummary: String
    let lastReadAt: Date
    let origin: Origin

    var canDeleteFootprint: Bool {
        !isLocal && !isInBookshelf
    }

    var canAddToBookshelf: Bool {
        !isLocal && !isInBookshelf
    }

    var onlineBookID: String? {
        if case .online(let bookID, _, _, _, _, _, _) = origin {
            return bookID
        }
        return nil
    }

    var localBookID: String? {
        if case .local(let bookID, _) = origin {
            return bookID
        }
        return nil
    }
}

@MainActor
final class ReadingHistoryViewModel: ObservableObject {
    @Published private(set) var items: [ReadingHistoryItem] = []
    @Published private(set) var isLoading = false
    @Published var filter: ReadingHistoryFilter = .all
    @Published var searchQuery = ""
    @Published var actionMessage: String?

    private let progressRepository: ReadingHistoryRepositoryProtocol
    private let sourceRepository: SourceRepositoryProtocol?
    private let localBookLibrary: LocalBookLibrary?
    private let promoteBookUseCase: PromoteBookToBookshelfUseCase
    private let nowProvider: () -> Date
    private let calendar: Calendar

    init(
        progressRepository: ReadingHistoryRepositoryProtocol,
        sourceRepository: SourceRepositoryProtocol? = nil,
        localBookLibrary: LocalBookLibrary? = nil,
        nowProvider: @escaping () -> Date = Date.init,
        calendar: Calendar = .current
    ) {
        self.progressRepository = progressRepository
        self.sourceRepository = sourceRepository
        self.localBookLibrary = localBookLibrary
        self.promoteBookUseCase = PromoteBookToBookshelfUseCase(progressRepository: progressRepository)
        self.nowProvider = nowProvider
        self.calendar = calendar
    }

    var removableFootprintCount: Int {
        items.filter(\.canDeleteFootprint).count
    }

    var filteredItems: [ReadingHistoryItem] {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            switch filter {
            case .all:
                break
            case .notInBookshelf:
                guard !item.isInBookshelf else { return false }
            case .inBookshelf:
                guard item.isInBookshelf else { return false }
            }
            guard !trimmedQuery.isEmpty else { return true }
            return item.title.lowercased().contains(trimmedQuery)
                || item.author.lowercased().contains(trimmedQuery)
                || item.progressSummary.lowercased().contains(trimmedQuery)
                || item.sourceLabel.lowercased().contains(trimmedQuery)
        }
    }

    var sections: [ReadingHistorySection] {
        let now = nowProvider()
        let grouped = Dictionary(grouping: filteredItems) {
            ReadingHistoryBucket.bucket(for: $0.lastReadAt, relativeTo: now, calendar: calendar)
        }
        return ReadingHistoryBucket.allCases.compactMap { bucket in
            guard let bucketItems = grouped[bucket], !bucketItems.isEmpty else { return nil }
            return ReadingHistorySection(bucket: bucket, items: bucketItems)
        }
    }

    private var loadRevision = 0
    private var loadsInFlight = 0
    private var isApplyingIncrementalRefresh = false
    private var hasLoadedSnapshot = false
    private var lastLoadedLimit = Int.max
    private var pendingFullReload = false
    private var pendingAffectedBookIDs = Set<String>()
    private var pendingLocalRefresh = false
    private var cachedSourceMap: [String: SourceSummary] = [:]
    private var coalescedReloadTask: Task<Void, Never>?
    static let reloadCoalescingNanoseconds: UInt64 = 150_000_000

    /// 按书架事件增量合并刷新（B17 / D05）：
    /// - 单书进度更新、增改与移除按 ID 合并，仅查询受影响书籍，不触发全量三表重载；
    /// - `.bulkReload` 或无载荷旧通知触发全量重载；
    /// - 本地书 ID 变更仅做内存态本地书重排，零在线 SQLite 查询。
    func requestChange(_ event: BookshelfChangeEvent, limit: Int? = nil) {
        if let limit {
            lastLoadedLimit = limit
        }
        switch event {
        case .bulkReload:
            pendingFullReload = true
            pendingAffectedBookIDs.removeAll()
            pendingLocalRefresh = false
        case .progressUpdated(let rawID), .bookUpserted(let rawID), .bookRemoved(let rawID):
            let bookID = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bookID.isEmpty else {
                pendingFullReload = true
                pendingAffectedBookIDs.removeAll()
                pendingLocalRefresh = false
                break
            }
            if !pendingFullReload {
                if isKnownLocalBookID(bookID) {
                    pendingLocalRefresh = true
                } else {
                    pendingAffectedBookIDs.insert(bookID)
                }
            }
        }
        scheduleCoalescedRefreshIfNeeded()
    }

    /// 合并短时间内的书架变更广播（旧入口兼容，等价于 `.bulkReload`）。
    func requestReload(limit: Int = .max) {
        requestChange(.bulkReload, limit: limit)
    }

    private var hasPendingRefresh: Bool {
        pendingFullReload || pendingLocalRefresh || !pendingAffectedBookIDs.isEmpty
    }

    private func scheduleCoalescedRefreshIfNeeded() {
        // 全量加载或增量补丁进行中时先暂存事件，待当前操作收尾后立即排空补刷，不丢失期间变更也不乱序覆盖。
        guard loadsInFlight == 0, !isApplyingIncrementalRefresh else { return }
        coalescedReloadTask?.cancel()
        coalescedReloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.reloadCoalescingNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.coalescedReloadTask = nil
            await self.drainPendingRefresh()
        }
    }

    private func drainPendingRefresh() async {
        guard loadsInFlight == 0, !isApplyingIncrementalRefresh else { return }
        if pendingFullReload || !hasLoadedSnapshot || lastLoadedLimit < .max {
            guard hasPendingRefresh else { return }
            pendingFullReload = false
            pendingAffectedBookIDs.removeAll()
            pendingLocalRefresh = false
            await load(limit: lastLoadedLimit)
            return
        }

        let affectedIDs = pendingAffectedBookIDs
        let shouldRefreshLocal = pendingLocalRefresh
        pendingAffectedBookIDs.removeAll()
        pendingLocalRefresh = false

        if !affectedIDs.isEmpty {
            await applyIncrementalOnlineRefresh(bookIDs: affectedIDs, alsoRefreshLocal: shouldRefreshLocal)
        } else if shouldRefreshLocal {
            refreshLocalBooks()
        }
    }

    func load(limit: Int = .max) async {
        coalescedReloadTask?.cancel()
        coalescedReloadTask = nil
        pendingFullReload = false
        pendingAffectedBookIDs.removeAll()
        pendingLocalRefresh = false
        lastLoadedLimit = limit
        loadRevision += 1
        let revision = loadRevision
        loadsInFlight += 1
        isLoading = true
        defer {
            loadsInFlight = max(0, loadsInFlight - 1)
            if revision == loadRevision { isLoading = false }
            if loadsInFlight == 0, !isApplyingIncrementalRefresh, hasPendingRefresh {
                scheduleCoalescedRefreshIfNeeded()
            }
        }

        do {
            async let snapshotsTask = progressRepository.fetchAllProgress(limit: limit)
            async let sourcesTask: [SourceSummary] = {
                guard let sourceRepository else { return [] }
                return (try? await sourceRepository.fetchSummaries()) ?? []
            }()

            let snapshots = try await snapshotsTask
            let sources = await sourcesTask
            let customCoverPaths = await Self.resolveCustomCoverPaths(for: snapshots)
            guard revision == loadRevision else { return }

            let sourceMap = Dictionary(sources.map { ($0.alias, $0) }, uniquingKeysWith: { first, _ in first })
            cachedSourceMap = sourceMap

            var combined: [ReadingHistoryItem] = snapshots.compactMap { snapshot in
                makeOnlineItem(snapshot: snapshot, sourceMap: sourceMap, customCoverPaths: customCoverPaths)
            }

            if let localBooks = localBookLibrary?.books {
                for book in localBooks where book.lastReadAt != nil {
                    combined.append(makeLocalItem(book: book))
                }
            }

            Self.sortHistoryItems(&combined)
            items = combined
            hasLoadedSnapshot = true
        } catch {
            guard revision == loadRevision, !Task.isCancelled else { return }
            actionMessage = String(localized: "加载阅读足迹失败：\(error.localizedDescription)")
        }
    }

    /// 仅刷新本地书条目（从本地阅读器返回或收到本地书进度广播时调用，零在线 SQLite 查询，B17 / D05）。
    func refreshLocalBooks() {
        guard hasLoadedSnapshot else {
            if loadsInFlight > 0 {
                pendingLocalRefresh = true
            } else {
                requestReload(limit: lastLoadedLimit)
            }
            return
        }
        var updated = items.filter { !$0.isLocal }
        if let localBooks = localBookLibrary?.books {
            for book in localBooks where book.lastReadAt != nil {
                updated.append(makeLocalItem(book: book))
            }
        }
        Self.sortHistoryItems(&updated)
        items = updated
    }

    /// 增量刷新指定在线书籍 ID 集合；查到的更新/插入，未查到的移除，查询失败保留旧行（B17 / D05）。
    func refreshOnlineBooks(bookIDs: Set<String>) async {
        let normalized = Set(bookIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        guard !normalized.isEmpty else { return }
        guard hasLoadedSnapshot, loadsInFlight == 0, !isApplyingIncrementalRefresh, lastLoadedLimit == .max else {
            for id in normalized {
                requestChange(.progressUpdated(bookID: id))
            }
            return
        }
        pendingAffectedBookIDs.subtract(normalized)
        if !hasPendingRefresh {
            coalescedReloadTask?.cancel()
            coalescedReloadTask = nil
        }
        await applyIncrementalOnlineRefresh(bookIDs: normalized, alsoRefreshLocal: false)
    }

    private func applyIncrementalOnlineRefresh(bookIDs: Set<String>, alsoRefreshLocal: Bool) async {
        guard !bookIDs.isEmpty else { return }
        let capturedRevision = loadRevision
        isApplyingIncrementalRefresh = true
        defer {
            isApplyingIncrementalRefresh = false
            if loadsInFlight == 0, hasPendingRefresh {
                scheduleCoalescedRefreshIfNeeded()
            }
        }
        do {
            async let snapshotsTask = progressRepository.fetchProgress(bookIDs: Array(bookIDs))
            async let sourcesTask: [SourceSummary]? = {
                guard let sourceRepository else { return nil }
                return try? await sourceRepository.fetchSummaries()
            }()
            let snapshots = try await snapshotsTask
            let freshSources = await sourcesTask
            let customCoverPaths = await Self.resolveCustomCoverPaths(for: snapshots)
            guard capturedRevision == loadRevision, !Task.isCancelled else { return }

            if let freshSources {
                cachedSourceMap = Dictionary(freshSources.map { ($0.alias, $0) }, uniquingKeysWith: { first, _ in first })
            }
            let snapshotsByID = Dictionary(snapshots.map { ($0.entry.bookID, $0) }, uniquingKeysWith: { _, latest in latest })

            var updated: [ReadingHistoryItem] = items.filter { item in
                if alsoRefreshLocal && item.isLocal { return false }
                if let onlineID = item.onlineBookID, bookIDs.contains(onlineID) { return false }
                return true
            }
            for bookID in bookIDs {
                if let snapshot = snapshotsByID[bookID],
                   let built = makeOnlineItem(
                       snapshot: snapshot,
                       sourceMap: cachedSourceMap,
                       customCoverPaths: customCoverPaths
                   ) {
                    updated.append(built)
                }
            }
            if alsoRefreshLocal, let localBooks = localBookLibrary?.books {
                for book in localBooks where book.lastReadAt != nil {
                    updated.append(makeLocalItem(book: book))
                }
            }
            Self.sortHistoryItems(&updated)
            items = updated
        } catch {
            // 单书/批量查询失败时保留旧行，绝不误判为删除。
        }
    }

    private func isKnownLocalBookID(_ bookID: String) -> Bool {
        if LocalBook.isValidID(bookID) || LocalBookReadAloudSource.isLocalBookID(bookID) {
            return true
        }
        return localBookLibrary?.books.contains { $0.id == bookID } ?? false
    }

    private static func sortHistoryItems(_ items: inout [ReadingHistoryItem]) {
        items.sort { lhs, rhs in
            if lhs.lastReadAt != rhs.lastReadAt {
                return lhs.lastReadAt > rhs.lastReadAt
            }
            return lhs.title < rhs.title
        }
    }

    /// 离线于主线程校验自定义封面文件存在性，避免大量足迹刷新时阻塞主线程磁盘 stat。
    private static func resolveCustomCoverPaths(
        for snapshots: [BookshelfProgressSnapshot]
    ) async -> [String: String] {
        let uniqueNames = Array(Set(snapshots.compactMap(\.customCover).filter { !$0.isEmpty }))
        guard !uniqueNames.isEmpty else { return [:] }
        return await Task.detached(priority: .userInitiated) {
            var resolved: [String: String] = [:]
            resolved.reserveCapacity(uniqueNames.count)
            let fm = FileManager.default
            for name in uniqueNames {
                if let url = BookCustomCoverFiles.url(for: name),
                   fm.fileExists(atPath: url.path) {
                    resolved[name] = url.path
                }
            }
            return resolved
        }.value
    }

    func addToBookshelf(_ item: ReadingHistoryItem) async {
        guard item.canAddToBookshelf,
              case .online(let bookID, _, _, _, let chapterURL, let chapterTitle, _) = item.origin else {
            return
        }
        do {
            try await promoteBookUseCase.execute(
                bookID: bookID,
                bookTitle: item.title,
                author: item.author,
                coverURL: item.coverURL ?? "",
                coverLocalPath: item.localCoverPath,
                listenChapterURL: chapterURL,
                listenChapterTitle: chapterTitle,
                updatedAt: nowProvider()
            )
            await refreshOnlineBooks(bookIDs: [bookID])
            actionMessage = String(localized: "已将《\(item.title)》加入书架。")
        } catch {
            actionMessage = String(localized: "加入书架失败：\(error.localizedDescription)")
        }
    }

    func removeFootprint(_ item: ReadingHistoryItem) async {
        guard item.canDeleteFootprint, let bookID = item.onlineBookID else {
            return
        }
        do {
            _ = try await progressRepository.removeTrialFootprints(bookIDs: [bookID])
            await refreshOnlineBooks(bookIDs: [bookID])
        } catch {
            actionMessage = String(localized: "删除足迹失败：\(error.localizedDescription)")
        }
    }

    /// 仅清空「未入书架」的阅读足迹，绝对不误删书架里的书与书架阅读进度。
    func clearRemovableFootprints() async {
        let targets = items.filter(\.canDeleteFootprint).compactMap(\.onlineBookID)
        guard !targets.isEmpty else { return }
        do {
            let removed = try await progressRepository.removeTrialFootprints(bookIDs: targets)
            if targets.count <= 200 && hasLoadedSnapshot && lastLoadedLimit == .max {
                await refreshOnlineBooks(bookIDs: Set(targets))
            } else {
                await load(limit: lastLoadedLimit)
            }
            actionMessage = String(localized: "已清空 \(removed) 条未入书架的阅读足迹。")
        } catch {
            actionMessage = String(localized: "删除足迹失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Formatting Helpers

    static func onlineProgressSummary(entry: ReadingProgressEntry, comic: BookshelfProgressSnapshot.ComicPosition?) -> String {
        let detailURL = ReadingDataHealth.detailURL(from: entry.bookID)
        let rawChapterTitle = entry.chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let usableChapterTitle: String? = {
            guard !rawChapterTitle.isEmpty,
                  !rawChapterTitle.lowercased().hasPrefix("http://"),
                  !rawChapterTitle.lowercased().hasPrefix("https://") else {
                return nil
            }
            if ReadingDataHealth.urlsMatch(entry.chapterURL, detailURL)
                || ReadingDataHealth.looksLikeBookRootURL(entry.chapterURL),
               !ReaderCatalogCoordinator.isLikelyReadableChapterTitle(rawChapterTitle) {
                return nil
            }
            return rawChapterTitle
        }()

        if let comic, comic.pageCount > 0 {
            let pageNumber = min(max(comic.pageIndex + 1, 1), comic.pageCount)
            let chapterLabel = usableChapterTitle ?? String(localized: "第 \(max(comic.chapterIndex + 1, 1)) 话")
            return String(localized: "看到：\(chapterLabel) · 第 \(pageNumber)/\(comic.pageCount) 页")
        }

        if let usableChapterTitle {
            let rawPercent: Double? = {
                if let locator = entry.locator,
                   locator.progressPercent > 0,
                   (locator.totalPages > 1 || locator.progressPercent >= 0.01) {
                    return locator.progressPercent
                }
                return (entry.offset > 0 && entry.offset <= 1) ? entry.offset : nil
            }()
            if let rawPercent {
                let pct = Int((min(max(rawPercent, 0), 1) * 100).rounded())
                if pct > 0, pct < 100 {
                    return String(localized: "看到：\(usableChapterTitle) · \(pct)%")
                }
            }
            return String(localized: "看到：\(usableChapterTitle)")
        }

        if let locator = entry.locator, locator.chapterIndex > 0 {
            return String(localized: "看到：第 \(locator.chapterIndex + 1) 章")
        }
        return String(localized: "已打开阅读，点击继续")
    }

    static func localProgressSummary(book: LocalBook) -> String {
        let clampedIndex = min(max(book.chapterIndex, 0), max(book.chapters.count - 1, 0))
        let chapterTitle: String
        if book.chapters.indices.contains(clampedIndex) {
            let raw = book.chapters[clampedIndex].title.trimmingCharacters(in: .whitespacesAndNewlines)
            chapterTitle = raw.isEmpty
                ? (book.format == .pdf ? String(localized: "第 \(clampedIndex + 1) 页") : String(localized: "第 \(clampedIndex + 1) 章"))
                : raw
        } else if book.format == .pdf {
            chapterTitle = String(localized: "第 \(max(book.chapterIndex + 1, 1)) 页")
        } else {
            chapterTitle = String(localized: "第 \(max(book.chapterIndex + 1, 1)) 章")
        }

        let prog = book.storedWholeBookProgress
        let pct = Int((prog * 100).rounded())
        if pct > 0 && pct < 100 {
            return String(localized: "看到：\(chapterTitle) · \(pct)%")
        }
        return String(localized: "看到：\(chapterTitle)")
    }

    static func formattedReadTime(_ date: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        let interval = now.timeIntervalSince(date)
        if interval >= 0 && interval < 60 {
            return String(localized: "刚刚")
        }
        if interval >= 60 && interval < 3600 {
            let minutes = max(1, Int(interval / 60))
            return String(localized: "\(minutes) 分钟前")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        if calendar.isDate(date, inSameDayAs: now) {
            formatter.dateFormat = "HH:mm"
            return String(localized: "今天 \(formatter.string(from: date))")
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            formatter.dateFormat = "HH:mm"
            return String(localized: "昨天 \(formatter.string(from: date))")
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            formatter.dateFormat = "MM-dd HH:mm"
            return formatter.string(from: date)
        }
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    // MARK: - Private Builders

    private func makeOnlineItem(
        snapshot: BookshelfProgressSnapshot,
        sourceMap: [String: SourceSummary],
        customCoverPaths: [String: String]
    ) -> ReadingHistoryItem? {
        let entry = snapshot.entry
        let sourceID = ReadingDataHealth.sourceID(from: entry.bookID)
        let detailURL = ReadingDataHealth.detailURL(from: entry.bookID)
        let storedSource = sourceMap[sourceID]

        let customTitle = snapshot.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTitle = entry.bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = (customTitle?.isEmpty == false ? customTitle : nil)
            ?? (rawTitle.isEmpty ? String(localized: "未命名书籍") : rawTitle)

        let author = entry.author.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayAuthor = author.isEmpty ? String(localized: "未知作者") : author

        let sourceName = storedSource?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSourceName = (sourceName?.isEmpty == false ? sourceName : nil)
            ?? (sourceID.isEmpty ? String(localized: "在线书源") : sourceID)

        let runtimeKind = BookRuntimeKindStore.shared.resolvedSourceType(
            sourceID: sourceID,
            bookID: entry.bookID,
            urls: [detailURL, entry.chapterURL],
            fallbackSourceType: storedSource?.sourceType
        )
        let resolvedSourceType = runtimeKind
        let customCoverPath = snapshot.customCover.flatMap { customCoverPaths[$0] }
        let resolvedLocalCover = customCoverPath
            ?? (entry.coverLocalPath.isEmpty ? nil : entry.coverLocalPath)
        let resolvedCoverURL = entry.coverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil : entry.coverURL
        let lastReadAt = max(entry.updatedAt, snapshot.comic?.updatedAt ?? .distantPast)

        return ReadingHistoryItem(
            id: "online:\(entry.bookID)",
            title: displayTitle,
            author: displayAuthor,
            coverURL: resolvedCoverURL,
            localCoverPath: resolvedLocalCover,
            sourceType: resolvedSourceType,
            sourceLabel: resolvedSourceName,
            isInBookshelf: entry.isInBookshelf,
            isLocal: false,
            progressSummary: Self.onlineProgressSummary(entry: entry, comic: snapshot.comic),
            lastReadAt: lastReadAt,
            origin: .online(
                bookID: entry.bookID,
                sourceID: sourceID,
                sourceName: resolvedSourceName,
                detailURL: detailURL,
                chapterURL: entry.chapterURL,
                chapterTitle: entry.chapterTitle,
                locator: entry.locator
            )
        )
    }

    private func makeLocalItem(book: LocalBook) -> ReadingHistoryItem {
        let displayAuthor = book.author.trimmingCharacters(in: .whitespacesAndNewlines)
        let directory = (localBookLibrary?.rootURL ?? LocalBookFiles.root).appendingPathComponent(book.id, isDirectory: true)
        return ReadingHistoryItem(
            id: "local:\(book.id)",
            title: book.title,
            author: displayAuthor.isEmpty ? String(localized: "本地导入") : displayAuthor,
            coverURL: nil,
            localCoverPath: book.effectiveCoverPath.flatMap {
                try? LocalBookFiles.resource($0, in: directory).path
            },
            sourceType: "text",
            sourceLabel: String(localized: "本地 \(book.format.rawValue.uppercased())"),
            isInBookshelf: true,
            isLocal: true,
            progressSummary: Self.localProgressSummary(book: book),
            lastReadAt: book.lastReadAt ?? book.importedAt,
            origin: .local(bookID: book.id, format: book.format)
        )
    }
}
