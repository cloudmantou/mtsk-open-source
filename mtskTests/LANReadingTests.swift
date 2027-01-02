import Foundation
import LibArchiveKit
import Testing
@testable import mtsk

@Suite("LAN reading protocol and text coordinates")
struct LANReadingTests {
    @Test func filteredDisplayOffsetMapsBackToNativeSourceOffset() throws {
        var rule = ReaderFilterRule()
        rule.pattern = "广告"
        rule.replacement = ""
        var config = ReaderFilterConfig()
        config.rules = [rule]
        let source = "前文广告正文😀后文"
        let filtered = ReaderContentFilter(config: config).forBook(nil).apply(to: source, mappingAnchors: [:])
        #expect(filtered.text == "前文正文😀后文")
        let content = LANReadingContent(projection: filtered, identity: "book|chapter")
        #expect(try content.nativeOffset(forDisplayOffset: 2) == 4)
        #expect(try content.displayOffset(forNativeOffset: 4) == 2)
        #expect(try content.nativeOffset(forDisplayOffset: filtered.text.utf16.count) == source.utf16.count)
    }

    @Test func rejectsSplitSurrogateAndOutOfBoundsOffsets() throws {
        let content = LANReadingContent(projection: .init(text: "甲😀乙", anchors: [:]), identity: "emoji")
        #expect(try content.nativeOffset(forDisplayOffset: 3) == 3)
        for invalid in [-1, 2, 5] {
            do {
                _ = try content.nativeOffset(forDisplayOffset: invalid)
                Issue.record("不应接受位置 \(invalid)")
            } catch is LANReadingError {}
        }
    }

    @Test func onlineCoordinatesAddressDisplayedTextDirectly() throws {
        let content = LANReadingContent(text: "过滤后的正文", identity: "online")
        #expect(try content.nativeOffset(forDisplayOffset: 3) == 3)
        #expect(try content.displayOffset(forNativeOffset: 3) == 3)
        #expect(content.revision != LANReadingContent(text: "过滤后的正文", identity: "另一本").revision)
    }

    @Test func permitRevocationIsSerializedWithCommit() throws {
        let permit = LANReadPermit()
        let committed = try permit.withActive { 42 }
        #expect(committed == 42)
        permit.revoke()
        do {
            _ = try permit.withActive { 0 }
            Issue.record("撤销后不应再允许提交")
        } catch is LANReadingError {}
    }

    @Test func networkBoundaryRejectsForeignHostsOriginsAndOversizeWrites() {
        let authority = "192.168.1.23:8080"
        let valid = ["host": authority, "origin": "http://" + authority, "content-type": "application/json; charset=utf-8", "content-length": "32"]
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/session", headers: valid, authority: authority) == nil)
        #expect(LANHTTP.validate(method: "GET", path: "/reader.js", headers: ["host": authority], authority: authority) == nil)
        #expect(LANHTTP.validate(method: "GET", path: "/api/v1/session", headers: ["host": authority], authority: authority)?.status == 404)
        var foreignHost = valid; foreignHost["host"] = "192.168.1.99:8080"
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/session", headers: foreignHost, authority: authority)?.status == 403)
        var foreignOrigin = valid; foreignOrigin["origin"] = "http://192.168.1.99:8080"
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/session", headers: foreignOrigin, authority: authority)?.status == 403)
        var form = valid; form["content-type"] = "application/x-www-form-urlencoded"
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/session", headers: form, authority: authority)?.status == 403)
        var large = valid; large["content-length"] = String(LANHTTP.maxBody + 1)
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/progress", headers: large, authority: authority)?.status == 413)
        var chunked = valid; chunked["transfer-encoding"] = "chunked"
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/progress", headers: chunked, authority: authority)?.status == 403)
    }

    @Test func embeddedReaderCarriesNoRemoteAssetsOrRawHTMLInjection() {
        let html = String(data: LANWebPage.html().body, encoding: .utf8) ?? ""
        #expect(html.contains("/reader.css") && html.contains("/reader.js"))
        #expect(!html.contains("http://") && !html.contains("https://"))
        #expect(!LANWebPage.page.text.contains("url(http"))
        #expect(LANWebPage.script.text.contains("textContent"))
        #expect(!LANWebPage.script.text.contains("innerHTML"))
        #expect(!LANWebPage.script.text.contains("eval("))
        #expect(LANWebPage.script.text.contains("side-rail") && LANWebPage.script.text.contains("settings-card"))
        #expect(LANWebPage.page.text.contains(".reader-paper") && LANWebPage.page.text.contains(".pref-row"))
    }

    /// 网页基于章节 3 打开后，手机在网页提交前保存了章节 5。
    /// 事务内重新读取当前版本必须拒绝网页的旧版本提交（服务层映射为 409），并完整保留手机进度；
    /// 无论网页拟生成的 updatedAt 比手机更晚（旧实现会覆盖）还是更早（旧实现按时间忽略写入）。
    @Test func onlineConditionalSaveConflictsWhenPhoneWritesAnotherChapterBeforeCommit() async throws {
        let database = Database(filename: "lan-progress-\(UUID().uuidString).sqlite")
        let progress = SQLiteProgressRepository(database: database)
        let bookID = "https://example.com/book/1"
        let seededAt = Date(timeIntervalSince1970: 1_000)
        try await progress.saveReplacingNewer(makeOnlineProgress(
            bookID: bookID, chapterIndex: 2, chapterURL: "https://example.com/ch3",
            chapterTitle: "第三章", textOffset: 120, updatedAt: seededAt
        ))
        let openedEntry = try await progress.fetch(bookID: bookID)
        let opened = try #require(openedEntry)
        let baseRevision = LANOnlineReading.revision(opened)

        try await progress.save(makeOnlineProgress(
            bookID: bookID, chapterIndex: 4, chapterURL: "https://example.com/ch5",
            chapterTitle: "第五章", textOffset: 640, updatedAt: seededAt.addingTimeInterval(60)
        ))
        let phoneEntry = try await progress.fetch(bookID: bookID)
        let phoneStored = try #require(phoneEntry)
        let phoneRevision = LANOnlineReading.revision(phoneStored)

        for proposedUpdatedAt in [seededAt.addingTimeInterval(120), seededAt.addingTimeInterval(30)] {
            let outcome = try await progress.save(
                bookID: bookID,
                ifRevisionMatches: baseRevision,
                revision: { LANOnlineReading.revision($0) },
                replacingWith: { current in
                    makeOnlineProgress(
                        bookID: current.bookID, chapterIndex: 2, chapterURL: "https://example.com/ch3",
                        chapterTitle: "第三章", textOffset: 200, updatedAt: proposedUpdatedAt, from: current
                    )
                }
            )
            #expect(outcome == .conflict)
            let storedEntry = try await progress.fetch(bookID: bookID)
            let stored = try #require(storedEntry)
            #expect(LANOnlineReading.revision(stored) == phoneRevision)
            #expect(stored.chapterURL == "https://example.com/ch5")
            #expect(stored.chapterTitle == "第五章")
            #expect(stored.locator?.chapterIndex == 4)
            #expect(stored.locator?.textOffset == 640)
        }

        // 网页层同样必须收到冲突错误（LANReadingService 会映射为 409），而不是成功版本。
        do {
            _ = try await LANOnlineReading.saveProgress(
                using: progress, bookID: bookID, sourceID: "src",
                chapterURL: "https://example.com/ch3", chapterTitle: "第三章",
                index: 2, nativeOffset: 200, chapterProgress: 0.5, expectedRevision: baseRevision
            )
            Issue.record("网页用旧版本提交应收到冲突")
        } catch let error as LANReadingError {
            #expect(error == .conflict)
        } catch {
            Issue.record("应抛出 LANReadingError.conflict，实际为 \(error)")
        }
        let storedAfterWeb = try await progress.fetch(bookID: bookID)
        #expect(storedAfterWeb == phoneStored)
    }

