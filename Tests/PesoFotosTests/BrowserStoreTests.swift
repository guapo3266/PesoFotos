import Foundation
@testable import PesoFotos
import PesoFotosCore
import Testing

@Suite("BrowserStore")
struct BrowserStoreTests {
    @Test("Ingests scan batches and computes non-double-counted overlapping filter stats")
    @MainActor
    func batchIngestionAndFilters() {
        let library = StubPhotoLibrary()
        let scanner = makeScanner(library: library)
        let store = BrowserStore(scanner: scanner, library: library)

        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_700_100_000)
        let cachedDate = Date(timeIntervalSince1970: 1_699_900_000)

        let proResVideo = MediaAssetItem(
            id: "vid-prores",
            mediaKind: .video,
            categories: [.all, .videos, .rawOrProRes],
            localBytes: 5_000_000_000,
            availability: .local,
            sizeMethod: .avURLAssetTotalAllocated,
            isFromCache: false,
            measuredAt: newerDate,
            creationDate: newerDate,
            isProRes: true
        )
        let rawPhoto = MediaAssetItem(
            id: "img-raw",
            mediaKind: .photo,
            categories: [.all, .photos, .rawOrProRes],
            localBytes: 80_000_000,
            availability: .partialLocal,
            sizeMethod: .resourceStreamByteCount,
            isFromCache: true,
            measuredAt: cachedDate,
            creationDate: olderDate,
            isRAW: true
        )
        let cloudOnly = MediaAssetItem(
            id: "img-cloud",
            mediaKind: .photo,
            categories: [.all, .photos],
            localBytes: 999_000_000,
            availability: .cloudOnly,
            sizeMethod: .resourceStreamByteCount,
            measuredAt: newerDate
        )

        store.applyScanUpdate(
            ScanUpdate(
                progress: ScanProgress(
                    phase: .scanningPhotos,
                    scannedCount: 3,
                    totalCount: 3,
                    localAssetCount: 1,
                    partialAssetCount: 1,
                    skippedCloudCount: 1,
                    accumulatedLocalBytes: 5_080_000_000
                ),
                addedOrUpdatedItems: [proResVideo, rawPhoto, cloudOnly]
            )
        )

        #expect(store.totalLocalCount == 2)
        #expect(store.totalLocalBytes == 5_080_000_000)
        #expect(store.maxDisplayedBytes == 5_000_000_000)
        #expect(store.hasCachedItems == true)
        #expect(store.oldestCachedMeasurementDate == cachedDate)
        #expect(store.filterStats[.rawOrProRes]?.count == 2)
        #expect(store.filterStats[.videos]?.count == 1)
        #expect(store.filterStats[.photos]?.count == 1)
        #expect(store.displayedItems.map(\.id) == ["vid-prores", "img-raw"])

        store.setSort(.smallestFirst)
        #expect(store.displayedItems.map(\.id) == ["img-raw", "vid-prores"])

        store.setFilter(.rawOrProRes)
        #expect(store.displayedItems.map(\.id) == ["img-raw", "vid-prores"])

