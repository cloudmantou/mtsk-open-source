//
//  PromoteBookToBookshelfUseCase.swift
//  mtsk
//
//  speech-resume：听过自动入书架，但绝不覆盖文字阅读位置。
//  已有 ReadingProgressEntry：只把 isInBookshelf 翻成 true，章节/locator/offset 原样保留。
//  完全没有记录：才创建最小书架记录（locator = nil，章节取听书章节）。
//  调用后发送 .bookshelfDidChange，书架即时出现。
//

import Foundation

struct PromoteBookToBookshelfUseCase: Sendable {
    private let progressRepository: ProgressRepositoryProtocol
    private let activeGroupIDProvider: @Sendable () -> String?

    init(
        progressRepository: ProgressRepositoryProtocol,
        activeGroupIDProvider: @escaping @Sendable () -> String? = { nil }
    ) {
        self.progressRepository = progressRepository
        self.activeGroupIDProvider = activeGroupIDProvider
    }

    @discardableResult
    func execute(
        bookID: String,
        bookTitle: String,
        author: String,
        coverURL: String,
        coverLocalPath: String?,
        listenChapterURL: String,
        listenChapterTitle: String,
        sourceID: String? = nil,
        updatedAt: Date = Date(),
        groupIntent: BookshelfGroupIntent? = nil,
        ensureBookExtra: Bool = false
    ) async throws -> ReadingProgressEntry {
        let trimmedSourceID = sourceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let initialLocator: ReaderLocator? = trimmedSourceID.isEmpty ? nil : ReaderLocator.legacy(
            bookID: bookID,
            sourceID: trimmedSourceID,
            chapterID: "",
            chapterURL: listenChapterURL,
            chapterTitle: listenChapterTitle,
            chapterIndex: 0,
            offset: 0,
            updatedAt: updatedAt
        )
        let seed = BookshelfPromotionSeed(
            bookID: bookID,
            bookTitle: bookTitle,
            author: author,
            coverURL: coverURL,
            coverLocalPath: coverLocalPath ?? "",
            initialChapterURL: listenChapterURL,
            initialChapterTitle: listenChapterTitle,
            initialOffset: 0,
            initialLocator: initialLocator,
            requestedAt: updatedAt
        )
        let resolvedIntent = groupIntent ?? .inheritActiveOnFirstAdd(activeGroupIDProvider())
        let result = try await progressRepository.promoteToBookshelf(
            seed,
            groupIntent: resolvedIntent,
            ensureBookExtra: ensureBookExtra
        )
        if result.didPersist {
            await MainActor.run {
                BookshelfChangeEvent.post(.bookUpserted(bookID: bookID))
            }
        }
        return result.entry
    }
}
