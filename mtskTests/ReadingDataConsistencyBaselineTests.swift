import Combine
import Foundation
import XCTest
@testable import mtsk

/// B01 标准脱敏样本书库夹具：供数据一致性、备份恢复、阅读/听书同步与书架回归测试跨批次复用，绝不触碰真实用户库。
/// 覆盖六类基准样本：
/// - A (`onlineReadTextBook`)：已读在线文字书（在架、第 8 章非零进度、含扩展资料/目录摘要/书签/批注）
/// - B (`localIllustratedEPUB`)：本地含图 EPUB 样本（合法 64 位 SHA-256 ID、多章与插图资源定位）
/// - C (`localPDFSample`)：本地 PDF 样本（合法 64 位 SHA-256 ID、多页目录与当前页进度）
/// - D (`comicSample`)：在线漫画样本（公共在架进度 + 独立漫画页进度 + 结构化章节清单）
/// - E (`activeReadAloudBook`)：在线在听文字书（公共在架进度 + 独立听书 UTF-16 锚点进度）
/// - F (`unreadShelfBook`)：未读新入架书（首章零偏移、零百分比，验证已读与未读严格区分）
struct B01SampleLibraryFixture: Sendable {
    static let baseDate = Date(timeIntervalSince1970: 1_735_689_600)

    // MARK: - A: 已读在线文字书

    let onlineReadTextBook: ReadingProgressEntry
    let onlineReadTextExtra: BookExtraEntry
    let onlineReadTextCatalogSummary: BookshelfCatalogSummary
    let onlineReadTextBookmark: BookmarkEntry
    let onlineReadTextAnnotation: BookAnnotationEntry

    // MARK: - B & C: 本地含图 EPUB 与本地 PDF

    let localIllustratedEPUB: LocalBook
    let localIllustratedEPUBBookmark: BookmarkEntry
    let localPDFSample: LocalBook
    let localPDFAnnotation: BookAnnotationEntry

    // MARK: - D: 在线漫画样本

    let comicGeneralProgress: ReadingProgressEntry
    let comicLocator: ComicReaderLocator
    let comicManifest: ComicChapterManifest

    // MARK: - E: 在线在听文字书

    let activeReadAloudBook: ReadingProgressEntry
    let activeReadAloudProgress: ReadAloudProgressEntry

    // MARK: - F: 未读新入架书

    let unreadShelfBook: ReadingProgressEntry

    static func makeStandard() -> B01SampleLibraryFixture {
        let t0 = baseDate
        let bookAID = "sample-text::https://fixture.invalid/books/book-a"
        let bookAChapterURL = "https://fixture.invalid/books/book-a/ch-8"
        let bookALocator = ReaderLocator(
            bookID: bookAID,
            sourceID: "sample-text",
            chapterID: "ch-8",
            chapterURL: bookAChapterURL,
            chapterTitle: "第八章 夜雨孤灯",
            chapterIndex: 7,
            paragraphIndex: 12,
            textOffset: 420,
            scrollOffset: 0,
            pageIndex: 2,
            totalPages: 6,
            progressPercent: 0.42,
            fontSize: 18,
            lineHeight: 1.5,
            screenSize: ReaderScreenSize(width: 390, height: 844),
            readingMode: .paged,
            updatedAt: t0.addingTimeInterval(200)
        )
        let onlineReadTextBook = ReadingProgressEntry(
            bookID: bookAID,
            bookTitle: "样本甲·山河长卷",
            author: "脱敏作者甲",
            coverURL: "https://fixture.invalid/covers/book-a.jpg",
            coverLocalPath: "",
            chapterURL: bookAChapterURL,
            chapterTitle: "第八章 夜雨孤灯",
            offset: 0,
            createdAt: t0,
            updatedAt: t0.addingTimeInterval(200),
            locator: bookALocator,
            isInBookshelf: true
        )
        let onlineReadTextExtra = BookExtraEntry(
            bookID: bookAID,
            customCover: nil,
            customIntro: "样本甲自定义简介",
            groupID: "group-literature",
            stopUpdate: false,
            totalChapterNum: 64,
            lastCheckTime: t0.addingTimeInterval(200),
            customTag: "样本",
            extraJSON: nil
        )
        let onlineReadTextCatalogSummary = BookshelfCatalogSummary(
            bookID: bookAID,
            sourceID: "sample-text",
            cacheChapterListURL: "https://fixture.invalid/books/book-a/toc",
            cacheFetchedAt: t0.addingTimeInterval(180).timeIntervalSince1970,
            chapterCount: 64,
            latestChapterTitle: "第六十四章 终章",
            catalogURL: "https://fixture.invalid/books/book-a/toc"
        )
        let onlineReadTextBookmark = BookmarkEntry(
            bookID: bookAID,
            bookTitle: onlineReadTextBook.bookTitle,
            chapterURL: bookAChapterURL,
            chapterTitle: onlineReadTextBook.chapterTitle,
            pageIndex: 2,
            createdAt: t0.addingTimeInterval(190),
            updatedAt: t0.addingTimeInterval(190),
            anchor: BookmarkContentAnchor(
                utf16Offset: 420,
                quote: "窗外雨声渐密，灯花轻落。",
                prefix: "他合上旧卷，",
                suffix: "远处更鼓三声。"
            )
        )
        let onlineReadTextAnnotation = BookAnnotationEntry(
            id: "fixture-annotation-book-a",
            bookID: bookAID,
            sourceID: "sample-text",
            chapterID: "ch-8",
            chapterURL: bookAChapterURL,
            chapterTitle: onlineReadTextBook.chapterTitle,
            chapterIndex: 7,
            utf16Location: 420,
            utf16Length: 12,
            quoteText: "窗外雨声渐密，灯花轻落。",
            prefixContext: "他合上旧卷，",
            suffixContext: "远处更鼓三声。",
            style: .wave,
            color: .terracotta,
            noteText: "样本甲批注",
            createdAt: t0.addingTimeInterval(195),
            updatedAt: t0.addingTimeInterval(195)
        )

        let epubID = String(repeating: "b", count: 64)
        let epubChapters = [
            LocalBook.Chapter(path: "OEBPS/ch1.xhtml", title: "第一章 启程"),
            LocalBook.Chapter(path: "OEBPS/ch2-illus.xhtml", title: "第二章 插图卷"),
            LocalBook.Chapter(path: "OEBPS/ch3.xhtml", title: "第三章 归途")
        ]
        let localIllustratedEPUB = LocalBook(
            id: epubID,
            title: "样本乙·插图本纪行",
            author: "脱敏作者乙",
            format: .epub,
            chapters: epubChapters,
            navigation: epubChapters,
            epubCatalogVersion: 2,
            coverPath: "OEBPS/images/cover.jpg",
            introduction: "含内嵌插图章节的本地 EPUB 样本",
            tags: ["EPUB", "插图"],
            importedAt: t0,
            chapterIndex: 1,
            progression: 0.35,
            lastReadAt: t0.addingTimeInterval(240),
            lastResourcePath: "OEBPS/ch2-illus.xhtml",
            textOffset: 168,
            groupID: "group-local"
        )
        let localEPUBReadAloudID = LocalBookReadAloudSource.bookID(for: localIllustratedEPUB)
        let localIllustratedEPUBBookmark = BookmarkEntry(
            bookID: localEPUBReadAloudID,
            bookTitle: localIllustratedEPUB.title,
            chapterURL: "OEBPS/ch2-illus.xhtml",
            chapterTitle: "第二章 插图卷",
            pageIndex: 1,
            createdAt: t0.addingTimeInterval(240),
            updatedAt: t0.addingTimeInterval(240),
            anchor: BookmarkContentAnchor(utf16Offset: 168, quote: "插图页题记", prefix: "", suffix: "")
        )

        let pdfID = String(repeating: "c", count: 64)
        let pdfPages = (1...10).map { page in
            LocalBook.Chapter(path: "page-\(page)", title: "第 \(page) 页")
        }
        let localPDFSample = LocalBook(
            id: pdfID,
            title: "样本丙·版式手册",
            author: "脱敏作者丙",
            format: .pdf,
            chapters: pdfPages,
            navigation: [
                LocalBook.Chapter(path: "page-1", title: "封面与目录"),
                LocalBook.Chapter(path: "page-4", title: "正文第一节")
            ],
            coverPath: nil,
            introduction: "本地 PDF 多页基准样本",
            tags: ["PDF"],
            importedAt: t0,
            chapterIndex: 3,
            progression: 0,
            lastReadAt: t0.addingTimeInterval(260),
            lastResourcePath: "page-4"
        )
        let localPDFReadAloudID = LocalBookReadAloudSource.bookID(for: localPDFSample)
        let localPDFAnnotation = BookAnnotationEntry(
            id: "fixture-annotation-local-pdf",
            bookID: localPDFReadAloudID,
            sourceID: "local",
            chapterID: "page-4",
            chapterURL: "page-4",
            chapterTitle: "第 4 页",
            chapterIndex: 3,
            utf16Location: 10,
            utf16Length: 6,
            quoteText: "版式基准段落",
            noteText: "PDF 批注",
            createdAt: t0.addingTimeInterval(260),
            updatedAt: t0.addingTimeInterval(260)
        )

        let comicBookID = "sample-comic::https://fixture.invalid/comics/book-d"
        let comicChapterURL = "https://fixture.invalid/comics/book-d/ep-3"
        let comicGeneralProgress = ReadingProgressEntry(
            bookID: comicBookID,
            bookTitle: "样本丁·墨线绘卷",
            author: "脱敏作者丁",
            coverURL: "https://fixture.invalid/covers/book-d.jpg",
            coverLocalPath: "",
            chapterURL: comicChapterURL,
            chapterTitle: "第 3 话 破晓",
            offset: 0,
            createdAt: t0,
            updatedAt: t0.addingTimeInterval(300),
            locator: ReaderLocator.legacy(
                bookID: comicBookID,
                sourceID: "sample-comic",
                chapterID: "ep-3",
                chapterURL: comicChapterURL,
                chapterTitle: "第 3 话 破晓",
                chapterIndex: 2,
                offset: 0,
                updatedAt: t0.addingTimeInterval(300)
            ),
            isInBookshelf: true
        )
        let comicLocator = ComicReaderLocator(
            bookID: comicBookID,
            sourceID: "sample-comic",
            chapterID: "ep-3",
            chapterURL: comicChapterURL,
            chapterTitle: "第 3 话 破晓",
            chapterIndex: 2,
            pageIndex: 4,
            pageCount: 12,
            progressInPage: 0.25,
            mode: ComicReadingMode.scroll.rawValue,
            updatedAt: t0.addingTimeInterval(300)
        )
        let comicManifest = ComicChapterManifest(
            bookID: comicBookID,
            sourceID: "sample-comic",
            chapterID: "ep-3",
            chapterURL: comicChapterURL,
            chapterIndex: 2,
            title: "第 3 话 破晓",
            revision: "rev-d-ep3",
            pages: [
                ComicPage(
                    pageID: "p0",
                    pageIndex: 0,
                    resource: ComicImageResource(
                        originalReference: "https://fixture.invalid/comics/book-d/ep-3/0.jpg",
                        resolvedURL: "https://fixture.invalid/comics/book-d/ep-3/0.jpg",
                        hasRequestOptions: false,
                        isDataURL: false
                    )
                )
            ],
            fetchedAt: t0.addingTimeInterval(295)
        )

        let audioTextBookID = "sample-text::https://fixture.invalid/books/book-e"
        let audioChapterURL = "https://fixture.invalid/books/book-e/ch-5"
        let activeReadAloudBook = ReadingProgressEntry(
            bookID: audioTextBookID,
            bookTitle: "样本戊·听风录",
            author: "脱敏作者戊",
            coverURL: "https://fixture.invalid/covers/book-e.jpg",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/book-e/ch-4",
            chapterTitle: "第四章 松涛",
            offset: 0,
            createdAt: t0,
            updatedAt: t0.addingTimeInterval(100),
            locator: ReaderLocator(
                bookID: audioTextBookID,
                sourceID: "sample-text",
                chapterID: "ch-4",
                chapterURL: "https://fixture.invalid/books/book-e/ch-4",
                chapterTitle: "第四章 松涛",
                chapterIndex: 3,
                paragraphIndex: 2,
                textOffset: 90,
                scrollOffset: 0,
                pageIndex: 0,
                totalPages: 4,
                progressPercent: 0.15,
                fontSize: 18,
                lineHeight: 1.5,
                screenSize: ReaderScreenSize(width: 390, height: 844),
                readingMode: .paged,
                updatedAt: t0.addingTimeInterval(100)
            ),
            isInBookshelf: true
        )
        let activeReadAloudProgress = ReadAloudProgressEntry(
            bookID: audioTextBookID,
            sourceID: "sample-text",
            chapterID: "ch-5",
            chapterURL: audioChapterURL,
            chapterTitle: "第五章 听泉",
            chapterIndex: 4,
            textOffset: 540,
            cueID: "cue-14",
            anchorText: "山泉自石上流过，清泠可辨。",
            anchorPrefix: "行至半山，",
            chapterLength: 1_800,
            updatedAt: t0.addingTimeInterval(320)
        )

        let unreadBookID = "sample-text::https://fixture.invalid/books/book-f"
        let unreadChapterURL = "https://fixture.invalid/books/book-f/ch-1"
        let unreadShelfBook = ReadingProgressEntry(
            bookID: unreadBookID,
            bookTitle: "样本己·未启之卷",
            author: "脱敏作者己",
            coverURL: "https://fixture.invalid/covers/book-f.jpg",
            coverLocalPath: "",
            chapterURL: unreadChapterURL,
            chapterTitle: "第一章 序",
            offset: 0,
            createdAt: t0.addingTimeInterval(50),
            updatedAt: t0.addingTimeInterval(50),
            locator: ReaderLocator.legacy(
                bookID: unreadBookID,
                sourceID: "sample-text",
                chapterID: "ch-1",
                chapterURL: unreadChapterURL,
                chapterTitle: "第一章 序",
                chapterIndex: 0,
                offset: 0,
                updatedAt: t0.addingTimeInterval(50)
            ),
            isInBookshelf: true
        )

        return B01SampleLibraryFixture(
            onlineReadTextBook: onlineReadTextBook,
            onlineReadTextExtra: onlineReadTextExtra,
            onlineReadTextCatalogSummary: onlineReadTextCatalogSummary,
            onlineReadTextBookmark: onlineReadTextBookmark,
            onlineReadTextAnnotation: onlineReadTextAnnotation,
            localIllustratedEPUB: localIllustratedEPUB,
            localIllustratedEPUBBookmark: localIllustratedEPUBBookmark,
            localPDFSample: localPDFSample,
            localPDFAnnotation: localPDFAnnotation,
            comicGeneralProgress: comicGeneralProgress,
            comicLocator: comicLocator,
            comicManifest: comicManifest,
            activeReadAloudBook: activeReadAloudBook,
            activeReadAloudProgress: activeReadAloudProgress,
            unreadShelfBook: unreadShelfBook
        )
    }

    func seedIntoSQLite(database: Database) async throws {
        let progressRepo = SQLiteProgressRepository(database: database)
        let extraRepo = SQLiteBookExtraRepository(database: database)
        let cacheRepo = SQLiteCacheRepository(database: database)
        let bookmarkRepo = SQLiteBookmarkRepository(database: database)
        let annotationRepo = SQLiteBookAnnotationRepository(database: database)
        let comicProgressRepo = SQLiteComicReadingProgressRepository(database: database)
        let comicManifestRepo = SQLiteComicManifestRepository(database: database)
        let readAloudRepo = SQLiteReadAloudProgressRepository(database: database)

        try await progressRepo.save(onlineReadTextBook)
        try await extraRepo.save(onlineReadTextExtra)
        try await cacheRepo.saveBookshelfCatalogSummary(onlineReadTextCatalogSummary)
        try await bookmarkRepo.save(onlineReadTextBookmark)
        try await annotationRepo.save(onlineReadTextAnnotation)

        try await bookmarkRepo.save(localIllustratedEPUBBookmark)
        try await annotationRepo.save(localPDFAnnotation)

        _ = try await comicProgressRepo.saveAtomic(locator: comicLocator, generalProgress: comicGeneralProgress)
        try await comicManifestRepo.save(comicManifest)

        try await progressRepo.save(activeReadAloudBook)
        try await readAloudRepo.save(activeReadAloudProgress)

        try await progressRepo.save(unreadShelfBook)
    }
}

/// 路线 A（B01 → B02 → B07 / B08 / B14）数据访问一致性与并发不变量回归测试。
/// 全部用例运行于隔离临时 SQLite 文件，不触碰真实用户库。
final class ReadingDataConsistencyBaselineTests: XCTestCase {

    // MARK: - B01: 样本库确定性与多介质覆盖基线

    func testB01SampleLibraryFixtureDeterminismAndMediaCoverage() async throws {
        let first = B01SampleLibraryFixture.makeStandard()
        let second = B01SampleLibraryFixture.makeStandard()
        XCTAssertEqual(first.onlineReadTextBook, second.onlineReadTextBook)
        XCTAssertEqual(first.localIllustratedEPUB, second.localIllustratedEPUB)
        XCTAssertEqual(first.localPDFSample, second.localPDFSample)
        XCTAssertEqual(first.comicLocator, second.comicLocator)
        XCTAssertEqual(first.activeReadAloudProgress, second.activeReadAloudProgress)
        XCTAssertEqual(first.unreadShelfBook, second.unreadShelfBook)

        XCTAssertTrue(LocalBook.isValidID(first.localIllustratedEPUB.id))
        XCTAssertTrue(LocalBook.isValidID(first.localPDFSample.id))
        XCTAssertGreaterThan(first.localIllustratedEPUB.storedWholeBookProgress, 0)
        XCTAssertEqual(first.localPDFSample.storedWholeBookProgress, 3.0 / 9.0, accuracy: 0.0001)
        XCTAssertEqual(first.unreadShelfBook.locator?.chapterIndex, 0)
        XCTAssertEqual(first.unreadShelfBook.locator?.textOffset, 0)
        XCTAssertEqual(first.unreadShelfBook.locator?.progressPercent, 0)

        let (database, cleanup) = try makeTempDatabase(prefix: "b01-fixture")
        defer { cleanup() }

        try await first.seedIntoSQLite(database: database)

        let progressRepo = SQLiteProgressRepository(database: database)
        let snapshots = try await progressRepo.fetchBookshelfProgress(limit: 20)
        XCTAssertEqual(snapshots.count, 4, "A/D/E/F 四本在线样本均应在架")
        let snapA = try XCTUnwrap(snapshots.first { $0.entry.bookID == first.onlineReadTextBook.bookID })
        XCTAssertEqual(snapA.groupID, "group-literature")
        XCTAssertEqual(snapA.catalogSummary?.chapterCount, 64)
        let snapD = try XCTUnwrap(snapshots.first { $0.entry.bookID == first.comicGeneralProgress.bookID })
        XCTAssertEqual(snapD.comic?.pageIndex, 4)
        XCTAssertEqual(snapD.comic?.pageCount, 12)

        await database.closeForAppReset()
    }

    // MARK: - B02 + B07: 试读后入架单事务回读保进度与分组意图原子性