    @Test func onlineConditionalSaveReturnsStoredEntryAndRejectsReusedRevision() async throws {
        let database = Database(filename: "lan-progress-\(UUID().uuidString).sqlite")
        let progress = SQLiteProgressRepository(database: database)
        let bookID = "https://example.com/book/2"
        let seededAt = Date(timeIntervalSince1970: 2_000)
        try await progress.saveReplacingNewer(makeOnlineProgress(
            bookID: bookID, chapterIndex: 2, chapterURL: "https://example.com/ch3",
            chapterTitle: "第三章", textOffset: 120, updatedAt: seededAt
        ))
        let openedEntry = try await progress.fetch(bookID: bookID)
        let opened = try #require(openedEntry)
        let baseRevision = LANOnlineReading.revision(opened)
        let proposedUpdatedAt = seededAt.addingTimeInterval(1)

        let outcome = try await progress.save(
            bookID: bookID,
            ifRevisionMatches: baseRevision,
            revision: { LANOnlineReading.revision($0) },
            replacingWith: { current in
                makeOnlineProgress(
                    bookID: current.bookID, chapterIndex: 3, chapterURL: "https://example.com/ch4",
                    chapterTitle: "第四章", textOffset: 320, updatedAt: proposedUpdatedAt, from: current
                )
            }
        )
        guard case .saved(let saved) = outcome else {
            Issue.record("版本匹配时应成功保存")
            return
        }
        let storedEntry = try await progress.fetch(bookID: bookID)
        let stored = try #require(storedEntry)
        #expect(saved == stored)
        #expect(stored.chapterURL == "https://example.com/ch4")
        #expect(stored.chapterTitle == "第四章")
        #expect(stored.locator?.chapterIndex == 3)
        #expect(stored.locator?.textOffset == 320)
        #expect(LANOnlineReading.revision(saved) == LANOnlineReading.revision(stored))
        #expect(LANOnlineReading.revision(saved) != baseRevision)
        #expect(abs(saved.updatedAt.timeIntervalSince(proposedUpdatedAt)) < 0.0005)

        let reused = try await progress.save(
            bookID: bookID,
            ifRevisionMatches: baseRevision,
            revision: { LANOnlineReading.revision($0) },
            replacingWith: { current in
                makeOnlineProgress(
                    bookID: current.bookID, chapterIndex: 2, chapterURL: "https://example.com/ch3",
                    chapterTitle: "第三章", textOffset: 200,
                    updatedAt: proposedUpdatedAt.addingTimeInterval(10), from: current
                )
            }
        )
        #expect(reused == .conflict)
        let afterReused = try await progress.fetch(bookID: bookID)
        #expect(afterReused == stored)

        let missing = try await progress.save(
            bookID: "https://example.com/missing",
            ifRevisionMatches: baseRevision,
            revision: { LANOnlineReading.revision($0) },
            replacingWith: { $0 }
        )
        #expect(missing == .missing)
    }

    @MainActor
    @Test func lanReadingRequiresProEntitlementAndStopsOnDowngrade() async {
        #expect(PremiumFeature.lanReading.requiredEntitlement == .pro)
        #expect(PremiumFeature.marketedFeatures(for: .pro).contains(.lanReading))

        let client = LANEntitlementTestClient()
        let store = EntitlementStore(client: client, buildPolicy: .storeKit)
        await store.refreshEntitlements()
        let suite = "lan-pro-gate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PremiumAvailability.entryVisibleKey)
        let gate = PremiumGate(entitlements: store, defaults: defaults)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lan-pro-lib-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalBookLibrary(rootURL: root)
        let service = LANReadingService(library: library, makeOnlineReading: { nil }, premiumGate: gate)

        #expect(!gate.allows(.lanReading))
        #expect(!service.isEntitlementAllowed)
        service.start()
        #expect(!service.isSharing)
        #expect(service.errorMessage?.contains("Pro") == true)

        var stoppedCount = 0
        let skinStore = AppSkinStore(defaults: defaults)
        PremiumDowngradeActions.register(
            on: gate,
            skinStore: skinStore,
            onStopLANReading: { stoppedCount += 1 },
            defaults: defaults
        )
        gate.applyDowngradeIfNeeded()
        #expect(stoppedCount == 1)

        await client.setSnapshots([.init(productID: PremiumProduct.proLifetime.rawValue)])
        await store.refreshEntitlements()
        #expect(gate.allows(.lanReading))
        #expect(service.isEntitlementAllowed)
    }

    @Test func opdsNetworkBoundaryValidation() {
        let authority = "192.168.1.23:8080"
        let hostOnly = ["host": authority]
        for method in ["GET", "HEAD"] {
            for path in ["/opds", "/opds/all", "/opds/opensearch.xml", "/opds/download/abc.pdf"] {
                #expect(LANHTTP.validate(method: method, path: path, headers: hostOnly, authority: authority) == nil)
            }
        }
        #expect(LANHTTP.validate(method: "POST", path: "/opds", headers: hostOnly, authority: authority)?.status == 404)
        #expect(LANHTTP.validate(method: "GET", path: "/opds2", headers: hostOnly, authority: authority)?.status == 404)
        #expect(LANHTTP.validate(method: "GET", path: "/opds", headers: ["host": "192.168.1.99:8080"], authority: authority)?.status == 403)
        #expect(LANHTTP.validate(method: "GET", path: "/opds", headers: ["host": authority, "transfer-encoding": "chunked"], authority: authority)?.status == 403)

        // 既有网页接口边界保持不变：GET /api/v1/session 仍 404，POST 仍校验 Origin 与 Content-Type。
        #expect(LANHTTP.validate(method: "GET", path: "/api/v1/session", headers: hostOnly, authority: authority)?.status == 404)
        let validPost = [
            "host": authority,
            "origin": "http://" + authority,
            "content-type": "application/json; charset=utf-8",
            "content-length": "32"
        ]
        var foreignOrigin = validPost; foreignOrigin["origin"] = "http://192.168.1.99:8080"
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/session", headers: foreignOrigin, authority: authority)?.status == 403)
        var textType = validPost; textType["content-type"] = "text/plain"
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/session", headers: textType, authority: authority)?.status == 403)
    }

    @MainActor
    @Test func opdsClientLabelRecognizesKOReader() {
        #expect(LANReadingService.clientLabel("KOReader/2024.07 (Kindle)") == "Kindle · KOReader")
        #expect(LANReadingService.clientLabel("KOReader (Kobo)") == "Kobo · KOReader")
        #expect(LANReadingService.clientLabel("KOReader (Android)") == "Android · KOReader")
        #expect(LANReadingService.clientLabel("KOReader/1.0") == "KOReader")

        #expect(LANReadingService.clientLabel("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Version/17.0 Mobile/15E148 Safari/604.1") == "iPhone · Safari")
        #expect(LANReadingService.clientLabel("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/537.36 Chrome/120.0.0.0 Safari/537.36") == "Mac · Chrome")
        #expect(LANReadingService.clientLabel("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0.0.0 Safari/537.36 Edg/120.0.0.0") == "Windows · Edge")
    }

    @MainActor
    @Test func opdsCatalogSearchAndLocalDownloadServeOriginalFilesWithoutWebExposure() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lan-opds-local-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let pdfID = String(repeating: "a", count: 64)
        let pdfDir = root.appendingPathComponent(pdfID, isDirectory: true)
        try FileManager.default.createDirectory(at: pdfDir, withIntermediateDirectories: true)
        let pdfData = Data("%PDF-1.4\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n".utf8)
        try pdfData.write(to: pdfDir.appendingPathComponent("original.pdf"))
        let coverData = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"))
        try coverData.write(to: pdfDir.appendingPathComponent("custom-cover.png"))

        let txtID = String(repeating: "b", count: 64)
        let txtDir = root.appendingPathComponent(txtID, isDirectory: true)
        let txtContents = txtDir.appendingPathComponent("contents", isDirectory: true)
        try FileManager.default.createDirectory(at: txtContents, withIntermediateDirectories: true)
        try Data("絕望教室 第一章 正文内容。".utf8).write(to: txtDir.appendingPathComponent("original.txt"))
        try Data("正文内容。".utf8).write(to: txtContents.appendingPathComponent("ch1.txt"))

        let pdfBook = LocalBook(
            id: pdfID,
            title: "本地PDF手册",
            author: "PDF作者",
            format: .pdf,
            chapters: [],
            navigation: [],
            coverPath: nil,
            customCoverPath: "custom-cover.png",
            importedAt: Date(timeIntervalSince1970: 1_700_000_000),
            groupID: nil
        )
        let txtBook = LocalBook(
            id: txtID,
            title: "絕望教室",
            author: "繁體作者",
            format: .txt,
            chapters: [LocalBook.Chapter(path: "ch1.txt", title: "第一章")],
            navigation: [],
            coverPath: nil,
            importedAt: Date(timeIntervalSince1970: 1_700_000_100),
            groupID: nil
        )
        let indexData = try JSONEncoder().encode([pdfBook, txtBook])
        try indexData.write(to: root.appendingPathComponent("library.json"))

        let gateSuite = "lan-opds-gate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: gateSuite)!
        defer { defaults.removePersistentDomain(forName: gateSuite) }
        let gate = await makeUnlockedLANTestGate(defaults: defaults)

        let library = LocalBookLibrary(rootURL: root)
        let service = LANReadingService(library: library, makeOnlineReading: { nil }, premiumGate: gate, localOnly: true)
        await service.prepare()
        service.start()
        defer { service.stop() }
        #expect(await waitUntilLANServiceRunning(service))
        #expect(service.opdsSharedCount == 2)
        #expect(service.opdsURL?.hasSuffix("/opds") == true)

        // 网页端仍不暴露 PDF，仅包含 TXT。
        let sessionReply = await service.respond(to: .init(method: "POST", route: "/api/v1/session", body: Data("{}".utf8), userAgent: "Mozilla/5.0"))
        #expect(sessionReply.status == 200)
        let sessionJSON = try #require(JSONSerialization.jsonObject(with: sessionReply.body) as? [String: Any])
        let webBooks = try #require(sessionJSON["books"] as? [[String: Any]])
        #expect(webBooks.count == 1)
        #expect(webBooks.first?["title"] as? String == "絕望教室")
        #expect(!webBooks.contains { ($0["format"] as? String) == "pdf" })

