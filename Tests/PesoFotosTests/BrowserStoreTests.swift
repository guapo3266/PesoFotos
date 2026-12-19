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
