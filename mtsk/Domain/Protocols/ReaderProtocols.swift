//
//  ReaderProtocols.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

protocol SourceRepositoryProtocol: Sendable {
    func upsert(_ storedSource: StoredSource) async throws -> Bool
    /// Commit only if this exact source revision still exists. Group and disable
    /// share one atomic guard; a stale check must never reinsert or overwrite a source.
    func commitSourceCheck(source: StoredSource, group: String?, disable: Bool) async throws -> Bool
    func fetchSummaries() async throws -> [SourceSummary]
    /// 书源总数（仅 `COUNT(*)`，不解码任何规则或摘要 JSON）。
    func fetchSourceCount() async throws -> Int
    /// 搜索调度用的轻量候选（启用的源，顺序同 `fetchEnabled`），不带完整规则。
    func fetchSearchCandidates() async throws -> [SearchSourceCandidate]
    /// 某个候选真正要搜时才取完整规则；规则已解不出来返回 nil。
    func loadSearchSource(_ candidate: SearchSourceCandidate) async throws -> StoredSource?
    /// 仅筛选并解码同主机下已启用的原生香色源，避免登录弹窗触发全库解码。
    func fetchEnabledNativeXBSSources(matchingHost host: String) async throws -> [StoredSource]
    func fetchAll() async throws -> [StoredSource]
    func fetchEnabled() async throws -> [StoredSource]
    func fetchEnabledForExecution() async throws -> [StoredSource]
    func fetchSourceType(alias: String) async throws -> String?
    /// 批量读取多个书源的默认类型，保持与 `fetchSourceType(alias:)` 相同的精确优先顺序。
    func fetchSourceTypes(aliases: Set<String>) async throws -> [String: String]
    func fetchSource(alias: String) async throws -> StoredSource?
    func fetchSource(bookSourceUrl: String) async throws -> StoredSource?
    func resolveExecutionSource(alias: String) async throws -> StoredSource?
    /// Book and chapter URLs belong to the source that produced them.
    func resolveBookSource(alias: String) async throws -> StoredSource?
    /// 禁用书源（对标 Android menu_disable_source）
    /// 将 enable 设为 0，下次 fetchEnabled 不会返回该书源
    func disableSource(_ alias: String) async throws
    /// 仅按主键 id 精确禁用单个书源，避免同 URL 多别名书源被连带修改。
    func disableSourceByID(_ id: String) async throws
    /// Explicit state change; production repositories must update their authoritative flag.
    func setSourceEnabled(_ alias: String, enabled: Bool) async throws
    /// 删除书源（对标 Android menu_delete_source）
    /// 从 sources 表中完全移除该记录
    func deleteSource(_ alias: String) async throws
    /// 仅按主键 id 精确删除单个书源，避免同 URL 多别名书源被连带删除。
    func deleteSourceByID(_ id: String) async throws
    /// 批量删除：生产实现在一个事务里完成，避免逐条提交（每条一次落盘 + 一次全表扫描）。
    func deleteSources(_ aliases: [String]) async throws
    /// 手动排序落库：单事务批量写 `custom_order` 列（按主键 id = alias 精确匹配，
    /// 同名/同网址多源互不连带）。这是该列除导入新行外的唯一写入点；
    /// 覆盖导入与重存保留已有行的值，不走 upsert。
    func updateCustomOrders(_ orders: [(alias: String, order: Int)]) async throws
}

extension SourceRepositoryProtocol {
    func resolveBookSource(alias: String) async throws -> StoredSource? {
        if let source = try await fetchSource(alias: alias) {
            return source
        }
        return try await resolveExecutionSource(alias: alias)
    }

    func fetchSourceType(alias: String) async throws -> String? {
        try await fetchSource(alias: alias)?.normalized.sourceType
    }

    func fetchSourceTypes(aliases: Set<String>) async throws -> [String: String] {
        var result: [String: String] = [:]
        for alias in aliases where !alias.isEmpty {
            if let sourceType = try await fetchSourceType(alias: alias) {
                result[alias] = sourceType
            }
        }
        return result
    }

    func fetchSummaries() async throws -> [SourceSummary] {
        try await fetchAll().map(SourceSummary.init)
    }

    func fetchSourceCount() async throws -> Int {
        try await fetchSummaries().count
    }

    func fetchEnabledNativeXBSSources(matchingHost host: String) async throws -> [StoredSource] {
        try await fetchEnabled()
    }

    func fetchSearchCandidates() async throws -> [SearchSourceCandidate] {
        try await fetchEnabled().map(SearchSourceCandidate.init)
    }

    func loadSearchSource(_ candidate: SearchSourceCandidate) async throws -> StoredSource? {
        if let preloaded = candidate.preloaded { return preloaded }
        return try await fetchSource(alias: candidate.alias)
    }

    func commitSourceCheck(source: StoredSource, group: String?, disable: Bool) async throws -> Bool {
        // A read followed by upsert is not an atomic substitute. Repositories
        // without conditional writes must fail closed.
        throw ReaderError.storageFailure("当前书源仓库不支持检测结果的条件写入")
    }

    func deleteSources(_ aliases: [String]) async throws {
        for alias in aliases { try await deleteSource(alias) }
    }

    func updateCustomOrders(_ orders: [(alias: String, order: Int)]) async throws {
        // 无事务批量写能力的仓库 fail-closed，不逐条半写出撕裂顺序。
        throw ReaderError.storageFailure("当前书源仓库不支持手动排序落库")
    }

    func disableSourceByID(_ id: String) async throws {
        try await disableSource(id)
    }

    func deleteSourceByID(_ id: String) async throws {
        try await deleteSource(id)
    }

    func setSourceEnabled(_ alias: String, enabled: Bool) async throws {
        guard !enabled else {
            throw ReaderError.storageFailure("当前书源仓库不支持重新启用")
        }
        try await disableSource(alias)
    }

    func fetchSource(bookSourceUrl: String) async throws -> StoredSource? {
        let trimmed = bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        return try await fetchAll().first {
            $0.source.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
        }
    }
}

struct ChapterListTimestampKey: Hashable, Sendable {
    let sourceID: String
    let chapterListURL: String
}

