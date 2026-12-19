import Foundation

public actor MediaScannerActor {
    private let library: any PhotoLibraryProviding
    private let measurer: any AssetSizeMeasuring
    private let cache: any AssetScanCaching
    private let classifier: any AssetClassifying
    private let videoConcurrency: Int
    private let photoConcurrency: Int
    private let batchItemThreshold: Int
    private let batchInterval: Duration
    private let now: @Sendable () -> Date

    private var activeTask: Task<Void, Never>?
    private var activeScanID: UUID?

    public init(
        library: any PhotoLibraryProviding,
        measurer: any AssetSizeMeasuring,
        cache: any AssetScanCaching,
        classifier: any AssetClassifying = DefaultAssetClassifier(),
        videoConcurrency: Int = 4,
        photoConcurrency: Int = 3,
        batchItemThreshold: Int = 25,
        batchInterval: Duration = .milliseconds(200),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.library = library
        self.measurer = measurer
        self.cache = cache
        self.classifier = classifier
        self.videoConcurrency = max(1, videoConcurrency)
        self.photoConcurrency = max(1, photoConcurrency)
        self.batchItemThreshold = max(1, batchItemThreshold)
        self.batchInterval = batchInterval
        self.now = now
    }

    /// Starts a two-phase scan (videos first, then photos unless `scope == .videosOnly`).
    /// Calling `scan` again cancels any previously active scan before starting the new one.
    /// When `forceRescan` is `false`, matching cached records are emitted immediately and skipped.
    /// When `forceRescan` is `true`, matching cached records are emitted as initial previews and re-measured.
    public func scan(
        scope: ScanScope = .allMedia,
        forceRescan: Bool = false
    ) -> AsyncStream<ScanUpdate> {
        activeTask?.cancel()

        let scanID = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: ScanUpdate.self)
        let task = Task { [weak self] in
            guard let self else {
                continuation.finish()
                return
            }
            await self.runScan(
                scanID: scanID,
                scope: scope,
                forceRescan: forceRescan,
                continuation: continuation
            )
        }

        activeScanID = scanID
        activeTask = task

        continuation.onTermination = { [weak self] _ in
            task.cancel()
            Task { [weak self] in
                await self?.clearActiveTaskIfMatching(scanID: scanID)
            }
        }

        return stream
    }

    public func cancel() {
        activeTask?.cancel()
    }

    private func clearActiveTaskIfMatching(scanID: UUID) {
        guard activeScanID == scanID else { return }
        activeScanID = nil
        activeTask = nil
    }

    private func runScan(
        scanID: UUID,
        scope: ScanScope,
        forceRescan: Bool,
        continuation: AsyncStream<ScanUpdate>.Continuation
    ) async {
        let clock = ContinuousClock()
        let scanStart = clock.now
        var progress = ScanProgress(phase: .enumerating)

        // Instant start: show the last session's results before PhotoKit enumeration even begins.
        let cachedRecords = (try? await cache.loadAll()) ?? [:]

        if Task.isCancelled {
            progress.phase = .cancelled
            progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
            continuation.yield(ScanUpdate(progress: progress))
            clearActiveTaskIfMatching(scanID: scanID)
            continuation.finish()
            return
        }

        var previewItems: [MediaAssetItem] = []
        previewItems.reserveCapacity(cachedRecords.count)
        for record in cachedRecords.values {
            guard record.availability.isVisibleLocally,
                  let item = record.item,
                  item.availability.isVisibleLocally,
                  scope == .allMedia || item.mediaKind == .video else {
                continue
            }
            previewItems.append(item.withCacheFlag(true))
        }
        let previewedIDs = Set(previewItems.map(\.id))
        if !previewItems.isEmpty {
            progress.isUsingCachedEstimate = true
        }
        continuation.yield(ScanUpdate(progress: progress, addedOrUpdatedItems: previewItems))

        let allDescriptors: [RawAssetDescriptor]
        do {
            allDescriptors = try await library.fetchAssetDescriptors()
        } catch is CancellationError {
            progress.phase = .cancelled
            progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
            continuation.yield(ScanUpdate(progress: progress))
            clearActiveTaskIfMatching(scanID: scanID)
            continuation.finish()
            return
        } catch {
            progress.phase = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
            progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
            continuation.yield(ScanUpdate(progress: progress))
            clearActiveTaskIfMatching(scanID: scanID)
            continuation.finish()
            return
        }

        if Task.isCancelled {
            progress.phase = .cancelled
            progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
            continuation.yield(ScanUpdate(progress: progress))
            clearActiveTaskIfMatching(scanID: scanID)
            continuation.finish()
            return
        }

        let liveIDs = Set(allDescriptors.map(\.id))
        let staleIDs = Set(cachedRecords.keys).subtracting(liveIDs)
        if !staleIDs.isEmpty {
            try? await cache.delete(ids: staleIDs)
        }

        let targetVideos = allDescriptors.filter { $0.mediaKind == .video }
        let targetPhotos = (scope == .videosOnly) ? [] : allDescriptors.filter { $0.mediaKind == .photo }
        let targetDescriptors = targetVideos + targetPhotos
        progress.totalCount = targetDescriptors.count

        var remainingCachedPreviewIDs: Set<String> = []
        // Shown from cache at launch but no longer matching the library: re-measured, and hidden
        // if the new measurement says they are not on the device anymore.
        var stalePreviewIDs: Set<String> = []
        var videosToMeasure: [RawAssetDescriptor] = []
        var photosToMeasure: [RawAssetDescriptor] = []
        var hasMatchedCachedItems = false

        for descriptor in targetDescriptors {
            if let record = cachedRecords[descriptor.id],
               Self.cacheRecordMatches(record, descriptor: descriptor) {
                if record.availability.isVisibleLocally,
                   let cachedItem = record.item,
                   cachedItem.availability.isVisibleLocally {
                    let flaggedItem = cachedItem.withCacheFlag(true)
                    progress.isUsingCachedEstimate = true
                    hasMatchedCachedItems = true

                    if forceRescan {
                        remainingCachedPreviewIDs.insert(descriptor.id)
                        if descriptor.mediaKind == .video {
                            videosToMeasure.append(descriptor)
                        } else {
                            photosToMeasure.append(descriptor)
                        }
                    } else {
                        progress.scannedCount += 1
                        if flaggedItem.availability == .local {
                            progress.localAssetCount += 1
                        } else {
                            progress.partialAssetCount += 1
                        }
                        progress.accumulatedLocalBytes += max(Int64(0), flaggedItem.localBytes)
                    }
                    continue
                }

                if record.availability == .cloudOnly {
                    if forceRescan {
                        if descriptor.mediaKind == .video {
                            videosToMeasure.append(descriptor)
                        } else {
                            photosToMeasure.append(descriptor)
                        }
                    } else {
                        progress.scannedCount += 1
                        progress.skippedCloudCount += 1
                    }
                    continue
                }
            }

            if previewedIDs.contains(descriptor.id) {
                stalePreviewIDs.insert(descriptor.id)
            }
            if descriptor.mediaKind == .video {
                videosToMeasure.append(descriptor)
            } else {
                photosToMeasure.append(descriptor)
            }
        }

        if videosToMeasure.isEmpty && photosToMeasure.isEmpty {
            progress.phase = .completed
            progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
            continuation.yield(ScanUpdate(progress: progress, removedIDs: staleIDs))
            clearActiveTaskIfMatching(scanID: scanID)
            continuation.finish()
            return
        }

        progress.phase = videosToMeasure.isEmpty ? .scanningPhotos : .scanningVideos
        progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
        continuation.yield(ScanUpdate(progress: progress, removedIDs: staleIDs))

        var emittedCancelled = false

        if !videosToMeasure.isEmpty {
            if Task.isCancelled {
                emittedCancelled = true
                progress.phase = .cancelled
                progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
                continuation.yield(ScanUpdate(progress: progress))
            } else {
                let outcome = await runPhase(
                    descriptors: videosToMeasure,
                    maxConcurrency: videoConcurrency,
                    phase: .scanningVideos,
                    progress: progress,
                    remainingCachedPreviewIDs: remainingCachedPreviewIDs,
                    stalePreviewIDs: stalePreviewIDs,
                    scanStart: scanStart,
                    clock: clock,
                    continuation: continuation
                )
                progress = outcome.progress
                remainingCachedPreviewIDs = outcome.remainingCachedPreviewIDs
                stalePreviewIDs = outcome.stalePreviewIDs
                emittedCancelled = outcome.cancelled
            }
        }

        if !emittedCancelled && !photosToMeasure.isEmpty {
            if Task.isCancelled {
                emittedCancelled = true
                progress.phase = .cancelled
                progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
                continuation.yield(ScanUpdate(progress: progress))
            } else {
                if !videosToMeasure.isEmpty {
                    progress.phase = .scanningPhotos
                    progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
                    continuation.yield(ScanUpdate(progress: progress))
                }
                let outcome = await runPhase(
                    descriptors: photosToMeasure,
                    maxConcurrency: photoConcurrency,
                    phase: .scanningPhotos,
                    progress: progress,
                    remainingCachedPreviewIDs: remainingCachedPreviewIDs,
                    stalePreviewIDs: stalePreviewIDs,
                    scanStart: scanStart,
                    clock: clock,
                    continuation: continuation
                )
                progress = outcome.progress
                remainingCachedPreviewIDs = outcome.remainingCachedPreviewIDs
                stalePreviewIDs = outcome.stalePreviewIDs
                emittedCancelled = outcome.cancelled
            }
        }

        if !emittedCancelled {
            if Task.isCancelled {
                progress.phase = .cancelled
            } else {
                if forceRescan {
                    progress.isUsingCachedEstimate = !remainingCachedPreviewIDs.isEmpty
                } else {
                    progress.isUsingCachedEstimate = hasMatchedCachedItems || !stalePreviewIDs.isEmpty
                }
                progress.phase = .completed
            }
            progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
            continuation.yield(ScanUpdate(progress: progress))
        }

        clearActiveTaskIfMatching(scanID: scanID)
        continuation.finish()
    }

    private struct PhaseOutcome {
        var progress: ScanProgress
        var remainingCachedPreviewIDs: Set<String>
        var stalePreviewIDs: Set<String>
        var cancelled: Bool
    }

    private func runPhase(
        descriptors: [RawAssetDescriptor],
        maxConcurrency: Int,
        phase: ScanPhase,
        progress initialProgress: ScanProgress,
        remainingCachedPreviewIDs initialCachedPreviewIDs: Set<String>,
        stalePreviewIDs initialStalePreviewIDs: Set<String>,
        scanStart: ContinuousClock.Instant,
        clock: ContinuousClock,
        continuation: AsyncStream<ScanUpdate>.Continuation
    ) async -> PhaseOutcome {
        var progress = initialProgress
        var remainingCachedPreviewIDs = initialCachedPreviewIDs
        var stalePreviewIDs = initialStalePreviewIDs
        var iterator = descriptors.makeIterator()
        var pendingItems: [MediaAssetItem] = []
        var pendingRemovedIDs: Set<String> = []
        var pendingCacheRecords: [CachedAssetRecord] = []
        var lastEmitInstant = clock.now
        let measurer = self.measurer
        let wasCancelled = await withTaskGroup(
            of: (RawAssetDescriptor, AssetMeasurementResult).self,
            returning: Bool.self
        ) { group in
            var inFlight = 0
            while inFlight < maxConcurrency, !Task.isCancelled, let descriptor = iterator.next() {
                inFlight += 1
                group.addTask {
                    let result = await measurer.measure(descriptor: descriptor)
                    return (descriptor, result)
                }
            }

            while let (descriptor, measurement) = await group.next() {
                inFlight -= 1

                if Task.isCancelled {
                    group.cancelAll()
                } else if let nextDescriptor = iterator.next() {
                    inFlight += 1
                    group.addTask {
                        let result = await measurer.measure(descriptor: nextDescriptor)
                        return (nextDescriptor, result)
                    }
                }

                if Task.isCancelled && measurement.availability == .unverifiable {
                    continue
                }

                applyMeasurement(
                    descriptor: descriptor,
                    measurement: measurement,
                    progress: &progress,
                    remainingCachedPreviewIDs: &remainingCachedPreviewIDs,
                    stalePreviewIDs: &stalePreviewIDs,
                    pendingItems: &pendingItems,
                    pendingRemovedIDs: &pendingRemovedIDs,
                    pendingCacheRecords: &pendingCacheRecords
                )

                let pendingCount = pendingItems.count + pendingRemovedIDs.count
                let shouldEmit = progress.scannedCount == 1
                    || pendingCount >= batchItemThreshold
                    || pendingCacheRecords.count >= batchItemThreshold
                    || lastEmitInstant.duration(to: clock.now) >= batchInterval

                if shouldEmit && !Task.isCancelled {
                    let cacheBatch = pendingCacheRecords
                    pendingCacheRecords.removeAll(keepingCapacity: true)
                    if !cacheBatch.isEmpty {
                        try? await cache.upsert(cacheBatch)
                    }

                    progress.phase = phase
                    progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
                    continuation.yield(
                        ScanUpdate(
                            progress: progress,
                            addedOrUpdatedItems: pendingItems,
                            removedIDs: pendingRemovedIDs
                        )
                    )
                    pendingItems.removeAll(keepingCapacity: true)
                    pendingRemovedIDs.removeAll(keepingCapacity: true)
                    lastEmitInstant = clock.now
                }
            }

            return Task.isCancelled
        }

        if !pendingCacheRecords.isEmpty {
            let finalCacheBatch = pendingCacheRecords
            pendingCacheRecords.removeAll()
            try? await cache.upsert(finalCacheBatch)
        }

        if wasCancelled {
            progress.phase = .cancelled
            progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
            continuation.yield(
                ScanUpdate(
                    progress: progress,
                    addedOrUpdatedItems: pendingItems,
                    removedIDs: pendingRemovedIDs
                )
            )
        } else if !pendingItems.isEmpty || !pendingRemovedIDs.isEmpty {
            progress.phase = phase
            progress.elapsedSeconds = Self.elapsedSeconds(since: scanStart, using: clock)
            continuation.yield(
                ScanUpdate(
                    progress: progress,
                    addedOrUpdatedItems: pendingItems,
                    removedIDs: pendingRemovedIDs
                )
            )
        }

        return PhaseOutcome(
            progress: progress,
            remainingCachedPreviewIDs: remainingCachedPreviewIDs,
            stalePreviewIDs: stalePreviewIDs,
            cancelled: wasCancelled
        )
    }

    private func applyMeasurement(
        descriptor: RawAssetDescriptor,
        measurement: AssetMeasurementResult,
        progress: inout ScanProgress,
        remainingCachedPreviewIDs: inout Set<String>,
        stalePreviewIDs: inout Set<String>,
        pendingItems: inout [MediaAssetItem],
        pendingRemovedIDs: inout Set<String>,
        pendingCacheRecords: inout [CachedAssetRecord]
    ) {
        let timestamp = now()
        progress.scannedCount += 1

        switch measurement.availability {
        case .local, .partialLocal:
            let item = makeAssetItem(from: descriptor, measurement: measurement, measuredAt: timestamp)
            if item.availability == .local {
                progress.localAssetCount += 1
            } else {
                progress.partialAssetCount += 1
            }
            progress.accumulatedLocalBytes += item.localBytes
            if remainingCachedPreviewIDs.remove(descriptor.id) != nil {
                progress.isUsingCachedEstimate = !remainingCachedPreviewIDs.isEmpty
            }
            stalePreviewIDs.remove(descriptor.id)
            pendingItems.append(item)
            pendingCacheRecords.append(
                CachedAssetRecord(
                    id: descriptor.id,
                    modificationDate: descriptor.modificationDate,
                    resourceSignature: descriptor.resourceSignature,
                    measuredAt: timestamp,
                    item: item,
                    availability: measurement.availability
                )
            )

        case .cloudOnly:
            progress.skippedCloudCount += 1
            if remainingCachedPreviewIDs.remove(descriptor.id) != nil {
                progress.isUsingCachedEstimate = !remainingCachedPreviewIDs.isEmpty
                pendingRemovedIDs.insert(descriptor.id)
            } else if stalePreviewIDs.remove(descriptor.id) != nil {
                pendingRemovedIDs.insert(descriptor.id)
            }
            pendingCacheRecords.append(
                CachedAssetRecord(
                    id: descriptor.id,
                    modificationDate: descriptor.modificationDate,
                    resourceSignature: descriptor.resourceSignature,
                    measuredAt: timestamp,
                    item: nil,
                    availability: .cloudOnly
                )
            )

        case .unverifiable:
            progress.errorCount += 1
            if remainingCachedPreviewIDs.remove(descriptor.id) != nil {
                progress.isUsingCachedEstimate = !remainingCachedPreviewIDs.isEmpty
                pendingRemovedIDs.insert(descriptor.id)
            } else if stalePreviewIDs.remove(descriptor.id) != nil {
                pendingRemovedIDs.insert(descriptor.id)
            }
            // Do not cache `.unverifiable` so future scans retry transient failures.
        }
    }

    private func makeAssetItem(
        from descriptor: RawAssetDescriptor,
        measurement: AssetMeasurementResult,
        measuredAt: Date
    ) -> MediaAssetItem {
        let categories = classifier.classify(descriptor: descriptor, measurement: measurement)
        let isRAW = DefaultAssetClassifier.isRAW(descriptor: descriptor, measurement: measurement)
        let codecDisplay = measurement.codecDisplayName
            ?? MediaAssetItem.codecDisplayName(forFourCC: measurement.videoCodecFourCC)

        return MediaAssetItem(
            id: descriptor.id,
            mediaKind: descriptor.mediaKind,
            categories: categories,
            localBytes: max(Int64(0), measurement.totalLocalBytes),
            availability: measurement.availability,
            sizeMethod: measurement.primaryMethod,
            isFromCache: false,
            measuredAt: measuredAt,
            resourceBreakdown: measurement.breakdown,
            creationDate: descriptor.creationDate,
            modificationDate: descriptor.modificationDate,
            duration: descriptor.duration,
            pixelWidth: descriptor.pixelWidth,
            pixelHeight: descriptor.pixelHeight,
            filename: Self.primaryFilename(for: descriptor, measurement: measurement),
            videoCodecFourCC: measurement.videoCodecFourCC,
            codecDisplayName: codecDisplay,
            isProRes: measurement.isProRes,
            isRAW: isRAW,
            hasAdjustments: descriptor.hasAdjustments,
            isFavorite: descriptor.isFavorite
        )
    }

    private static func primaryFilename(
        for descriptor: RawAssetDescriptor,
        measurement: AssetMeasurementResult
    ) -> String? {
        // PHAssetResourceType: photo=1, video=2, fullSizePhoto=5, fullSizeVideo=6, alternatePhoto=4
        let preferredTypes = [1, 2, 5, 6, 4]
        if let name = preferredFilename(in: measurement.resources, preferredTypes: preferredTypes) {
            return name
        }
        if let name = preferredFilename(in: descriptor.resources, preferredTypes: preferredTypes) {
            return name
        }
        return measurement.breakdown.first(where: { !($0.filename ?? "").isEmpty })?.filename
    }

    private static func preferredFilename(
        in resources: [ResourceDescriptor],
        preferredTypes: [Int]
    ) -> String? {
        for rawType in preferredTypes {
            if let name = resources.first(where: {
                $0.typeRawValue == rawType && !($0.filename ?? "").isEmpty
            })?.filename {
                return name
            }
        }
        return resources.first(where: { !($0.filename ?? "").isEmpty })?.filename
    }

    /// Cache hit test. Modification dates are compared with a 1 ms tolerance because the SQLite cache
    /// stores them as `timeIntervalSince1970`, and that round trip changes the last bit of ~40% of
    /// PhotoKit's sub-second dates: exact equality made those assets be re-measured on every launch.
    static func cacheRecordMatches(_ record: CachedAssetRecord, descriptor: RawAssetDescriptor) -> Bool {
        guard record.availability != .unverifiable,
              record.resourceSignature == descriptor.resourceSignature else {
            return false
        }
        switch (record.modificationDate, descriptor.modificationDate) {
        case (nil, nil):
            return true
        case let (cached?, live?):
            return abs(cached.timeIntervalSince(live)) < 0.001
        default:
            return false
        }
    }

    private static func elapsedSeconds(
        since start: ContinuousClock.Instant,
        using clock: ContinuousClock
    ) -> TimeInterval {
        let elapsed = start.duration(to: clock.now)
        return Double(elapsed.components.seconds)
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000_000.0
    }
}
