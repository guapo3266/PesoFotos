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
    /// The current/last scan started from an empty cache ("Desde cero"): its time is a true benchmark.
    private(set) var isColdStartScan = false

    var selectedFilter: MediaCategoryFilter = .all
    var sortOption: SortOption = .largestFirst
    var viewMode: ViewMode = .list
    var scanScope: ScanScope = .allMedia
    var isSelecting = false
    var selectedIDs: Set<String> = []

    private let scanner: MediaScannerActor
    private let library: any PhotoLibraryProviding
    private let preferences: UserDefaults?
    private var scanTask: Task<Void, Never>?
    private var changeObserverTask: Task<Void, Never>?
    private var shouldResumeScanOnForeground = false

    private enum PreferenceKey {
        static let scanScope = "browser.scanScope"
        static let sortOption = "browser.sortOption"
        static let viewMode = "browser.viewMode"
    }

    var totalLocalBytes: Int64 {
        filterStats[.all]?.totalLocalBytes ?? 0
    }

    var totalLocalCount: Int {
        filterStats[.all]?.count ?? 0
    }

    var isScanning: Bool {
        progress.phase.isRunning
    }

    /// - Parameter preferences: where scope, sort and view mode survive relaunches; `nil` keeps them in memory only.
    init(
        scanner: MediaScannerActor,
        library: any PhotoLibraryProviding,
        preferences: UserDefaults? = nil
    ) {
        self.scanner = scanner
        self.library = library
        self.preferences = preferences

        if let preferences {
            if let raw = preferences.string(forKey: PreferenceKey.scanScope), let scope = ScanScope(rawValue: raw) {
                scanScope = scope
            }
            if let raw = preferences.string(forKey: PreferenceKey.sortOption), let sort = SortOption(rawValue: raw) {
                sortOption = sort
            }
            if let raw = preferences.string(forKey: PreferenceKey.viewMode), let mode = ViewMode(rawValue: raw) {
                viewMode = mode
            }
        }
    }

    func startScan(scope: ScanScope? = nil, forceRescan: Bool = false) {
        beginScan(scope: scope, forceRescan: forceRescan, clearingCacheFirst: false)
    }

    /// Speed test: forgets every measurement (cache, change anchor and what is on screen) and scans
    /// the library from zero, so "Escaneo completado en X s" reflects a first launch.
    func clearCacheAndRescan() {
        catalogByID.removeAll()
        selectedIDs.removeAll()
        recomputeDerivedState()
        progress = ScanProgress(phase: .enumerating)
        beginScan(scope: nil, forceRescan: false, clearingCacheFirst: true)
    }

    private func beginScan(scope: ScanScope?, forceRescan: Bool, clearingCacheFirst: Bool) {
        let resolvedScope = scope ?? scanScope
        scanScope = resolvedScope
        persistPreferences()
        needsRefreshNotice = false
        shouldResumeScanOnForeground = false
        isColdStartScan = clearingCacheFirst

        scanTask?.cancel()
        let scanner = self.scanner
        let task = Task { [weak self] in
            if clearingCacheFirst {
                await scanner.clearCache()
                if Task.isCancelled { return }
            }
            let stream = await scanner.scan(scope: resolvedScope, forceRescan: forceRescan)
            for await update in stream {
                guard let self else { break }
                self.applyScanUpdate(update)
            }
        }
        scanTask = task
    }

    /// iOS suspends PhotoKit work in the background: stop now and pick up where we left off on return.
    func suspendScanForBackground() {
        guard isScanning else { return }
        cancelScan()
        shouldResumeScanOnForeground = true
    }

    /// Resumes an interrupted scan. Already-measured assets come straight from the cache.
    func resumeScanIfSuspended() {
        guard shouldResumeScanOnForeground else { return }
        shouldResumeScanOnForeground = false
        startScan(forceRescan: false)
    }

    func cancelScan() {
        // Cancelling the consumer terminates the AsyncStream, whose onTermination cancels the scan.
        // (A detached `scanner.cancel()` here could land after a scan started right away by
        // `resumeScanIfSuspended()` and kill it.)
        scanTask?.cancel()
        scanTask = nil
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
        persistPreferences()
        recomputeDisplayedItems()
    }

    func setViewMode(_ mode: ViewMode) {
        viewMode = mode
        persistPreferences()
    }

    func setScanScope(_ scope: ScanScope, restartScan: Bool = true) {
        guard scanScope != scope else { return }
        scanScope = scope
        persistPreferences()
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

    /// Replaces the whole selection (drag-to-select, size threshold). Unknown IDs are dropped.
    func setSelection(_ ids: Set<String>) {
        let valid = ids.filter { catalogByID[$0] != nil }
        guard valid != selectedIDs else { return }
        selectedIDs = valid
    }

    /// Displayed items (current filter) strictly heavier than `minimumBytes`.
    func displayedItemsHeavier(than minimumBytes: Int64) -> [MediaAssetItem] {
        MediaQueryEngine.items(displayedItems, heavierThan: minimumBytes)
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

    private func persistPreferences() {
        guard let preferences else { return }
        preferences.set(scanScope.rawValue, forKey: PreferenceKey.scanScope)
        preferences.set(sortOption.rawValue, forKey: PreferenceKey.sortOption)
        preferences.set(viewMode.rawValue, forKey: PreferenceKey.viewMode)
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

        recomputeDisplayedItems(from: allItems)
    }

    private func recomputeDisplayedItems(from allItems: [MediaAssetItem]? = nil) {
        let filtered = MediaQueryEngine.filterAndSort(
            items: allItems ?? Array(catalogByID.values),
            filter: selectedFilter,
            sort: sortOption
        )
        displayedItems = filtered
        maxDisplayedBytes = filtered.reduce(Int64(0)) { partial, item in
            max(partial, max(Int64(0), item.localBytes))
        }
    }
}
