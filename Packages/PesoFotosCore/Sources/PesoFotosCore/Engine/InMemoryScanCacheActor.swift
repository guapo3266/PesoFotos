import Foundation

public actor InMemoryScanCacheActor: AssetScanCaching {
    private var storage: [String: CachedAssetRecord]

    public init(initialRecords: [String: CachedAssetRecord] = [:]) {
        self.storage = initialRecords
    }

    public func loadAll() async throws -> [String: CachedAssetRecord] {
        storage
    }

    public func upsert(_ records: [CachedAssetRecord]) async throws {
        for record in records {
            storage[record.id] = record
        }
    }

    public func delete(ids: Set<String>) async throws {
        for id in ids {
            storage.removeValue(forKey: id)
        }
    }

    public func clear() async throws {
        storage.removeAll()
    }
}
