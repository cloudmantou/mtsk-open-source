import Foundation

/// Online bookshelf access for a short-lived LAN session. Source credentials, URLs and rule context stay on the phone.
@MainActor
final class LANOnlineReading {
    struct Summary: Sendable {
        let bookID: String
        let title: String
        let author: String
        let chapterTitle: String
        let chapterIndex: Int
        let progression: Double
        let groupID: String?
        let totalChapters: Int
        let latestChapterTitle: String
        /// 内容类型（text/comic/audio/video）：与书架行同一判定链路，
        /// 网页端据此选择文字或漫画阅读模式，非文字/漫画类型不进共享书架。
        let media: String
        let updatedAt: Date
    }

    struct Opened {
        let summary: Summary
        let chapters: [ChapterItem]
        let progress: ReadingProgressEntry
        let revision: String
        let catalogChapterListURL: String?

        init(
            summary: Summary,
            chapters: [ChapterItem],
            progress: ReadingProgressEntry,
            revision: String,
            catalogChapterListURL: String? = nil
        ) {
            self.summary = summary
            self.chapters = chapters
            self.progress = progress
            self.revision = revision
            self.catalogChapterListURL = catalogChapterListURL
        }
    }

    /// 网页保存进度成功后返回的实际落库版本与时间，用于响应体，不再凭空构造成功版本。
    struct SavedProgress: Sendable {
        let revision: String
        let updatedAt: Date
    }

    /// OPDS 仅导出手机已离线缓存章节所生成的临时 EPUB 文件信息。
    struct ExportedEPUB: Sendable {
        let url: URL
        let byteCount: Int64
        let chapterCount: Int
    }

    struct SourceSwitchCandidatesResult: Sendable {
        let currentSourceName: String
        let candidates: [AlternativeSource]
        let blockedCount: Int
    }

    struct SourceSwitchCommitOutcome: Sendable {
        let newSummary: Summary
        let newOpened: Opened
        let mappedIndex: Int
        let targetSourceName: String
        let mappingMethod: String
        let isFallbackToFirstChapter: Bool
        let prefetchedContent: LANReadingContent?
    }

    struct SourceSwitchConflictError: Error, Sendable {
        let targetBookID: String
        let targetSourceName: String
        let existingChapterTitle: String?
    }

    private let cache: SQLiteCacheRepository
    private let progress: SQLiteProgressRepository
    private let sourceRepository: SourceRepositoryProtocol
    private let coverStore: CoverStore
    private let fetchList: FetchChapterListUseCase?
    private let fetchContent: FetchChapterContentUseCase?
    private let switchSource: (any SwitchBookSourceUseCaseProtocol)?
    private let commitSourceSwitch: (any CommitPreparedSourceSwitchUseCaseProtocol)?
    private let filters = ContentProcessor()
    private let cleaner = ContentCleaner()

    init(
        cache: SQLiteCacheRepository,
        progress: SQLiteProgressRepository,
        sourceRepository: SourceRepositoryProtocol,
        coverStore: CoverStore,
        fetchList: FetchChapterListUseCase? = nil,
        fetchContent: FetchChapterContentUseCase? = nil,
        switchSource: (any SwitchBookSourceUseCaseProtocol)? = nil,
        commitSourceSwitch: (any CommitPreparedSourceSwitchUseCaseProtocol)? = nil
    ) {
        self.cache = cache
        self.progress = progress
        self.sourceRepository = sourceRepository
        self.coverStore = coverStore
        self.fetchList = fetchList
        self.fetchContent = fetchContent
        self.switchSource = switchSource
        self.commitSourceSwitch = commitSourceSwitch
    }

