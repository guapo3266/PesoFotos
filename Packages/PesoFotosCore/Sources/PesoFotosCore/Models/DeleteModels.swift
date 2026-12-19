import Foundation

public enum DeleteFailure: Sendable, Equatable, Hashable {
    case userCancelled
    case permissionDenied
    case libraryError(String)
}

public struct BatchDeleteResult: Sendable, Equatable {
    public let deletedIDs: [String]
    public let alreadyMissingIDs: [String]
    public let failure: DeleteFailure?
    public let estimatedBytesMovedToRecentlyDeleted: Int64

    public init(
        deletedIDs: [String] = [],
        alreadyMissingIDs: [String] = [],
        failure: DeleteFailure? = nil,
        estimatedBytesMovedToRecentlyDeleted: Int64 = 0
    ) {
        self.deletedIDs = deletedIDs
        self.alreadyMissingIDs = alreadyMissingIDs
        self.failure = failure
        self.estimatedBytesMovedToRecentlyDeleted = estimatedBytesMovedToRecentlyDeleted
    }

    public var resolvedRemovedIDs: Set<String> {
        Set(deletedIDs).union(alreadyMissingIDs)
    }
}

public struct DeleteQueueSummary: Sendable, Equatable {
    public let items: [MediaAssetItem]
    public let totalLocalBytes: Int64

    public var count: Int { items.count }
    public var isEmpty: Bool { items.isEmpty }

    public init(items: [MediaAssetItem], totalLocalBytes: Int64) {
        self.items = items
        self.totalLocalBytes = totalLocalBytes
    }
}
