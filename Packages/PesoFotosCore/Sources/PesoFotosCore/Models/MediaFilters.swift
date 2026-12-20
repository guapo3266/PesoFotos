import Foundation

public enum PhotoAuthorizationState: String, Sendable, Codable, Equatable, Hashable {
    case notDetermined
    case authorized
    case limited
    case denied
    case restricted
}

public enum MediaKind: String, Sendable, Codable, Hashable {
    case photo
    case video
}

public enum MediaCategoryFilter: String, Sendable, Codable, CaseIterable, Identifiable, Hashable {
    case all
    case videos
    case photos
    case livePhotos
    case screenshots
    case rawOrProRes

    public var id: String { rawValue }
}

public enum SortOption: String, Sendable, Codable, CaseIterable, Identifiable, Hashable {
    case largestFirst
    case smallestFirst
    case newestFirst
    case oldestFirst

    public var id: String { rawValue }
}

public enum ViewMode: String, Sendable, Codable, CaseIterable, Identifiable, Hashable {
    case list
    case grid

    public var id: String { rawValue }
}

public enum ScanScope: String, Sendable, Codable, CaseIterable, Hashable {
    case allMedia
    case videosOnly
}

public enum LocalAvailability: String, Sendable, Codable, Hashable {
    case local
    case partialLocal
    case cloudOnly
    case unverifiable

    public var isVisibleLocally: Bool {
        switch self {
        case .local, .partialLocal:
            return true
        case .cloudOnly, .unverifiable:
            return false
        }
    }
}

/// Flat measurement method enum. Cache origin is tracked separately via `MediaAssetItem.isFromCache`.
public enum LocalSizeMethod: String, Sendable, Codable, Hashable {
    case avURLAssetTotalAllocated
    case avURLAssetAllocated
    case avURLAssetFileSize
    case resourceStreamByteCount
    /// Size and local availability read from PhotoKit resource metadata, without streaming any bytes.
    case resourceMetadataFileSize
    /// Original file size and local availability read from the asset record itself, without asking
    /// Photos for the resource list (only for unedited, non-Live originals).
    case assetOriginalMetadata
}
