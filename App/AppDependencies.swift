import AVFoundation
import Foundation
import PesoFotosCore
import SwiftUI
import UIKit

@MainActor
struct AppDependencies {
    let library: any PhotoLibraryProviding
    let scanner: MediaScannerActor
    let thumbnails: any ThumbnailProviding
    let previewMedia: any PreviewMediaProviding
    let limitedPickerPresenter: any LimitedLibraryPickerPresenting
    let diagnostics: ScanDiagnosticsRunner?

    @MainActor
    static func live() -> AppDependencies {
        let libraryAdapter = PhotoKitLibraryAdapter()
        let measurer = PhotoKitSizeMeasurer(libraryAdapter: libraryAdapter)
        let cache: any AssetScanCaching
        let databaseURL = SQLiteScanCacheActor.defaultDatabaseURL()
        SQLiteScanCacheActor.migrateLegacyDatabaseIfNeeded(to: databaseURL)
        if let sqliteCache = try? SQLiteScanCacheActor(databaseURL: databaseURL) {
            cache = sqliteCache
        } else {
            cache = InMemoryScanCacheActor()
        }
        // Metadata measurement takes ~1 ms per photo, so the UI batch must be time-driven:
        // emitting every 25 items would re-sort the whole catalog on the main thread dozens of times per second.
        let fastPath = PhotoKitSizeMeasurer.usesMetadataFastPath
        let scanner = MediaScannerActor(
            library: libraryAdapter,
            measurer: measurer,
            cache: cache,
            videoConcurrency: 4,
            // Photos answers `assetResources(for:)` one request at a time (measured: 376/s with 1 in flight,
            // 390/s with 16), so extra concurrency only parks cooperative threads in XPC waits.
            photoConcurrency: fastPath ? 2 : 3,
            batchItemThreshold: fastPath ? 500 : 25,
            batchInterval: .milliseconds(fastPath ? 300 : 200)
        )
        let thumbnails = ThumbnailService(libraryAdapter: libraryAdapter)
        let previewMedia = PreviewMediaService(libraryAdapter: libraryAdapter)
        let limitedPickerPresenter = LimitedLibraryPickerPresenter()
        let diagnostics = ScanDiagnosticsRunner(adapter: libraryAdapter, measurer: measurer, cache: cache)

        return AppDependencies(
            library: libraryAdapter,
            scanner: scanner,
            thumbnails: thumbnails,
            previewMedia: previewMedia,
            limitedPickerPresenter: limitedPickerPresenter,
            diagnostics: diagnostics
        )
    }

    @MainActor
    static func preview(items: [MediaAssetItem] = SamplePreviewData.items) -> AppDependencies {
        let library = PreviewPhotoLibraryStub(items: items)
        let measurer = PreviewSizeMeasurerStub(items: items)
        let cache = InMemoryScanCacheActor()
        let scanner = MediaScannerActor(
            library: library,
            measurer: measurer,
            cache: cache,
            batchItemThreshold: 10,
            batchInterval: .milliseconds(50)
        )
        return AppDependencies(
            library: library,
            scanner: scanner,
            thumbnails: NoopThumbnailProvider(),
            previewMedia: NoopPreviewMediaProvider(),
            limitedPickerPresenter: NoopLimitedLibraryPickerPresenter(),
            diagnostics: nil
        )
    }
}

private struct ThumbnailProviderKey: EnvironmentKey {
    static let defaultValue: (any ThumbnailProviding)? = nil
}

private struct ScanDiagnosticsKey: EnvironmentKey {
    static let defaultValue: ScanDiagnosticsRunner? = nil
}

extension EnvironmentValues {
    var thumbnailProvider: (any ThumbnailProviding)? {
        get { self[ThumbnailProviderKey.self] }
        set { self[ThumbnailProviderKey.self] = newValue }
    }

    var scanDiagnostics: ScanDiagnosticsRunner? {
        get { self[ScanDiagnosticsKey.self] }
        set { self[ScanDiagnosticsKey.self] = newValue }
    }
}