    func testB02AndB07PromoteToBookshelfPreservesNewerTrialProgressAndAppliesGroupIntentAtomically() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "b07-promote")
        defer { cleanup() }

        let didSaveCounter = LockedCounter()
        let activeGroupBox = LockedStringBox("group-active")
        let progressRepo = SQLiteProgressRepository(
            database: database,
            didSave: { didSaveCounter.increment() },
            activeGroupIDProvider: { activeGroupBox.value }
        )
        let extraRepo = SQLiteBookExtraRepository(database: database)

        let t100 = Date(timeIntervalSince1970: 1_736_000_100)
        let t200 = Date(timeIntervalSince1970: 1_736_000_200)
        let bookID = "src::https://fixture.invalid/books/trial-to-shelf"

        // 1. 先落库 t=200 的试读记录（未在架，已读到第 8 章 textOffset=420）
        let trialLocator = ReaderLocator(
            bookID: bookID,
            sourceID: "src",
            chapterID: "ch-8",
            chapterURL: "https://fixture.invalid/books/trial-to-shelf/ch-8",
            chapterTitle: "第八章 试读深处",
            chapterIndex: 7,
            paragraphIndex: 5,
            textOffset: 420,
            scrollOffset: 0,
            pageIndex: 1,
            totalPages: 4,
            progressPercent: 0.5,
            fontSize: 18,
            lineHeight: 1.5,
            screenSize: ReaderScreenSize(width: 390, height: 844),
            readingMode: .paged,
            updatedAt: t200
        )
        try await progressRepo.save(ReadingProgressEntry(
            bookID: bookID,
            bookTitle: "试读书",
            author: "作者",
            coverURL: "https://fixture.invalid/covers/trial.jpg",
            coverLocalPath: "",
            chapterURL: trialLocator.chapterURL,
            chapterTitle: trialLocator.chapterTitle,
            offset: 0,
            createdAt: t100,
            updatedAt: t200,
            locator: trialLocator,
            isInBookshelf: false
        ))
        XCTAssertEqual(didSaveCounter.value, 1)
        let extraBeforePromote = try await extraRepo.fetch(bookID: bookID)
        XCTAssertNil(extraBeforePromote, "试读记录不得产生隐式分组")

        // 2. 详情页在 t=100 采样并异步缓存好封面后发起入架到指定分组 group-scifi：
        //    必须保留 t=200 的第 8 章 / textOffset=420，同时把 in_bookshelf 翻为 true、回填本地封面并写入分组。
        let staleSeed = BookshelfPromotionSeed(
            bookID: bookID,
            bookTitle: "试读书",
            author: "作者",
            coverURL: "https://fixture.invalid/covers/trial.jpg",
            coverLocalPath: "cached/trial-cover.jpg",
            initialChapterURL: "https://fixture.invalid/books/trial-to-shelf/ch-1",
            initialChapterTitle: "第一章 起始",
            initialOffset: 0,
            initialLocator: ReaderLocator.legacy(
                bookID: bookID,
                sourceID: "src",
                chapterID: "ch-1",
                chapterURL: "https://fixture.invalid/books/trial-to-shelf/ch-1",
                chapterTitle: "第一章 起始",
                chapterIndex: 0,
                offset: 0,
                updatedAt: t100
            ),
            requestedAt: t100
        )
        let customPromote = try await progressRepo.promoteToBookshelf(
            staleSeed,
            groupIntent: .custom("group-scifi"),
            ensureBookExtra: true
        )
        XCTAssertFalse(customPromote.wasAlreadyInBookshelf)
        XCTAssertTrue(customPromote.didPersist)
        XCTAssertEqual(didSaveCounter.value, 2)

        let storedAfterCustom = try XCTUnwrap(try await progressRepo.fetch(bookID: bookID))
        XCTAssertTrue(storedAfterCustom.isInBookshelf)
        XCTAssertEqual(storedAfterCustom.updatedAt, t200)
        XCTAssertEqual(storedAfterCustom.chapterURL, trialLocator.chapterURL)
        XCTAssertEqual(storedAfterCustom.locator?.textOffset, 420)
        XCTAssertEqual(storedAfterCustom.coverLocalPath, "cached/trial-cover.jpg")
        let extraAfterCustom = try XCTUnwrap(try await extraRepo.fetch(bookID: bookID))
        XCTAssertEqual(extraAfterCustom.groupID, "group-scifi")
        XCTAssertEqual(extraAfterCustom.lastCheckTime, t100)

        // 3. 明确指定放入默认主书架（.primary）：清空 group_id = nil，仍不倒退阅读进度。
        _ = try await progressRepo.promoteToBookshelf(
            staleSeed,
            groupIntent: .primary,
            ensureBookExtra: false
        )
        let extraAfterPrimary = try XCTUnwrap(try await extraRepo.fetch(bookID: bookID))
        XCTAssertNil(extraAfterPrimary.groupID, ".primary 必须清空自定义分组")
        let storedAfterPrimary = try XCTUnwrap(try await progressRepo.fetch(bookID: bookID))
        XCTAssertEqual(storedAfterPrimary.locator?.textOffset, 420)

        // 4. 旧接口 saveToBookshelf(staleEntryAt100, groupID: "group-history") 面对更新试读行时：
        //    绝不留下 (200, in_bookshelf=0, group="group-history") 撕裂态。
        let legacyBookID = "src::https://fixture.invalid/books/legacy-save-to-shelf"
        try await progressRepo.save(ReadingProgressEntry(
            bookID: legacyBookID,
            bookTitle: "旧接口入架书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/legacy-save-to-shelf/ch-6",
            chapterTitle: "第六章",
            offset: 128,
            createdAt: t100,
            updatedAt: t200,
            locator: nil,
            isInBookshelf: false
        ))
        try await progressRepo.saveToBookshelf(ReadingProgressEntry(
            bookID: legacyBookID,
            bookTitle: "旧接口入架书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/legacy-save-to-shelf/ch-1",
            chapterTitle: "第一章",
            offset: 0,
            createdAt: t100,
            updatedAt: t100,
            locator: nil,
            isInBookshelf: true
        ), groupID: "group-history")

        let legacyStored = try XCTUnwrap(try await progressRepo.fetch(bookID: legacyBookID))
        XCTAssertTrue(legacyStored.isInBookshelf, "saveToBookshelf 不得漏翻 in_bookshelf")
        XCTAssertEqual(legacyStored.chapterURL, "https://fixture.invalid/books/legacy-save-to-shelf/ch-6")
        XCTAssertEqual(legacyStored.offset, 128)
        let legacyExtra = try await extraRepo.fetch(bookID: legacyBookID)
        XCTAssertEqual(legacyExtra?.groupID, "group-history")

        // 5. PromoteBookToBookshelfUseCase：首次入架继承活动组，已在架书籍重复调用（如听书切章）零写库、不改原分组。
        let promoteUseCase = PromoteBookToBookshelfUseCase(
            progressRepository: progressRepo,
            activeGroupIDProvider: { activeGroupBox.value }
        )
        let autoBookID = "src::https://fixture.invalid/books/auto-listen"
        _ = try await promoteUseCase.execute(
            bookID: autoBookID,
            bookTitle: "听书自动入架",
            author: "作者",
            coverURL: "",
            coverLocalPath: nil,
            listenChapterURL: "https://fixture.invalid/books/auto-listen/ch-1",
            listenChapterTitle: "第一章",
            sourceID: "src",
            updatedAt: t100
        )
        let autoExtraFirst = try await extraRepo.fetch(bookID: autoBookID)
        XCTAssertEqual(autoExtraFirst?.groupID, "group-active")
        let savesBeforeRepeat = didSaveCounter.value

        activeGroupBox.value = "group-other"
        let repeated = try await promoteUseCase.execute(
            bookID: autoBookID,
            bookTitle: "听书自动入架",
            author: "作者",
            coverURL: "",
            coverLocalPath: nil,
            listenChapterURL: "https://fixture.invalid/books/auto-listen/ch-2",
            listenChapterTitle: "第二章",
            sourceID: "src",
            updatedAt: t200
        )
        XCTAssertEqual(didSaveCounter.value, savesBeforeRepeat, "已在架书籍重复触发自动入架不应写库或触发 didSave")
        XCTAssertEqual(repeated.chapterURL, "https://fixture.invalid/books/auto-listen/ch-1")
        let autoExtraAfterRepeat = try await extraRepo.fetch(bookID: autoBookID)
        XCTAssertEqual(autoExtraAfterRepeat?.groupID, "group-active", "已在架书籍不应被后续活动组覆盖原组")

        await database.closeForAppReset()
    }

    // MARK: - B02 + B07: 迟到普通 save 跳过幽灵分组与 didSave 副作用

    func testB02AndB07StaleNormalSaveSkipsSideEffectsAndPreventsGhostGroup() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "b07-stale-save")
        defer { cleanup() }

        let didSaveCounter = LockedCounter()
        let progressRepo = SQLiteProgressRepository(
            database: database,
            didSave: { didSaveCounter.increment() },
            activeGroupIDProvider: { "group-active" }
        )
        let extraRepo = SQLiteBookExtraRepository(database: database)

        let t100 = Date(timeIntervalSince1970: 1_736_010_100)
        let t200 = Date(timeIntervalSince1970: 1_736_010_200)
        let bookID = "src::https://fixture.invalid/books/stale-normal-save"

        // 先写入 t=200 的试读记录（in_bookshelf = false）
        let newerTrial = ReadingProgressEntry(
            bookID: bookID,
            bookTitle: "并发保存书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/stale-normal-save/ch-4",
            chapterTitle: "第四章",
            offset: 88,
            createdAt: t100,
            updatedAt: t200,
            locator: nil,
            isInBookshelf: false
        )
        let firstOutcome = try await progressRepo.saveReturningOutcome(newerTrial)
        XCTAssertEqual(firstOutcome, .saved(newerTrial))
        XCTAssertEqual(didSaveCounter.value, 1)

        // 迟到的 t=100 写入（即便携带 isInBookshelf = true）：条件写 0 行生效，必须返回 .skippedStale，
        // 不写 book_extra.group_id，也不触发 didSave。
        let staleShelfWrite = ReadingProgressEntry(
            bookID: bookID,
            bookTitle: "并发保存书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/stale-normal-save/ch-1",
            chapterTitle: "第一章",
            offset: 0,
            createdAt: t100,
            updatedAt: t100,
            locator: nil,
            isInBookshelf: true
        )
        let staleOutcome = try await progressRepo.saveReturningOutcome(staleShelfWrite)
        XCTAssertEqual(staleOutcome, .skippedStale(current: newerTrial))
        XCTAssertEqual(didSaveCounter.value, 1, "被条件写跳过的旧进度不得触发 didSave")
        let storedAfterStale = try XCTUnwrap(try await progressRepo.fetch(bookID: bookID))
        XCTAssertFalse(storedAfterStale.isInBookshelf)
        XCTAssertEqual(storedAfterStale.chapterURL, newerTrial.chapterURL)
        let ghostExtra = try await extraRepo.fetch(bookID: bookID)
        XCTAssertNil(ghostExtra, "迟到写入被跳过时不得在 book_extra 留下幽灵分组")

        // 同时间戳（t=200）正常入架保存：允许按 .local (>=) 落库并首次继承活动组。
        let equalTimestampShelfWrite = ReadingProgressEntry(
            bookID: bookID,
            bookTitle: "并发保存书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: newerTrial.chapterURL,
            chapterTitle: newerTrial.chapterTitle,
            offset: newerTrial.offset,
            createdAt: t100,
            updatedAt: t200,
            locator: nil,
            isInBookshelf: true
        )
        let validOutcome = try await progressRepo.saveReturningOutcome(equalTimestampShelfWrite)
        XCTAssertTrue(validOutcome.didPersist)
        XCTAssertEqual(didSaveCounter.value, 2)
        let validExtra = try await extraRepo.fetch(bookID: bookID)
        XCTAssertEqual(validExtra?.groupID, "group-active")

        await database.closeForAppReset()
    }

    // MARK: - B02 + B14: 听书进度单事务严格较新回写（拦截同秒竞态与换源错写）

    func testB02AndB14ReadAloudSyncAtomicStrictNewerTimestampAndSourceGuard() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "b14-tts-sync")
        defer { cleanup() }

        let didSaveCounter = LockedCounter()
        let progressRepo = SQLiteProgressRepository(
            database: database,
            didSave: { didSaveCounter.increment() }
        )
        let syncUseCase = SyncReadingProgressFromReadAloudUseCase(progressRepository: progressRepo)

        let t100 = Date(timeIntervalSince1970: 1_736_020_100)
        let t200 = Date(timeIntervalSince1970: 1_736_020_200)
        let t300 = Date(timeIntervalSince1970: 1_736_020_300)
        let bookID = "src-a::https://fixture.invalid/books/tts-race"

        func makeReadingEntry(sourceID: String, chapterIndex: Int, chapterSlug: String, textOffset: Int, updatedAt: Date) -> ReadingProgressEntry {
            let url = "https://fixture.invalid/books/tts-race/\(chapterSlug)"
            return ReadingProgressEntry(
                bookID: bookID,
                bookTitle: "听书同步测试书",
                author: "作者",
                coverURL: "",
                coverLocalPath: "",
                chapterURL: url,
                chapterTitle: "章节 \(chapterSlug)",
                offset: 0,
                createdAt: t100,
                updatedAt: updatedAt,
                locator: ReaderLocator(
                    bookID: bookID,
                    sourceID: sourceID,
                    chapterID: chapterSlug,
                    chapterURL: url,
                    chapterTitle: "章节 \(chapterSlug)",
                    chapterIndex: chapterIndex,
                    paragraphIndex: 0,
                    textOffset: textOffset,
                    scrollOffset: 0,
                    pageIndex: 0,
                    totalPages: 5,
                    progressPercent: 0.2,
                    fontSize: 19,
                    lineHeight: 1.6,
                    screenSize: ReaderScreenSize(width: 390, height: 844),
                    readingMode: .scroll,
                    updatedAt: updatedAt
                ),
                isInBookshelf: true
            )
        }

        // 1. 正常听书推进（t=100 -> t=200）：原子回写成功，保留原排版样式（fontSize/lineHeight/readingMode）。
        try await progressRepo.save(makeReadingEntry(
            sourceID: "src-a",
            chapterIndex: 1,
            chapterSlug: "ch-2",
            textOffset: 100,
            updatedAt: t100
        ))
        XCTAssertEqual(didSaveCounter.value, 1)

        let syncedNormal = try await syncUseCase.execute(ReadAloudProgressEntry(
            bookID: bookID,
            sourceID: "src-a",
            chapterID: "ch-3",
            chapterURL: "https://fixture.invalid/books/tts-race/ch-3",
            chapterTitle: "章节 ch-3",
            chapterIndex: 2,
            textOffset: 600,
            chapterLength: 1_200,
            updatedAt: t200
        ))
        XCTAssertTrue(syncedNormal)
        XCTAssertEqual(didSaveCounter.value, 2)
        let afterNormal = try XCTUnwrap(try await progressRepo.fetch(bookID: bookID))
        XCTAssertEqual(afterNormal.chapterURL, "https://fixture.invalid/books/tts-race/ch-3")
        XCTAssertEqual(afterNormal.locator?.textOffset, 600)
        XCTAssertEqual(afterNormal.locator?.progressPercent ?? 0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(afterNormal.locator?.fontSize, 19)
        XCTAssertEqual(afterNormal.locator?.readingMode, .scroll)

        // 2. 同秒竞态（阅读器已在 t=200 翻到 ch-4 textOffset=50，旧听书快照同样携带 t=200 试图写回 ch-3）：
        //    过去 fetch+save(.local >=) 会误覆盖同秒阅读进度；单事务严格 > 校验必须拒绝覆盖。
        try await progressRepo.save(makeReadingEntry(
            sourceID: "src-a",
            chapterIndex: 3,
            chapterSlug: "ch-4",
            textOffset: 50,
            updatedAt: t200
        ))
        let savesAfterReaderAt200 = didSaveCounter.value

        let equalTimestampSynced = try await syncUseCase.execute(ReadAloudProgressEntry(
            bookID: bookID,
            sourceID: "src-a",
            chapterID: "ch-3",
            chapterURL: "https://fixture.invalid/books/tts-race/ch-3",
            chapterTitle: "章节 ch-3",
            chapterIndex: 2,
            textOffset: 900,
            chapterLength: 1_200,
            updatedAt: t200
        ))
        XCTAssertFalse(equalTimestampSynced, "同时间戳听书快照不得覆盖用户刚保存的阅读进度")
        XCTAssertEqual(didSaveCounter.value, savesAfterReaderAt200)
        let preservedAt200 = try XCTUnwrap(try await progressRepo.fetch(bookID: bookID))
        XCTAssertEqual(preservedAt200.chapterURL, "https://fixture.invalid/books/tts-race/ch-4")
        XCTAssertEqual(preservedAt200.locator?.textOffset, 50)

        // 3. 阅读进度更新到 t=300 后，t=250 的旧听书回写被拒绝。
        try await progressRepo.save(makeReadingEntry(
            sourceID: "src-a",
            chapterIndex: 4,
            chapterSlug: "ch-5",
            textOffset: 80,
            updatedAt: t300
        ))
        let savesAfterReaderAt300 = didSaveCounter.value
        let olderSynced = try await syncUseCase.execute(ReadAloudProgressEntry(
            bookID: bookID,
            sourceID: "src-a",
            chapterID: "ch-3",
            chapterURL: "https://fixture.invalid/books/tts-race/ch-3",
            chapterTitle: "章节 ch-3",
            chapterIndex: 2,
            textOffset: 950,
            updatedAt: t200.addingTimeInterval(50)
        ))
        XCTAssertFalse(olderSynced)
        XCTAssertEqual(didSaveCounter.value, savesAfterReaderAt300)

        // 4. 换源后（库内 sourceID 为 src-b），旧源 src-a 的更晚听书进度（t=400）亦被拒绝。
        try await progressRepo.save(makeReadingEntry(
            sourceID: "src-b",
            chapterIndex: 4,
            chapterSlug: "ch-5-new",
            textOffset: 80,
            updatedAt: t300
        ))
        let savesAfterSwitch = didSaveCounter.value
        let mismatchedSourceSynced = try await syncUseCase.execute(ReadAloudProgressEntry(
            bookID: bookID,
            sourceID: "src-a",
            chapterID: "ch-6",
            chapterURL: "https://fixture.invalid/books/tts-race/ch-6",
            chapterTitle: "章节 ch-6",
            chapterIndex: 5,
            textOffset: 300,
            updatedAt: t300.addingTimeInterval(100)
        ))
        XCTAssertFalse(mismatchedSourceSynced, "换源前旧书源的听书快照不得写回新书源进度")
        XCTAssertEqual(didSaveCounter.value, savesAfterSwitch)

        await database.closeForAppReset()
    }

    // MARK: - B08: 在线书移出书架会话隔离时序、多表全清、墓碑防回魂与共享封面保护

    func testB08OnlineBookRemovalOrdersSessionAbandonClearsAllTablesBlocksResurrectionAndProtectsSharedCover() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "b08-online-remove")
        defer { cleanup() }

        let progressRepo = SQLiteProgressRepository(database: database)
        let extraRepo = SQLiteBookExtraRepository(database: database)
        let cacheRepo = SQLiteCacheRepository(database: database)
        let bookmarkRepo = SQLiteBookmarkRepository(database: database)
        let annotationRepo = SQLiteBookAnnotationRepository(database: database)
        let readAloudRepo = SQLiteReadAloudProgressRepository(database: database)
        let comicProgressRepo = SQLiteComicReadingProgressRepository(database: database)
        let comicManifestRepo = SQLiteComicManifestRepository(database: database)

        let events = LockedStringArray()
        let didRemoveCounter = LockedCounter()
        let baseRemovalRepo = SQLiteBookshelfRemovalRepository(
            database: database,
            didRemove: { didRemoveCounter.increment() }
        )
        let tracedRemovalRepo = TracedBookshelfRemovalRepository(base: baseRemovalRepo) { bookID in
            events.append("dbRemove:\(bookID)")
        }

        let sharedCoverName = "b08-shared-\(UUID().uuidString).jpg"
        let orphanCoverName = "b08-orphan-\(UUID().uuidString).jpg"
        try FileManager.default.createDirectory(at: BookCustomCoverFiles.root, withIntermediateDirectories: true)
        let sharedCoverURL = try XCTUnwrap(BookCustomCoverFiles.url(for: sharedCoverName))
        let orphanCoverURL = try XCTUnwrap(BookCustomCoverFiles.url(for: orphanCoverName))
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: sharedCoverURL)
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: orphanCoverURL)
        defer {
            try? FileManager.default.removeItem(at: sharedCoverURL)
            try? FileManager.default.removeItem(at: orphanCoverURL)
        }

        let now = Date(timeIntervalSince1970: 1_736_030_000)
        let targetBookID = "src::https://fixture.invalid/books/remove-target"
        let siblingBookID = "src-2::https://fixture.invalid/books/remove-sibling"
        let uniqueCoverBookID = "src::https://fixture.invalid/books/remove-orphan-cover"
        let chapterURL = "https://fixture.invalid/books/remove-target/ch-1"

        // 写入目标书的全部 8 张关联表数据（最后一张为墓碑表）
        let comicLocator = ComicReaderLocator(
            bookID: targetBookID,
            sourceID: "src",
            chapterID: "ch-1",
            chapterURL: chapterURL,
            chapterTitle: "第一章",
            chapterIndex: 0,
            pageIndex: 2,
            pageCount: 10,
            progressInPage: 0,
            mode: ComicReadingMode.page.rawValue,
            updatedAt: now
        )
        let targetGeneral = ReadingProgressEntry(
            bookID: targetBookID,
            bookTitle: "待删书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: chapterURL,
            chapterTitle: "第一章",
            offset: 0,
            createdAt: now,
            updatedAt: now,
            locator: nil,
            isInBookshelf: true
        )
        _ = try await comicProgressRepo.saveAtomic(locator: comicLocator, generalProgress: targetGeneral)
        try await comicManifestRepo.save(ComicChapterManifest(
            bookID: targetBookID,
            sourceID: "src",
            chapterID: "ch-1",
            chapterURL: chapterURL,
            chapterIndex: 0,
            title: "第一章",
            revision: "rev-1",
            pages: []
        ))
        try await extraRepo.save(BookExtraEntry(bookID: targetBookID, customCover: sharedCoverName, groupID: "g1"))
        try await cacheRepo.saveBookshelfCatalogSummary(BookshelfCatalogSummary(
            bookID: targetBookID,
            sourceID: "src",
            cacheChapterListURL: "https://fixture.invalid/books/remove-target/toc",
            cacheFetchedAt: now.timeIntervalSince1970,
            chapterCount: 12,
            latestChapterTitle: "第十二章",
            catalogURL: "https://fixture.invalid/books/remove-target/toc"
        ))
        try await bookmarkRepo.save(BookmarkEntry(
            bookID: targetBookID,
            bookTitle: "待删书",
            chapterURL: chapterURL,
            chapterTitle: "第一章",
            pageIndex: 0,
            createdAt: now,
            updatedAt: now
        ))
        try await annotationRepo.save(BookAnnotationEntry(
            bookID: targetBookID,
            chapterURL: chapterURL,
            chapterTitle: "第一章",
            utf16Location: 0,
            utf16Length: 4,
            quoteText: "测试批注"
        ))
        try await readAloudRepo.save(ReadAloudProgressEntry(
            bookID: targetBookID,
            sourceID: "src",
            chapterID: "ch-1",
            chapterURL: chapterURL,
            chapterTitle: "第一章",
            chapterIndex: 0,
            textOffset: 120,
            updatedAt: now
        ))

        // 另一本换源残留/兄弟记录共享 sharedCoverName；第三本书独占 orphanCoverName
        try await progressRepo.save(ReadingProgressEntry(
            bookID: siblingBookID,
            bookTitle: "共享封面兄弟书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: chapterURL,
            chapterTitle: "第一章",
            offset: 0,
            createdAt: now,
            updatedAt: now,
            locator: nil,
            isInBookshelf: true
        ))
        try await extraRepo.save(BookExtraEntry(bookID: siblingBookID, customCover: sharedCoverName))

        try await progressRepo.save(ReadingProgressEntry(
            bookID: uniqueCoverBookID,
            bookTitle: "独占封面书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: chapterURL,
            chapterTitle: "第一章",
            offset: 0,
            createdAt: now,
            updatedAt: now,
            locator: nil,
            isInBookshelf: true
        ))
        try await extraRepo.save(BookExtraEntry(bookID: uniqueCoverBookID, customCover: orphanCoverName))

        let removeUseCase = RemoveBookFromBookshelfUseCase(
            repository: tracedRemovalRepo,
            bookExtraRepository: extraRepo,
            comicProgressRepository: comicProgressRepo,
            abandonReadAloudSession: { bookID in
                events.append("abandon:\(bookID)")
            }
        )

        // 1. 删除目标书：会话隔离严格先于仓储事务删除，关联表全清，共享封面保留。
        try await removeUseCase.execute(bookID: targetBookID)
        XCTAssertEqual(events.values, ["abandon:\(targetBookID)", "dbRemove:\(targetBookID)"])
        XCTAssertEqual(didRemoveCounter.value, 1)

        let deletedProgress = try await progressRepo.fetch(bookID: targetBookID)
        let deletedExtra = try await extraRepo.fetch(bookID: targetBookID)
        let deletedSummary = try await cacheRepo.fetchBookshelfCatalogSummary(bookID: targetBookID)
        let deletedBookmarks = try await bookmarkRepo.fetch(bookID: targetBookID)
        let deletedAnnotations = try await annotationRepo.fetch(bookID: targetBookID)
        let deletedReadAloud = try await readAloudRepo.fetch(bookID: targetBookID)
        let deletedComicProgress = try await comicProgressRepo.fetch(bookID: targetBookID)
        let deletedComicManifest = try await comicManifestRepo.fetch(sourceID: "src", chapterURL: chapterURL, bookID: targetBookID)

        XCTAssertNil(deletedProgress)
        XCTAssertNil(deletedExtra)
        XCTAssertNil(deletedSummary)
        XCTAssertTrue(deletedBookmarks.isEmpty)
        XCTAssertTrue(deletedAnnotations.isEmpty)
        XCTAssertNil(deletedReadAloud)
        XCTAssertNil(deletedComicProgress)
        XCTAssertNil(deletedComicManifest)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedCoverURL.path), "仍被他书引用的自定义封面文件不得误删")

        // 2. 墓碑防回魂：删书事务提交后迟到的听书进度保存与听书回写阅读进度均被墓碑拦截。
        let lateListening = ReadAloudProgressEntry(
            bookID: targetBookID,
            sourceID: "src",
            chapterID: "ch-2",
            chapterURL: "https://fixture.invalid/books/remove-target/ch-2",
            chapterTitle: "第二章",
            chapterIndex: 1,
            textOffset: 360,
            updatedAt: now.addingTimeInterval(500)
        )
        try await readAloudRepo.save(lateListening)
        let resurrectedReadAloud = try await readAloudRepo.fetch(bookID: targetBookID)
        XCTAssertNil(resurrectedReadAloud, "墓碑生效期间迟到的听书保存必须被丢弃")

        let syncUseCase = SyncReadingProgressFromReadAloudUseCase(progressRepository: progressRepo)
        let lateSynced = try await syncUseCase.execute(lateListening)
        XCTAssertFalse(lateSynced, "墓碑生效期间迟到的听书回写不得复活阅读进度")

        // 显式 revive（新一轮起听）后才解除墓碑
        try await readAloudRepo.revive(bookID: targetBookID)
        try await readAloudRepo.save(lateListening)
        let revivedReadAloud = try await readAloudRepo.fetch(bookID: targetBookID)
        XCTAssertEqual(revivedReadAloud?.textOffset, 360)

        // 3. 删除独占封面书：无任何记录再引用时清理磁盘封面文件。
        try await removeUseCase.execute(bookID: uniqueCoverBookID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanCoverURL.path), "无引用的孤儿自定义封面文件应被清理")

        await database.closeForAppReset()
    }

    // MARK: - B08: 本地书删除主存储与附属表分离容错

    func testB08LocalBookRemovalSeparatesPrimaryStoreFromAuxiliaryCleanupAndReportsPartialFailure() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "b08-local-remove")
        defer { cleanup() }

        let readAloudRepo = SQLiteReadAloudProgressRepository(database: database)
        let baseBookmarkRepo = SQLiteBookmarkRepository(database: database)
        let failingBookmarkRepo = FailingBookmarkRemovalRepository(
            base: baseBookmarkRepo,
            injectedError: ReaderError.storageFailure("书签表锁冲突")
        )
        let annotationRepo = SQLiteBookAnnotationRepository(database: database)

        let now = Date(timeIntervalSince1970: 1_736_040_000)
        let localID = "local:" + String(repeating: "e", count: 64)
        try await readAloudRepo.save(ReadAloudProgressEntry(
            bookID: localID,
            sourceID: "local",
            chapterID: "ch-1",
            chapterURL: "ch-1",
            chapterTitle: "第一章",
            chapterIndex: 0,
            textOffset: 200,
            updatedAt: now
        ))
        try await baseBookmarkRepo.save(BookmarkEntry(
            bookID: localID,
            bookTitle: "本地测试书",
            chapterURL: "ch-1",
            chapterTitle: "第一章",
            pageIndex: 0,
            createdAt: now,
            updatedAt: now
        ))
        try await annotationRepo.save(BookAnnotationEntry(
            bookID: localID,
            chapterURL: "ch-1",
            chapterTitle: "第一章",
            utf16Location: 0,
            utf16Length: 4,
            quoteText: "本地批注"
        ))

        let events = LockedStringArray()
        let useCaseWithBookmarkFailure = RemoveLocalBookUseCase(
            readAloudProgressRepository: readAloudRepo,
            bookmarkRepository: failingBookmarkRepo,
            bookAnnotationRepository: annotationRepo,
            abandonReadAloudSession: { bookID in
                events.append("abandon:\(bookID)")
            }
        )

        // 1. 主存储（LocalBookLibrary）删除失败：绝不提前删光 SQLite 书签/批注/听书进度。
        let abortedOutcome = await useCaseWithBookmarkFailure.execute(localReadAloudBookID: localID) {
            events.append("libraryRemoveFailed")
            return false
        }
        XCTAssertEqual(abortedOutcome, LocalBookRemovalOutcome(removedFromLibrary: false, auxiliaryCleanupError: nil))
        XCTAssertEqual(events.values, ["abandon:\(localID)", "libraryRemoveFailed"])
        let preservedReadAloud = try await readAloudRepo.fetch(bookID: localID)
        let preservedBookmarks = try await baseBookmarkRepo.fetch(bookID: localID)
        let preservedAnnotations = try await annotationRepo.fetch(bookID: localID)
        XCTAssertNotNil(preservedReadAloud)
        XCTAssertEqual(preservedBookmarks.count, 1)
        XCTAssertEqual(preservedAnnotations.count, 1)

        // 2. 主存储删除成功，单张附属表（书签）抛错：
        //    其余附属表（听书墓碑+删除、批注删除）仍继续完成，且明确返回 auxiliaryCleanupError 绝不静默吞错。
        let partialOutcome = await useCaseWithBookmarkFailure.execute(localReadAloudBookID: localID) {
            events.append("libraryRemoveSucceeded")
            return true
        }
        XCTAssertTrue(partialOutcome.removedFromLibrary)
        XCTAssertTrue(partialOutcome.auxiliaryCleanupError?.contains("书签表锁冲突") == true)
        let cleanedReadAloud = try await readAloudRepo.fetch(bookID: localID)
        let cleanedAnnotations = try await annotationRepo.fetch(bookID: localID)
        let remainingBookmarks = try await baseBookmarkRepo.fetch(bookID: localID)
        XCTAssertNil(cleanedReadAloud, "书签表清理失败不应阻断听书进度清理")
        XCTAssertTrue(cleanedAnnotations.isEmpty, "书签表清理失败不应阻断批注清理")
        XCTAssertEqual(remainingBookmarks.count, 1)

        // 3. 故障恢复后对同一 ID 重试清理：幂等完成剩余书签删除，错误归零。
        await failingBookmarkRepo.setInjectedError(nil)
        let retryOutcome = await useCaseWithBookmarkFailure.execute(localReadAloudBookID: localID) {
            true
        }
        XCTAssertEqual(retryOutcome, LocalBookRemovalOutcome(removedFromLibrary: true, auxiliaryCleanupError: nil))
        let bookmarksAfterRetry = try await baseBookmarkRepo.fetch(bookID: localID)
        XCTAssertTrue(bookmarksAfterRetry.isEmpty)

        await database.closeForAppReset()
    }

    // MARK: - B09 (D02): 启动修复单事务归一化、目标冲突与并发更新守卫

    @MainActor
    func testB09ProgressRepairMigratesCleanLegacyIDAtomicallyAndGuardsConflictsAndConcurrentUpdates() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "b09-repair")
        defer { cleanup() }

        let didSaveCounter = LockedCounter()
        let progressRepo = SQLiteProgressRepository(
            database: database,
            didSave: { didSaveCounter.increment() }
        )
        let extraRepo = SQLiteBookExtraRepository(database: database)
        let cacheRepo = SQLiteCacheRepository(database: database)
        let bookmarkRepo = SQLiteBookmarkRepository(database: database)
        let annotationRepo = SQLiteBookAnnotationRepository(database: database)
        let readAloudRepo = SQLiteReadAloudProgressRepository(database: database)
        let comicProgressRepo = SQLiteComicReadingProgressRepository(database: database)
        let comicManifestRepo = SQLiteComicManifestRepository(database: database)

        let t100 = Date(timeIntervalSince1970: 1_736_050_100)
        let t200 = Date(timeIntervalSince1970: 1_736_050_200)

        // 1. 干净旧 ID 归一化迁移：单事务同步迁移 reading_progress 与全部 7 张关联表并删除旧键。
        let oldCleanID = "src::https://fixture.invalid/books/clean\nhttps://fixture.invalid/extra"
        let newCleanID = "src::https://fixture.invalid/books/clean"
        let chapterURL = "https://fixture.invalid/books/clean/ch-1"
        let oldEntry = ReadingProgressEntry(
            bookID: oldCleanID,
            bookTitle: "待迁移书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: chapterURL,
            chapterTitle: "第一章",
            offset: 24,
            createdAt: t100,
            updatedAt: t100,
            locator: nil,
            isInBookshelf: true
        )
        let comicLocator = ComicReaderLocator(
            bookID: oldCleanID,
            sourceID: "src",
            chapterID: "ch-1",
            chapterURL: chapterURL,
            chapterTitle: "第一章",
            chapterIndex: 0,
            pageIndex: 3,
            pageCount: 10,
            progressInPage: 0.4,
            mode: ComicReadingMode.scroll.rawValue,
            updatedAt: t100
        )
        _ = try await comicProgressRepo.saveAtomic(locator: comicLocator, generalProgress: oldEntry)
        try await comicManifestRepo.save(ComicChapterManifest(
            bookID: oldCleanID,
            sourceID: "src",
            chapterID: "ch-1",
            chapterURL: chapterURL,
            chapterIndex: 0,
            title: "第一章",
            revision: "rev-clean",
            pages: []
        ))
        try await extraRepo.save(BookExtraEntry(bookID: oldCleanID, groupID: "group-legacy"))
        try await cacheRepo.saveBookshelfCatalogSummary(BookshelfCatalogSummary(
            bookID: oldCleanID,
            sourceID: "src",
            cacheChapterListURL: "https://fixture.invalid/books/clean/toc",
            cacheFetchedAt: t100.timeIntervalSince1970,
            chapterCount: 20,
            latestChapterTitle: "第二十章",
            catalogURL: "https://fixture.invalid/books/clean/toc"
        ))
        try await bookmarkRepo.save(BookmarkEntry(
            bookID: oldCleanID,
            bookTitle: "待迁移书",
            chapterURL: chapterURL,
            chapterTitle: "第一章",
            pageIndex: 0,
            createdAt: t100,
            updatedAt: t100
        ))
        try await annotationRepo.save(BookAnnotationEntry(
            bookID: oldCleanID,
            chapterURL: chapterURL,
            chapterTitle: "第一章",
            utf16Location: 0,
            utf16Length: 4,
            quoteText: "迁移批注"
        ))
        try await readAloudRepo.save(ReadAloudProgressEntry(
            bookID: oldCleanID,
            sourceID: "src",
            chapterID: "ch-1",
            chapterURL: chapterURL,
            chapterTitle: "第一章",
            chapterIndex: 0,
            textOffset: 88,
            updatedAt: t100
        ))

        let repairedClean = try XCTUnwrap(ReadingDataHealth.sanitizedProgressEntry(for: oldEntry))
        XCTAssertEqual(repairedClean.bookID, newCleanID)
        let cleanOutcome = try await progressRepo.applyProgressRepair(
            originalBookID: oldCleanID,
            expectedOriginalUpdatedAt: oldEntry.updatedAt,
            repaired: repairedClean
        )
        XCTAssertEqual(cleanOutcome, .repaired(repairedClean))
        let oldAfterClean = try await progressRepo.fetch(bookID: oldCleanID)
        let newAfterClean = try await progressRepo.fetch(bookID: newCleanID)
        let migratedExtra = try await extraRepo.fetch(bookID: newCleanID)
        let migratedComic = try await comicProgressRepo.fetch(bookID: newCleanID)
        let migratedManifest = try await comicManifestRepo.fetch(sourceID: "src", chapterURL: chapterURL, bookID: newCleanID)
        let migratedSummary = try await cacheRepo.fetchBookshelfCatalogSummary(bookID: newCleanID)
        let migratedBookmarks = try await bookmarkRepo.fetch(bookID: newCleanID)
        let migratedAnnotations = try await annotationRepo.fetch(bookID: newCleanID)
        let migratedReadAloud = try await readAloudRepo.fetch(bookID: newCleanID)
        XCTAssertNil(oldAfterClean)
        XCTAssertEqual(newAfterClean?.bookID, newCleanID)
        XCTAssertEqual(migratedExtra?.groupID, "group-legacy")
        XCTAssertEqual(migratedComic?.pageIndex, 3)
        XCTAssertEqual(migratedManifest?.bookID, newCleanID)
        XCTAssertEqual(migratedManifest?.revision, "rev-clean")
        XCTAssertEqual(migratedSummary?.chapterCount, 20)
        XCTAssertEqual(migratedBookmarks.count, 1)
        let migratedBookmarkExists = try await bookmarkRepo.exists(bookID: newCleanID, chapterURL: chapterURL)
        XCTAssertTrue(migratedBookmarkExists, "迁移后的书签主键 id 必须同步重建，供 exists/remove 命中")
        XCTAssertEqual(migratedAnnotations.count, 1)
        XCTAssertEqual(migratedReadAloud?.textOffset, 88)

        // 2. 目标冲突守卫：目标已存在 book_extra（即使无进度行）或已存在更新进度行时，均不得误删旧键或覆盖目标。
        let oldExtraConflictID = "src::https://fixture.invalid/books/extra-conflict\nline2"
        let targetExtraConflictID = "src::https://fixture.invalid/books/extra-conflict"
        let oldExtraConflictEntry = ReadingProgressEntry(
            bookID: oldExtraConflictID,
            bookTitle: "分组冲突书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/extra-conflict/ch-1",
            chapterTitle: "第一章",
            offset: 10,
            createdAt: t100,
            updatedAt: t100,
            locator: nil,
            isInBookshelf: true
        )
        try await progressRepo.save(oldExtraConflictEntry)
        try await extraRepo.save(BookExtraEntry(bookID: targetExtraConflictID, groupID: "group-existing"))
        let savesBeforeConflict = didSaveCounter.value

        let repairedConflict = try XCTUnwrap(ReadingDataHealth.sanitizedProgressEntry(for: oldExtraConflictEntry))
        let conflictOutcome = try await progressRepo.applyProgressRepair(
            originalBookID: oldExtraConflictID,
            expectedOriginalUpdatedAt: t100,
            repaired: repairedConflict
        )
        XCTAssertEqual(conflictOutcome, .skippedTargetConflict(targetBookID: targetExtraConflictID))
        XCTAssertEqual(didSaveCounter.value, savesBeforeConflict)
        let preservedOldConflict = try await progressRepo.fetch(bookID: oldExtraConflictID)
        let preservedTargetExtra = try await extraRepo.fetch(bookID: targetExtraConflictID)
        XCTAssertNotNil(preservedOldConflict, "目标冲突时不得删除旧记录")
        XCTAssertEqual(preservedTargetExtra?.groupID, "group-existing")

        // 3. 并发更新守卫：扫描后原记录被用户推进到 t=200，迟到的修复提交必须跳过且保留 t=200。
        let concurrentID = "src::https://fixture.invalid/books/concurrent\nline2"
        let scannedAt100 = ReadingProgressEntry(
            bookID: concurrentID,
            bookTitle: "并发修复书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/concurrent/ch-1",
            chapterTitle: "第一章",
            offset: 0,
            createdAt: t100,
            updatedAt: t100,
            locator: nil,
            isInBookshelf: true
        )
        let updatedAt200 = ReadingProgressEntry(
            bookID: concurrentID,
            bookTitle: "并发修复书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/concurrent/ch-5",
            chapterTitle: "第五章",
            offset: 66,
            createdAt: t100,
            updatedAt: t200,
            locator: nil,
            isInBookshelf: true
        )
        try await progressRepo.save(updatedAt200)
        let savesBeforeConcurrent = didSaveCounter.value
        let repairedFrom100 = try XCTUnwrap(ReadingDataHealth.sanitizedProgressEntry(for: scannedAt100))
        let concurrentOutcome = try await progressRepo.applyProgressRepair(
            originalBookID: concurrentID,
            expectedOriginalUpdatedAt: t100,
            repaired: repairedFrom100
        )
        XCTAssertEqual(concurrentOutcome, .skippedConcurrentUpdate)
        XCTAssertEqual(didSaveCounter.value, savesBeforeConcurrent)
        let preservedConcurrent = try XCTUnwrap(try await progressRepo.fetch(bookID: concurrentID))
        XCTAssertEqual(preservedConcurrent.chapterTitle, "第五章")
        XCTAssertEqual(preservedConcurrent.updatedAt, t200)

        // 4. 端到端 SanitizeReadingDataUseCase：干净旧 ID 迁移成功，目标已存在记录的冲突项保留双方且不虚增计数。
        let endToEndOld = "src::https://fixture.invalid/books/e2e\nline2"
        let endToEndNew = "src::https://fixture.invalid/books/e2e"
        try await progressRepo.save(ReadingProgressEntry(
            bookID: endToEndOld,
            bookTitle: "端到端修复书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/e2e/ch-1",
            chapterTitle: "第一章",
            offset: 0,
            createdAt: t100,
            updatedAt: t100,
            locator: nil,
            isInBookshelf: true
        ))
        let sanitizeUseCase = SanitizeReadingDataUseCase(
            cacheRepository: cacheRepo,
            progressRepository: progressRepo,
            logger: AppLogger()
        )
        // 当前库中还有 concurrentID（自身是脏 ID 且目标不存在）与 endToEndOld（干净），
        // 以及 oldExtraConflictID（目标有 book_extra 冲突）；因此应修复 2 条，跳过 1 条冲突。
        let repairedCount = await sanitizeUseCase.executeCriticalProgressRepairs()
        XCTAssertEqual(repairedCount, 2)
        let migratedE2E = try await progressRepo.fetch(bookID: endToEndNew)
        let stillKeptConflict = try await progressRepo.fetch(bookID: oldExtraConflictID)
        XCTAssertNotNil(migratedE2E)
        XCTAssertNotNil(stillKeptConflict)

        let unbounded = try await progressRepo.fetchAllUnbounded()
        XCTAssertEqual(unbounded.count, 4)

        await database.closeForAppReset()
    }

    // MARK: - B09 (D02): 选择性备份恢复提交时重读实时记录，防止恢复期间新增进度被旧快照覆盖

    @MainActor
    func testB09SelectiveBackupRestoreEvaluatesLiveRowAtCommitTimeAndProtectsNewerConcurrentProgress() async throws {
        let token = UUID().uuidString
        let suiteName = "B09SelectiveBackup.\(token)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let (database, cleanup) = try makeTempDatabase(prefix: "b09-backup-commit")
        defer { cleanup() }

        let didSaveCounter = LockedCounter()
        let baseProgressRepo = SQLiteProgressRepository(
            database: database,
            didSave: { didSaveCounter.increment() }
        )
        let sourceRepo = SQLiteSourceRepository(database: database)
        let t100 = Date(timeIntervalSince1970: 1_736_060_100)
        let t200 = Date(timeIntervalSince1970: 1_736_060_200)
        let t300 = Date(timeIntervalSince1970: 1_736_060_300)

        let bookProgressRaceID = "src::https://fixture.invalid/books/backup-progress-race"
        let bookShelfRaceID = "src::https://fixture.invalid/books/backup-shelf-race"

        // 预置初始进度 t=100（两本书恢复前快照均较旧）
        try await baseProgressRepo.save(ReadingProgressEntry(
            bookID: bookProgressRaceID,
            bookTitle: "进度竞态书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/backup-progress-race/ch-1",
            chapterTitle: "第一章",
            offset: 10,
            createdAt: t100,
            updatedAt: t100,
            locator: nil,
            isInBookshelf: true
        ))
        try await baseProgressRepo.save(ReadingProgressEntry(
            bookID: bookShelfRaceID,
            bookTitle: "书架竞态书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/backup-shelf-race/ch-1",
            chapterTitle: "第一章",
            offset: 5,
            createdAt: t100,
            updatedAt: t100,
            locator: nil,
            isInBookshelf: false
        ))

        // 在 loadOnlineEntries(fetchAll) 返回之后、恢复提交之前，模拟并发阅读推进两本书至 t=300。
        let hookedRepo = HookedSelectiveBackupProgressRepo(base: baseProgressRepo) {
            try await baseProgressRepo.save(ReadingProgressEntry(
                bookID: bookProgressRaceID,
                bookTitle: "进度竞态书",
                author: "作者",
                coverURL: "",
                coverLocalPath: "",
                chapterURL: "https://fixture.invalid/books/backup-progress-race/ch-5",
                chapterTitle: "第五章",
                offset: 777,
                createdAt: t100,
                updatedAt: t300,
                locator: nil,
                isInBookshelf: true
            ))
            try await baseProgressRepo.save(ReadingProgressEntry(
                bookID: bookShelfRaceID,
                bookTitle: "书架竞态书",
                author: "作者",
                coverURL: "",
                coverLocalPath: "",
                chapterURL: "https://fixture.invalid/books/backup-shelf-race/ch-6",
                chapterTitle: "第六章",
                offset: 900,
                createdAt: t100,
                updatedAt: t300,
                locator: nil,
                isInBookshelf: false
            ))
        }

        let writer = LocalBackupModuleWriter(
            sourceRepository: sourceRepo,
            progressRepository: hookedRepo,
            bookDataStore: nil,
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
            localLibrary: nil,
            userDefaults: defaults,
            appearanceLibrary: nil
        )

        var payload = LocalBackupArchivePayload()
        payload.bookshelf = BackupBookshelfPayload(
            onlineBooks: [
                BackupShelfBookRecord(
                    bookID: bookShelfRaceID,
                    bookTitle: "书架竞态书",
                    author: "作者",
                    coverURL: "https://fixture.invalid/covers/shelf-race.jpg",
                    createdAt: t100,
                    updatedAt: t100
                )
            ],
            onlineExtras: [],
            readingModeOverrideJSON: nil,
            localMetadata: []
        )
        payload.readingProgress = BackupReadingProgressPayload(
            online: [
                BackupOnlineProgressRecord(
                    bookID: bookProgressRaceID,
                    bookTitle: "进度竞态书",
                    author: "作者",
                    coverURL: "",
                    chapterURL: "https://fixture.invalid/books/backup-progress-race/ch-2",
                    chapterTitle: "第二章",
                    offset: 200,
                    createdAt: t100,
                    updatedAt: t200,
                    locator: nil
                )
            ],
            comic: [],
            local: []
        )
        let normalized = NormalizedLocalBackupData(payload: payload)
        let prepared = PreparedLocalBackupRestore(
            fileName: "b09-commit-time.mtskarchive",
            exportedAt: t200,
            sourceFormat: .archive,
            descriptors: LocalBackupRestorePlanBuilder.buildDescriptors(for: normalized),
            normalized: normalized
        )

        // 1. 首次恢复：
        //    - bookProgressRaceID：备份 t=200 比提交时库内实时 t=300 更旧 -> 跳过，保留第五章 offset=777；
        //    - bookShelfRaceID：补齐入架与封面 URL，同时保留提交时库内实时第六章 offset=900 / t=300。
        let firstReport = await writer.restore(prepared: prepared, selectedItems: [.bookshelf, .readingProgress])
        XCTAssertEqual(firstReport.writtenItemCount, 1)
        XCTAssertEqual(firstReport.skippedItemCount, 1)

        let liveProgressBook = try XCTUnwrap(try await baseProgressRepo.fetch(bookID: bookProgressRaceID))
        XCTAssertEqual(liveProgressBook.chapterTitle, "第五章")
        XCTAssertEqual(liveProgressBook.offset, 777)
        XCTAssertEqual(liveProgressBook.updatedAt, t300)

        let liveShelfBook = try XCTUnwrap(try await baseProgressRepo.fetch(bookID: bookShelfRaceID))
        XCTAssertTrue(liveShelfBook.isInBookshelf, "书架恢复应翻正 in_bookshelf")
        XCTAssertEqual(liveShelfBook.coverURL, "https://fixture.invalid/covers/shelf-race.jpg")
        XCTAssertEqual(liveShelfBook.chapterTitle, "第六章", "书架恢复不得用任务初旧快照覆盖期间新增的阅读章节")
        XCTAssertEqual(liveShelfBook.offset, 900)
        XCTAssertEqual(liveShelfBook.updatedAt, t300)

        // 2. 重复恢复：幂等，0 写入，2 跳过，不触发额外 didSave。
        let savesBeforeRepeat = didSaveCounter.value
        let repeatReport = await writer.restore(prepared: prepared, selectedItems: [.bookshelf, .readingProgress])
        XCTAssertEqual(repeatReport.outcome, .skipped)
        XCTAssertEqual(repeatReport.writtenItemCount, 0)
        XCTAssertEqual(repeatReport.skippedItemCount, 2)
        XCTAssertEqual(didSaveCounter.value, savesBeforeRepeat)

        await database.closeForAppReset()
    }

    // MARK: - B16 (D04): 启动修复 7 列轻量窄扫描、单次交接、暖库零构造与恢复重检

    @MainActor
    func testB16StartupProgressSanitizeUsesSingleNarrowScanZeroFullModelsOnCleanWarmDBAndRechecksAfterBackupRestore() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "b16-progress-sanitize")
        defer { cleanup() }

        let baseProgressRepo = SQLiteProgressRepository(database: database)
        let spyProgressRepo = CountingSanitizeProgressRepo(base: baseProgressRepo)
        let cacheRepo = SQLiteCacheRepository(database: database)
        let t100 = Date(timeIntervalSince1970: 1_736_070_100)

        let cleanID = "src::https://fixture.invalid/books/clean-warm"
        let dirtyBothOldID = "src::https://fixture.invalid/novel/888.html\nhttps://fixture.invalid/junk"
        let dirtyBothCleanID = "src::https://fixture.invalid/novel/888.html"
        let structuralOnlyID = "src::https://fixture.invalid/novel/999.html"

        try await baseProgressRepo.save(ReadingProgressEntry(
            bookID: cleanID,
            bookTitle: "干净暖库书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/clean-warm/chapter/12",
            chapterTitle: "第十二章 清风",
            offset: 120,
            createdAt: t100,
            updatedAt: t100,
            locator: nil,
            isInBookshelf: true
        ))
        // 同时触发第一阶段身份归一化（多行 bookID）与第二阶段结构修复（根路径 + 非章节标题）
        try await baseProgressRepo.save(ReadingProgressEntry(
            bookID: dirtyBothOldID,
            bookTitle: "双阶段修复书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/novel/888.html",
            chapterTitle: "开始阅读",
            offset: 0,
            createdAt: t100,
            updatedAt: t100,
            locator: nil,
            isInBookshelf: true
        ))
        // 仅触发第二阶段结构修复（干净 ID + 根路径 + 非章节标题）
        try await baseProgressRepo.save(ReadingProgressEntry(
            bookID: structuralOnlyID,
            bookTitle: "仅结构修复书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/novel/999.html",
            chapterTitle: "目录",
            offset: 0,
            createdAt: t100,
            updatedAt: t100,
            locator: nil,
            isInBookshelf: true
        ))

        let useCase = SanitizeReadingDataUseCase(
            cacheRepository: cacheRepo,
            progressRepository: spyProgressRepo,
            logger: AppLogger(),
            isCacheSanitizeCompleted: { true },
            markCacheSanitizeCompleted: {},
            isProgressSanitizeCompleted: {
                (try? await database.hasAppliedMigration(SanitizeReadingDataUseCase.progressSanitizeMigrationID)) ?? false
            },
            markProgressSanitizeCompleted: {
                try? await database.markMigrationApplied(SanitizeReadingDataUseCase.progressSanitizeMigrationID)
            }
        )

        // 1. 首次冷启动（无完成标记）：
        //    Pass 1 仅做 1 次 7 列窄扫描，仅拉取 1 条脏身份完整模型，绝不构造无异常书与纯结构书的完整模型。
        let criticalCount = await useCase.executeCriticalProgressRepairs()
        XCTAssertEqual(criticalCount, 1)
        let fetchAllAfterPass1 = await spyProgressRepo.fetchAllCount
        let narrowAfterPass1 = await spyProgressRepo.narrowScanCount
        let singleFetchAfterPass1 = await spyProgressRepo.singleFetchCount
        XCTAssertEqual(fetchAllAfterPass1, 0, "启动修复不得再调用全表 fetchAll 构造全部进度模型")
        XCTAssertEqual(narrowAfterPass1, 1)
        XCTAssertEqual(singleFetchAfterPass1, 1)

        //    Pass 2 复用 Pass 1 交接的 2 个结构候选 ID，不再二次扫表，完成全部结构修复并落迁移标记。
        let report = await useCase.execute()
        XCTAssertEqual(report.repairedProgressCount, 2)
        XCTAssertEqual(Set(report.repairedBookIDs), [dirtyBothCleanID, structuralOnlyID])
        let narrowAfterPass2 = await spyProgressRepo.narrowScanCount
        let singleFetchAfterPass2 = await spyProgressRepo.singleFetchCount
        let fetchAllAfterPass2 = await spyProgressRepo.fetchAllCount
        XCTAssertEqual(fetchAllAfterPass2, 0)
        XCTAssertEqual(narrowAfterPass2, 1, "Pass 2 必须复用 Pass 1 候选 ID，禁止连续两次扫表")
        XCTAssertEqual(singleFetchAfterPass2, 3, "两阶段累计仅拉取 1 个身份候选 + 2 个结构候选，干净书 0 次完整解码")

        let repairedBoth = try XCTUnwrap(try await baseProgressRepo.fetch(bookID: dirtyBothCleanID))
        XCTAssertEqual(repairedBoth.chapterTitle, "双阶段修复书")
        let repairedStructural = try XCTUnwrap(try await baseProgressRepo.fetch(bookID: structuralOnlyID))
        XCTAssertEqual(repairedStructural.chapterTitle, "仅结构修复书")
        let markedClean = try await database.hasAppliedMigration(SanitizeReadingDataUseCase.progressSanitizeMigrationID)
        XCTAssertTrue(markedClean)

        // 2. 暖库再次启动：命中完成标记，0 次窄扫描、0 次全量扫描、0 次单书拉取。
        await spyProgressRepo.resetCounts()
        let warmCritical = await useCase.executeCriticalProgressRepairs()
        let warmReport = await useCase.execute()
        XCTAssertEqual(warmCritical, 0)
        XCTAssertFalse(warmReport.hasChanges)
        let warmNarrow = await spyProgressRepo.narrowScanCount
        let warmSingle = await spyProgressRepo.singleFetchCount
        let warmFetchAll = await spyProgressRepo.fetchAllCount
        XCTAssertEqual(warmNarrow, 0)
        XCTAssertEqual(warmSingle, 0)
        XCTAssertEqual(warmFetchAll, 0)

        // 3. 备份恢复导入历史脏格式：写入事务自动清除完成标记，下次启动自动重新窄扫描自愈。
        let restoredDirtyID = "src::https://fixture.invalid/books/from-old-backup\nline2"
        let restoredCleanID = "src::https://fixture.invalid/books/from-old-backup"
        _ = try await baseProgressRepo.mergeFromSelectiveBackup(
            SelectiveBackupProgressMergeInput(
                bookID: restoredDirtyID,
                bookTitle: "旧备份书",
                author: "作者",
                coverURL: "",
                chapterURL: "https://fixture.invalid/books/from-old-backup/ch-1",
                chapterTitle: "第一章",
                offset: 0,
                createdAt: t100,
                updatedAt: t100,
                locator: nil
            ),
            mode: .readingProgress
        )
        let markerAfterBackup = try await database.hasAppliedMigration(SanitizeReadingDataUseCase.progressSanitizeMigrationID)
        XCTAssertFalse(markerAfterBackup, "外部备份写入必须自动失效进度修复完成标记")

        await spyProgressRepo.resetCounts()
        let recheckCritical = await useCase.executeCriticalProgressRepairs()
        _ = await useCase.execute()
        XCTAssertEqual(recheckCritical, 1)
        let healedBackupBook = try await baseProgressRepo.fetch(bookID: restoredCleanID)
        XCTAssertNotNil(healedBackupBook)
        let markerAfterRecheck = try await database.hasAppliedMigration(SanitizeReadingDataUseCase.progressSanitizeMigrationID)
        XCTAssertTrue(markerAfterRecheck)

        // 4. 目标冲突未完成时不得伪造完成标记。
        try await database.clearMigration(SanitizeReadingDataUseCase.progressSanitizeMigrationID)
        try await baseProgressRepo.save(ReadingProgressEntry(
            bookID: "src::https://fixture.invalid/books/clean-warm\nconflict",
            bookTitle: "冲突脏书",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/books/clean-warm/chapter/1",
            chapterTitle: "第一章",
            offset: 0,
            createdAt: t100,
            updatedAt: t100,
            locator: nil,
            isInBookshelf: true
        ))
        let conflictCritical = await useCase.executeCriticalProgressRepairs()
        _ = await useCase.execute()
        XCTAssertEqual(conflictCritical, 0)
        let markerAfterConflict = try await database.hasAppliedMigration(SanitizeReadingDataUseCase.progressSanitizeMigrationID)
        XCTAssertFalse(markerAfterConflict, "存在未解决的目标冲突时不得标记修复完成")

        await database.closeForAppReset()
    }

    // MARK: - B16 (D04): 旧章节缓存主键游标分批清理（边删不跳行 + 失败不标完成）

    @MainActor
    func testB16LegacyChapterCacheSanitizeUsesKeysetBatchesWithoutSkippingOnDeleteAndDefersMarkerOnFailure() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "b16-cache-keyset")
        defer { cleanup() }

        let tempCacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("b16-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempCacheDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempCacheDir) }

        let fileStore = ChapterContentFileStore(rootURL: tempCacheDir)
        let baseCacheRepo = SQLiteCacheRepository(database: database, fileStore: fileStore)
        let spyCacheRepo = SpiedCacheMaintenanceRepo(base: baseCacheRepo)
        let progressRepo = SQLiteProgressRepository(database: database)

        let now = Date(timeIntervalSince1970: 1_736_080_000)
        let readableBody = String(repeating: "山间夜雨微凉，松风掠过檐角，长灯照见书页上细密的墨迹。", count: 14)

        // 写入 7 条章节缓存（batchSize=2 -> 跨越 4 批）：交替分布无效短正文（需删除）、多行 URL（需迁移）与有效正文（保留）
        let entries: [ChapterCacheEntry] = [
            ChapterCacheEntry(
                sourceID: "s1", chapterURL: "https://fixture.invalid/c/01",
                title: "坏章1", rawContent: "请先登录", cleanContent: "请先登录", fetchedAt: now
            ),
            ChapterCacheEntry(
                sourceID: "s1", chapterURL: "https://fixture.invalid/c/02",
                title: "好章2", rawContent: readableBody, cleanContent: readableBody, fetchedAt: now
            ),
            ChapterCacheEntry(
                sourceID: "s1", chapterURL: "https://fixture.invalid/c/03",
                title: "坏章3", rawContent: "VIP 章节", cleanContent: "VIP 章节", fetchedAt: now
            ),
            ChapterCacheEntry(
                sourceID: "s1", chapterURL: "https://fixture.invalid/c/04\nhttps://fixture.invalid/dup",
                title: "多行章4", rawContent: readableBody, cleanContent: readableBody, fetchedAt: now
            ),
            ChapterCacheEntry(
                sourceID: "s1", chapterURL: "https://fixture.invalid/c/05",
                title: "坏章5", rawContent: "404", cleanContent: "404", fetchedAt: now
            ),
            ChapterCacheEntry(
                sourceID: "s1", chapterURL: "https://fixture.invalid/c/06",
                title: "好章6", rawContent: readableBody, cleanContent: readableBody, fetchedAt: now
            ),
            ChapterCacheEntry(
                sourceID: "s1", chapterURL: "https://fixture.invalid/c/07",
                title: "坏章7", rawContent: "加载失败", cleanContent: "加载失败", fetchedAt: now
            )
        ]
        for entry in entries {
            try await baseCacheRepo.save(entry)
        }

        let useCase = SanitizeReadingDataUseCase(
            cacheRepository: spyCacheRepo,
            progressRepository: progressRepo,
            logger: AppLogger(),
            isCacheSanitizeCompleted: {
                (try? await database.hasAppliedMigration(SanitizeReadingDataUseCase.cacheSanitizeMigrationID)) ?? false
            },
            markCacheSanitizeCompleted: {
                try? await database.markMigrationApplied(SanitizeReadingDataUseCase.cacheSanitizeMigrationID)
            },
            isProgressSanitizeCompleted: { true },
            markProgressSanitizeCompleted: {},
            cacheBatchSize: 2
        )

        // 1. 第 2 批注入磁盘/读取异常：不得写入完成标记，且绝不回退全量 fetchAll。
        await spyCacheRepo.setFailOnBatchCallNumber(2)
        let failedReport = await useCase.execute()
        XCTAssertFalse(failedReport.hasChanges)
        let markerAfterFail = try await database.hasAppliedMigration(SanitizeReadingDataUseCase.cacheSanitizeMigrationID)
        XCTAssertFalse(markerAfterFail, "分批清理中途失败不得标记完成")
        let fetchAllAfterFail = await spyCacheRepo.fetchAllCount
        XCTAssertEqual(fetchAllAfterFail, 0)

        // 2. 解除故障后重试：沿主键 id ASC 稳定键游标完整清扫剩余所有脏章与多行 URL，不因删除跳行，完成后打标记。
        await spyCacheRepo.setFailOnBatchCallNumber(nil)
        await spyCacheRepo.resetCounts()
        let report = await useCase.execute()
        let batchCalls = await spyCacheRepo.batchCallCount
        let fetchAllAfterSuccess = await spyCacheRepo.fetchAllCount
        XCTAssertEqual(fetchAllAfterSuccess, 0)
        XCTAssertGreaterThanOrEqual(batchCalls, 3)
        XCTAssertEqual(report.repairedCacheCount, 1)
        // 第 1 批已在失败前的第一次运行删掉了坏章1，剩余坏章3/5/7 均应全部清净
        let remaining = try await baseCacheRepo.fetchAll(limit: 20)
        let remainingURLs = Set(remaining.map(\.chapterURL))
        XCTAssertEqual(remainingURLs, [
            "https://fixture.invalid/c/02",
            "https://fixture.invalid/c/04",
            "https://fixture.invalid/c/06"
        ], "全部 4 条无效缓存必须被彻底删除，2 条好章与 1 条迁移后的多行章必须完整保留")
        let markerAfterSuccess = try await database.hasAppliedMigration(SanitizeReadingDataUseCase.cacheSanitizeMigrationID)
        XCTAssertTrue(markerAfterSuccess)

        // 3. 暖库再次运行：零缓存批次查询。
        await spyCacheRepo.resetCounts()
        _ = await useCase.execute()
        let warmBatchCalls = await spyCacheRepo.batchCallCount
        XCTAssertEqual(warmBatchCalls, 0)

        await database.closeForAppReset()
    }

    // MARK: - B17 (D05): 阅读足迹按受影响书籍增量刷新（零全量三表重载 + 与强制重载逐 ID 一致）

    @MainActor
    func testB17ReadingHistoryIncrementalRefreshHandlesCoalescingMultiBookReclassifyFailureAndParityWithFullLoad() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "b17-history-incremental")
        defer { cleanup() }

        let tempLocalRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("b17-local-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempLocalRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempLocalRoot) }

        let baseProgressRepo = SQLiteProgressRepository(database: database)
        let extraRepo = SQLiteBookExtraRepository(database: database)
        let spyHistoryRepo = CountingReadingHistoryRepo(base: baseProgressRepo)
        let t0 = Date(timeIntervalSince1970: 1_736_100_000)

        // 预置 50 本在线足迹（含在架、试读、自定义书名）+ 1 本本地已读书
        for idx in 0..<50 {
            let bookID = "src::https://fixture.invalid/history/book-\(idx)"
            try await baseProgressRepo.save(ReadingProgressEntry(
                bookID: bookID,
                bookTitle: "足迹书 \(idx)",
                author: "作者 \(idx)",
                coverURL: "",
                coverLocalPath: "",
                chapterURL: "https://fixture.invalid/history/book-\(idx)/ch-1",
                chapterTitle: "第一章",
                offset: 0,
                createdAt: t0,
                updatedAt: t0.addingTimeInterval(Double(idx)),
                locator: nil,
                isInBookshelf: idx % 2 == 0
            ))
        }
        let bookA = "src::https://fixture.invalid/history/book-1" // 试读
        let bookB = "src::https://fixture.invalid/history/book-2" // 在架
        let bookC = "src::https://fixture.invalid/history/book-3" // 试读
        let bookDemoted = "src::https://fixture.invalid/history/book-4" // 原在架，移出后留试读
        let bookDeleted = "src::https://fixture.invalid/history/book-5" // 完全删除

        try await extraRepo.save(BookExtraEntry(
            bookID: bookB,
            extraJSON: #"{"customTitle":"自定义书名乙"}"#
        ))

        let localID = String(repeating: "f", count: 64)
        let localBook = LocalBook(
            id: localID,
            title: "本地足迹书",
            author: "本地作者",
            format: .txt,
            chapters: [
                LocalBook.Chapter(path: "c1", title: "第一章"),
                LocalBook.Chapter(path: "c2", title: "第二章")
            ],
            navigation: [],
            coverPath: nil,
            importedAt: t0,
            chapterIndex: 0,
            progression: 0.2,
            lastReadAt: t0.addingTimeInterval(10)
        )
        try JSONEncoder().encode([localBook]).write(
            to: tempLocalRoot.appendingPathComponent("library.json"),
            options: .atomic
        )
        let localLibrary = LocalBookLibrary(rootURL: tempLocalRoot)
        await localLibrary.load()

        let vm = ReadingHistoryViewModel(
            progressRepository: spyHistoryRepo,
            sourceRepository: nil,
            localBookLibrary: localLibrary,
            nowProvider: { t0.addingTimeInterval(5_000) }
        )

        // 1. 首次全量加载
        await vm.load()
        let fullCountAfterInit = await spyHistoryRepo.fetchAllProgressCount
        XCTAssertEqual(fullCountAfterInit, 1)
        XCTAssertEqual(vm.items.count, 51)
        XCTAssertEqual(vm.items.first { $0.onlineBookID == bookB }?.title, "自定义书名乙")

        // 2. 连续更新同一本 A（3 次）+ 交替更新 B（2 次）：150ms 合并为 1 次批量增量查询，0 次全量重载。
        try await baseProgressRepo.save(ReadingProgressEntry(
            bookID: bookA,
            bookTitle: "足迹书 1",
            author: "作者 1",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/history/book-1/ch-9",
            chapterTitle: "第九章 新进度甲",
            offset: 0.5,
            createdAt: t0,
            updatedAt: t0.addingTimeInterval(1_000),
            locator: nil,
            isInBookshelf: false
        ))
        try await baseProgressRepo.save(ReadingProgressEntry(
            bookID: bookB,
            bookTitle: "足迹书 2",
            author: "作者 2",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/history/book-2/ch-6",
            chapterTitle: "第六章 新进度乙",
            offset: 0.3,
            createdAt: t0,
            updatedAt: t0.addingTimeInterval(900),
            locator: nil,
            isInBookshelf: true
        ))

        vm.requestChange(.progressUpdated(bookID: bookA))
        vm.requestChange(.progressUpdated(bookID: bookB))
        vm.requestChange(.progressUpdated(bookID: bookA))
        vm.requestChange(.progressUpdated(bookID: bookB))
        vm.requestChange(.progressUpdated(bookID: bookA))
        try await Task.sleep(nanoseconds: ReadingHistoryViewModel.reloadCoalescingNanoseconds + 120_000_000)

        let fullAfterCoalesced = await spyHistoryRepo.fetchAllProgressCount
        let batchCallsAfterCoalesced = await spyHistoryRepo.fetchProgressByIDsCalls
        XCTAssertEqual(fullAfterCoalesced, 1, "单书/双书更新事件不得触发全量三表查询")
        XCTAssertEqual(batchCallsAfterCoalesced.count, 1, "合并窗口内的多条事件应合为单次按 ID 批量查询")
        XCTAssertEqual(Set(batchCallsAfterCoalesced.first ?? []), [bookA, bookB])
        XCTAssertEqual(vm.items.first?.onlineBookID, bookA)
        XCTAssertTrue(vm.items.first?.progressSummary.contains("第九章 新进度甲") == true)
        XCTAssertEqual(vm.items[1].onlineBookID, bookB)
        XCTAssertEqual(vm.items[1].title, "自定义书名乙")

        // 3. 足迹入架（addToBookshelf）走增量：0 次全量重载，立即翻正 isInBookshelf。
        let itemA = try XCTUnwrap(vm.items.first { $0.onlineBookID == bookA })
        XCTAssertFalse(itemA.isInBookshelf)
        await vm.addToBookshelf(itemA)
        let fullAfterPromote = await spyHistoryRepo.fetchAllProgressCount
        XCTAssertEqual(fullAfterPromote, 1)
        XCTAssertEqual(vm.items.first { $0.onlineBookID == bookA }?.isInBookshelf, true)

        // 4. .bookRemoved 重查分流：仍存试读行则降级为未入架足迹；库内已无记录则移除。
        try await baseProgressRepo.saveReplacingNewer(ReadingProgressEntry(
            bookID: bookDemoted,
            bookTitle: "足迹书 4",
            author: "作者 4",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/history/book-4/ch-2",
            chapterTitle: "第二章 仍留试读",
            offset: 0,
            createdAt: t0,
            updatedAt: t0.addingTimeInterval(850),
            locator: nil,
            isInBookshelf: false
        ))
        try await baseProgressRepo.remove(bookID: bookDeleted)
        vm.requestChange(.bookRemoved(bookID: bookDemoted))
        vm.requestChange(.bookRemoved(bookID: bookDeleted))
        try await Task.sleep(nanoseconds: ReadingHistoryViewModel.reloadCoalescingNanoseconds + 120_000_000)

        let fullAfterRemoval = await spyHistoryRepo.fetchAllProgressCount
        XCTAssertEqual(fullAfterRemoval, 1)
        XCTAssertEqual(vm.items.first { $0.onlineBookID == bookDemoted }?.isInBookshelf, false)
        XCTAssertNil(vm.items.first { $0.onlineBookID == bookDeleted })

        // 5. 增量查询失败时保留旧行，绝不误判为删除。
        await spyHistoryRepo.setFailNextIncrementalFetch(true)
        await vm.refreshOnlineBooks(bookIDs: [bookA])
        XCTAssertNotNil(vm.items.first { $0.onlineBookID == bookA }, "增量查询失败必须保留旧行")

        // 6. 本地书进度更新广播：零在线 SQLite 查询，仅刷新本地书并重排。
        let batchCountBeforeLocal = await spyHistoryRepo.fetchProgressByIDsCalls.count
        var updatedLocal = localBook
        updatedLocal.chapterIndex = 1
        updatedLocal.progression = 0.6
        updatedLocal.lastReadAt = t0.addingTimeInterval(2_000)
        try JSONEncoder().encode([updatedLocal]).write(
            to: tempLocalRoot.appendingPathComponent("library.json"),
            options: .atomic
        )
        await localLibrary.load()
        vm.requestChange(.progressUpdated(bookID: localID))
        try await Task.sleep(nanoseconds: ReadingHistoryViewModel.reloadCoalescingNanoseconds + 120_000_000)

        let fullAfterLocal = await spyHistoryRepo.fetchAllProgressCount
        let batchCountAfterLocal = await spyHistoryRepo.fetchProgressByIDsCalls.count
        XCTAssertEqual(fullAfterLocal, 1)
        XCTAssertEqual(batchCountAfterLocal, batchCountBeforeLocal, "本地书更新不应触发在线 SQLite 查询")
        XCTAssertEqual(vm.items.first?.localBookID, localID)

        // 7. 全量加载期间收到新事件不丢失，并在收尾补刷后与强制全量重载逐 ID 完全一致。
        await spyHistoryRepo.pauseNextFullLoad()
        let loadTask = Task { await vm.load() }
        await spyHistoryRepo.waitUntilFullLoadPaused()

        try await baseProgressRepo.save(ReadingProgressEntry(
            bookID: bookC,
            bookTitle: "足迹书 3",
            author: "作者 3",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/history/book-3/ch-12",
            chapterTitle: "第十二章 加载期并发更新",
            offset: 0,
            createdAt: t0,
            updatedAt: t0.addingTimeInterval(3_000),
            locator: nil,
            isInBookshelf: false
        ))
        vm.requestChange(.progressUpdated(bookID: bookC))
        await spyHistoryRepo.resumePausedFullLoad()
        await loadTask.value
        try await Task.sleep(nanoseconds: ReadingHistoryViewModel.reloadCoalescingNanoseconds + 120_000_000)

        XCTAssertEqual(vm.items.first?.onlineBookID, bookC)
        XCTAssertTrue(vm.items.first?.progressSummary.contains("第十二章 加载期并发更新") == true)

        let incrementalSnapshot = vm.items
        await vm.load()
        XCTAssertEqual(incrementalSnapshot, vm.items, "增量刷新结果必须与强制全量重载逐条逐字段完全一致")

        await database.closeForAppReset()
    }

    // MARK: - B29 (D07a): 目录回查分步取数（首条命中不搬其余 99 行大字段 + 损坏目录跳过 + 100 条边界）

    func testB29D07aChapterListContainingStagedFetchAvoidsBulkLargeColumnsAndCoversAllBoundaryCases() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "b29-d07a-toc")
        defer { cleanup() }

        let tempCacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("b29-d07a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempCacheDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempCacheDir) }

        let cacheRepo = SQLiteCacheRepository(
            database: database,
            fileStore: ChapterContentFileStore(rootURL: tempCacheDir)
        )
        let baseDate = Date(timeIntervalSince1970: 1_736_120_000)

        // 1. 110 份同源大目录：目标位于其中，验证首条命中时仅加载 1 行 JSON 与 1 行 toc_html。
        let bigPadding = String(repeating: "章节填充内容", count: 800)
        let bigHTML = "<html><body>" + String(repeating: "<div>filler</div>", count: 120) + "</body></html>"
        for idx in 0..<109 {
            let chapters = [
                ChapterItem(
                    sourceID: "src-big",
                    title: "无关章 \(idx)-\(bigPadding.prefix(40))",
                    url: "https://big.example/other/\(idx)/ch-1.html",
                    index: 0
                )
            ]
            try await cacheRepo.saveChapterList(ChapterListCacheEntry(
                sourceID: "src-big",
                chapterListURL: "https://big.example/other/\(idx)/toc",
                chapters: chapters,
                fetchedAt: baseDate.addingTimeInterval(Double(idx + 10)),
                tocHtml: bigHTML,
                contextScope: "ctx-other-\(idx)"
            ))
        }
        let targetChapterURL = "https://big.example/book/target12345678.html"
        try await cacheRepo.saveChapterList(ChapterListCacheEntry(
            sourceID: "src-big",
            chapterListURL: "https://big.example/book/target/toc",
            chapters: [
                ChapterItem(sourceID: "src-big", title: "目标章节", url: targetChapterURL, index: 0)
            ],
            fetchedAt: baseDate,
            tocHtml: "<html>target-toc</html>",
            contextScope: "ctx-target"
        ))

        await cacheRepo.resetChapterListContainingDiagnostics()
        let hit = try await cacheRepo.fetchChapterListContaining(sourceID: "src-big", chapterURL: targetChapterURL)
        let hitEntry = try XCTUnwrap(hit)
        XCTAssertEqual(hitEntry.chapterListURL, "https://big.example/book/target/toc")
        XCTAssertEqual(hitEntry.tocHtml, "<html>target-toc</html>")
        XCTAssertEqual(hitEntry.contextScope, "ctx-target")
        let bigDiag = await cacheRepo.chapterListContainingDiagnostics
        XCTAssertEqual(bigDiag.candidateIDQueries, 1)
        XCTAssertEqual(bigDiag.jsonBatchQueries, 1)
        XCTAssertEqual(bigDiag.jsonRowsLoaded, 1, "首条命中不得把其余 99 行 chapters_json 搬回 Swift")
        XCTAssertEqual(bigDiag.tocHtmlRowsLoaded, 1, "扫描阶段不得加载未命中行的 toc_html")

        // 2. 损坏目录跳过 + 短地址空探针（< 8 字符）+ JSON 转义斜杠命中
        let shortChapterURL = "http://a.co/1"
        let escapedChapterURL = "https://a.co/x/y/z/escaped9999.html"
        try await cacheRepo.saveChapterList(ChapterListCacheEntry(
            sourceID: "src-edge",
            chapterListURL: "https://a.co/book-short/toc",
            chapters: [ChapterItem(sourceID: "src-edge", title: "短链章", url: shortChapterURL, index: 0)],
            fetchedAt: baseDate.addingTimeInterval(20),
            tocHtml: "<p>short-html</p>",
            contextScope: "ctx-short"
        ))
        try await cacheRepo.saveChapterList(ChapterListCacheEntry(
            sourceID: "src-edge",
            chapterListURL: "https://a.co/book-escaped/toc",
            chapters: [ChapterItem(sourceID: "src-edge", title: "转义章", url: escapedChapterURL, index: 0)],
            fetchedAt: baseDate.addingTimeInterval(10),
            tocHtml: "<p>escaped-html</p>",
            contextScope: "ctx-escaped"
        ))
        // 插入一条最新但 JSON 损坏的目录行（fetched_at 最大，排在最前）
        try await database.execute(
            """
            INSERT INTO chapter_list_cache (id, source_id, chapter_list_url, chapters_json, fetched_at, toc_html, context_scope)
            VALUES (?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text("src-edge::corrupted-latest"),
                .text("src-edge"),
                .text("https://a.co/corrupted/toc"),
                .text("{corrupted-json"),
                .double(baseDate.addingTimeInterval(999).timeIntervalSince1970),
                .text("<p>bad</p>"),
                .text("")
            ]
        )

        XCTAssertEqual(SQLiteCacheRepository.rawJSONProbe(for: shortChapterURL), "")
        await cacheRepo.resetChapterListContainingDiagnostics()
        let shortHit = try await cacheRepo.fetchChapterListContaining(sourceID: "src-edge", chapterURL: shortChapterURL)
        XCTAssertEqual(shortHit?.tocHtml, "<p>short-html</p>")
        let edgeDiag = await cacheRepo.chapterListContainingDiagnostics
        XCTAssertEqual(edgeDiag.corruptedRowsSkipped, 1, "损坏目录行应跳过而不阻断后续有效目录命中")

        await cacheRepo.resetChapterListContainingDiagnostics()
        let escapedHit = try await cacheRepo.fetchChapterListContaining(sourceID: "src-edge", chapterURL: escapedChapterURL)
        XCTAssertEqual(escapedHit?.tocHtml, "<p>escaped-html</p>")
        let escapedDiag = await cacheRepo.chapterListContainingDiagnostics
        XCTAssertEqual(escapedDiag.jsonRowsLoaded, 1)
        XCTAssertEqual(escapedDiag.tocHtmlRowsLoaded, 1)

        // 3. 100 条范围边界（第 100 条命中、第 101 条不越界、全未命中走分批不退化为 100 次单行查询）
        for idx in 1...101 {
            let shortURL = "http://b.co/\(idx)"
            try await cacheRepo.saveChapterList(ChapterListCacheEntry(
                sourceID: "src-cap",
                chapterListURL: "http://b.co/t/\(idx)",
                chapters: [ChapterItem(sourceID: "src-cap", title: "章 \(idx)", url: shortURL, index: 0)],
                fetchedAt: baseDate.addingTimeInterval(Double(idx)),
                tocHtml: "<p>\(idx)</p>"
            ))
        }
        // idx=101 最新（第 1 条），idx=2 为第 100 条，idx=1 为第 101 条（超出 100 条上限）
        await cacheRepo.resetChapterListContainingDiagnostics()
        let hundredth = try await cacheRepo.fetchChapterListContaining(sourceID: "src-cap", chapterURL: "http://b.co/2")
        XCTAssertEqual(hundredth?.tocHtml, "<p>2</p>")
        let hundredthDiag = await cacheRepo.chapterListContainingDiagnostics
        XCTAssertLessThanOrEqual(hundredthDiag.jsonBatchQueries, 7, "末条命中应走渐进分批，不得退化为 100 次单行查询")
        XCTAssertEqual(hundredthDiag.tocHtmlRowsLoaded, 1)

        await cacheRepo.resetChapterListContainingDiagnostics()
        let overLimit = try await cacheRepo.fetchChapterListContaining(sourceID: "src-cap", chapterURL: "http://b.co/1")
        XCTAssertNil(overLimit, "保持原有 100 条上限边界")
        let overLimitDiag = await cacheRepo.chapterListContainingDiagnostics
        XCTAssertLessThanOrEqual(overLimitDiag.jsonBatchQueries, 7)
        XCTAssertEqual(overLimitDiag.tocHtmlRowsLoaded, 0)

        await database.closeForAppReset()
    }

    // MARK: - B29 (D07b): CatalogCacheMarks 依赖解耦（通知身份/来源过滤收敛装配层 + 代次取消）

    @MainActor
    func testB29D07bCatalogCacheMarksDependenciesIsolatesRepoIdentitySourceFilterAndCoordinatorCancellation() async throws {
        let token = UUID().uuidString
        let dbA = "b29-d07b-a-\(token).sqlite"
        let dbB = "b29-d07b-b-\(token).sqlite"
        let appSupportDir = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ).appendingPathComponent("mtsk", isDirectory: true)
        defer {
            for filename in [dbA, dbB] {
                for suffix in ["", "-wal", "-shm"] {
                    try? FileManager.default.removeItem(at: appSupportDir.appendingPathComponent(filename + suffix))
                }
            }
        }

        let containerA = DependencyContainer(databaseFilename: dbA)
        let containerB = DependencyContainer(databaseFilename: dbB)

        let depsA = containerA.catalogCacheMarksDependencies
        var receivedCount = 0
        var cancellables = Set<AnyCancellable>()
        depsA.changesPublisher("src-alpha")
            .sink { receivedCount += 1 }
            .store(in: &cancellables)

        // 1. 无关仓库实例（containerB）同来源或全局广播不得误触发 containerA 订阅。
        await containerB.cacheRepository.notifyChapterContentChange(sourceID: "src-alpha")
        await containerB.cacheRepository.notifyChapterContentChange(sourceID: nil)
        XCTAssertEqual(receivedCount, 0, "不同仓库实例的缓存通知不得误触发当前容器控件")

        // 2. 同仓库不同来源通知不得误触发。
        await containerA.cacheRepository.notifyChapterContentChange(sourceID: "src-beta")
        XCTAssertEqual(receivedCount, 0, "无关来源通知不得触发刷新")

        // 3. 同仓库同来源通知与清库全局广播（sourceID == nil）均正确送达。
        await containerA.cacheRepository.notifyChapterContentChange(sourceID: "src-alpha")
        XCTAssertEqual(receivedCount, 1)
        await containerA.cacheRepository.notifyChapterContentChange(sourceID: nil)
        XCTAssertEqual(receivedCount, 2)

        // 4. 查询动作正确透传 sourceID / bookURL 并识别已缓存章节。
        let chapter = ChapterItem(
            sourceID: "src-alpha",
            title: "第一章",
            url: "https://alpha.example/book/1/ch-1",
            index: 0
        )
        let beforeMarks = await depsA.loadCachedChapterIDs("src-alpha", [chapter], "https://alpha.example/book/1")
        XCTAssertTrue(beforeMarks.isEmpty)
        try await containerA.cacheRepository.save(ChapterCacheEntry(
            sourceID: "src-alpha",
            chapterURL: chapter.url,
            bookURL: "https://alpha.example/book/1",
            title: chapter.title,
            rawContent: "正文",
            cleanContent: "正文",
            fetchedAt: Date(timeIntervalSince1970: 1_736_130_000)
        ))
        let afterMarks = await depsA.loadCachedChapterIDs("src-alpha", [chapter], "https://alpha.example/book/1")
        XCTAssertEqual(afterMarks, [chapter.id])

        // 5. ReaderCatalogCacheRefreshCoordinator 切源与关闭代次取消：迟到的旧源结果不得覆盖新源结果。
        let coordinator = ReaderCatalogCacheRefreshCoordinator()
        var receivedMarks: [Set<String>] = []
        let slowGate = AsyncGate()

        let reqOldSource = ReaderCatalogCacheRefreshCoordinator.Request(
            bookID: "book-1",
            sourceID: "src-alpha",
            generation: UUID(),
            bookURL: nil,
            offsets: nil
        )
        let reqNewSource = ReaderCatalogCacheRefreshCoordinator.Request(
            bookID: "book-1",
            sourceID: "src-beta",
            generation: UUID(),
            bookURL: nil,
            offsets: nil
        )

        coordinator.refresh(reqOldSource, load: {
            await slowGate.wait()
            return ["stale-alpha-ch1"]
        }, receive: { marks in
            receivedMarks.append(marks)
        })

        // 切至新源后立刻完成，再放行迟到的旧源请求
        let newDone = expectation(description: "new source refresh delivered")
        coordinator.refresh(reqNewSource, load: {
            ["fresh-beta-ch1"]
        }, receive: { marks in
            receivedMarks.append(marks)
            newDone.fulfill()
        })
        await fulfillment(of: [newDone], timeout: 2.0)

        await slowGate.open()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(receivedMarks, [["fresh-beta-ch1"]], "切源后迟到的旧源扫描结果必须被代次取消丢弃")

        // 页面关闭 cancel() 丢弃在途扫描
        let disappearGate = AsyncGate()
        coordinator.refresh(
            .init(bookID: "book-2", sourceID: "src-beta", generation: UUID()),
            load: {
                await disappearGate.wait()
                return ["late-after-disappear"]
            },
            receive: { marks in
                receivedMarks.append(marks)
            }
        )
        coordinator.cancel()
        await disappearGate.open()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(receivedMarks, [["fresh-beta-ch1"]], "退出页面 cancel() 后迟到结果不得回调")

        await containerA.database.closeForAppReset()
        await containerB.database.closeForAppReset()
    }

    // MARK: - B16 (D03): 10,001 本大书架完整可见性、稳定键分段读取、选中 ID 导出与缺失回报

    @MainActor
    func testB16D03LargeBookshelfOver10000CompletenessKeysetPaginationExportAndLANParity() async throws {
        let token = UUID().uuidString
        let dbFilename = "b16-d03-10001-\(token).sqlite"
        let suiteName = "B16D03.\(token)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appSupportDir = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ).appendingPathComponent("mtsk", isDirectory: true)
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: appSupportDir.appendingPathComponent(dbFilename + suffix))
            }
        }

        let container = DependencyContainer(databaseFilename: dbFilename)
        let database = container.database
        let progressRepo = container.progressRepository
        let extraRepo = container.bookExtraRepository

        // 单事务快速插入 10,001 本在架书 + 3 条试读记录：
        // - 最旧 1 本为 oldestBookID（时间戳最小，原 limit: 10_000 下会被静默截断）；
        // - 中间刻意包含 12 本完全相同时间戳，用于检验 (updated_at DESC, id ASC) 确定次序。
        let baseTS: Double = 1_736_200_000
        let totalShelfBooks = 10_001
        let oldestBookID = "src::https://fixture.invalid/shelf/book-oldest-10001"
        let sameTimeBase = baseTS + 50_000

        try await database.withTransaction { db in
            // 1. 最旧的第 10,001 本书
            try db.execute(
                """
                INSERT INTO reading_progress (
                    id, book_id, book_title, author, cover_url, cover_local_path,
                    chapter_url, chapter_title, offset, in_bookshelf, created_at, updated_at
                ) VALUES (?, ?, ?, ?, '', '', ?, ?, 0, 1, ?, ?);
                """,
                bindings: [
                    .text(oldestBookID),
                    .text(oldestBookID),
                    .text("最旧第一万零一本"),
                    .text("作者甲"),
                    .text("https://fixture.invalid/shelf/oldest/ch-1"),
                    .text("第一章 起点"),
                    .double(baseTS - 100),
                    .double(baseTS - 100)
                ]
            )
            try db.execute(
                "INSERT INTO book_extra (book_id, group_id) VALUES (?, ?);",
                bindings: [.text(oldestBookID), .text("group-oldest")]
            )

            // 2. 其余 10,000 本在架书（其中 idx 0..<12 共用同一时间戳 sameTimeBase）
            for idx in 0..<(totalShelfBooks - 1) {
                let padded = String(format: "%05d", idx)
                let id = "src::https://fixture.invalid/shelf/book-\(padded)"
                let ts = idx < 12 ? sameTimeBase : baseTS + Double(idx)
                try db.execute(
                    """
                    INSERT INTO reading_progress (
                        id, book_id, book_title, author, cover_url, cover_local_path,
                        chapter_url, chapter_title, offset, in_bookshelf, created_at, updated_at
                    ) VALUES (?, ?, ?, '作者', '', '', ?, '第一章', 0, 1, ?, ?);
                    """,
                    bindings: [
                        .text(id),
                        .text(id),
                        .text("书架书 \(padded)"),
                        .text("https://fixture.invalid/shelf/book-\(padded)/ch-1"),
                        .double(ts),
                        .double(ts)
                    ]
                )
            }

            // 3. 3 条未入架试读记录（时间戳更新，绝不能混入书架统计或导出）
            for idx in 0..<3 {
                let id = "src::https://fixture.invalid/trial/book-\(idx)"
                let ts = baseTS + 99_000 + Double(idx)
                try db.execute(
                    """
                    INSERT INTO reading_progress (
                        id, book_id, book_title, author, cover_url, cover_local_path,
                        chapter_url, chapter_title, offset, in_bookshelf, created_at, updated_at
                    ) VALUES (?, ?, ?, '试读作者', '', '', ?, '第一章', 0, 0, ?, ?);
                    """,
                    bindings: [
                        .text(id),
                        .text(id),
                        .text("试读书 \(idx)"),
                        .text("https://fixture.invalid/trial/book-\(idx)/ch-1"),
                        .double(ts),
                        .double(ts)
                    ]
                )
            }
        }

        // 1. 完整书架计数、全量列表、四表快照、身份投影均覆盖全部 10,001 本且包含最旧一本。
        let shelfCount = try await progressRepo.countBookshelf()
        XCTAssertEqual(shelfCount, totalShelfBooks)

        let allShelfEntries = try await progressRepo.fetchAllBookshelf()
        XCTAssertEqual(allShelfEntries.count, totalShelfBooks)
        XCTAssertEqual(allShelfEntries.last?.bookID, oldestBookID, "最旧第 10,001 本书不得被静默截断")

        let allSnapshots = try await progressRepo.fetchAllBookshelfProgress()
        XCTAssertEqual(allSnapshots.count, totalShelfBooks)
        XCTAssertEqual(allSnapshots.last?.entry.bookID, oldestBookID)
        XCTAssertEqual(allSnapshots.last?.groupID, "group-oldest")

        let identities = try await progressRepo.fetchBookshelfIdentityRecords()
        XCTAssertEqual(identities.count, totalShelfBooks)
        XCTAssertTrue(identities.contains { $0.bookID == oldestBookID })

        // 2. 协议默认实现与生产 SQLite 一致（不设 10,000 截断，且同时间按 bookID ASC 稳定排序）。
        let protocolDefaultRepo = DefaultSemanticsProgressRepo(entries: allShelfEntries)
        let defaultCount = try await protocolDefaultRepo.countBookshelf()
        let defaultIdentities = try await protocolDefaultRepo.fetchBookshelfIdentityRecords()
        XCTAssertEqual(defaultCount, totalShelfBooks, "协议默认 countBookshelf() 不得停留在 10,000 上限")
        XCTAssertEqual(defaultIdentities.count, totalShelfBooks, "协议默认 fetchBookshelfIdentityRecords() 不得停留在 10,000 上限")

        // 3. 稳定双键游标分段读取（同时间戳 12 本跨页不重不漏，与完整列表逐下标一致）。
        var pagedIDs: [String] = []
        var cursor: BookshelfPageCursor? = nil
        var pageCount = 0
        repeat {
            let page = try await progressRepo.fetchBookshelfProgressPage(after: cursor, limit: 2_500)
            pagedIDs.append(contentsOf: page.snapshots.map(\.entry.bookID))
            cursor = page.nextCursor
            pageCount += 1
        } while cursor != nil
        XCTAssertEqual(pageCount, 5)
        XCTAssertEqual(pagedIDs.count, totalShelfBooks)
        XCTAssertEqual(pagedIDs, allSnapshots.map(\.entry.bookID), "稳定双键游标分页必须与完整列表逐项等序且零重复零遗漏")

        // 验证同时间戳 12 本书精确按 id ASC 排列
        let sameTimeIDs = allSnapshots.prefix(12).map(\.entry.bookID)
        XCTAssertEqual(sameTimeIDs, sameTimeIDs.sorted())

        // 4. FetchBookshelfUseCase 完整加载与单书 Spotlight 回查命中第 10,001 本。
        let shelfItems = try await container.fetchBookshelfUseCase.execute()
        XCTAssertEqual(shelfItems.count, totalShelfBooks)
        XCTAssertEqual(shelfItems.last?.bookID, oldestBookID)
        let spotlightItem = try await container.fetchBookshelfUseCase.item(forBookID: oldestBookID)
        XCTAssertEqual(spotlightItem?.title, "最旧第一万零一本")
        let trialSpotlight = try await container.fetchBookshelfUseCase.item(forBookID: "src::https://fixture.invalid/trial/book-0")
        XCTAssertNil(trialSpotlight, "未入架试读记录不应作为在架书被 Spotlight 回查命中")

        // 5. LANOnlineReading 完整书架可见范围包含第 10,001 本及原分组。
        let lanOnline = LANOnlineReading(
            cache: container.cacheRepository,
            progress: progressRepo,
            sourceRepository: container.sourceRepository,
            coverStore: container.coverStore
        )
        let lanSummaries = await lanOnline.summaries()
        XCTAssertEqual(lanSummaries.count, totalShelfBooks)
        let oldestLAN = try XCTUnwrap(lanSummaries.last)
        XCTAssertEqual(oldestLAN.bookID, oldestBookID)
        XCTAssertEqual(oldestLAN.groupID, "group-oldest")

        // 6. MeViewModel 书架选择页、书架清单 TXT 与按选中 ID 分批查（含跨 500 块与已移出书架缺失报错）。
        let meVM = MeViewModel(
            sourceRepository: container.sourceRepository,
            cacheRepository: container.cacheRepository,
            progressRepository: progressRepo,
            coverStore: container.coverStore,
            fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: defaults),
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
            fetchBookDetailUseCase: container.fetchBookDetailUseCase,
            fetchChapterListUseCase: container.fetchChapterListUseCase,
            fetchChapterContentUseCase: container.fetchChapterContentUseCase,
            userDefaults: defaults,
            bookDataStore: container.backupBookDataStore
        )
        await meVM.loadBookshelfExportItems()
        XCTAssertEqual(meVM.bookshelfExportItems.count, totalShelfBooks)
        XCTAssertEqual(meVM.selectedBookshelfExportIDs.count, totalShelfBooks)
        XCTAssertTrue(meVM.selectedBookshelfExportIDs.contains(oldestBookID))

        let txtArtifact = try await meVM.exportBookshelfIndexData()
        let txtContent = try XCTUnwrap(String(data: txtArtifact.data, encoding: .utf8))
        XCTAssertTrue(txtContent.contains(oldestBookID), "书架清单 TXT 导出必须包含第 10,001 本书，不得静默截断")
        XCTAssertTrue(txtContent.contains("10001. 最旧第一万零一本"))

        // 按选中 ID 分批查（>500 跨分块 + 混入试读书与已删书）
        let selected600 = Array(allShelfEntries.prefix(599).map(\.bookID)) + [oldestBookID]
        let fetchedSelected = try await progressRepo.fetchBookshelf(
            bookIDs: selected600 + ["src::https://fixture.invalid/trial/book-0", "src::deleted-book"]
        )
        XCTAssertEqual(fetchedSelected.count, 600)
        XCTAssertEqual(fetchedSelected.last?.bookID, oldestBookID)

        // 全部选中项已被移出书架时，批量导出应明确报告缺失数量而非静默吞错
        meVM.clearBookshelfExportSelection()
        meVM.setBookshelfExportSelection(bookID: "src::already-removed-book", selected: true)
        do {
            _ = try await meVM.exportBookshelfArchiveData(format: .txt)
            XCTFail("所选书籍全部已移出书架时应抛出明确缺失提示")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("已不在书架中"))
        }

        // 清理 extraRepo 仅做编译使用检查，随后关闭数据库
        let oldestExtra = try await extraRepo.fetch(bookID: oldestBookID)
        XCTAssertEqual(oldestExtra?.groupID, "group-oldest")
        await database.closeForAppReset()
    }

    // MARK: - B28 (D06): 最近 2,000 条来源聚合确定性排序与搜索候选代次缓存失效

    func testB28D06RecentSourceUsageDeterministicTieBreakAndSearchCandidatesGenerationCache() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "b28-d06-search")
        defer { cleanup() }

        let progressRepo = SQLiteProgressRepository(database: database)
        let sourceRepo = SQLiteSourceRepository(database: database)
        let baseTS: Double = 1_736_250_000
        let boundaryTS = baseTS + 100

        // 1. 2,001 条阅读进度：包含空 source_id（先取最近 2,000 条再排除空来源）与边界第 2,000/2,001 条同时间戳。
        try await database.withTransaction { db in
            for idx in 0..<2_001 {
                let id: String
                let ts: Double
                let sourceID: String
                let inShelf: Int64
                if idx < 1_999 {
                    id = String(format: "row-%04d", idx)
                    ts = baseTS + 1_000 + Double(idx)
                    sourceID = (idx % 5 == 0) ? "" : "src-\(idx % 4)"
                    inShelf = (idx % 2 == 0) ? 1 : 0
                } else if idx == 1_999 {
                    // 边界并列两条：alpha 排在 zeta 之前（id ASC），alpha 进入前 2,000，zeta 被截出。
                    id = "tie-alpha"
                    ts = boundaryTS
                    sourceID = "src-tie-win"
                    inShelf = 1
                } else {
                    id = "tie-zeta"
                    ts = boundaryTS
                    sourceID = "src-tie-out"
                    inShelf = 1
                }
                try db.execute(
                    """
                    INSERT INTO reading_progress (
                        id, book_id, source_id, book_title, author, cover_url, cover_local_path,
                        chapter_url, chapter_title, offset, in_bookshelf, created_at, updated_at
                    ) VALUES (?, ?, ?, '书', '作者', '', '', ?, '第一章', 0, ?, ?, ?);
                    """,
                    bindings: [
                        .text(id),
                        .text(id),
                        .text(sourceID),
                        .text("https://fixture.invalid/\(id)/c1"),
                        .integer(inShelf),
                        .double(ts),
                        .double(ts)
                    ]
                )
            }
        }

        let lightUsage = try await progressRepo.fetchRecentSourceUsage(limit: 2_000)
        // 与基于 fetchAll(limit: 2_000) 的基线聚合逐源完全一致
        let baselineEntries = try await progressRepo.fetchAll(limit: 2_000)
        var expectedCounts: [String: (usage: Int, shelf: Int, lastReadAt: Date)] = [:]
        for entry in baselineEntries {
            guard let sourceID = entry.locator?.sourceID, !sourceID.isEmpty else { continue }
            var acc = expectedCounts[sourceID] ?? (0, 0, .distantPast)
            acc.usage += 1
            if entry.isInBookshelf { acc.shelf += 1 }
            if entry.updatedAt > acc.lastReadAt { acc.lastReadAt = entry.updatedAt }
            expectedCounts[sourceID] = acc
        }
        XCTAssertEqual(Set(lightUsage.keys), Set(expectedCounts.keys))
        XCTAssertEqual(lightUsage["src-tie-win"]?.usageCount, 1, "同时间戳边界应按 id ASC 稳定纳入 tie-alpha")
        XCTAssertNil(lightUsage["src-tie-out"], "同时间戳第 2,001 条 tie-zeta 必须稳定落在前 2,000 之外")
        for (sourceID, expected) in expectedCounts {
            let actual = try XCTUnwrap(lightUsage[sourceID])
            XCTAssertEqual(actual.usageCount, expected.usage)
            XCTAssertEqual(actual.bookshelfCount, expected.shelf)
            XCTAssertEqual(actual.lastReadAt.timeIntervalSince1970, expected.lastReadAt.timeIntervalSince1970, accuracy: 0.001)
        }

        // 2. fetchSearchCandidates 代次缓存、并发合并、启停/排序/删除/内存告警失效。
        func makeLegadoStored(alias: String, name: String, url: String, weight: Int = 0) -> StoredSource {
            let action = SourceAction(
                actionID: "searchBook", parserID: "Legado", host: url, httpHeaders: nil,
                validConfig: nil, responseFormatType: "json", responseDecryptType: nil, jsParser: nil,
                requestInfo: "\(url)/search?q={{key}}", list: nil, bookName: nil, title: nil, detailUrl: nil,
                url: nil, author: nil, cover: nil, desc: nil, cat: nil, status: nil,
                lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil, content: nil,
                nextPageUrl: nil, moreKeys: nil
            )
            let normalizedAction = NormalizedSourceAction(
                actionID: "searchBook", parserID: "Legado", host: url, httpHeaders: [:],
                validConfig: nil, responseFormatType: "json", responseDecryptType: nil, jsParser: nil,
                requestInfo: "\(url)/search?q={{key}}", list: nil, bookName: nil, title: nil, detailUrl: nil,
                url: nil, author: nil, cover: nil, desc: nil, cat: nil, status: nil,
                lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil, content: nil,
                nextPageUrl: nil, moreKeys: [:]
            )
            let rawJSON = """
            {"bookSourceName":"\(name)","bookSourceUrl":"\(url)","bookSourceGroup":"测试","enabled":true,"enabledExplore":false,"weight":\(weight),"searchUrl":"\(url)/search?q={{key}}"}
            """
            let legado = try? JSONDecoder().decode(LegadoBookSource.self, from: Data(rawJSON.utf8))
            let bookSource = BookSource(
                sourceName: name, sourceUrl: url, sourceGroup: "测试", sourceType: "text",
                enable: 1, weight: String(weight), miniAppVersion: nil, lastModifyTime: nil, httpHeaders: nil,
                searchBook: action, bookDetail: action, chapterList: action, chapterContent: action,
                bookWorld: nil, legadoSource: legado, loginUrl: nil
            )
            let normalized = NormalizedBookSource(
                alias: alias, sourceName: name, sourceUrl: url, sourceType: "text",
                isEnabled: true, weight: weight, miniAppVersion: nil, lastModifyTime: nil, httpHeaders: [:],
                searchBook: normalizedAction, bookDetail: normalizedAction, chapterList: normalizedAction,
                chapterContent: normalizedAction, bookWorld: [:], ruleEngine: "legado", legadoSource: legado
            )
            let stamp = Date(timeIntervalSince1970: baseTS)
            return StoredSource(
                alias: alias, rawJSON: rawJSON, importedAt: stamp, updatedAt: stamp,
                source: bookSource, normalized: normalized
            )
        }

        _ = try await sourceRepo.upsert(makeLegadoStored(alias: "d06-a", name: "甲源", url: "https://d06-a.example", weight: 10))
        _ = try await sourceRepo.upsert(makeLegadoStored(alias: "d06-b", name: "乙源", url: "https://d06-b.example", weight: 20))

        let first = try await sourceRepo.fetchSearchCandidates()
        let second = try await sourceRepo.fetchSearchCandidates()
        XCTAssertEqual(first.map(\.alias), ["d06-a", "d06-b"])
        XCTAssertEqual(second.map(\.alias), ["d06-a", "d06-b"])
        let buildsAfterHit = await sourceRepo.executionDiagnostics().searchCandidateBuilds
        XCTAssertEqual(buildsAfterHit, 1, "同一书源代次内重复搜索必须命中候选缓存，零重复 SQL/JSON 解码")

        // 手动排序变化必须立即失效并反映新顺序
        try await sourceRepo.updateCustomOrders([(alias: "d06-b", order: 1), (alias: "d06-a", order: 2)])
        let reordered = try await sourceRepo.fetchSearchCandidates()
        XCTAssertEqual(reordered.map(\.alias), ["d06-b", "d06-a"])
        let buildsAfterOrder = await sourceRepo.executionDiagnostics().searchCandidateBuilds
        XCTAssertEqual(buildsAfterOrder, 2)

        // 停用书源必须立即失效并从候选移除
        try await sourceRepo.setSourceEnabled("d06-b", enabled: false)
        let afterDisable = try await sourceRepo.fetchSearchCandidates()
        XCTAssertEqual(afterDisable.map(\.alias), ["d06-a"])
        let buildsAfterDisable = await sourceRepo.executionDiagnostics().searchCandidateBuilds
        XCTAssertEqual(buildsAfterDisable, 3)

        // 内存告警释放缓存后下次查询重建且结果一致
        await sourceRepo.dropDecodedSourceList()
        let afterDrop = try await sourceRepo.fetchSearchCandidates()
        XCTAssertEqual(afterDrop.map(\.alias), ["d06-a"])
        let buildsAfterDrop = await sourceRepo.executionDiagnostics().searchCandidateBuilds
        XCTAssertEqual(buildsAfterDrop, 4)

        // 删除书源后失效为空
        try await sourceRepo.deleteSource("d06-a")
        let afterDelete = try await sourceRepo.fetchSearchCandidates()
        XCTAssertTrue(afterDelete.isEmpty)

        await database.closeForAppReset()
    }

    // MARK: - B50 (D09): 实测查询索引迁移计划与正文缓存先算总量再分批 LRU 淘汰

    func testB50D09QueryIndexesAndStagedChapterCacheLRUPrune() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "b50-d09-indexes-prune")
        defer { cleanup() }

        let tempCacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("b50-d09-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempCacheDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempCacheDir) }

        // 1. 确认 D09 索引迁移已落库且 3 个索引全部存在并被核心查询计划命中。
        let applied = try await database.hasAppliedMigration(Database.dataAccessQueryIndexesMigrationID)
        XCTAssertTrue(applied)

        let indexRows = try await database.query(
            """
            SELECT name FROM sqlite_master
            WHERE type = 'index' AND name IN (
                'idx_reading_progress_updated',
                'idx_chapter_list_cache_source_fetched',
                'idx_chapter_cache_lru'
            );
            """
        )
        XCTAssertEqual(
            Set(indexRows.map { $0.string("name") }),
            [
                "idx_reading_progress_updated",
                "idx_chapter_list_cache_source_fetched",
                "idx_chapter_cache_lru"
            ]
        )

        func planDetail(for sql: String) async throws -> String {
            let rows = try await database.query("EXPLAIN QUERY PLAN \(sql)")
            return rows.map { $0.string("detail") }.joined(separator: " | ")
        }

        let progressPlan = try await planDetail(
            for: "SELECT * FROM reading_progress WHERE chapter_url != '' AND book_id != '' ORDER BY updated_at DESC, id ASC LIMIT 1;"
        )
        XCTAssertTrue(progressPlan.contains("idx_reading_progress_updated"), "实际计划: \(progressPlan)")

        let tocPlan = try await planDetail(
            for: "SELECT id FROM chapter_list_cache WHERE source_id = 's1' ORDER BY (instr(chapters_json, 'probe123') > 0) DESC, fetched_at DESC, id ASC LIMIT 100;"
        )
        XCTAssertTrue(tocPlan.contains("idx_chapter_list_cache_source_fetched"), "实际计划: \(tocPlan)")

        let pruneSeekPlan = try await planDetail(
            for: "SELECT id, byte_count, last_access_at, fetched_at FROM chapter_cache WHERE (last_access_at, fetched_at, id) > (0, 0, '') ORDER BY last_access_at ASC, fetched_at ASC, id ASC LIMIT 256;"
        )
        XCTAssertTrue(pruneSeekPlan.contains("idx_chapter_cache_lru"), "实际计划: \(pruneSeekPlan)")

        // 2. 正文缓存跨多批（300 条 > 256 批上限，含同时间戳并列与受保护条目）：
        // 未超限时零通知零删除；超限时按 LRU 精确分批裁剪，保留全部受保护行与共享载荷并仅发 1 次通知。
        let fileStore = ChapterContentFileStore(rootURL: tempCacheDir)
        let cacheRepo = SQLiteCacheRepository(database: database, fileStore: fileStore)
        let baseDate = Date(timeIntervalSince1970: 1_736_400_000)
        var allIDs: [String] = []
        allIDs.reserveCapacity(300)

        for idx in 0..<300 {
            let padded = String(format: "%04d", idx)
            let url = "https://d09.example/book/ch-\(padded)"
            let content = "chapter-\(padded)-" + String(repeating: "正", count: 40)
            let entry = ChapterCacheEntry(
                sourceID: "s-d09",
                chapterURL: url,
                bookURL: "https://d09.example/book",
                title: "第 \(idx) 章",
                rawContent: content,
                cleanContent: content,
                fetchedAt: baseDate.addingTimeInterval(Double(idx / 5))
            )
            try await cacheRepo.save(entry)
            allIDs.append(entry.id)
        }
        // 制造确定的跨批同时间戳分布（每 5 条共享 last_access_at 与 fetched_at，按 id ASC 决胜）
        try await database.withTransaction { db in
            for (idx, id) in allIDs.enumerated() {
                let ts = baseDate.timeIntervalSince1970 + Double(idx / 5)
                try db.execute(
                    "UPDATE chapter_cache SET last_access_at = ?, fetched_at = ? WHERE id = ?;",
                    bindings: [.double(ts), .double(ts), .text(id)]
                )
            }
        }

        let totalBefore = try await cacheRepo.contentBytes()
        XCTAssertGreaterThan(totalBefore, 0)

        let notifyCounter = LockedCounter()
        let observer = NotificationCenter.default.addObserver(
            forName: SQLiteCacheRepository.chapterContentDidChange,
            object: cacheRepo,
            queue: nil
        ) { _ in
            notifyCounter.increment()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // 2a. 未超限时直接返回，零删除、零通知。
        try await cacheRepo.pruneChapterContentCache(maxBytes: Int(totalBefore) + 1_024, keeping: [])
        XCTAssertEqual(notifyCounter.value, 0)
        let countAfterNoOp = try await cacheRepo.count()
        XCTAssertEqual(countAfterNoOp, 300)

        // 2b. 超限时跨 256 批淘汰至仅留受保护条目（含首条与跨批边界条目）+ 最新的几条，且仅广播 1 次通知。
        let protected: Set<String> = [allIDs[0], allIDs[255], allIDs[256]]
        let rowByteSize = Int(totalBefore) / 300
        let targetBudget = rowByteSize * 10
        try await cacheRepo.pruneChapterContentCache(maxBytes: targetBudget, keeping: protected)

        XCTAssertEqual(notifyCounter.value, 1, "跨多批淘汰仍须单次事务删除并仅广播 1 次变化通知")
        let remainingRows = try await database.query("SELECT id FROM chapter_cache ORDER BY id ASC;")
        let remainingIDs = Set(remainingRows.map { $0.string("id") })
        XCTAssertTrue(protected.isSubset(of: remainingIDs), "全部受保护章节必须完整保留")
        XCTAssertTrue(remainingIDs.contains(allIDs[299]), "最新访问的章节必须保留")
        XCTAssertFalse(remainingIDs.contains(allIDs[1]), "最旧未保护章节应被优先淘汰")
        XCTAssertFalse(remainingIDs.contains(allIDs[260]), "第二批较旧未保护章节也应被跨批游标淘汰")
        let totalAfter = try await cacheRepo.contentBytes()
        XCTAssertLessThanOrEqual(Int(totalAfter), targetBudget)

        await database.closeForAppReset()
    }

    // MARK: - Helpers

    private func makeTempDatabase(prefix: String) throws -> (Database, () -> Void) {
        let filename = "\(prefix)-\(UUID().uuidString).sqlite"
        let directory = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ).appendingPathComponent("mtsk", isDirectory: true)
        let database = Database(filename: filename)
        let cleanup = {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename + suffix))
            }
        }
        return (database, cleanup)
    }
}

// MARK: - Thread-Safe Test Probes

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func increment() {
        lock.lock()
        storage += 1
        lock.unlock()
    }
}

private final class LockedStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: String?

    init(_ initial: String?) {
        self.storage = initial
    }

    var value: String? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }
}

private final class LockedStringArray: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ element: String) {
        lock.lock()
        storage.append(element)
        lock.unlock()
    }
}

private actor TracedBookshelfRemovalRepository: BookshelfRemovalRepositoryProtocol {
    private let base: any BookshelfRemovalRepositoryProtocol
    private let onRemove: @Sendable (String) -> Void

    init(
        base: any BookshelfRemovalRepositoryProtocol,
        onRemove: @escaping @Sendable (String) -> Void
    ) {
        self.base = base
        self.onRemove = onRemove
    }

    func remove(bookID: String) async throws {
        onRemove(bookID)
        try await base.remove(bookID: bookID)
    }
}

private actor FailingBookmarkRemovalRepository: BookmarkRepositoryProtocol {
    private let base: any BookmarkRepositoryProtocol
    private var injectedError: ReaderError?

    init(base: any BookmarkRepositoryProtocol, injectedError: ReaderError?) {
        self.base = base
        self.injectedError = injectedError
    }

    func setInjectedError(_ error: ReaderError?) {
        injectedError = error
    }

    func fetch(bookID: String) async throws -> [BookmarkEntry] {
        try await base.fetch(bookID: bookID)
    }

    func fetchAll() async throws -> [BookmarkEntry] {
        try await base.fetchAll()
    }

    func removeBook(bookID: String) async throws {
        if let injectedError {
            throw injectedError
        }
        try await base.removeBook(bookID: bookID)
    }

    func exists(bookID: String, chapterURL: String) async throws -> Bool {
        try await base.exists(bookID: bookID, chapterURL: chapterURL)
    }

    func save(_ entry: BookmarkEntry) async throws {
        try await base.save(entry)
    }

    func remove(bookID: String, chapterURL: String) async throws {
        try await base.remove(bookID: bookID, chapterURL: chapterURL)
    }

    func exists(bookID: String, chapterURL: String, pageIndex: Int) async throws -> Bool {
        try await base.exists(bookID: bookID, chapterURL: chapterURL, pageIndex: pageIndex)
    }

    func remove(bookID: String, chapterURL: String, pageIndex: Int, utf16Offset: Int) async throws {
        try await base.remove(bookID: bookID, chapterURL: chapterURL, pageIndex: pageIndex, utf16Offset: utf16Offset)
    }

    func remove(bookID: String, chapterURL: String, utf16Offset: Int) async throws {
        try await base.remove(bookID: bookID, chapterURL: chapterURL, utf16Offset: utf16Offset)
    }
}

/// 在首次 `fetchAll` 返回后触发一次外部并发写入，用于复现选择性恢复任务内快照过期竞态（B09 / D02）。
private actor HookedSelectiveBackupProgressRepo: ProgressRepositoryProtocol {
    private let base: any ProgressRepositoryProtocol
    private var afterFirstFetchAll: (@Sendable () async throws -> Void)?

    init(
        base: any ProgressRepositoryProtocol,
        afterFirstFetchAll: @escaping @Sendable () async throws -> Void
    ) {
        self.base = base
        self.afterFirstFetchAll = afterFirstFetchAll
    }

    func fetch(bookID: String) async throws -> ReadingProgressEntry? {
        try await base.fetch(bookID: bookID)
    }

    func fetchAll(limit: Int) async throws -> [ReadingProgressEntry] {
        let rows = try await base.fetchAll(limit: limit)
        if let hook = afterFirstFetchAll {
            afterFirstFetchAll = nil
            try await hook()
        }
        return rows
    }

    func fetchAllUnbounded() async throws -> [ReadingProgressEntry] {
        let rows = try await base.fetchAllUnbounded()
        if let hook = afterFirstFetchAll {
            afterFirstFetchAll = nil
            try await hook()
        }
        return rows
    }

    func fetchProgressRepairScanRows() async throws -> [ProgressRepairScanRow] {
        try await base.fetchProgressRepairScanRows()
    }

    func fetchBookshelf(limit: Int) async throws -> [ReadingProgressEntry] {
        try await base.fetchBookshelf(limit: limit)
    }

    func fetchAllBookshelf() async throws -> [ReadingProgressEntry] {
        try await base.fetchAllBookshelf()
    }

    func fetchBookshelf(bookIDs: [String]) async throws -> [ReadingProgressEntry] {
        try await base.fetchBookshelf(bookIDs: bookIDs)
    }

    func fetchBookshelfProgress(limit: Int) async throws -> [BookshelfProgressSnapshot] {
        try await base.fetchBookshelfProgress(limit: limit)
    }

    func fetchAllBookshelfProgress() async throws -> [BookshelfProgressSnapshot] {
        try await base.fetchAllBookshelfProgress()
    }

    func fetchBookshelfProgressPage(
        after cursor: BookshelfPageCursor?,
        limit: Int
    ) async throws -> BookshelfProgressPage {
        try await base.fetchBookshelfProgressPage(after: cursor, limit: limit)
    }

    func save(_ entry: ReadingProgressEntry) async throws {
        try await base.save(entry)
    }

    func saveReturningOutcome(
        _ entry: ReadingProgressEntry,
        activeGroupIDOnFirstAdd: String?
    ) async throws -> ProgressWriteOutcome {
        try await base.saveReturningOutcome(entry, activeGroupIDOnFirstAdd: activeGroupIDOnFirstAdd)
    }

    func saveToBookshelf(_ entry: ReadingProgressEntry, groupID: String?) async throws {
        try await base.saveToBookshelf(entry, groupID: groupID)
    }

    func promoteToBookshelf(
        _ seed: BookshelfPromotionSeed,
        groupIntent: BookshelfGroupIntent,
        ensureBookExtra: Bool
    ) async throws -> BookshelfPromotionResult {
        try await base.promoteToBookshelf(seed, groupIntent: groupIntent, ensureBookExtra: ensureBookExtra)
    }

    func syncFromReadAloud(_ listening: ReadAloudProgressEntry) async throws -> ReadAloudProgressSyncOutcome {
        try await base.syncFromReadAloud(listening)
    }

    func applyProgressRepair(
        originalBookID: String,
        expectedOriginalUpdatedAt: Date,
        repaired: ReadingProgressEntry
    ) async throws -> ProgressRepairOutcome {
        try await base.applyProgressRepair(
            originalBookID: originalBookID,
            expectedOriginalUpdatedAt: expectedOriginalUpdatedAt,
            repaired: repaired
        )
    }

    func mergeFromSelectiveBackup(
        _ input: SelectiveBackupProgressMergeInput,
        mode: SelectiveBackupProgressMergeMode
    ) async throws -> SelectiveBackupProgressMergeOutcome {
        try await base.mergeFromSelectiveBackup(input, mode: mode)
    }

    func saveReplacingNewer(_ entry: ReadingProgressEntry) async throws {
        try await base.saveReplacingNewer(entry)
    }

    func remove(bookID: String) async throws {
        try await base.remove(bookID: bookID)
    }

    func count() async throws -> Int {
        try await base.count()
    }

    func countBookshelf() async throws -> Int {
        try await base.countBookshelf()
    }

    func fetchAllBookIDs() async throws -> Set<String> {
        try await base.fetchAllBookIDs()
    }
}

private actor CountingSanitizeProgressRepo: ProgressRepositoryProtocol {
    private let base: any ProgressRepositoryProtocol
    private(set) var fetchAllCount = 0
    private(set) var narrowScanCount = 0
    private(set) var singleFetchCount = 0

    init(base: any ProgressRepositoryProtocol) {
        self.base = base
    }

    func resetCounts() {
        fetchAllCount = 0
        narrowScanCount = 0
        singleFetchCount = 0
    }

    func fetch(bookID: String) async throws -> ReadingProgressEntry? {
        singleFetchCount += 1
        return try await base.fetch(bookID: bookID)
    }

    func fetchAll(limit: Int) async throws -> [ReadingProgressEntry] {
        fetchAllCount += 1
        return try await base.fetchAll(limit: limit)
    }

    func fetchAllUnbounded() async throws -> [ReadingProgressEntry] {
        fetchAllCount += 1
        return try await base.fetchAllUnbounded()
    }

    func fetchProgressRepairScanRows() async throws -> [ProgressRepairScanRow] {
        narrowScanCount += 1
        return try await base.fetchProgressRepairScanRows()
    }

    func fetchBookshelf(limit: Int) async throws -> [ReadingProgressEntry] {
        try await base.fetchBookshelf(limit: limit)
    }

    func fetchAllBookshelf() async throws -> [ReadingProgressEntry] {
        try await base.fetchAllBookshelf()
    }

    func fetchBookshelf(bookIDs: [String]) async throws -> [ReadingProgressEntry] {
        try await base.fetchBookshelf(bookIDs: bookIDs)
    }

    func fetchBookshelfProgress(limit: Int) async throws -> [BookshelfProgressSnapshot] {
        try await base.fetchBookshelfProgress(limit: limit)
    }

    func fetchAllBookshelfProgress() async throws -> [BookshelfProgressSnapshot] {
        try await base.fetchAllBookshelfProgress()
    }

    func fetchBookshelfProgressPage(
        after cursor: BookshelfPageCursor?,
        limit: Int
    ) async throws -> BookshelfProgressPage {
        try await base.fetchBookshelfProgressPage(after: cursor, limit: limit)
    }

    func save(_ entry: ReadingProgressEntry) async throws {
        try await base.save(entry)
    }

    func saveReturningOutcome(
        _ entry: ReadingProgressEntry,
        activeGroupIDOnFirstAdd: String?
    ) async throws -> ProgressWriteOutcome {
        try await base.saveReturningOutcome(entry, activeGroupIDOnFirstAdd: activeGroupIDOnFirstAdd)
    }

    func saveToBookshelf(_ entry: ReadingProgressEntry, groupID: String?) async throws {
        try await base.saveToBookshelf(entry, groupID: groupID)
    }

    func promoteToBookshelf(
        _ seed: BookshelfPromotionSeed,
        groupIntent: BookshelfGroupIntent,
        ensureBookExtra: Bool
    ) async throws -> BookshelfPromotionResult {
        try await base.promoteToBookshelf(seed, groupIntent: groupIntent, ensureBookExtra: ensureBookExtra)
    }

    func syncFromReadAloud(_ listening: ReadAloudProgressEntry) async throws -> ReadAloudProgressSyncOutcome {
        try await base.syncFromReadAloud(listening)
    }

    func applyProgressRepair(
        originalBookID: String,
        expectedOriginalUpdatedAt: Date,
        repaired: ReadingProgressEntry
    ) async throws -> ProgressRepairOutcome {
        try await base.applyProgressRepair(
            originalBookID: originalBookID,
            expectedOriginalUpdatedAt: expectedOriginalUpdatedAt,
            repaired: repaired
        )
    }

    func mergeFromSelectiveBackup(
        _ input: SelectiveBackupProgressMergeInput,
        mode: SelectiveBackupProgressMergeMode
    ) async throws -> SelectiveBackupProgressMergeOutcome {
        try await base.mergeFromSelectiveBackup(input, mode: mode)
    }

    func saveReplacingNewer(_ entry: ReadingProgressEntry) async throws {
        try await base.saveReplacingNewer(entry)
    }

    func remove(bookID: String) async throws {
        try await base.remove(bookID: bookID)
    }

    func count() async throws -> Int {
        try await base.count()
    }

    func countBookshelf() async throws -> Int {
        try await base.countBookshelf()
    }

    func fetchAllBookIDs() async throws -> Set<String> {
        try await base.fetchAllBookIDs()
    }
}

private actor SpiedCacheMaintenanceRepo: CacheMaintenanceRepositoryProtocol {
    private let base: any CacheMaintenanceRepositoryProtocol
    private(set) var fetchAllCount = 0
    private(set) var batchCallCount = 0
    private var failOnBatchCallNumber: Int?

    init(base: any CacheMaintenanceRepositoryProtocol) {
        self.base = base
    }

    func setFailOnBatchCallNumber(_ number: Int?) {
        failOnBatchCallNumber = number
    }

    func resetCounts() {
        fetchAllCount = 0
        batchCallCount = 0
    }

    func fetch(sourceID: String, chapterURL: String) async throws -> ChapterCacheEntry? {
        try await base.fetch(sourceID: sourceID, chapterURL: chapterURL)
    }

    func cachedChapterIDs(sourceID: String, chapterIDs: [String]) async throws -> Set<String> {
        try await base.cachedChapterIDs(sourceID: sourceID, chapterIDs: chapterIDs)
    }

    func save(_ entry: ChapterCacheEntry) async throws {
        try await base.save(entry)
    }

    func remove(sourceID: String, chapterURL: String) async throws {
        try await base.remove(sourceID: sourceID, chapterURL: chapterURL)
    }

    func fetchChapterList(sourceID: String, chapterListURL: String) async throws -> ChapterListCacheEntry? {
        try await base.fetchChapterList(sourceID: sourceID, chapterListURL: chapterListURL)
    }

    func saveChapterList(_ entry: ChapterListCacheEntry) async throws {
        try await base.saveChapterList(entry)
    }

    func fetchAll(limit: Int) async throws -> [ChapterCacheEntry] {
        fetchAllCount += 1
        return try await base.fetchAll(limit: limit)
    }

    func fetchBatchAfter(id cursorID: String?, limit: Int) async throws -> ChapterCacheMaintenanceBatch {
        batchCallCount += 1
        if failOnBatchCallNumber == batchCallCount {
            throw ReaderError.storageFailure("模拟第 \(batchCallCount) 批缓存读取失败")
        }
        return try await base.fetchBatchAfter(id: cursorID, limit: limit)
    }

    func remove(ids: [String]) async throws {
        try await base.remove(ids: ids)
    }

    func count() async throws -> Int {
        try await base.count()
    }
}

private actor CountingReadingHistoryRepo: ReadingHistoryRepositoryProtocol {
    private let base: any ReadingHistoryRepositoryProtocol
    private(set) var fetchAllProgressCount = 0
    private(set) var fetchProgressByIDsCalls: [[String]] = []
    private var failNextIncrementalFetch = false
    private var shouldPauseNextFullLoad = false
    private var fullLoadPausedWaiter: CheckedContinuation<Void, Never>?
    private var fullLoadResumeContinuation: CheckedContinuation<Void, Never>?
    private var isFullLoadPaused = false

    init(base: any ReadingHistoryRepositoryProtocol) {
        self.base = base
    }

    func setFailNextIncrementalFetch(_ value: Bool) {
        failNextIncrementalFetch = value
    }

    func pauseNextFullLoad() {
        shouldPauseNextFullLoad = true
        isFullLoadPaused = false
    }

    func waitUntilFullLoadPaused() async {
        if isFullLoadPaused { return }
        await withCheckedContinuation { continuation in
            fullLoadPausedWaiter = continuation
        }
    }

    func resumePausedFullLoad() {
        isFullLoadPaused = false
        if let continuation = fullLoadResumeContinuation {
            fullLoadResumeContinuation = nil
            continuation.resume()
        }
    }

    func fetch(bookID: String) async throws -> ReadingProgressEntry? {
        try await base.fetch(bookID: bookID)
    }

    func fetchAll(limit: Int) async throws -> [ReadingProgressEntry] {
        try await base.fetchAll(limit: limit)
    }

    func fetchAllUnbounded() async throws -> [ReadingProgressEntry] {
        try await base.fetchAllUnbounded()
    }

    func fetchProgressRepairScanRows() async throws -> [ProgressRepairScanRow] {
        try await base.fetchProgressRepairScanRows()
    }

    func fetchAllProgress(limit: Int) async throws -> [BookshelfProgressSnapshot] {
        fetchAllProgressCount += 1
        let snapshots = try await base.fetchAllProgress(limit: limit)
        if shouldPauseNextFullLoad {
            shouldPauseNextFullLoad = false
            isFullLoadPaused = true
            if let waiter = fullLoadPausedWaiter {
                fullLoadPausedWaiter = nil
                waiter.resume()
            }
            await withCheckedContinuation { continuation in
                fullLoadResumeContinuation = continuation
            }
        }
        return snapshots
    }

    func fetchProgress(bookIDs: [String]) async throws -> [BookshelfProgressSnapshot] {
        fetchProgressByIDsCalls.append(bookIDs)
        if failNextIncrementalFetch {
            failNextIncrementalFetch = false
            throw ReaderError.storageFailure("模拟足迹单书查询失败")
        }
        return try await base.fetchProgress(bookIDs: bookIDs)
    }

    func removeTrialFootprints(bookIDs: [String]) async throws -> Int {
        try await base.removeTrialFootprints(bookIDs: bookIDs)
    }

    func fetchBookshelf(limit: Int) async throws -> [ReadingProgressEntry] {
        try await base.fetchBookshelf(limit: limit)
    }

    func fetchAllBookshelf() async throws -> [ReadingProgressEntry] {
        try await base.fetchAllBookshelf()
    }

    func fetchBookshelf(bookIDs: [String]) async throws -> [ReadingProgressEntry] {
        try await base.fetchBookshelf(bookIDs: bookIDs)
    }

    func fetchBookshelfProgress(limit: Int) async throws -> [BookshelfProgressSnapshot] {
        try await base.fetchBookshelfProgress(limit: limit)
    }

    func fetchAllBookshelfProgress() async throws -> [BookshelfProgressSnapshot] {
        try await base.fetchAllBookshelfProgress()
    }

    func fetchBookshelfProgressPage(
        after cursor: BookshelfPageCursor?,
        limit: Int
    ) async throws -> BookshelfProgressPage {
        try await base.fetchBookshelfProgressPage(after: cursor, limit: limit)
    }

    func save(_ entry: ReadingProgressEntry) async throws {
        try await base.save(entry)
    }

    func saveReturningOutcome(
        _ entry: ReadingProgressEntry,
        activeGroupIDOnFirstAdd: String?
    ) async throws -> ProgressWriteOutcome {
        try await base.saveReturningOutcome(entry, activeGroupIDOnFirstAdd: activeGroupIDOnFirstAdd)
    }

    func saveToBookshelf(_ entry: ReadingProgressEntry, groupID: String?) async throws {
        try await base.saveToBookshelf(entry, groupID: groupID)
    }

    func promoteToBookshelf(
        _ seed: BookshelfPromotionSeed,
        groupIntent: BookshelfGroupIntent,
        ensureBookExtra: Bool
    ) async throws -> BookshelfPromotionResult {
        try await base.promoteToBookshelf(seed, groupIntent: groupIntent, ensureBookExtra: ensureBookExtra)
    }

    func syncFromReadAloud(_ listening: ReadAloudProgressEntry) async throws -> ReadAloudProgressSyncOutcome {
        try await base.syncFromReadAloud(listening)
    }

    func applyProgressRepair(
        originalBookID: String,
        expectedOriginalUpdatedAt: Date,
        repaired: ReadingProgressEntry
    ) async throws -> ProgressRepairOutcome {
        try await base.applyProgressRepair(
            originalBookID: originalBookID,
            expectedOriginalUpdatedAt: expectedOriginalUpdatedAt,
            repaired: repaired
        )
    }

    func mergeFromSelectiveBackup(
        _ input: SelectiveBackupProgressMergeInput,
        mode: SelectiveBackupProgressMergeMode
    ) async throws -> SelectiveBackupProgressMergeOutcome {
        try await base.mergeFromSelectiveBackup(input, mode: mode)
    }

    func saveReplacingNewer(_ entry: ReadingProgressEntry) async throws {
        try await base.saveReplacingNewer(entry)
    }

    func remove(bookID: String) async throws {
        try await base.remove(bookID: bookID)
    }

    func count() async throws -> Int {
        try await base.count()
    }

    func countBookshelf() async throws -> Int {
        try await base.countBookshelf()
    }

    func fetchAllBookIDs() async throws -> Set<String> {
        try await base.fetchAllBookIDs()
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

/// 仅实现 `ProgressRepositoryProtocol` 最小必选集合，用于校验协议默认实现与生产 SQLite 在 >10,000 本书下无上限分歧（B16 / D03）。
private actor DefaultSemanticsProgressRepo: ProgressRepositoryProtocol {
    private var entries: [String: ReadingProgressEntry]

    init(entries: [ReadingProgressEntry]) {
        self.entries = Dictionary(uniqueKeysWithValues: entries.map { ($0.bookID, $0) })
    }

    func fetch(bookID: String) async throws -> ReadingProgressEntry? {
        entries[bookID]
    }

    func fetchAll(limit: Int) async throws -> [ReadingProgressEntry] {
        let sorted = entries.values.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.bookID < rhs.bookID
        }
        return sorted.count <= limit ? sorted : Array(sorted.prefix(max(0, limit)))
    }

    func save(_ entry: ReadingProgressEntry) async throws {
        entries[entry.bookID] = entry
    }

    func remove(bookID: String) async throws {
        entries.removeValue(forKey: bookID)
    }

    func count() async throws -> Int {
        entries.count
    }
}
