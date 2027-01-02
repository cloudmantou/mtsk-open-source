import Foundation
import Testing
@testable import mtsk

@Suite("LAN comic reading")
struct LANComicReadingTests {
    // 2 章：第 0 章 3 页，第 1 章 2 页。
    private static func samplePages() -> [LocalComicPages.Page] {
        [
            LocalComicPages.Page(id: 0, chapterIndex: 0, url: URL(fileURLWithPath: "/tmp/a1.png"), aspectRatio: 0.7),
            LocalComicPages.Page(id: 1, chapterIndex: 0, url: URL(fileURLWithPath: "/tmp/a2.png"), aspectRatio: 0.7),
            LocalComicPages.Page(id: 2, chapterIndex: 0, url: URL(fileURLWithPath: "/tmp/a3.png"), aspectRatio: 0.7),
            LocalComicPages.Page(id: 3, chapterIndex: 1, url: URL(fileURLWithPath: "/tmp/b1.png"), aspectRatio: 0.68),
            LocalComicPages.Page(id: 4, chapterIndex: 1, url: URL(fileURLWithPath: "/tmp/b2.png"), aspectRatio: 0.68)
        ]
    }

    /// 页级坐标往返：恢复（章 + 章内比例 → 页序号）与保存（页序号 → 章内比例）必须与原生 LocalComicPages 同一语义。
    @MainActor
    @Test func localComicPageCoordinatesRoundTrip() throws {
        let pages = Self.samplePages()
        #expect(LANComicReading.localResumePage(pages: pages, chapter: 1, progression: 0) == 0)
        #expect(LANComicReading.localResumePage(pages: pages, chapter: 1, progression: 1) == 1)
        #expect(LANComicReading.localResumePage(pages: pages, chapter: 0, progression: 0.5) == 1)
        // 保存的章节没有图片：落到它之后的第一页（原生 restoredPage 同一行为）。
        #expect(LANComicReading.localResumePage(pages: pages, chapter: 5, progression: 0) == 0)

        #expect(try LANComicReading.localProgression(pages: pages, index: 0, page: 0) == 0)
        #expect(try LANComicReading.localProgression(pages: pages, index: 0, page: 2) == 1)
        #expect(try LANComicReading.localProgression(pages: pages, index: 1, page: 0) == 0)
        #expect(try LANComicReading.localProgression(pages: pages, index: 1, page: 1) == 1)
        do {
            _ = try LANComicReading.localProgression(pages: pages, index: 0, page: 3)
            Issue.record("章外页序号不应被接受")
        } catch is LANReadingError {}

        // 与原生换算互相还原：页 1（章 0）→ progression 0.5 → 恢复回页 1。
        let progression = try LANComicReading.localProgression(pages: pages, index: 0, page: 1)
        #expect(LANComicReading.localResumePage(pages: pages, chapter: 0, progression: progression) == 1)
    }

