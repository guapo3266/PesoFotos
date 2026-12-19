import Foundation

public struct DefaultAssetClassifier: AssetClassifying, Sendable {
    public init() {}

    public func classify(
        descriptor: RawAssetDescriptor,
        measurement: AssetMeasurementResult
    ) -> Set<MediaCategoryFilter> {
        var categories: Set<MediaCategoryFilter> = [.all]

        switch descriptor.mediaKind {
        case .video:
            categories.insert(.videos)
        case .photo:
            categories.insert(.photos)
        }

        if descriptor.isLivePhoto {
            categories.insert(.livePhotos)
        }

        if descriptor.isScreenshot {
            categories.insert(.screenshots)
        }

        if Self.isRawOrProRes(descriptor: descriptor, measurement: measurement) {
            categories.insert(.rawOrProRes)
        }

        return categories
    }

    public static func isRawOrProRes(
        descriptor: RawAssetDescriptor,
        measurement: AssetMeasurementResult
    ) -> Bool {
        measurement.isProRes || isRAW(descriptor: descriptor, measurement: measurement)
    }

    /// Detects RAW photos via `originalResourceChoice` or any resource conforming to a RAW UTI
    /// (covers RAW+HEIC pairs stored in `.photo` or `.alternatePhoto`).
    public static func isRAW(descriptor: RawAssetDescriptor) -> Bool {
        descriptor.originalChoiceIsRAW || descriptor.resources.contains(where: \.conformsToRAW)
    }

    /// Detects RAW photos using both enumeration-time descriptor metadata and lazy measurement-time resources.
    public static func isRAW(
        descriptor: RawAssetDescriptor,
        measurement: AssetMeasurementResult
    ) -> Bool {
        isRAW(descriptor: descriptor)
            || measurement.isRAW
            || measurement.resources.contains(where: \.conformsToRAW)
    }
}
