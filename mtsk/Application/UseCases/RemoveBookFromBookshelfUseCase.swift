import Foundation

struct RemoveBookFromBookshelfUseCase: Sendable {
    typealias PrepareSourceRemoval = @Sendable (String, String?) async -> (@MainActor @Sendable () -> Void)?
    typealias AbandonReadAloudSession = @Sendable (String) async -> Void
    private let repository: any BookshelfRemovalRepositoryProtocol
    /// 用来清理自定义封面文件；为 nil 时只移出书架（测试与旧调用方）。
    private let bookExtraRepository: (any BookExtraRepositoryProtocol)?
    /// 漫画书：移出时连同漫画进度一起删，事先从进度里取书源 ID 定位图片缓存分片。
    private let comicProgressRepository: (any ComicReadingProgressRepositoryProtocol)?
    private let comicImageCache: ComicImageCache?
    private let prepareSourceRemoval: PrepareSourceRemoval?
    private let abandonReadAloudSession: AbandonReadAloudSession?

    init(
        repository: any BookshelfRemovalRepositoryProtocol,
        bookExtraRepository: (any BookExtraRepositoryProtocol)? = nil,
        comicProgressRepository: (any ComicReadingProgressRepositoryProtocol)? = nil,
        comicImageCache: ComicImageCache? = nil,
        prepareSourceRemoval: PrepareSourceRemoval? = nil,
        abandonReadAloudSession: AbandonReadAloudSession? = nil
    ) {
        self.repository = repository
        self.bookExtraRepository = bookExtraRepository
        self.comicProgressRepository = comicProgressRepository
        self.comicImageCache = comicImageCache
        self.prepareSourceRemoval = prepareSourceRemoval
        self.abandonReadAloudSession = abandonReadAloudSession
    }

    func execute(bookID: String, catalogURL: String? = nil) async throws {
        let trimmedBookID = bookID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBookID.isEmpty else {
            throw ReaderError.storageFailure("书籍标识为空，无法移出书架")
        }
        // B08：在数据层事务删除前先隔离听书会话（停播并排空在途 debounce 保存）。
        await abandonReadAloudSession?(trimmedBookID)
        // 移出会连同 book_extra 一起删掉；先记下自定义封面文件名，否则之后无从知道该删哪张图。
        let customCover = (try? await bookExtraRepository?.fetch(bookID: trimmedBookID))?.customCover
        let comicSourceID = (try? await comicProgressRepository?.fetch(bookID: trimmedBookID))?.sourceID
        let sourceRemoval = await prepareSourceRemoval?(trimmedBookID, catalogURL)
        try await repository.remove(bookID: trimmedBookID)
        await MainActor.run {
            LastActualReadingStore.shared.clearIfMatches(bookID: trimmedBookID, isLocal: false)
        }
        if let sourceRemoval { await sourceRemoval() }
        await removeOrphanedCover(customCover)
        if let comicSourceID, let comicImageCache {
            await comicImageCache.removeBook(sourceID: comicSourceID, bookID: trimmedBookID)
        }
    }

    /// 换源迁移后的另一条记录可能共用同一张封面：只有没有任何记录再引用时才删文件。
    private func removeOrphanedCover(_ name: String?) async {
        guard let name, let url = BookCustomCoverFiles.url(for: name),
              let isReferenced = try? await bookExtraRepository?.isCustomCoverReferenced(name),
              !isReferenced else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// 本地书删除结果：区分主存储（本地书库文件/清单）与附属 SQLite 表清理状态（B08）。
struct LocalBookRemovalOutcome: Equatable, Sendable {
    let removedFromLibrary: Bool
    let auxiliaryCleanupError: String?
}

/// 本地书删除编排用例（B08）：收口视图层的听书会话隔离、本地书库删除与多表附属清理，避免半删静默吞错。
struct RemoveLocalBookUseCase: Sendable {
    typealias AbandonReadAloudSession = @Sendable (String) async -> Void
    typealias RemoveFromLocalLibrary = @MainActor @Sendable () async -> Bool

    private let readAloudProgressRepository: any ReadAloudProgressRepositoryProtocol
    private let bookmarkRepository: any BookmarkRepositoryProtocol
    private let bookAnnotationRepository: any BookAnnotationRepositoryProtocol
    private let abandonReadAloudSession: AbandonReadAloudSession?

    init(
        readAloudProgressRepository: any ReadAloudProgressRepositoryProtocol,
        bookmarkRepository: any BookmarkRepositoryProtocol,
        bookAnnotationRepository: any BookAnnotationRepositoryProtocol,
        abandonReadAloudSession: AbandonReadAloudSession? = nil
    ) {
        self.readAloudProgressRepository = readAloudProgressRepository
        self.bookmarkRepository = bookmarkRepository
        self.bookAnnotationRepository = bookAnnotationRepository
        self.abandonReadAloudSession = abandonReadAloudSession
    }

    func execute(
        localReadAloudBookID: String,
        removeFromLibrary: RemoveFromLocalLibrary
    ) async -> LocalBookRemovalOutcome {
        let trimmedID = localReadAloudBookID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedID.isEmpty {
            await abandonReadAloudSession?(trimmedID)
        }
        guard await removeFromLibrary() else {
            return LocalBookRemovalOutcome(removedFromLibrary: false, auxiliaryCleanupError: nil)
        }
        guard !trimmedID.isEmpty else {
            return LocalBookRemovalOutcome(removedFromLibrary: true, auxiliaryCleanupError: nil)
        }

        // 各附属表独立尝试清理：单表失败不阻断其余表清理，并汇总错误供上层展示或重试。
        var errors: [String] = []
        do {
            try await readAloudProgressRepository.retire(bookID: trimmedID)
            try await readAloudProgressRepository.remove(bookID: trimmedID)
        } catch {
            errors.append(error.localizedDescription)
        }
        do {
            try await bookmarkRepository.removeBook(bookID: trimmedID)
        } catch {
            errors.append(error.localizedDescription)
        }
        do {
            try await bookAnnotationRepository.removeBook(bookID: trimmedID)
        } catch {
            errors.append(error.localizedDescription)
        }
        let combinedError = errors.isEmpty ? nil : errors.joined(separator: "；")
        return LocalBookRemovalOutcome(
            removedFromLibrary: true,
            auxiliaryCleanupError: combinedError
        )
    }
}
