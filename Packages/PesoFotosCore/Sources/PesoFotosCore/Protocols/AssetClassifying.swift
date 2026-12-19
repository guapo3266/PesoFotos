import Foundation

public protocol AssetClassifying: Sendable {
    func classify(
        descriptor: RawAssetDescriptor,
        measurement: AssetMeasurementResult
    ) -> Set<MediaCategoryFilter>
}
