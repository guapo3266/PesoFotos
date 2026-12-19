import Foundation
import PesoFotosCore
import Testing

@Suite("DeleteQueueCalculator")
struct DeleteQueueLogicTests {
    private let baseDate = Date(timeIntervalSince1970: 1_720_000_000)

    private func makeItem(id: String, bytes: Int64, offset: TimeInterval = 0) -> MediaAssetItem {
        MediaAssetItem(
            id: id,
            mediaKind: .video,
            categories: [.all, .videos],
            localBytes: bytes,
            availability: .local,
            sizeMethod: .avURLAssetTotalAllocated,
            measuredAt: baseDate,
            creationDate: baseDate.addingTimeInterval(offset)
        )
    }

    @Test func summarizesQueuedItemsSortedLargestFirst() {
        let catalog: [String: MediaAssetItem] = [
            "small": makeItem(id: "small", bytes: 100),
            "big": makeItem(id: "big", bytes: 900),
            "tie-older": makeItem(id: "tie-older", bytes: 500, offset: 1),
            "tie-newer": makeItem(id: "tie-newer", bytes: 500, offset: 10),
            "unlisted": makeItem(id: "unlisted", bytes: 9_999),
        ]

        let summary = DeleteQueueCalculator.summary(
            queuedIDs: ["small", "big", "tie-older", "tie-newer", "missing"],
            catalog: catalog
        )

        #expect(summary.count == 4)
        #expect(!summary.isEmpty)
        #expect(summary.totalLocalBytes == 2_000)
        #expect(summary.items.map(\.id) == ["big", "tie-newer", "tie-older", "small"])
    }

    @Test func returnsEmptySummaryForEmptyQueue() {
        let summary = DeleteQueueCalculator.summary(queuedIDs: [], items: [makeItem(id: "a", bytes: 500)])
        #expect(summary.isEmpty)
        #expect(summary.count == 0)
        #expect(summary.totalLocalBytes == 0)
    }

    @Test func reconcilesRemovedAndValidIDs() {
        let queue: Set<String> = ["a", "b", "c", "d"]
        #expect(DeleteQueueCalculator.reconcile(queuedIDs: queue, removing: ["b", "z"]) == ["a", "c", "d"])
        #expect(DeleteQueueCalculator.reconcile(queuedIDs: queue, validIDs: ["a", "c", "x"]) == ["a", "c"])
    }

    @Test func preservesQueueIntactOnCancelOrFailure() {
        let queue: Set<String> = ["a", "b", "c"]

        let cancelled = BatchDeleteResult(
            deletedIDs: [],
            alreadyMissingIDs: ["b"],
            failure: .userCancelled
        )
        #expect(DeleteQueueCalculator.applyDeleteResult(queuedIDs: queue, result: cancelled) == queue)

        let denied = BatchDeleteResult(failure: .permissionDenied)
        #expect(DeleteQueueCalculator.applyDeleteResult(queuedIDs: queue, result: denied) == queue)

        let libError = BatchDeleteResult(failure: .libraryError("PHPhotosError 3105"))
        #expect(DeleteQueueCalculator.applyDeleteResult(queuedIDs: queue, result: libError) == queue)
    }

    @Test func removesDeletedAndAlreadyMissingOnSuccessWhilePreservingNewAdditions() {
        let queue: Set<String> = ["a", "b", "c", "added-while-confirming"]
        let result = BatchDeleteResult(
            deletedIDs: ["a"],
            alreadyMissingIDs: ["b", "external"],
            failure: nil,
            estimatedBytesMovedToRecentlyDeleted: 1_000
        )

        #expect(result.resolvedRemovedIDs == ["a", "b", "external"])
        #expect(
            DeleteQueueCalculator.applyDeleteResult(queuedIDs: queue, result: result)
                == ["c", "added-while-confirming"]
        )
    }
}