        store.setFilter(.videos)
        #expect(store.displayedItems.map(\.id) == ["vid-prores"])
    }

    @Test("Toggling videosOnly restarts scan scope and skips photos")
    @MainActor
    func videosOnlyScopeSwitch() async throws {
        let videoDescriptor = RawAssetDescriptor(id: "v1", mediaKind: .video, duration: 15)
        let photoDescriptor = RawAssetDescriptor(id: "p1", mediaKind: .photo)
        let library = StubPhotoLibrary(descriptors: [videoDescriptor, photoDescriptor])
        let measurer = StubMeasurer(bytesByID: ["v1": 2_000_000, "p1": 1_000_000])
        let scanner = MediaScannerActor(
            library: library,
            measurer: measurer,
            cache: InMemoryScanCacheActor(),
            batchItemThreshold: 1,
            batchInterval: .milliseconds(10)
        )
        let store = BrowserStore(scanner: scanner, library: library)

        store.setScanScope(.videosOnly, restartScan: true)
        try await waitUntil { store.progress.phase == .completed }

        #expect(store.scanScope == .videosOnly)
        #expect(store.catalogByID.keys.contains("v1"))
        #expect(!store.catalogByID.keys.contains("p1"))
    }

    @Test("Switching from allMedia to videosOnly removes stale photos and updates stats")
    @MainActor
    func switchingAllMediaToVideosOnlyPrunesPhotos() {
        let library = StubPhotoLibrary()
        let scanner = makeScanner(library: library)
        let store = BrowserStore(scanner: scanner, library: library)

        let video = makeLocalItem(id: "vid-1", bytes: 5_000_000)
        let photo = MediaAssetItem(
            id: "img-1",
            mediaKind: .photo,
            categories: [.all, .photos],
            localBytes: 2_000_000,
            availability: .local,
            sizeMethod: .resourceStreamByteCount,
            measuredAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        store.applyScanUpdate(
            ScanUpdate(
                progress: ScanProgress(phase: .completed),
                addedOrUpdatedItems: [video, photo]
            )
        )
        store.setSelecting(true)
        store.toggleSelection(for: "vid-1")
        store.toggleSelection(for: "img-1")

        store.setScanScope(.videosOnly, restartScan: false)

        #expect(store.scanScope == .videosOnly)
        #expect(store.catalogByID.keys.contains("vid-1"))
        #expect(!store.catalogByID.keys.contains("img-1"))
        #expect(store.selectedIDs == ["vid-1"])
        #expect(store.totalLocalCount == 1)
        #expect(store.totalLocalBytes == 5_000_000)
        #expect(store.filterStats[.photos]?.count == 0)
        #expect(store.displayedItems.map(\.id) == ["vid-1"])
    }

    @Test("setSelection drops IDs that are not in the catalog")
    @MainActor
    func setSelectionFiltersUnknownIDs() {
        let library = StubPhotoLibrary()
        let store = BrowserStore(scanner: makeScanner(library: library), library: library)
        store.applyScanUpdate(
            ScanUpdate(
                progress: ScanProgress(phase: .completed),
                addedOrUpdatedItems: [makeLocalItem(id: "a", bytes: 10), makeLocalItem(id: "b", bytes: 20)]
            )
        )

        store.setSelection(["a", "b", "ghost"])

        #expect(store.selectedIDs == ["a", "b"])
    }

    @Test("Heavier-than query follows the current filter and is strict")
    @MainActor
    func heavierThanUsesDisplayedItems() {
        let library = StubPhotoLibrary()
        let store = BrowserStore(scanner: makeScanner(library: library), library: library)
        let photo = MediaAssetItem(
            id: "photo-big",
            mediaKind: .photo,
            categories: [.all, .photos],
            localBytes: 900,
            availability: .local,
            sizeMethod: .resourceMetadataFileSize,
            measuredAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        store.applyScanUpdate(
            ScanUpdate(
                progress: ScanProgress(phase: .completed),
                addedOrUpdatedItems: [
                    makeLocalItem(id: "v-500", bytes: 500),
                    makeLocalItem(id: "v-100", bytes: 100),
                    photo,
                ]
            )
        )

        #expect(Set(store.displayedItemsHeavier(than: 100).map(\.id)) == ["v-500", "photo-big"])

        store.setFilter(.videos)
        #expect(store.displayedItemsHeavier(than: 100).map(\.id) == ["v-500"])
    }

    @Test("Scope, sort and view mode survive a relaunch")
    @MainActor
    func preferencesPersistAcrossInstances() throws {
        let suiteName = "pesofotos.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let library = StubPhotoLibrary()
        let first = BrowserStore(scanner: makeScanner(library: library), library: library, preferences: defaults)
        first.setSort(.newestFirst)
        first.setViewMode(.grid)
        first.setScanScope(.videosOnly, restartScan: false)

        let relaunched = BrowserStore(scanner: makeScanner(library: library), library: library, preferences: defaults)
        #expect(relaunched.sortOption == .newestFirst)
        #expect(relaunched.viewMode == .grid)
        #expect(relaunched.scanScope == .videosOnly)
    }

    @Test("A scan interrupted by going to the background resumes on return")
    @MainActor
    func resumesScanAfterBackground() async throws {
        let library = StubPhotoLibrary(descriptors: [RawAssetDescriptor(id: "v1", mediaKind: .video)])
        let scanner = MediaScannerActor(
            library: library,
            measurer: StubMeasurer(bytesByID: ["v1": 1_000]),
            cache: InMemoryScanCacheActor(),
            batchItemThreshold: 1,
            batchInterval: .milliseconds(10)
        )
        let store = BrowserStore(scanner: scanner, library: library)

        store.applyScanUpdate(ScanUpdate(progress: ScanProgress(phase: .scanningVideos)))
        store.suspendScanForBackground()
        #expect(store.progress.phase == .cancelled)

        store.resumeScanIfSuspended()
        try await waitUntil { store.progress.phase == .completed }
        #expect(store.catalogByID["v1"]?.localBytes == 1_000)

        // Nothing pending: a second foreground does not start another scan.
        store.resumeScanIfSuspended()
        #expect(store.progress.phase == .completed)
    }

    @Test("Desde cero clears the cache and measures the library again")
    @MainActor
    func clearCacheAndRescanMeasuresFromScratch() async throws {
        let library = StubPhotoLibrary(descriptors: [RawAssetDescriptor(id: "v1", mediaKind: .video)])
        let staleItem = makeLocalItem(id: "v1", bytes: 999)
        let descriptor = RawAssetDescriptor(id: "v1", mediaKind: .video)
        let cache = InMemoryScanCacheActor(initialRecords: [
            "v1": CachedAssetRecord(
                id: "v1",
                modificationDate: descriptor.modificationDate,
                resourceSignature: descriptor.resourceSignature,
                measuredAt: staleItem.measuredAt,
                item: staleItem,
                availability: .local
            ),
        ])
        let scanner = MediaScannerActor(
            library: library,
            measurer: StubMeasurer(bytesByID: ["v1": 2_000]),
            cache: cache,
            batchItemThreshold: 1,
            batchInterval: .milliseconds(10)
        )
        let store = BrowserStore(scanner: scanner, library: library)

        store.startScan()
        try await waitUntil { store.progress.phase == .completed }
        #expect(store.catalogByID["v1"]?.localBytes == 999) // cache hit: not re-measured
        #expect(!store.isColdStartScan)

        store.clearCacheAndRescan()
        #expect(store.catalogByID.isEmpty)
        #expect(store.isColdStartScan)
        try await waitUntil { store.progress.phase == .completed }
        #expect(store.catalogByID["v1"]?.localBytes == 2_000)
        #expect(store.catalogByID["v1"]?.isFromCache == false)
    }

    @Test("Drag selection selects the index range and deselects when starting on a selected item")
    @MainActor
    func dragSelectionSessionRanges() throws {
        let items = (0..<6).map { makeLocalItem(id: "i\($0)", bytes: Int64(100 - $0)) }
        let session = DragSelectionSession()
        for (index, item) in items.enumerated() {
            // Two columns of 100×100 cells.
            let frame = CGRect(x: CGFloat(index % 2) * 100, y: CGFloat(index / 2) * 100, width: 100, height: 100)
            session.frames.set(frame, for: item.id)
        }

        let began = try #require(session.begin(at: CGPoint(x: 50, y: 50), items: items, currentSelection: []))
        #expect(began == ["i0"])
        let extended = try #require(session.move(to: CGPoint(x: 150, y: 150)))
        #expect(extended == ["i0", "i1", "i2", "i3"])
        #expect(session.move(to: CGPoint(x: 160, y: 160)) == nil) // same cell: no update
        let shrunk = try #require(session.move(to: CGPoint(x: 150, y: 50)))
        #expect(shrunk == ["i0", "i1"])
        session.end()

        let deselected = try #require(
            session.begin(at: CGPoint(x: 150, y: 50), items: items, currentSelection: ["i0", "i1", "i5"])
        )
        #expect(deselected == ["i0", "i5"])
        let deselectedRange = try #require(session.move(to: CGPoint(x: 50, y: 150)))
        #expect(deselectedRange == ["i0", "i5"])
    }

    @Test("Drag selection prefers the newest frame when stale ones overlap")
    @MainActor
    func dragSelectionPrefersFreshFrames() throws {
        let items = [makeLocalItem(id: "old", bytes: 1), makeLocalItem(id: "new", bytes: 2)]
        let session = DragSelectionSession()
        let sameSpot = CGRect(x: 0, y: 0, width: 100, height: 100)
        session.frames.set(sameSpot, for: "old")
        session.frames.set(sameSpot, for: "new")

        let selection = try #require(session.begin(at: CGPoint(x: 10, y: 10), items: items, currentSelection: []))
        #expect(selection == ["new"])
    }

    @Test("External PhotoLibraryChangeEvent purges removed IDs and flags refresh on insert/change")
    @MainActor
    func externalChangeReconciliation() {
        let library = StubPhotoLibrary()
        let scanner = makeScanner(library: library)
        let store = BrowserStore(scanner: scanner, library: library)
        let queueStore = DeleteQueueStore(library: library)

        let itemA = makeLocalItem(id: "a", bytes: 100)
        let itemB = makeLocalItem(id: "b", bytes: 200)
        store.applyScanUpdate(
            ScanUpdate(progress: ScanProgress(phase: .completed), addedOrUpdatedItems: [itemA, itemB])
        )
        store.setSelecting(true)
        store.toggleSelection(for: "a")
        store.toggleSelection(for: "b")
        queueStore.enqueue(contentsOf: ["a", "b"])

        store.handleLibraryChange(
            PhotoLibraryChangeEvent(
                removedIDs: ["a"],
                insertedIDs: ["c"]
            ),
            onRemoved: { removed in
                queueStore.reconcileRemoving(removed)
            }
        )

        #expect(store.catalogByID.keys.contains("a") == false)
        #expect(store.selectedIDs == ["b"])
        #expect(queueStore.queuedIDs == ["b"])
        #expect(store.needsRefreshNotice == true)
    }
}