protocol CacheRepositoryProtocol: Sendable {
    func fetch(sourceID: String, chapterURL: String) async throws -> ChapterCacheEntry?
    func fetch(sourceID: String, chapterURL: String, bookURL: String?) async throws -> ChapterCacheEntry?
    func cachedChapterIDs(sourceID: String, chapterIDs: [String]) async throws -> Set<String>
    func cachedChapterIDs(sourceID: String, chapters: [ChapterItem], fallbackBookURL: String?) async throws -> Set<String>
    func save(_ entry: ChapterCacheEntry) async throws
    func markChaptersDownloaded(sourceID: String, chapters: [ChapterItem], fallbackBookURL: String?) async throws -> Set<String>
    func remove(sourceID: String, chapterURL: String) async throws
    func remove(sourceID: String, chapterURL: String, bookURL: String?) async throws
    func fetchChapterList(sourceID: String, chapterListURL: String) async throws -> ChapterListCacheEntry?
    func fetchChapterListContaining(sourceID: String, chapterURL: String) async throws -> ChapterListCacheEntry?
    func saveChapterList(_ entry: ChapterListCacheEntry) async throws
    /// PR-16/F1: 条件落库 —— 期望规则载荷仍存在于 sources.raw_json 才允许写目录缓存。
    /// nil = 不设条件(旧行为)。extension 默认路由到无条件实现; 需要条件语义的类型覆写。
    func saveChapterList(_ entry: ChapterListCacheEntry, expectingRawJSON: String?) async throws
    /// 书架目录摘要（见 `BookshelfCatalogSummary`）。默认实现不存摘要，书架每次走完整目录（旧行为）。
    func fetchBookshelfCatalogSummary(bookID: String) async throws -> BookshelfCatalogSummary?
    func saveBookshelfCatalogSummary(_ summary: BookshelfCatalogSummary) async throws
    /// 该目录地址对应缓存行（规范 id 与旧 id 可能各有一行）的抓取时间，秒，1970 起；没有行为空。只读一列，不解码目录。
    func chapterListFetchedAt(sourceID: String, chapterListURL: String) async throws -> [Double]
    /// 批量读取多组目录缓存的抓取时间，减少书架加载时的逐书查询。
    func chapterListFetchedAtBatch(_ keys: [ChapterListTimestampKey]) async throws -> [ChapterListTimestampKey: [Double]]
    /// 该目录地址缓存行里存的目录页 HTML，选行规则与 `fetchChapterList` 相同。只读一列，不解码目录：
    /// 取正文时只要这一列，书山一份目录的 JSON 约 2 MB，SE 上整份解码要一两秒。
    func chapterListTocHtml(sourceID: String, chapterListURL: String) async throws -> String?
}

extension CacheRepositoryProtocol {
    func markChaptersDownloaded(sourceID: String, chapters: [ChapterItem], fallbackBookURL: String?) async throws -> Set<String> {
        try await cachedChapterIDs(sourceID: sourceID, chapters: chapters, fallbackBookURL: fallbackBookURL)
    }

    func cachedChapterIDs(sourceID: String, chapters: [ChapterItem], fallbackBookURL: String?) async throws -> Set<String> {
        try await cachedChapterIDs(sourceID: sourceID, chapterIDs: chapters.map(\.id))
    }

    func fetch(sourceID: String, chapterURL: String, bookURL: String?) async throws -> ChapterCacheEntry? {
        try await fetch(sourceID: sourceID, chapterURL: chapterURL)
    }

    func remove(sourceID: String, chapterURL: String, bookURL: String?) async throws {
        try await remove(sourceID: sourceID, chapterURL: chapterURL)
    }

    func fetchChapterListContaining(sourceID: String, chapterURL: String) async throws -> ChapterListCacheEntry? {
        nil
    }

    func fetchBookshelfCatalogSummary(bookID: String) async throws -> BookshelfCatalogSummary? {
        nil
    }

    func saveBookshelfCatalogSummary(_ summary: BookshelfCatalogSummary) async throws {}

    func chapterListFetchedAt(sourceID: String, chapterListURL: String) async throws -> [Double] {
        []
    }

    func chapterListFetchedAtBatch(_ keys: [ChapterListTimestampKey]) async throws -> [ChapterListTimestampKey: [Double]] {
        var result: [ChapterListTimestampKey: [Double]] = [:]
        for key in Set(keys) {
            result[key] = try await chapterListFetchedAt(sourceID: key.sourceID, chapterListURL: key.chapterListURL)
        }
        return result
    }

    func chapterListTocHtml(sourceID: String, chapterListURL: String) async throws -> String? {
        try await fetchChapterList(sourceID: sourceID, chapterListURL: chapterListURL)?.tocHtml
    }
}

struct BookshelfProgressSnapshot: Sendable {
    struct ComicPosition: Sendable {
        let chapterIndex: Int
        let chapterURL: String
        let pageIndex: Int
        let pageCount: Int
        let progressInPage: Double
        let mode: String
        let updatedAt: Date

        var hasFinishedChapter: Bool {
            guard pageCount > 0, pageIndex == pageCount - 1 else { return false }
            return mode == ComicReadingMode.page.rawValue || progressInPage >= 1
        }
    }

    let entry: ReadingProgressEntry
    let comic: ComicPosition?
    let groupID: String?
    let customTitle: String?
    let customCover: String?
    let stopUpdate: Bool
    let totalChapterNum: Int
    /// 联表查询顺带取得的目录摘要；`hasJoinedCatalogSummary` 为 true 且值为 nil 时表示摘要表确实无此行。
    let catalogSummary: BookshelfCatalogSummary?
    let hasJoinedCatalogSummary: Bool

    init(
        entry: ReadingProgressEntry,
        comic: ComicPosition?,
        extra: BookExtraEntry? = nil,
        catalogSummary: BookshelfCatalogSummary? = nil,
        hasJoinedCatalogSummary: Bool = false
    ) {
        self.entry = entry
        self.comic = comic
        groupID = extra?.groupID
        customTitle = extra?.customTitle
        customCover = extra?.customCover
        stopUpdate = extra?.stopUpdate ?? false
        totalChapterNum = extra?.totalChapterNum ?? 0
        self.catalogSummary = catalogSummary
        self.hasJoinedCatalogSummary = hasJoinedCatalogSummary
    }
}

/// 搜索页「已在书架」标记用的极轻投影，只读身份字段，不碰封面、目录摘要与书源表。
struct BookshelfIdentityRecord: Equatable, Sendable {
    let bookID: String
    let title: String
    let originalTitle: String?
    let author: String
}

/// 搜索排队与书源亲和共用的轻量来源使用聚合（按 `source_id = alias` 汇总）。
struct RecentSourceUsage: Equatable, Sendable {
    let sourceID: String
    let usageCount: Int
    let bookshelfCount: Int
    let lastReadAt: Date
}

/// 普通阅读进度保存结果：区分实际落库与因库内已有更新时间戳而被条件写跳过的迟到请求（B07 / D01）。
enum ProgressWriteOutcome: Equatable, Sendable {
    case saved(ReadingProgressEntry)
    case skippedStale(current: ReadingProgressEntry)

    var didPersist: Bool {
        if case .saved = self { return true }
        return false
    }
}

/// 显式入架时的分组意图（B07 / D01）：区分「明确放入主书架」「放入指定分组」与「首次入架沿用活动组（已在架维持原组）」。
enum BookshelfGroupIntent: Equatable, Sendable {
    /// 明确放入默认主书架（清空 `book_extra.group_id = NULL`）。
    case primary
    /// 明确放入指定自定义分组。
    case custom(String)
    /// 未显式指定目标组：仅当原本未在书架时写入传入的活动分组；已在架书籍维持原分组不变。
    case inheritActiveOnFirstAdd(String?)
}

/// 显式入架种子：库内无记录时用此初始资料建行；库内已有试读/在架记录时，事务内重读并保留最新阅读位置与时间。
struct BookshelfPromotionSeed: Equatable, Sendable {
    let bookID: String
    let bookTitle: String
    let author: String
    let coverURL: String
    let coverLocalPath: String
    let initialChapterURL: String
    let initialChapterTitle: String
    let initialOffset: Double
    let initialLocator: ReaderLocator?
    let requestedAt: Date
}

