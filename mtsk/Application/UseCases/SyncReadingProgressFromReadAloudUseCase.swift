//
//  SyncReadingProgressFromReadAloudUseCase.swift
//  mtsk
//
//  听书停止/暂停时，把听到的位置写回阅读进度，退出听书后阅读和书架都从这里继续。
//  只在「听书刚刚播放过」的时刻调用；对已暂停的会话再点停止不应同步，否则会把读到更后面的进度倒退回旧听书位置。
//

import Foundation

struct SyncReadingProgressFromReadAloudUseCase: Sendable {
    private let progressRepository: ProgressRepositoryProtocol

    init(progressRepository: ProgressRepositoryProtocol) {
        self.progressRepository = progressRepository
    }

    @discardableResult
    func execute(_ listening: ReadAloudProgressEntry) async throws -> Bool {
        guard !LocalBookReadAloudSource.isLocalBookID(listening.bookID),
              !listening.chapterURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let outcome = try await progressRepository.syncFromReadAloud(listening)
        guard case .saved(let synced) = outcome else {
            return false
        }
        let syncedSourceID = synced.locator?.sourceID ?? listening.sourceID
        await MainActor.run {
            LastActualReadingStore.shared.record(
                bookID: synced.bookID,
                sourceID: syncedSourceID,
                mediaKind: "text",
                isLocal: false,
                lastReadAt: synced.updatedAt
            )
            BookshelfChangeEvent.post(.progressUpdated(bookID: synced.bookID))
        }
        return true
    }
}
