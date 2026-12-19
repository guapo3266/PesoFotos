import Foundation

public protocol AssetScanCaching: Sendable {
    func loadAll() async throws -> [String: CachedAssetRecord]
    func upsert(_ records: [CachedAssetRecord]) async throws
    func delete(ids: Set<String>) async throws
    func clear() async throws

    /// Change token of the last scan that completed over the whole library. Must be stored next to
    /// the records so both are lost (or kept) together.
    func loadAnchor() async -> ScanAnchor?
    func saveAnchor(_ anchor: ScanAnchor?) async
}

extension AssetScanCaching {
    public func loadAnchor() async -> ScanAnchor? { nil }
    public func saveAnchor(_ anchor: ScanAnchor?) async {}
}