    func summaries() async -> [Summary] {
        guard let entries = try? await progress.fetchBookshelfProgress(limit: 10_000) else { return [] }
        let sourceAliases = Set(entries
            .map { ReadingDataHealth.sourceID(from: $0.entry.bookID) }
            .filter { !$0.isEmpty })
        let sourceDefaults = sourceAliases.isEmpty
            ? [:]
            : (try? await sourceRepository.fetchSourceTypes(aliases: sourceAliases)) ?? [:]
        var result: [Summary] = []
        for snapshot in entries {
            let entry = snapshot.entry
            let index = max(entry.locator?.chapterIndex ?? 0, 0)
            let phase = entry.locator?.progressPercent ?? entry.offset
            let stored = snapshot.hasJoinedCatalogSummary
                ? snapshot.catalogSummary
                : (try? await cache.fetchBookshelfCatalogSummary(bookID: entry.bookID))
            let total = max(snapshot.totalChapterNum, stored?.chapterCount ?? 0)
            let whole = total > 0 ? (Double(min(index, total - 1)) + min(max(phase, 0), 1)) / Double(total) : phase
            let sourceID = ReadingDataHealth.sourceID(from: entry.bookID)
            guard !entry.bookTitle.isEmpty, !sourceID.isEmpty else { continue }
            // 与书架行同一判定链路（手动 > 已确认 > 脚本声明 > 书源默认），
            // 避免在线漫画/听书被当成文字书放进共享书架。
            let resolved = BookRuntimeKindStore.shared.resolvedSourceType(
                sourceID: sourceID,
                bookID: entry.bookID,
                urls: [ReadingDataHealth.detailURL(from: entry.bookID), stored?.cacheChapterListURL],
                fallbackSourceType: sourceDefaults[sourceID]
            )
            let media: String
            switch ReaderDestinationKind(sourceType: resolved) {
            case .comic: media = "comic"
            case .audio: media = "audio"
            case .video: media = "video"
            case .text: media = "text"
            }
            result.append(Summary(bookID: entry.bookID, title: entry.bookTitle, author: entry.author,
                           chapterTitle: entry.chapterTitle, chapterIndex: index,
                           progression: whole.isFinite ? min(max(whole, 0), 1) : 0, groupID: snapshot.groupID,
                           totalChapters: total, latestChapterTitle: stored?.latestChapterTitle ?? "", media: media,
                           updatedAt: entry.updatedAt))
        }
        return result
    }

    nonisolated static func revision(_ entry: ReadingProgressEntry) -> String {
        LANReadingContent.digest("\(entry.bookID)|\(entry.updatedAt.timeIntervalSince1970)|\(entry.chapterURL)|\(entry.offset)|\(entry.locator?.textOffset ?? -1)")
    }

    private func cachedCatalog(for summary: Summary) async throws -> ChapterListCacheEntry {
        let sourceID = ReadingDataHealth.sourceID(from: summary.bookID)
        if let stored = try? await cache.fetchBookshelfCatalogSummary(bookID: summary.bookID),
           let list = try? await cache.fetchChapterList(sourceID: sourceID, chapterListURL: stored.cacheChapterListURL),
           !list.chapters.isEmpty { return list }
        if let detail = ReadingDataHealth.detailURL(from: summary.bookID),
           let list = try? await cache.fetchChapterList(sourceID: sourceID, chapterListURL: detail),
           !list.chapters.isEmpty { return list }
        if let entry = try? await progress.fetch(bookID: summary.bookID),
           !entry.chapterURL.isEmpty,
           let list = try? await cache.fetchChapterListContaining(sourceID: sourceID, chapterURL: entry.chapterURL),
           !list.chapters.isEmpty { return list }
        throw LANReadingError.uncached
    }

    nonisolated static func visibleChapters(from raw: [ChapterItem]) -> [ChapterItem] {
        ReaderCatalogOrder.normalize(raw).filter { !$0.isVolume && !$0.url.isEmpty && !$0.title.isEmpty }
    }

    nonisolated static func resolveChapterIndex(in chapters: [ChapterItem], progress: ReadingProgressEntry) -> Int {
        guard !chapters.isEmpty else { return 0 }
        if let locatorIndex = progress.locator?.chapterIndex,
           chapters.indices.contains(locatorIndex),
           (progress.chapterURL.isEmpty || chapters[locatorIndex].url == progress.chapterURL) {
            return locatorIndex
        }
        if !progress.chapterURL.isEmpty,
           let matchedIndex = chapters.firstIndex(where: { $0.url == progress.chapterURL }) {
            return matchedIndex
        }
        return min(max(progress.locator?.chapterIndex ?? 0, 0), chapters.count - 1)
    }