    /// 双表联合版本：页序号、页内比例、更新时间与通用行偏移任一变化都必须改变版本。
    @Test func comicRevisionChangesWithEachProgressField() throws {
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let general = ReadingProgressEntry(
            bookID: "book", bookTitle: "书", author: "作者", coverURL: "", coverLocalPath: "",
            chapterURL: "https://example.com/ch1", chapterTitle: "第一章", offset: 2,
            createdAt: stamp, updatedAt: stamp, locator: nil, isInBookshelf: true
        )
        let base = makeLocator(chapterIndex: 0, pageIndex: 2, fraction: 0.5, updatedAt: stamp)
        let baseRevision = LANComicReading.revision(locator: base, general: general)
        #expect(LANComicReading.revision(locator: base, general: general) == baseRevision)
        #expect(LANComicReading.revision(locator: nil, general: general) != baseRevision)
        #expect(LANComicReading.revision(locator: base, general: nil) != baseRevision)
        #expect(LANComicReading.revision(
            locator: makeLocator(chapterIndex: 1, pageIndex: 2, fraction: 0.5, updatedAt: stamp),
            general: general) != baseRevision)
        #expect(LANComicReading.revision(
            locator: makeLocator(chapterIndex: 0, pageIndex: 3, fraction: 0.5, updatedAt: stamp),
            general: general) != baseRevision)
        #expect(LANComicReading.revision(
            locator: makeLocator(chapterIndex: 0, pageIndex: 2, fraction: 0.6, updatedAt: stamp),
            general: general) != baseRevision)
        #expect(LANComicReading.revision(
            locator: makeLocator(chapterIndex: 0, pageIndex: 2, fraction: 0.5, updatedAt: stamp.addingTimeInterval(1)),
            general: general) != baseRevision)
        let movedGeneral = ReadingProgressEntry(
            bookID: general.bookID, bookTitle: general.bookTitle, author: general.author,
            coverURL: general.coverURL, coverLocalPath: general.coverLocalPath,
            chapterURL: general.chapterURL, chapterTitle: general.chapterTitle, offset: 3,
            createdAt: general.createdAt, updatedAt: general.updatedAt,
            locator: general.locator, isInBookshelf: general.isInBookshelf
        )
        #expect(LANComicReading.revision(locator: base, general: movedGeneral) != baseRevision)
    }

    /// 本地书版本摘要必须包含漫画页内比例与章内进度：手机端任一移动后旧版本提交要被拒绝。
    @MainActor
    @Test func localRevisionIncludesComicPageOffset() {
        var book = LocalBook(
            id: "comic-book", title: "漫画", author: "作者", format: .epub,
            chapters: [], navigation: [], coverPath: nil,
            importedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        book.comicPageOffset = 0
        let withoutOffset = LANReadingService.localRevision(book)
        book.comicPageOffset = 0.42
        #expect(LANReadingService.localRevision(book) != withoutOffset)

        // 同章翻页改变 progression 但 comicPageOffset 仍为 0 时版本也必须变化。
        book.comicPageOffset = 0
        book.progression = 0.25
        let atPage1 = LANReadingService.localRevision(book)
        book.progression = 0.75
        let atPage3 = LANReadingService.localRevision(book)
        #expect(atPage1 != atPage3)
    }

    /// D08 / C01：第 8 章 5 图第 4 张（索引 3）往返、前插前 7 章零漂移、
    /// 不同路径同文件名与重复图修订不碰撞、重导新时间戳失效旧页表。
    @MainActor
    @Test func localComicD08Chapter8PrependStabilityAndPathAwareRevision() throws {
        let ch8Only: [LocalComicPages.Page] = (0..<5).map { idx in
            LocalComicPages.Page(
                id: idx,
                chapterIndex: 8,
                url: URL(fileURLWithPath: "/tmp/contents/ch8/00\(idx).jpg"),
                aspectRatio: 0.7,
                positionInChapter: idx,
                relativePath: "ch8/00\(idx).jpg"
            )
        }
        let progression = try LANComicReading.localProgression(pages: ch8Only, index: 8, page: 3)
        #expect(progression == 0.75)
        #expect(LANComicReading.localResumePage(pages: ch8Only, chapter: 8, progression: progression) == 3)

        // 在第 8 章之前补齐前 7 章（共 28 页），全局 id 全部偏移，章内恢复仍精确落回索引 3。
        var prepended: [LocalComicPages.Page] = []
        var nextID = 0
        for chapter in 0..<8 {
            for img in 0..<4 {
                prepended.append(LocalComicPages.Page(
                    id: nextID,
                    chapterIndex: chapter,
                    url: URL(fileURLWithPath: "/tmp/contents/ch\(chapter)/00\(img).jpg"),
                    aspectRatio: 0.7,
                    positionInChapter: img,
                    relativePath: "ch\(chapter)/00\(img).jpg"
                ))
                nextID += 1
            }
        }
        for (idx, page) in ch8Only.enumerated() {
            prepended.append(LocalComicPages.Page(
                id: nextID + idx,
                chapterIndex: 8,
                url: page.url,
                aspectRatio: page.aspectRatio,
                positionInChapter: idx,
                relativePath: page.relativePath
            ))
        }
        #expect(LANComicReading.localResumePage(pages: prepended, chapter: 8, progression: 0.75) == 3)
        #expect(try LANComicReading.localProgression(pages: prepended, index: 8, page: 3) == 0.75)

        // 不同路径同文件名（vol1/001.jpg vs vol2/001.jpg）与重复出现图片不得碰撞页表版本。
        let t1 = Date(timeIntervalSince1970: 1_736_300_000)
        var book = LocalBook(
            id: "comic-rev-book",
            title: "修订测试",
            author: "",
            format: .epub,
            chapters: [LocalBook.Chapter(path: "text/c0.xhtml", title: "第一章")],
            navigation: [],
            coverPath: nil,
            importedAt: t1
        )
        let pageVol1 = LocalComicPages.Page(
            id: 0, chapterIndex: 0,
            url: URL(fileURLWithPath: "/tmp/contents/vol1/001.jpg"),
            aspectRatio: 0.7, positionInChapter: 0, relativePath: "vol1/001.jpg"
        )
        let pageVol2 = LocalComicPages.Page(
            id: 0, chapterIndex: 0,
            url: URL(fileURLWithPath: "/tmp/contents/vol2/001.jpg"),
            aspectRatio: 0.7, positionInChapter: 0, relativePath: "vol2/001.jpg"
        )
        let pageVol1Dup = LocalComicPages.Page(
            id: 1, chapterIndex: 0,
            url: URL(fileURLWithPath: "/tmp/contents/vol1/001.jpg"),
            aspectRatio: 0.7, positionInChapter: 1, relativePath: "vol1/001.jpg"
        )
        let rev1 = LANComicReading.localPagesRevision(book: book, index: 0, pages: [pageVol1])
        let rev2 = LANComicReading.localPagesRevision(book: book, index: 0, pages: [pageVol2])
        let revDup = LANComicReading.localPagesRevision(book: book, index: 0, pages: [pageVol1, pageVol1Dup])
        #expect(rev1 != rev2)
        #expect(rev1 != revDup)

        // 重导新 importedAt 必须改变页表版本。
        book = LocalBook(
            id: book.id, title: book.title, author: book.author, format: .epub,
            chapters: book.chapters, navigation: [], coverPath: nil,
            importedAt: t1.addingTimeInterval(600)
        )
        let revReimported = LANComicReading.localPagesRevision(book: book, index: 0, pages: [pageVol1])
        #expect(revReimported != rev1)
    }

    /// 网页基于章节 0 第 2 页打开后，手机端漫画阅读器先保存了新位置：
    /// 事务内复核必须拒绝网页的旧版本提交，并完整保留手机进度。
    @Test func comicConditionalSaveConflictsWhenPhoneWritesNewerLocator() async throws {
        let database = Database(filename: "lan-comic-\(UUID().uuidString).sqlite")
        let progress = SQLiteProgressRepository(database: database)
        let comicProgress = SQLiteComicReadingProgressRepository(database: database)
        let bookID = "https://example.com/comic/1"
        let seededAt = Date(timeIntervalSince1970: 3_000)

        try await progress.saveReplacingNewer(makeGeneral(
            bookID: bookID, chapterURL: "https://example.com/ch1", chapterTitle: "第一章",
            offset: 2, updatedAt: seededAt
        ))
        try await comicProgress.save(makeLocator(chapterIndex: 0, pageIndex: 2, fraction: 0.5, updatedAt: seededAt, bookID: bookID))
        let baseRevision = LANComicReading.revision(
            locator: try await comicProgress.fetch(bookID: bookID),
            general: try await progress.fetch(bookID: bookID)
        )

        // 手机端先保存新位置（只动位置行也必须让联合版本变化）。
        try await comicProgress.save(makeLocator(
            chapterIndex: 3, pageIndex: 1, fraction: 0.2,
            updatedAt: seededAt.addingTimeInterval(60), bookID: bookID
        ))

        // 网页用旧版本提交：被拒绝，服务层映射为 409。
        do {
            _ = try await LANComicReading.saveProgress(
                using: comicProgress,
                locator: makeLocator(chapterIndex: 0, pageIndex: 2, fraction: 0.8, updatedAt: Date(), bookID: bookID),
                expectedRevision: baseRevision
            )
            Issue.record("网页用旧版本提交应收到冲突")
        } catch let error as LANReadingError {
            #expect(error == .conflict)
        } catch {
            Issue.record("应抛出 LANReadingError.conflict，实际为 \(error)")
        }
        let storedLocator = try await comicProgress.fetch(bookID: bookID)
        #expect(storedLocator?.chapterIndex == 3)
        #expect(storedLocator?.pageIndex == 1)

        // 用最新版本提交：成功且两表协同更新（既有文字 locator 字段保持不被漫画页码覆盖）。
        let generalBefore = try await progress.fetch(bookID: bookID)
        let freshRevision = LANComicReading.revision(
            locator: try await comicProgress.fetch(bookID: bookID),
            general: generalBefore
        )
        let webLocator = makeLocator(chapterIndex: 4, pageIndex: 6, fraction: 0.9, updatedAt: Date(), bookID: bookID)
        let outcome = try await LANComicReading.saveProgress(
            using: comicProgress, locator: webLocator, expectedRevision: freshRevision
        )
        let after = try await comicProgress.fetch(bookID: bookID)
        #expect(after?.chapterIndex == 4)
        #expect(after?.pageIndex == 6)
        let generalAfter = try await progress.fetch(bookID: bookID)
        #expect(generalAfter?.offset == 6)
        #expect(generalAfter?.chapterURL == webLocator.chapterURL)
        #expect(generalAfter?.locator?.sourceID == generalBefore?.locator?.sourceID)
        #expect(generalAfter?.locator?.chapterID == generalBefore?.locator?.chapterID)
        #expect(generalAfter?.locator?.textOffset == generalBefore?.locator?.textOffset)
        #expect(generalAfter?.locator?.scrollOffset == generalBefore?.locator?.scrollOffset)
        #expect(generalAfter?.locator?.pageIndex == generalBefore?.locator?.pageIndex)
        #expect(outcome.revision == LANComicReading.revision(locator: after, general: generalAfter))

        // 重放旧版本：拒绝。
        do {
            _ = try await LANComicReading.saveProgress(
                using: comicProgress,
                locator: makeLocator(chapterIndex: 0, pageIndex: 2, fraction: 0.8, updatedAt: Date(), bookID: bookID),
                expectedRevision: freshRevision
            )
            Issue.record("已用过的版本再次提交应收到冲突")
        } catch let error as LANReadingError {
            #expect(error == .conflict)
        }

        // 书架行不存在的书：missing。
        do {
            _ = try await LANComicReading.saveProgress(
                using: comicProgress,
                locator: makeLocator(chapterIndex: 0, pageIndex: 0, fraction: 0, updatedAt: Date(), bookID: "https://example.com/missing"),
                expectedRevision: freshRevision
            )
            Issue.record("书架行缺失应返回 missing")
        } catch let error as LANReadingError {
            #expect(error == .missing)
        }
    }

    /// 网页保存在线漫画进度时，若通用书架行已存在非默认文字定位，必须完整保留原有文字 locator 字段不被漫画页码覆盖。
    @Test func comicConditionalSavePreservesExistingTextLocator() async throws {
        let database = Database(filename: "lan-comic-text-locator-\(UUID().uuidString).sqlite")
        let progress = SQLiteProgressRepository(database: database)
        let comicProgress = SQLiteComicReadingProgressRepository(database: database)
        let bookID = "https://example.com/comic/2"
        let seededAt = Date(timeIntervalSince1970: 4_000)
        let textLocator = ReaderLocator(
            bookID: bookID,
            sourceID: "text-src",
            chapterID: "text-ch-2",
            chapterURL: "https://example.com/ch1",
            chapterTitle: "第一章",
            chapterIndex: 2,
            paragraphIndex: 7,
            textOffset: 314,
            scrollOffset: 128.5,
            pageIndex: 4,
            totalPages: 20,
            progressPercent: 0.25,
            fontSize: 18,
            lineHeight: 28,
            screenSize: ReaderScreenSize(width: 390, height: 844),
            readingMode: .verticalScroll,
            updatedAt: seededAt
        )

        try await progress.saveReplacingNewer(makeGeneral(
            bookID: bookID, chapterURL: "https://example.com/ch1", chapterTitle: "第一章",
            offset: 4, updatedAt: seededAt, locator: textLocator
        ))
        try await comicProgress.save(makeLocator(chapterIndex: 0, pageIndex: 2, fraction: 0.5, updatedAt: seededAt, bookID: bookID))

        let expectedRevision = LANComicReading.revision(
            locator: try await comicProgress.fetch(bookID: bookID),
            general: try await progress.fetch(bookID: bookID)
        )
        let webLocator = makeLocator(chapterIndex: 4, pageIndex: 6, fraction: 0.9, updatedAt: Date(), bookID: bookID)
        let outcome = try await LANComicReading.saveProgress(
            using: comicProgress, locator: webLocator, expectedRevision: expectedRevision
        )

        let after = try await comicProgress.fetch(bookID: bookID)
        #expect(after?.chapterIndex == 4)
        #expect(after?.pageIndex == 6)
        let generalAfter = try await progress.fetch(bookID: bookID)
        #expect(generalAfter?.offset == 6)
        #expect(generalAfter?.chapterURL == webLocator.chapterURL)
        let preservedLocator = try #require(generalAfter?.locator)
        #expect(preservedLocator.sourceID == textLocator.sourceID)
        #expect(preservedLocator.chapterID == textLocator.chapterID)
        #expect(preservedLocator.chapterIndex == textLocator.chapterIndex)
        #expect(preservedLocator.paragraphIndex == textLocator.paragraphIndex)
        #expect(preservedLocator.textOffset == textLocator.textOffset)
        #expect(preservedLocator.scrollOffset == textLocator.scrollOffset)
        #expect(preservedLocator.pageIndex == textLocator.pageIndex)
        #expect(preservedLocator.totalPages == textLocator.totalPages)
        #expect(preservedLocator.progressPercent == textLocator.progressPercent)
        #expect(preservedLocator.fontSize == textLocator.fontSize)
        #expect(preservedLocator.lineHeight == textLocator.lineHeight)
        #expect(preservedLocator.screenSize == textLocator.screenSize)
        #expect(preservedLocator.readingMode == textLocator.readingMode)
        #expect(outcome.revision == LANComicReading.revision(locator: after, general: generalAfter))
    }

    /// 漫画路由的网络边界：图片走 GET 白名单，进度等 JSON 路由仍须同源 POST 校验。
    @Test func comicRoutesFollowNetworkBoundary() {
        let authority = "192.168.1.23:9876"
        let valid = ["host": authority, "origin": "http://" + authority,
                     "content-type": "application/json; charset=utf-8", "content-length": "32"]
        #expect(LANHTTP.validate(method: "GET", path: "/api/v1/comic/page/bAbc/0/1", headers: ["host": authority], authority: authority) == nil)
        #expect(LANHTTP.validate(method: "GET", path: "/api/v1/comic/progress", headers: ["host": authority], authority: authority)?.status == 404)
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/comic/catalog", headers: valid, authority: authority) == nil)
        var foreignOrigin = valid; foreignOrigin["origin"] = "http://192.168.1.99:9876"
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/comic/progress", headers: foreignOrigin, authority: authority)?.status == 403)
    }
}