        // /opds 导航目录
        let rootReply = await service.respond(to: .init(method: "GET", route: "/opds", userAgent: "KOReader/2024.07 (Kindle)"))
        #expect(rootReply.status == 200)
        #expect(rootReply.mime.hasPrefix(LANOPDSCatalog.navigationLinkMIME))
        let rootXML = String(decoding: rootReply.body, as: UTF8.self)
        #expect(rootXML.contains("/opds/all"))
        #expect(rootXML.contains("/opds/shelf/primary"))
        #expect(rootXML.contains("/opds/opensearch.xml"))

        // /opds/opensearch.xml
        let openSearchReply = await service.respond(to: .init(method: "GET", route: "/opds/opensearch.xml"))
        #expect(openSearchReply.status == 200)
        #expect(openSearchReply.mime.hasPrefix(LANOPDSCatalog.openSearchMIME))
        let openSearchXML = String(decoding: openSearchReply.body, as: UTF8.self)
        #expect(openSearchXML.contains("/opds/search?q={searchTerms}"))

        // /opds/all 与 /opds/shelf/primary
        for route in ["/opds/all", "/opds/shelf/primary"] {
            let reply = await service.respond(to: .init(method: "GET", route: route))
            #expect(reply.status == 200)
            #expect(reply.mime.hasPrefix(LANOPDSCatalog.acquisitionLinkMIME))
            let xml = String(decoding: reply.body, as: UTF8.self)
            #expect(xml.contains("type=\"application/pdf\""))
            #expect(xml.contains("type=\"text/plain\""))
            #expect(!xml.contains("text/plain;"))
            #expect(!xml.contains("application/octet-stream"))
        }

        // /opds/search?q=简体词 命中繁体书名与繁体作者
        let searchTitleReply = await service.respond(to: .init(method: "GET", route: "/opds/search", queryItems: ["q": "绝望"]))
        #expect(searchTitleReply.status == 200)
        let searchTitleXML = String(decoding: searchTitleReply.body, as: UTF8.self)
        #expect(searchTitleXML.contains("絕望教室"))
        #expect(!searchTitleXML.contains("本地PDF手册"))

        let searchAuthorReply = await service.respond(to: .init(method: "GET", route: "/opds/search", queryItems: ["q": "繁体"]))
        #expect(searchAuthorReply.status == 200)
        let searchAuthorXML = String(decoding: searchAuthorReply.body, as: UTF8.self)
        #expect(searchAuthorXML.contains("絕望教室"))
        #expect(!searchAuthorXML.contains("本地PDF手册"))

        // 提取 PDF publicID，校验流式下载与封面返回
        let allReply = await service.respond(to: .init(method: "GET", route: "/opds/all"))
        let allXML = String(decoding: allReply.body, as: UTF8.self)
        let pdfPublicID = try #require(extractOPDSDownloadPublicID(from: allXML, fileExtension: "pdf"))

        let downloadReply = await service.respond(to: .init(method: "GET", route: "/opds/download/\(pdfPublicID).pdf"))
        #expect(downloadReply.status == 200)
        #expect(downloadReply.mime == "application/pdf")
        if case .file(let url, let byteCount, let deleteWhenDone) = downloadReply.payload {
            #expect(!deleteWhenDone)
            #expect(byteCount == Int64(pdfData.count))
            #expect((try? Data(contentsOf: url)) == pdfData)
        } else {
            Issue.record("PDF 下载应使用 .file 流式负载")
        }
        let disposition = downloadReply.extraHeaders.first { $0.0.lowercased() == "content-disposition" }?.1
        #expect(disposition?.contains("attachment;") == true)
        #expect(disposition?.contains("filename*=UTF-8''") == true)