    private func makeFilteredContent(
        raw: String,
        opened: Opened,
        chapter: ChapterItem,
        maxUTF8Bytes: Int? = 4 * 1024 * 1024
    ) -> LANReadingContent? {
        let snapshot = ReaderContentFilterSnapshot.shared.snapshot
        guard let result = Self.filterNormalizedDisplayText(
            raw: raw,
            summary: opened.summary,
            sourceID: chapter.sourceID,
            cleaner: cleaner,
            filter: snapshot.filter,
            maxUTF8Bytes: maxUTF8Bytes
        ) else {
            return nil
        }
        let identity = "online|\(opened.summary.bookID)|\(chapter.sourceID)|\(chapter.url)|\(snapshot.revision)"
        return LANReadingContent(projection: result, identity: identity, usesSourceCoordinates: false)
    }

    func open(_ summary: Summary, allowNetwork: Bool, forceRefresh: Bool = false) async throws -> Opened {
        guard let entry = try await progress.fetch(bookID: summary.bookID) else { throw LANReadingError.missing }
        let sourceID = ReadingDataHealth.sourceID(from: summary.bookID)
        var chapters: [ChapterItem]
        let catalogChapterListURL: String?
        if forceRefresh, allowNetwork, let fetchList {
            let storedURL = (try? await cache.fetchBookshelfCatalogSummary(bookID: summary.bookID))?.cacheChapterListURL
            let refreshURL = storedURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? storedURL
                : ReadingDataHealth.detailURL(from: summary.bookID)
            if let refreshURL,
               let (freshList, _) = try? await fetchList.execute(sourceID: sourceID, chapterListURL: refreshURL, forceRefresh: true),
               !freshList.isEmpty {
                chapters = freshList
                catalogChapterListURL = refreshURL
            } else {
                let catalog = try await cachedCatalog(for: summary)
                chapters = catalog.chapters
                catalogChapterListURL = catalog.chapterListURL
            }
        } else {
            do {
                let catalog = try await cachedCatalog(for: summary)
                chapters = catalog.chapters
                catalogChapterListURL = catalog.chapterListURL
            } catch LANReadingError.uncached where allowNetwork {
                guard let fetchList, let url = ReadingDataHealth.detailURL(from: summary.bookID) else { throw LANReadingError.uncached }
                let (list, _) = try await fetchList.execute(sourceID: sourceID, chapterListURL: url)
                chapters = list
                catalogChapterListURL = url
            }
        }
        let visible = Self.visibleChapters(from: chapters)
        guard !visible.isEmpty else { throw LANReadingError.unavailable }
        return Opened(
            summary: summary,
            chapters: visible,
            progress: entry,
            revision: Self.revision(entry),
            catalogChapterListURL: catalogChapterListURL
        )
    }

    func content(for opened: Opened, index: Int, allowNetwork: Bool) async throws -> LANReadingContent {
        guard opened.chapters.indices.contains(index) else { throw LANReadingError.invalid }
        let chapter = opened.chapters[index]
        let sourceID = chapter.sourceID
        let fallbacks = Self.candidateFallbackBookURLs(
            bookID: opened.summary.bookID,
            catalogChapterListURL: opened.catalogChapterListURL
        )
        let raw: String
        if let entry = try await Self.fetchCachedChapter(
            using: cache,
            chapter: chapter,
            fallbackBookURLs: fallbacks
        ) {
            guard let extracted = Self.extractCachedDisplayRawText(entry: entry, filters: filters) else {
                throw LANReadingError.unavailable
            }
            raw = extracted
        } else if allowNetwork, let fetchContent {
            let contextBookURL = ReadingDataHealth.detailURL(from: opened.summary.bookID) ?? opened.summary.bookID
            var bookContext: [String: String] = ["bookUrl": contextBookURL]
            chapter.applyChapterURLs(to: &bookContext, fallback: contextBookURL)
            let nextChapterURL = opened.chapters.indices.contains(index + 1) ? opened.chapters[index + 1].url : nil
            let (model, _) = try await fetchContent.execute(
                sourceID: sourceID,
                chapterURL: chapter.url,
                nextChapterURL: nextChapterURL,
                chapterTitle: chapter.title,
                bookContext: bookContext,
                chapterVariables: chapter.ruleVariables,
                cachePolicy: .text,
                prepareDisplayRichText: false
            )
            guard model.nextPageUrl == nil else { throw LANReadingError.unavailable }
            raw = model.readerDisplayableText
        } else {
            throw LANReadingError.uncached
        }
        guard let filtered = makeFilteredContent(raw: raw, opened: opened, chapter: chapter) else {
            throw LANReadingError.unavailable
        }
        return filtered
    }

