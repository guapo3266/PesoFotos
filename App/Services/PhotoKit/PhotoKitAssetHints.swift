import Foundation
import ObjectiveC
import Photos
import PesoFotosCore
import UniformTypeIdentifiers

/// Undocumented `PHAsset` properties that let the scan skip `PHAssetResource.assetResources(for:)`,
/// which costs ~2.5 ms per asset and is served one request at a time by Photos.
///
/// Measured on an iPhone 12 (iOS 27.2, 33k items, 59% iCloud-only): `hasLargerThanThumbResourceLocal`
/// was `false` for all 168 iCloud-only samples (and for 3 local ones), `true` for 129 local ones; and
/// `originalMetadataProperties.originalFilesize` matched the measured original in 132 of 132.
/// The diagnostics screen re-validates both against the exact measurement on every run.
///
/// Every accessor is checked at runtime (exists, takes no arguments, returns an object or a scalar)
/// before it is called; when anything is missing the scan uses the documented resource path.
nonisolated enum PhotoKitAssetHints {
    enum Decision: Sendable, Equatable {
        /// No local resource larger than the thumbnail: nothing worth measuring on this device.
        case cloudOnly
        /// Unedited, non-Live original stored locally: its size comes from the asset record.
        case localOriginal(bytes: Int64, filename: String?, uti: String?)
        /// Edited, Live, RAW, possible ProRes, tiny or unknown: ask Photos for the resources.
        case needsResources
    }

    static let largerThanThumbKey = "hasLargerThanThumbResourceLocal"
    static let originalMetadataKey = "originalMetadataProperties"
    static let originalFilesizeKey = "originalFilesize"
    static let originalFilenameKey = "originalFilename"
    static let utiKey = "uniformTypeIdentifier"
    static let originalMetadataPropertySet = "PHAssetPropertySetOriginalMetadata"

    /// Originals no larger than a thumbnail make `hasLargerThanThumbResourceLocal` false even when they
    /// are stored locally, so small items are always measured through their resources.
    static let minimumCloudSkipDimension = 1_024

    static let isAvailable: Bool = {
        guard isSafeGetter(largerThanThumbKey, in: PHAsset.self, expectingObject: false),
              isSafeGetter(originalMetadataKey, in: PHAsset.self, expectingObject: true),
              isSafeGetter(utiKey, in: PHAsset.self, expectingObject: true),
              let metadataClass = NSClassFromString("PHAssetOriginalMetadataProperties"),
              isSafeGetter(originalFilesizeKey, in: metadataClass, expectingObject: false) else {
            return false
        }
        return true
    }()

    static func decide(for asset: PHAsset, descriptor: RawAssetDescriptor) -> Decision {
        guard isAvailable,
              let hasLocal = (asset.value(forKey: largerThanThumbKey) as? NSNumber)?.boolValue else {
            return .needsResources
        }

        guard hasLocal else {
            let largestSide = max(descriptor.pixelWidth, descriptor.pixelHeight)
            return largestSide > minimumCloudSkipDimension ? .cloudOnly : .needsResources
        }

        // A Live Photo's paired video, an edit's render or a RAW pair are not in the original's size.
        guard !descriptor.hasAdjustments, !descriptor.isLivePhoto,
              let metadata = asset.value(forKey: originalMetadataKey) as? NSObject,
              let bytes = readNumber(originalFilesizeKey, on: metadata), bytes > 0 else {
            return .needsResources
        }

        let uti = asset.value(forKey: utiKey) as? String
        switch descriptor.mediaKind {
        case .photo:
            guard let uti, !conformsToRAW(uti) else { return .needsResources }
        case .video:
            // Possible ProRes: the resource path opens the file to read the codec.
            if PhotoKitSizeMeasurer.mightBeProRes(bytes: bytes, duration: descriptor.duration) {
                return .needsResources
            }
        }

        let filename = readString(originalFilenameKey, on: metadata)
        return .localOriginal(bytes: bytes, filename: filename, uti: uti)
    }

    static func conformsToRAW(_ uti: String) -> Bool {
        uti == "com.adobe.raw-image" || (UTType(uti)?.conforms(to: .rawImage) ?? false)
    }

    // MARK: - Prefetching the original metadata during enumeration

    private enum CollectionKind {
        case array
        case set
    }

    private static let prefetchFailuresKey = "photoKitHints.prefetchFailures"

    /// `PHFetchOptions.fetchPropertySets` is undocumented: an array or a set of property-set names.
    private static let prefetchCollectionKind: CollectionKind? = {
        guard PHFetchOptions.instancesRespond(to: NSSelectorFromString("setFetchPropertySets:")),
              let property = class_getProperty(PHFetchOptions.self, "fetchPropertySets"),
              let rawAttributes = property_getAttributes(property) else {
            return nil
        }
        let attributes = String(cString: rawAttributes)
        if attributes.hasPrefix("T@\"NSArray\"") { return .array }
        if attributes.hasPrefix("T@\"NSSet\"") { return .set }
        return nil
    }()

    /// Whether a fetch can carry the original-metadata property set. Turned off for good after two
    /// enumerations with it never finished (an exception inside Photos would end the process).
    static var canPrefetchOriginalMetadata: Bool {
        isAvailable && prefetchCollectionKind != nil
            && UserDefaults.standard.integer(forKey: prefetchFailuresKey) < 2
    }

    /// Asks Photos to load the original size with each enumeration batch instead of one database round
    /// trip per asset when the scan reads it. Returns whether the option was set.
    @discardableResult
    static func applyPrefetch(to options: PHFetchOptions) -> Bool {
        guard canPrefetchOriginalMetadata, let kind = prefetchCollectionKind else { return false }
        switch kind {
        case .array:
            options.setValue([originalMetadataPropertySet] as NSArray, forKey: "fetchPropertySets")
        case .set:
            options.setValue(NSSet(object: originalMetadataPropertySet), forKey: "fetchPropertySets")
        }
        return true
    }

    /// Brackets an enumeration that uses the prefetch: a crash leaves the counter raised.
    static func beginPrefetchedEnumeration() {
        let defaults = UserDefaults.standard
        defaults.set(defaults.integer(forKey: prefetchFailuresKey) + 1, forKey: prefetchFailuresKey)
    }

    static func endPrefetchedEnumeration() {
        UserDefaults.standard.set(0, forKey: prefetchFailuresKey)
    }

    // MARK: - Runtime-checked reads

    static func readNumber(_ key: String, on object: NSObject) -> Int64? {
        guard let cls = object_getClass(object), isSafeGetter(key, in: cls, expectingObject: false) else {
            return nil
        }
        return (object.value(forKey: key) as? NSNumber)?.int64Value
    }

    static func readString(_ key: String, on object: NSObject) -> String? {
        guard let cls = object_getClass(object), isSafeGetter(key, in: cls, expectingObject: true) else {
            return nil
        }
        return object.value(forKey: key) as? String
    }

    /// The getter exists, takes no arguments and returns an object (`@`) or a number / BOOL, so KVC
    /// can never raise for an unknown key or an unsupported return type.
    static func isSafeGetter(_ name: String, in cls: AnyClass, expectingObject: Bool) -> Bool {
        guard let method = class_getInstanceMethod(cls, NSSelectorFromString(name)),
              method_getNumberOfArguments(method) == 2 else {
            return false
        }
        let encoding = method_copyReturnType(method)
        defer { free(encoding) }
        guard let code = String(cString: encoding).drop(while: { "rnNoORV".contains($0) }).first else {
            return false
        }
        return expectingObject ? code == "@" : "cCsSiIlLqQB".contains(code)
    }
}