        let coverReply = await service.respond(to: .init(method: "GET", route: "/api/v1/cover/\(pdfPublicID)"))
        #expect(coverReply.status == 200)
        #expect(coverReply.mime == "image/png")
        #expect(coverReply.body == coverData)
    }

    @MainActor
    @Test func opdsOnlineBookDownloadsCachedChaptersAndRejectsUncachedWith409() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lan-opds-online-\(UUID().uuidString)", isDirectory: true)
        let libRoot = tempRoot.appendingPathComponent("library", isDirectory: true)
        let cacheRoot = tempRoot.appendingPathComponent("chapter-cache", isDirectory: true)
        let coverRoot = tempRoot.appendingPathComponent("covers", isDirectory: true)
        let extractRoot = tempRoot.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: libRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: coverRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dbName = "lan-opds-online-\(UUID().uuidString).sqlite"
        let database = Database(filename: dbName)
        let dbBase = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dbURL = dbBase.appendingPathComponent("mtsk", isDirectory: true).appendingPathComponent(dbName)

        let cache = SQLiteCacheRepository(database: database, fileStore: ChapterContentFileStore(rootURL: cacheRoot))
        let progress = SQLiteProgressRepository(database: database)
        let sourceRepository = SQLiteSourceRepository(database: database)
        let coverStore = CoverStore(directoryURL: coverRoot)
        let onlineReading = LANOnlineReading(
            cache: cache,
            progress: progress,
            sourceRepository: sourceRepository,
            coverStore: coverStore
        )

        let sourceID = "opds-test-\(UUID().uuidString.prefix(8))"
        let bookADetailURL = "https://example.invalid/opds-book-a"
        let bookAID = "\(sourceID)::\(bookADetailURL)"
        let bookBID = "\(sourceID)::https://example.invalid/opds-book-b"
        let chapterURL = "https://example.invalid/opds-book-a/ch1"
        let seededAt = Date(timeIntervalSince1970: 1_700_000_000)

        try await progress.saveReplacingNewer(makeOPDSTestOnlineProgress(
            bookID: bookAID, title: "已缓存测试书", author: "作者甲",
            chapterURL: chapterURL, chapterTitle: "第一章 启程", updatedAt: seededAt
        ))
        try await progress.saveReplacingNewer(makeOPDSTestOnlineProgress(
            bookID: bookBID, title: "未缓存测试书", author: "作者乙",
            chapterURL: "https://example.invalid/opds-book-b/ch1", chapterTitle: "第一章", updatedAt: seededAt
        ))

        try await cache.saveChapterList(ChapterListCacheEntry(
            sourceID: sourceID,
            chapterListURL: bookADetailURL,
            chapters: [
                ChapterItem(
                    sourceID: sourceID,
                    title: "第一章 启程",
                    url: chapterURL,
                    detailUrl: bookADetailURL,
                    bookUrl: bookAID,
                    index: 0
                )
            ],
            fetchedAt: seededAt,
            tocHtml: nil
        ))
        try await cache.save(ChapterCacheEntry(
            sourceID: sourceID,
            chapterURL: chapterURL,
            bookURL: bookAID,
            title: "第一章 启程",
            rawContent: "",
            cleanContent: "第一段正文 & 甲<img src=\"https://example.invalid/pic.png\">第二段\u{200B}内容\r\n第三段\u{3000}内容",
            fetchedAt: seededAt
        ))

        let gateSuite = "lan-opds-online-gate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: gateSuite)!
        defer { defaults.removePersistentDomain(forName: gateSuite) }
        let gate = await makeUnlockedLANTestGate(defaults: defaults)

        let library = LocalBookLibrary(rootURL: libRoot)
        let service = LANReadingService(
            library: library,
            makeOnlineReading: { onlineReading },
            premiumGate: gate,
            localOnly: true
        )
        await service.prepare()
        service.start()
        var exportedTempFileURL: URL?
        do {
            #expect(await waitUntilLANServiceRunning(service))
            let allReply = await service.respond(to: .init(method: "GET", route: "/opds/all"))
            #expect(allReply.status == 200)
            let allXML = String(decoding: allReply.body, as: UTF8.self)
            let bookAPublicID = try #require(extractOPDSDownloadPublicID(from: allXML, title: "已缓存测试书", fileExtension: "epub"))
            let bookBPublicID = try #require(extractOPDSDownloadPublicID(from: allXML, title: "未缓存测试书", fileExtension: "epub"))

            // 书 A：流式 EPUB 下载成功、未压缩 mimetype 头合法、可解压出净化后章节 XHTML。
            let downloadA = await service.respond(to: .init(method: "GET", route: "/opds/download/\(bookAPublicID).epub"))
            #expect(downloadA.status == 200)
            #expect(downloadA.mime == "application/epub+zip")
            let dispositionA = downloadA.extraHeaders.first { $0.0.lowercased() == "content-disposition" }?.1
            #expect(dispositionA?.contains("attachment;") == true)
            #expect(dispositionA?.contains("filename*=UTF-8''") == true)

            if case .file(let epubURL, let byteCount, let deleteWhenDone) = downloadA.payload {
                exportedTempFileURL = epubURL
                #expect(deleteWhenDone)
                #expect(byteCount > 58)
                let epubData = try Data(contentsOf: epubURL)
                #expect(Int64(epubData.count) == byteCount)
                let bytes = [UInt8](epubData.prefix(58))
                try #require(bytes.count >= 58)
                #expect(bytes[8] == 0 && bytes[9] == 0)
                #expect(Data(bytes[30..<38]) == Data("mimetype".utf8))
                #expect(Data(bytes[38..<58]) == Data("application/epub+zip".utf8))

                try FileManager.default.createDirectory(at: extractRoot, withIntermediateDirectories: true)
                try LibArchiveReader.shared.extractPublication(archivePath: epubURL.path, to: extractRoot)
                let chapterURLInZip = extractRoot.appendingPathComponent("OEBPS/chapter1.xhtml")
                let chapterXHTML = try String(contentsOf: chapterURLInZip, encoding: .utf8)
                #expect(chapterXHTML.contains("<p>第一段正文 &amp; 甲</p>"))
                #expect(chapterXHTML.contains("<p>第二段内容</p>"))
                #expect(chapterXHTML.contains("<p>第三段 内容</p>"))
                #expect(!chapterXHTML.contains("<img"))
                #expect(!chapterXHTML.contains("\u{200B}"))
            } else {
                Issue.record("在线书 EPUB 导出应使用 .file 临时文件负载")
            }

            // 书 B：0 缓存章节返回 HTTP 409 并提示先离线缓存。
            let downloadB = await service.respond(to: .init(method: "GET", route: "/opds/download/\(bookBPublicID).epub"))
            #expect(downloadB.status == 409)
            let bodyB = String(decoding: downloadB.body, as: UTF8.self)
            #expect(bodyB.contains("离线缓存"))
        } catch {
            service.stop()
            if let exportedTempFileURL { try? FileManager.default.removeItem(at: exportedTempFileURL) }
            await database.closeForAppReset()
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: dbURL.path + suffix)
            }
            throw error
        }
        service.stop()
        if let exportedTempFileURL { try? FileManager.default.removeItem(at: exportedTempFileURL) }
        await database.closeForAppReset()
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbURL.path + suffix)
        }
    }

    @MainActor
    @Test func opdsRespectsSessionRevocationAndProEntitlement() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lan-opds-auth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let pdfID = String(repeating: "c", count: 64)
        let pdfDir = root.appendingPathComponent(pdfID, isDirectory: true)
        try FileManager.default.createDirectory(at: pdfDir, withIntermediateDirectories: true)
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdfDir.appendingPathComponent("original.pdf"))
        let pdfBook = LocalBook(
            id: pdfID,
            title: "权限验证PDF",
            author: "测试",
            format: .pdf,
            chapters: [],
            navigation: [],
            coverPath: nil,
            importedAt: Date(timeIntervalSince1970: 1_700_000_000),
            groupID: nil
        )
        try JSONEncoder().encode([pdfBook]).write(to: root.appendingPathComponent("library.json"))

        let client = LANEntitlementTestClient()
        await client.setSnapshots([.init(productID: PremiumProduct.proLifetime.rawValue)])
        let store = EntitlementStore(client: client, buildPolicy: .storeKit)
        await store.refreshEntitlements()
        let suite = "lan-opds-pro-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PremiumAvailability.entryVisibleKey)
        let gate = PremiumGate(entitlements: store, defaults: defaults)

        let library = LocalBookLibrary(rootURL: root)
        let service = LANReadingService(library: library, makeOnlineReading: { nil }, premiumGate: gate, localOnly: true)
        defer { service.stop() }
        await service.prepare()

        // 1. 停止状态下访问 /opds 返回 503。
        service.start()
        #expect(await waitUntilLANServiceRunning(service))
        service.stop()
        let stoppedReply = await service.respond(to: .init(method: "GET", route: "/opds"))
        #expect(stoppedReply.status == 503)

        // 2. 启动后撤销 Pro 权益，再次访问 /opds 返回 403 且停止共享。
        service.start()
        #expect(await waitUntilLANServiceRunning(service))
        #expect(service.isSharing)
        await client.setSnapshots([])
        await store.refreshEntitlements()
        let revokedReply = await service.respond(to: .init(method: "GET", route: "/opds"))
        #expect(revokedReply.status == 403)
        #expect(!service.isSharing)
    }

    @MainActor
    @Test func opdsOnlineBookMatchesCachedChapterStoredWithDetailURLWhenChapterBookURLIsNil() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lan-opds-detailurl-\(UUID().uuidString)", isDirectory: true)
        let libRoot = tempRoot.appendingPathComponent("library", isDirectory: true)
        let cacheRoot = tempRoot.appendingPathComponent("chapter-cache", isDirectory: true)
        let coverRoot = tempRoot.appendingPathComponent("covers", isDirectory: true)
        let extractRoot = tempRoot.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: libRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: coverRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dbName = "lan-opds-detailurl-\(UUID().uuidString).sqlite"
        let database = Database(filename: dbName)
        let dbBase = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dbURL = dbBase.appendingPathComponent("mtsk", isDirectory: true).appendingPathComponent(dbName)

        let cache = SQLiteCacheRepository(database: database, fileStore: ChapterContentFileStore(rootURL: cacheRoot))
        let progress = SQLiteProgressRepository(database: database)
        let sourceRepository = SQLiteSourceRepository(database: database)
        let coverStore = CoverStore(directoryURL: coverRoot)
        let onlineReading = LANOnlineReading(
            cache: cache,
            progress: progress,
            sourceRepository: sourceRepository,
            coverStore: coverStore
        )

        let sourceID = "opds-detail-\(UUID().uuidString.prefix(8))"
        let detailURL = "https://example.invalid/reader-book-1"
        let bookID = "\(sourceID)::\(detailURL)"
        let chapterURL = "https://example.invalid/reader-book-1/ch1"
        let seededAt = Date(timeIntervalSince1970: 1_700_000_500)

        try await progress.saveReplacingNewer(makeOPDSTestOnlineProgress(
            bookID: bookID, title: "详情键缓存书", author: "作者丙",
            chapterURL: chapterURL, chapterTitle: "第一章 实机键", updatedAt: seededAt
        ))
        // 模拟阅读器/目录页真实落库：ChapterItem.bookUrl 为 nil，缓存行以不带 sourceID 前缀的 detailURL 为 bookURL。
        try await cache.saveChapterList(ChapterListCacheEntry(
            sourceID: sourceID,
            chapterListURL: detailURL,
            chapters: [
                ChapterItem(
                    sourceID: sourceID,
                    title: "第一章 实机键",
                    url: chapterURL,
                    detailUrl: detailURL,
                    bookUrl: nil,
                    index: 0
                )
            ],
            fetchedAt: seededAt,
            tocHtml: nil
        ))
        try await cache.save(ChapterCacheEntry(
            sourceID: sourceID,
            chapterURL: chapterURL,
            bookURL: detailURL,
            title: "第一章 实机键",
            rawContent: "",
            cleanContent: "不带来源前缀的缓存正文。",
            fetchedAt: seededAt
        ))

        let gateSuite = "lan-opds-detailurl-gate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: gateSuite)!
        defer { defaults.removePersistentDomain(forName: gateSuite) }
        let gate = await makeUnlockedLANTestGate(defaults: defaults)

        let library = LocalBookLibrary(rootURL: libRoot)
        let service = LANReadingService(
            library: library,
            makeOnlineReading: { onlineReading },
            premiumGate: gate,
            localOnly: true
        )
        await service.prepare()
        service.start()
        var exportedTempFileURL: URL?
        do {
            #expect(await waitUntilLANServiceRunning(service))
            let allReply = await service.respond(to: .init(method: "GET", route: "/opds/all"))
            #expect(allReply.status == 200)
            let allXML = String(decoding: allReply.body, as: UTF8.self)
            let publicID = try #require(extractOPDSDownloadPublicID(from: allXML, title: "详情键缓存书", fileExtension: "epub"))

            let download = await service.respond(to: .init(method: "GET", route: "/opds/download/\(publicID).epub"))
            #expect(download.status == 200)
            #expect(download.mime == "application/epub+zip")
            if case .file(let epubURL, let byteCount, let deleteWhenDone) = download.payload {
                exportedTempFileURL = epubURL
                #expect(deleteWhenDone)
                #expect(byteCount > 58)
                try FileManager.default.createDirectory(at: extractRoot, withIntermediateDirectories: true)
                try LibArchiveReader.shared.extractPublication(archivePath: epubURL.path, to: extractRoot)
                let chapterXHTML = try String(contentsOf: extractRoot.appendingPathComponent("OEBPS/chapter1.xhtml"), encoding: .utf8)
                #expect(chapterXHTML.contains("<p>不带来源前缀的缓存正文。</p>"))
            } else {
                Issue.record("在线书 EPUB 导出应使用 .file 临时文件负载")
            }
        } catch {
            service.stop()
            if let exportedTempFileURL { try? FileManager.default.removeItem(at: exportedTempFileURL) }
            await database.closeForAppReset()
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: dbURL.path + suffix)
            }
            throw error
        }
        service.stop()
        if let exportedTempFileURL { try? FileManager.default.removeItem(at: exportedTempFileURL) }
        await database.closeForAppReset()
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbURL.path + suffix)
        }
    }

    @Test func koreaderClientBoundaryValidationAndCSRFProtection() {
        let authority = "192.168.1.23:9876"
        let hostOnly = ["host": authority]

        // 插件包仅允许 GET / HEAD + 本机 Host
        for method in ["GET", "HEAD"] {
            #expect(LANHTTP.validate(method: method, path: LANHTTP.koreaderPluginPath, headers: hostOnly, authority: authority) == nil)
        }
        #expect(LANHTTP.validate(method: "POST", path: LANHTTP.koreaderPluginPath, headers: hostOnly, authority: authority)?.status == 404)
        #expect(LANHTTP.validate(method: "GET", path: LANHTTP.koreaderPluginPath, headers: ["host": "192.168.1.99:9876"], authority: authority)?.status == 403)
        #expect(LANHTTP.validate(method: "GET", path: LANHTTP.koreaderPluginPath, headers: ["host": authority, "transfer-encoding": "chunked"], authority: authority)?.status == 403)

        // KOReader 原生插件（无 Origin，携带 X-HJMY-Client）允许访问 /api/v1/*（含换源路由）
        let koreaderPost = [
            "host": authority,
            "x-hjmy-client": "koreader/1.0",
            "content-type": "application/json; charset=utf-8",
            "content-length": "32"
        ]
        for route in [
            "/api/v1/session",
            "/api/v1/catalog",
            "/api/v1/chapter",
            "/api/v1/progress",
            "/api/v1/sources/candidates",
            "/api/v1/sources/switch"
        ] {
            #expect(LANHTTP.validate(method: "POST", path: route, headers: koreaderPost, authority: authority) == nil)
        }

        // 防御浏览器 CSRF：即使同时附带 X-HJMY-Client，只要存在跨源 Origin 或 Origin: null 仍必须拒绝 403
        for badOrigin in ["http://evil.example", "https://evil.example", "null"] {
            var csrf = koreaderPost
            csrf["origin"] = badOrigin
            #expect(LANHTTP.validate(method: "POST", path: "/api/v1/progress", headers: csrf, authority: authority)?.status == 403)
            #expect(LANHTTP.validate(method: "POST", path: "/api/v1/sources/switch", headers: csrf, authority: authority)?.status == 403)
        }

        // 非法或缺失客户端头均拒绝 403
        var missingClient = koreaderPost
        missingClient.removeValue(forKey: "x-hjmy-client")
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/session", headers: missingClient, authority: authority)?.status == 403)

        for badClient in ["", "browser/1.0", "koreader/1.0;evil", "koreader/" + String(repeating: "a", count: 70)] {
            var bad = koreaderPost
            bad["x-hjmy-client"] = badClient
            #expect(LANHTTP.validate(method: "POST", path: "/api/v1/session", headers: bad, authority: authority)?.status == 403)
        }
    }

    @MainActor
    @Test func koreaderPluginDownloadServesValidZipAndRespectsProGate() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lan-koreader-zip-\(UUID().uuidString)", isDirectory: true)
        let extractRoot = root.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let txtID = String(repeating: "b", count: 64)
        let txtDir = root.appendingPathComponent(txtID, isDirectory: true)
        try FileManager.default.createDirectory(at: txtDir, withIntermediateDirectories: true)
        try Data("第一章\n正文内容".utf8).write(to: txtDir.appendingPathComponent("book.txt"))
        let txtBook = LocalBook(
            id: txtID,
            title: "本地样书",
            author: "作者甲",
            format: .txt,
            fileSize: 20,
            importedAt: Date(timeIntervalSince1970: 1_700_000_000),
            chapters: [LocalBookChapter(id: "c0", title: "第一章", path: "0:20", index: 0)]
        )
        try JSONEncoder().encode([txtBook]).write(to: root.appendingPathComponent("library.json"))

        let client = LANEntitlementTestClient()
        await client.setSnapshots([.init(productID: PremiumProduct.proLifetime.rawValue)])
        let store = EntitlementStore(client: client, buildPolicy: .storeKit)
        await store.refreshEntitlements()
        let suite = "lan-koreader-zip-gate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PremiumAvailability.entryVisibleKey)
        let gate = PremiumGate(entitlements: store, defaults: defaults)

        let library = LocalBookLibrary(rootURL: root)
        let service = LANReadingService(library: library, makeOnlineReading: { nil }, premiumGate: gate, localOnly: true)
        defer { service.stop() }
        await service.prepare()

        service.start()
        #expect(await waitUntilLANServiceRunning(service))
        #expect(service.koreaderPluginURL?.hasSuffix(LANHTTP.koreaderPluginPath) == true)

        let reply = await service.respond(to: .init(
            method: "GET",
            route: LANHTTP.koreaderPluginPath,
            userAgent: "KOReader/hjmy.koplugin/1.1 (PocketBook)"
        ))
        #expect(reply.status == 200)
        #expect(reply.mime == "application/zip")
        #expect(reply.extraHeaders.contains { $0.0 == "Content-Disposition" && $0.1.contains("hjmy.koplugin.zip") })
        #expect(service.visits.contains { $0.name == "PocketBook · KOReader" })

        let zipURL = root.appendingPathComponent("hjmy.koplugin.zip")
        try reply.body.write(to: zipURL)
        try FileManager.default.createDirectory(at: extractRoot, withIntermediateDirectories: true)
        try LibArchiveReader.shared.extractPublication(archivePath: zipURL.path, to: extractRoot)
        let metaLua = try String(contentsOf: extractRoot.appendingPathComponent("hjmy.koplugin/_meta.lua"), encoding: .utf8)
        let mainLua = try String(contentsOf: extractRoot.appendingPathComponent("hjmy.koplugin/main.lua"), encoding: .utf8)
        #expect(metaLua.contains("name = \"hjmy\""))
        #expect(mainLua.contains("reloadDocument"))
        #expect(mainLua.contains("showSourceSwitchFlow"))

        // 插件内置 OTA JSON 接口返回完整文件列表与一致版本号
        let otaReply = await service.respond(to: .init(
            method: "POST",
            route: "/api/v1/koreader/plugin",
            body: Data("{}".utf8),
            userAgent: "KOReader/hjmy.koplugin/1.2 (Kindle)"
        ))
        #expect(otaReply.status == 200)
        let otaJSON = try #require(try JSONSerialization.jsonObject(with: otaReply.body) as? [String: Any])
        #expect(otaJSON["version"] as? String == LANKOReaderPluginBundle.version)
        let otaFiles = try #require(otaJSON["files"] as? [[String: String]])
        #expect(otaFiles.count == LANKOReaderPluginBundle.files.count)

        // 撤销 Pro 权益后立即拒绝下载并停服
        await client.setSnapshots([])
        await store.refreshEntitlements()
        let revoked = await service.respond(to: .init(method: "GET", route: LANHTTP.koreaderPluginPath))
        #expect(revoked.status == 403)
        #expect(!service.isSharing)
    }

    @MainActor
    @Test func onlineCatalogReturnsFreshPhoneProgressAndSupportsKOReaderWriteback() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lan-koreader-sync-\(UUID().uuidString)", isDirectory: true)
        let libRoot = tempRoot.appendingPathComponent("library", isDirectory: true)
        let cacheRoot = tempRoot.appendingPathComponent("chapter-cache", isDirectory: true)
        let coverRoot = tempRoot.appendingPathComponent("covers", isDirectory: true)
        try FileManager.default.createDirectory(at: libRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: coverRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dbName = "lan-koreader-sync-\(UUID().uuidString).sqlite"
        let database = Database(filename: dbName)
        let dbBase = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dbURL = dbBase.appendingPathComponent("mtsk", isDirectory: true).appendingPathComponent(dbName)

        let cache = SQLiteCacheRepository(database: database, fileStore: ChapterContentFileStore(rootURL: cacheRoot))
        let progress = SQLiteProgressRepository(database: database)
        let sourceRepository = SQLiteSourceRepository(database: database)
        let coverStore = CoverStore(directoryURL: coverRoot)
        let onlineReading = LANOnlineReading(
            cache: cache,
            progress: progress,
            sourceRepository: sourceRepository,
            coverStore: coverStore
        )

        let sourceID = "ko-sync-\(UUID().uuidString.prefix(8))"
        let detailURL = "https://example.invalid/sync-book"
        let bookID = "\(sourceID)::\(detailURL)"
        let chURLs = [
            "https://example.invalid/sync-book/ch1",
            "https://example.invalid/sync-book/ch2",
            "https://example.invalid/sync-book/ch3"
        ]
        let seededAt = Date(timeIntervalSince1970: 1_700_001_000)

        try await progress.saveReplacingNewer(makeOnlineProgress(
            bookID: bookID, chapterIndex: 0, chapterURL: chURLs[0],
            chapterTitle: "第一章", textOffset: 5, updatedAt: seededAt
        ))
        try await cache.saveChapterList(ChapterListCacheEntry(
            sourceID: sourceID,
            chapterListURL: detailURL,
            chapters: chURLs.enumerated().map { idx, url in
                ChapterItem(sourceID: sourceID, title: "第\(idx + 1)章", url: url, detailUrl: detailURL, bookUrl: nil, index: idx)
            },
            fetchedAt: seededAt,
            tocHtml: nil
        ))
        for (idx, url) in chURLs.enumerated() {
            try await cache.save(ChapterCacheEntry(
                sourceID: sourceID,
                chapterURL: url,
                bookURL: detailURL,
                title: "第\(idx + 1)章",
                rawContent: "",
                cleanContent: "第\(idx + 1)章正文第一段内容很长足够测试偏移。\n第二段继续阅读验证同步。",
                fetchedAt: seededAt
            ))
        }

        let gateSuite = "lan-koreader-sync-gate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: gateSuite)!
        defer { defaults.removePersistentDomain(forName: gateSuite) }
        let gate = await makeUnlockedLANTestGate(defaults: defaults)

        let library = LocalBookLibrary(rootURL: libRoot)
        let service = LANReadingService(
            library: library,
            makeOnlineReading: { onlineReading },
            premiumGate: gate,
            localOnly: true
        )
        await service.prepare()
        service.start()

        do {
            #expect(await waitUntilLANServiceRunning(service))

            // 1. 拉取会话获取 publicID，并验证 pluginVersion / queryCanonical（繁简归一）与 lastReadAt 字段
            let sessionReply = await service.respond(to: .init(
                method: "POST",
                route: "/api/v1/session",
                body: Data("{\"query\":\"在線\"}".utf8),
                userAgent: "KOReader/hjmy.koplugin/1.2 (Kindle)"
            ))
            #expect(sessionReply.status == 200)
            let sessionJSON = try #require(try JSONSerialization.jsonObject(with: sessionReply.body) as? [String: Any])
            #expect(sessionJSON["pluginVersion"] as? String == LANKOReaderPluginBundle.version)
            let queryCanonical = try #require(sessionJSON["queryCanonical"] as? String)
            let books = try #require(sessionJSON["books"] as? [[String: Any]])
            let firstBook = try #require(books.first)
            let publicID = try #require(firstBook["id"] as? String)
            #expect((firstBook["searchKey"] as? String)?.contains(queryCanonical) == true)
            #expect((firstBook["lastReadAt"] as? Double ?? 0) > 0)

            // 2. 首次打开目录并预取第 0 章（记录此时缓存下的 ch0ContentRev）
            let catBody = try JSONSerialization.data(withJSONObject: ["bookId": publicID])
            let cat1 = await service.respond(to: .init(method: "POST", route: "/api/v1/catalog", body: catBody))
            #expect(cat1.status == 200)
            let cat1JSON = try #require(try JSONSerialization.jsonObject(with: cat1.body) as? [String: Any])
            let resume1 = try #require(cat1JSON["resume"] as? [String: Any])
            #expect(resume1["index"] as? Int == 0)
            #expect(resume1["offset"] as? Int == 5)

            let ch0Reply = await service.respond(to: .init(
                method: "POST",
                route: "/api/v1/chapter",
                body: try JSONSerialization.data(withJSONObject: ["bookId": publicID, "index": 0, "position": 0])
            ))
            #expect(ch0Reply.status == 200)
            let ch0JSON = try #require(try JSONSerialization.jsonObject(with: ch0Reply.body) as? [String: Any])
            let ch0ContentRev = try #require(ch0JSON["revision"] as? String)

            // 3. 手机端阅读推进到第 2 章（索引 2）offset 12
            try await progress.save(makeOnlineProgress(
                bookID: bookID, chapterIndex: 2, chapterURL: chURLs[2],
                chapterTitle: "第3章", textOffset: 12, updatedAt: seededAt.addingTimeInterval(60)
            ))

            // 4. KOReader 再次拉目录，必须拿到手机最新断点（索引 2、offset 12），不能停留在缓存的旧 opened 进度
            let cat2 = await service.respond(to: .init(method: "POST", route: "/api/v1/catalog", body: catBody))
            #expect(cat2.status == 200)
            let cat2JSON = try #require(try JSONSerialization.jsonObject(with: cat2.body) as? [String: Any])
            let resume2 = try #require(cat2JSON["resume"] as? [String: Any])
            let freshBaseRev = try #require(cat2JSON["progressRevision"] as? String)
            #expect(resume2["index"] as? Int == 2)
            #expect(resume2["offset"] as? Int == 12)

            // 5. 拉取第 2 章正文并由 KOReader 回写进度到 offset 18
            let chBody = try JSONSerialization.data(withJSONObject: ["bookId": publicID, "index": 2, "position": 0])
            let chReply = await service.respond(to: .init(method: "POST", route: "/api/v1/chapter", body: chBody))
            #expect(chReply.status == 200)
            let chJSON = try #require(try JSONSerialization.jsonObject(with: chReply.body) as? [String: Any])
            let contentRev = try #require(chJSON["revision"] as? String)

            let saveBody = try JSONSerialization.data(withJSONObject: [
                "bookId": publicID,
                "index": 2,
                "offset": 18,
                "contentRevision": contentRev,
                "baseRevision": freshBaseRev
            ])
            let saveReply = await service.respond(to: .init(
                method: "POST",
                route: "/api/v1/progress",
                body: saveBody,
                userAgent: "KOReader/hjmy.koplugin/1.1 (Kindle)"
            ))
            #expect(saveReply.status == 200)
            let saveReplyJSON = try #require(try JSONSerialization.jsonObject(with: saveReply.body) as? [String: Any])
            let revAfterSave = try #require(saveReplyJSON["revision"] as? String)
            let stored = try #require(try await progress.fetch(bookID: bookID))
            #expect(stored.locator?.chapterIndex == 2)
            #expect(stored.locator?.textOffset == 18)

            // 6. 复用旧 baseRevision 再次写入必须触发 409 冲突保护
            let staleReply = await service.respond(to: .init(method: "POST", route: "/api/v1/progress", body: saveBody))
            #expect(staleReply.status == 409)

            // 7. 重启局域网服务清空内存 onlineOpened 后，预缓存章旧 ch0ContentRev 仍有效且懒恢复不报 401/409
            service.stop()
            service.start()
            #expect(await waitUntilLANServiceRunning(service))
            let cachedSaveAfterRestart = await service.respond(to: .init(
                method: "POST",
                route: "/api/v1/progress",
                body: try JSONSerialization.data(withJSONObject: [
                    "bookId": publicID,
                    "index": 0,
                    "offset": 8,
                    "contentRevision": ch0ContentRev,
                    "baseRevision": revAfterSave
                ]),
                userAgent: "KOReader/hjmy.koplugin/1.2 (Kindle)"
            ))
            #expect(cachedSaveAfterRestart.status == 200)

            // 8. 共享运行中手机书架新增书籍，无需重启服务即可在下次 /api/v1/session 自动可见
            let addedBookID = "\(sourceID)::https://example.invalid/sync-book-added"
            try await progress.saveReplacingNewer(makeOPDSTestOnlineProgress(
                bookID: addedBookID,
                title: "共享期间新加书",
                author: "新作者",
                chapterURL: "https://example.invalid/sync-book-added/ch1",
                chapterTitle: "第一章",
                updatedAt: seededAt.addingTimeInterval(120)
            ))
            let refreshedSession = await service.respond(to: .init(
                method: "POST",
                route: "/api/v1/session",
                body: Data("{}".utf8)
            ))
            let refreshedJSON = try #require(try JSONSerialization.jsonObject(with: refreshedSession.body) as? [String: Any])
            let refreshedBooks = try #require(refreshedJSON["books"] as? [[String: Any]])
            #expect(refreshedBooks.contains { ($0["title"] as? String) == "共享期间新加书" })
        } catch {
            service.stop()
            await database.closeForAppReset()
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: dbURL.path + suffix)
            }
            throw error
        }
        service.stop()
        await database.closeForAppReset()
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbURL.path + suffix)
        }
    }

    @MainActor
    @Test func koreaderSourceSwitchListsCandidatesHandlesConflictAndMigratesBookRegistration() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lan-koreader-switch-\(UUID().uuidString)", isDirectory: true)
        let libRoot = tempRoot.appendingPathComponent("library", isDirectory: true)
        let cacheRoot = tempRoot.appendingPathComponent("chapter-cache", isDirectory: true)
        let coverRoot = tempRoot.appendingPathComponent("covers", isDirectory: true)
        try FileManager.default.createDirectory(at: libRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: coverRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 同时放一本本地书，验证本地书调用换源接口必须返回 422 unsupported。
        let txtID = String(repeating: "c", count: 64)
        let txtDir = libRoot.appendingPathComponent(txtID, isDirectory: true)
        try FileManager.default.createDirectory(at: txtDir, withIntermediateDirectories: true)
        try Data("第一章\n本地正文".utf8).write(to: txtDir.appendingPathComponent("book.txt"))
        let txtBook = LocalBook(
            id: txtID,
            title: "本地样书",
            author: "作者甲",
            format: .txt,
            fileSize: 20,
            importedAt: Date(timeIntervalSince1970: 1_700_000_000),
            chapters: [LocalBookChapter(id: "c0", title: "第一章", path: "0:20", index: 0)]
        )
        try JSONEncoder().encode([txtBook]).write(to: libRoot.appendingPathComponent("library.json"))

        let dbName = "lan-koreader-switch-\(UUID().uuidString).sqlite"
        let database = Database(filename: dbName)
        let dbBase = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dbURL = dbBase.appendingPathComponent("mtsk", isDirectory: true).appendingPathComponent(dbName)

        let cache = SQLiteCacheRepository(database: database, fileStore: ChapterContentFileStore(rootURL: cacheRoot))
        let progress = SQLiteProgressRepository(database: database)
        let sourceRepository = SQLiteSourceRepository(database: database)
        let coverStore = CoverStore(directoryURL: coverRoot)

        let oldSourceID = "src-old"
        let newSourceID = "src-new"
        let oldDetailURL = "https://old.example.invalid/book/1"
        let newDetailURL = "https://new.example.invalid/book/9"
        let oldBookID = "\(oldSourceID)::\(oldDetailURL)"
        let newBookID = "\(newSourceID)::\(newDetailURL)"
        let seededAt = Date(timeIntervalSince1970: 1_700_002_000)

        try await progress.saveReplacingNewer(makeOnlineProgress(
            bookID: oldBookID, chapterIndex: 1, chapterURL: "https://old.example.invalid/ch2",
            chapterTitle: "第二章 决战", textOffset: 20, updatedAt: seededAt
        ))
        try await cache.saveChapterList(ChapterListCacheEntry(
            sourceID: oldSourceID,
            chapterListURL: oldDetailURL,
            chapters: [
                ChapterItem(sourceID: oldSourceID, title: "第一章 启程", url: "https://old.example.invalid/ch1", detailUrl: oldDetailURL, index: 0),
                ChapterItem(sourceID: oldSourceID, title: "第二章 决战", url: "https://old.example.invalid/ch2", detailUrl: oldDetailURL, index: 1)
            ],
            fetchedAt: seededAt,
            tocHtml: nil
        ))

        let targetChapters = [
            ChapterItem(sourceID: newSourceID, title: "第一章 启程", url: "https://new.example.invalid/ch1", detailUrl: newDetailURL, index: 0),
            ChapterItem(sourceID: newSourceID, title: "第二章 决战", url: "https://new.example.invalid/ch2", detailUrl: newDetailURL, index: 1),
            ChapterItem(sourceID: newSourceID, title: "第三章 余波", url: "https://new.example.invalid/ch3", detailUrl: newDetailURL, index: 2)
        ]
        try await cache.save(ChapterCacheEntry(
            sourceID: newSourceID,
            chapterURL: targetChapters[1].url,
            bookURL: newDetailURL,
            title: targetChapters[1].title,
            rawContent: "",
            cleanContent: "新书源第二章正文第一段内容很长足够校验。\n第二段继续同步进度。",
            fetchedAt: seededAt
        ))

        let candidate = AlternativeSource(
            sourceID: newSourceID,
            sourceName: "备用优质源",
            detailUrl: newDetailURL,
            weight: 100,
            sourceType: "text",
            matchScore: 5,
            lastChapterTitle: "第三章 余波",
            respondTimeMs: 280,
            bookName: "在线测试书",
            author: "作者"
        )
        let targetDetail = BookDetailModel(
            sourceID: newSourceID,
            sourceName: "备用优质源",
            title: "在线测试书",
            author: "作者",
            chapterListUrl: newDetailURL,
            url: newDetailURL
        )
        let prepared = PreparedSourceSwitch(
            targetSourceID: newSourceID,
            targetBookID: newBookID,
            targetDetailURL: newDetailURL,
            targetChapterListURL: newDetailURL,
            targetDetail: targetDetail,
            targetChapters: targetChapters,
            mappedChapter: targetChapters[1],
            mappingMethod: .titleMatch,
            isFallbackToFirstChapter: false,
            suggestedOffset: 0,
            prefetchedContent: ChapterContentModel(
                sourceID: newSourceID,
                title: targetChapters[1].title,
                rawContent: "",
                cleanContent: "新书源第二章正文第一段内容很长足够校验。\n第二段继续同步进度。",
                nextPageUrl: nil,
                finalURL: nil
            )
        )

        let switchStub = LANSwitchSourceStub(
            candidates: [candidate],
            blockedSource: UnmatchedSwitchSource(sourceID: "src-cf", sourceName: "需验证源", failed: true, isBlocked: true, message: "需要验证"),
            prepared: prepared
        )
        let commitStub = LANCommitSourceSwitchStub(
            progressRepository: progress,
            conflictUntilOverwrite: true
        )

        let onlineReading = LANOnlineReading(
            cache: cache,
            progress: progress,
            sourceRepository: sourceRepository,
            coverStore: coverStore,
            switchSource: switchStub,
            commitSourceSwitch: commitStub
        )

        let gateSuite = "lan-koreader-switch-gate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: gateSuite)!
        defer { defaults.removePersistentDomain(forName: gateSuite) }
        let gate = await makeUnlockedLANTestGate(defaults: defaults)

        let library = LocalBookLibrary(rootURL: libRoot)
        let service = LANReadingService(
            library: library,
            makeOnlineReading: { onlineReading },
            premiumGate: gate,
            localOnly: true
        )
        await service.prepare()
        service.start()

        do {
            #expect(await waitUntilLANServiceRunning(service))

            let sessionReply = await service.respond(to: .init(
                method: "POST",
                route: "/api/v1/session",
                body: Data("{}".utf8),
                userAgent: "KOReader/hjmy.koplugin/1.1 (Kindle)"
            ))
            let sessionJSON = try #require(try JSONSerialization.jsonObject(with: sessionReply.body) as? [String: Any])
            let books = try #require(sessionJSON["books"] as? [[String: Any]])
            let localPublicID = try #require(books.first { ($0["kind"] as? String) == "local" }?["id"] as? String)
            let oldPublicID = try #require(books.first { ($0["kind"] as? String) == "online" }?["id"] as? String)

            // 1. 本地书拒绝换源（422）
            let localCand = await service.respond(to: .init(
                method: "POST",
                route: "/api/v1/sources/candidates",
                body: try JSONSerialization.data(withJSONObject: ["bookId": localPublicID])
            ))
            #expect(localCand.status == 422)

            // 2. 在线书获取候选书源，且不向局域网泄露原始 detailUrl
            let candReply = await service.respond(to: .init(
                method: "POST",
                route: "/api/v1/sources/candidates",
                body: try JSONSerialization.data(withJSONObject: ["bookId": oldPublicID, "refresh": true])
            ))
            #expect(candReply.status == 200)
            let rawCandText = String(decoding: candReply.body, as: UTF8.self)
            #expect(!rawCandText.contains(newDetailURL))
            let candJSON = try #require(try JSONSerialization.jsonObject(with: candReply.body) as? [String: Any])
            #expect(candJSON["blockedCount"] as? Int == 1)
            let candList = try #require(candJSON["candidates"] as? [[String: Any]])
            let candidateId = try #require(candList.first?["candidateId"] as? String)
            #expect(candList.first?["sourceName"] as? String == "备用优质源")

            // 3. 首次提交（overwrite=false）命中目标冲突，返回 409 + code=source_conflict，不破坏旧书注册
            let conflictReply = await service.respond(to: .init(
                method: "POST",
                route: "/api/v1/sources/switch",
                body: try JSONSerialization.data(withJSONObject: [
                    "bookId": oldPublicID,
                    "candidateId": candidateId,
                    "chapterIndex": 1,
                    "overwrite": false
                ])
            ))
            #expect(conflictReply.status == 409)
            let conflictJSON = try #require(try JSONSerialization.jsonObject(with: conflictReply.body) as? [String: Any])
            #expect(conflictJSON["code"] as? String == "source_conflict")
            #expect(conflictJSON["targetSourceName"] as? String == "备用优质源")

            // 4. 用户确认覆盖（overwrite=true）并携带章内比例 chapterFraction=0.5 提交成功，返回新 bookId、映射章节与按比例恢复的偏移
            let switchReply = await service.respond(to: .init(
                method: "POST",
                route: "/api/v1/sources/switch",
                body: try JSONSerialization.data(withJSONObject: [
                    "bookId": oldPublicID,
                    "candidateId": candidateId,
                    "chapterIndex": 1,
                    "chapterFraction": 0.5,
                    "overwrite": true
                ]),
                userAgent: "KOReader/hjmy.koplugin/1.2 (Kindle)"
            ))
            #expect(switchReply.status == 200)
            let switchJSON = try #require(try JSONSerialization.jsonObject(with: switchReply.body) as? [String: Any])
            let newPublicID = try #require(switchJSON["bookId"] as? String)
            #expect(newPublicID != oldPublicID)
            #expect(switchJSON["sourceName"] as? String == "备用优质源")
            let resume = try #require(switchJSON["resume"] as? [String: Any])
            #expect(resume["index"] as? Int == 1)
            let proportionalOffset = try #require(resume["offset"] as? Int)
            #expect(proportionalOffset > 0)
            let newProgressRev = try #require(switchJSON["progressRevision"] as? String)
            let chapterPayload = try #require(switchJSON["chapter"] as? [String: Any])
            let newContentRev = try #require(chapterPayload["revision"] as? String)
            #expect((chapterPayload["text"] as? String)?.contains("新书源第二章正文") == true)

            let storedImmediatelyAfterSwitch = try #require(try await progress.fetch(bookID: newBookID))
            #expect(storedImmediatelyAfterSwitch.locator?.textOffset == proportionalOffset)

            // 5. 旧 bookId 已失效（404），新 bookId 可直接通过 /api/v1/progress 回写进度（200）
            let oldCat = await service.respond(to: .init(
                method: "POST",
                route: "/api/v1/catalog",
                body: try JSONSerialization.data(withJSONObject: ["bookId": oldPublicID])
            ))
            #expect(oldCat.status == 404)

            var syncedEvent: LANExternalProgressSyncEvent?
            let syncObserver = NotificationCenter.default.addObserver(
                forName: .lanReadingProgressDidSync,
                object: nil,
                queue: nil
            ) { notification in
                syncedEvent = LANExternalProgressSyncEvent.decode(from: notification)
            }
            defer { NotificationCenter.default.removeObserver(syncObserver) }

            let saveNewProgress = await service.respond(to: .init(
                method: "POST",
                route: "/api/v1/progress",
                body: try JSONSerialization.data(withJSONObject: [
                    "bookId": newPublicID,
                    "index": 1,
                    "offset": 10,
                    "contentRevision": newContentRev,
                    "baseRevision": newProgressRev
                ])
            ))
            #expect(saveNewProgress.status == 200)
            let storedNew = try #require(try await progress.fetch(bookID: newBookID))
            #expect(storedNew.locator?.chapterIndex == 1)
            #expect(storedNew.locator?.textOffset == 10)
            let receivedSync = try #require(syncedEvent)
            #expect(receivedSync.bookID == newBookID)
            #expect(receivedSync.isLocal == false)
            #expect(receivedSync.chapterIndex == 1)
            #expect(receivedSync.textOffset == 10)
        } catch {
            service.stop()
            await database.closeForAppReset()
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: dbURL.path + suffix)
            }
            throw error
        }
        service.stop()
        await database.closeForAppReset()
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbURL.path + suffix)
        }
    }
}

