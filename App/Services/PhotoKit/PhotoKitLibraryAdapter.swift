import Foundation
import Photos
import PesoFotosCore

nonisolated final class PhotoKitLibraryAdapter: NSObject, PhotoLibraryProviding, @unchecked Sendable {
    private let stateLock = NSLock()
    private var lastFetchResult: PHFetchResult<PHAsset>?
    private var assetsByID: [String: PHAsset] = [:]
    private var changeContinuations: [UUID: AsyncStream<PhotoLibraryChangeEvent>.Continuation] = [:]
    private var isObserverRegistered = false

    nonisolated override init() {
        super.init()
        registerObserverIfNeeded()
    }

    deinit {
        let (shouldUnregister, continuations) = stateLock.withLock { () -> (Bool, [AsyncStream<PhotoLibraryChangeEvent>.Continuation]) in
            let unregister = isObserverRegistered
            isObserverRegistered = false
            let pending = Array(changeContinuations.values)
            changeContinuations.removeAll()
            return (unregister, pending)
        }

        if shouldUnregister {
            PHPhotoLibrary.shared().unregisterChangeObserver(self)
        }
        for continuation in continuations {
            continuation.finish()
        }
    }

    nonisolated func authorizationStatus() -> PhotoAuthorizationState {
        Self.mapAuthorizationStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    nonisolated func requestAuthorization() async -> PhotoAuthorizationState {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        if status == .authorized || status == .limited {
            registerObserverIfNeeded()
        }
        return Self.mapAuthorizationStatus(status)
    }

    nonisolated func fetchAssetDescriptors() async throws -> [RawAssetDescriptor] {
        registerObserverIfNeeded()

        let fetchTask = Task.detached(priority: .userInitiated) { [self] in
            let options = PHFetchOptions()
            options.includeHiddenAssets = false
            options.includeAllBurstAssets = false
            // The measurer reads each original's size from the asset record: load it with the batches.
            let prefetching = PhotoKitAssetHints.applyPrefetch(to: options)
            if prefetching {
                PhotoKitAssetHints.beginPrefetchedEnumeration()
            }
            defer {
                if prefetching {
                    PhotoKitAssetHints.endPrefetchedEnumeration()
                }
            }

            let fetchResult = PHAsset.fetchAssets(with: options)
            var descriptors: [RawAssetDescriptor] = []
            descriptors.reserveCapacity(fetchResult.count)
            var snapshotMap: [String: PHAsset] = [:]
            snapshotMap.reserveCapacity(fetchResult.count)

            for index in 0..<fetchResult.count {
                if Task.isCancelled {
                    break
                }
                autoreleasepool {
                    let asset = fetchResult.object(at: index)
                    guard asset.mediaType == .image || asset.mediaType == .video else {
                        return
                    }
                    snapshotMap[asset.localIdentifier] = asset
                    descriptors.append(Self.makeFastDescriptor(from: asset))
                }
            }

            if !Task.isCancelled {
                self.stateLock.withLock {
                    self.lastFetchResult = fetchResult
                    self.assetsByID = snapshotMap
                }
            }

            return descriptors
        }

        return await withTaskCancellationHandler {
            await fetchTask.value
        } onCancel: {
            fetchTask.cancel()
        }
    }

    /// Persistent change history (iOS 16+). Full access only: with limited access the visible set can
    /// change without history entries, so those launches enumerate.
    nonisolated func currentChangeToken() async -> Data? {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return nil }
        let token = PHPhotoLibrary.shared().currentChangeToken
        return try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }

    nonisolated func fetchChanges(since tokenData: Data) async -> LibraryChangeSet? {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return nil }
        registerObserverIfNeeded()

        let fetchTask = Task.detached(priority: .userInitiated) { [self] () -> LibraryChangeSet? in
            guard let token = try? NSKeyedUnarchiver.unarchivedObject(
                ofClass: PHPersistentChangeToken.self,
                from: tokenData
            ) else {
                return nil
            }

            let changes: PHPersistentChangeFetchResult
            do {
                changes = try PHPhotoLibrary.shared().fetchPersistentChanges(since: token)
            } catch {
                // Expired token or history unavailable: the caller falls back to a full enumeration.
                return nil
            }

            var touchedIDs = Set<String>()
            var deletedIDs = Set<String>()
            for change in changes {
                guard let details = try? change.changeDetails(for: .asset) else {
                    return nil
                }
                touchedIDs.formUnion(details.insertedLocalIdentifiers)
                touchedIDs.formUnion(details.updatedLocalIdentifiers)
                touchedIDs.subtract(details.deletedLocalIdentifiers)
                deletedIDs.formUnion(details.deletedLocalIdentifiers)
            }

            let options = PHFetchOptions()
            options.includeHiddenAssets = false
            options.includeAllBurstAssets = false

            var upserted: [RawAssetDescriptor] = []
            var snapshot: [String: PHAsset] = [:]
            if !touchedIDs.isEmpty {
                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: Array(touchedIDs), options: options)
                upserted.reserveCapacity(fetched.count)
                for index in 0..<fetched.count {
                    autoreleasepool {
                        let asset = fetched.object(at: index)
                        guard asset.mediaType == .image || asset.mediaType == .video else { return }
                        snapshot[asset.localIdentifier] = asset
                        upserted.append(Self.makeFastDescriptor(from: asset))
                    }
                }
            }
            // Touched but no longer fetchable (hidden, deleted later, not photo/video): gone for us.
            deletedIDs.formUnion(touchedIDs.subtracting(snapshot.keys))

            // Keep library change observation working without iterating every asset: the fetch
            // result itself is lazy and cheap.
            let fullFetch = PHAsset.fetchAssets(with: options)
            self.stateLock.withLock {
                self.lastFetchResult = fullFetch
                for (id, asset) in snapshot {
                    self.assetsByID[id] = asset
                }
                for id in deletedIDs {
                    self.assetsByID.removeValue(forKey: id)
                }
            }

            return LibraryChangeSet(upserted: upserted, deletedIDs: deletedIDs)
        }

        return await withTaskCancellationHandler {
            await fetchTask.value
        } onCancel: {
            fetchTask.cancel()
        }
    }

    nonisolated func deleteAssets(localIdentifiers: [String]) async -> BatchDeleteResult {
        let uniqueIDs = Self.deduplicatedIDs(localIdentifiers)
        guard !uniqueIDs.isEmpty else {
            return BatchDeleteResult()
        }

        let status = authorizationStatus()
        guard status == .authorized || status == .limited else {
            return BatchDeleteResult(failure: .permissionDenied)
        }

        let (foundIDs, alreadyMissingIDs) = await Task.detached(priority: .userInitiated) {
            let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: uniqueIDs, options: nil)
            var found: [String] = []
            found.reserveCapacity(fetchResult.count)
            var foundSet = Set<String>()
            foundSet.reserveCapacity(fetchResult.count)

            for index in 0..<fetchResult.count {
                let id = fetchResult.object(at: index).localIdentifier
                found.append(id)
                foundSet.insert(id)
            }

            let missing = uniqueIDs.filter { !foundSet.contains($0) }
            return (found, missing)
        }.value

        guard !foundIDs.isEmpty else {
            return BatchDeleteResult(
                deletedIDs: [],
                alreadyMissingIDs: alreadyMissingIDs,
                failure: nil,
                estimatedBytesMovedToRecentlyDeleted: 0
            )
        }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                let assetsToDelete = PHAsset.fetchAssets(withLocalIdentifiers: foundIDs, options: nil)
                PHAssetChangeRequest.deleteAssets(assetsToDelete)
            }
            return BatchDeleteResult(
                deletedIDs: foundIDs,
                alreadyMissingIDs: alreadyMissingIDs,
                failure: nil,
                estimatedBytesMovedToRecentlyDeleted: 0
            )
        } catch {
            return BatchDeleteResult(
                deletedIDs: [],
                alreadyMissingIDs: [],
                failure: PhotoKitErrorMapper.mapDeleteFailure(error),
                estimatedBytesMovedToRecentlyDeleted: 0
            )
        }
    }

    nonisolated func libraryChanges() -> AsyncStream<PhotoLibraryChangeEvent> {
        registerObserverIfNeeded()
        let token = UUID()
        return AsyncStream { [weak self] continuation in
            guard let self else {
                continuation.finish()
                return
            }
            self.stateLock.withLock {
                self.changeContinuations[token] = continuation
            }

            continuation.onTermination = { [weak self] _ in
                self?.removeContinuation(for: token)
            }
        }
    }

    nonisolated func asset(for id: String) -> PHAsset? {
        let cached = stateLock.withLock { assetsByID[id] }

        if let cached {
            return cached
        }

        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
        if let fetched {
            stateLock.withLock {
                assetsByID[id] = fetched
            }
        }
        return fetched
    }

    nonisolated func assets(for ids: [String]) -> [PHAsset] {
        guard !ids.isEmpty else { return [] }

        var missingIDs: [String] = []
        var resultMap: [String: PHAsset] = [:]
        resultMap.reserveCapacity(ids.count)

        stateLock.withLock {
            for id in ids {
                if let cached = assetsByID[id] {
                    resultMap[id] = cached
                } else {
                    missingIDs.append(id)
                }
            }
        }

        if !missingIDs.isEmpty {
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: missingIDs, options: nil)
            var newlyLoaded: [String: PHAsset] = [:]
            newlyLoaded.reserveCapacity(fetched.count)
            for index in 0..<fetched.count {
                let asset = fetched.object(at: index)
                resultMap[asset.localIdentifier] = asset
                newlyLoaded[asset.localIdentifier] = asset
            }
            if !newlyLoaded.isEmpty {
                stateLock.withLock {
                    for (id, asset) in newlyLoaded {
                        assetsByID[id] = asset
                    }
                }
            }
        }

        return ids.compactMap { resultMap[$0] }
    }

    private func registerObserverIfNeeded() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            return
        }

        let shouldRegister = stateLock.withLock { () -> Bool in
            let register = !isObserverRegistered
            if register {
                isObserverRegistered = true
            }
            return register
        }

        if shouldRegister {
            PHPhotoLibrary.shared().register(self)
        }
    }

    private func removeContinuation(for token: UUID) {
        _ = stateLock.withLock {
            changeContinuations.removeValue(forKey: token)
        }
    }

    private func broadcast(_ event: PhotoLibraryChangeEvent) {
        let continuations = stateLock.withLock { Array(changeContinuations.values) }

        for continuation in continuations {
            continuation.yield(event)
        }
    }

    private static func mapAuthorizationStatus(_ status: PHAuthorizationStatus) -> PhotoAuthorizationState {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .limited: return .limited
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func deduplicatedIDs(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        seen.reserveCapacity(ids.count)
        var ordered: [String] = []
        ordered.reserveCapacity(ids.count)
        for id in ids where seen.insert(id).inserted {
            ordered.append(id)
        }
        return ordered
    }

    /// Fast metadata-only snapshot: intentionally avoids `PHAssetResource.assetResources(for:)`,
    /// which performs a synchronous XPC query to `photolibraryd` per asset and stalls enumeration
    /// on large libraries. Resources are inspected lazily per asset inside `PhotoKitSizeMeasurer`.
    ///
    /// `originalResourceChoice` is not read here either: a 33k-item library took 20.7 s to enumerate
    /// on an iPhone 12, consistent with one property that is not batch-fetched costing a round trip
    /// per asset (the diagnostics time each property). RAW is detected from the resources while
    /// measuring, so the descriptor only loses a hint for the heaviest-first estimate.
    private static func makeFastDescriptor(from asset: PHAsset) -> RawAssetDescriptor {
        let subtypes = asset.mediaSubtypes
        return RawAssetDescriptor(
            id: asset.localIdentifier,
            mediaKind: asset.mediaType == .video ? .video : .photo,
            isLivePhoto: subtypes.contains(.photoLive),
            isScreenshot: subtypes.contains(.photoScreenshot),
            isHighFrameRate: subtypes.contains(.videoHighFrameRate),
            isTimelapse: subtypes.contains(.videoTimelapse),
            isCinematic: subtypes.contains(.videoCinematic),
            hasAdjustments: asset.hasAdjustments,
            isFavorite: asset.isFavorite,
            originalChoiceIsRAW: false,
            creationDate: asset.creationDate,
            modificationDate: asset.modificationDate,
            duration: asset.duration,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            resources: []
        )
    }
}

