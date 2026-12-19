import AVFoundation
import CoreMedia
import Foundation
import Photos
import UniformTypeIdentifiers
import os
import PesoFotosCore

nonisolated final class PhotoKitSizeMeasurer: AssetSizeMeasuring, Sendable {
    private let libraryAdapter: PhotoKitLibraryAdapter

    nonisolated init(libraryAdapter: PhotoKitLibraryAdapter) {
        self.libraryAdapter = libraryAdapter
    }

    nonisolated func measure(descriptor: RawAssetDescriptor) async -> AssetMeasurementResult {
        guard !Task.isCancelled else {
            return Self.unverifiableResult(method: descriptor.mediaKind == .video ? .avURLAssetTotalAllocated : .resourceStreamByteCount)
        }
        guard let asset = libraryAdapter.asset(for: descriptor.id) else {
            return Self.unverifiableResult(method: descriptor.mediaKind == .video ? .avURLAssetTotalAllocated : .resourceStreamByteCount)
        }

        switch descriptor.mediaKind {
        case .video:
            return await measureVideo(asset: asset, descriptor: descriptor)
        case .photo:
            return await measureResources(asset: asset)
        }
    }

    private func measureVideo(asset: PHAsset, descriptor: RawAssetDescriptor) async -> AssetMeasurementResult {
        let avResult = await requestOriginalAVURLAsset(for: asset)

        switch avResult {
        case .cloudOnly:
            // Confirm secondary edited resources aren't unexpectedly stored locally.
            if descriptor.hasAdjustments {
                return await measureResources(asset: asset)
            }
            return AssetMeasurementResult(
                availability: .cloudOnly,
                totalLocalBytes: 0,
                primaryMethod: .avURLAssetTotalAllocated
            )

        case .unavailable:
            // Fallback for AVComposition or non-URL video assets: stream each PHAssetResource safely.
            return await measureResources(asset: asset)

        case .urlAsset(let boxedAsset):
            let urlAsset = boxedAsset.value
            let (primaryBytes, primaryMethod) = Self.allocatedFileSize(at: urlAsset.url)
            let codecInfo = await Self.inspectVideoCodec(in: urlAsset)

            let snapshotResources = Self.fetchResources(for: asset)
            let resourceDescriptors = Self.makeResourceDescriptors(from: snapshotResources)
            let isRAW = resourceDescriptors.contains(where: \.conformsToRAW)
            let primaryResource = snapshotResources.first { $0.value.type == .video }?.value
            let primaryBreakdown = ResourceSizeBreakdown(
                typeLabel: PhotoKitErrorMapper.resourceTypeLabel(for: primaryResource?.type ?? .video),
                filename: primaryResource?.filename ?? urlAsset.url.lastPathComponent,
                utIdentifier: primaryResource?.contentType.identifier ?? "public.movie",
                localBytes: primaryBytes,
                availability: .local,
                method: primaryMethod
            )

            var breakdowns: [ResourceSizeBreakdown] = [primaryBreakdown]
            var totalBytes = primaryBytes
            var hasNonLocalSecondary = false

            let secondaryResources = snapshotResources.filter { $0.value.type != .video }
            for boxedResource in secondaryResources {
                if Task.isCancelled {
                    return Self.unverifiableResult(method: primaryMethod)
                }
                let entry = await measureResourceStreamBytes(boxedResource)
                breakdowns.append(entry)
                switch entry.availability {
                case .local, .partialLocal:
                    totalBytes += entry.localBytes
                case .cloudOnly, .unverifiable:
                    hasNonLocalSecondary = true
                }
            }

            let availability: LocalAvailability = hasNonLocalSecondary ? .partialLocal : .local
            return AssetMeasurementResult(
                availability: availability,
                totalLocalBytes: max(0, totalBytes),
                primaryMethod: primaryMethod,
                breakdown: breakdowns,
                videoCodecFourCC: codecInfo.fourCC,
                codecDisplayName: MediaAssetItem.codecDisplayName(forFourCC: codecInfo.fourCC),
                isProRes: codecInfo.isProRes,
                resources: resourceDescriptors,
                isRAW: isRAW
            )
        }
    }

    private func measureResources(asset: PHAsset) async -> AssetMeasurementResult {
        let resources = Self.fetchResources(for: asset)
        guard !resources.isEmpty else {
            return Self.unverifiableResult(method: .resourceStreamByteCount)
        }

        let resourceDescriptors = Self.makeResourceDescriptors(from: resources)
        let isRAW = resourceDescriptors.contains(where: \.conformsToRAW)

        var breakdowns: [ResourceSizeBreakdown] = []
        breakdowns.reserveCapacity(resources.count)
        var totalLocalBytes: Int64 = 0
        var localCount = 0
        var cloudCount = 0
        var errorCount = 0

        for boxedResource in resources {
            if Task.isCancelled {
                return Self.unverifiableResult(method: .resourceStreamByteCount)
            }
            let entry = await measureResourceStreamBytes(boxedResource)
            breakdowns.append(entry)
            switch entry.availability {
            case .local, .partialLocal:
                localCount += 1
                totalLocalBytes += entry.localBytes
            case .cloudOnly:
                cloudCount += 1
            case .unverifiable:
                errorCount += 1
            }
        }

        if Task.isCancelled {
            return Self.unverifiableResult(method: .resourceStreamByteCount)
        }

        let availability: LocalAvailability
        if localCount > 0 {
            availability = (cloudCount == 0 && errorCount == 0) ? .local : .partialLocal
        } else if cloudCount > 0 {
            availability = .cloudOnly
        } else {
            availability = .unverifiable
        }

        return AssetMeasurementResult(
            availability: availability,
            totalLocalBytes: max(0, totalLocalBytes),
            primaryMethod: .resourceStreamByteCount,
            breakdown: breakdowns,
            resources: resourceDescriptors,
            isRAW: isRAW
        )
    }

    private enum VideoAssetFetchResult: Sendable {
        case urlAsset(SendableBox<AVURLAsset>)
        case cloudOnly
        case unavailable
    }

    private struct ResourceStreamOutcome: Sendable {
        let availability: LocalAvailability
        let localBytes: Int64
    }

    private func requestOriginalAVURLAsset(for asset: PHAsset) async -> VideoAssetFetchResult {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false
        options.version = .original
        options.deliveryMode = .highQualityFormat

        let onceContinuation = OnceContinuation<VideoAssetFetchResult>()
        let requestIDBox = RequestIDBox()

        let watchdog = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            requestIDBox.cancel { id in
                PHImageManager.default().cancelImageRequest(id)
            }
            onceContinuation.resume(returning: .unavailable)
        }
        defer { watchdog.cancel() }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                onceContinuation.install(continuation)
                let requestID = PHImageManager.default().requestAVAsset(
                    forVideo: asset,
                    options: options
                ) { avAsset, _, info in
                    let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    if isCancelled {
                        onceContinuation.resume(returning: .unavailable)
                        return
                    }

                    let isInCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                    let error = info?[PHImageErrorKey] as? Error

                    if isInCloud {
                        onceContinuation.resume(returning: .cloudOnly)
                        return
                    }
                    if let error, PhotoKitErrorMapper.isNetworkAccessRequired(error) {
                        onceContinuation.resume(returning: .cloudOnly)
                        return
                    }
                    if let urlAsset = avAsset as? AVURLAsset {
                        onceContinuation.resume(returning: .urlAsset(SendableBox(value: urlAsset)))
                        return
                    }
                    onceContinuation.resume(returning: .unavailable)
                }
                requestIDBox.store(requestID) { id in
                    PHImageManager.default().cancelImageRequest(id)
                }
            }
        } onCancel: {
            watchdog.cancel()
            requestIDBox.cancel { id in
                PHImageManager.default().cancelImageRequest(id)
            }
            onceContinuation.resume(returning: .unavailable)
        }
    }

    private func measureResourceStreamBytes(_ boxedResource: SendableBox<PHAssetResource>) async -> ResourceSizeBreakdown {
        let resource = boxedResource.value
        let typeLabel = PhotoKitErrorMapper.resourceTypeLabel(for: resource.type)
        let filename = resource.filename
        let utIdentifier = resource.contentType.identifier

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false

        let byteCounter = OSAllocatedUnfairLock<Int64>(initialState: 0)
        let onceContinuation = OnceContinuation<ResourceStreamOutcome>()
        let requestIDBox = RequestIDBox()

        let watchdog = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled else { return }
            requestIDBox.cancel { id in
                PHAssetResourceManager.default().cancelDataRequest(id)
            }
            onceContinuation.resume(returning: ResourceStreamOutcome(availability: .unverifiable, localBytes: 0))
        }
        defer { watchdog.cancel() }

        let result: ResourceStreamOutcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                onceContinuation.install(continuation)
                let requestID = PHAssetResourceManager.default().requestData(
                    for: resource,
                    options: options,
                    dataReceivedHandler: { chunk in
                        // Count chunk bytes only; never buffer full resources in RAM.
                        let chunkCount = Int64(chunk.count)
                        byteCounter.withLock { total in
                            total += chunkCount
                        }
                    },
                    completionHandler: { error in
                        if let error {
                            if PhotoKitErrorMapper.isNetworkAccessRequired(error) {
                                onceContinuation.resume(returning: ResourceStreamOutcome(availability: .cloudOnly, localBytes: 0))
                            } else {
                                onceContinuation.resume(returning: ResourceStreamOutcome(availability: .unverifiable, localBytes: 0))
                            }
                            return
                        }
                        let totalBytes = byteCounter.withLock { $0 }
                        onceContinuation.resume(returning: ResourceStreamOutcome(availability: .local, localBytes: max(0, totalBytes)))
                    }
                )
                requestIDBox.store(requestID) { id in
                    PHAssetResourceManager.default().cancelDataRequest(id)
                }
            }
        } onCancel: {
            watchdog.cancel()
            requestIDBox.cancel { id in
                PHAssetResourceManager.default().cancelDataRequest(id)
            }
            onceContinuation.resume(returning: ResourceStreamOutcome(availability: .unverifiable, localBytes: 0))
        }

        return ResourceSizeBreakdown(
            typeLabel: typeLabel,
            filename: filename,
            utIdentifier: utIdentifier,
            localBytes: result.localBytes,
            availability: result.availability,
            method: .resourceStreamByteCount
        )
    }

    private static func fetchResources(for asset: PHAsset) -> [SendableBox<PHAssetResource>] {
        autoreleasepool {
            PHAssetResource.assetResources(for: asset).map { SendableBox(value: $0) }
        }
    }

    private static func makeResourceDescriptors(from resources: [SendableBox<PHAssetResource>]) -> [ResourceDescriptor] {
        resources.map { boxed in
            let resource = boxed.value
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
    }

    private static func allocatedFileSize(at url: URL) -> (Int64, LocalSizeMethod) {
        let keys: Set<URLResourceKey> = [
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return (0, .avURLAssetFileSize)
        }
        if let totalAllocated = values.totalFileAllocatedSize {
            return (Int64(max(0, totalAllocated)), .avURLAssetTotalAllocated)
        }
        if let allocated = values.fileAllocatedSize {
            return (Int64(max(0, allocated)), .avURLAssetAllocated)
        }
        if let logicalSize = values.fileSize {
            return (Int64(max(0, logicalSize)), .avURLAssetFileSize)
        }
        return (0, .avURLAssetFileSize)
    }

    private static func inspectVideoCodec(in urlAsset: AVURLAsset) async -> (fourCC: String?, isProRes: Bool) {
        do {
            let tracks = try await urlAsset.loadTracks(withMediaType: .video)
            guard let videoTrack = tracks.first else {
                return (nil, false)
            }
            let descriptions = try await videoTrack.load(.formatDescriptions)
            var fallbackFourCC: String?
            for description in descriptions {
                let subType = CMFormatDescriptionGetMediaSubType(description)
                let fourCC = PhotoKitErrorMapper.fourCCString(from: subType)
                if fallbackFourCC == nil {
                    fallbackFourCC = fourCC
                }
                if PhotoKitErrorMapper.isProResCodec(subType) {
                    return (fourCC, true)
                }
            }
            return (fallbackFourCC, false)
        } catch {
            return (nil, false)
        }
    }

    private static func unverifiableResult(method: LocalSizeMethod) -> AssetMeasurementResult {
        AssetMeasurementResult(
            availability: .unverifiable,
            totalLocalBytes: 0,
            primaryMethod: method
        )
    }
}
