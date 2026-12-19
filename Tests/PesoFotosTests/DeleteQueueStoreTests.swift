import Foundation
@testable import PesoFotos
import PesoFotosCore
import Testing

@Suite("DeleteQueueStore")
struct DeleteQueueStoreTests {
    @Test("Multi-selection transfers into queue and user cancellation keeps queue intact")
    @MainActor
    func cancellationPreservesQueue() async {
        let library = ConfigurableDeleteLibrary(
            result: BatchDeleteResult(failure: .userCancelled)
        )
        let queueStore = DeleteQueueStore(library: library)
        let item1 = makeItem(id: "1", bytes: 4_000_000)
        let item2 = makeItem(id: "2", bytes: 6_000_000)
        let catalog = ["1": item1, "2": item2]

        queueStore.enqueue(contentsOf: ["1", "2"])
        let initialSummary = queueStore.summary(catalog: catalog)
        #expect(initialSummary.count == 2)
        #expect(initialSummary.totalLocalBytes == 10_000_000)
        #expect(initialSummary.items.map(\.id) == ["2", "1"])

        let result = await queueStore.confirmBatchDelete(catalog: catalog)
        #expect(result?.failure == .userCancelled)
        #expect(queueStore.queuedIDs == ["1", "2"])
        #expect(queueStore.showResultBanner == false)
        #expect(queueStore.lastErrorMessage != nil)
    }

    @Test("Successful delete removes deleted and alreadyMissing IDs and displays post-delete banner")
    @MainActor
    func successfulDeleteRemovesResolvedIDs() async {
        let library = ConfigurableDeleteLibrary(
            result: BatchDeleteResult(
                deletedIDs: ["1"],
                alreadyMissingIDs: ["2"],
                estimatedBytesMovedToRecentlyDeleted: 4_000_000
            )
        )
        let queueStore = DeleteQueueStore(library: library)
        let catalog = [
            "1": makeItem(id: "1", bytes: 4_000_000),
            "2": makeItem(id: "2", bytes: 6_000_000),
            "3": makeItem(id: "3", bytes: 1_000_000)
        ]

        queueStore.enqueue(contentsOf: ["1", "2", "3"])
        queueStore.isPresentingSheet = true

        let result = await queueStore.confirmBatchDelete(catalog: catalog)
        #expect(result?.failure == nil)
        #expect(queueStore.queuedIDs == ["3"])
        #expect(queueStore.showResultBanner == true)
        #expect(queueStore.isPresentingSheet == false)
        #expect(queueStore.lastErrorMessage == nil)
    }

    @Test("External removal reconciles queuedIDs cleanly")
    @MainActor
    func externalRemovalReconcilesQueue() {
        let library = ConfigurableDeleteLibrary(result: BatchDeleteResult())
        let queueStore = DeleteQueueStore(library: library)
        queueStore.enqueue(contentsOf: ["x", "y", "z"])

        queueStore.reconcileRemoving(["y", "nonexistent"])
        #expect(queueStore.queuedIDs == ["x", "z"])
    }

    @Test("Confirming delete sends both in-catalog and out-of-catalog queued IDs")
    @MainActor
    func confirmDeleteIncludesOutOfCatalogIDs() async {
        let recorder = DeleteRequestRecorder()
        let library = ConfigurableDeleteLibrary(
            result: BatchDeleteResult(
                deletedIDs: ["in-catalog"],
                alreadyMissingIDs: ["stale-id"],
                estimatedBytesMovedToRecentlyDeleted: 4_000_000
            ),
            recorder: recorder
        )
        let queueStore = DeleteQueueStore(library: library)
        let catalog = ["in-catalog": makeItem(id: "in-catalog", bytes: 4_000_000)]

        queueStore.enqueue(contentsOf: ["in-catalog", "stale-id"])
        let result = await queueStore.confirmBatchDelete(catalog: catalog)

        let requestedIDs = await recorder.lastRequestedIDs
        #expect(requestedIDs == ["in-catalog", "stale-id"])
        #expect(result?.failure == nil)
        #expect(queueStore.queuedIDs.isEmpty)
    }
}

private actor DeleteRequestRecorder {
    private(set) var lastRequestedIDs: [String] = []

    func record(_ ids: [String]) {
        lastRequestedIDs = ids
    }
}

private func makeItem(id: String, bytes: Int64) -> MediaAssetItem {
    MediaAssetItem(
        id: id,
        mediaKind: .video,
        categories: [.all, .videos],
        localBytes: bytes,
        availability: .local,
        sizeMethod: .avURLAssetTotalAllocated,
        measuredAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
}

private struct ConfigurableDeleteLibrary: PhotoLibraryProviding {
    let result: BatchDeleteResult
    let recorder: DeleteRequestRecorder?

    init(result: BatchDeleteResult, recorder: DeleteRequestRecorder? = nil) {
        self.result = result
        self.recorder = recorder
    }

    func authorizationStatus() -> PhotoAuthorizationState { .authorized }
    func requestAuthorization() async -> PhotoAuthorizationState { .authorized }
    func fetchAssetDescriptors() async throws -> [RawAssetDescriptor] { [] }
    func deleteAssets(localIdentifiers: [String]) async -> BatchDeleteResult {
        await recorder?.record(localIdentifiers)
        return result
    }
    func libraryChanges() -> AsyncStream<PhotoLibraryChangeEvent> {
        AsyncStream { continuation in continuation.finish() }
    }
}
