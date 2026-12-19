import Foundation

public protocol AssetScanCaching: Sendable {
    func loadAll() async throws -> [String: CachedAssetRecord]
    func upsert(_ records: [CachedAssetRecord]) async throws
    func delete(ids: Set<String>) async throws
    func clear() async throws
}