private struct LANSwitchSourceStub: SwitchBookSourceUseCaseProtocol, Sendable {
    let candidates: [AlternativeSource]
    let blockedSource: UnmatchedSwitchSource
    let prepared: PreparedSourceSwitch

    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        forceRefresh: Bool
    ) async throws -> [AlternativeSource] {
        candidates
    }

    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        forceRefresh: Bool,
        onProgress: @escaping @Sendable (CandidateSearchProgress) -> Void
    ) async throws -> [AlternativeSource] {
        onProgress(CandidateSearchProgress(
            candidates: candidates,
            completedSources: 2,
            failedSources: 1,
            unmatchedSources: [blockedSource]
        ))
        return candidates
    }

    func prepareSwitch(
        candidate: AlternativeSource,
        currentDetail: BookDetailModel?,
        currentChapter: ChapterItem?,
        currentChapterIndex: Int?,
        currentOffset: Double,
        precheckContent: Bool,
        expectedSourceType: String
    ) async throws -> PreparedSourceSwitch {
        prepared
    }
}

private struct LANCommitSourceSwitchStub: CommitPreparedSourceSwitchUseCaseProtocol, Sendable {
    let progressRepository: SQLiteProgressRepository
    let conflictUntilOverwrite: Bool

    func execute(request: SourceSwitchCommitRequest) async throws -> SourceSwitchCommitResult {
        if conflictUntilOverwrite && !request.overwriteTarget {
            throw SourceSwitchCommitError.targetAlreadyExists(request.prepared.targetBookID)
        }
        let now = Date()
        let locator = ReaderLocator(
            bookID: request.prepared.targetBookID,
            sourceID: request.prepared.targetSourceID,
            chapterID: request.prepared.mappedChapter.id,
            chapterURL: request.prepared.mappedChapter.url,
            chapterTitle: request.prepared.mappedChapter.title,
            chapterIndex: request.prepared.mappedChapter.index,
            paragraphIndex: 0,
            textOffset: 0,
            scrollOffset: 0,
            pageIndex: 0,
            totalPages: 1,
            progressPercent: 0,
            fontSize: 18,
            lineHeight: 1.5,
            screenSize: .zero,
            readingMode: .paged,
            updatedAt: now
        )
        let entry = ReadingProgressEntry(
            bookID: request.prepared.targetBookID,
            bookTitle: request.prepared.targetDetail.displayTitle,
            author: request.prepared.targetDetail.author ?? "",
            coverURL: request.prepared.targetDetail.cover ?? "",
            coverLocalPath: "",
            chapterURL: request.prepared.mappedChapter.url,
            chapterTitle: request.prepared.mappedChapter.title,
            offset: 0,
            createdAt: request.previousProgress?.createdAt ?? now,
            updatedAt: now,
            locator: locator,
            isInBookshelf: true
        )
        try await progressRepository.saveReplacingNewer(entry)
        return SourceSwitchCommitResult(
            targetBookID: request.prepared.targetBookID,
            targetProgress: entry,
            targetExtra: nil,
            didReplaceBookshelfEntry: true
        )
    }
}

