import Foundation
import Observation
import PesoFotosCore

@MainActor
@Observable
final class BrowserStore {
    private(set) var catalogByID: [String: MediaAssetItem] = [:]
    private(set) var displayedItems: [MediaAssetItem] = []
    private(set) var filterStats: [MediaCategoryFilter: FilterStats] = MediaQueryEngine.computeFilterStats(for: [])
    private(set) var maxDisplayedBytes: Int64 = 0
    private(set) var progress = ScanProgress()
    private(set) var hasCachedItems = false
    private(set) var oldestCachedMeasurementDate: Date?
    private(set) var needsRefreshNotice = false

    var selectedFilter: MediaCategoryFilter = .all
    var sortOption: SortOption = .largestFirst
    var viewMode: ViewMode = .list
    var scanScope: ScanScope = .allMedia
    var isSelecting = false
    var selectedIDs: Set<String> = []

    private let scanner: MediaScannerActor
    private let library: any PhotoLibraryProviding
    private var scanTask: Task<Void, Never>?
    private var changeObserverTask: Task<Void, Never>?

    var totalLocalBytes: Int64 {
        filterStats[.all]?.totalLocalBytes ?? 0
    }

    var totalLocalCount: Int {
        filterStats[.all]?.count ?? 0
    }

    var isScanning: Bool {
        progress.phase.isRunning
    }

    init(
        scanner: MediaScannerActor,
        library: any PhotoLibraryProviding
    ) {
        self.scanner = scanner
        self.library = library
    }

    func startScan(scope: ScanScope? = nil, forceRescan: Bool = false) {
        let resolvedScope = scope ?? scanScope
        scanScope = resolvedScope
        needsRefreshNotice = false

        scanTask?.cancel()
        let scanner = self.scanner
        let task = Task { [weak self] in
            let stream = await scanner.scan(scope: resolvedScope, forceRescan: forceRescan)
            for await update in stream {
                guard let self else { break }
                self.applyScanUpdate(update)
            }
        }
        scanTask = task
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        let scanner = self.scanner
        Task {
            await scanner.cancel()
        }
        if progress.phase.isRunning {
            progress.phase = .cancelled
        }
    }

    func applyScanUpdate(_ update: ScanUpdate) {
        var didMutateCatalog = false

        if !update.removedIDs.isEmpty {
            for id in update.removedIDs {
                if catalogByID.removeValue(forKey: id) != nil {
                    didMutateCatalog = true
                }
            }
            selectedIDs.subtract(update.removedIDs)
        }

        if !update.addedOrUpdatedItems.isEmpty {
            for item in update.addedOrUpdatedItems {
                if item.availability.isVisibleLocally {
                    catalogByID[item.id] = item
                } else {
                    catalogByID.removeValue(forKey: item.id)
                    selectedIDs.remove(item.id)
                }
                didMutateCatalog = true
            }
        }

        progress = update.progress
        if didMutateCatalog {
            recomputeDerivedState()
        }
    }

    func setFilter(_ filter: MediaCategoryFilter) {
        guard selectedFilter != filter else { return }
        selectedFilter = filter
        recomputeDisplayedItems()
    }

    func setSort(_ sort: SortOption) {
        guard sortOption != sort else { return }
        sortOption = sort
        recomputeDisplayedItems()
    }

    func setViewMode(_ mode: ViewMode) {
        viewMode = mode
    }

    func setScanScope(_ scope: ScanScope, restartScan: Bool = true) {
        guard scanScope != scope else { return }
        scanScope = scope
        if scope == .videosOnly {
            let photoIDs = Set(catalogByID.values.compactMap { $0.mediaKind == .photo ? $0.id : nil })
            if !photoIDs.isEmpty {
                for id in photoIDs {
                    catalogByID.removeValue(forKey: id)
                }
                selectedIDs.subtract(photoIDs)
                recomputeDerivedState()
            }
        }
        if restartScan {
            startScan(scope: scope, forceRescan: false)
        }
    }

    func setSelecting(_ selecting: Bool) {
        isSelecting = selecting
        if !selecting {
            selectedIDs.removeAll()
        }
    }

    func toggleSelection(for id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else if catalogByID[id] != nil {
            selectedIDs.insert(id)
        }
    }

    func selectAllDisplayed() {
        selectedIDs.formUnion(displayedItems.map(\.id))
    }

    func clearSelection() {
        selectedIDs.removeAll()
    }

    func removeItems(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var removedAny = false
        for id in ids {
            if catalogByID.removeValue(forKey: id) != nil {
                removedAny = true
            }
        }
        selectedIDs.subtract(ids)
        if removedAny {
            recomputeDerivedState()
        }
    }

    func startObservingLibraryChanges(onRemoved: @escaping @MainActor (Set<String>) -> Void) {
        changeObserverTask?.cancel()
        let stream = library.libraryChanges()
        changeObserverTask = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { break }
                self.handleLibraryChange(event, onRemoved: onRemoved)
            }
        }
    }

    func stopObservingLibraryChanges() {
        changeObserverTask?.cancel()
        changeObserverTask = nil
    }

    func handleLibraryChange(
        _ event: PhotoLibraryChangeEvent,
        onRemoved: @MainActor (Set<String>) -> Void
    ) {
        if !event.removedIDs.isEmpty {
            removeItems(ids: event.removedIDs)
            onRemoved(event.removedIDs)
        }
        if event.requiresFullRescan || !event.insertedIDs.isEmpty || !event.changedIDs.isEmpty {
            needsRefreshNotice = true
        }
    }

    func dismissRefreshNotice() {
        needsRefreshNotice = false
    }

    private func recomputeDerivedState() {
        let allItems = Array(catalogByID.values)
        filterStats = MediaQueryEngine.computeFilterStats(for: allItems)

        var anyCached = false
        var oldestCached: Date?
        for item in allItems where item.isFromCache {
            anyCached = true
            if let existing = oldestCached {
                if item.measuredAt < existing {
                    oldestCached = item.measuredAt
                }
            } else {
                oldestCached = item.measuredAt
            }
        }
        hasCachedItems = anyCached
        oldestCachedMeasurementDate = oldestCached

        recomputeDisplayedItems()
    }

    private func recomputeDisplayedItems() {
        let filtered = MediaQueryEngine.filterAndSort(
            items: Array(catalogByID.values),
            filter: selectedFilter,
            sort: sortOption
        )
        displayedItems = filtered
        maxDisplayedBytes = filtered.reduce(Int64(0)) { partial, item in
            max(partial, max(Int64(0), item.localBytes))
        }
    }
}