/// 显式入架事务提交结果（B07 / D01）。
struct BookshelfPromotionResult: Equatable, Sendable {
    let entry: ReadingProgressEntry
    let wasAlreadyInBookshelf: Bool
    let didPersist: Bool
}

/// 在线听书进度原子条件回写结果（B14 / R3b）。
enum ReadAloudProgressSyncOutcome: Equatable, Sendable {
    case saved(ReadingProgressEntry)
    case skipped
}

/// 启动数据修复/旧 ID 归一化单事务提交结果（B09 / D02）。
enum ProgressRepairOutcome: Equatable, Sendable {
    case repaired(ReadingProgressEntry)
    /// 扫描后至提交前原记录已被并发修改或删除，跳过以保护最新进度。
    case skippedConcurrentUpdate
    /// 归一化后的目标 ID 已存在进度、分组或漫画定位记录，无法安全自动覆盖，保留双方并上报。
    case skippedTargetConflict(targetBookID: String)
}

/// 选择性备份恢复对在线进度表的提交时合并模式（B09 / D02）。
enum SelectiveBackupProgressMergeMode: Equatable, Sendable {
    /// 书架资料或阅读历史占位合并：保留库内最新阅读章节、偏移与定位。
    case shelfBook(addToShelf: Bool)
    /// 阅读进度模块合并：仅当库内尚无有效进度或备份时间严格更新时写入。
    case readingProgress
}

/// 选择性备份恢复提交时合并输入载荷（B09 / D02）。
struct SelectiveBackupProgressMergeInput: Equatable, Sendable {
    let bookID: String
    let bookTitle: String
    let author: String
    let coverURL: String
    let chapterURL: String
    let chapterTitle: String
    let offset: Double
    let createdAt: Date
    let updatedAt: Date
    let locator: ReaderLocator?
}

/// 选择性备份恢复提交时原子合并结果（B09 / D02）。
enum SelectiveBackupProgressMergeOutcome: Equatable, Sendable {
    case applied(ReadingProgressEntry)
    case skipped(current: ReadingProgressEntry)

    var entry: ReadingProgressEntry {
        switch self {
        case .applied(let entry), .skipped(let entry):
            return entry
        }
    }
}

extension ReadingProgressEntry {
    /// 判断阅读进度条目是否包含真实章节、偏移或有效定位（排除 SQLite 为占位行补齐的全零 `ReaderLocator`）。
    var hasMeaningfulReadingProgress: Bool {
        if !chapterURL.isEmpty || !chapterTitle.isEmpty || offset > 0 {
            return true
        }
        guard let locator else { return false }
        return !locator.chapterURL.isEmpty
            || !locator.chapterID.isEmpty
            || !locator.chapterTitle.isEmpty
            || locator.chapterIndex > 0
            || locator.paragraphIndex > 0
            || locator.textOffset > 0
            || locator.scrollOffset > 0
            || locator.pageIndex > 0
            || locator.progressPercent > 0
    }
}

/// 数据启动自愈迁移标记常量（Domain 共享，避免 Infrastructure 反向依赖 Application，B16 / D04）。
enum ReadingDataSanitizeMigrationIDs {
    static let cacheSanitize = "019_chapter_cache_sanitize_v2"
    static let progressSanitize = "020_reading_progress_sanitize_v1"
}

/// 进度启动修复轻量投影（B16 / D04）：仅提取判定身份与结构健康所需的 7 列，
/// 无异常记录不构造完整 `ReadingProgressEntry` 与 `ReaderLocator`。
struct ProgressRepairScanRow: Equatable, Sendable {
    let rowID: String
    let bookID: String
    let chapterURL: String
    let chapterTitle: String
    let sourceID: String
    let chapterID: String
    let hasLocator: Bool
    let hasMismatchedLocatorFields: Bool

    init(
        rowID: String,
        bookID: String,
        chapterURL: String,
        chapterTitle: String,
        sourceID: String,
        chapterID: String,
        hasLocator: Bool,
        hasMismatchedLocatorFields: Bool = false
    ) {
        self.rowID = rowID
        self.bookID = bookID
        self.chapterURL = chapterURL
        self.chapterTitle = chapterTitle
        self.sourceID = sourceID
        self.chapterID = chapterID
        self.hasLocator = hasLocator
        self.hasMismatchedLocatorFields = hasMismatchedLocatorFields
    }
}

/// 章节缓存稳定键分批维护页（B16 / D04）：按主键 `id ASC` 推进游标，
/// 边删边扫绝不因 OFFSET 跳行，同时在损坏行被解码过滤时仍以原始最后一行主键推进游标。
struct ChapterCacheMaintenanceBatch: Sendable {
    let entries: [ChapterCacheEntry]
    let lastScannedRowID: String?
    let reachedEnd: Bool
}

/// 书架稳定键游标（B16 / D03）：按 `(updated_at DESC, id ASC)` 双字段续页，避免同时间戳记录跳行或重复。
struct BookshelfPageCursor: Equatable, Hashable, Sendable {
    let updatedAt: Date
    let bookID: String
}

/// 书架分段读取结果（B16 / D03）。
struct BookshelfProgressPage: Sendable {
    let snapshots: [BookshelfProgressSnapshot]
    let nextCursor: BookshelfPageCursor?

    var hasMore: Bool {
        nextCursor != nil
    }
}