@MainActor
private func makeUnlockedLANTestGate(defaults: UserDefaults) async -> PremiumGate {
    let client = LANEntitlementTestClient()
    await client.setSnapshots([.init(productID: PremiumProduct.proLifetime.rawValue)])
    let store = EntitlementStore(client: client, buildPolicy: .storeKit)
    await store.refreshEntitlements()
    defaults.set(true, forKey: PremiumAvailability.entryVisibleKey)
    return PremiumGate(entitlements: store, defaults: defaults)
}

@MainActor
private func waitUntilLANServiceRunning(_ service: LANReadingService, timeout: TimeInterval = 2.0) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !service.running, Date() < deadline {
        if case .failed = service.serverState { return false }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }
    return service.running
}

private func extractOPDSDownloadPublicID(from xml: String, title: String? = nil, fileExtension: String) -> String? {
    let searchScope: Substring
    if let title {
        let marker = "<title>\(title)</title>"
        guard let titleRange = xml.range(of: marker) else { return nil }
        let afterTitle = xml[titleRange.upperBound...]
        if let entryEnd = afterTitle.range(of: "</entry>") {
            searchScope = afterTitle[..<entryEnd.lowerBound]
        } else {
            searchScope = afterTitle
        }
    } else {
        searchScope = xml[...]
    }
    let pattern = "/opds/download/([^\"]+)\\.\(NSRegularExpression.escapedPattern(for: fileExtension))"
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let text = String(searchScope)
    let range = NSRange(location: 0, length: text.utf16.count)
    guard let match = regex.firstMatch(in: text, range: range),
          let idRange = Range(match.range(at: 1), in: text) else {
        return nil
    }
    return String(text[idRange])
}

