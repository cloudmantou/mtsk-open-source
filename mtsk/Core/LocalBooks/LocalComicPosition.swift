import Foundation

/// 本地漫画（图像 EPUB / PDF / MOBI / AZW3）共享的源页坐标换算、页表修订与确认状态机。
///
/// 职责边界（D08 / C01）：
/// - 本模块仅包含纯 Foundation 值语义，供 `LocalComicReaderView`、`LocalPDFComicReaderView`、
///   `LocalMOBIComicReaderView`、`LANComicReading`、`LANReadingService` 与备份测试共同复用；
/// - 章内进度始终按「章内图片零基出现序号 / (章内图片数 - 1)」换算，绝不依赖全书临时数组下标，
///   确保先加载目标章再补齐前章时源页坐标零漂移；
/// - 同一图片在一章内多次出现各自占据独立序号；不同路径下的同名图片保留规范相对路径区分。
enum LocalComicPosition {
    /// 单章可用图片计数，用于在不依赖全书全局下标的前提下解析目标章与章内页序。
    struct ChapterPageRange: Equatable, Sendable {
        let chapterIndex: Int
        let pageCount: Int
    }

    /// 跨入口（App 原生、局域网、备份恢复）一致的章内恢复结果。
    struct ResolvedChapterResume: Equatable, Sendable {
        let chapterIndex: Int
        let pageInChapter: Int
        let usedFallbackChapter: Bool
    }

    /// 夹紧到 `0...1`；非有限值（NaN / Inf）安全归零。
    static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }

    /// 夹紧页内滚动比例（`comicPageOffset`），缺省或非有限值归零。
    static func clampPageOffset(_ offset: Double?) -> Double {
        offset.map(clampUnit) ?? 0
    }

    /// 章内零基页号 → 章内进度（0...1）。
    /// - 单页章固定为 `0`；
    /// - 多页章（共 `n` 张图，第 `i` 张从 0 编号）为 `i / (n - 1)`；
    /// - 页数非正或页号越界返回 `nil`，由调用方拒绝非法写入。
    static func progression(forPageIndex pageIndex: Int, pageCount: Int) -> Double? {
        guard pageCount > 0, pageIndex >= 0, pageIndex < pageCount else { return nil }
        guard pageCount > 1 else { return 0 }
        return Double(pageIndex) / Double(pageCount - 1)
    }

    /// 已存章内进度（0...1）→ 章内零基页号。
    /// - 单页章或空章返回 `0`；
    /// - 多页章为 `round(clamp(progression, 0, 1) * (n - 1))` 并夹紧至 `0..<n`。
    static func pageIndex(forProgression progression: Double, pageCount: Int) -> Int {
        guard pageCount > 1 else { return 0 }
        let ratio = clampUnit(progression)
        return min(max(Int((ratio * Double(pageCount - 1)).rounded()), 0), pageCount - 1)
    }

    /// 按稳定书脊章节号与章内图片数解析恢复落点，绝不依赖全书数组自增下标。
    /// - 目标章有图片：直接按 `progression` 恢复该章页号；
    /// - 目标章为空（无图片）：依次回退至其后首个有图章节第 0 页，否则首个有图章节第 0 页；
    /// - 全部章节均无图片：返回 `nil`。
    static func resolveChapterResume(
        chapters: [ChapterPageRange],
        requestedChapter: Int,
        progression: Double
    ) -> ResolvedChapterResume? {
        let nonEmpty = chapters
            .filter { $0.pageCount > 0 }
            .sorted { $0.chapterIndex < $1.chapterIndex }
        guard !nonEmpty.isEmpty else { return nil }

        if let exact = nonEmpty.first(where: { $0.chapterIndex == requestedChapter }) {
            return ResolvedChapterResume(
                chapterIndex: exact.chapterIndex,
                pageInChapter: pageIndex(forProgression: progression, pageCount: exact.pageCount),
                usedFallbackChapter: false
            )
        }
        let fallback = nonEmpty.first(where: { $0.chapterIndex > requestedChapter }) ?? nonEmpty[0]
        return ResolvedChapterResume(
            chapterIndex: fallback.chapterIndex,
            pageInChapter: 0,
            usedFallbackChapter: true
        )
    }

    /// 计算图片相对内容根目录的规范路径，避免不同子目录同名文件碰撞。
    static func relativeResourcePath(of fileURL: URL, under rootURL: URL) -> String {
        let resolvedFile = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        if resolvedFile.hasPrefix(prefix) {
            return String(resolvedFile.dropFirst(prefix.count))
        }
        return resolvedFile
    }

    /// 生成本地漫画章节页表版本原文（由调用方做 SHA-256 摘要）。
    /// 包含书 ID、导入时间、EPUB 目录版本、章节路径与按出现顺序列出的完整相对路径，
    /// 确保重导、目录刷新、重复引用次序变更或不同路径同名替换均可使旧坐标失效。
    static func chapterPagesRevisionPayload(
        bookID: String,
        importedAt: Date,
        epubCatalogVersion: Int?,
        chapterIndex: Int,
        chapterPath: String?,
        pagePaths: [String]
    ) -> String {
        let catalogVer = epubCatalogVersion ?? 0
        let pathPart = chapterPath ?? ""
        return "local-comic-v2|\(bookID)|\(importedAt.timeIntervalSince1970)|\(catalogVer)|\(chapterIndex)|\(pathPart)|\(pagePaths.joined(separator: "\u{1F}"))"
    }

    /// 生成本地书进度版本原文（由调用方做 SHA-256 摘要）。
    /// 纳入 `progression` 与 `lastResourcePath`，确保同章内翻页即使 `comicPageOffset` 保持 0 也能改变版本。
    static func localBookRevisionPayload(
        bookID: String,
        lastReadAt: Date?,
        chapterIndex: Int,
        progression: Double,
        lastResourcePath: String?,
        textOffset: Int?,
        comicPageOffset: Double?
    ) -> String {
        let ts = lastReadAt?.timeIntervalSince1970 ?? 0
        let prog = clampUnit(progression)
        let resource = lastResourcePath ?? ""
        let textOff = textOffset ?? -1
        let comicOff = comicPageOffset.map { $0.isFinite ? min(max($0, 0), 1) : -1 } ?? -1
        return "\(bookID)|\(ts)|\(chapterIndex)|\(prog)|\(resource)|\(textOff)|\(comicOff)"
    }
}

