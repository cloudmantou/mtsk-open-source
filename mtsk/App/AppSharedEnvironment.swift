//
//  AppSharedEnvironment.swift
//  mtsk
//

import Combine
import SwiftUI

@MainActor
extension DependencyContainer {
    var coverImageDependencies: CoverImageDependencies {
        CoverImageDependencies(
            coverStore: coverStore,
            sourceRepository: sourceRepository,
            legadoImageDecoder: { [weak self] in self?.legadoImageDecoder }
        )
    }

    var sourceAuthRecoveryDependencies: SourceAuthRecoveryDependencies {
        SourceAuthRecoveryDependencies(
            sourceRepository: sourceRepository,
            legadoAccessActionService: legadoAccessActionService,
            sourceAuthCoordinator: sourceAuthCoordinator
        )
    }

    var sourceSwitchAuthDependencies: SourceSwitchAuthDependencies {
        SourceSwitchAuthDependencies(
            sourceRepository: sourceRepository,
            legadoAccessActionService: legadoAccessActionService,
            sourceScriptToastCenter: sourceScriptToastCenter,
            sourceLoginRejections: sourceLoginRejections,
            invalidateXBSResponseCache: { [weak self] sources in
                self?.invalidateXBSResponseCache(for: sources)
            }
        )
    }

    var catalogCacheMarksDependencies: CatalogCacheMarksDependencies {
        let repository = cacheRepository
        return CatalogCacheMarksDependencies(
            loadCachedChapterIDs: { sourceID, chapters, fallbackBookURL in
                (try? await repository.cachedChapterIDs(
                    sourceID: sourceID,
                    chapters: chapters,
                    fallbackBookURL: fallbackBookURL
                )) ?? []
            },
            changesPublisher: { sourceID in
                NotificationCenter.default.publisher(for: SQLiteCacheRepository.chapterContentDidChange)
                    .filter { [weak repository] note in
                        guard let repository,
                              (note.object as? SQLiteCacheRepository) === repository else {
                            return false
                        }
                        let changedSource = note.userInfo?["sourceID"] as? String
                        return changedSource == nil || changedSource == sourceID
                    }
                    .map { _ in () }
                    .eraseToAnyPublisher()
            }
        )
    }
}

extension View {
    /// 向根视图及独立弹窗/UIHostingController 子树统一注入应用容器与共享控件所需的窄环境依赖。
    @MainActor
    func appContainerEnvironment(_ container: DependencyContainer) -> some View {
        environmentObject(container)
            .environment(\.coverImageDependencies, container.coverImageDependencies)
            .environment(\.catalogCacheMarksDependencies, container.catalogCacheMarksDependencies)
    }
}
