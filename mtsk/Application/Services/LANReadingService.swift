import Foundation
import Security
import Combine
#if canImport(UIKit)
import UIKit
#endif

struct LANVisitedDevice: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    var lastSeen: Date
    var saves: Int
}

struct LANShareShelf: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let count: Int
    let opdsCount: Int

    init(id: String, name: String, count: Int, opdsCount: Int = 0) {
        self.id = id
        self.name = name
        self.count = count
        self.opdsCount = opdsCount
    }
}

struct LANCandidate: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let author: String
    let format: String
    let kind: String
    /// 内容类型：text / comic。音频、视频与不支持的版式不进共享列表。
    let media: String
    let chapterTitle: String
    let progress: Double
    let supported: Bool
    let shelf: String
}

/// Owns the short-lived grant, public book identifiers and the bridge to existing storage.
@MainActor
final class LANReadingService: ObservableObject {
    @Published private(set) var serverState: LocalWiFiTransferServer.State = .stopped
    @Published private(set) var candidates: [LANCandidate] = []
    @Published private(set) var visits: [LANVisitedDevice] = []
    @Published private(set) var shareShelves: [LANShareShelf] = []
    @Published private(set) var selectedShelfIDs: Set<String> = []
    @Published private(set) var lastSaved: Date?
    @Published private(set) var loading = false
    @Published var errorMessage: String?
    @Published private(set) var isSharing = false
    @Published private(set) var activeURL: String?
    @Published private(set) var serviceNotice: String?
    @Published private(set) var addresses: [String] = []
    @Published private(set) var customHost: String?
    @Published private(set) var customPort: UInt16?

    private let library: LocalBookLibrary
    private let makeOnlineReading: @MainActor () -> LANOnlineReading?
    private let makeComicReading: (@MainActor (LANOnlineReading) -> LANComicReading?)?
    private let premiumGate: PremiumGate?
    private let localOnly: Bool
    private var online: LANOnlineReading?
    private var comic: LANComicReading?

    private enum Registration {
        case local(nativeID: String, format: String, publication: LANPublication)
        case localComic(nativeID: String)
        case online(summary: LANOnlineReading.Summary)
        case onlineComic(summary: LANOnlineReading.Summary)
    }
    private enum OPDSRegistration {
        case local(nativeID: String, format: LANOPDSCatalog.Format, shelf: String)
        case online(summary: LANOnlineReading.Summary, shelf: String)

        var shelf: String {
            switch self {
            case .local(_, _, let shelf), .online(_, let shelf):
                return shelf
            }
        }
    }
    private var registrations: [String: Registration] = [:]
    private var opdsRegistrations: [String: OPDSRegistration] = [:]
    private var localOPDSFormatByID: [String: LANOPDSCatalog.Format] = [:]
    private var onlineOpened: [String: LANOnlineReading.Opened] = [:]
    private var summariesByNativeID: [String: LANOnlineReading.Summary] = [:]
    private var sourceSwitchCandidatesByBook: [String: [String: AlternativeSource]] = [:]
    private var switchingBooks: Set<String> = []
    private var server: LocalWiFiTransferServer?
    private var serverID = UUID()
    private let writeGate = LANWriteGate()
    private static let saltKey = "mtsk.lanReading.salt.v1"
    private static let shelfKey = "mtsk.lanReading.shelves.v1"
    private var savedShelfChoices: [String]?
    private static let hostKey = "mtsk.lanReading.host.v1"
    private static let portKey = "mtsk.lanReading.port.v1"
    private static let lastHostKey = "mtsk.lanReading.lastHost.v1"
    static let defaultPort: UInt16 = 9876
    private var stableSalt: String {
        if let saved = UserDefaults.standard.string(forKey: Self.saltKey), !saved.isEmpty { return saved }
        let salt = Self.randomToken()
        UserDefaults.standard.set(salt, forKey: Self.saltKey)
        return salt
    }
    private var permit: LANReadPermit?
    private var bookshelfObserver: NSObjectProtocol?
    #if canImport(UIKit)
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var lifecycleObservers: [NSObjectProtocol] = []
    #endif

