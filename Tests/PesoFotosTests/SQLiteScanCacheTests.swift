import Foundation
import PesoFotosCore
import Testing
@testable import PesoFotos

@Suite("SQLiteScanCacheActor")
struct SQLiteScanCacheTests {
    private func makeTempDatabaseURL() -> (directory: URL, databaseURL: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pesofotos-sqlite-tests-\(UUID().uuidString)", isDirectory: true)
        let databaseURL = directory.appendingPathComponent("scan_cache.sqlite", isDirectory: false)
        return (directory, databaseURL)
    }

    private func makeVideoItem(
        id: String,
        localBytes: Int64,
        measuredAt: Date,
        modificationDate: Date?
    ) -> MediaAssetItem {
        MediaAssetItem(
            id: id,
            mediaKind: .video,
            categories: [.all, .videos, .rawOrProRes],
            localBytes: localBytes,
            availability: .local,
            sizeMethod: .avURLAssetTotalAllocated,
            isFromCache: false,
            measuredAt: measuredAt,
            resourceBreakdown: [
                ResourceSizeBreakdown(
                    typeLabel: "video",
                    filename: "IMG_0001.MOV",
                    utIdentifier: "com.apple.quicktime-movie",
                    localBytes: localBytes,
                    availability: .local,
                    method: .avURLAssetTotalAllocated
                )
            ],
            creationDate: modificationDate,
            modificationDate: modificationDate,
            duration: 12.5,
            pixelWidth: 3840,
            pixelHeight: 2160,
            filename: "IMG_0001.MOV",
            videoCodecFourCC: "apch",
            codecDisplayName: "ProRes 422 HQ",
            isProRes: true,
            isRAW: false,
            hasAdjustments: false,
            isFavorite: true
        )
    }

    @Test("Persists local and cloudOnly records across actor reopen")
    func persistsAcrossReopen() async throws {
        let (directory, databaseURL) = makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let measuredAt = Date(timeIntervalSince1970: 1_760_000_000)
        let modifiedAt = Date(timeIntervalSince1970: 1_759_999_000)
        let localItem = makeVideoItem(
            id: "video-1",
            localBytes: 512_000_000,
            measuredAt: measuredAt,
            modificationDate: modifiedAt
        )
        let localRecord = CachedAssetRecord(
            id: "video-1",
            modificationDate: modifiedAt,
            resourceSignature: "v1|video",
            measuredAt: measuredAt,
            item: localItem,
            availability: .local
        )
        let cloudRecord = CachedAssetRecord(
            id: "cloud-1",
            modificationDate: nil,
            resourceSignature: "v1|photo",
            measuredAt: measuredAt,
            item: nil,
            availability: .cloudOnly
        )

        do {
            let cache = try SQLiteScanCacheActor(databaseURL: databaseURL)
            try await cache.upsert([localRecord, cloudRecord])
        }

        let reopened = try SQLiteScanCacheActor(databaseURL: databaseURL)
        let loaded = try await reopened.loadAll()

        #expect(loaded.count == 2)
        #expect(loaded["video-1"] == localRecord)
        #expect(loaded["cloud-1"] == cloudRecord)
        #expect(loaded["cloud-1"]?.item == nil)
        #expect(loaded["cloud-1"]?.modificationDate == nil)
    }

    @Test("Batch upsert overwrites existing record for the same ID")
    func upsertOverwritesExistingRecord() async throws {
        let (directory, databaseURL) = makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let cache = try SQLiteScanCacheActor(databaseURL: databaseURL)
        let t1 = Date(timeIntervalSince1970: 1_760_000_100)
        let t2 = Date(timeIntervalSince1970: 1_760_000_200)

        let original = CachedAssetRecord(
            id: "asset-1",
            modificationDate: t1,
            resourceSignature: "v1|orig",
            measuredAt: t1,
            item: makeVideoItem(id: "asset-1", localBytes: 100, measuredAt: t1, modificationDate: t1),
            availability: .local
        )
        let evicted = CachedAssetRecord(
            id: "asset-1",
            modificationDate: t1,
            resourceSignature: "v1|orig",
            measuredAt: t2,
            item: nil,
            availability: .cloudOnly
        )

        try await cache.upsert([original])
        try await cache.upsert([evicted])

        let loaded = try await cache.loadAll()
        #expect(loaded.count == 1)
        #expect(loaded["asset-1"] == evicted)
        #expect(loaded["asset-1"]?.item == nil)
    }