protocol ProgressRepositoryProtocol: Sendable {
    func fetch(bookID: String) async throws -> ReadingProgressEntry?
    func fetchAll(limit: Int) async throws -> [ReadingProgressEntry]
    /// 无上限读取全部进度记录（单次查询，消除先 count 再 fetchAll(limit:) 之间新增记录挤掉旧记录的窗口，B09 / D02）。
    func fetchAllUnbounded() async throws -> [ReadingProgressEntry]
    /// 轻量投影扫描全部进度行的修复判定列（B16 / D04）。
    func fetchProgressRepairScanRows() async throws -> [ProgressRepairScanRow]
    func fetchBookshelf(limit: Int) async throws -> [ReadingProgressEntry]
    /// 无上限读取完整在架书籍（按 `updated_at DESC, id ASC` 确定次序，B16 / D03）。
    func fetchAllBookshelf() async throws -> [ReadingProgressEntry]
    /// 按选中书籍 ID 集合分批读取仍在架的书籍（按 `updated_at DESC, id ASC` 排序，B16 / D03）。
    func fetchBookshelf(bookIDs: [String]) async throws -> [ReadingProgressEntry]
    func fetchBookshelfProgress(limit: Int) async throws -> [BookshelfProgressSnapshot]
    /// 无上限读取完整在架书籍四表快照（按 `updated_at DESC, id ASC` 确定次序，B16 / D03）。
    func fetchAllBookshelfProgress() async throws -> [BookshelfProgressSnapshot]
    /// 按 `(updated_at DESC, id ASC)` 稳定双字段游标分段读取在架书籍四表快照（B16 / D03）。
    func fetchBookshelfProgressPage(after cursor: BookshelfPageCursor?, limit: Int) async throws -> BookshelfProgressPage
    /// 读取单本在架书籍的完整快照（供单书增量刷新使用）。
    func fetchBookshelfProgress(bookID: String) async throws -> BookshelfProgressSnapshot?
    /// 读取全部在架书籍的轻量身份投影（供搜索页「已在书架」标记使用）。
    func fetchBookshelfIdentityRecords() async throws -> [BookshelfIdentityRecord]
    /// 轻量聚合最近 `limit` 条阅读记录中的来源使用频次、在架本数与最近阅读时间（D06/B28）。
    func fetchRecentSourceUsage(limit: Int) async throws -> [String: RecentSourceUsage]
    func save(_ entry: ReadingProgressEntry) async throws
    func saveReturningOutcome(_ entry: ReadingProgressEntry, activeGroupIDOnFirstAdd: String?) async throws -> ProgressWriteOutcome
    func saveToBookshelf(_ entry: ReadingProgressEntry, groupID: String?) async throws
    func promoteToBookshelf(_ seed: BookshelfPromotionSeed, groupIntent: BookshelfGroupIntent, ensureBookExtra: Bool) async throws -> BookshelfPromotionResult
    func syncFromReadAloud(_ listening: ReadAloudProgressEntry) async throws -> ReadAloudProgressSyncOutcome
    /// 单事务提交阅读进度修复或旧 ID 归一化迁移（B09 / D02）。
    func applyProgressRepair(
        originalBookID: String,
        expectedOriginalUpdatedAt: Date,
        repaired: ReadingProgressEntry
    ) async throws -> ProgressRepairOutcome
    /// 选择性备份恢复在提交事务内重读实时记录并按模式原子合并（B09 / D02）。
    func mergeFromSelectiveBackup(
        _ input: SelectiveBackupProgressMergeInput,
        mode: SelectiveBackupProgressMergeMode
    ) async throws -> SelectiveBackupProgressMergeOutcome
    /// 覆盖写：即使本地记录更新也换成 `entry`（恢复备份时用户选择以备份为准）。
    func saveReplacingNewer(_ entry: ReadingProgressEntry) async throws
    func remove(bookID: String) async throws
    func count() async throws -> Int
    func countBookshelf() async throws -> Int
    /// 仅返回所有已存在记录的 `bookID` 集合（供选择性恢复关联校验，避免解码整表定位字段）。
    func fetchAllBookIDs() async throws -> Set<String>
}

extension ProgressRepositoryProtocol {
    func fetchAllUnbounded() async throws -> [ReadingProgressEntry] {
        let limit = max(50_000, try await count())
        return try await fetchAll(limit: limit)
    }

    func fetchProgressRepairScanRows() async throws -> [ProgressRepairScanRow] {
        try await fetchAllUnbounded().map { entry in
            let mismatched = entry.locator.map { locator in
                locator.bookID != entry.bookID || locator.chapterURL != entry.chapterURL
            } ?? false
            return ProgressRepairScanRow(
                rowID: entry.bookID,
                bookID: entry.bookID,
                chapterURL: entry.chapterURL,
                chapterTitle: entry.chapterTitle,
                sourceID: entry.locator?.sourceID ?? "",
                chapterID: entry.locator?.chapterID ?? "",
                hasLocator: entry.locator != nil,
                hasMismatchedLocatorFields: mismatched
            )
        }
    }

    func fetchAllBookIDs() async throws -> Set<String> {
        Set(try await fetchAllUnbounded().map(\.bookID))
    }

    func fetchRecentSourceUsage(limit: Int = 2_000) async throws -> [String: RecentSourceUsage] {
        let safeLimit = max(1, limit)
        let history = try await fetchAll(limit: safeLimit)
        var grouped: [String: (usageCount: Int, bookshelfCount: Int, lastReadAt: Date)] = [:]
        for entry in history {
            guard let sourceID = entry.locator?.sourceID, !sourceID.isEmpty else { continue }
            var acc = grouped[sourceID] ?? (usageCount: 0, bookshelfCount: 0, lastReadAt: .distantPast)
            acc.usageCount += 1
            if entry.isInBookshelf { acc.bookshelfCount += 1 }
            if entry.updatedAt > acc.lastReadAt { acc.lastReadAt = entry.updatedAt }
            grouped[sourceID] = acc
        }
        return Dictionary(
            uniqueKeysWithValues: grouped.map { sourceID, acc in
                (
                    sourceID,
                    RecentSourceUsage(
                        sourceID: sourceID,
                        usageCount: acc.usageCount,
                        bookshelfCount: acc.bookshelfCount,
                        lastReadAt: acc.lastReadAt
                    )
                )
            }
        )
    }
}

protocol ReadingHistoryRepositoryProtocol: ProgressRepositoryProtocol {
    func fetchAllProgress(limit: Int) async throws -> [BookshelfProgressSnapshot]
    /// 按书籍 ID 集合批量读取三表进度快照（含未入架试读足迹，不联查目录摘要，B17 / D05）。
    func fetchProgress(bookIDs: [String]) async throws -> [BookshelfProgressSnapshot]
    func removeTrialFootprints(bookIDs: [String]) async throws -> Int
}

extension ReadingHistoryRepositoryProtocol {
    func fetchProgress(bookIDs: [String]) async throws -> [BookshelfProgressSnapshot] {
        var results: [BookshelfProgressSnapshot] = []
        for bookID in Set(bookIDs) where !bookID.isEmpty {
            if let entry = try await fetch(bookID: bookID) {
                results.append(BookshelfProgressSnapshot(entry: entry, comic: nil))
            }
        }
        return results
    }
}

extension ProgressRepositoryProtocol {
    func saveReturningOutcome(
        _ entry: ReadingProgressEntry,
        activeGroupIDOnFirstAdd: String? = nil
    ) async throws -> ProgressWriteOutcome {
        if let existing = try await fetch(bookID: entry.bookID),
           existing.updatedAt > entry.updatedAt {
            return .skippedStale(current: existing)
        }
        try await save(entry)
        return .saved(entry)
    }

