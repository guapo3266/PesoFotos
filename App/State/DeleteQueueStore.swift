import Foundation
import Observation
import PesoFotosCore

@MainActor
@Observable
final class DeleteQueueStore {
    private(set) var queuedIDs: Set<String> = []
    private(set) var isDeleting = false
    var isPresentingSheet = false
    private(set) var lastDeleteResult: BatchDeleteResult?
    var showResultBanner = false
    var lastErrorMessage: String?

    private let library: any PhotoLibraryProviding

    var count: Int {
        queuedIDs.count
    }

    var isEmpty: Bool {
        queuedIDs.isEmpty
    }

    init(library: any PhotoLibraryProviding) {
        self.library = library
    }

    func contains(_ id: String) -> Bool {
        queuedIDs.contains(id)
    }

    func summary(catalog: [String: MediaAssetItem]) -> DeleteQueueSummary {
        DeleteQueueCalculator.summary(queuedIDs: queuedIDs, catalog: catalog)
    }

    func enqueue(_ id: String) {
        queuedIDs.insert(id)
        lastErrorMessage = nil
    }

    func enqueue(contentsOf ids: Set<String>) {
        guard !ids.isEmpty else { return }
        queuedIDs.formUnion(ids)
        lastErrorMessage = nil
    }

    func remove(_ id: String) {
        queuedIDs.remove(id)
    }

    func toggle(_ id: String) {
        if queuedIDs.contains(id) {
            queuedIDs.remove(id)
        } else {
            queuedIDs.insert(id)
            lastErrorMessage = nil
        }
    }

    func clearQueue() {
        queuedIDs.removeAll()
        lastErrorMessage = nil
    }

    func reconcileRemoving(_ removedIDs: Set<String>) {
        queuedIDs = DeleteQueueCalculator.reconcile(queuedIDs: queuedIDs, removing: removedIDs)
    }

    func reconcileValidIDs(_ validIDs: Set<String>) {
        queuedIDs = DeleteQueueCalculator.reconcile(queuedIDs: queuedIDs, validIDs: validIDs)
    }

    func dismissResultBanner() {
        showResultBanner = false
    }

    @discardableResult
    func confirmBatchDelete(catalog: [String: MediaAssetItem]) async -> BatchDeleteResult? {
        guard !isDeleting, !queuedIDs.isEmpty else { return nil }
        isDeleting = true
        lastErrorMessage = nil
        defer { isDeleting = false }

        let sortedKnown = DeleteQueueCalculator.summary(queuedIDs: queuedIDs, catalog: catalog)
            .items
            .map(\.id)
        let remainingUnknown = queuedIDs.subtracting(sortedKnown).sorted()
        let idsToDelete = sortedKnown + remainingUnknown

        let result = await library.deleteAssets(localIdentifiers: idsToDelete)
        queuedIDs = DeleteQueueCalculator.applyDeleteResult(queuedIDs: queuedIDs, result: result)

        if let failure = result.failure {
            switch failure {
            case .userCancelled:
                lastErrorMessage = "Borrado cancelado. Tu cola se conserva intacta."
            case .permissionDenied:
                lastErrorMessage = "Sin permiso para eliminar estos elementos. Revisa Ajustes > Fotos."
            case .libraryError(let message):
                lastErrorMessage = "No se pudo completar el borrado: \(message)"
            }
            return result
        }

        lastDeleteResult = result
        showResultBanner = true
        isPresentingSheet = false
        return result
    }
}