private func makeLocator(
    chapterIndex: Int,
    pageIndex: Int,
    fraction: Double,
    updatedAt: Date,
    bookID: String = "book",
    chapterURL rawChapterURL: String? = nil
) -> ComicReaderLocator {
    let chapterURL = rawChapterURL ?? "https://example.com/ch\(chapterIndex + 1)"
    return ComicReaderLocator(
        bookID: bookID,
        sourceID: "src",
        chapterID: chapterURL,
        chapterURL: chapterURL,
        chapterTitle: "第\(chapterIndex + 1)章",
        chapterIndex: chapterIndex,
        pageIndex: pageIndex,
        pageCount: 12,
        progressInPage: Float(fraction),
        mode: ComicReadingMode.scroll.rawValue,
        updatedAt: updatedAt
    )
}

private func makeGeneral(
    bookID: String,
    chapterURL: String,
    chapterTitle: String,
    offset: Double,
    updatedAt: Date,
    locator: ReaderLocator? = nil
) -> ReadingProgressEntry {
    ReadingProgressEntry(
        bookID: bookID,
        bookTitle: "在线测试书",
        author: "作者",
        coverURL: "",
        coverLocalPath: "",
        chapterURL: chapterURL,
        chapterTitle: chapterTitle,
        offset: offset,
        createdAt: updatedAt,
        updatedAt: updatedAt,
        locator: locator,
        isInBookshelf: true
    )
}
