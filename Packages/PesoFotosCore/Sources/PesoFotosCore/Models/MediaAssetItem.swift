import Foundation

public struct ResourceDescriptor: Sendable, Codable, Hashable {
    public let typeRawValue: Int
    public let typeLabel: String
    public let filename: String?
    public let utIdentifier: String
    public let conformsToRAW: Bool
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(
        typeRawValue: Int,
        typeLabel: String,
        filename: String?,
        utIdentifier: String,
        conformsToRAW: Bool,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0
    ) {
        self.typeRawValue = typeRawValue
        self.typeLabel = typeLabel
        self.filename = filename
        self.utIdentifier = utIdentifier
        self.conformsToRAW = conformsToRAW
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public struct RawAssetDescriptor: Sendable, Identifiable, Hashable {
    public let id: String
    public let mediaKind: MediaKind
    public let isLivePhoto: Bool
    public let isScreenshot: Bool
    public let isHighFrameRate: Bool
    public let isTimelapse: Bool
    public let isCinematic: Bool
    public let hasAdjustments: Bool
    public let isFavorite: Bool
    public let originalChoiceIsRAW: Bool
    public let creationDate: Date?
    public let modificationDate: Date?
    public let duration: TimeInterval
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let resources: [ResourceDescriptor]

    public init(
        id: String,
        mediaKind: MediaKind,
        isLivePhoto: Bool = false,
        isScreenshot: Bool = false,
        isHighFrameRate: Bool = false,
        isTimelapse: Bool = false,
        isCinematic: Bool = false,
        hasAdjustments: Bool = false,
        isFavorite: Bool = false,
        originalChoiceIsRAW: Bool = false,
        creationDate: Date? = nil,
        modificationDate: Date? = nil,
        duration: TimeInterval = 0,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        resources: [ResourceDescriptor] = []
    ) {
        self.id = id
        self.mediaKind = mediaKind
        self.isLivePhoto = isLivePhoto
        self.isScreenshot = isScreenshot
        self.isHighFrameRate = isHighFrameRate
        self.isTimelapse = isTimelapse
        self.isCinematic = isCinematic
        self.hasAdjustments = hasAdjustments
        self.isFavorite = isFavorite
        self.originalChoiceIsRAW = originalChoiceIsRAW
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.duration = duration
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.resources = resources
    }

    /// Deterministic order-independent signature derived from resource metadata.
    /// When `resources` is empty (fast enumeration without `PHAssetResource` XPC calls),
    /// falls back to a lightweight `v2|` metadata signature from `PHAsset` fields.
    /// Deliberately excludes `PHAssetResource.dataSize` (not used in v1).
    public var resourceSignature: String {
        if resources.isEmpty {
            let durationMs = duration.isFinite ? Int((duration * 1000).rounded()) : 0
            return "v2|\(mediaKind.rawValue)|\(pixelWidth)x\(pixelHeight)|\(durationMs)|\(hasAdjustments ? 1 : 0)|\(isLivePhoto ? 1 : 0)|\(originalChoiceIsRAW ? 1 : 0)"
        }
        return Self.computeResourceSignature(for: resources)
    }

    public static func computeResourceSignature(for resources: [ResourceDescriptor]) -> String {
        let entries = resources.map { resource in
            let filenameToken = resource.filename.map { "1:\($0.utf8.count):\($0)" } ?? "0:"
            let utiToken = "\(resource.utIdentifier.utf8.count):\(resource.utIdentifier)"
            return "\(resource.typeRawValue),\(filenameToken),\(utiToken),\(resource.pixelWidth)x\(resource.pixelHeight)"
        }
        return "v1|" + entries.sorted().joined(separator: "|")
    }
}

public struct ResourceSizeBreakdown: Sendable, Codable, Hashable {
    public let typeLabel: String
    public let filename: String?
    public let utIdentifier: String
    public let localBytes: Int64
    public let availability: LocalAvailability
    public let method: LocalSizeMethod

    public init(
        typeLabel: String,
        filename: String?,
        utIdentifier: String,
        localBytes: Int64,
        availability: LocalAvailability,
        method: LocalSizeMethod
    ) {
        self.typeLabel = typeLabel
        self.filename = filename
        self.utIdentifier = utIdentifier
        self.localBytes = localBytes
        self.availability = availability
        self.method = method
    }
}

public struct MediaAssetItem: Sendable, Identifiable, Hashable, Codable {
    public let id: String
    public let mediaKind: MediaKind
    public let categories: Set<MediaCategoryFilter>
    public let localBytes: Int64
    public let availability: LocalAvailability
    public let sizeMethod: LocalSizeMethod
    public let isFromCache: Bool
    public let measuredAt: Date
    public let resourceBreakdown: [ResourceSizeBreakdown]
    public let creationDate: Date?
    public let modificationDate: Date?
    public let duration: TimeInterval
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let filename: String?
    public let videoCodecFourCC: String?
    public let codecDisplayName: String?
    public let isProRes: Bool
    public let isRAW: Bool
    public let hasAdjustments: Bool
    public let isFavorite: Bool

    public init(
        id: String,
        mediaKind: MediaKind,
        categories: Set<MediaCategoryFilter>,
        localBytes: Int64,
        availability: LocalAvailability,
        sizeMethod: LocalSizeMethod,
        isFromCache: Bool = false,
        measuredAt: Date,
        resourceBreakdown: [ResourceSizeBreakdown] = [],
        creationDate: Date? = nil,
        modificationDate: Date? = nil,
        duration: TimeInterval = 0,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        filename: String? = nil,
        videoCodecFourCC: String? = nil,
        codecDisplayName: String? = nil,
        isProRes: Bool = false,
        isRAW: Bool = false,
        hasAdjustments: Bool = false,
        isFavorite: Bool = false
    ) {
        self.id = id
        self.mediaKind = mediaKind
        self.categories = categories
        self.localBytes = localBytes
        self.availability = availability
        self.sizeMethod = sizeMethod
        self.isFromCache = isFromCache
        self.measuredAt = measuredAt
        self.resourceBreakdown = resourceBreakdown
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.duration = duration
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.filename = filename
        self.videoCodecFourCC = videoCodecFourCC
        self.codecDisplayName = codecDisplayName
        self.isProRes = isProRes
        self.isRAW = isRAW
        self.hasAdjustments = hasAdjustments
        self.isFavorite = isFavorite
    }

    public func withCacheFlag(_ isFromCache: Bool) -> MediaAssetItem {
        guard self.isFromCache != isFromCache else { return self }
        return MediaAssetItem(
            id: id,
            mediaKind: mediaKind,
            categories: categories,
            localBytes: localBytes,
            availability: availability,
            sizeMethod: sizeMethod,
            isFromCache: isFromCache,
            measuredAt: measuredAt,
            resourceBreakdown: resourceBreakdown,
            creationDate: creationDate,
            modificationDate: modificationDate,
            duration: duration,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            filename: filename,
            videoCodecFourCC: videoCodecFourCC,
            codecDisplayName: codecDisplayName,
            isProRes: isProRes,
            isRAW: isRAW,
            hasAdjustments: hasAdjustments,
            isFavorite: isFavorite
        )
    }

    public static func codecDisplayName(forFourCC fourCC: String?) -> String? {
        guard let raw = fourCC?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        switch raw {
        case "ap4x": return "ProRes 4444 XQ"
        case "ap4h": return "ProRes 4444"
        case "apch": return "ProRes 422 HQ"
        case "apcn": return "ProRes 422"
        case "apcs": return "ProRes 422 LT"
        case "apco": return "ProRes 422 Proxy"
        case "aprh": return "ProRes RAW HQ"
        case "aprn": return "ProRes RAW"
        case "hvc1", "hev1": return "HEVC"
        case "avc1": return "H.264"
        default: return raw
        }
    }
}
