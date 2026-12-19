import CoreMedia
import Foundation
import Photos
import os
import PesoFotosCore

/// Transfers a newly created non-`Sendable` value across a single concurrency boundary.
/// Callers must guarantee the sender no longer accesses `value` after boxing.
nonisolated struct SendableBox<Value>: @unchecked Sendable {
    let value: Value
}

/// Ensures a PhotoKit callback continuation is resumed at most once across arbitrary queues.
nonisolated final class OnceGate: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<Bool>(initialState: false)

    func tryEnter() -> Bool {
        state.withLock { hasEntered in
            if hasEntered {
                return false
            }
            hasEntered = true
            return true
        }
    }
}

/// Thread-safe one-shot wrapper around `CheckedContinuation` that handles early cancellation
/// and watchdog timeouts without risking double-resume or leaked continuations.
nonisolated final class OnceContinuation<Value: Sendable>: @unchecked Sendable {
    nonisolated private struct State {
        var continuation: CheckedContinuation<Value, Never>?
        var pendingValue: Value?
        var isResumed = false
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    func install(_ continuation: CheckedContinuation<Value, Never>) {
        let immediateValue: Value? = state.withLock { current in
            if current.isResumed {
                return nil
            }
            if let pending = current.pendingValue {
                current.pendingValue = nil
                current.isResumed = true
                return pending
            }
            current.continuation = continuation
            return nil
        }
        if let immediateValue {
            continuation.resume(returning: immediateValue)
        }
    }

    func resume(returning value: Value) {
        let continuation: CheckedContinuation<Value, Never>? = state.withLock { current in
            guard !current.isResumed else { return nil }
            if let existing = current.continuation {
                current.continuation = nil
                current.isResumed = true
                return existing
            }
            current.pendingValue = value
            return nil
        }
        continuation?.resume(returning: value)
    }
}

/// Coordinates race-free cancellation between `withTaskCancellationHandler` and PhotoKit request IDs.
nonisolated final class RequestIDBox: @unchecked Sendable {
    private struct Slot: Sendable {
        var requestID: Int32?
        var isCancelled: Bool = false
    }

    private let slot = OSAllocatedUnfairLock<Slot>(initialState: Slot())

    func store(_ requestID: Int32, cancel: @Sendable (Int32) -> Void) {
        let shouldCancelNow = slot.withLock { state -> Bool in
            state.requestID = requestID
            return state.isCancelled
        }
        if shouldCancelNow {
            cancel(requestID)
        }
    }

    func cancel(using cancelHandler: @Sendable (Int32) -> Void) {
        let requestID = slot.withLock { state -> Int32? in
            state.isCancelled = true
            return state.requestID
        }
        if let requestID {
            cancelHandler(requestID)
        }
    }
}

nonisolated enum PhotoKitErrorMapper {
    static let photosErrorDomain = PHPhotosError.errorDomain
    static let photosUserCancelledCode = 3072
    static let photosPersistentChangeTokenExpiredCode = 3105
    static let photosNetworkAccessRequiredCode = 3164

    static func isUserCancelled(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == photosErrorDomain && nsError.code == photosUserCancelledCode {
            return true
        }
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
            return true
        }
        return false
    }

    static func isNetworkAccessRequired(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == photosErrorDomain && nsError.code == photosNetworkAccessRequiredCode {
            return true
        }
        if let photosError = error as? PHPhotosError, photosError.code == .networkAccessRequired {
            return true
        }
        return false
    }

    static func isPersistentChangeTokenExpired(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == photosErrorDomain && nsError.code == photosPersistentChangeTokenExpiredCode {
            return true
        }
        if let photosError = error as? PHPhotosError, photosError.code == .persistentChangeTokenExpired {
            return true
        }
        return false
    }

    static func isPermissionDenied(_ error: Error) -> Bool {
        guard let photosError = error as? PHPhotosError else {
            return false
        }
        switch photosError.code {
        case .accessUserDenied, .accessRestricted:
            return true
        default:
            return false
        }
    }

    static func mapDeleteFailure(_ error: Error) -> DeleteFailure {
        if isUserCancelled(error) {
            return .userCancelled
        }
        if isPermissionDenied(error) {
            return .permissionDenied
        }
        let nsError = error as NSError
        if isPersistentChangeTokenExpired(error) {
            return .libraryError("Token de cambios de la fototeca caducado (\(nsError.domain) \(nsError.code)).")
        }
        return .libraryError(error.localizedDescription)
    }

    static func mapPreviewError(_ error: Error?, isInCloud: Bool) -> PreviewLoadError {
        if isInCloud {
            return .cloudOnlyOrUnavailable
        }
        if let error {
            if isNetworkAccessRequired(error) {
                return .cloudOnlyOrUnavailable
            }
            if isUserCancelled(error) {
                return .failed("Carga cancelada.")
            }
            return .failed(error.localizedDescription)
        }
        return .cloudOnlyOrUnavailable
    }

    static func resourceTypeLabel(for type: PHAssetResourceType) -> String {
        switch type {
        case .photo: return "photo"
        case .video: return "video"
        case .audio: return "audio"
        case .alternatePhoto: return "alternatePhoto"
        case .fullSizePhoto: return "fullSizePhoto"
        case .fullSizeVideo: return "fullSizeVideo"
        case .adjustmentData: return "adjustmentData"
        case .adjustmentBasePhoto: return "adjustmentBasePhoto"
        case .pairedVideo: return "pairedVideo"
        case .fullSizePairedVideo: return "fullSizePairedVideo"
        case .adjustmentBaseVideo: return "adjustmentBaseVideo"
        case .adjustmentBasePairedVideo: return "adjustmentBasePairedVideo"
        case .photoProxy: return "photoProxy"
        @unknown default: return "unknown(\(type.rawValue))"
        }
    }

    static func fourCCString(from code: CMVideoCodecType) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? String(format: "0x%08x", code)
    }

    static func isProResCodec(_ code: CMVideoCodecType) -> Bool {
        switch code {
        case kCMVideoCodecType_AppleProRes422,
             kCMVideoCodecType_AppleProRes422HQ,
             kCMVideoCodecType_AppleProRes422LT,
             kCMVideoCodecType_AppleProRes422Proxy,
             kCMVideoCodecType_AppleProRes4444,
             kCMVideoCodecType_AppleProRes4444XQ,
             kCMVideoCodecType_AppleProResRAW,
             kCMVideoCodecType_AppleProResRAWHQ:
            return true
        default:
            return false
        }
    }
}