    nonisolated private static func candidateFallbackBookURLs(
        bookID: String,
        catalogChapterListURL: String?
    ) -> [String] {
        var candidates: [String] = []
        var seen = Set<String>()
        for raw in [ReadingDataHealth.detailURL(from: bookID), catalogChapterListURL, bookID] {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  seen.insert(trimmed).inserted else {
                continue
            }
            candidates.append(trimmed)
        }
        return candidates
    }

    nonisolated private static func fetchCachedChapter(
        using cache: SQLiteCacheRepository,
        chapter: ChapterItem,
        fallbackBookURLs: [String]
    ) async throws -> ChapterCacheEntry? {
        let sourceID = chapter.sourceID
        if let explicitOwner = chapter.contentCacheBookURL(fallback: nil),
           chapter.bookUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            if let hit = try await cache.fetch(sourceID: sourceID, chapterURL: chapter.url, bookURL: explicitOwner) {
                return hit
            }
            for fallback in fallbackBookURLs where fallback != explicitOwner {
                if let hit = try await cache.fetch(sourceID: sourceID, chapterURL: chapter.url, bookURL: fallback) {
                    return hit
                }
            }
            return nil
        }
        var tried = Set<String>()
        for fallback in fallbackBookURLs {
            guard let owner = chapter.contentCacheBookURL(fallback: fallback),
                  tried.insert(owner).inserted else { continue }
            if let hit = try await cache.fetch(sourceID: sourceID, chapterURL: chapter.url, bookURL: owner) {
                return hit
            }
        }
        return try await cache.fetch(sourceID: sourceID, chapterURL: chapter.url, bookURL: nil)
    }

    nonisolated private static func extractCachedDisplayRawText(
        entry: ChapterCacheEntry,
        filters: ContentProcessor
    ) -> String? {
        guard !entry.cleanContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let restored = filters.restoredSourceParagraphs(raw: entry.rawContent, cached: entry.cleanContent) ?? entry.cleanContent
        let raw = ContentCleaner.displayTextWithoutImageMarkup(restored)
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : raw
    }

    nonisolated private static func filterNormalizedDisplayText(
        raw: String,
        summary: Summary,
        sourceID: String,
        cleaner: ContentCleaner,
        filter: ReaderContentFilter,
        maxUTF8Bytes: Int? = nil
    ) -> ReaderContentFilter.FilteredTextResult? {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // A web/exported chapter is trusted plain text; never pass arbitrary source markup downstream.
        let text = cleaner.normalizeText(raw)
        guard !text.isEmpty else { return nil }
        if let maxUTF8Bytes, text.utf8.count > maxUTF8Bytes { return nil }
        let scope = ReaderFilterBookScope(
            sourceID: sourceID,
            context: [
                "bookName": summary.title,
                "author": summary.author,
                "bookUrl": summary.bookID
            ]
        )
        return filter.forBook(scope).apply(to: text, mappingAnchors: [:])
    }

    func currentRevision(bookID: String) async throws -> String {
        guard let entry = try await progress.fetch(bookID: bookID) else { throw LANReadingError.missing }
        return Self.revision(entry)
    }

    /// 当前通用书架行（供漫画双表版本摘要使用）。
    func currentEntry(bookID: String) async throws -> ReadingProgressEntry? {
        try await progress.fetch(bookID: bookID)
    }

    /// 仅返回手机本地已缓存的在线书封面路径，绝不发起网络下载。
    func cachedCoverPath(bookID: String) async -> String? {
        guard let entry = try? await progress.fetch(bookID: bookID) else { return nil }
        return await cachedCoverPath(for: entry)
    }

    private func cachedCoverPath(for entry: ReadingProgressEntry) async -> String? {
        if let cached = await coverStore.cachedPath(forRemoteURL: entry.coverURL),
           !cached.isEmpty,
           FileManager.default.fileExists(atPath: cached) {
            return cached
        }
        let stored = entry.coverLocalPath
        if !stored.isEmpty, FileManager.default.fileExists(atPath: stored) {
            return stored
        }
        return nil
    }

    /// 在线书封面文件路径：先复用本地缓存查询，都没有时按该书在进度行登记的封面地址下载一次并缓存。
    /// 只针对已注册书籍自己的封面地址发起请求，不接受网页传入的 URL，也不代理任意远程图片。
    /// 下载失败返回 nil，网页端回退字封。
    func coverPath(bookID: String) async -> String? {
        guard let entry = try? await progress.fetch(bookID: bookID) else { return nil }
        if let local = await cachedCoverPath(for: entry) { return local }
        guard !entry.coverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let downloaded = await coverStore.cacheCoverIfNeeded(remoteURLString: entry.coverURL),
              !downloaded.isEmpty else { return nil }
        return downloaded
    }

    /// 仅使用手机已缓存的目录、正文与封面流式打包临时 EPUB；全程只读且绝不联网。
    func exportCachedEPUB(for summary: Summary) async throws -> ExportedEPUB {
        guard let progressEntry = try await progress.fetch(bookID: summary.bookID) else {
            throw LANReadingError.missing
        }
        let catalog = try await cachedCatalog(for: summary)
        let visible = Self.visibleChapters(from: catalog.chapters)
        guard !visible.isEmpty else { throw LANReadingError.uncached }

        let fallbackBookURLs = Self.candidateFallbackBookURLs(
            bookID: summary.bookID,
            catalogChapterListURL: catalog.chapterListURL
        )
        var grouped: [String: [ChapterItem]] = [:]
        for chapter in visible {
            grouped[chapter.sourceID, default: []].append(chapter)
        }
        var cachedIDs = Set<String>()
        for (sourceID, items) in grouped {
            var remaining = items
            for fallback in fallbackBookURLs where !remaining.isEmpty {
                let hits = try await cache.cachedChapterIDs(
                    sourceID: sourceID,
                    chapters: remaining,
                    fallbackBookURL: fallback
                )
                if !hits.isEmpty {
                    cachedIDs.formUnion(hits)
                    remaining.removeAll { hits.contains($0.id) }
                }
            }
            let unscopedCandidates = remaining.filter {
                $0.bookUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
            }
            if !unscopedCandidates.isEmpty {
                let legacyURLs = unscopedCandidates.map { "\(sourceID)::\($0.url)" }
                let legacyHits = try await cache.cachedChapterIDs(sourceID: sourceID, chapterIDs: legacyURLs)
                if !legacyHits.isEmpty {
                    for chapter in unscopedCandidates where legacyHits.contains("\(sourceID)::\(chapter.url)") {
                        cachedIDs.insert(chapter.id)
                    }
                }
            }
        }
        let cachedChapters = visible.filter { cachedIDs.contains($0.id) }
        guard !cachedChapters.isEmpty else { throw LANReadingError.uncached }

        let coverPath = await cachedCoverPath(for: progressEntry)
        let coverData: Data?
        if let coverPath {
            coverData = await Task.detached(priority: .utility) {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: coverPath)),
                      !data.isEmpty,
                      data.count <= 8 * 1024 * 1024 else {
                    return nil
                }
                return data
            }.value
        } else {
            coverData = nil
        }

        let filterSnapshot = ReaderContentFilterSnapshot.shared.snapshot
        let cache = self.cache
        let filters = self.filters
        let cleaner = self.cleaner
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("mtsk-opds-\(UUID().uuidString).epub")
        let writtenCount: Int
        do {
            writtenCount = try await BookExportService.writeStreamingEPUB(
                to: tempURL,
                bookTitle: summary.title,
                author: summary.author,
                chapterCount: cachedChapters.count,
                coverData: coverData
            ) { index in
                try Task.checkCancellation()
                if index > 0, index.isMultiple(of: 16) {
                    await Task.yield()
                }
                let chapter = cachedChapters[index]
                guard let entry = try await Self.fetchCachedChapter(
                    using: cache,
                    chapter: chapter,
                    fallbackBookURLs: fallbackBookURLs
                ),
                let raw = Self.extractCachedDisplayRawText(entry: entry, filters: filters),
                let filtered = Self.filterNormalizedDisplayText(
                    raw: raw,
                    summary: summary,
                    sourceID: chapter.sourceID,
                    cleaner: cleaner,
                    filter: filterSnapshot.filter
                )?.text,
                !filtered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return nil
                }
                return BookExportChapter(title: chapter.title, content: filtered)
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }

        guard writtenCount > 0,
              let attrs = try? FileManager.default.attributesOfItem(atPath: tempURL.path),
              let byteCount = (attrs[.size] as? NSNumber)?.int64Value,
              byteCount > 0 else {
            try? FileManager.default.removeItem(at: tempURL)
            throw LANReadingError.uncached
        }
        return ExportedEPUB(url: tempURL, byteCount: byteCount, chapterCount: writtenCount)
    }

    func save(opened: Opened, index: Int, nativeOffset: Int, chapterProgress: Double, expectedRevision: String) async throws -> SavedProgress {
        guard opened.chapters.indices.contains(index), nativeOffset >= 0 else { throw LANReadingError.invalid }
        let chapter = opened.chapters[index]
        return try await Self.saveProgress(
            using: progress,
            bookID: opened.summary.bookID,
            sourceID: chapter.sourceID,
            chapterURL: chapter.url,
            chapterTitle: chapter.title,
            index: index,
            nativeOffset: nativeOffset,
            chapterProgress: chapterProgress,
            expectedRevision: expectedRevision
        )
    }

    /// 网页保存在线书进度：读取当前记录、比较 expectedRevision 与写入都在同一个 SQLite 事务内完成。
    /// 手机阅读器在网页校验之后保存了新位置时返回 `LANReadingError.conflict`（服务层映射为 409），
    /// 不会覆盖手机进度，也不会凭空构造成功版本。
    @MainActor
    static func saveProgress(
        using progress: SQLiteProgressRepository,
        bookID: String,
        sourceID: String,
        chapterURL: String,
        chapterTitle: String,
        index: Int,
        nativeOffset: Int,
        chapterProgress: Double,
        expectedRevision: String
    ) async throws -> SavedProgress {
        let phase = min(max(chapterProgress, 0), 1)
        let outcome = try await progress.save(
            bookID: bookID,
            ifRevisionMatches: expectedRevision,
            revision: { Self.revision($0) },
            replacingWith: { existing in
                let updatedAt = max(Date(), existing.updatedAt.addingTimeInterval(0.001))
                // Native locators store the phase inside this chapter; the shelf combines it with the chapter index.
                let locator = ReaderLocator(bookID: existing.bookID, sourceID: sourceID, chapterID: chapterURL,
                    chapterURL: chapterURL, chapterTitle: chapterTitle, chapterIndex: index, paragraphIndex: 0,
                    textOffset: nativeOffset, scrollOffset: 0, pageIndex: 0, totalPages: 1, progressPercent: phase,
                    fontSize: 0, lineHeight: 0, screenSize: .zero, readingMode: .verticalScroll, updatedAt: updatedAt)
                return ReadingProgressEntry(bookID: existing.bookID, bookTitle: existing.bookTitle, author: existing.author,
                    coverURL: existing.coverURL, coverLocalPath: existing.coverLocalPath, chapterURL: chapterURL,
                    chapterTitle: chapterTitle, offset: 0, createdAt: existing.createdAt,
                    updatedAt: updatedAt, locator: locator, isInBookshelf: true)
            }
        )
        switch outcome {
        case .saved(let entry):
            LastActualReadingStore.shared.record(bookID: entry.bookID, sourceID: sourceID, mediaKind: "text",
                isLocal: false, lastReadAt: entry.updatedAt)
            BookshelfChangeEvent.post(.progressUpdated(bookID: entry.bookID))
            LANExternalProgressSyncEvent.post(
                LANExternalProgressSyncEvent(
                    bookID: entry.bookID,
                    isLocal: false,
                    chapterIndex: index,
                    chapterTitle: chapterTitle,
                    textOffset: nativeOffset
                )
            )
            return SavedProgress(revision: Self.revision(entry), updatedAt: entry.updatedAt)
        case .conflict:
            throw LANReadingError.conflict
        case .missing:
            throw LANReadingError.missing
        }
    }

    /// 局域网端搜索在线书可用换源候选（复用 SwitchBookSourceUseCase，不暴露书源规则或凭据）。
    /// 增加软截止预算（默认 25s / 强制重搜 35s），防止个别问题书源拖慢全源搜索导致电纸书端长时间无响应或超时。
    func sourceSwitchCandidates(
        for summary: Summary,
        forceRefresh: Bool,
        softBudgetSeconds: TimeInterval? = nil
    ) async throws -> SourceSwitchCandidatesResult {
        guard let switchSource else { throw LANReadingError.unavailable }
        let currentSourceID = ReadingDataHealth.sourceID(from: summary.bookID)
        guard !currentSourceID.isEmpty else { throw LANReadingError.unavailable }

        let resolvedSourceName = (try? await sourceRepository.resolveBookSource(alias: currentSourceID))?
            .source.sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displaySourceName = (resolvedSourceName?.isEmpty == false ? resolvedSourceName : nil) ?? currentSourceID

        let blockedCounter = LANLockedValue(0)
        let streamedCandidates = LANLockedValue<[AlternativeSource]>([])
        let budget = max(1, softBudgetSeconds ?? (forceRefresh ? 35 : 25))
        let author = summary.author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : summary.author
        let title = summary.title

        let matched: [AlternativeSource]
        do {
            matched = try await withSearchSourceTimeout(seconds: budget) {
                try await switchSource.matchCandidates(
                    title: title,
                    author: author,
                    currentSourceID: currentSourceID,
                    expectedSourceType: "text",
                    forceRefresh: forceRefresh
                ) { progress in
                    let blocked = progress.unmatchedSources.filter(\.isBlocked).count
                    blockedCounter.set(blocked)
                    if !progress.candidates.isEmpty {
                        streamedCandidates.set(progress.candidates)
                    }
                }
            }
        } catch is SearchSourceTimeoutError {
            // 到软截止时直接返回已流式收到的全部候选，避免单个坏源拖垮整次电纸书换源。
            matched = streamedCandidates.get()
        }

        let usable = matched.filter { candidate in
            candidate.sourceID != currentSourceID
                && normalizedSourceType(candidate.sourceType) == "text"
        }
        return SourceSwitchCandidatesResult(
            currentSourceName: displaySourceName,
            candidates: Array(usable.prefix(60)),
            blockedCount: blockedCounter.get()
        )
    }

    /// 局域网端执行换源：先经 SwitchBookSourceUseCase.prepareSwitch 校验目录、章节映射与正文可读性，
    /// 再经 CommitPreparedSourceSwitchUseCase 唯一事务入口原子迁移书架与关联数据。
    func switchSource(
        for summary: Summary,
        opened: Opened?,
        candidate: AlternativeSource,
        currentChapterIndex: Int?,
        overwriteTarget: Bool
    ) async throws -> SourceSwitchCommitOutcome {
        guard let switchSource, let commitSourceSwitch else {
            throw LANReadingError.unavailable
        }
        guard let currentProgress = try await progress.fetch(bookID: summary.bookID) else {
            throw LANReadingError.missing
        }

        let effectiveChapters: [ChapterItem]
        if let opened, !opened.chapters.isEmpty {
            effectiveChapters = opened.chapters
        } else if let cached = try? await cachedCatalog(for: summary) {
            effectiveChapters = Self.visibleChapters(from: cached.chapters)
        } else {
            effectiveChapters = []
        }

        let effectiveIndex: Int?
        let currentChapter: ChapterItem?
        if let requested = currentChapterIndex, effectiveChapters.indices.contains(requested) {
            effectiveIndex = requested
            currentChapter = effectiveChapters[requested]
        } else if !effectiveChapters.isEmpty {
            let resolved = Self.resolveChapterIndex(in: effectiveChapters, progress: currentProgress)
            effectiveIndex = resolved
            currentChapter = effectiveChapters[resolved]
        } else if !currentProgress.chapterURL.isEmpty {
            let sourceID = ReadingDataHealth.sourceID(from: summary.bookID)
            effectiveIndex = currentProgress.locator?.chapterIndex
            currentChapter = ChapterItem(
                sourceID: sourceID,
                title: currentProgress.chapterTitle,
                url: currentProgress.chapterURL,
                index: currentProgress.locator?.chapterIndex ?? 0
            )
        } else {
            effectiveIndex = currentProgress.locator?.chapterIndex
            currentChapter = nil
        }

        let prepared = try await switchSource.prepareSwitch(
            candidate: candidate,
            currentDetail: nil,
            currentChapter: currentChapter,
            currentChapterIndex: effectiveIndex,
            currentOffset: currentProgress.offset,
            precheckContent: true,
            expectedSourceType: "text"
        )

        let request = SourceSwitchCommitRequest(
            previousBookID: summary.bookID,
            previousProgress: currentProgress,
            previousExtra: nil,
            prepared: prepared,
            mode: .replaceBookshelfEntry,
            overwriteTarget: overwriteTarget
        )

        let commitResult: SourceSwitchCommitResult
        do {
            commitResult = try await commitSourceSwitch.execute(request: request)
        } catch SourceSwitchCommitError.targetAlreadyExists(let targetBookID) {
            let existing = try? await progress.fetch(bookID: targetBookID)
            throw SourceSwitchConflictError(
                targetBookID: targetBookID,
                targetSourceName: candidate.sourceName,
                existingChapterTitle: existing?.chapterTitle
            )
        }

        let visibleChapters = Self.visibleChapters(from: prepared.targetChapters)
        guard !visibleChapters.isEmpty else {
            throw LANReadingError.unavailable
        }

        let mappedIndex: Int
        if let exact = visibleChapters.firstIndex(where: { $0.url == prepared.mappedChapter.url }) {
            mappedIndex = exact
        } else {
            mappedIndex = min(max(prepared.mappedChapter.index, 0), visibleChapters.count - 1)
        }

        let total = visibleChapters.count
        let phase = commitResult.targetProgress.locator?.progressPercent ?? commitResult.targetProgress.offset
        let whole = total > 0 ? (Double(mappedIndex) + min(max(phase, 0), 1)) / Double(total) : 0
        let newSummary = Summary(
            bookID: commitResult.targetBookID,
            title: commitResult.targetProgress.bookTitle,
            author: commitResult.targetProgress.author,
            chapterTitle: visibleChapters[mappedIndex].title,
            chapterIndex: mappedIndex,
            progression: whole.isFinite ? min(max(whole, 0), 1) : 0,
            groupID: commitResult.targetExtra?.groupID ?? summary.groupID,
            totalChapters: total,
            latestChapterTitle: visibleChapters.last?.title ?? "",
            media: "text",
            updatedAt: commitResult.targetProgress.updatedAt
        )
        let newOpened = Opened(
            summary: newSummary,
            chapters: visibleChapters,
            progress: commitResult.targetProgress,
            revision: Self.revision(commitResult.targetProgress),
            catalogChapterListURL: prepared.targetChapterListURL
        )

        LastActualReadingStore.shared.record(
            bookID: commitResult.targetBookID,
            sourceID: prepared.targetSourceID,
            mediaKind: "text",
            isLocal: false,
            lastReadAt: commitResult.targetProgress.updatedAt
        )
        if commitResult.didReplaceBookshelfEntry {
            BookshelfChangeEvent.post(.bulkReload)
        }

        var prefetchedContent = try? await self.content(for: newOpened, index: mappedIndex, allowNetwork: false)
        if prefetchedContent == nil, let raw = prepared.prefetchedContent?.readerDisplayableText {
            prefetchedContent = makeFilteredContent(raw: raw, opened: newOpened, chapter: visibleChapters[mappedIndex])
        }

        return SourceSwitchCommitOutcome(
            newSummary: newSummary,
            newOpened: newOpened,
            mappedIndex: mappedIndex,
            targetSourceName: candidate.sourceName,
            mappingMethod: prepared.mappingMethod.rawValue,
            isFallbackToFirstChapter: prepared.isFallbackToFirstChapter,
            prefetchedContent: prefetchedContent
        )
    }
}

private final class LANLockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ initial: Value) {
        self.value = initial
    }

    func set(_ next: Value) {
        lock.lock()
        value = next
        lock.unlock()
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
