import PesoFotosCore
import SwiftUI

@MainActor
@Observable
final class AppRootContainer {
    let dependencies: AppDependencies
    let appStore: AppStore
    let browserStore: BrowserStore
    let deleteQueueStore: DeleteQueueStore
    let previewStore: PreviewStore

    init() {
        let dependencies = AppDependencies.live()
        self.dependencies = dependencies
        self.appStore = AppStore(
            library: dependencies.library,
            limitedPickerPresenter: dependencies.limitedPickerPresenter
        )
        self.browserStore = BrowserStore(
            scanner: dependencies.scanner,
            library: dependencies.library,
            preferences: .standard
        )
        self.deleteQueueStore = DeleteQueueStore(library: dependencies.library)
        self.previewStore = PreviewStore(previewMedia: dependencies.previewMedia)
    }
}

@main
struct PesoFotosApp: App {
    @State private var root = AppRootContainer()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootContentView()
                .environment(root.appStore)
                .environment(root.browserStore)
                .environment(root.deleteQueueStore)
                .environment(root.previewStore)
                .environment(\.thumbnailProvider, root.dependencies.thumbnails)
                .environment(\.scanDiagnostics, root.dependencies.diagnostics)
                .onChange(of: scenePhase) { _, newPhase in
                    handleScenePhaseChange(newPhase)
                }
        }
        .windowResizability(.contentMinSize)
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .background:
            root.browserStore.suspendScanForBackground()
            root.dependencies.thumbnails.stopCachingAll()
            root.previewStore.pauseVideo()
        case .active:
            root.appStore.refreshAuthorization()
            if root.appStore.hasLibraryAccess {
                root.browserStore.resumeScanIfSuspended()
            }
        case .inactive:
            break
        @unknown default:
            break
        }
    }
}

private struct RootContentView: View {
    @Environment(AppStore.self) private var appStore
    @Environment(BrowserStore.self) private var browserStore
    @Environment(DeleteQueueStore.self) private var deleteQueueStore

    var body: some View {
        Group {
            switch appStore.authorizationState {
            case .authorized, .limited:
                BrowserView()
            case .notDetermined, .denied, .restricted:
                PermissionView()
            }
        }
        .task {
            appStore.refreshAuthorization()
        }
        .task(id: appStore.hasLibraryAccess) {
            guard appStore.hasLibraryAccess else { return }
            browserStore.startObservingLibraryChanges { removedIDs in
                deleteQueueStore.reconcileRemoving(removedIDs)
            }
            if browserStore.progress.phase == .idle {
                browserStore.startScan()
            }
        }
    }
}
