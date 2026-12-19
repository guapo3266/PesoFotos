import Foundation

public protocol PhotoLibraryProviding: Sendable {
    func authorizationStatus() -> PhotoAuthorizationState
    func requestAuthorization() async -> PhotoAuthorizationState
    func fetchAssetDescriptors() async throws -> [RawAssetDescriptor]
    func deleteAssets(localIdentifiers: [String]) async -> BatchDeleteResult
    func libraryChanges() -> AsyncStream<PhotoLibraryChangeEvent>

    /// Opaque marker of the library's current state (persistent change history), or `nil` when the
    /// library cannot report changes since a past state.
    func currentChangeToken() async -> Data?

    /// Assets inserted, updated or deleted since `token`. `nil` means the history is unavailable
    /// (expired token, limited access...) and the caller must enumerate the whole library.
    func fetchChanges(since token: Data) async -> LibraryChangeSet?
}

extension PhotoLibraryProviding {
    public func currentChangeToken() async -> Data? { nil }
    public func fetchChanges(since token: Data) async -> LibraryChangeSet? { nil }
}
