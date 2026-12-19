import Foundation
import Photos
import PhotosUI
import UIKit

@MainActor
final class LimitedLibraryPickerPresenter: LimitedLibraryPickerPresenting {
    init() {}

    func presentLimitedLibraryPicker() async -> [String] {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited else {
            return []
        }
        guard let topController = Self.topViewController() else {
            return []
        }
        return await PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: topController)
    }

    private static func topViewController() -> UIViewController? {
        let windowScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }

        let activeScene = windowScenes.first { $0.activationState == .foregroundActive }
            ?? windowScenes.first { $0.activationState == .foregroundInactive }

        guard let rootController = activeScene?.windows.first(where: \.isKeyWindow)?.rootViewController
            ?? activeScene?.windows.first?.rootViewController else {
            return nil
        }

        var current = rootController
        while let presented = current.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }
}