    func saveToBookshelf(_ entry: ReadingProgressEntry, groupID: String?) async throws {
        let seed = BookshelfPromotionSeed(
            bookID: entry.bookID,
            bookTitle: entry.bookTitle,
            author: entry.author,
            coverURL: entry.coverURL,
            coverLocalPath: entry.coverLocalPath,
            initialChapterURL: entry.chapterURL,
            initialChapterTitle: entry.chapterTitle,
            initialOffset: entry.offset,
            initialLocator: entry.locator,
            requestedAt: entry.updatedAt
        )
        let intent: BookshelfGroupIntent = {
            if let trimmed = groupID?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return .custom(trimmed)
            }
            return .primary
        }()
        _ = try await promoteToBookshelf(seed, groupIntent: intent, ensureBookExtra: false)
    }

    func promoteToBookshelf(
        _ seed: BookshelfPromotionSeed,
        groupIntent: BookshelfGroupIntent = .inheritActiveOnFirstAdd(nil),
        ensureBookExtra: Bool = false
    ) async throws -> BookshelfPromotionResult {
        if let existing = try await fetch(bookID: seed.bookID) {
            if existing.isInBookshelf,
               case .inheritActiveOnFirstAdd = groupIntent,
               !ensureBookExtra {
                return BookshelfPromotionResult(
                    entry: existing,
                    wasAlreadyInBookshelf: true,
                    didPersist: false
                )
            }
            let merged = Self.mergedPromotedEntry(existing: existing, seed: seed)
            try await saveReplacingNewer(merged)
            return BookshelfPromotionResult(
                entry: merged,
                wasAlreadyInBookshelf: existing.isInBookshelf,
                didPersist: true
            )
        }
        let fresh = Self.freshPromotedEntry(from: seed)
        try await save(fresh)
        return BookshelfPromotionResult(
            entry: fresh,
            wasAlreadyInBookshelf: false,
            didPersist: true
        )
    }

    func syncFromReadAloud(_ listening: ReadAloudProgressEntry) async throws -> ReadAloudProgressSyncOutcome {
        guard !listening.chapterURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let existing = try await fetch(bookID: listening.bookID),
              let synced = Self.mergedReadAloudSyncEntry(existing: existing, listening: listening) else {
            return .skipped
        }
        try await save(synced)
        return .saved(synced)
    }

    func applyProgressRepair(
        originalBookID: String,
        expectedOriginalUpdatedAt: Date,
        repaired: ReadingProgressEntry
    ) async throws -> ProgressRepairOutcome {
        guard let current = try await fetch(bookID: originalBookID),
              abs(current.updatedAt.timeIntervalSince1970 - expectedOriginalUpdatedAt.timeIntervalSince1970) <= 1e-6 else {
            return .skippedConcurrentUpdate
        }
        if repaired.bookID != originalBookID {
            if try await fetch(bookID: repaired.bookID) != nil {
                return .skippedTargetConflict(targetBookID: repaired.bookID)
            }
            try await saveReplacingNewer(repaired)
            try await remove(bookID: originalBookID)
            return .repaired(repaired)
        }
        try await saveReplacingNewer(repaired)
        return .repaired(repaired)
    }

    func mergeFromSelectiveBackup(
        _ input: SelectiveBackupProgressMergeInput,
        mode: SelectiveBackupProgressMergeMode
    ) async throws -> SelectiveBackupProgressMergeOutcome {
        let existing = try await fetch(bookID: input.bookID)
        guard let merged = Self.mergedSelectiveBackupEntry(existing: existing, input: input, mode: mode) else {
            if let existing {
                return .skipped(current: existing)
            }
            let fallback = ReadingProgressEntry(
                bookID: input.bookID,
                bookTitle: input.bookTitle,
                author: input.author,
                coverURL: input.coverURL,
                coverLocalPath: "",
                chapterURL: input.chapterURL,
                chapterTitle: input.chapterTitle,
                offset: input.offset,
                createdAt: input.createdAt,
                updatedAt: input.updatedAt,
                locator: input.locator,
                isInBookshelf: false
            )
            return .skipped(current: fallback)
        }
        try await saveReplacingNewer(merged)
        return .applied(merged)
    }

    static func mergedSelectiveBackupEntry(
        existing: ReadingProgressEntry?,
        input: SelectiveBackupProgressMergeInput,
        mode: SelectiveBackupProgressMergeMode
    ) -> ReadingProgressEntry? {
        func preserve(_ existingValue: String?, fallback: String) -> String {
            guard let existingValue, !existingValue.isEmpty else { return fallback }
            return existingValue
        }

        switch mode {
        case .shelfBook(let addToShelf):
            guard let existing else {
                return ReadingProgressEntry(
                    bookID: input.bookID,
                    bookTitle: input.bookTitle,
                    author: input.author,
                    coverURL: input.coverURL,
                    coverLocalPath: "",
                    chapterURL: "",
                    chapterTitle: "",
                    offset: 0,
                    createdAt: input.createdAt,
                    updatedAt: addToShelf ? Date(timeIntervalSince1970: 0) : input.updatedAt,
                    locator: nil,
                    isInBookshelf: addToShelf
                )
            }
            let mergedTitle = preserve(existing.bookTitle, fallback: input.bookTitle)
            let mergedAuthor = preserve(existing.author, fallback: input.author)
            let mergedCover = preserve(existing.coverURL, fallback: input.coverURL)
            let needsDisplayFill = (mergedTitle != existing.bookTitle)
                || (mergedAuthor != existing.author)
                || (mergedCover != existing.coverURL)
            if addToShelf {
                guard !existing.isInBookshelf || needsDisplayFill else { return nil }
                return ReadingProgressEntry(
                    bookID: existing.bookID,
                    bookTitle: mergedTitle,
                    author: mergedAuthor,
                    coverURL: mergedCover,
                    coverLocalPath: existing.coverLocalPath,
                    chapterURL: existing.chapterURL,
                    chapterTitle: existing.chapterTitle,
                    offset: existing.offset,
                    createdAt: existing.createdAt,
                    updatedAt: existing.updatedAt,
                    locator: existing.locator,
                    isInBookshelf: true
                )
            }
            let canAdvanceTime = !existing.isInBookshelf
                && input.updatedAt > existing.updatedAt
                && !existing.hasMeaningfulReadingProgress
            guard needsDisplayFill || canAdvanceTime else { return nil }
            return ReadingProgressEntry(
                bookID: existing.bookID,
                bookTitle: mergedTitle,
                author: mergedAuthor,
                coverURL: mergedCover,
                coverLocalPath: existing.coverLocalPath,
                chapterURL: existing.chapterURL,
                chapterTitle: existing.chapterTitle,
                offset: existing.offset,
                createdAt: min(existing.createdAt, input.createdAt),
                updatedAt: canAdvanceTime ? input.updatedAt : existing.updatedAt,
                locator: existing.locator,
                isInBookshelf: existing.isInBookshelf
            )

        case .readingProgress:
            if let existing,
               existing.hasMeaningfulReadingProgress,
               existing.updatedAt >= input.updatedAt {
                return nil
            }
            return ReadingProgressEntry(
                bookID: input.bookID,
                bookTitle: preserve(existing?.bookTitle, fallback: input.bookTitle),
                author: preserve(existing?.author, fallback: input.author),
                coverURL: preserve(existing?.coverURL, fallback: input.coverURL),
                coverLocalPath: existing?.coverLocalPath ?? "",
                chapterURL: input.chapterURL,
                chapterTitle: input.chapterTitle,
                offset: input.offset,
                createdAt: existing?.createdAt ?? input.createdAt,
                updatedAt: input.updatedAt,
                locator: input.locator,
                isInBookshelf: existing?.isInBookshelf ?? false
            )
        }
    }

    static func mergedPromotedEntry(
        existing: ReadingProgressEntry,
        seed: BookshelfPromotionSeed
    ) -> ReadingProgressEntry {
        let resolvedTitle = existing.bookTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? seed.bookTitle
            : existing.bookTitle
        let resolvedAuthor = existing.author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? seed.author
            : existing.author
        let resolvedCoverURL = existing.coverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? seed.coverURL
            : existing.coverURL
        let resolvedCoverLocal = existing.coverLocalPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? seed.coverLocalPath
            : existing.coverLocalPath
        let hasExistingChapter = !existing.chapterURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || existing.locator != nil
        return ReadingProgressEntry(
            bookID: existing.bookID,
            bookTitle: resolvedTitle,
            author: resolvedAuthor,
            coverURL: resolvedCoverURL,
            coverLocalPath: resolvedCoverLocal,
            chapterURL: hasExistingChapter ? existing.chapterURL : seed.initialChapterURL,
            chapterTitle: hasExistingChapter ? existing.chapterTitle : seed.initialChapterTitle,
            offset: hasExistingChapter ? existing.offset : seed.initialOffset,
            createdAt: existing.createdAt,
            updatedAt: max(existing.updatedAt, seed.requestedAt),
            locator: existing.locator ?? (hasExistingChapter ? nil : seed.initialLocator),
            isInBookshelf: true
        )
    }

    static func freshPromotedEntry(from seed: BookshelfPromotionSeed) -> ReadingProgressEntry {
        ReadingProgressEntry(
            bookID: seed.bookID,
            bookTitle: seed.bookTitle,
            author: seed.author,
            coverURL: seed.coverURL,
            coverLocalPath: seed.coverLocalPath,
            chapterURL: seed.initialChapterURL,
            chapterTitle: seed.initialChapterTitle,
            offset: seed.initialOffset,
            createdAt: seed.requestedAt,
            updatedAt: seed.requestedAt,
            locator: seed.initialLocator,
            isInBookshelf: true
        )
    }

    static func mergedReadAloudSyncEntry(
        existing: ReadingProgressEntry,
        listening: ReadAloudProgressEntry
    ) -> ReadingProgressEntry? {
        let existingSource = existing.locator?.sourceID ?? ""
        if !listening.sourceID.isEmpty, !existingSource.isEmpty, existingSource != listening.sourceID {
            return nil
        }
        guard listening.updatedAt > existing.updatedAt else { return nil }
        if let locator = existing.locator,
           locator.chapterURL == listening.chapterURL,
           locator.textOffset == listening.textOffset {
            return nil
        }
        let previous = existing.locator
        let percent: Double
        if let length = listening.chapterLength, length > 0 {
            percent = min(max(Double(listening.textOffset) / Double(length), 0), 1)
        } else {
            percent = 0
        }
        let locator = ReaderLocator(
            bookID: listening.bookID,
            sourceID: listening.sourceID.isEmpty ? existingSource : listening.sourceID,
            chapterID: listening.chapterID,
            chapterURL: listening.chapterURL,
            chapterTitle: listening.chapterTitle,
            chapterIndex: listening.chapterIndex,
            paragraphIndex: 0,
            textOffset: listening.textOffset,
            scrollOffset: 0,
            pageIndex: 0,
            totalPages: 1,
            progressPercent: percent,
            fontSize: previous?.fontSize ?? 0,
            lineHeight: previous?.lineHeight ?? 0,
            screenSize: previous?.screenSize ?? .zero,
            readingMode: previous?.readingMode ?? .paged,
            updatedAt: listening.updatedAt
        )
        return ReadingProgressEntry(
            bookID: existing.bookID,
            bookTitle: existing.bookTitle,
            author: existing.author,
            coverURL: existing.coverURL,
            coverLocalPath: existing.coverLocalPath,
            chapterURL: listening.chapterURL,
            chapterTitle: listening.chapterTitle,
            offset: 0,
            createdAt: existing.createdAt,
            updatedAt: listening.updatedAt,
            locator: locator,
            isInBookshelf: existing.isInBookshelf
        )
    }

    func saveReplacingNewer(_ entry: ReadingProgressEntry) async throws {
        try await save(entry)
    }

    func fetchBookshelf(limit: Int) async throws -> [ReadingProgressEntry] {
        let safeLimit = max(1, limit)
        let sorted = try await fetchAllUnbounded()
            .filter(\.isInBookshelf)
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.bookID < rhs.bookID
            }
        return sorted.count <= safeLimit ? sorted : Array(sorted.prefix(safeLimit))
    }

    func fetchAllBookshelf() async throws -> [ReadingProgressEntry] {
        let limit = max(try await count(), 1)
        return try await fetchBookshelf(limit: limit)
    }

    func fetchBookshelf(bookIDs: [String]) async throws -> [ReadingProgressEntry] {
        let uniqueIDs = Set(bookIDs.filter { !$0.isEmpty })
        guard !uniqueIDs.isEmpty else { return [] }
        var matched: [ReadingProgressEntry] = []
        matched.reserveCapacity(uniqueIDs.count)
        for bookID in uniqueIDs {
            if let entry = try await fetch(bookID: bookID), entry.isInBookshelf {
                matched.append(entry)
            }
        }
        matched.sort { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.bookID < rhs.bookID
        }
        return matched
    }

    func fetchBookshelfProgress(limit: Int) async throws -> [BookshelfProgressSnapshot] {
        try await fetchBookshelf(limit: limit).map { BookshelfProgressSnapshot(entry: $0, comic: nil) }
    }

    func fetchAllBookshelfProgress() async throws -> [BookshelfProgressSnapshot] {
        let limit = max(try await count(), 1)
        return try await fetchBookshelfProgress(limit: limit)
    }

    func fetchBookshelfProgressPage(
        after cursor: BookshelfPageCursor?,
        limit: Int
    ) async throws -> BookshelfProgressPage {
        let safeLimit = max(1, limit)
        let all = try await fetchAllBookshelfProgress().sorted { lhs, rhs in
            if lhs.entry.updatedAt != rhs.entry.updatedAt { return lhs.entry.updatedAt > rhs.entry.updatedAt }
            return lhs.entry.bookID < rhs.entry.bookID
        }
        let filtered: [BookshelfProgressSnapshot]
        if let cursor {
            filtered = all.filter { snapshot in
                let date = snapshot.entry.updatedAt
                if date != cursor.updatedAt { return date < cursor.updatedAt }
                return snapshot.entry.bookID > cursor.bookID
            }
        } else {
            filtered = all
        }
        let page = Array(filtered.prefix(safeLimit))
        let hasMore = filtered.count > safeLimit
        let nextCursor = hasMore ? page.last.map {
            BookshelfPageCursor(updatedAt: $0.entry.updatedAt, bookID: $0.entry.bookID)
        } : nil
        return BookshelfProgressPage(snapshots: page, nextCursor: nextCursor)
    }

    func fetchBookshelfProgress(bookID: String) async throws -> BookshelfProgressSnapshot? {
        guard let entry = try await fetch(bookID: bookID), entry.isInBookshelf else { return nil }
        return BookshelfProgressSnapshot(entry: entry, comic: nil)
    }

    func fetchBookshelfIdentityRecords() async throws -> [BookshelfIdentityRecord] {
        try await fetchAllBookshelfProgress().map { snapshot in
            let fallbackTitle = snapshot.entry.bookTitle.isEmpty ? "未命名书籍" : snapshot.entry.bookTitle
            return BookshelfIdentityRecord(
                bookID: snapshot.entry.bookID,
                title: snapshot.customTitle ?? fallbackTitle,
                originalTitle: snapshot.entry.bookTitle,
                author: snapshot.entry.author.isEmpty ? "未知作者" : snapshot.entry.author
            )
        }
    }

    func countBookshelf() async throws -> Int {
        try await fetchAllBookshelf().count
    }
}

