import Foundation
import Observation
import PesoFotosCore

@MainActor
@Observable
final class AppStore {
    var authorizationState: PhotoAuthorizationState = .notDetermined
    var isRequestingPermission = false
    var isManagingLimitedLibrary = false

    private let library: any PhotoLibraryProviding
    private let limitedPickerPresenter: any LimitedLibraryPickerPresenting

    var hasLibraryAccess: Bool {
        authorizationState == .authorized || authorizationState == .limited
    }

    init(
        library: any PhotoLibraryProviding,
        limitedPickerPresenter: any LimitedLibraryPickerPresenting
    ) {
        self.library = library
        self.limitedPickerPresenter = limitedPickerPresenter
        self.authorizationState = library.authorizationStatus()
    }

    func refreshAuthorization() {
        authorizationState = library.authorizationStatus()
    }

    func requestAuthorization() async {
        guard !isRequestingPermission else { return }
        isRequestingPermission = true
        defer { isRequestingPermission = false }
        authorizationState = await library.requestAuthorization()
    }

    func manageLimitedLibrary(onCompleted: () -> Void) async {
        guard !isManagingLimitedLibrary else { return }
        isManagingLimitedLibrary = true
        defer { isManagingLimitedLibrary = false }
        _ = await limitedPickerPresenter.presentLimitedLibraryPicker()
        refreshAuthorization()
        onCompleted()
    }
}