    @Test("Deletes only requested IDs and ignores missing IDs")
    func deletesTargetedIDs() async throws {
        let (directory, databaseURL) = makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let cache = try SQLiteScanCacheActor(databaseURL: databaseURL)
        let now = Date(timeIntervalSince1970: 1_760_000_300)

        let records = ["a", "b", "c"].map { id in
            CachedAssetRecord(
                id: id,
                modificationDate: now,
                resourceSignature: "v1|\(id)",
                measuredAt: now,
                item: nil,
                availability: .cloudOnly
            )
        }
        try await cache.upsert(records)
        try await cache.delete(ids: [])
        try await cache.delete(ids: ["b", "missing"])

        let loaded = try await cache.loadAll()
        #expect(Set(loaded.keys) == Set(["a", "c"]))
    }

    @Test("Clear removes all rows and keeps cache reusable")
    func clearAndReuse() async throws {
        let (directory, databaseURL) = makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let cache = try SQLiteScanCacheActor(databaseURL: databaseURL)
        let now = Date(timeIntervalSince1970: 1_760_000_400)
        let record = CachedAssetRecord(
            id: "keep-after-reinsert",
            modificationDate: now,
            resourceSignature: "v1|x",
            measuredAt: now,
            item: makeVideoItem(id: "keep-after-reinsert", localBytes: 42, measuredAt: now, modificationDate: now),
            availability: .local
        )

        try await cache.upsert([record])
        try await cache.clear()
        #expect(try await cache.loadAll().isEmpty)

        try await cache.upsert([record])
        #expect(try await cache.loadAll()["keep-after-reinsert"] == record)
    }

    @Test("Loads every record when decoding spans several parallel chunks")
    func loadsAllRecordsAcrossParallelChunks() async throws {
        let (directory, databaseURL) = makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let measuredAt = Date(timeIntervalSince1970: 1_760_000_000)
        let totalRecords = 1_337
        let records: [CachedAssetRecord] = (0..<totalRecords).map { index in
            let id = "asset-\(index)"
            if index.isMultiple(of: 5) {
                return CachedAssetRecord(
                    id: id,
                    modificationDate: nil,
                    resourceSignature: "v1|photo",
                    measuredAt: measuredAt,
                    item: nil,
                    availability: .cloudOnly
                )
            }
            return CachedAssetRecord(
                id: id,
                modificationDate: measuredAt,
                resourceSignature: "v1|video",
                measuredAt: measuredAt,
                item: makeVideoItem(
                    id: id,
                    localBytes: Int64(index + 1) * 1_000,
                    measuredAt: measuredAt,
                    modificationDate: measuredAt
                ),
                availability: .local
            )
        }

        let cache = try SQLiteScanCacheActor(databaseURL: databaseURL)
        try await cache.upsert(records)

        let loaded = try await cache.loadAll()
        #expect(loaded.count == totalRecords)
        for record in records {
            #expect(loaded[record.id] == record)
        }
    }

    @Test("Scan anchor survives reopening, can be cleared, and clear() drops it")
    func persistsScanAnchor() async throws {
        let (directory, databaseURL) = makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let anchor = ScanAnchor(token: Data([0x01, 0x02, 0x03]), scope: .allMedia)
        do {
            let cache = try SQLiteScanCacheActor(databaseURL: databaseURL)
            #expect(await cache.loadAnchor() == nil)
            await cache.saveAnchor(anchor)
        }

        let reopened = try SQLiteScanCacheActor(databaseURL: databaseURL)
        #expect(await reopened.loadAnchor() == anchor)

        await reopened.saveAnchor(nil)
        #expect(await reopened.loadAnchor() == nil)

        await reopened.saveAnchor(anchor)
        try await reopened.clear()
        #expect(await reopened.loadAnchor() == nil)
    }

    @Test("Default database URL targets scan_cache.sqlite")
    func defaultDatabaseURLShape() {
        let url = SQLiteScanCacheActor.defaultDatabaseURL()
        #expect(url.lastPathComponent == "scan_cache.sqlite")
        #expect(url.deletingLastPathComponent().lastPathComponent == "PesoFotos")
    }
}
