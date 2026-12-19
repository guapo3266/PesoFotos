import Foundation
import PesoFotosCore
import Testing

private struct MockLibraryError: Error, Sendable {}

private actor MockPhotoLibrary: PhotoLibraryProviding {
    private let descriptors: [RawAssetDescriptor]
    private let fetchError: MockLibraryError?
    private let status: PhotoAuthorizationState

    init(
        descriptors: [RawAssetDescriptor] = [],
        fetchError: MockLibraryError? = nil,
        status: PhotoAuthorizationState = .authorized
    ) {
        self.descriptors = descriptors
        self.fetchError = fetchError
        self.status = status
    }

    nonisolated func authorizationStatus() -> PhotoAuthorizationState {
        status
    }

    func requestAuthorization() async -> PhotoAuthorizationState {
        status
    }

    func fetchAssetDescriptors() async throws -> [RawAssetDescriptor] {
        if let fetchError {
            throw fetchError
        }
        return descriptors
    }

    func deleteAssets(localIdentifiers: [String]) async -> BatchDeleteResult {
        BatchDeleteResult(deletedIDs: localIdentifiers)
    }

    nonisolated func libraryChanges() -> AsyncStream<PhotoLibraryChangeEvent> {
        AsyncStream { $0.finish() }
    }
}

/// Library with a persistent change history: counts full enumerations so tests can prove they were skipped.
private actor IncrementalMockLibrary: PhotoLibraryProviding {
    private let descriptors: [RawAssetDescriptor]
    private let token: Data
    private let changesByToken: [Data: LibraryChangeSet]
    private var enumerationCount = 0

    init(
        descriptors: [RawAssetDescriptor] = [],
        token: Data,
        changesByToken: [Data: LibraryChangeSet] = [:]
    ) {
        self.descriptors = descriptors
        self.token = token
        self.changesByToken = changesByToken
    }

    nonisolated func authorizationStatus() -> PhotoAuthorizationState {
        .authorized
    }

    func requestAuthorization() async -> PhotoAuthorizationState {
        .authorized
    }

    func fetchAssetDescriptors() async throws -> [RawAssetDescriptor] {
        enumerationCount += 1
        return descriptors
    }

    func deleteAssets(localIdentifiers: [String]) async -> BatchDeleteResult {
        BatchDeleteResult(deletedIDs: localIdentifiers)
    }

    nonisolated func libraryChanges() -> AsyncStream<PhotoLibraryChangeEvent> {
        AsyncStream { $0.finish() }
    }

    func currentChangeToken() async -> Data? {
        token
    }

    func fetchChanges(since token: Data) async -> LibraryChangeSet? {
        changesByToken[token]
    }

    func snapshotEnumerationCount() -> Int {
        enumerationCount
    }
}

private actor MockSizeMeasurer: AssetSizeMeasuring {
    private let resultsByID: [String: AssetMeasurementResult]
    private let delay: Duration?
    private var activeCount = 0
    private var maxObservedConcurrency = 0
    private var measuredIDs: [String] = []
    private var completedCount = 0
    private var firstCompletionWaiter: CheckedContinuation<Void, Never>?

    init(
        resultsByID: [String: AssetMeasurementResult],
        delay: Duration? = nil
    ) {
        self.resultsByID = resultsByID
        self.delay = delay
    }

    func measure(descriptor: RawAssetDescriptor) async -> AssetMeasurementResult {
        activeCount += 1
        maxObservedConcurrency = max(maxObservedConcurrency, activeCount)
        measuredIDs.append(descriptor.id)
        defer { activeCount -= 1 }

        if let delay {
            do {
                try await Task.sleep(for: delay)
            } catch {
                return AssetMeasurementResult(
                    availability: .unverifiable,
                    totalLocalBytes: 0,
                    primaryMethod: descriptor.mediaKind == .video ? .avURLAssetTotalAllocated : .resourceStreamByteCount
                )
            }
        }

        let result = resultsByID[descriptor.id] ?? AssetMeasurementResult(
            availability: .local,
            totalLocalBytes: 100,
            primaryMethod: descriptor.mediaKind == .video ? .avURLAssetTotalAllocated : .resourceStreamByteCount
        )
        completedCount += 1
        if let waiter = firstCompletionWaiter {
            firstCompletionWaiter = nil
            waiter.resume()
        }
        return result
    }

    func waitUntilFirstCompletion() async {
        if completedCount > 0 { return }
        await withCheckedContinuation { continuation in
            firstCompletionWaiter = continuation
        }
    }

    func snapshotMeasuredIDs() -> [String] {
        measuredIDs
    }

    func snapshotMaxConcurrency() -> Int {
        maxObservedConcurrency
    }
}