nonisolated enum MediaFormatting {
    static func bytes(_ value: Int64) -> String {
        let clamped = max(Int64(0), value)
        return clamped.formatted(ByteCountFormatStyle(style: .file))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(seconds.rounded()))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// Scan time: "2,4 s" under a minute, "1 min 12 s" above.
    static func elapsed(_ seconds: TimeInterval) -> String {
        let clamped = seconds.isFinite ? max(0, seconds) : 0
        if clamped < 60 {
            return "\(clamped.formatted(.number.precision(.fractionLength(1)))) s"
        }
        let total = Int(clamped.rounded())
        return "\(total / 60) min \(total % 60) s"
    }

    static func resolution(width: Int, height: Int) -> String? {
        guard width > 0, height > 0 else { return nil }
        return "\(width) × \(height)"
    }

    static func shortDate(_ date: Date?) -> String? {
        guard let date else { return nil }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    static func fullDate(_ date: Date?) -> String? {
        guard let date else { return nil }
        return date.formatted(date: .long, time: .shortened)
    }

    static func filterTitle(_ filter: MediaCategoryFilter) -> String {
        switch filter {
        case .all:
            return String(localized: "filter.all")
        case .videos:
            return String(localized: "filter.videos")
        case .photos:
            return String(localized: "filter.photos")
        case .livePhotos:
            return String(localized: "filter.livePhotos")
        case .screenshots:
            return String(localized: "filter.screenshots")
        case .rawOrProRes:
            return String(localized: "filter.rawOrProRes")
        }
    }

    static func sortTitle(_ sort: SortOption) -> String {
        switch sort {
        case .largestFirst:
            return String(localized: "sort.largestFirst")
        case .smallestFirst:
            return String(localized: "sort.smallestFirst")
        case .newestFirst:
            return String(localized: "sort.newestFirst")
        case .oldestFirst:
            return String(localized: "sort.oldestFirst")
        }
    }
}

nonisolated enum SamplePreviewData {
    static let items: [MediaAssetItem] = [
        MediaAssetItem(
            id: "preview-video-prores",
            mediaKind: .video,
            categories: [.all, .videos, .rawOrProRes],
            localBytes: 4_820_000_000,
            availability: .local,
            sizeMethod: .avURLAssetTotalAllocated,
            measuredAt: Date(),
            resourceBreakdown: [
                ResourceSizeBreakdown(
                    typeLabel: "video",
                    filename: "IMG_4821.MOV",
                    utIdentifier: "com.apple.quicktime-movie",
                    localBytes: 4_820_000_000,
                    availability: .local,
                    method: .avURLAssetTotalAllocated
                )
            ],
            creationDate: Date().addingTimeInterval(-86_400 * 3),
            duration: 92,
            pixelWidth: 3840,
            pixelHeight: 2160,
            filename: "IMG_4821.MOV",
            videoCodecFourCC: "apch",
            codecDisplayName: "ProRes 422 HQ",
            isProRes: true
        ),
        MediaAssetItem(
            id: "preview-live-photo",
            mediaKind: .photo,
            categories: [.all, .photos, .livePhotos],
            localBytes: 12_400_000,
            availability: .partialLocal,
            sizeMethod: .resourceStreamByteCount,
            isFromCache: true,
            measuredAt: Date().addingTimeInterval(-3600 * 5),
            resourceBreakdown: [
                ResourceSizeBreakdown(
                    typeLabel: "photo",
                    filename: "IMG_4800.HEIC",
                    utIdentifier: "public.heic",
                    localBytes: 5_200_000,
                    availability: .local,
                    method: .resourceStreamByteCount
                ),
                ResourceSizeBreakdown(
                    typeLabel: "pairedVideo",
                    filename: "IMG_4800.MOV",
                    utIdentifier: "com.apple.quicktime-movie",
                    localBytes: 7_200_000,
                    availability: .local,
                    method: .resourceStreamByteCount
                )
            ],
            creationDate: Date().addingTimeInterval(-86_400 * 8),
            pixelWidth: 4032,
            pixelHeight: 3024,
            filename: "IMG_4800.HEIC"
        ),
        MediaAssetItem(
            id: "preview-raw-photo",
            mediaKind: .photo,
            categories: [.all, .photos, .rawOrProRes],
            localBytes: 74_300_000,
            availability: .local,
            sizeMethod: .resourceStreamByteCount,
            measuredAt: Date(),
            creationDate: Date().addingTimeInterval(-86_400 * 14),
            pixelWidth: 8064,
            pixelHeight: 6048,
            filename: "IMG_4710.DNG",
            isRAW: true
        )
    ]
}

@MainActor
private final class NoopThumbnailProvider: ThumbnailProviding {
    func thumbnail(for assetID: String, targetPixelSize: CGSize) async -> UIImage? { nil }
    func startCaching(assetIDs: [String], targetPixelSize: CGSize) {}
    func stopCaching(assetIDs: [String], targetPixelSize: CGSize) {}
    func stopCachingAll() {}
}

@MainActor
private final class NoopPreviewMediaProvider: PreviewMediaProviding {
    func loadLocalImage(for assetID: String, maxPixelDimension: CGFloat) async throws(PreviewLoadError) -> UIImage {
        throw .cloudOnlyOrUnavailable
    }

    func loadLocalPlayerItem(for assetID: String) async throws(PreviewLoadError) -> AVPlayerItem {
        throw .cloudOnlyOrUnavailable
    }
}

@MainActor
private final class NoopLimitedLibraryPickerPresenter: LimitedLibraryPickerPresenting {
    func presentLimitedLibraryPicker() async -> [String] { [] }
}

nonisolated private struct PreviewPhotoLibraryStub: PhotoLibraryProviding {
    let items: [MediaAssetItem]

    func authorizationStatus() -> PhotoAuthorizationState { .authorized }
    func requestAuthorization() async -> PhotoAuthorizationState { .authorized }

    func fetchAssetDescriptors() async throws -> [RawAssetDescriptor] {
        items.map { item in
            RawAssetDescriptor(
                id: item.id,
                mediaKind: item.mediaKind,
                isLivePhoto: item.categories.contains(.livePhotos),
                isScreenshot: item.categories.contains(.screenshots),
                hasAdjustments: item.hasAdjustments,
                isFavorite: item.isFavorite,
                originalChoiceIsRAW: item.isRAW,
                creationDate: item.creationDate,
                modificationDate: item.modificationDate,
                duration: item.duration,
                pixelWidth: item.pixelWidth,
                pixelHeight: item.pixelHeight,
                resources: item.resourceBreakdown.enumerated().map { idx, part in
                    ResourceDescriptor(
                        typeRawValue: idx + 1,
                        typeLabel: part.typeLabel,
                        filename: part.filename,
                        utIdentifier: part.utIdentifier,
                        conformsToRAW: item.isRAW
                    )
                }
            )
        }
    }

    func deleteAssets(localIdentifiers: [String]) async -> BatchDeleteResult {
        BatchDeleteResult(deletedIDs: localIdentifiers)
    }

    func libraryChanges() -> AsyncStream<PhotoLibraryChangeEvent> {
        AsyncStream { continuation in continuation.finish() }
    }
}

nonisolated private struct PreviewSizeMeasurerStub: AssetSizeMeasuring {
    let itemsByID: [String: MediaAssetItem]

    init(items: [MediaAssetItem]) {
        self.itemsByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    }

    func measure(descriptor: RawAssetDescriptor) async -> AssetMeasurementResult {
        guard let item = itemsByID[descriptor.id] else {
            return AssetMeasurementResult(
                availability: .cloudOnly,
                totalLocalBytes: 0,
                primaryMethod: .resourceStreamByteCount
            )
        }
        return AssetMeasurementResult(
            availability: item.availability,
            totalLocalBytes: item.localBytes,
            primaryMethod: item.sizeMethod,
            breakdown: item.resourceBreakdown,
            videoCodecFourCC: item.videoCodecFourCC,
            codecDisplayName: item.codecDisplayName,
            isProRes: item.isProRes
        )
    }
}