    init(
        library: LocalBookLibrary,
        makeOnlineReading: @escaping @MainActor () -> LANOnlineReading?,
        makeComicReading: (@MainActor (LANOnlineReading) -> LANComicReading?)? = nil,
        premiumGate: PremiumGate? = nil,
        localOnly: Bool = false
    ) {
        self.library = library
        self.makeOnlineReading = makeOnlineReading
        self.makeComicReading = makeComicReading
        self.premiumGate = premiumGate
        self.localOnly = localOnly
        customHost = UserDefaults.standard.string(forKey: Self.hostKey)
        if let saved = UserDefaults.standard.object(forKey: Self.portKey) as? Int {
            customPort = UInt16(exactly: saved)
        }
        savedShelfChoices = UserDefaults.standard.stringArray(forKey: Self.shelfKey)
        let center = NotificationCenter.default
        bookshelfObserver = center.addObserver(forName: .bookshelfDidChange, object: nil, queue: .main) { [weak self] notification in
            let event = BookshelfChangeEvent.decode(from: notification)
            if case .progressUpdated = event { return }
            Task { @MainActor in
                await self?.refreshActiveRegistrationsIfSharing()
            }
        }
        #if canImport(UIKit)
        lifecycleObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.enterBackground() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.enterForeground() }
            }
        ]
        #endif
    }

    deinit {
        if let bookshelfObserver {
            NotificationCenter.default.removeObserver(bookshelfObserver)
        }
        #if canImport(UIKit)
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        #endif
    }

    private var preferredAutoHost: String? {
        if let saved = UserDefaults.standard.string(forKey: Self.lastHostKey), addresses.contains(saved) { return saved }
        return addresses.first
    }
    var preferredHost: String { customHost ?? preferredAutoHost ?? "" }
    var preferredPort: UInt16 { customPort ?? Self.defaultPort }
    var supportedCount: Int { candidates.filter(\.supported).count }
    var sharedCount: Int { registrations.count }
    var opdsSharedCount: Int { opdsRegistrations.count }
    var opdsURL: String? {
        guard running, let activeURL else { return nil }
        return Self.opdsURL(for: activeURL)
    }
    var koreaderPluginURL: String? {
        guard running, let activeURL else { return nil }
        return Self.koreaderPluginURL(for: activeURL)
    }

    static func opdsURL(for baseURL: String) -> String? {
        serviceURL(baseURL: baseURL, path: "/opds")
    }

    static func koreaderPluginURL(for baseURL: String) -> String? {
        serviceURL(baseURL: baseURL, path: LANHTTP.koreaderPluginPath)
    }

    private static func serviceURL(baseURL: String, path: String) -> String? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let base = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        return base + path
    }

    /// Load the whole shelf and validate saved connection settings.
    func prepare() async {
        if online == nil { online = makeOnlineReading() }
        if let online, comic == nil { comic = makeComicReading?(online) }
        loading = true
        defer { loading = false }

        await library.load()
        let rawGroups = UserDefaults.standard.string(forKey: BookshelfCustomGroups.storageKey) ?? ""
        let groups = BookshelfCustomGroups.decode(rawGroups)
        let validGroupIDs = Set(groups.map(\.id))
        let locals = (try? await library.currentSnapshot()) ?? []
        let libraryRoot = library.rootURL
        let originalEPUBPrefs: [String: Bool] = Dictionary(uniqueKeysWithValues: locals.compactMap { book in
            guard let value = UserDefaults.standard.object(forKey: book.originalEPUBPreferenceKey) as? Bool else { return nil }
            return (book.id, value)
        })
        let readingModes: [String: LocalBookReadingMode] = Dictionary(uniqueKeysWithValues: locals.map { book in
            (book.id, LocalBookReadingMode.stored(bookID: book.id))
        })

        // 网卡枚举与本地 EPUB/OPDS 原件扫盘离开主线程，避免页面推入转场卡顿掉帧。
        let (scannedAddresses, localCandidates, scannedOPDSFormats, localOPDSCountByShelf) = await Task.detached(priority: .userInitiated) {
            let addresses = LocalWiFiTransferServer.localWiFiIPv4Addresses()
            var opdsFormats: [String: LANOPDSCatalog.Format] = [:]
            var opdsCounts: [String: Int] = [:]
            let items: [LANCandidate] = locals.compactMap { book in
                guard book.pendingArchiveRestore != true else { return nil }
                let shelf = Self.shelfID(for: book.groupID, validIDs: validGroupIDs)
                if let info = Self.originalFileInfo(for: book, libraryRoot: libraryRoot) {
                    opdsFormats[book.id] = info.format
                    opdsCounts[shelf, default: 0] += 1
                }
                let chapterTitle = book.chapters.indices.contains(book.chapterIndex) ? book.chapters[book.chapterIndex].title : ""
                let media = Self.selectionMedia(
                    for: book,
                    libraryRoot: libraryRoot,
                    originalEPUBPreference: originalEPUBPrefs[book.id],
                    readingMode: readingModes[book.id] ?? .auto
                )
                return LANCandidate(
                    id: "local:" + book.id,
                    title: book.title,
                    author: book.author,
                    format: book.format.rawValue,
                    kind: "local",
                    media: media ?? "text",
                    chapterTitle: chapterTitle,
                    progress: book.wholeBookProgress(chapterCount: book.chapters.count, chapterProgression: book.progression),
                    supported: media != nil,
                    shelf: shelf
                )
            }
            return (addresses, items, opdsFormats, opdsCounts)
        }.value

        guard !Task.isCancelled else { return }
        localOPDSFormatByID = scannedOPDSFormats
        addresses = scannedAddresses
        if let saved = customHost, !addresses.contains(saved) {
            customHost = nil
            UserDefaults.standard.removeObject(forKey: Self.hostKey)
        }
        var result = localCandidates
        var onlineOPDSCountByShelf: [String: Int] = [:]
        if let online {
            let onlineSummaries = await online.summaries()
            guard !Task.isCancelled else { return }
            summariesByNativeID = Dictionary(uniqueKeysWithValues: onlineSummaries.map { ($0.bookID, $0) })
            for item in onlineSummaries {
                let shelf = Self.shelfID(for: item.groupID, validIDs: validGroupIDs)
                if item.media == "text" {
                    onlineOPDSCountByShelf[shelf, default: 0] += 1
                }
                // 在线内容类型沿用书架判定：文字与漫画可共享，听书/视频不进共享书架。
                let supported = item.media == "text" || item.media == "comic"
                result.append(LANCandidate(id: "online:" + item.bookID, title: item.title, author: item.author,
                    format: "online", kind: "online", media: item.media, chapterTitle: item.chapterTitle,
                    progress: min(max(item.progression, 0), 1), supported: supported,
                    shelf: shelf))
            }
        }
        candidates = result.sorted { $0.title.localizedCompare($1.title) == .orderedAscending }
        let primaryOPDSCount = (localOPDSCountByShelf["primary"] ?? 0) + (onlineOPDSCountByShelf["primary"] ?? 0)
        shareShelves = [LANShareShelf(id: "primary", name: "默认书架", count: candidates.filter { $0.supported && $0.shelf == "primary" }.count, opdsCount: primaryOPDSCount)]
            + groups.map { group in
                let shelfID = "custom:" + group.id
                return LANShareShelf(
                    id: shelfID,
                    name: group.name,
                    count: candidates.filter { $0.supported && $0.shelf == shelfID }.count,
                    opdsCount: (localOPDSCountByShelf[shelfID] ?? 0) + (onlineOPDSCountByShelf[shelfID] ?? 0)
                )
            }
        let validShelves = Set(shareShelves.map(\.id))
        if let saved = savedShelfChoices {
            let restored = Set(saved).intersection(validShelves)
            selectedShelfIDs = restored.isEmpty ? (validShelves.contains("primary") ? ["primary"] : validShelves) : restored
        } else {
            selectedShelfIDs = validShelves
        }
    }

    /// 本地书的内容类型：与原生打开入口同一判定——手动模式优先，自动模式看
    /// 纯图 EPUB 判定；原书模式、固定版式与空目录对端排不了，仍返回不支持。
    nonisolated private static func selectionMedia(
        for book: LocalBook,
        libraryRoot: URL,
        originalEPUBPreference: Bool?,
        readingMode: LocalBookReadingMode
    ) -> String? {
        if book.format == .txt { return book.chapters.isEmpty ? nil : "text" }
        guard book.format == .epub, !book.chapters.isEmpty else { return nil }
        let root = libraryRoot.appendingPathComponent(book.id).appendingPathComponent("contents")
        let layout = (try? EPUBPublicationParser.spineLayout(in: root)) ?? .unknown
        let original = originalEPUBPreference ?? layout.isEntirelyFixed
        guard !original, !layout.containsFixedPage else { return nil }
        switch readingMode {
        case .comic: return "comic"
        case .text: return "text"
        case .auto: return LocalComicPages.isComic(book, root: root) ? "comic" : "text"
        }
    }

    var running: Bool {
        if case .running = serverState { return true }
        return false
    }

    private static func publicID(salt: String, candidateID: String) -> String {
        let token = LANReadingContent.urlSafe(LANReadingContent.digest(salt + "|" + candidateID))
        return "b" + String(token.prefix(22))
    }

    private func rebuildRegistrations() -> Bool {
        registrations.removeAll(); opdsRegistrations.removeAll(); onlineOpened.removeAll()
        sourceSwitchCandidatesByBook.removeAll(); switchingBooks.removeAll()
        comic?.reset()
        let chosen = candidates.filter { $0.supported && selectedShelfIDs.contains($0.shelf) }
        let salt = stableSalt
        for candidate in chosen {
            let publicID = Self.publicID(salt: salt, candidateID: candidate.id)
            if candidate.kind == "local" {
                let nativeID = String(candidate.id.dropFirst("local:".count))
                guard let book = library.books.first(where: { $0.id == nativeID && $0.pendingArchiveRestore != true }) else { continue }
                if candidate.media == "comic" {
                    registrations[publicID] = .localComic(nativeID: nativeID)
                } else {
                    let publication = LANPublication(book: book, root: library.rootURL)
                    registrations[publicID] = .local(nativeID: nativeID, format: candidate.format, publication: publication)
                }
            } else {
                let nativeID = String(candidate.id.dropFirst("online:".count))
                guard let summary = summariesByNativeID[nativeID] else { continue }
                if candidate.media == "comic" {
                    registrations[publicID] = .onlineComic(summary: summary)
                } else {
                    registrations[publicID] = .online(summary: summary)
                }
            }
        }
        let rawGroups = UserDefaults.standard.string(forKey: BookshelfCustomGroups.storageKey) ?? ""
        let validGroupIDs = Set(BookshelfCustomGroups.decode(rawGroups).map(\.id))
        for book in library.books {
            guard book.pendingArchiveRestore != true,
                  let format = localOPDSFormatByID[book.id] else { continue }
            let shelf = Self.shelfID(for: book.groupID, validIDs: validGroupIDs)
            guard selectedShelfIDs.contains(shelf) else { continue }
            let publicID = Self.publicID(salt: salt, candidateID: "local:" + book.id)
            opdsRegistrations[publicID] = .local(nativeID: book.id, format: format, shelf: shelf)
        }
        for summary in summariesByNativeID.values {
            guard summary.media == "text" else { continue }
            let shelf = Self.shelfID(for: summary.groupID, validIDs: validGroupIDs)
            guard selectedShelfIDs.contains(shelf) else { continue }
            let publicID = Self.publicID(salt: salt, candidateID: "online:" + summary.bookID)
            opdsRegistrations[publicID] = .online(summary: summary, shelf: shelf)
        }
        return !registrations.isEmpty || !opdsRegistrations.isEmpty
    }

    func setShelf(_ id: String, enabled: Bool) -> String? {
        guard shareShelves.contains(where: { $0.id == id }) else { return nil }
        var next = selectedShelfIDs
        if enabled { next.insert(id) } else {
            if next.count <= 1, next.contains(id) { return "至少保留一个要共享的书架。" }
            next.remove(id)
        }
        guard next != selectedShelfIDs else { return nil }
        selectedShelfIDs = next
        savedShelfChoices = next.sorted()
        UserDefaults.standard.set(savedShelfChoices, forKey: Self.shelfKey)
        if isSharing {
            _ = rebuildRegistrations()
            visits.removeAll()
        }
        return nil
    }

    private var activeGate: PremiumGate? { premiumGate ?? PremiumGate.current }

    var isEntitlementAllowed: Bool {
        activeGate?.allows(.lanReading) ?? true
    }

    func setSharingEnabled(_ enabled: Bool) {
        if enabled { start() } else { stop() }
    }

    func start() {
        guard !isSharing else { return }
        if let gate = activeGate, !gate.allows(.lanReading) {
            errorMessage = PremiumRequiredError(feature: .lanReading).errorDescription
            return
        }
        if server != nil { stop() }
        errorMessage = nil
        if !localOnly {
            addresses = LocalWiFiTransferServer.localWiFiIPv4Addresses()
            if let saved = customHost, !addresses.contains(saved) { customHost = nil }
        }
        guard rebuildRegistrations() else {
            errorMessage = selectedShelfIDs.isEmpty ? "请至少勾选一个要共享的书架。" : "所选书架中暂没有可共享的书籍。"
            return
        }
        permit?.revoke()
        permit = LANReadPermit()
        visits.removeAll()
        let handler = LANHTTP { [weak self] request in
            guard let self else { return LANHTTP.Response.problem(503, "服务已结束。") }
            return await self.respond(to: request)
        }
        let strictPort = localOnly ? false : (customPort != nil)
        let requestedPort: UInt16 = localOnly ? 0 : (customPort ?? Self.defaultPort)
        let automaticHost = localOnly ? nil : (customHost == nil ? preferredAutoHost : nil)
        let requestedHost = localOnly ? nil : (customHost ?? automaticHost)
        let config = LocalWiFiTransferServer.Configuration(
            initialTab: .book,
            preferredPort: requestedPort,
            allowBookUpload: false,
            allowFontUpload: false,
            localOnly: localOnly,
            reading: handler,
            bindHost: requestedHost,
            allowPortFallback: localOnly ? false : !strictPort
        )
        let id = UUID()
        serverID = id
        isSharing = true
        serviceNotice = nil
        activeURL = nil
        let server = LocalWiFiTransferServer(configuration: config, uploadHandler: { _, _, _ in
            throw LANReadingError.unavailable
        }, onStateChange: { [weak self] state in
            Task { @MainActor in
                guard let self, self.serverID == id else { return }
                self.serverState = state
                switch state {
                case .running(let port, let url):
                    self.isSharing = true
                    self.activeURL = url
                    self.errorMessage = nil
                    if let automaticHost, !automaticHost.isEmpty {
                        UserDefaults.standard.set(automaticHost, forKey: Self.lastHostKey)
                    }
                    if !self.localOnly, !strictPort, port != Self.defaultPort {
                        self.serviceNotice = "默认端口 \(Self.defaultPort) 已被占用，已自动改用端口 \(port)。"
                    } else {
                        self.serviceNotice = nil
                    }
                case .failed(let message):
                    self.isSharing = false
                    self.activeURL = nil
                    self.errorMessage = message
                case .starting:
                    self.isSharing = true
                case .stopped:
                    self.activeURL = nil
                }
            }
        })
        self.server = server
        server.start()
    }

    /// Validate and persist a user-selected interface address and port, then restart if sharing.
    func applyConnection(host: String, portText: String) -> String? {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPort = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHost.isEmpty, !addresses.contains(trimmedHost) {
            return "该地址不是本机当前的局域网地址。可用地址：\(addresses.joined(separator: "、"))"
        }
        let port: UInt16?
        if trimmedPort.isEmpty {
            port = nil
        } else if let value = Int(trimmedPort), (1024...65535).contains(value), let parsed = UInt16(exactly: value) {
            port = parsed
        } else {
            return "端口需为 1024–65535 之间的整数。"
        }
        customHost = trimmedHost.isEmpty ? nil : trimmedHost
        customPort = port
        persistConnection()
        errorMessage = nil
        if isSharing { stop(); start() }
        return nil
    }

    private func persistConnection() {
        if let customHost { UserDefaults.standard.set(customHost, forKey: Self.hostKey) }
        else { UserDefaults.standard.removeObject(forKey: Self.hostKey) }
        if let customPort { UserDefaults.standard.set(Int(customPort), forKey: Self.portKey) }
        else { UserDefaults.standard.removeObject(forKey: Self.portKey) }
    }

    func resetConnection() {
        customHost = nil
        customPort = nil
        persistConnection()
        errorMessage = nil
        if isSharing { stop(); start() }
    }

    func enterBackground() {
        #if canImport(UIKit)
        guard isSharing, backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "mtsk.lan.reading") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
        #endif
    }

    func enterForeground() { endBackgroundTask() }

    private func endBackgroundTask() {
        #if canImport(UIKit)
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
        #endif
    }

    func stop() {
        endBackgroundTask()
        permit?.revoke(); permit = nil
        serverID = UUID()
        server?.stop(); server = nil
        registrations.removeAll(); opdsRegistrations.removeAll(); onlineOpened.removeAll()
        sourceSwitchCandidatesByBook.removeAll(); switchingBooks.removeAll()
        comic?.reset()
        serverState = .stopped
        isSharing = false
        activeURL = nil
        serviceNotice = nil
        errorMessage = nil
    }

    private var activePermit: LANReadPermit? {
        guard isSharing, let permit, permit.active else { return nil }
        return permit
    }

    func respond(to request: LANHTTP.Request) async -> LANHTTP.Response {
        switch request.route {
        case "/": return LANWebPage.html()
        case "/reader.css": return LANWebPage.page.mime("text/css")
        case "/reader.js": return LANWebPage.script.mime("text/javascript")
        default: break
        }
        guard running, let active = activePermit else { return .problem(503, "手机上已停止共享。") }
        if let gate = activeGate, !gate.allows(.lanReading) {
            stop()
            return .problem(403, "局域网阅读需要 Pro 终身版。")
        }
        if request.route == LANHTTP.koreaderPluginPath {
            recordVisit(Self.clientLabel(request.userAgent))
            return LANHTTP.Response(
                LANKOReaderPluginBundle.zipData(),
                mime: "application/zip",
                status: 200,
                extraHeaders: [("Content-Disposition", LANKOReaderPluginBundle.downloadContentDisposition)]
            )
        }
        if request.route == "/opds" || request.route.hasPrefix("/opds/") {
            return await respondOPDS(to: request)
        }
        if request.route.hasPrefix("/api/v1/cover/") {
            let publicID = String(request.route.dropFirst("/api/v1/cover/".count))
            if let image = await coverPayload(for: publicID) { return .init(image.0, mime: image.1) }
            return .problem(404, "没有可用的封面。")
        }
        if request.route.hasPrefix("/api/v1/comic/page/") {
            let parts = String(request.route.dropFirst("/api/v1/comic/page/".count)).split(separator: "/")
            guard parts.count == 3,
                  let index = Int(parts[1]), let page = Int(parts[2]) else {
                return .problem(404, "没有可用的图片。")
            }
            let publicID = String(parts[0])
            guard let reg = registrations[publicID] else { return .problem(404, "这本书不在当前共享列表中。") }
            do {
                return try await comicPage(publicID: publicID, reg: reg, index: index, page: page)
            } catch {
                return Self.errorResponse(for: error)
            }
        }
        let clientName = Self.clientLabel(request.userAgent)
        do {
            let json = try decode(request.body)
            switch request.route {
            case "/api/v1/session":
                recordVisit(clientName)
                var payload: [String: Any] = [
                    "device": clientName,
                    "writable": true,
                    "pluginVersion": LANKOReaderPluginBundle.version,
                    "shelves": shelves(),
                    "books": try await books()
                ]
                if let rawQuery = json["query"] as? String {
                    payload["queryCanonical"] = TextMatchNormalizer.canonical(rawQuery)
                }
                return .init(payload)
            case "/api/v1/koreader/plugin":
                recordVisit(clientName)
                let files: [[String: String]] = LANKOReaderPluginBundle.files.compactMap { entry in
                    let prefix = LANKOReaderPluginBundle.pluginDirectoryName + "/"
                    let name = entry.relativePath.hasPrefix(prefix)
                        ? String(entry.relativePath.dropFirst(prefix.count))
                        : entry.relativePath
                    guard !name.isEmpty, !name.contains("/"), !name.contains("..") else { return nil }
                    return ["name": name, "content": entry.content]
                }
                return .init([
                    "version": LANKOReaderPluginBundle.version,
                    "files": files
                ])
            case "/api/v1/catalog":
                recordVisit(clientName)
                return try await catalog(json)
            case "/api/v1/chapter":
                recordVisit(clientName)
                return try await chapter(json)
            case "/api/v1/progress":
                let reply = try await saveProgress(json, permit: active)
                if reply.status == 200 { recordVisit(clientName, saved: true) } else { recordVisit(clientName) }
                return reply
            case "/api/v1/sources/candidates":
                recordVisit(clientName)
                return try await sourceSwitchCandidates(json)
            case "/api/v1/sources/switch":
                let reply = try await commitSourceSwitch(json, permit: active)
                if reply.status == 200 { recordVisit(clientName, saved: true) } else { recordVisit(clientName) }
                return reply
            case "/api/v1/comic/catalog":
                recordVisit(clientName)
                return try await comicCatalog(json)
            case "/api/v1/comic/chapter":
                recordVisit(clientName)
                return try await comicChapter(json)
            case "/api/v1/comic/progress":
                let reply = try await saveComicProgress(json, permit: active)
                if reply.status == 200 { recordVisit(clientName, saved: true) } else { recordVisit(clientName) }
                return reply
            default: return .problem(404, "页面不存在。")
            }
        } catch {
            return Self.errorResponse(for: error)
        }
    }

    /// 统一的 API 错误映射：JSON 路由与图片路由共用同一份状态码语义。
    private static func errorResponse(for error: Error) -> LANHTTP.Response {
        switch error {
        case LANReadingError.conflict:
            return .problem(409, "手机上的位置或正文已变化。", code: "conflict")
        case LANReadingError.uncached:
            return .problem(409, "这一章尚未缓存在手机中，请开启联网取章或先在手机上加载。", code: "uncached")
        case LANReadingError.expired:
            return .problem(401, "连接已失效。")
        case LANReadingError.missing:
            return .problem(404, "这本书已不在手机书架上。", code: "missing")
        case LANReadingError.unavailable:
            return .problem(422, "这本书或章节暂不支持网页阅读。", code: "unsupported")
        case LANReadingError.invalid:
            return .problem(422, "坐标无效，请重新打开这一章。")
        case DecodingError.keyNotFound(let key, _):
            return .problem(400, "缺少字段：\(key.stringValue)。")
        case DecodingError.typeMismatch:
            return .problem(400, "请求内容格式不正确。")
        case let conflict as LANOnlineReading.SourceSwitchConflictError:
            var payload: [String: Any] = [
                "error": "目标书源「\(conflict.targetSourceName)」在书架中已有记录，是否覆盖原记录？",
                "code": "source_conflict",
                "targetSourceName": conflict.targetSourceName
            ]
            if let existing = conflict.existingChapterTitle, !existing.isEmpty {
                payload["existingChapterTitle"] = existing
            }
            return .init(payload, status: 409)
        case let switchError as SourceSwitchError:
            return .problem(422, switchError.localizedDescription, code: "source_switch_failed")
        case let timeoutError as SourceSwitchStageTimeoutError:
            return .problem(504, timeoutError.localizedDescription, code: "timeout")
        case let commitError as SourceSwitchCommitError:
            switch commitError {
            case .targetAlreadyExists:
                return .problem(409, commitError.localizedDescription, code: "source_conflict")
            case .previousBookNotFound:
                return .problem(404, commitError.localizedDescription, code: "missing")
            case .storageFailure:
                return .problem(500, commitError.localizedDescription, code: "storage_failure")
            }
        case is CancellationError:
            return .problem(504, "操作已取消。")
        default:
            return .problem(500, "操作没有完成，请稍后重试。")
        }
    }

    private func recordVisit(_ name: String, saved: Bool = false) {
        let now = Date()
        if let index = visits.firstIndex(where: { $0.name == name }) {
            visits[index].lastSeen = now
            if saved { visits[index].saves += 1 }
            visits = visits.sorted { $0.lastSeen > $1.lastSeen }
        } else {
            visits.insert(LANVisitedDevice(name: name, lastSeen: now, saves: saved ? 1 : 0), at: 0)
            if visits.count > 12 { visits.removeLast(visits.count - 12) }
        }
    }

    static func clientLabel(_ userAgent: String) -> String {
        let ua = userAgent
        let lower = ua.lowercased()
        if lower.contains("koreader") {
            if lower.contains("kindle") { return "Kindle · KOReader" }
            if lower.contains("kobo") { return "Kobo · KOReader" }
            if lower.contains("android") { return "Android · KOReader" }
            if lower.contains("pocketbook") { return "PocketBook · KOReader" }
            return "KOReader"
        }
        let browser: String
        if ua.contains("Edg/") { browser = "Edge" }
        else if ua.contains("Firefox/") { browser = "Firefox" }
        else if ua.contains("Chrome/") { browser = "Chrome" }
        else if ua.contains("Safari/") { browser = "Safari" }
        else { browser = "浏览器" }
        let system: String
        if ua.contains("iPhone") { system = "iPhone" }
        else if ua.contains("iPad") { system = "iPad" }
        else if ua.contains("Android") { system = "Android" }
        else if ua.contains("Windows") { system = "Windows" }
        else if ua.contains("Macintosh") { system = "Mac" }
        else if ua.contains("Linux") { system = "Linux" }
        else { system = "局域网设备" }
        return system + " · " + browser
    }

    private func decode(_ data: Data) throws -> [String: Any] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.typeMismatch([String: Any].self, .init(codingPath: [], debugDescription: "JSON"))
        }
        return json
    }

    private func shelves() -> [[String: Any]] {
        var result: [[String: Any]] = []
        if selectedShelfIDs.contains("primary") { result.append(["id": "primary", "name": "默认书架"]) }
        let raw = UserDefaults.standard.string(forKey: BookshelfCustomGroups.storageKey) ?? ""
        let groups = BookshelfCustomGroups.decode(raw)
        result.append(contentsOf: groups.filter { selectedShelfIDs.contains("custom:" + $0.id) }.map { ["id": "custom:" + $0.id, "name": $0.name] })
        return result
    }

    nonisolated private static func shelfID(for groupID: String?, validIDs: Set<String>) -> String {
        BookshelfCustomGroups.resolvedGroupID(groupID, validGroupIDs: validIDs).map { "custom:" + $0 } ?? "primary"
    }

    private func localBook(for nativeID: String) async throws -> LocalBook? {
        let books = try await library.currentSnapshot()
        return books.first { $0.id == nativeID && $0.pendingArchiveRestore != true }
    }

    /// 本地书版本摘要：漫画页内比例也参与，手机端漫画阅读器移动位置后旧版本提交会被拒绝。
    static func localRevision(_ book: LocalBook) -> String {
        LANReadingContent.digest("\(book.id)|\(book.lastReadAt?.timeIntervalSince1970 ?? 0)|\(book.chapterIndex)|\(book.textOffset ?? -1)|\(book.comicPageOffset ?? -1)")
    }

    /// 书架封面：先查网页 registrations（原逻辑不变）；未命中时回退 OPDS 注册表（纯本地封面，严禁联网）。
    private func coverPayload(for publicID: String) async -> (Data, String)? {
        if let reg = registrations[publicID] {
            switch reg {
            case .local(let nativeID, _, _):
                guard let book = try? await localBook(for: nativeID),
                      let url = Self.effectiveCoverURL(for: book, libraryRoot: library.rootURL) else { return nil }
                return await Self.readImageFile(url)
            case .localComic(let nativeID):
                guard let book = try? await localBook(for: nativeID) else { return nil }
                // 有独立封面就用独立封面；纯图 EPUB 通常没有，回退首章第一页（只扫首章）。
                if let url = Self.effectiveCoverURL(for: book, libraryRoot: library.rootURL),
                   let payload = await Self.readImageFile(url) { return payload }
                guard let comic, let first = await comic.localFirstPageCoverURL(publicID: publicID, book: book, root: library.rootURL) else { return nil }
                return await Self.readImageFile(first)
            case .online(let summary), .onlineComic(let summary):
                guard let online, let coverPath = await online.coverPath(bookID: summary.bookID) else { return nil }
                return await Self.readImageFile(URL(fileURLWithPath: coverPath))
            }
        }
        guard let opdsReg = opdsRegistrations[publicID], selectedShelfIDs.contains(opdsReg.shelf) else { return nil }
        switch opdsReg {
        case .local(let nativeID, _, _):
            guard let book = try? await localBook(for: nativeID),
                  let url = Self.effectiveCoverURL(for: book, libraryRoot: library.rootURL) else { return nil }
            return await Self.readImageFile(url)
        case .online(let summary, _):
            guard let online, let coverPath = await online.cachedCoverPath(bookID: summary.bookID) else { return nil }
            return await Self.readImageFile(URL(fileURLWithPath: coverPath))
        }
    }

    // MARK: - OPDS 只读目录与下载

    private func respondOPDS(to request: LANHTTP.Request) async -> LANHTTP.Response {
        recordVisit(Self.clientLabel(request.userAgent))
        let now = Date()
        switch request.route {
        case "/opds", "/opds/":
            var countsByShelf: [String: Int] = [:]
            var total = 0
            for reg in opdsRegistrations.values where selectedShelfIDs.contains(reg.shelf) {
                countsByShelf[reg.shelf, default: 0] += 1
                total += 1
            }
            let shelves = shareShelves
                .filter { selectedShelfIDs.contains($0.id) }
                .map { shelf in
                    LANOPDSCatalog.Shelf(
                        id: shelf.id,
                        slug: LANOPDSCatalog.shelfSlug(for: shelf.id),
                        name: shelf.name,
                        bookCount: countsByShelf[shelf.id] ?? 0
                    )
                }
            let xml = LANOPDSCatalog.navigationFeed(shelves: shelves, totalBookCount: total, updatedAt: now)
            return LANHTTP.Response(xml, mime: LANOPDSCatalog.navigationLinkMIME)
        case "/opds/opensearch.xml":
            return LANHTTP.Response(LANOPDSCatalog.openSearchDescription(), mime: LANOPDSCatalog.openSearchMIME)
        case "/opds/all":
            let entries = await opdsEntries(updatedAt: now)
            let xml = LANOPDSCatalog.acquisitionFeed(
                id: "urn:mtsk:opds:all",
                title: "全部书籍",
                selfHref: "/opds/all",
                entries: entries,
                updatedAt: now
            )
            return LANHTTP.Response(xml, mime: LANOPDSCatalog.acquisitionLinkMIME)
        case "/opds/search":
            let rawQuery = request.queryItems["q"] ?? ""
            let canonicalQuery = TextMatchNormalizer.canonical(rawQuery)
            let entries: [LANOPDSCatalog.BookEntry]
            if canonicalQuery.isEmpty {
                entries = []
            } else {
                entries = (await opdsEntries(updatedAt: now)).filter { entry in
                    TextMatchNormalizer.canonical(entry.title).contains(canonicalQuery)
                        || TextMatchNormalizer.canonical(entry.author).contains(canonicalQuery)
                }
            }
            let selfHref = "/opds/search?q=\(LANOPDSCatalog.percentEncodeQueryValue(rawQuery))"
            let title = canonicalQuery.isEmpty ? "搜索结果" : "搜索：\(rawQuery)"
            let xml = LANOPDSCatalog.acquisitionFeed(
                id: "urn:mtsk:opds:search:\(canonicalQuery)",
                title: title,
                selfHref: selfHref,
                entries: entries,
                updatedAt: now
            )
            return LANHTTP.Response(xml, mime: LANOPDSCatalog.acquisitionLinkMIME)
        default:
            if request.route.hasPrefix("/opds/shelf/") {
                let slug = String(request.route.dropFirst("/opds/shelf/".count))
                guard !slug.isEmpty, !slug.contains("/"),
                      let shelf = shareShelves.first(where: { selectedShelfIDs.contains($0.id) && LANOPDSCatalog.shelfSlug(for: $0.id) == slug }) else {
                    return .plainText("书架不存在或未共享。", status: 404)
                }
                let entries = await opdsEntries(shelfID: shelf.id, updatedAt: now)
                let xml = LANOPDSCatalog.acquisitionFeed(
                    id: "urn:mtsk:opds:shelf:\(slug)",
                    title: shelf.name,
                    selfHref: "/opds/shelf/\(slug)",
                    entries: entries,
                    updatedAt: now
                )
                return LANHTTP.Response(xml, mime: LANOPDSCatalog.acquisitionLinkMIME)
            }
            if request.route.hasPrefix("/opds/download/") {
                return await respondOPDSDownload(route: request.route)
            }
            return .plainText("OPDS 资源不存在。", status: 404)
        }
    }

    private func respondOPDSDownload(route: String) async -> LANHTTP.Response {
        let filename = String(route.dropFirst("/opds/download/".count))
        guard !filename.isEmpty,
              !filename.contains("/"),
              !filename.contains(".."),
              let dotIndex = filename.lastIndex(of: ".") else {
            return .plainText("下载路径无效。", status: 404)
        }
        let publicID = String(filename[..<dotIndex])
        let ext = String(filename[filename.index(after: dotIndex)...]).lowercased()
        guard let requestedFormat = LANOPDSCatalog.Format.format(forExtension: ext),
              let reg = opdsRegistrations[publicID],
              selectedShelfIDs.contains(reg.shelf) else {
            return .plainText("书籍不存在或未共享。", status: 404)
        }
        switch reg {
        case .local(let nativeID, let format, _):
            guard requestedFormat == format else {
                return .plainText("请求的文件格式与书籍不匹配。", status: 404)
            }
            guard let book = try? await localBook(for: nativeID) else {
                return .plainText("书籍已不在手机书架上。", status: 404)
            }
            let rawGroups = UserDefaults.standard.string(forKey: BookshelfCustomGroups.storageKey) ?? ""
            let validGroupIDs = Set(BookshelfCustomGroups.decode(rawGroups).map(\.id))
            guard selectedShelfIDs.contains(Self.shelfID(for: book.groupID, validIDs: validGroupIDs)) else {
                return .plainText("书籍所在书架未共享。", status: 404)
            }
            guard let info = Self.originalFileInfo(for: book, libraryRoot: library.rootURL),
                  info.format == format else {
                return .plainText("书籍原文件不存在或为空。", status: 404)
            }
            let disposition = LANOPDSCatalog.contentDisposition(title: book.title, fileExtension: format.fileExtension)
            return LANHTTP.Response(
                fileURL: info.url,
                byteCount: info.byteCount,
                mime: format.downloadContentType,
                status: 200,
                deleteWhenDone: false,
                extraHeaders: [("Content-Disposition", disposition)]
            )
        case .online(let summary, _):
            guard requestedFormat == .epub else {
                return .plainText("在线书仅支持以 EPUB 格式导出已缓存章节。", status: 404)
            }
            guard let online else {
                return .plainText("在线书库暂不可用。", status: 404)
            }
            do {
                let exported = try await online.exportCachedEPUB(for: summary)
                let disposition = LANOPDSCatalog.contentDisposition(title: summary.title, fileExtension: "epub")
                return LANHTTP.Response(
                    fileURL: exported.url,
                    byteCount: exported.byteCount,
                    mime: LANOPDSCatalog.Format.epub.downloadContentType,
                    status: 200,
                    deleteWhenDone: true,
                    extraHeaders: [("Content-Disposition", disposition)]
                )
            } catch LANReadingError.uncached {
                return .plainText("该在线书尚未在手机上离线缓存章节，请先在手机 App 中离线缓存后再通过 OPDS 下载。", status: 409)
            } catch LANReadingError.missing {
                return .plainText("这本书已不在手机书架上。", status: 404)
            } catch is CancellationError {
                return .plainText("操作已取消。", status: 504)
            } catch {
                return .plainText("导出离线 EPUB 失败，请稍后重试。", status: 500)
            }
        }
    }

    private func opdsEntries(shelfID: String? = nil, updatedAt: Date) async -> [LANOPDSCatalog.BookEntry] {
        let localSnapshot = (try? await library.currentSnapshot()) ?? []
        let freshOnline = await online?.summaries() ?? []
        reconcileRegistrations(localBooks: localSnapshot, freshOnline: freshOnline)
        let localByID = Dictionary(uniqueKeysWithValues: localSnapshot.map { ($0.id, $0) })
        let libraryRoot = library.rootURL
        let rawGroups = UserDefaults.standard.string(forKey: BookshelfCustomGroups.storageKey) ?? ""
        let validGroupIDs = Set(BookshelfCustomGroups.decode(rawGroups).map(\.id))

        var localTargets: [(publicID: String, book: LocalBook, format: LANOPDSCatalog.Format)] = []
        var onlineTargets: [(publicID: String, summary: LANOnlineReading.Summary)] = []
        for (publicID, reg) in opdsRegistrations {
            guard selectedShelfIDs.contains(reg.shelf) else { continue }
            if let shelfID, reg.shelf != shelfID { continue }
            switch reg {
            case .local(let nativeID, let format, _):
                guard let book = localByID[nativeID], book.pendingArchiveRestore != true else { continue }
                let resolvedShelf = Self.shelfID(for: book.groupID, validIDs: validGroupIDs)
                guard selectedShelfIDs.contains(resolvedShelf) else { continue }
                if let shelfID, resolvedShelf != shelfID { continue }
                localTargets.append((publicID, book, format))
            case .online(let summary, _):
                onlineTargets.append((publicID, summary))
            }
        }

        let localTargetsSnapshot = localTargets
        let localEntries = await Task.detached(priority: .userInitiated) { () -> [LANOPDSCatalog.BookEntry] in
            localTargetsSnapshot.compactMap { target in
                let book = target.book
                guard let info = Self.originalFileInfo(for: book, libraryRoot: libraryRoot),
                      info.format == target.format else { return nil }
                var hasCover = false
                var coverMIME: String?
                if let url = Self.effectiveCoverURL(for: book, libraryRoot: libraryRoot),
                   Self.regularFileSize(at: url) != nil {
                    hasCover = true
                    coverMIME = Self.imageMIME(forExtension: url.pathExtension)
                }
                let intro = book.introduction?.trimmingCharacters(in: .whitespacesAndNewlines)
                return LANOPDSCatalog.BookEntry(
                    publicID: target.publicID,
                    title: book.title,
                    author: book.author,
                    format: info.format,
                    updatedAt: book.lastReadAt ?? book.importedAt,
                    summary: (intro?.isEmpty == false) ? intro : nil,
                    hasCover: hasCover,
                    coverMIME: coverMIME,
                    fileSizeBytes: info.byteCount
                )
            }
        }.value

        var entries = localEntries
        for target in onlineTargets {
            let summary = target.summary
            let cachedCover = await online?.cachedCoverPath(bookID: summary.bookID)
            let coverMIME = cachedCover.flatMap { Self.imageMIME(forExtension: URL(fileURLWithPath: $0).pathExtension) }
            let latest = summary.latestChapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            entries.append(LANOPDSCatalog.BookEntry(
                publicID: target.publicID,
                title: summary.title,
                author: summary.author,
                format: .epub,
                updatedAt: updatedAt,
                summary: latest.isEmpty ? nil : "最新章节：\(latest)",
                hasCover: cachedCover != nil,
                coverMIME: coverMIME,
                fileSizeBytes: nil
            ))
        }
        return entries.sorted { $0.title.localizedCompare($1.title) == .orderedAscending }
    }

    nonisolated private static func effectiveCoverURL(for book: LocalBook, libraryRoot: URL) -> URL? {
        guard let path = book.effectiveCoverPath else { return nil }
        let bookDir = libraryRoot.appendingPathComponent(book.id, isDirectory: true)
        return try? LocalBookFiles.resource(path, in: bookDir)
    }

    nonisolated private static func originalFileInfo(for book: LocalBook, libraryRoot: URL) -> (url: URL, format: LANOPDSCatalog.Format, byteCount: Int64)? {
        guard let format = LANOPDSCatalog.Format(rawValue: book.format.rawValue) else { return nil }
        let bookDir = libraryRoot.appendingPathComponent(book.id, isDirectory: true)
        let candidate = bookDir.appendingPathComponent(LocalBookArchive.originalName(book))
        guard let validated = try? LocalBookFiles.resource(candidate, in: bookDir),
              let byteCount = regularFileSize(at: validated) else {
            return nil
        }
        return (validated, format, byteCount)
    }

    nonisolated private static func regularFileSize(at url: URL) -> Int64? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return nil
        }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              size > 0 else {
            return nil
        }
        return Int64(size)
    }

    /// 封面字节读取放后台线程，书架多封面并发请求时不阻塞主线程。
    /// MIME 先按扩展名识别，未知扩展名（CoverStore 对无扩展名地址落盘为 .img）再按文件头嗅探。
    private static func readImageFile(_ url: URL) async -> (Data, String)? {
        let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
        guard let data, !data.isEmpty, data.count <= 8 * 1024 * 1024 else { return nil }
        guard let mime = Self.imageMIME(forExtension: url.pathExtension) ?? Self.sniffImageMIME(data) else { return nil }
        return (data, mime)
    }

    nonisolated private static func imageMIME(forExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "bmp": return "image/bmp"
        default: return nil
        }
    }

    /// 文件头嗅探：只认常见位图签名，不解析内容，避免把非图片文件当封面返回。
    private static func sniffImageMIME(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "image/gif" }
        if bytes.count >= 12, bytes[0...3] == [0x52, 0x49, 0x46, 0x46], bytes[8...11] == [0x57, 0x45, 0x42, 0x50] {
            return "image/webp"
        }
        if bytes.starts(with: [0x42, 0x4D]) { return "image/bmp" }
        return nil
    }

    /// 共享运行中感知手机端书架增删或换源：只增量增删注册表，保留未变更书籍的打开态与会话令牌。
    private func refreshActiveRegistrationsIfSharing() async {
        guard isSharing else { return }
        if online == nil { online = makeOnlineReading() }
        let localBooks = (try? await library.currentSnapshot()) ?? []
        let freshOnline = await online?.summaries() ?? []
        guard isSharing else { return }
        reconcileRegistrations(localBooks: localBooks, freshOnline: freshOnline)
    }

    private func reconcileRegistrations(localBooks: [LocalBook], freshOnline: [LANOnlineReading.Summary]) {
        let rawGroups = UserDefaults.standard.string(forKey: BookshelfCustomGroups.storageKey) ?? ""
        let validGroupIDs = Set(BookshelfCustomGroups.decode(rawGroups).map(\.id))
        let salt = stableSalt
        let libraryRoot = library.rootURL

        let activeLocals = Dictionary(uniqueKeysWithValues: localBooks.compactMap { book -> (String, LocalBook)? in
            guard book.pendingArchiveRestore != true else { return nil }
            return (book.id, book)
        })
        let freshOnlineByID = Dictionary(uniqueKeysWithValues: freshOnline.map { ($0.bookID, $0) })
        summariesByNativeID = freshOnlineByID

        var expectedPublicIDs = Set<String>()
        var expectedOPDSPublicIDs = Set<String>()

        for book in activeLocals.values {
            let shelf = Self.shelfID(for: book.groupID, validIDs: validGroupIDs)
            if localOPDSFormatByID[book.id] == nil, let info = Self.originalFileInfo(for: book, libraryRoot: libraryRoot) {
                localOPDSFormatByID[book.id] = info.format
            }
            guard selectedShelfIDs.contains(shelf) else { continue }
            let publicID = Self.publicID(salt: salt, candidateID: "local:" + book.id)
            if let format = localOPDSFormatByID[book.id] {
                expectedOPDSPublicIDs.insert(publicID)
                opdsRegistrations[publicID] = .local(nativeID: book.id, format: format, shelf: shelf)
            }
            if registrations[publicID] != nil {
                expectedPublicIDs.insert(publicID)
            } else {
                let originalPref = UserDefaults.standard.object(forKey: book.originalEPUBPreferenceKey) as? Bool
                let readingMode = LocalBookReadingMode.stored(bookID: book.id)
                if let media = Self.selectionMedia(
                    for: book,
                    libraryRoot: libraryRoot,
                    originalEPUBPreference: originalPref,
                    readingMode: readingMode
                ) {
                    expectedPublicIDs.insert(publicID)
                    if media == "comic" {
                        registrations[publicID] = .localComic(nativeID: book.id)
                    } else {
                        registrations[publicID] = .local(
                            nativeID: book.id,
                            format: book.format.rawValue,
                            publication: LANPublication(book: book, root: libraryRoot)
                        )
                    }
                }
            }
        }

        for summary in freshOnline {
            let shelf = Self.shelfID(for: summary.groupID, validIDs: validGroupIDs)
            guard selectedShelfIDs.contains(shelf) else { continue }
            let publicID = Self.publicID(salt: salt, candidateID: "online:" + summary.bookID)
            if summary.media == "text" {
                expectedOPDSPublicIDs.insert(publicID)
                opdsRegistrations[publicID] = .online(summary: summary, shelf: shelf)
                expectedPublicIDs.insert(publicID)
                registrations[publicID] = .online(summary: summary)
            } else if summary.media == "comic" {
                expectedPublicIDs.insert(publicID)
                registrations[publicID] = .onlineComic(summary: summary)
            }
        }

        for staleID in Array(registrations.keys) where !expectedPublicIDs.contains(staleID) && !switchingBooks.contains(staleID) {
            registrations.removeValue(forKey: staleID)
            onlineOpened.removeValue(forKey: staleID)
            sourceSwitchCandidatesByBook.removeValue(forKey: staleID)
        }
        for staleID in Array(opdsRegistrations.keys) where !expectedOPDSPublicIDs.contains(staleID) && !switchingBooks.contains(staleID) {
            opdsRegistrations.removeValue(forKey: staleID)
        }
    }

    private func books() async throws -> [[String: Any]] {
        let localBooks = try await library.currentSnapshot()
        let freshOnline = await online?.summaries() ?? []
        reconcileRegistrations(localBooks: localBooks, freshOnline: freshOnline)
        let rawGroups = UserDefaults.standard.string(forKey: BookshelfCustomGroups.storageKey) ?? ""
        let validGroupIDs = Set(BookshelfCustomGroups.decode(rawGroups).map(\.id))
        var result: [[String: Any]] = []
        for (publicID, reg) in registrations {
            switch reg {
            case .local(let nativeID, _, _):
                guard let book = localBooks.first(where: { $0.id == nativeID && $0.pendingArchiveRestore != true }) else { continue }
                let progress = book.wholeBookProgress(chapterCount: book.chapters.count, chapterProgression: book.progression)
                let shelf = Self.shelfID(for: book.groupID, validIDs: validGroupIDs)
                guard selectedShelfIDs.contains(shelf) else { continue }
                let lastReadAt = (book.lastReadAt ?? book.importedAt).timeIntervalSince1970
                result.append(["id": publicID, "title": book.title, "author": book.author, "format": book.format.rawValue,
                               "kind": "local", "media": "text", "progress": progress, "shelf": shelf,
                               "totalChapters": book.chapters.count, "latestChapterTitle": book.chapters.last?.title ?? "",
                               "chapterTitle": book.chapters.indices.contains(book.chapterIndex) ? book.chapters[book.chapterIndex].title : "",
                               "lastReadAt": lastReadAt,
                               "searchKey": TextMatchNormalizer.canonical("\(book.title) \(book.author)")])
            case .localComic(let nativeID):
                guard let book = localBooks.first(where: { $0.id == nativeID && $0.pendingArchiveRestore != true }) else { continue }
                let progress = book.wholeBookProgress(chapterCount: book.chapters.count, chapterProgression: book.progression)
                let shelf = Self.shelfID(for: book.groupID, validIDs: validGroupIDs)
                guard selectedShelfIDs.contains(shelf) else { continue }
                let lastReadAt = (book.lastReadAt ?? book.importedAt).timeIntervalSince1970
                result.append(["id": publicID, "title": book.title, "author": book.author, "format": "epub",
                               "kind": "local", "media": "comic", "progress": progress, "shelf": shelf,
                               "totalChapters": book.chapters.count, "latestChapterTitle": book.chapters.last?.title ?? "",
                               "chapterTitle": book.chapters.indices.contains(book.chapterIndex) ? book.chapters[book.chapterIndex].title : "",
                               "lastReadAt": lastReadAt,
                               "searchKey": TextMatchNormalizer.canonical("\(book.title) \(book.author)")])
            case .online(let summary):
                let s = freshOnline.first(where: { $0.bookID == summary.bookID }) ?? summary
                let shelf = Self.shelfID(for: s.groupID, validIDs: validGroupIDs)
                guard selectedShelfIDs.contains(shelf) else { continue }
                result.append(["id": publicID, "title": s.title, "author": s.author, "format": "online",
                               "kind": "online", "media": "text", "progress": min(max(s.progression, 0), 1), "chapterTitle": s.chapterTitle,
                               "shelf": shelf, "totalChapters": s.totalChapters, "latestChapterTitle": s.latestChapterTitle,
                               "lastReadAt": s.updatedAt.timeIntervalSince1970,
                               "searchKey": TextMatchNormalizer.canonical("\(s.title) \(s.author)")])
            case .onlineComic(let summary):
                let s = freshOnline.first(where: { $0.bookID == summary.bookID }) ?? summary
                let shelf = Self.shelfID(for: s.groupID, validIDs: validGroupIDs)
                guard selectedShelfIDs.contains(shelf) else { continue }
                result.append(["id": publicID, "title": s.title, "author": s.author, "format": "online",
                               "kind": "online", "media": "comic", "progress": min(max(s.progression, 0), 1), "chapterTitle": s.chapterTitle,
                               "shelf": shelf, "totalChapters": s.totalChapters, "latestChapterTitle": s.latestChapterTitle,
                               "lastReadAt": s.updatedAt.timeIntervalSince1970,
                               "searchKey": TextMatchNormalizer.canonical("\(s.title) \(s.author)")])
            }
        }
        return result.sorted { (($0["title"] as? String) ?? "").localizedCompare(($1["title"] as? String) ?? "") == .orderedAscending }
    }

    private func catalog(_ json: [String: Any]) async throws -> LANHTTP.Response {
        guard let id = json["bookId"] as? String, let reg = registrations[id] else { return .problem(404, "这本书不在当前共享列表中。") }
        switch reg {
        case .localComic, .onlineComic:
            return .problem(422, "这本书请用漫画目录接口打开。", code: "unsupported")
        case .local(let nativeID, let format, let publication):
            guard let book = try await localBook(for: nativeID) else { throw LANReadingError.missing }
            let count = book.chapters.count
            let index = min(max(book.chapterIndex, 0), max(count - 1, 0))
            var display = 0
            if book.chapters.indices.contains(index), let content = try? await publication.content(at: index) {
                display = (try? content.displayOffset(forNativeOffset: book.textOffset ?? 0)) ?? 0
            }
            return .init(["id": id, "kind": "local", "format": format, "title": book.title, "author": book.author,
                          "chapters": book.chapters.map(\.title),
                          "resume": ["index": index, "fraction": book.progression, "offset": display],
                          "progressRevision": try await progressRevision(reg),
                          "writable": true, "network": false])
        case .online(let summary):
            guard let online else { throw LANReadingError.missing }
            let refresh = (json["refresh"] as? Bool) == true
            return try await onlineCatalog(id: id, summary: summary, online: online, forceRefresh: refresh)
        }
    }

    private func onlineCatalog(
        id: String,
        summary: LANOnlineReading.Summary,
        online: LANOnlineReading,
        forceRefresh: Bool = false
    ) async throws -> LANHTTP.Response {
        let opened = try await openOnline(id: id, summary: summary, online: online, forceRefresh: forceRefresh)
        guard let freshProgress = try await online.currentEntry(bookID: summary.bookID) else {
            throw LANReadingError.missing
        }
        let resolvedIndex = LANOnlineReading.resolveChapterIndex(in: opened.chapters, progress: freshProgress)
        return .init(["id": id, "kind": "online", "format": "online", "title": summary.title, "author": summary.author,
                      "chapters": opened.chapters.map(\.title),
                      "resume": ["index": resolvedIndex,
                                 "fraction": freshProgress.locator?.progressPercent ?? freshProgress.offset,
                                 "offset": freshProgress.locator?.textOffset ?? 0],
                      "progressRevision": LANOnlineReading.revision(freshProgress),
                      "writable": true, "network": true])
    }

    private func openOnline(
        id: String,
        summary: LANOnlineReading.Summary,
        online: LANOnlineReading,
        forceRefresh: Bool = false
    ) async throws -> LANOnlineReading.Opened {
        if !forceRefresh, let opened = onlineOpened[id] { return opened }
        let opened = try await online.open(summary, allowNetwork: true, forceRefresh: forceRefresh)
        onlineOpened[id] = opened
        return opened
    }

    private func chapter(_ json: [String: Any]) async throws -> LANHTTP.Response {
        guard let id = json["bookId"] as? String, let reg = registrations[id], let index = json["index"] as? Int else {
            return .problem(400, "缺少书籍或章节。")
        }
        let content: LANReadingContent
        let title: String
        let total: Int
        switch reg {
        case .localComic, .onlineComic:
            throw LANReadingError.unavailable
        case .local(let nativeID, _, let publication):
            guard let book = try await localBook(for: nativeID), book.chapters.indices.contains(index) else { throw LANReadingError.missing }
            content = try await publication.content(at: index)
            title = book.chapters[index].title
            total = book.chapters.count
        case .online(let summary):
            guard let online else { throw LANReadingError.missing }
            let opened = try await openOnline(id: id, summary: summary, online: online)
            guard opened.chapters.indices.contains(index) else { throw LANReadingError.missing }
            content = try await online.content(for: opened, index: index, allowNetwork: true)
            title = opened.chapters[index].title
            total = opened.chapters.count
        }
        let display = min(max(json["position"] as? Int ?? 0, 0), content.text.utf16.count)
        return .init(["bookId": id, "index": index, "title": title, "text": content.text, "position": display,
                      "revision": content.revision, "total": total, "writable": true,
                      "progressRevision": try await progressRevision(reg)])
    }

    private func progressRevision(_ reg: Registration) async throws -> String {
        switch reg {
        case .local(let nativeID, _, _):
            guard let book = try await localBook(for: nativeID) else { throw LANReadingError.missing }
            return Self.localRevision(book)
        case .online(let summary):
            guard let online else { throw LANReadingError.missing }
            return try await online.currentRevision(bookID: summary.bookID)
        case .localComic, .onlineComic:
            throw LANReadingError.unavailable
        }
    }

    private func saveProgress(_ json: [String: Any], permit: LANReadPermit) async throws -> LANHTTP.Response {
        guard let id = json["bookId"] as? String, let reg = registrations[id],
              let index = json["index"] as? Int, let offset = json["offset"] as? Int,
              let contentRevision = json["contentRevision"] as? String,
              let baseRevision = json["baseRevision"] as? String else { return .problem(400, "缺少进度位置。") }
        try Task.checkCancellation()
        let result: LANProgressResult
        switch reg {
        case .localComic, .onlineComic:
            throw LANReadingError.unavailable
        case .local(let nativeID, _, let publication):
            result = try await writeGate.run { [weak self] in
                guard let self, permit.active else { throw LANReadingError.expired }
                return try await self.writeLocal(
                    nativeID: nativeID,
                    publication: publication,
                    index: index,
                    offset: offset,
                    contentRevision: contentRevision,
                    baseRevision: baseRevision,
                    permit: permit
                )
            }
        case .online(let summary):
            guard let online else { throw LANReadingError.missing }
            result = try await writeGate.run { [weak self] in
                guard let self, permit.active else { throw LANReadingError.expired }
                let opened: LANOnlineReading.Opened
                if let cachedOpened = self.onlineOpened[id] {
                    opened = cachedOpened
                } else {
                    // 服务重启或重连后自动从本地已缓存目录恢复打开态，无需客户端先报错 401。
                    let reopened = try await online.open(summary, allowNetwork: false)
                    self.onlineOpened[id] = reopened
                    opened = reopened
                }
                let content = try await online.content(for: opened, index: index, allowNetwork: false)
                guard content.revision == contentRevision else { throw LANReadingError.conflict }
                guard permit.active else { throw LANReadingError.expired }
                let nativeOffset = try content.nativeOffset(forDisplayOffset: offset)
                let saved = try await online.save(opened: opened, index: index, nativeOffset: nativeOffset,
                    chapterProgress: content.progressFraction(forDisplayOffset: offset), expectedRevision: baseRevision)
                return LANProgressResult(revision: saved.revision, updatedAt: saved.updatedAt)
            }
        }
        lastSaved = Date()
        return .init(["ok": true, "revision": result.revision, "updatedAt": result.updatedAt.timeIntervalSince1970])
    }

    private func writeLocal(nativeID: String, publication: LANPublication, index: Int, offset: Int,
                            contentRevision: String, baseRevision: String, permit: LANReadPermit) async throws -> LANProgressResult {
        guard let book = try await localBook(for: nativeID), book.chapters.indices.contains(index) else { throw LANReadingError.missing }
        let content = try await publication.content(at: index)
        guard content.revision == contentRevision else { throw LANReadingError.conflict }
        let base = Self.localRevision(book)
        guard base == baseRevision else { throw LANReadingError.conflict }
        let nativeOffset = try content.nativeOffset(forDisplayOffset: offset)
        let updated = try await library.saveSharedProgress(expected: book, chapter: index, progression: content.progressFraction(forDisplayOffset: offset),
            resourcePath: book.chapters[index].path, textOffset: nativeOffset, permit: permit)
        let revision = Self.localRevision(updated)
        return LANProgressResult(revision: revision, updatedAt: updated.lastReadAt ?? Date())
    }

    // MARK: - 局域网换源（仅在线文字书，复用既有唯一提交用例）

    private func sourceSwitchCandidates(_ json: [String: Any]) async throws -> LANHTTP.Response {
        guard let id = json["bookId"] as? String, let reg = registrations[id] else {
            return .problem(404, "这本书不在当前共享列表中。", code: "missing")
        }
        guard case .online(let summary) = reg else {
            return .problem(422, "仅在线文字书支持换源。", code: "unsupported")
        }
        guard let online else { throw LANReadingError.unavailable }
        let forceRefresh = (json["refresh"] as? Bool) == true
        let result = try await online.sourceSwitchCandidates(for: summary, forceRefresh: forceRefresh)

        var tokenMap: [String: AlternativeSource] = [:]
        var payloadItems: [[String: Any]] = []
        payloadItems.reserveCapacity(result.candidates.count)
        for (idx, candidate) in result.candidates.enumerated() {
            let token = "c\(idx)"
            tokenMap[token] = candidate
            var item: [String: Any] = [
                "candidateId": token,
                "sourceName": candidate.sourceName,
                "bookName": candidate.bookName.isEmpty ? summary.title : candidate.bookName,
                "matchLabel": candidate.matchLevelLabel
            ]
            if let author = candidate.displayAuthor, !author.isEmpty {
                item["author"] = author
            }
            if let lastChapter = candidate.displayLastChapterTitle, !lastChapter.isEmpty {
                item["lastChapterTitle"] = lastChapter
            }
            if let ms = candidate.respondTimeMs, ms > 0 {
                item["respondTimeMs"] = ms
            }
            payloadItems.append(item)
        }
        sourceSwitchCandidatesByBook[id] = tokenMap

        return .init([
            "bookId": id,
            "currentSource": result.currentSourceName,
            "blockedCount": result.blockedCount,
            "candidates": payloadItems
        ])
    }

    private func commitSourceSwitch(_ json: [String: Any], permit: LANReadPermit) async throws -> LANHTTP.Response {
        guard let id = json["bookId"] as? String,
              let candidateId = json["candidateId"] as? String else {
            return .problem(400, "缺少书籍或候选书源。")
        }
        guard let reg = registrations[id] else {
            return .problem(404, "这本书不在当前共享列表中。", code: "missing")
        }
        guard case .online(let summary) = reg else {
            return .problem(422, "仅在线文字书支持换源。", code: "unsupported")
        }
        guard let candidate = sourceSwitchCandidatesByBook[id]?[candidateId] else {
            return .problem(404, "换源候选已失效，请重新搜索书源。", code: "candidate_expired")
        }
        guard let online else { throw LANReadingError.unavailable }
        guard !switchingBooks.contains(id) else {
            return .problem(409, "换源处理中，请稍后再试。", code: "busy")
        }
        guard permit.active else { throw LANReadingError.expired }

        switchingBooks.insert(id)
        defer { switchingBooks.remove(id) }

        let chapterIndex = json["chapterIndex"] as? Int
        let chapterFraction = (json["chapterFraction"] as? NSNumber)?.doubleValue
        let overwrite = (json["overwrite"] as? Bool) == true
        // 经 writeGate 与在途进度写回串行化，避免旧书进度回写与换源事务并发竞争。
        let (outcome, finalProgressRev, resumeOffset, resumeFraction) = try await writeGate.run { [weak self] () -> (LANOnlineReading.SourceSwitchCommitOutcome, String, Int, Double) in
            guard let self, permit.active else { throw LANReadingError.expired }
            let committed = try await online.switchSource(
                for: summary,
                opened: self.onlineOpened[id],
                candidate: candidate,
                currentChapterIndex: chapterIndex,
                overwriteTarget: overwrite
            )
            var rev = LANOnlineReading.revision(committed.newOpened.progress)
            var mappedOffset = committed.newOpened.progress.locator?.textOffset ?? 0
            var mappedFraction = committed.newOpened.progress.locator?.progressPercent ?? committed.newOpened.progress.offset

            // 若客户端携带了换源前的章内阅读比例，且成功匹配到了对应章节（非回退首章），按比例恢复到新源正文对应位置。
            if !committed.isFallbackToFirstChapter,
               let rawFraction = chapterFraction,
               rawFraction.isFinite,
               rawFraction > 0,
               let content = committed.prefetchedContent {
                let snappedOffset = content.snappedDisplayOffset(forFraction: rawFraction)
                if snappedOffset > 0 {
                    let appliedFraction = content.progressFraction(forDisplayOffset: snappedOffset)
                    if let saved = try? await online.save(
                        opened: committed.newOpened,
                        index: committed.mappedIndex,
                        nativeOffset: snappedOffset,
                        chapterProgress: appliedFraction,
                        expectedRevision: rev
                    ) {
                        rev = saved.revision
                        mappedOffset = snappedOffset
                        mappedFraction = appliedFraction
                    }
                }
            }
            return (committed, rev, mappedOffset, mappedFraction)
        }

        guard permit.active else { throw LANReadingError.expired }

        let newSummary = outcome.newSummary
        let newPublicID = Self.publicID(salt: stableSalt, candidateID: "online:" + newSummary.bookID)

        // 原地更新共享注册表与 OPDS 索引，使新 bookId 立即生效且旧 bookId 不再残留。
        let oldShelf = opdsRegistrations[id]?.shelf ?? {
            let rawGroups = UserDefaults.standard.string(forKey: BookshelfCustomGroups.storageKey) ?? ""
            let validGroupIDs = Set(BookshelfCustomGroups.decode(rawGroups).map(\.id))
            return Self.shelfID(for: newSummary.groupID, validIDs: validGroupIDs)
        }()

        sourceSwitchCandidatesByBook.removeValue(forKey: id)
        if newPublicID != id {
            registrations.removeValue(forKey: id)
            opdsRegistrations.removeValue(forKey: id)
            onlineOpened.removeValue(forKey: id)
        }
        summariesByNativeID.removeValue(forKey: summary.bookID)
        summariesByNativeID[newSummary.bookID] = newSummary

        registrations[newPublicID] = .online(summary: newSummary)
        if selectedShelfIDs.contains(oldShelf) {
            opdsRegistrations[newPublicID] = .online(summary: newSummary, shelf: oldShelf)
        }
        onlineOpened[newPublicID] = outcome.newOpened

        candidates.removeAll { $0.id == "online:" + summary.bookID || $0.id == "online:" + newSummary.bookID }
        candidates.append(LANCandidate(
            id: "online:" + newSummary.bookID,
            title: newSummary.title,
            author: newSummary.author,
            format: "online",
            kind: "online",
            media: "text",
            chapterTitle: newSummary.chapterTitle,
            progress: min(max(newSummary.progression, 0), 1),
            supported: true,
            shelf: oldShelf
        ))
        candidates.sort { $0.title.localizedCompare($1.title) == .orderedAscending }
        lastSaved = Date()

        let progressRev = finalProgressRev
        var payload: [String: Any] = [
            "ok": true,
            "oldBookId": id,
            "bookId": newPublicID,
            "title": newSummary.title,
            "author": newSummary.author,
            "sourceName": outcome.targetSourceName,
            "chapters": outcome.newOpened.chapters.map(\.title),
            "resume": [
                "index": outcome.mappedIndex,
                "fraction": resumeFraction,
                "offset": resumeOffset
            ],
            "progressRevision": progressRev,
            "mappingMethod": outcome.mappingMethod,
            "isFallbackToFirstChapter": outcome.isFallbackToFirstChapter,
            "writable": true
        ]
        if let content = outcome.prefetchedContent, outcome.newOpened.chapters.indices.contains(outcome.mappedIndex) {
            let chapter = outcome.newOpened.chapters[outcome.mappedIndex]
            payload["chapter"] = [
                "bookId": newPublicID,
                "index": outcome.mappedIndex,
                "title": chapter.title,
                "text": content.text,
                "position": 0,
                "revision": content.revision,
                "total": outcome.newOpened.chapters.count,
                "progressRevision": progressRev
            ]
        }
        return .init(payload)
    }

    // MARK: - 漫画路由

    private func comicPage(publicID: String, reg: Registration, index: Int, page: Int) async throws -> LANHTTP.Response {
        guard let comic else { return .problem(422, "漫画阅读暂不可用。", code: "unsupported") }
        switch reg {
        case .localComic(let nativeID):
            guard let book = try await localBook(for: nativeID) else { throw LANReadingError.missing }
            let opened = try await comic.openLocal(publicID: publicID, book: book, root: library.rootURL)
            if let payload = await comic.localPage(pages: opened.pages, index: index, page: page) {
                return .init(payload.0, mime: payload.1)
            }
            return .problem(404, "没有可用的图片。")
        case .onlineComic(let summary):
            let opened = try await comic.openOnline(publicID: publicID, summary: summary)
            let payload = try await comic.onlinePage(publicID: publicID, opened: opened, index: index, page: page)
            return .init(payload.0, mime: payload.1)
        case .local, .online:
            return .problem(422, "这本书不是漫画。", code: "unsupported")
        }
    }

    private func comicCatalog(_ json: [String: Any]) async throws -> LANHTTP.Response {
        guard let id = json["bookId"] as? String, let reg = registrations[id] else { return .problem(404, "这本书不在当前共享列表中。") }
        guard let comic else { throw LANReadingError.unavailable }
        switch reg {
        case .localComic(let nativeID):
            guard let book = try await localBook(for: nativeID) else { throw LANReadingError.missing }
            let opened = try await comic.openLocal(publicID: id, book: book, root: library.rootURL)
            return .init(comic.localCatalogPayload(publicID: id, book: book, pages: opened.pages, baseRevision: Self.localRevision(book)))
        case .onlineComic(let summary):
            let opened = try await comic.openOnline(publicID: id, summary: summary)
            return .init(comic.onlineCatalogPayload(publicID: id, opened: opened))
        case .local, .online:
            return .problem(422, "这本书不是漫画。", code: "unsupported")
        }
    }

    private func comicChapter(_ json: [String: Any]) async throws -> LANHTTP.Response {
        guard let id = json["bookId"] as? String, let reg = registrations[id], let index = json["index"] as? Int else {
            return .problem(400, "缺少书籍或章节。")
        }
        guard let comic else { throw LANReadingError.unavailable }
        switch reg {
        case .localComic(let nativeID):
            guard let book = try await localBook(for: nativeID) else { throw LANReadingError.missing }
            let opened = try await comic.openLocal(publicID: id, book: book, root: library.rootURL)
            var payload = try comic.localChapterPayload(book: book, pages: opened.pages, index: index)
            payload["bookId"] = id
            payload["progressRevision"] = Self.localRevision(book)
            return .init(payload)
        case .onlineComic(let summary):
            let opened = try await comic.openOnline(publicID: id, summary: summary)
            let progressRevision = try await comic.currentRevision(bookID: summary.bookID)
            var payload = try await comic.onlineChapterPayload(publicID: id, opened: opened, index: index, progressRevision: progressRevision)
            payload["bookId"] = id
            return .init(payload)
        case .local, .online:
            return .problem(422, "这本书不是漫画。", code: "unsupported")
        }
    }

    private func saveComicProgress(_ json: [String: Any], permit: LANReadPermit) async throws -> LANHTTP.Response {
        guard let id = json["bookId"] as? String, let reg = registrations[id],
              let index = json["index"] as? Int, let page = json["page"] as? Int,
              let rawFraction = json["fraction"] as? Double,
              let contentRevision = json["contentRevision"] as? String,
              let baseRevision = json["baseRevision"] as? String else { return .problem(400, "缺少进度位置。") }
        let fraction = min(max(rawFraction, 0), 1)
        guard let comic else { throw LANReadingError.unavailable }
        try Task.checkCancellation()
        let result: LANProgressResult
        switch reg {
        case .localComic(let nativeID):
            result = try await writeGate.run { [weak self] in
                guard let self else { throw LANReadingError.expired }
                guard let book = try await self.localBook(for: nativeID), book.chapters.indices.contains(index) else { throw LANReadingError.missing }
                let opened = try await comic.openLocal(publicID: id, book: book, root: self.library.rootURL)
                // 页表版本变化（章节文件被替换或重新导入）时拒绝旧坐标。
                guard LANComicReading.localPagesRevision(book: opened.book, index: index, pages: opened.pages) == contentRevision else { throw LANReadingError.conflict }
                guard Self.localRevision(book) == baseRevision else { throw LANReadingError.conflict }
                let progression = try LANComicReading.localProgression(pages: opened.pages, index: index, page: page)
                let updated = try await self.library.saveSharedProgress(expected: book, chapter: index, progression: progression,
                    resourcePath: book.chapters[index].path, textOffset: nil, comicPageOffset: fraction, permit: permit)
                return LANProgressResult(revision: Self.localRevision(updated), updatedAt: updated.lastReadAt ?? Date())
            }
        case .onlineComic(let summary):
            result = try await writeGate.run { [weak self] in
                guard let self else { throw LANReadingError.expired }
                let opened = try await comic.openOnline(publicID: id, summary: summary)
                // 清单版本复核：章内页表变化时拒绝旧坐标。
                let manifest = try await comic.onlineChapter(publicID: id, opened: opened, index: index)
                guard manifest.revision == contentRevision else { throw LANReadingError.conflict }
                guard permit.active else { throw LANReadingError.expired }
                let saved = try await comic.saveOnline(publicID: id, opened: opened, index: index, page: page,
                    fraction: fraction, expectedRevision: baseRevision)
                return LANProgressResult(revision: saved.revision, updatedAt: saved.updatedAt)
            }
        case .local, .online:
            return .problem(422, "这本书不是漫画。", code: "unsupported")
        }
        lastSaved = Date()
        return .init(["ok": true, "revision": result.revision, "updatedAt": result.updatedAt.timeIntervalSince1970])
    }

    static func randomToken(_ count: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return LANReadingContent.urlSafe(Data(bytes).base64EncodedString())
    }
}

private struct LANProgressResult: Sendable {
    let revision: String
    let updatedAt: Date
}

/// Main-actor FIFO for progress writes and source switches. Each queued operation checks the latest state after the previous commit.
@MainActor
private final class LANWriteGate {
    private var tail: Task<Void, Never>?
    func run<T: Sendable>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            return try await operation()
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }
}