private actor GatedSizeMeasurer: AssetSizeMeasuring {
    private let resultsByID: [String: AssetMeasurementResult]
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    init(resultsByID: [String: AssetMeasurementResult] = [:]) {
        self.resultsByID = resultsByID
    }

    func measure(descriptor: RawAssetDescriptor) async -> AssetMeasurementResult {
        if !isOpen {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        return resultsByID[descriptor.id] ?? AssetMeasurementResult(
            availability: .local,
            totalLocalBytes: 100,
            primaryMethod: descriptor.mediaKind == .video ? .avURLAssetTotalAllocated : .resourceStreamByteCount
        )
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

@Suite("MediaScannerActor")
struct ScannerActorTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_750_000_000)

    private func makeDescriptor(
        id: String,
        kind: MediaKind,
        modOffset: TimeInterval = 0,
        filename: String? = nil
    ) -> RawAssetDescriptor {
        let resource = ResourceDescriptor(
            typeRawValue: kind == .video ? 2 : 1,
            typeLabel: kind == .video ? "video" : "photo",
            filename: filename ?? "\(id).\(kind == .video ? "MOV" : "HEIC")",
            utIdentifier: kind == .video ? "com.apple.quicktime-movie" : "public.heic",
            conformsToRAW: false,
            pixelWidth: 1000,
            pixelHeight: 1000
        )
        return RawAssetDescriptor(
            id: id,
            mediaKind: kind,
            modificationDate: fixedDate.addingTimeInterval(modOffset),
            resources: [resource]
        )
    }

    @Test func scansVideosBeforePhotosAndFiltersCloudAndErrors() async throws {
        let descriptors = [
            makeDescriptor(id: "p-local", kind: .photo),
            makeDescriptor(id: "v-local", kind: .video),
            makeDescriptor(id: "p-partial", kind: .photo),
            makeDescriptor(id: "v-cloud", kind: .video),
            makeDescriptor(id: "p-err", kind: .photo),
        ]
        let results: [String: AssetMeasurementResult] = [
            "v-local": AssetMeasurementResult(
                availability: .local,
                totalLocalBytes: 1_000,
                primaryMethod: .avURLAssetTotalAllocated,
                videoCodecFourCC: "apch",
                isProRes: true
            ),
            "v-cloud": AssetMeasurementResult(
                availability: .cloudOnly,
                totalLocalBytes: 9_999,
                primaryMethod: .avURLAssetTotalAllocated
            ),
            "p-local": AssetMeasurementResult(
                availability: .local,
                totalLocalBytes: 200,
                primaryMethod: .resourceStreamByteCount
            ),
            "p-partial": AssetMeasurementResult(
                availability: .partialLocal,
                totalLocalBytes: 150,
                primaryMethod: .resourceStreamByteCount
            ),
            "p-err": AssetMeasurementResult(
                availability: .unverifiable,
                totalLocalBytes: 500,
                primaryMethod: .resourceStreamByteCount
            ),
        ]

        let cache = InMemoryScanCacheActor()
        let measurer = MockSizeMeasurer(resultsByID: results)
        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: descriptors),
            measurer: measurer,
            cache: cache,
            batchItemThreshold: 1,
            now: { fixedDate }
        )

        var updates: [ScanUpdate] = []
        let stream = await scanner.scan(scope: .allMedia)
        for await update in stream {
            updates.append(update)
        }

        let phaseSequence = updates.map(\.progress.phase)
        let firstVideoIndex = try #require(phaseSequence.firstIndex(of: .scanningVideos))
        let firstPhotoIndex = try #require(phaseSequence.firstIndex(of: .scanningPhotos))
        #expect(phaseSequence.first == .enumerating)
        #expect(firstVideoIndex < firstPhotoIndex)
        #expect(phaseSequence.last == .completed)

        let emittedItems = updates.flatMap(\.addedOrUpdatedItems)
        #expect(Set(emittedItems.map(\.id)) == ["v-local", "p-local", "p-partial"])

        let finalProgress = try #require(updates.last?.progress)
        #expect(finalProgress.totalCount == 5)
        #expect(finalProgress.scannedCount == 5)
        #expect(finalProgress.localAssetCount == 2)
        #expect(finalProgress.partialAssetCount == 1)
        #expect(finalProgress.skippedCloudCount == 1)
        #expect(finalProgress.errorCount == 1)
        #expect(finalProgress.accumulatedLocalBytes == 1_350)
        #expect(!finalProgress.isUsingCachedEstimate)

        let proResVideo = try #require(emittedItems.first(where: { $0.id == "v-local" }))
        #expect(proResVideo.categories.contains(.videos))
        #expect(proResVideo.categories.contains(.rawOrProRes))
        #expect(proResVideo.codecDisplayName == "ProRes 422 HQ")
        #expect(!proResVideo.isFromCache)

        let cached = try await cache.loadAll()
        #expect(cached["v-local"]?.availability == .local)
        #expect(cached["p-partial"]?.availability == .partialLocal)
        #expect(cached["v-cloud"]?.availability == .cloudOnly)
        #expect(cached["v-cloud"]?.item == nil)
        #expect(cached["p-err"] == nil)
    }

    @Test func warmStartsFromCacheAndPrunesStaleIDs() async throws {
        let cachedVideo = makeDescriptor(id: "v-cached", kind: .video)
        let changedPhoto = makeDescriptor(id: "p-changed", kind: .photo, modOffset: 60)
        let cachedCloudPhoto = makeDescriptor(id: "p-cloud", kind: .photo)
        let stalePhotoID = "p-stale"

        let cachedVideoItem = MediaAssetItem(
            id: cachedVideo.id,
            mediaKind: .video,
            categories: [.all, .videos],
            localBytes: 2_000,
            availability: .local,
            sizeMethod: .avURLAssetTotalAllocated,
            isFromCache: false,
            measuredAt: fixedDate.addingTimeInterval(-300)
        )
        let cachedChangedItem = MediaAssetItem(
            id: changedPhoto.id,
            mediaKind: .photo,
            categories: [.all, .photos],
            localBytes: 100,
            availability: .local,
            sizeMethod: .resourceStreamByteCount,
            isFromCache: false,
            measuredAt: fixedDate.addingTimeInterval(-300)
        )

        let cache = InMemoryScanCacheActor(initialRecords: [
            cachedVideo.id: CachedAssetRecord(
                id: cachedVideo.id,
                modificationDate: cachedVideo.modificationDate,
                resourceSignature: cachedVideo.resourceSignature,
                measuredAt: cachedVideoItem.measuredAt,
                item: cachedVideoItem,
                availability: .local
            ),
            changedPhoto.id: CachedAssetRecord(
                id: changedPhoto.id,
                modificationDate: fixedDate, // mismatch with modOffset 60
                resourceSignature: changedPhoto.resourceSignature,
                measuredAt: cachedChangedItem.measuredAt,
                item: cachedChangedItem,
                availability: .local
            ),
            cachedCloudPhoto.id: CachedAssetRecord(
                id: cachedCloudPhoto.id,
                modificationDate: cachedCloudPhoto.modificationDate,
                resourceSignature: cachedCloudPhoto.resourceSignature,
                measuredAt: fixedDate.addingTimeInterval(-300),
                item: nil,
                availability: .cloudOnly
            ),
            stalePhotoID: CachedAssetRecord(
                id: stalePhotoID,
                modificationDate: fixedDate,
                resourceSignature: "v1|",
                measuredAt: fixedDate.addingTimeInterval(-300),
                item: nil,
                availability: .cloudOnly
            ),
        ])

        let measurer = MockSizeMeasurer(resultsByID: [
            changedPhoto.id: AssetMeasurementResult(
                availability: .local,
                totalLocalBytes: 450,
                primaryMethod: .resourceStreamByteCount
            ),
        ])

        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: [cachedVideo, changedPhoto, cachedCloudPhoto]),
            measurer: measurer,
            cache: cache,
            batchItemThreshold: 1,
            now: { fixedDate }
        )

        var updates: [ScanUpdate] = []
        let stream = await scanner.scan(scope: .allMedia)
        for await update in stream {
            updates.append(update)
        }

        let measured = await measurer.snapshotMeasuredIDs()
        #expect(measured == [changedPhoto.id])

        let allRemoved = updates.reduce(into: Set<String>()) { $0.formUnion($1.removedIDs) }
        #expect(allRemoved == [stalePhotoID])

        let emittedItems = updates.flatMap(\.addedOrUpdatedItems)
        let emittedCached = try #require(emittedItems.first(where: { $0.id == cachedVideo.id }))
        #expect(emittedCached.isFromCache)

        // The stale cached preview is emitted first (instant start); the re-measured value replaces it.
        let previewChanged = try #require(emittedItems.first(where: { $0.id == changedPhoto.id }))
        #expect(previewChanged.isFromCache)
        let emittedChanged = try #require(emittedItems.last(where: { $0.id == changedPhoto.id }))
        #expect(!emittedChanged.isFromCache)
        #expect(emittedChanged.localBytes == 450)

        let finalProgress = try #require(updates.last?.progress)
        #expect(finalProgress.phase == .completed)
        #expect(finalProgress.scannedCount == 3)
        #expect(finalProgress.localAssetCount == 2)
        #expect(finalProgress.skippedCloudCount == 1)
        #expect(finalProgress.accumulatedLocalBytes == 2_450)
        #expect(finalProgress.isUsingCachedEstimate)

        let updatedCache = try await cache.loadAll()
        #expect(updatedCache[stalePhotoID] == nil)
        #expect(updatedCache[changedPhoto.id]?.item?.localBytes == 450)
    }

    @Test func emitsCachedListBeforeEnumerationAndToleratesDateRoundTripDrift() async throws {
        // Sub-second PhotoKit date whose last bit changes when stored as timeIntervalSince1970 in SQLite.
        let liveDate = Date(timeIntervalSinceReferenceDate: 781_692_800.123_456_8)
        let storedDate = Date(timeIntervalSince1970: liveDate.timeIntervalSince1970)
        #expect(storedDate != liveDate)
        let video = RawAssetDescriptor(id: "v-drift", mediaKind: .video, modificationDate: liveDate)
        let cachedItem = MediaAssetItem(
            id: video.id,
            mediaKind: .video,
            categories: [.all, .videos],
            localBytes: 9_000,
            availability: .local,
            sizeMethod: .avURLAssetTotalAllocated,
            measuredAt: fixedDate
        )
        let cache = InMemoryScanCacheActor(initialRecords: [
            video.id: CachedAssetRecord(
                id: video.id,
                modificationDate: storedDate,
                resourceSignature: video.resourceSignature,
                measuredAt: fixedDate,
                item: cachedItem,
                availability: .local
            ),
        ])
        let measurer = MockSizeMeasurer(resultsByID: [:])
        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: [video]),
            measurer: measurer,
            cache: cache,
            batchItemThreshold: 1,
            now: { fixedDate }
        )

        var updates: [ScanUpdate] = []
        let stream = await scanner.scan(scope: .allMedia)
        for await update in stream {
            updates.append(update)
        }

        let first = try #require(updates.first)
        #expect(first.progress.phase == .enumerating)
        #expect(first.addedOrUpdatedItems.map(\.id) == [video.id])
        #expect(first.addedOrUpdatedItems.first?.isFromCache == true)

        let measured = await measurer.snapshotMeasuredIDs()
        #expect(measured.isEmpty)

        let finalProgress = try #require(updates.last?.progress)
        #expect(finalProgress.phase == .completed)
        #expect(finalProgress.accumulatedLocalBytes == 9_000)
        #expect(finalProgress.isUsingCachedEstimate)
    }

    @Test func hidesCachedPreviewWhenChangedAssetIsNowCloudOnly() async throws {
        let photo = makeDescriptor(id: "p-offloaded", kind: .photo, modOffset: 120)
        let cachedItem = MediaAssetItem(
            id: photo.id,
            mediaKind: .photo,
            categories: [.all, .photos],
            localBytes: 4_000,
            availability: .local,
            sizeMethod: .resourceStreamByteCount,
            measuredAt: fixedDate
        )
        let cache = InMemoryScanCacheActor(initialRecords: [
            photo.id: CachedAssetRecord(
                id: photo.id,
                modificationDate: fixedDate,
                resourceSignature: photo.resourceSignature,
                measuredAt: fixedDate,
                item: cachedItem,
                availability: .local
            ),
        ])
        let measurer = MockSizeMeasurer(resultsByID: [
            photo.id: AssetMeasurementResult(
                availability: .cloudOnly,
                totalLocalBytes: 0,
                primaryMethod: .resourceMetadataFileSize
            ),
        ])
        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: [photo]),
            measurer: measurer,
            cache: cache,
            batchItemThreshold: 1,
            now: { fixedDate }
        )

        var updates: [ScanUpdate] = []
        let stream = await scanner.scan(scope: .allMedia)
        for await update in stream {
            updates.append(update)
        }

        #expect(updates.first?.addedOrUpdatedItems.map(\.id) == [photo.id])
        let removedIDs = updates.reduce(into: Set<String>()) { $0.formUnion($1.removedIDs) }
        #expect(removedIDs.contains(photo.id))

        let finalProgress = try #require(updates.last?.progress)
        #expect(finalProgress.skippedCloudCount == 1)
        #expect(!finalProgress.isUsingCachedEstimate)
    }

    @Test func relaunchUsesChangeHistoryInsteadOfEnumerating() async throws {
        let oldToken = Data("token-1".utf8)
        let newToken = Data("token-2".utf8)
        let keptVideo = makeDescriptor(id: "v-keep", kind: .video)
        let newPhoto = makeDescriptor(id: "p-new", kind: .photo)
        let keptItem = MediaAssetItem(
            id: keptVideo.id,
            mediaKind: .video,
            categories: [.all, .videos],
            localBytes: 5_000,
            availability: .local,
            sizeMethod: .resourceMetadataFileSize,
            measuredAt: fixedDate
        )
        let deletedItem = MediaAssetItem(
            id: "p-deleted",
            mediaKind: .photo,
            categories: [.all, .photos],
            localBytes: 100,
            availability: .local,
            sizeMethod: .resourceMetadataFileSize,
            measuredAt: fixedDate
        )
        let cache = InMemoryScanCacheActor(
            initialRecords: [
                keptVideo.id: CachedAssetRecord(
                    id: keptVideo.id,
                    modificationDate: keptVideo.modificationDate,
                    resourceSignature: keptVideo.resourceSignature,
                    measuredAt: fixedDate,
                    item: keptItem,
                    availability: .local
                ),
                deletedItem.id: CachedAssetRecord(
                    id: deletedItem.id,
                    modificationDate: fixedDate,
                    resourceSignature: "v1|",
                    measuredAt: fixedDate,
                    item: deletedItem,
                    availability: .local
                ),
            ],
            anchor: ScanAnchor(token: oldToken, scope: .allMedia)
        )
        let library = IncrementalMockLibrary(
            token: newToken,
            changesByToken: [
                oldToken: LibraryChangeSet(upserted: [newPhoto], deletedIDs: [deletedItem.id]),
            ]
        )
        let measurer = MockSizeMeasurer(resultsByID: [
            newPhoto.id: AssetMeasurementResult(
                availability: .local,
                totalLocalBytes: 300,
                primaryMethod: .resourceMetadataFileSize
            ),
        ])
        let scanner = MediaScannerActor(
            library: library,
            measurer: measurer,
            cache: cache,
            batchItemThreshold: 1,
            now: { fixedDate }
        )

        var updates: [ScanUpdate] = []
        let stream = await scanner.scan(scope: .allMedia)
        for await update in stream {
            updates.append(update)
        }

        #expect(await library.snapshotEnumerationCount() == 0)
        #expect(await measurer.snapshotMeasuredIDs() == [newPhoto.id])

        let removedIDs = updates.reduce(into: Set<String>()) { $0.formUnion($1.removedIDs) }
        #expect(removedIDs == [deletedItem.id])

        let finalProgress = try #require(updates.last?.progress)
        #expect(finalProgress.phase == .completed)
        #expect(finalProgress.totalCount == 2)
        #expect(finalProgress.scannedCount == 2)
        #expect(finalProgress.localAssetCount == 2)
        #expect(finalProgress.accumulatedLocalBytes == 5_300)

        let storedCache = try await cache.loadAll()
        #expect(storedCache[deletedItem.id] == nil)
        #expect(storedCache[newPhoto.id]?.item?.localBytes == 300)
        #expect(await cache.loadAnchor() == ScanAnchor(token: newToken, scope: .allMedia))
    }

    @Test func unavailableChangeHistoryFallsBackToFullEnumeration() async throws {
        let video = makeDescriptor(id: "v1", kind: .video)
        let cachedItem = MediaAssetItem(
            id: video.id,
            mediaKind: .video,
            categories: [.all, .videos],
            localBytes: 700,
            availability: .local,
            sizeMethod: .resourceMetadataFileSize,
            measuredAt: fixedDate
        )
        let cache = InMemoryScanCacheActor(
            initialRecords: [
                video.id: CachedAssetRecord(
                    id: video.id,
                    modificationDate: video.modificationDate,
                    resourceSignature: video.resourceSignature,
                    measuredAt: fixedDate,
                    item: cachedItem,
                    availability: .local
                ),
            ],
            anchor: ScanAnchor(token: Data("expired".utf8), scope: .allMedia)
        )
        let newToken = Data("fresh".utf8)
        let library = IncrementalMockLibrary(descriptors: [video], token: newToken)
        let measurer = MockSizeMeasurer(resultsByID: [:])
        let scanner = MediaScannerActor(library: library, measurer: measurer, cache: cache, now: { fixedDate })

        let stream = await scanner.scan(scope: .allMedia)
        for await _ in stream {}

        #expect(await library.snapshotEnumerationCount() == 1)
        #expect(await measurer.snapshotMeasuredIDs().isEmpty)
        #expect(await cache.loadAnchor() == ScanAnchor(token: newToken, scope: .allMedia))
    }

    @Test func forceRescanIgnoresChangeHistory() async throws {
        let oldToken = Data("token-1".utf8)
        let video = makeDescriptor(id: "v1", kind: .video)
        let cachedItem = MediaAssetItem(
            id: video.id,
            mediaKind: .video,
            categories: [.all, .videos],
            localBytes: 700,
            availability: .local,
            sizeMethod: .resourceMetadataFileSize,
            measuredAt: fixedDate
        )
        let cache = InMemoryScanCacheActor(
            initialRecords: [
                video.id: CachedAssetRecord(
                    id: video.id,
                    modificationDate: video.modificationDate,
                    resourceSignature: video.resourceSignature,
                    measuredAt: fixedDate,
                    item: cachedItem,
                    availability: .local
                ),
            ],
            anchor: ScanAnchor(token: oldToken, scope: .allMedia)
        )
        let library = IncrementalMockLibrary(
            descriptors: [video],
            token: Data("token-2".utf8),
            changesByToken: [oldToken: LibraryChangeSet()]
        )
        let measurer = MockSizeMeasurer(resultsByID: [:])
        let scanner = MediaScannerActor(library: library, measurer: measurer, cache: cache, now: { fixedDate })

        let stream = await scanner.scan(scope: .allMedia, forceRescan: true)
        for await _ in stream {}

        #expect(await library.snapshotEnumerationCount() == 1)
        #expect(await measurer.snapshotMeasuredIDs() == [video.id])
    }

    @Test func unverifiableAssetsClearTheAnchorSoTheyAreRetried() async throws {
        let video = makeDescriptor(id: "v-broken", kind: .video)
        let cache = InMemoryScanCacheActor(anchor: ScanAnchor(token: Data("old".utf8), scope: .allMedia))
        let library = IncrementalMockLibrary(descriptors: [video], token: Data("new".utf8))
        let measurer = MockSizeMeasurer(resultsByID: [
            video.id: AssetMeasurementResult(
                availability: .unverifiable,
                totalLocalBytes: 0,
                primaryMethod: .resourceMetadataFileSize
            ),
        ])
        let scanner = MediaScannerActor(library: library, measurer: measurer, cache: cache, now: { fixedDate })

        let stream = await scanner.scan(scope: .allMedia)
        for await _ in stream {}

        #expect(await cache.loadAnchor() == nil)
    }

    @Test func clearCacheForgetsRecordsAndAnchorSoEverythingIsMeasuredAgain() async throws {
        let video = makeDescriptor(id: "v1", kind: .video)
        let cachedItem = MediaAssetItem(
            id: video.id,
            mediaKind: .video,
            categories: [.all, .videos],
            localBytes: 700,
            availability: .local,
            sizeMethod: .resourceMetadataFileSize,
            measuredAt: fixedDate
        )
        let cache = InMemoryScanCacheActor(
            initialRecords: [
                video.id: CachedAssetRecord(
                    id: video.id,
                    modificationDate: video.modificationDate,
                    resourceSignature: video.resourceSignature,
                    measuredAt: fixedDate,
                    item: cachedItem,
                    availability: .local
                ),
            ],
            anchor: ScanAnchor(token: Data("token".utf8), scope: .allMedia)
        )
        let measurer = MockSizeMeasurer(resultsByID: [:])
        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: [video]),
            measurer: measurer,
            cache: cache,
            now: { fixedDate }
        )

        await scanner.clearCache()
        #expect(try await cache.loadAll().isEmpty)
        #expect(await cache.loadAnchor() == nil)

        var updates: [ScanUpdate] = []
        let stream = await scanner.scan(scope: .allMedia)
        for await update in stream {
            updates.append(update)
        }
        #expect(updates.first?.addedOrUpdatedItems.isEmpty == true)
        #expect(await measurer.snapshotMeasuredIDs() == [video.id])
    }

    @Test func measuresProbableHeaviestItemsFirst() async throws {
        let descriptors = [
            RawAssetDescriptor(id: "v-short", mediaKind: .video, duration: 5, pixelWidth: 1920, pixelHeight: 1080),
            RawAssetDescriptor(id: "v-long-4k", mediaKind: .video, duration: 300, pixelWidth: 3840, pixelHeight: 2160),
            RawAssetDescriptor(id: "v-medium", mediaKind: .video, duration: 60, pixelWidth: 1920, pixelHeight: 1080),
            RawAssetDescriptor(id: "p-small", mediaKind: .photo, pixelWidth: 1000, pixelHeight: 1000),
            RawAssetDescriptor(id: "p-raw", mediaKind: .photo, originalChoiceIsRAW: true, pixelWidth: 4000, pixelHeight: 3000),
        ]
        let measurer = MockSizeMeasurer(resultsByID: [:])
        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: descriptors),
            measurer: measurer,
            cache: InMemoryScanCacheActor(),
            videoConcurrency: 1,
            photoConcurrency: 1,
            now: { fixedDate }
        )

        let stream = await scanner.scan(scope: .allMedia)
        for await _ in stream {}

        #expect(await measurer.snapshotMeasuredIDs() == ["v-long-4k", "v-medium", "v-short", "p-raw", "p-small"])
    }

    @Test func forceRescanReverifiesCachedItemsAndRemovesEvicted() async throws {
        let video = makeDescriptor(id: "v-evicted", kind: .video)
        let cachedItem = MediaAssetItem(
            id: video.id,
            mediaKind: .video,
            categories: [.all, .videos],
            localBytes: 5_000,
            availability: .local,
            sizeMethod: .avURLAssetTotalAllocated,
            measuredAt: fixedDate.addingTimeInterval(-60)
        )
        let cache = InMemoryScanCacheActor(initialRecords: [
            video.id: CachedAssetRecord(
                id: video.id,
                modificationDate: video.modificationDate,
                resourceSignature: video.resourceSignature,
                measuredAt: cachedItem.measuredAt,
                item: cachedItem,
                availability: .local
            ),
        ])
        let measurer = MockSizeMeasurer(resultsByID: [
            video.id: AssetMeasurementResult(
                availability: .cloudOnly,
                totalLocalBytes: 0,
                primaryMethod: .avURLAssetTotalAllocated
            ),
        ])
        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: [video]),
            measurer: measurer,
            cache: cache,
            batchItemThreshold: 1,
            now: { fixedDate }
        )

        var updates: [ScanUpdate] = []
        let stream = await scanner.scan(scope: .allMedia, forceRescan: true)
        for await update in stream {
            updates.append(update)
        }

        let measured = await measurer.snapshotMeasuredIDs()
        #expect(measured == [video.id])

        let warmStartItem = try #require(updates.flatMap(\.addedOrUpdatedItems).first(where: { $0.id == video.id }))
        #expect(warmStartItem.isFromCache)

        let removedIDs = updates.reduce(into: Set<String>()) { $0.formUnion($1.removedIDs) }
        #expect(removedIDs.contains(video.id))

        let finalProgress = try #require(updates.last?.progress)
        #expect(finalProgress.phase == .completed)
        #expect(finalProgress.skippedCloudCount == 1)
        #expect(finalProgress.localAssetCount == 0)
        #expect(!finalProgress.isUsingCachedEstimate)

        let finalCache = try await cache.loadAll()
        #expect(finalCache[video.id]?.availability == .cloudOnly)
        #expect(finalCache[video.id]?.item == nil)
    }

    @Test func videosOnlyScopeSkipsPhotosAndPreservesCachedPhotos() async throws {
        let video = makeDescriptor(id: "v1", kind: .video)
        let photo = makeDescriptor(id: "p1", kind: .photo)
        let photoItem = MediaAssetItem(
            id: photo.id,
            mediaKind: .photo,
            categories: [.all, .photos],
            localBytes: 300,
            availability: .local,
            sizeMethod: .resourceStreamByteCount,
            measuredAt: fixedDate
        )
        let cache = InMemoryScanCacheActor(initialRecords: [
            photo.id: CachedAssetRecord(
                id: photo.id,
                modificationDate: photo.modificationDate,
                resourceSignature: photo.resourceSignature,
                measuredAt: fixedDate,
                item: photoItem,
                availability: .local
            ),
        ])
        let measurer = MockSizeMeasurer(resultsByID: [
            video.id: AssetMeasurementResult(
                availability: .local,
                totalLocalBytes: 1_200,
                primaryMethod: .avURLAssetTotalAllocated
            ),
        ])
        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: [video, photo]),
            measurer: measurer,
            cache: cache,
            batchItemThreshold: 1,
            now: { fixedDate }
        )

        var updates: [ScanUpdate] = []
        let stream = await scanner.scan(scope: .videosOnly)
        for await update in stream {
            updates.append(update)
        }

        let measured = await measurer.snapshotMeasuredIDs()
        #expect(measured == [video.id])

        let emittedIDs = Set(updates.flatMap(\.addedOrUpdatedItems).map(\.id))
        #expect(emittedIDs == [video.id])
        #expect(!updates.contains(where: { $0.progress.phase == .scanningPhotos }))

        let storedCache = try await cache.loadAll()
        #expect(storedCache[photo.id] != nil)
        #expect(storedCache[video.id] != nil)
    }

    @Test func respectsBoundedConcurrency() async throws {
        let videos = (0..<10).map { makeDescriptor(id: "v-\($0)", kind: .video) }
        let measurer = MockSizeMeasurer(resultsByID: [:], delay: .milliseconds(25))
        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: videos),
            measurer: measurer,
            cache: InMemoryScanCacheActor(),
            videoConcurrency: 4,
            photoConcurrency: 3,
            batchItemThreshold: 25
        )

        let stream = await scanner.scan(scope: .videosOnly)
        for await _ in stream {}

        let peak = await measurer.snapshotMaxConcurrency()
        #expect(peak <= 4)
        #expect(peak >= 1)
    }

    @Test func cancelsCleanlyAndFlushesPendingCache() async throws {
        let videos = (0..<20).map { makeDescriptor(id: "v-\($0)", kind: .video) }
        let cache = InMemoryScanCacheActor()
        let measurer = MockSizeMeasurer(resultsByID: [:], delay: .milliseconds(60))
        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: videos),
            measurer: measurer,
            cache: cache,
            videoConcurrency: 2,
            batchItemThreshold: 25,
            batchInterval: .seconds(10)
        )

        let stream = await scanner.scan(scope: .videosOnly)
        let cancelTask = Task {
            await measurer.waitUntilFirstCompletion()
            await scanner.cancel()
        }

        var lastPhase: ScanPhase?
        for await update in stream {
            lastPhase = update.progress.phase
        }
        await cancelTask.value

        #expect(lastPhase == .cancelled)
        let cached = try await cache.loadAll()
        #expect(cached.count >= 1)
        #expect(cached.count < videos.count)
    }

    @Test func reportsFailureWhenLibraryFetchThrows() async throws {
        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(fetchError: MockLibraryError()),
            measurer: MockSizeMeasurer(resultsByID: [:]),
            cache: InMemoryScanCacheActor()
        )

        var phases: [ScanPhase] = []
        let stream = await scanner.scan(scope: .allMedia)
        for await update in stream {
            phases.append(update.progress.phase)
        }

        #expect(phases.first == .enumerating)
        if case .failed = phases.last {
            #expect(true)
        } else {
            Issue.record("Expected final phase .failed, got \(String(describing: phases.last))")
        }
    }

    @Test func cachedAssetRecordRoundTripsThroughJSON() throws {
        let item = MediaAssetItem(
            id: "roundtrip-1",
            mediaKind: .video,
            categories: [.all, .videos, .rawOrProRes],
            localBytes: 42_000,
            availability: .partialLocal,
            sizeMethod: .avURLAssetTotalAllocated,
            isFromCache: true,
            measuredAt: fixedDate,
            resourceBreakdown: [
                ResourceSizeBreakdown(
                    typeLabel: "video",
                    filename: "CLIP.MOV",
                    utIdentifier: "com.apple.quicktime-movie",
                    localBytes: 42_000,
                    availability: .partialLocal,
                    method: .avURLAssetTotalAllocated
                ),
            ],
            filename: "CLIP.MOV",
            videoCodecFourCC: "apch",
            codecDisplayName: "ProRes 422 HQ",
            isProRes: true
        )
        let record = CachedAssetRecord(
            id: item.id,
            modificationDate: fixedDate,
            resourceSignature: "v1|2,1:8:CLIP.MOV,25:com.apple.quicktime-movie,0x0",
            measuredAt: fixedDate,
            item: item,
            availability: .partialLocal
        )

        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(CachedAssetRecord.self, from: data)
        #expect(decoded == record)
    }

    @Test func emptyCacheScanEmitsScanningVideosBeforeAnyMeasurementFinishes() async throws {
        let descriptors = [
            RawAssetDescriptor(id: "v1", mediaKind: .video, pixelWidth: 1920, pixelHeight: 1080),
            RawAssetDescriptor(id: "v2", mediaKind: .video, pixelWidth: 1920, pixelHeight: 1080),
        ]
        let measurer = GatedSizeMeasurer()
        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: descriptors),
            measurer: measurer,
            cache: InMemoryScanCacheActor(),
            batchItemThreshold: 25,
            batchInterval: .seconds(10),
            now: { fixedDate }
        )

        let stream = await scanner.scan(scope: .allMedia)
        var iterator = stream.makeAsyncIterator()

        let enumerating = try #require(await iterator.next())
        #expect(enumerating.progress.phase == .enumerating)
        #expect(enumerating.progress.totalCount == 0)

        let scanningVideos = try #require(await iterator.next())
        #expect(scanningVideos.progress.phase == .scanningVideos)
        #expect(scanningVideos.progress.totalCount == 2)
        #expect(scanningVideos.progress.scannedCount == 0)

        await measurer.open()

        let firstMeasured = try #require(await iterator.next())
        #expect(firstMeasured.progress.phase == .scanningVideos)
        #expect(firstMeasured.progress.scannedCount == 1)
        #expect(firstMeasured.addedOrUpdatedItems.count == 1)

        var lastUpdate = firstMeasured
        while let next = await iterator.next() {
            lastUpdate = next
        }
        #expect(lastUpdate.progress.phase == .completed)
        #expect(lastUpdate.progress.scannedCount == 2)
    }

    @Test func emptyCacheScanTransitionsToScanningPhotosAfterVideos() async throws {
        let descriptors = [
            RawAssetDescriptor(id: "v1", mediaKind: .video),
            RawAssetDescriptor(id: "p1", mediaKind: .photo),
        ]
        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: descriptors),
            measurer: MockSizeMeasurer(resultsByID: [:]),
            cache: InMemoryScanCacheActor(),
            batchItemThreshold: 25,
            batchInterval: .seconds(10),
            now: { fixedDate }
        )

        var updates: [ScanUpdate] = []
        let stream = await scanner.scan(scope: .allMedia)
        for await update in stream {
            updates.append(update)
        }

        let phases = updates.map(\.progress.phase)
        let firstPhotoTransition = try #require(updates.first(where: { $0.progress.phase == .scanningPhotos }))
        #expect(firstPhotoTransition.addedOrUpdatedItems.isEmpty)
        #expect(firstPhotoTransition.progress.scannedCount == 1)
        #expect(phases.first == .enumerating)
        #expect(phases.contains(.scanningVideos))
        #expect(phases.last == .completed)
    }

    @Test func emptyDescriptorResourcesResolvesRawAndFilenameFromMeasurement() async throws {
        let rawFromResources = RawAssetDescriptor(id: "p-res", mediaKind: .photo, resources: [])
        let rawFromBreakdown = RawAssetDescriptor(id: "p-brk", mediaKind: .photo, resources: [])
        let measurer = MockSizeMeasurer(resultsByID: [
            "p-res": AssetMeasurementResult(
                availability: .local,
                totalLocalBytes: 30_000,
                primaryMethod: .resourceStreamByteCount,
                resources: [
                    ResourceDescriptor(
                        typeRawValue: 4,
                        typeLabel: "alternatePhoto",
                        filename: "IMG_9001.DNG",
                        utIdentifier: "com.adobe.raw-image",
                        conformsToRAW: true
                    ),
                    ResourceDescriptor(
                        typeRawValue: 1,
                        typeLabel: "photo",
                        filename: "IMG_9001.HEIC",
                        utIdentifier: "public.heic",
                        conformsToRAW: false
                    ),
                ],
                isRAW: false
            ),
            "p-brk": AssetMeasurementResult(
                availability: .local,
                totalLocalBytes: 25_000,
                primaryMethod: .resourceStreamByteCount,
                breakdown: [
                    ResourceSizeBreakdown(
                        typeLabel: "photo",
                        filename: "FALLBACK.DNG",
                        utIdentifier: "com.adobe.raw-image",
                        localBytes: 25_000,
                        availability: .local,
                        method: .resourceStreamByteCount
                    ),
                ],
                resources: [],
                isRAW: true
            ),
        ])

        let scanner = MediaScannerActor(
            library: MockPhotoLibrary(descriptors: [rawFromResources, rawFromBreakdown]),
            measurer: measurer,
            cache: InMemoryScanCacheActor(),
            batchItemThreshold: 1,
            now: { fixedDate }
        )

        var items: [MediaAssetItem] = []
        let stream = await scanner.scan(scope: .allMedia)
        for await update in stream {
            items.append(contentsOf: update.addedOrUpdatedItems)
        }

        let resItem = try #require(items.first(where: { $0.id == "p-res" }))
        #expect(resItem.isRAW)
        #expect(resItem.categories == [.all, .photos, .rawOrProRes])
        #expect(resItem.filename == "IMG_9001.HEIC")

        let brkItem = try #require(items.first(where: { $0.id == "p-brk" }))
        #expect(brkItem.isRAW)
        #expect(brkItem.categories == [.all, .photos, .rawOrProRes])
        #expect(brkItem.filename == "FALLBACK.DNG")
    }
}
