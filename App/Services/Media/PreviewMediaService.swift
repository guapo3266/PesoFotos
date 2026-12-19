import AVFoundation
import CoreGraphics
import Foundation
import Photos
import UIKit

@MainActor
final class PreviewMediaService: PreviewMediaProviding {
    private let libraryAdapter: PhotoKitLibraryAdapter

    init(libraryAdapter: PhotoKitLibraryAdapter) {
        self.libraryAdapter = libraryAdapter
    }

    func loadLocalImage(
        for assetID: String,
        maxPixelDimension: CGFloat
    ) async throws(PreviewLoadError) -> UIImage {
        guard let asset = libraryAdapter.asset(for: assetID) else {
            throw .assetNotFound
        }

        let targetSize = Self.scaledTargetSize(
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            maxDimension: max(1, maxPixelDimension)
        )

        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact

        let gate = OnceGate()
        let requestIDBox = RequestIDBox()
        let boxedAsset = SendableBox(value: asset)

        let result: Result<SendableBox<UIImage>, PreviewLoadError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let requestID = PHImageManager.default().requestImage(
                    for: boxedAsset.value,
                    targetSize: targetSize,
                    contentMode: .aspectFit,
                    options: options
                ) { image, info in
                    let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    let isInCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                    let error = info?[PHImageErrorKey] as? Error

                    if isDegraded && !isCancelled && !isInCloud && error == nil {
                        return
                    }
                    guard gate.tryEnter() else { return }

                    if isCancelled {
                        continuation.resume(returning: .failure(.failed("Carga cancelada.")))
                        return
                    }
                    if let image {
                        continuation.resume(returning: .success(SendableBox(value: image)))
                        return
                    }
                    continuation.resume(returning: .failure(PhotoKitErrorMapper.mapPreviewError(error, isInCloud: isInCloud)))
                }
                requestIDBox.store(requestID) { id in
                    PHImageManager.default().cancelImageRequest(id)
                }
            }
        } onCancel: {
            requestIDBox.cancel { id in
                PHImageManager.default().cancelImageRequest(id)
            }
        }

        switch result {
        case .success(let boxedImage):
            return boxedImage.value
        case .failure(let error):
            throw error
        }
    }

    func loadLocalPlayerItem(for assetID: String) async throws(PreviewLoadError) -> AVPlayerItem {
        guard let asset = libraryAdapter.asset(for: assetID) else {
            throw .assetNotFound
        }
        guard asset.mediaType == .video else {
            throw .failed("El elemento seleccionado no es un video.")
        }

        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false
        options.version = .current
        options.deliveryMode = .highQualityFormat

        let gate = OnceGate()
        let requestIDBox = RequestIDBox()
        let boxedAsset = SendableBox(value: asset)

        let result: Result<SendableBox<AVPlayerItem>, PreviewLoadError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let requestID = PHImageManager.default().requestPlayerItem(
                    forVideo: boxedAsset.value,
                    options: options
                ) { playerItem, info in
                    guard gate.tryEnter() else { return }

                    let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    if isCancelled {
                        continuation.resume(returning: .failure(.failed("Carga cancelada.")))
                        return
                    }

                    let isInCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                    let error = info?[PHImageErrorKey] as? Error

                    if isInCloud {
                        continuation.resume(returning: .failure(.cloudOnlyOrUnavailable))
                        return
                    }
                    if let playerItem {
                        continuation.resume(returning: .success(SendableBox(value: playerItem)))
                        return
                    }
                    continuation.resume(returning: .failure(PhotoKitErrorMapper.mapPreviewError(error, isInCloud: isInCloud)))
                }
                requestIDBox.store(requestID) { id in
                    PHImageManager.default().cancelImageRequest(id)
                }
            }
        } onCancel: {
            requestIDBox.cancel { id in
                PHImageManager.default().cancelImageRequest(id)
            }
        }

        switch result {
        case .success(let boxedItem):
            return boxedItem.value
        case .failure(let error):
            throw error
        }
    }

    private static func scaledTargetSize(
        pixelWidth: Int,
        pixelHeight: Int,
        maxDimension: CGFloat
    ) -> CGSize {
        guard pixelWidth > 0, pixelHeight > 0 else {
            return CGSize(width: maxDimension, height: maxDimension)
        }
        let width = CGFloat(pixelWidth)
        let height = CGFloat(pixelHeight)
        let longestSide = max(width, height)
        if longestSide <= maxDimension {
            return CGSize(width: width, height: height)
        }
        let scale = maxDimension / longestSide
        return CGSize(width: max(1, (width * scale).rounded()), height: max(1, (height * scale).rounded()))
    }
}
