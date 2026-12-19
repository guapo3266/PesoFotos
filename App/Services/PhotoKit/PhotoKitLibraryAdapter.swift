import Foundation
import Photos
import UniformTypeIdentifiers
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
        stateLock.lock()
        let shouldUnregister = isObserverRegistered
        isObserverRegistered = false
        let continuations = Array(changeContinuations.values)
        changeContinuations.removeAll()
        stateLock.unlock()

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

        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = false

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
                descriptors.append(Self.makeDescriptor(from: asset))
            }
        }

        if !Task.isCancelled {
            stateLock.lock()
            lastFetchResult = fetchResult
            assetsByID = snapshotMap
            stateLock.unlock()
        }

        return descriptors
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
            self.stateLock.lock()
            self.changeContinuations[token] = continuation
            self.stateLock.unlock()

            continuation.onTermination = { [weak self] _ in
                self?.removeContinuation(for: token)
            }
        }
    }

    nonisolated func asset(for id: String) -> PHAsset? {
        stateLock.lock()
        let cached = assetsByID[id]
        stateLock.unlock()

        if let cached {
            return cached
        }

        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
        if let fetched {
            stateLock.lock()
            assetsByID[id] = fetched
            stateLock.unlock()
        }
        return fetched
    }

    nonisolated func assets(for ids: [String]) -> [PHAsset] {
        guard !ids.isEmpty else { return [] }

        var missingIDs: [String] = []
        var resultMap: [String: PHAsset] = [:]
        resultMap.reserveCapacity(ids.count)

        stateLock.lock()
        for id in ids {
            if let cached = assetsByID[id] {
                resultMap[id] = cached
            } else {
                missingIDs.append(id)
            }
        }
        stateLock.unlock()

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
                stateLock.lock()
                for (id, asset) in newlyLoaded {
                    assetsByID[id] = asset
                }
                stateLock.unlock()
            }
        }

        return ids.compactMap { resultMap[$0] }
    }

    private func registerObserverIfNeeded() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            return
        }

        stateLock.lock()
        let shouldRegister = !isObserverRegistered
        if shouldRegister {
            isObserverRegistered = true
        }
        stateLock.unlock()

        if shouldRegister {
            PHPhotoLibrary.shared().register(self)
        }
    }

    private func removeContinuation(for token: UUID) {
        stateLock.lock()
        changeContinuations.removeValue(forKey: token)
        stateLock.unlock()
    }

    private func broadcast(_ event: PhotoLibraryChangeEvent) {
        stateLock.lock()
        let continuations = Array(changeContinuations.values)
        stateLock.unlock()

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

    private static func makeDescriptor(from asset: PHAsset) -> RawAssetDescriptor {
        let resources = PHAssetResource.assetResources(for: asset).map { resource -> ResourceDescriptor in
            let contentType = resource.contentType
            let uti = contentType.identifier
            let conformsToRAW = contentType.conforms(to: .rawImage) || uti == "com.adobe.raw-image"
            return ResourceDescriptor(
                typeRawValue: resource.type.rawValue,
                typeLabel: PhotoKitErrorMapper.resourceTypeLabel(for: resource.type),
                filename: resource.filename,
                utIdentifier: uti,
                conformsToRAW: conformsToRAW,
                pixelWidth: resource.pixelWidth,
                pixelHeight: resource.pixelHeight
            )
        }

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
            originalChoiceIsRAW: asset.originalResourceChoice == .raw,
            creationDate: asset.creationDate,
            modificationDate: asset.modificationDate,
            duration: asset.duration,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            resources: resources
        )
    }
}

nonisolated extension PhotoKitLibraryAdapter: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        stateLock.lock()
        let currentFetch = lastFetchResult
        stateLock.unlock()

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

        stateLock.lock()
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
        stateLock.unlock()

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