protocol BookExtraRepositoryProtocol: Sendable {
    func fetch(bookID: String) async throws -> BookExtraEntry?
    func fetchAll() async throws -> [BookExtraEntry]
    func save(_ entry: BookExtraEntry) async throws
    /// Read and mutate inside one transaction; the closure must not suspend.
    @discardableResult
    func update(bookID: String, _ mutation: @Sendable (inout BookExtraEntry) throws -> Void) async throws -> BookExtraEntry
    func remove(bookID: String) async throws
    func setGroupID(_ groupID: String?, bookID: String) async throws
    /// Move selected books still on the shelf, returning the IDs that were moved.
    func setGroupID(_ groupID: String?, shelfBookIDs: [String]) async throws -> Set<String>
    func clearGroupID(_ groupID: String) async throws
    /// 检查指定自定义封面文件名是否仍被任一 `book_extra` 记录引用（O(1) 存在性查询）。
    func isCustomCoverReferenced(_ fileName: String) async throws -> Bool
}

extension BookExtraRepositoryProtocol {
    func setGroupID(_ groupID: String?, bookID: String) async throws {
        var entry = try await fetch(bookID: bookID) ?? BookExtraEntry(bookID: bookID)
        entry.groupID = groupID
        try await save(entry)
    }

    func setGroupID(_ groupID: String?, shelfBookIDs: [String]) async throws -> Set<String> {
        var moved: Set<String> = []
        for bookID in Set(shelfBookIDs) {
            do {
                try await setGroupID(groupID, bookID: bookID)
                moved.insert(bookID)
            } catch {
                continue
            }
        }
        return moved
    }