nonisolated extension PhotoKitLibraryAdapter: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        let currentFetch = stateLock.withLock { lastFetchResult }

        guard let currentFetch else {
            broadcast(PhotoLibraryChangeEvent(requiresFullRescan: true))
            return
        }
        guard let details = changeInstance.changeDetails(for: currentFetch) else {
            return
        }

        let updatedFetch = details.fetchResultAfterChanges
        let removedIDs = Set((details.removedObjects).map(\.localIdentifier))
        let insertedIDs = Set((details.insertedObjects).map(\.localIdentifier))
        let changedIDs = Set((details.changedObjects).map(\.localIdentifier))

        stateLock.withLock {
            lastFetchResult = updatedFetch
            for id in removedIDs {
                assetsByID.removeValue(forKey: id)
            }
            for asset in details.insertedObjects {
                assetsByID[asset.localIdentifier] = asset
            }
            for asset in details.changedObjects {
                assetsByID[asset.localIdentifier] = asset
            }
        }

        let requiresFullRescan = !details.hasIncrementalChanges
        if requiresFullRescan || !removedIDs.isEmpty || !insertedIDs.isEmpty || !changedIDs.isEmpty {
            broadcast(
                PhotoLibraryChangeEvent(
                    removedIDs: removedIDs,
                    insertedIDs: insertedIDs,
                    changedIDs: changedIDs,
                    requiresFullRescan: requiresFullRescan
                )
            )
        }
    }
}