private func makeScanner(library: StubPhotoLibrary) -> MediaScannerActor {
    MediaScannerActor(
        library: library,
        measurer: StubMeasurer(bytesByID: [:]),
        cache: InMemoryScanCacheActor()
    )
}

private func makeLocalItem(id: String, bytes: Int64) -> MediaAssetItem {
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

@MainActor
private func waitUntil(
    timeoutIterations: Int = 200,
    condition: () -> Bool
) async throws {
    for _ in 0..<timeoutIterations {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Timed out waiting for async scan completion.")
}

private struct StubPhotoLibrary: PhotoLibraryProviding {
    private let descriptors: [RawAssetDescriptor]

    init(descriptors: [RawAssetDescriptor] = []) {
        self.descriptors = descriptors
    }

    func authorizationStatus() -> PhotoAuthorizationState { .authorized }
    func requestAuthorization() async -> PhotoAuthorizationState { .authorized }
    func fetchAssetDescriptors() async throws -> [RawAssetDescriptor] { descriptors }
    func deleteAssets(localIdentifiers: [String]) async -> BatchDeleteResult {
        BatchDeleteResult(deletedIDs: localIdentifiers)
    }
    func libraryChanges() -> AsyncStream<PhotoLibraryChangeEvent> {
        AsyncStream { continuation in continuation.finish() }
    }
}

private struct StubMeasurer: AssetSizeMeasuring {
    let bytesByID: [String: Int64]

    func measure(descriptor: RawAssetDescriptor) async -> AssetMeasurementResult {
        guard let bytes = bytesByID[descriptor.id] else {
            return AssetMeasurementResult(
                availability: .cloudOnly,
                totalLocalBytes: 0,
                primaryMethod: .resourceStreamByteCount
            )
        }
        return AssetMeasurementResult(
            availability: .local,
            totalLocalBytes: bytes,
            primaryMethod: descriptor.mediaKind == .video ? .avURLAssetTotalAllocated : .resourceStreamByteCount
        )
    }
}
