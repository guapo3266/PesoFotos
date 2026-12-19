import AVFoundation
import CoreGraphics
import UIKit

enum PreviewLoadError: Error, Sendable, Equatable {
    case cloudOnlyOrUnavailable
    case assetNotFound
    case failed(String)
}

@MainActor
protocol ThumbnailProviding: AnyObject {
    func thumbnail(for assetID: String, targetPixelSize: CGSize) async -> UIImage?
    func startCaching(assetIDs: [String], targetPixelSize: CGSize)
    func stopCaching(assetIDs: [String], targetPixelSize: CGSize)
    func stopCachingAll()
}

@MainActor
protocol PreviewMediaProviding: AnyObject {
    func loadLocalImage(for assetID: String, maxPixelDimension: CGFloat) async throws(PreviewLoadError) -> UIImage
    func loadLocalPlayerItem(for assetID: String) async throws(PreviewLoadError) -> AVPlayerItem
}

@MainActor
protocol LimitedLibraryPickerPresenting: AnyObject {
    func presentLimitedLibraryPicker() async -> [String]
}