private func makeOPDSTestOnlineProgress(
    bookID: String,
    title: String,
    author: String,
    chapterURL: String,
    chapterTitle: String,
    updatedAt: Date
) -> ReadingProgressEntry {
    let locator = ReaderLocator(
        bookID: bookID,
        sourceID: ReadingDataHealth.sourceID(from: bookID),
        chapterID: chapterURL,
        chapterURL: chapterURL,
        chapterTitle: chapterTitle,
        chapterIndex: 0,
        paragraphIndex: 0,
        textOffset: 0,
        scrollOffset: 0,
        pageIndex: 0,
        totalPages: 1,
        progressPercent: 0,
        fontSize: 0,
        lineHeight: 0,
        screenSize: .zero,
        readingMode: .verticalScroll,
        updatedAt: updatedAt
    )
    return ReadingProgressEntry(
        bookID: bookID,
        bookTitle: title,
        author: author,
        coverURL: "",
        coverLocalPath: "",
        chapterURL: chapterURL,
        chapterTitle: chapterTitle,
        offset: 0,
        createdAt: updatedAt,
        updatedAt: updatedAt,
        locator: locator,
        isInBookshelf: true
    )
}

private actor LANEntitlementTestClient: PremiumStoreClient {
    private var snapshots: [PremiumTransactionSnapshot] = []
    func setSnapshots(_ next: [PremiumTransactionSnapshot]) { snapshots = next }
    func currentEntitlements() async -> [PremiumTransactionSnapshot] { snapshots }
    func loadProducts(ids: [String]) async throws -> [PremiumProductInfo] { [] }
    func sync() async throws {}
    func purchase(productID: String) async throws -> PremiumPurchaseOutcome { .cancelled }
    nonisolated func transactionUpdates() -> AsyncStream<PremiumTransactionDelivery> { AsyncStream { $0.finish() } }
}

