import Foundation

public enum ScanPhase: Sendable, Equatable, Hashable {
    case idle
    case enumerating
    case scanningVideos
    case scanningPhotos
    case completed
    case cancelled
    case failed(String)

    public var isRunning: Bool {
        switch self {
        case .enumerating, .scanningVideos, .scanningPhotos:
            return true
        case .idle, .completed, .cancelled, .failed:
            return false
        }
    }
}

public struct ScanProgress: Sendable, Equatable {
    public var phase: ScanPhase
    public var scannedCount: Int
    public var totalCount: Int
    /// Count of assets verified with `.local` availability.
    public var localAssetCount: Int
    /// Count of assets verified with `.partialLocal` availability.
    public var partialAssetCount: Int
    /// Count of assets excluded because availability is `.cloudOnly`.
    public var skippedCloudCount: Int
    /// Count of assets excluded because availability is `.unverifiable`.
    public var errorCount: Int
    public var accumulatedLocalBytes: Int64
    public var elapsedSeconds: TimeInterval
    public var isUsingCachedEstimate: Bool

    public init(
        phase: ScanPhase = .idle,
        scannedCount: Int = 0,
        totalCount: Int = 0,
        localAssetCount: Int = 0,
        partialAssetCount: Int = 0,
        skippedCloudCount: Int = 0,
        errorCount: Int = 0,
        accumulatedLocalBytes: Int64 = 0,
        elapsedSeconds: TimeInterval = 0,
        isUsingCachedEstimate: Bool = false
    ) {
        self.phase = phase
        self.scannedCount = scannedCount
        self.totalCount = totalCount
        self.localAssetCount = localAssetCount
        self.partialAssetCount = partialAssetCount
        self.skippedCloudCount = skippedCloudCount
        self.errorCount = errorCount
        self.accumulatedLocalBytes = accumulatedLocalBytes
        self.elapsedSeconds = elapsedSeconds
        self.isUsingCachedEstimate = isUsingCachedEstimate
    }

    public var fractionCompleted: Double {
        guard totalCount > 0 else { return phase == .completed ? 1.0 : 0.0 }
        return min(1.0, max(0.0, Double(scannedCount) / Double(totalCount)))
    }
}

public struct ScanUpdate: Sendable {
    public let progress: ScanProgress
    public let addedOrUpdatedItems: [MediaAssetItem]
    public let removedIDs: Set<String>

    public init(
        progress: ScanProgress,
        addedOrUpdatedItems: [MediaAssetItem] = [],
        removedIDs: Set<String> = []
    ) {
        self.progress = progress
        self.addedOrUpdatedItems = addedOrUpdatedItems
        self.removedIDs = removedIDs
    }
}

public struct AssetMeasurementResult: Sendable, Equatable {
    public let availability: LocalAvailability
    public let totalLocalBytes: Int64
    public let primaryMethod: LocalSizeMethod
    public let breakdown: [ResourceSizeBreakdown]
    public let videoCodecFourCC: String?
    public let codecDisplayName: String?
    public let isProRes: Bool
    public let resources: [ResourceDescriptor]
    public let isRAW: Bool

    public init(
        availability: LocalAvailability,
        totalLocalBytes: Int64,
        primaryMethod: LocalSizeMethod,
        breakdown: [ResourceSizeBreakdown] = [],
        videoCodecFourCC: String? = nil,
        codecDisplayName: String? = nil,
        isProRes: Bool = false,
        resources: [ResourceDescriptor] = [],
        isRAW: Bool = false
    ) {
        self.availability = availability
        self.totalLocalBytes = totalLocalBytes
        self.primaryMethod = primaryMethod
        self.breakdown = breakdown
        self.videoCodecFourCC = videoCodecFourCC
        self.codecDisplayName = codecDisplayName
        self.isProRes = isProRes
        self.resources = resources
        self.isRAW = isRAW
    }
}

public struct PhotoLibraryChangeEvent: Sendable, Equatable {
    public let removedIDs: Set<String>
    public let insertedIDs: Set<String>
    public let changedIDs: Set<String>
    public let requiresFullRescan: Bool

    public init(
        removedIDs: Set<String> = [],
        insertedIDs: Set<String> = [],
        changedIDs: Set<String> = [],
        requiresFullRescan: Bool = false
    ) {
        self.removedIDs = removedIDs
        self.insertedIDs = insertedIDs
        self.changedIDs = changedIDs
        self.requiresFullRescan = requiresFullRescan
    }
}

public struct CachedAssetRecord: Sendable, Codable, Hashable {
    public let id: String
    public let modificationDate: Date?
    public let resourceSignature: String
    public let measuredAt: Date
    /// `nil` when cached as `.cloudOnly`.
    public let item: MediaAssetItem?
    public let availability: LocalAvailability

    public init(
        id: String,
        modificationDate: Date?,
        resourceSignature: String,
        measuredAt: Date,
        item: MediaAssetItem?,
        availability: LocalAvailability
    ) {
        self.id = id
        self.modificationDate = modificationDate
        self.resourceSignature = resourceSignature
        self.measuredAt = measuredAt
        self.item = item
        self.availability = availability
    }
}

/// Library delta since a change token: descriptors of inserted/updated assets and removed IDs.
public struct LibraryChangeSet: Sendable, Equatable {
    public let upserted: [RawAssetDescriptor]
    public let deletedIDs: Set<String>

    public init(upserted: [RawAssetDescriptor] = [], deletedIDs: Set<String> = []) {
        self.upserted = upserted
        self.deletedIDs = deletedIDs
    }
}

/// Where the last complete scan left the library: lets the next launch ask only for changes.
public struct ScanAnchor: Sendable, Codable, Equatable {
    public let token: Data
    public let scope: ScanScope

    public init(token: Data, scope: ScanScope) {
        self.token = token
        self.scope = scope
    }
}

public struct FilterStats: Sendable, Equatable, Hashable {
    public let count: Int
    public let totalLocalBytes: Int64

    public init(count: Int = 0, totalLocalBytes: Int64 = 0) {
        self.count = count
        self.totalLocalBytes = totalLocalBytes
    }
}
