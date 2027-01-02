import Foundation
import XCTest
@testable import mtsk

/// D08 / C01 纯 Foundation 源页坐标换算、前插稳定恢复、页表修订防碰撞与确认状态机回归测试。
final class LocalComicPositionTests: XCTestCase {
    /// C01 固定验收用例：第 8 章共 5 张图，打开第 4 张（索引 3），页内偏移 0.35 -> 比例 0.75，恢复索引 3。
    func testChapter8FiveImagesIndex3RoundTripAndPrependStability() {
        let progression = LocalComicPosition.progression(forPageIndex: 3, pageCount: 5)
        XCTAssertEqual(progression, 0.75)
        XCTAssertEqual(LocalComicPosition.pageIndex(forProgression: 0.75, pageCount: 5), 3)
        XCTAssertEqual(LocalComicPosition.clampPageOffset(0.35), 0.35)

        // 先仅加载第 8 章（5 张图），随后补齐前 7 章（共 42 张前插图）：章内坐标与恢复页零漂移。
        let targetOnly = [LocalComicPosition.ChapterPageRange(chapterIndex: 8, pageCount: 5)]
        let withPrepended = (0..<8).map {
            LocalComicPosition.ChapterPageRange(chapterIndex: $0, pageCount: 6)
        } + targetOnly

        let beforePrepend = LocalComicPosition.resolveChapterResume(
            chapters: targetOnly,
            requestedChapter: 8,
            progression: 0.75
        )
        let afterPrepend = LocalComicPosition.resolveChapterResume(
            chapters: withPrepended,
            requestedChapter: 8,
            progression: 0.75
        )
        XCTAssertEqual(beforePrepend, .init(chapterIndex: 8, pageInChapter: 3, usedFallbackChapter: false))
        XCTAssertEqual(afterPrepend, beforePrepend, "补齐前 7 章不得改变第 8 章的源页恢复坐标")
    }

    /// 单页章、越界、非有限值与空章回退规则。
    func testSinglePageOutOfBoundsNonFiniteAndEmptyChapterFallback() {
        XCTAssertEqual(LocalComicPosition.progression(forPageIndex: 0, pageCount: 1), 0.0)
        XCTAssertEqual(LocalComicPosition.pageIndex(forProgression: 0.0, pageCount: 1), 0)
        XCTAssertEqual(LocalComicPosition.pageIndex(forProgression: 0.99, pageCount: 1), 0)

        XCTAssertNil(LocalComicPosition.progression(forPageIndex: -1, pageCount: 3))
        XCTAssertNil(LocalComicPosition.progression(forPageIndex: 3, pageCount: 3))
        XCTAssertNil(LocalComicPosition.progression(forPageIndex: 0, pageCount: 0))

        XCTAssertEqual(LocalComicPosition.pageIndex(forProgression: .nan, pageCount: 5), 0)
        XCTAssertEqual(LocalComicPosition.pageIndex(forProgression: .infinity, pageCount: 5), 0)
        XCTAssertEqual(LocalComicPosition.pageIndex(forProgression: 2.5, pageCount: 5), 4)
        XCTAssertEqual(LocalComicPosition.clampPageOffset(nil), 0)
        XCTAssertEqual(LocalComicPosition.clampPageOffset(.nan), 0)
        XCTAssertEqual(LocalComicPosition.clampPageOffset(1.8), 1.0)
        XCTAssertEqual(LocalComicPosition.clampPageOffset(-0.3), 0.0)

        // 第 0 章 2 图，第 1 章空章，第 2 章 4 图，第 3 章空章：
        let chapters = [
            LocalComicPosition.ChapterPageRange(chapterIndex: 0, pageCount: 2),
            LocalComicPosition.ChapterPageRange(chapterIndex: 1, pageCount: 0),
            LocalComicPosition.ChapterPageRange(chapterIndex: 2, pageCount: 4),
            LocalComicPosition.ChapterPageRange(chapterIndex: 3, pageCount: 0)
        ]
        // 空章 1 -> 向后落到第 2 章第 0 页
        XCTAssertEqual(
            LocalComicPosition.resolveChapterResume(chapters: chapters, requestedChapter: 1, progression: 0.6),
            .init(chapterIndex: 2, pageInChapter: 0, usedFallbackChapter: true)
        )
        // 空章 3（之后无图）-> 回落到全书首个有图章（第 0 章第 0 页）
        XCTAssertEqual(
            LocalComicPosition.resolveChapterResume(chapters: chapters, requestedChapter: 3, progression: 0.9),
            .init(chapterIndex: 0, pageInChapter: 0, usedFallbackChapter: true)
        )
        // 全空书 -> nil
        XCTAssertNil(LocalComicPosition.resolveChapterResume(
            chapters: [.init(chapterIndex: 0, pageCount: 0)],
            requestedChapter: 0,
            progression: 0
        ))
    }

