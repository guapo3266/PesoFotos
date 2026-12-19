import Foundation

public enum MediaQueryEngine {
    /// Single-pass stats calculation across all category filters.
    /// `.all` is counted directly per visible local asset and never summed from overlapping chips.
    /// Excludes `.cloudOnly` and `.unverifiable` items defensively.
    public static func computeFilterStats(for items: [MediaAssetItem]) -> [MediaCategoryFilter: FilterStats] {
        var counts: [MediaCategoryFilter: Int] = [:]
        var bytes: [MediaCategoryFilter: Int64] = [:]
        counts.reserveCapacity(MediaCategoryFilter.allCases.count)
        bytes.reserveCapacity(MediaCategoryFilter.allCases.count)

        for filter in MediaCategoryFilter.allCases {
            counts[filter] = 0
            bytes[filter] = 0
        }

        for item in items where item.availability.isVisibleLocally {
            let itemBytes = max(Int64(0), item.localBytes)
            counts[.all, default: 0] += 1
            bytes[.all, default: 0] += itemBytes

            for category in item.categories where category != .all {
                counts[category, default: 0] += 1
                bytes[category, default: 0] += itemBytes
            }
        }

        var stats: [MediaCategoryFilter: FilterStats] = [:]
        stats.reserveCapacity(MediaCategoryFilter.allCases.count)
        for filter in MediaCategoryFilter.allCases {
            stats[filter] = FilterStats(
                count: counts[filter, default: 0],
                totalLocalBytes: bytes[filter, default: 0]
            )
        }
        return stats
    }

    public static func filterAndSort(
        items: [MediaAssetItem],
        filter: MediaCategoryFilter,
        sort: SortOption
    ) -> [MediaAssetItem] {
        let filtered = items.filter { item in
            guard item.availability.isVisibleLocally else { return false }
            return filter == .all || item.categories.contains(filter)
        }
        return self.sort(filtered, by: sort)
    }

    /// Locally visible items strictly heavier than `minimumBytes`, in their original order.
    public static func items(_ items: [MediaAssetItem], heavierThan minimumBytes: Int64) -> [MediaAssetItem] {
        items.filter { item in
            item.availability.isVisibleLocally && item.localBytes > minimumBytes
        }
    }

    public static func sort(_ items: [MediaAssetItem], by option: SortOption) -> [MediaAssetItem] {
        items.sorted { lhs, rhs in
            compare(lhs, rhs, by: option)
        }
    }

    private static func compare(_ lhs: MediaAssetItem, _ rhs: MediaAssetItem, by option: SortOption) -> Bool {
        switch option {
        case .largestFirst:
            if lhs.localBytes != rhs.localBytes {
                return lhs.localBytes > rhs.localBytes
            }
            let dateOrder = compareDates(lhs.creationDate, rhs.creationDate, newestFirst: true)
            if dateOrder != .orderedSame {
                return dateOrder == .orderedAscending
            }
            return lhs.id < rhs.id

        case .smallestFirst:
            if lhs.localBytes != rhs.localBytes {
                return lhs.localBytes < rhs.localBytes
            }
            let dateOrder = compareDates(lhs.creationDate, rhs.creationDate, newestFirst: true)
            if dateOrder != .orderedSame {
                return dateOrder == .orderedAscending
            }
            return lhs.id < rhs.id

        case .newestFirst:
            let dateOrder = compareDates(lhs.creationDate, rhs.creationDate, newestFirst: true)
            if dateOrder != .orderedSame {
                return dateOrder == .orderedAscending
            }
            return lhs.id < rhs.id

        case .oldestFirst:
            let dateOrder = compareDates(lhs.creationDate, rhs.creationDate, newestFirst: false)
            if dateOrder != .orderedSame {
                return dateOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    /// Strict weak ordering placing non-nil dates ahead of nil dates.
    private static func compareDates(_ lhs: Date?, _ rhs: Date?, newestFirst: Bool) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil):
            return .orderedSame
        case (.some, nil):
            return .orderedAscending
        case (nil, .some):
            return .orderedDescending
        case let (.some(left), .some(right)):
            if left == right {
                return .orderedSame
            }
            if newestFirst {
                return left > right ? .orderedAscending : .orderedDescending
            } else {
                return left < right ? .orderedAscending : .orderedDescending
            }
        }
    }
}

public enum DeleteQueueCalculator {
    public static func summary(
        queuedIDs: Set<String>,
        catalog: [String: MediaAssetItem]
    ) -> DeleteQueueSummary {
        guard !queuedIDs.isEmpty else {
            return DeleteQueueSummary(items: [], totalLocalBytes: 0)
        }
        let resolved = queuedIDs.compactMap { catalog[$0] }
        let sorted = MediaQueryEngine.sort(resolved, by: .largestFirst)
        let totalBytes = sorted.reduce(Int64(0)) { partial, item in
            partial + max(Int64(0), item.localBytes)
        }
        return DeleteQueueSummary(items: sorted, totalLocalBytes: totalBytes)
    }

    public static func summary(
        queuedIDs: Set<String>,
        items: [MediaAssetItem]
    ) -> DeleteQueueSummary {
        guard !queuedIDs.isEmpty else {
            return DeleteQueueSummary(items: [], totalLocalBytes: 0)
        }
        var catalog: [String: MediaAssetItem] = [:]
        catalog.reserveCapacity(min(queuedIDs.count, items.count))
        for item in items where queuedIDs.contains(item.id) {
            catalog[item.id] = item
        }
        return summary(queuedIDs: queuedIDs, catalog: catalog)
    }

    public static func reconcile(
        queuedIDs: Set<String>,
        removing removedIDs: Set<String>
    ) -> Set<String> {
        queuedIDs.subtracting(removedIDs)
    }

    public static func reconcile(
        queuedIDs: Set<String>,
        validIDs: Set<String>
    ) -> Set<String> {
        queuedIDs.intersection(validIDs)
    }

    /// Keeps the queue intact on cancellation or failure; removes `deletedIDs ∪ alreadyMissingIDs` on success.
    public static func applyDeleteResult(
        queuedIDs: Set<String>,
        result: BatchDeleteResult
    ) -> Set<String> {
        guard result.failure == nil else {
            return queuedIDs
        }
        return queuedIDs.subtracting(result.resolvedRemovedIDs)
    }
}
