import CoreGraphics
import Foundation
import Photos
import UIKit
import os

nonisolated private final class NotificationObserverToken: @unchecked Sendable {
    private let token: NSObjectProtocol

    init(token: NSObjectProtocol) {
        self.token = token
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}

@MainActor
final class ThumbnailService: ThumbnailProviding {
    private let libraryAdapter: PhotoKitLibraryAdapter
    private let imageManager = PHCachingImageManager()
    private let memoryWarningObserver: NotificationObserverToken

    init(libraryAdapter: PhotoKitLibraryAdapter) {
        self.libraryAdapter = libraryAdapter
        imageManager.allowsCachingHighQualityImages = false

        let boxedManager = SendableBox(value: imageManager)
        let token = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            boxedManager.value.stopCachingImagesForAllAssets()
        }
        self.memoryWarningObserver = NotificationObserverToken(token: token)
    }

    func thumbnail(for assetID: String, targetPixelSize: CGSize) async -> UIImage? {
        guard !Task.isCancelled,
              targetPixelSize.width > 0,
              targetPixelSize.height > 0,
              let asset = libraryAdapter.asset(for: assetID) else {
            return nil
        }

        let options = Self.makeThumbnailOptions()
        let gate = OnceGate()
        let requestIDBox = RequestIDBox()
        let boxedManager = SendableBox(value: imageManager)
        let boxedAsset = SendableBox(value: asset)

        return await withTaskCancellationHandler {
            let boxedImage: SendableBox<UIImage>? = await withCheckedContinuation { continuation in
                let requestID = boxedManager.value.requestImage(
                    for: boxedAsset.value,
                    targetSize: targetPixelSize,
                    contentMode: .aspectFill,
                    options: options
                ) { image, info in
                    let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    let error = info?[PHImageErrorKey] as? Error

                    if isDegraded && !isCancelled && error == nil {
                        return
                    }
                    guard gate.tryEnter() else { return }

                    if isCancelled {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(returning: image.map { SendableBox(value: $0) })
                    }
                }
                requestIDBox.store(requestID) { id in
                    boxedManager.value.cancelImageRequest(id)
                }
            }
            return boxedImage?.value
        } onCancel: {
            requestIDBox.cancel { id in
                boxedManager.value.cancelImageRequest(id)
            }
        }
    }

    func startCaching(assetIDs: [String], targetPixelSize: CGSize) {
        guard targetPixelSize.width > 0, targetPixelSize.height > 0 else { return }
        let assets = libraryAdapter.assets(for: assetIDs)
        guard !assets.isEmpty else { return }
        imageManager.startCachingImages(
            for: assets,
            targetSize: targetPixelSize,
            contentMode: .aspectFill,
            options: Self.makeThumbnailOptions()
        )
    }

    func stopCaching(assetIDs: [String], targetPixelSize: CGSize) {
        guard targetPixelSize.width > 0, targetPixelSize.height > 0 else { return }
        let assets = libraryAdapter.assets(for: assetIDs)
        guard !assets.isEmpty else { return }
        imageManager.stopCachingImages(
            for: assets,
            targetSize: targetPixelSize,
            contentMode: .aspectFill,
            options: Self.makeThumbnailOptions()
        )
    }

    func stopCachingAll() {
        _ = memoryWarningObserver
        imageManager.stopCachingImagesForAllAssets()
    }

    private static func makeThumbnailOptions() -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        return options
    }
}
