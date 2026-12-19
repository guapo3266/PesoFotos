import Foundation

public protocol PhotoLibraryProviding: Sendable {
    func authorizationStatus() -> PhotoAuthorizationState
    func requestAuthorization() async -> PhotoAuthorizationState
    func fetchAssetDescriptors() async throws -> [RawAssetDescriptor]
    func deleteAssets(localIdentifiers: [String]) async -> BatchDeleteResult
    func libraryChanges() -> AsyncStream<PhotoLibraryChangeEvent>
}