    func clearGroupID(_ groupID: String) async throws {
        for entry in try await fetchAll() where entry.groupID == groupID {
            try await setGroupID(nil, bookID: entry.bookID)
        }
    }

    func isCustomCoverReferenced(_ fileName: String) async throws -> Bool {
        try await fetchAll().contains(where: { $0.customCover == fileName })
    }
}

/// 听书进度仓储（speech-resume）：独立于阅读进度，
/// 避免听书位置覆盖 ReaderLocator。
protocol ReadAloudProgressRepositoryProtocol: Sendable {
    func fetch(bookID: String) async throws -> ReadAloudProgressEntry?
    func save(_ entry: ReadAloudProgressEntry) async throws
    func remove(bookID: String) async throws
    /// 删除时立墓碑：删除事务提交后、墓碑清除前的一切写入一律丢弃，
    /// 防止排队中的 debounce/pause/stop 保存把已删书籍写回来。
    func retire(bookID: String) async throws
    /// 新一次起听：清除墓碑，本次会话写入重新合法。
    func revive(bookID: String) async throws
}

/// 漫画清单缓存仓储（manga PR-2）：结构化清单 JSON + 内容版本。
/// 原文正文仍走章节缓存；清单只存解析结果，revision 失配即重建。
protocol ComicManifestRepositoryProtocol: Sendable {
    func fetch(sourceID: String, chapterURL: String, bookID: String?) async throws -> ComicChapterManifest?
    func save(_ manifest: ComicChapterManifest) async throws
    func remove(sourceID: String, chapterURL: String, bookID: String?) async throws
    /// 按书清理（离线管理/PR-6 复用）。
    func removeBook(bookID: String) async throws
}

/// 漫画阅读位置仓储（manga PR-5）：页序号独立存放，不复用文字 locator 列。
protocol ComicReadingProgressRepositoryProtocol: Sendable {
    func fetch(bookID: String) async throws -> ComicReaderLocator?
    func fetchAll() async throws -> [ComicReaderLocator]
    /// 原子双写漫画位置与公共书架进度。
    ///
    /// 协议只暴露原子写入：两份进度分属两张表，任何「先写一张、再写另一张」的实现
    /// 都会在中断时留下撕裂状态。因此这里不提供非原子的单写要求，实现方也无法用
    /// 默认实现静默省略第二份数据。
    ///
    /// - Returns: 是否实际写入。库中该书已存在更新的阅读进度时两表协同跳过，返回 `false`。
    @discardableResult
    func saveAtomic(locator: ComicReaderLocator, generalProgress: ReadingProgressEntry?) async throws -> Bool
    func remove(bookID: String) async throws
}

/// Removes every record whose lifecycle is owned by a bookshelf entry.
/// Chapter caches are intentionally excluded because their schema is keyed by
/// source/chapter URL and the same cached response may be shared by another entry.
protocol BookshelfRemovalRepositoryProtocol: Sendable {
    func remove(bookID: String) async throws
}

protocol BookmarkRepositoryProtocol: Sendable {
    func fetch(bookID: String) async throws -> [BookmarkEntry]
    func fetchAll() async throws -> [BookmarkEntry]
    /// 删除一本书的全部书签；删除本地书时与笔记、听书进度一起清理。
    func removeBook(bookID: String) async throws
    /// 本章任意位置是否有书签（章节级判断，不区分页码）。
    func exists(bookID: String, chapterURL: String) async throws -> Bool
    func save(_ entry: BookmarkEntry) async throws
    /// 删除本章任意位置的书签。
    func remove(bookID: String, chapterURL: String) async throws
    /// 只针对「具体第几页」的判断：书签是按页存的，同一章翻到别的页不该显示已收藏。
    func exists(bookID: String, chapterURL: String, pageIndex: Int) async throws -> Bool
    /// 只删除落在这一页、且锚点就是该偏移的那条书签。
    func remove(bookID: String, chapterURL: String, pageIndex: Int, utf16Offset: Int) async throws
    /// 按内容坐标删除：同章的其它书签不受影响。
    func remove(bookID: String, chapterURL: String, utf16Offset: Int) async throws
}

/// 本地分类缓存：键为归一化书名+作者，供推荐画像免候选池反查；无记录时回退反查。
protocol BookCategoryRepositoryProtocol: Sendable {
    func fetchAll() async throws -> [String: String]
    func save(bookKey: String, category: String) async throws
    /// 一键清除画像时同步清空本地分类缓存。
    func clearAll() async throws
}

protocol BookAnnotationRepositoryProtocol: Sendable {
    func fetch(bookID: String) async throws -> [BookAnnotationEntry]
    func fetchAll() async throws -> [BookAnnotationEntry]
    func fetch(bookID: String, chapterURL: String, chapterID: String) async throws -> [BookAnnotationEntry]
    func save(_ entry: BookAnnotationEntry) async throws
    func remove(id: String) async throws
    func removeBook(bookID: String) async throws
}

