import Foundation

public protocol AssetSizeMeasuring: Sendable {
    func measure(descriptor: RawAssetDescriptor) async -> AssetMeasurementResult
}
