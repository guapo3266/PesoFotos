import AVFoundation
import Foundation
import Observation
import PesoFotosCore
import UIKit

@MainActor
@Observable
final class PreviewStore {
    enum LoadState: Equatable {
        case idle
        case loading
        case image(UIImage)
        case video(AVPlayer)
        case cloudUnavailable
        case assetNotFound
        case failed(String)

        static func == (lhs: LoadState, rhs: LoadState) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle),
                 (.loading, .loading),
                 (.cloudUnavailable, .cloudUnavailable),
                 (.assetNotFound, .assetNotFound):
                return true
            case let (.image(l), .image(r)):
                return l === r
            case let (.video(l), .video(r)):
                return l === r
            case let (.failed(l), .failed(r)):
                return l == r
            default:
                return false
            }
        }
    }

    var presentedItem: MediaAssetItem?
    private(set) var loadState: LoadState = .idle
    var showInspector = false

    private let previewMedia: any PreviewMediaProviding
    private var loadTask: Task<Void, Never>?
    private var activePlayer: AVPlayer?

    init(previewMedia: any PreviewMediaProviding) {
        self.previewMedia = previewMedia
    }

    func present(_ item: MediaAssetItem) {
        stopAndReleasePlayer()
        loadTask?.cancel()
        presentedItem = item
        loadState = .idle
        showInspector = false
    }

    func dismiss() {
        loadTask?.cancel()
        loadTask = nil
        stopAndReleasePlayer()
        presentedItem = nil
        loadState = .idle
        showInspector = false
    }

    func loadContent(maxPixelDimension: CGFloat) {
        guard let item = presentedItem else { return }
        loadTask?.cancel()
        stopAndReleasePlayer()
        loadState = .loading

        let itemID = item.id
        let mediaKind = item.mediaKind
        let previewMedia = self.previewMedia

        loadTask = Task { [weak self] in
            do throws(PreviewLoadError) {
                switch mediaKind {
                case .photo:
                    let image = try await previewMedia.loadLocalImage(
                        for: itemID,
                        maxPixelDimension: maxPixelDimension
                    )
                    guard let self, !Task.isCancelled, self.presentedItem?.id == itemID else { return }
                    self.loadState = .image(image)
                case .video:
                    let playerItem = try await previewMedia.loadLocalPlayerItem(for: itemID)
                    guard let self, !Task.isCancelled, self.presentedItem?.id == itemID else { return }
                    let player = AVPlayer(playerItem: playerItem)
                    self.activePlayer = player
                    self.loadState = .video(player)
                }
            } catch {
                guard let self, !Task.isCancelled, self.presentedItem?.id == itemID else { return }
                switch error {
                case .cloudOnlyOrUnavailable:
                    self.loadState = .cloudUnavailable
                case .assetNotFound:
                    self.loadState = .assetNotFound
                case .failed(let message):
                    self.loadState = .failed(message)
                }
            }
        }
    }

    func pauseVideo() {
        activePlayer?.pause()
    }

    private func stopAndReleasePlayer() {
        activePlayer?.pause()
        activePlayer?.replaceCurrentItem(with: nil)
        activePlayer = nil
    }
}