    /// 不同路径同文件名、重复图片出现次序与重导时间变化均产生不同页表修订。
    func testChapterPagesRevisionDistinguishesSameFilenameDifferentPathsDuplicatesAndReimport() {
        let root = URL(fileURLWithPath: "/tmp/book-root/contents", isDirectory: true)
        let pathA = LocalComicPosition.relativeResourcePath(
            of: root.appendingPathComponent("vol1/001.jpg"),
            under: root
        )
        let pathB = LocalComicPosition.relativeResourcePath(
            of: root.appendingPathComponent("vol2/001.jpg"),
            under: root
        )
        XCTAssertEqual(pathA, "vol1/001.jpg")
        XCTAssertEqual(pathB, "vol2/001.jpg")
        XCTAssertNotEqual(pathA, pathB)

        let t1 = Date(timeIntervalSince1970: 1_736_000_000)
        let t2 = Date(timeIntervalSince1970: 1_736_000_500)
        let revVol1 = LocalComicPosition.chapterPagesRevisionPayload(
            bookID: "book-1", importedAt: t1, epubCatalogVersion: 2,
            chapterIndex: 0, chapterPath: "text/ch0.xhtml", pagePaths: [pathA]
        )
        let revVol2 = LocalComicPosition.chapterPagesRevisionPayload(
            bookID: "book-1", importedAt: t1, epubCatalogVersion: 2,
            chapterIndex: 0, chapterPath: "text/ch0.xhtml", pagePaths: [pathB]
        )
        let revDup = LocalComicPosition.chapterPagesRevisionPayload(
            bookID: "book-1", importedAt: t1, epubCatalogVersion: 2,
            chapterIndex: 0, chapterPath: "text/ch0.xhtml", pagePaths: [pathA, pathA]
        )
        let revReimported = LocalComicPosition.chapterPagesRevisionPayload(
            bookID: "book-1", importedAt: t2, epubCatalogVersion: 2,
            chapterIndex: 0, chapterPath: "text/ch0.xhtml", pagePaths: [pathA]
        )
        XCTAssertNotEqual(revVol1, revVol2, "不同路径同名文件不得共享相同页表版本")
        XCTAssertNotEqual(revVol1, revDup, "同一图片重复出现两次必须改变页表版本")
        XCTAssertNotEqual(revVol1, revReimported, "重新导入后的新时间戳必须使旧页表失效")

        // 本地进度版本摘要必须响应同章内 progression 变化（即使 comicPageOffset 均为 0）
        let bookRevP1 = LocalComicPosition.localBookRevisionPayload(
            bookID: "book-1", lastReadAt: t1, chapterIndex: 8, progression: 0.25,
            lastResourcePath: "text/ch8.xhtml", textOffset: nil, comicPageOffset: 0
        )
        let bookRevP3 = LocalComicPosition.localBookRevisionPayload(
            bookID: "book-1", lastReadAt: t1, chapterIndex: 8, progression: 0.75,
            lastResourcePath: "text/ch8.xhtml", textOffset: nil, comicPageOffset: 0
        )
        XCTAssertNotEqual(bookRevP1, bookRevP3)
    }

    /// 确认状态机：未确认不落盘；打开成功后滚到加载失败页立刻退出仍保存最近成功页；取消跳转保留原页。
    func testConfirmationTrackerKeepsLastConfirmedPageWhenScrollingOntoFailedPageOrCancellingJump() {
        var tracker = LocalComicConfirmationTracker()
        XCTAssertFalse(tracker.hasConfirmedDisplay)
        XCTAssertNil(tracker.lastConfirmed)

        // 1. 仅上报可见但未出图 -> 不得确认
        XCTAssertFalse(tracker.reportVisiblePosition(chapterIndex: 8, pageIndex: 3, pageCount: 5, pageOffset: 0.35))
        XCTAssertNil(tracker.lastConfirmed)

        // 2. 第 8 章第 4 张（索引 3）成功出图，偏移 0.35 -> 确认
        XCTAssertTrue(tracker.confirmDisplayedImage(chapterIndex: 8, pageIndex: 3, pageCount: 5, pageOffset: 0.35))
        XCTAssertEqual(tracker.lastConfirmed, .init(chapterIndex: 8, pageIndex: 3, pageCount: 5, pageOffset: 0.35))

        // 3. 滚到索引 4（该页图片加载失败，未调用 confirmDisplayedImage）立即退出 -> 保留索引 3
        XCTAssertFalse(tracker.reportVisiblePosition(chapterIndex: 8, pageIndex: 4, pageCount: 5, pageOffset: 0.1))
        XCTAssertEqual(tracker.lastConfirmed, .init(chapterIndex: 8, pageIndex: 3, pageCount: 5, pageOffset: 0.35))

        // 4. 目录跳转第 10 章但取消跳转 -> 不改 lastConfirmed
        tracker.beginNavigation(chapterIndex: 10, pageIndex: 0, pageCount: 8)
        XCTAssertEqual(tracker.pendingTarget?.chapterIndex, 10)
        tracker.cancelNavigation()
        XCTAssertNil(tracker.pendingTarget)
        XCTAssertEqual(tracker.lastConfirmed, .init(chapterIndex: 8, pageIndex: 3, pageCount: 5, pageOffset: 0.35))

        // 5. 滑回已确认的索引 3 并微调页内比例 0.5 -> 允许更新偏移
        XCTAssertTrue(tracker.reportVisiblePosition(chapterIndex: 8, pageIndex: 3, pageCount: 5, pageOffset: 0.5))
        XCTAssertEqual(tracker.lastConfirmed?.pageOffset, 0.5)
    }
}
