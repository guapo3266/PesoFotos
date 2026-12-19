import Foundation
import PesoFotosCore
import Testing

@Suite("MediaQueryEngine")
struct QueryEngineTests {
    private let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeItem(
        id: String,
        kind: MediaKind = .photo,
        categories: Set<MediaCategoryFilter>,
        bytes: Int64,
        availability: LocalAvailability = .local,
        creationOffset: TimeInterval? = 0
    ) -> MediaAssetItem {
        MediaAssetItem(
            id: id,
            mediaKind: kind,
            categories: categories,
            localBytes: bytes,
            availability: availability,
            sizeMethod: kind == .video ? .avURLAssetTotalAllocated : .resourceStreamByteCount,
            measuredAt: baseDate,
            creationDate: creationOffset.map { baseDate.addingTimeInterval($0) }
        )
    }

    @Test func heavierThanKeepsOnlyLocalItemsStrictlyAboveThreshold() {
        let items: [MediaAssetItem] = [
            makeItem(id: "big", categories: [.all, .photos], bytes: 300),
            makeItem(id: "exact", categories: [.all, .photos], bytes: 200),
            makeItem(id: "small", categories: [.all, .photos], bytes: 50),
            makeItem(id: "partial", categories: [.all, .photos], bytes: 900, availability: .partialLocal),
            makeItem(id: "cloud", categories: [.all, .photos], bytes: 9_999, availability: .cloudOnly),
        ]

        let heavy = MediaQueryEngine.items(items, heavierThan: 200)

        #expect(heavy.map(\.id) == ["big", "partial"])
        #expect(MediaQueryEngine.items(items, heavierThan: 10_000).isEmpty)
    }

    @Test func computesExactStatsWithoutDoubleCountingOverlappingChips() {
        let items: [MediaAssetItem] = [
            makeItem(id: "v-prores", kind: .video, categories: [.all, .videos, .rawOrProRes], bytes: 500),
            makeItem(id: "p-raw-live", kind: .photo, categories: [.all, .photos, .livePhotos, .rawOrProRes], bytes: 200, availability: .partialLocal),
            makeItem(id: "p-shot", kind: .photo, categories: [.all, .photos, .screenshots], bytes: 50),
            makeItem(id: "p-cloud", kind: .photo, categories: [.all, .photos], bytes: 9_999, availability: .cloudOnly),
            makeItem(id: "p-err", kind: .photo, categories: [.all, .photos], bytes: 8_888, availability: .unverifiable),
        ]

        let stats = MediaQueryEngine.computeFilterStats(for: items)

        #expect(stats[.all] == FilterStats(count: 3, totalLocalBytes: 750))
        #expect(stats[.videos] == FilterStats(count: 1, totalLocalBytes: 500))
        #expect(stats[.photos] == FilterStats(count: 2, totalLocalBytes: 250))
        #expect(stats[.livePhotos] == FilterStats(count: 1, totalLocalBytes: 200))
        #expect(stats[.screenshots] == FilterStats(count: 1, totalLocalBytes: 50))
        #expect(stats[.rawOrProRes] == FilterStats(count: 2, totalLocalBytes: 700))
    }

    @Test func computesZeroStatsForEmptyInput() {
        let stats = MediaQueryEngine.computeFilterStats(for: [])
        #expect(stats.count == MediaCategoryFilter.allCases.count)
        for filter in MediaCategoryFilter.allCases {
            #expect(stats[filter] == FilterStats(count: 0, totalLocalBytes: 0))
        }
    }

    @Test func filtersOutNonLocalItemsAndClampsNegativeBytes() {
        let items: [MediaAssetItem] = [
            makeItem(id: "local", categories: [.all, .photos], bytes: -100),
            makeItem(id: "cloud", categories: [.all, .photos], bytes: 500, availability: .cloudOnly),
            makeItem(id: "err", categories: [.all, .photos], bytes: 500, availability: .unverifiable),
        ]

        let stats = MediaQueryEngine.computeFilterStats(for: items)
        #expect(stats[.all] == FilterStats(count: 1, totalLocalBytes: 0))

        let filtered = MediaQueryEngine.filterAndSort(items: items, filter: .photos, sort: .largestFirst)
        #expect(filtered.map(\.id) == ["local"])
    }

    @Test func sortsWithDeterministicTieBreakers() {
        let items: [MediaAssetItem] = [
            makeItem(id: "b", categories: [.all, .photos], bytes: 100, creationOffset: 10),
            makeItem(id: "a", categories: [.all, .photos], bytes: 100, creationOffset: 10),
            makeItem(id: "newer", categories: [.all, .photos], bytes: 100, creationOffset: 20),
            makeItem(id: "nil-date", categories: [.all, .photos], bytes: 100, creationOffset: nil),
            makeItem(id: "huge", categories: [.all, .photos], bytes: 300, creationOffset: 1),
            makeItem(id: "tiny", categories: [.all, .photos], bytes: 50, creationOffset: 99),
        ]

        #expect(
            MediaQueryEngine.filterAndSort(items: items, filter: .all, sort: .largestFirst).map(\.id)
                == ["huge", "newer", "a", "b", "nil-date", "tiny"]
        )
        #expect(
            MediaQueryEngine.filterAndSort(items: items, filter: .all, sort: .smallestFirst).map(\.id)
                == ["tiny", "newer", "a", "b", "nil-date", "huge"]
        )
        #expect(
            MediaQueryEngine.filterAndSort(items: items, filter: .all, sort: .newestFirst).map(\.id)
                == ["tiny", "newer", "a", "b", "huge", "nil-date"]
        )
        #expect(
            MediaQueryEngine.filterAndSort(items: items, filter: .all, sort: .oldestFirst).map(\.id)
                == ["huge", "a", "b", "newer", "tiny", "nil-date"]
        )
    }

    @Test func filtersSpecificCategory() {
        let items: [MediaAssetItem] = [
            makeItem(id: "v1", kind: .video, categories: [.all, .videos, .rawOrProRes], bytes: 300),
            makeItem(id: "p1", kind: .photo, categories: [.all, .photos], bytes: 200),
            makeItem(id: "p2", kind: .photo, categories: [.all, .photos, .rawOrProRes], bytes: 400),
        ]

        let rawOrProRes = MediaQueryEngine.filterAndSort(items: items, filter: .rawOrProRes, sort: .largestFirst)
        #expect(rawOrProRes.map(\.id) == ["p2", "v1"])
    }
}