private func makeOnlineProgress(
    bookID: String,
    chapterIndex: Int,
    chapterURL: String,
    chapterTitle: String,
    textOffset: Int,
    updatedAt: Date,
    from base: ReadingProgressEntry? = nil
) -> ReadingProgressEntry {
    let locator = ReaderLocator(
        bookID: bookID,
        sourceID: "src",
        chapterID: chapterURL,
        chapterURL: chapterURL,
        chapterTitle: chapterTitle,
        chapterIndex: chapterIndex,
        paragraphIndex: 0,
        textOffset: textOffset,
        scrollOffset: 0,
        pageIndex: 0,
        totalPages: 1,
        progressPercent: 0.5,
        fontSize: 0,
        lineHeight: 0,
        screenSize: .zero,
        readingMode: .verticalScroll,
        updatedAt: updatedAt
    )
    return ReadingProgressEntry(
        bookID: bookID,
        bookTitle: base?.bookTitle ?? "在线测试书",
        author: base?.author ?? "作者",
        coverURL: base?.coverURL ?? "",
        coverLocalPath: base?.coverLocalPath ?? "",
        chapterURL: chapterURL,
        chapterTitle: chapterTitle,
        offset: 0,
        createdAt: base?.createdAt ?? updatedAt,
        updatedAt: updatedAt,
        locator: locator,
        isInBookshelf: true
    )
}