/// 本地/在线漫画可见位置确认状态机（C01 / D08）：
/// 显式区分「待跳转」「已出图确认」「最后可持久化位置」。
/// 首次打开出图后再滚到失败/未出图页立刻退出，仍保留最近一次成功出图的位置，
/// 且目录取消跳转、旋转或后台补索引不会生成新的已确认位置。
struct LocalComicConfirmationTracker: Equatable, Sendable {
    struct Position: Equatable, Sendable {
        let chapterIndex: Int
        let pageIndex: Int
        let pageCount: Int
        let pageOffset: Double

        var key: String { "\(chapterIndex)#\(pageIndex)" }
    }

    private(set) var pendingTarget: Position?
    private(set) var displayedPageKeys: Set<String> = []
    private(set) var lastConfirmed: Position?

    var hasConfirmedDisplay: Bool { lastConfirmed != nil }

    mutating func beginNavigation(chapterIndex: Int, pageIndex: Int, pageCount: Int, pageOffset: Double = 0) {
        guard pageCount > 0 else { return }
        let safePage = min(max(pageIndex, 0), pageCount - 1)
        pendingTarget = Position(
            chapterIndex: chapterIndex,
            pageIndex: safePage,
            pageCount: pageCount,
            pageOffset: LocalComicPosition.clampUnit(pageOffset)
        )
    }

    mutating func cancelNavigation() {
        pendingTarget = nil
    }

    /// 某页真正显示出非空位图后调用：登记该页为已确认出图，并在匹配当前可见/目标位置时更新 `lastConfirmed`。
    @discardableResult
    mutating func confirmDisplayedImage(
        chapterIndex: Int,
        pageIndex: Int,
        pageCount: Int,
        pageOffset: Double,
        isCurrentVisible: Bool = true
    ) -> Bool {
        guard pageCount > 0 else { return false }
        let safePage = min(max(pageIndex, 0), pageCount - 1)
        let position = Position(
            chapterIndex: chapterIndex,
            pageIndex: safePage,
            pageCount: pageCount,
            pageOffset: LocalComicPosition.clampUnit(pageOffset)
        )
        displayedPageKeys.insert(position.key)
        if let pending = pendingTarget,
           pending.chapterIndex == chapterIndex,
           pending.pageIndex == safePage {
            pendingTarget = nil
        }
        guard isCurrentVisible else { return false }
        lastConfirmed = position
        return true
    }

    /// 视口上报可见页：仅当该页此前已确认成功出图时推进 `lastConfirmed`；
    /// 滚到加载失败或尚未出图的占位页时保持上一次已确认位置不动。
    @discardableResult
    mutating func reportVisiblePosition(
        chapterIndex: Int,
        pageIndex: Int,
        pageCount: Int,
        pageOffset: Double
    ) -> Bool {
        guard pageCount > 0 else { return false }
        let safePage = min(max(pageIndex, 0), pageCount - 1)
        let position = Position(
            chapterIndex: chapterIndex,
            pageIndex: safePage,
            pageCount: pageCount,
            pageOffset: LocalComicPosition.clampUnit(pageOffset)
        )
        guard displayedPageKeys.contains(position.key) else {
            return false
        }
        if let pending = pendingTarget,
           pending.chapterIndex == chapterIndex,
           pending.pageIndex == safePage {
            pendingTarget = nil
        }
        lastConfirmed = position
        return true
    }

    mutating func invalidateChapter(_ chapterIndex: Int) {
        let prefix = "\(chapterIndex)#"
        displayedPageKeys = displayedPageKeys.filter { !$0.hasPrefix(prefix) }
    }

    mutating func reset() {
        pendingTarget = nil
        displayedPageKeys.removeAll()
        lastConfirmed = nil
    }
}