extension CacheRepositoryProtocol {
    /// PR-16/F1: 条件落库默认实现 —— 路由到无条件 save, 保持既有语义。
    /// 需要条件写语义的遵从者(SQLite 实现 + 测试双)覆写本方法。
    func saveChapterList(_ entry: ChapterListCacheEntry, expectingRawJSON: String?) async throws {
        try await saveChapterList(entry)
    }
}

protocol CacheMaintenanceRepositoryProtocol: CacheRepositoryProtocol, Sendable {
    func fetchAll(limit: Int) async throws -> [ChapterCacheEntry]
    /// 按主键 `id ASC` 游标稳定分批读取章节缓存（B16 / D04）。
    func fetchBatchAfter(id cursorID: String?, limit: Int) async throws -> ChapterCacheMaintenanceBatch
    func remove(ids: [String]) async throws
    func count() async throws -> Int
}

extension CacheMaintenanceRepositoryProtocol {
    func fetchBatchAfter(id cursorID: String?, limit: Int) async throws -> ChapterCacheMaintenanceBatch {
        let safeLimit = max(1, limit)
        let total = max(try await count(), safeLimit)
        let sorted = try await fetchAll(limit: total).sorted { $0.id < $1.id }
        let filtered: [ChapterCacheEntry]
        if let cursorID {
            filtered = sorted.filter { $0.id > cursorID }
        } else {
            filtered = sorted
        }
        let page = Array(filtered.prefix(safeLimit))
        return ChapterCacheMaintenanceBatch(
            entries: page,
            lastScannedRowID: page.last?.id,
            reachedEnd: filtered.count <= safeLimit
        )
    }
}

protocol SourceActionRunning {
    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport)
    func runBookWorld(
        source: NormalizedBookSource,
        category: String,
        filterKey: String?,
        filterValue: String?,
        extraFilters: [String: String],
        actionOverride: NormalizedSourceAction?,
        pageIndex: Int
    ) async throws -> ([SearchBookItem], SourceRunReport)
    func runBookDetail(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String]
    ) async throws -> (BookDetailModel, SourceRunReport)
    func runChapterList(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String],
        runPreUpdateJs: Bool
    ) async throws -> ([ChapterItem], SourceRunReport)
    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport)
    func runChapterReviews(source: NormalizedBookSource, chapter: ParagraphReviewChapter)
        async throws -> ([LegadoChapterReviewItem], SourceRunReport)
    func runChapterReviews(
        source: NormalizedBookSource,
        chapterURL: String,
        title: String?,
        nextChapterURL: String?
    ) async throws -> ([LegadoChapterReviewItem], SourceRunReport)
}

/// Optional capability for runners that accept an explicit XBS keyword prefilter toggle
/// via normal parameters (needed on iOS 16 where TaskLocal.withValue is avoided).
protocol SearchKeywordPrefilterConfigurable {
    func runSearch(
        source: NormalizedBookSource,
        keyword: String,
        page: Int,
        usesXBSKeywordPrefilter: Bool
    ) async throws -> ([SearchBookItem], SourceRunReport)
}

/// Optional capability for runners that carry Android BookChapter variables
/// from TOC parsing into the subsequent Content evaluation. Keeping this as a
/// secondary protocol preserves existing test doubles and legacy runners.
protocol LegadoChapterRuleVariableCarrying {
    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String],
        chapterVariables: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport)
}

/// Optional capability for runners that support batch content fetching (contentBatch rule or JS getContentBatch).
protocol BatchContentSourceActionRunning: Sendable {
    func runBatchContent(
        source: NormalizedBookSource,
        book: [String: String],
        chapters: [ChapterItem],
        batchContext: BatchContentContext?
    ) async throws -> ([ChapterItem], SourceRunReport)
}

extension SourceActionRunning {
    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String],
        chapterVariables: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        if let carrier = self as? LegadoChapterRuleVariableCarrying {
            return try await carrier.runChapterContent(
                source: source,
                inputURL: inputURL,
                maxPageCount: maxPageCount,
                nextChapterURL: nextChapterURL,
                chapterTitle: chapterTitle,
                book: book,
                chapterVariables: chapterVariables
            )
        }
        return try await runChapterContent(
            source: source,
            inputURL: inputURL,
            maxPageCount: maxPageCount,
            nextChapterURL: nextChapterURL,
            chapterTitle: chapterTitle,
            book: book
        )
    }

    func runSearch(
        source: NormalizedBookSource,
        keyword: String,
        page: Int,
        usesXBSKeywordPrefilter: Bool
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        if let configurable = self as? SearchKeywordPrefilterConfigurable {
            return try await configurable.runSearch(
                source: source,
                keyword: keyword,
                page: page,
                usesXBSKeywordPrefilter: usesXBSKeywordPrefilter
            )
        }
        return try await runSearch(source: source, keyword: keyword, page: page)
    }

    func runSearch(source: NormalizedBookSource, keyword: String) async throws -> ([SearchBookItem], SourceRunReport) {
        try await runSearch(source: source, keyword: keyword, page: 1)
    }

    func runBookDetail(source: NormalizedBookSource, inputURL: String) async throws -> (BookDetailModel, SourceRunReport) {
        try await runBookDetail(source: source, inputURL: inputURL, book: [:])
    }

    func runChapterList(source: NormalizedBookSource, inputURL: String) async throws -> ([ChapterItem], SourceRunReport) {
        try await runChapterList(source: source, inputURL: inputURL, book: [:], runPreUpdateJs: false)
    }

    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        try await runChapterContent(
            source: source,
            inputURL: inputURL,
            maxPageCount: maxPageCount,
            nextChapterURL: nil,
            chapterTitle: nil,
            book: [:]
        )
    }

    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        try await runChapterContent(
            source: source,
            inputURL: inputURL,
            maxPageCount: maxPageCount,
            nextChapterURL: nextChapterURL,
            chapterTitle: nil,
            book: [:]
        )
    }

    func runChapterReviews(source: NormalizedBookSource, chapter: ParagraphReviewChapter)
        async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
        try await runChapterReviews(source: source, chapterURL: chapter.url, title: chapter.title,
                                    nextChapterURL: chapter.nextChapterURL)
    }

    func runChapterReviews(
        source: NormalizedBookSource,
        chapterURL: String,
        title: String?,
        nextChapterURL: String?
    ) async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
        throw ReaderError.parserFailure("当前运行器不支持章节段评")
    }

    func runBatchContent(
        source: NormalizedBookSource,
        book: [String: String],
        chapters: [ChapterItem],
        batchContext: BatchContentContext? = nil
    ) async throws -> ([ChapterItem], SourceRunReport) {
        if let batchRunner = self as? BatchContentSourceActionRunning {
            return try await batchRunner.runBatchContent(
                source: source,
                book: book,
                chapters: chapters,
                batchContext: batchContext
            )
        }
        return (chapters, SourceRunReport(
            sourceID: source.alias,
            sourceName: source.sourceName,
            actionID: "batchContent",
            success: false,
            runtimeEngine: "legado",
            requestURL: nil,
            message: "运行器不支持批量正文",
            elapsedMs: 0
        ))
    }
}
