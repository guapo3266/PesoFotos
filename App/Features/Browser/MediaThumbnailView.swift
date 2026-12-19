import PesoFotosCore
import SwiftUI
import UIKit

struct MediaThumbnailView: View {
    let assetID: String
    let mediaKind: MediaKind
    let targetPointSize: CGSize

    @Environment(\.thumbnailProvider) private var thumbnailProvider
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var loadedKey: ThumbnailRequestKey?

    private var requestKey: ThumbnailRequestKey {
        let scale = max(1, displayScale)
        return ThumbnailRequestKey(
            assetID: assetID,
            pixelWidth: max(1, Int((targetPointSize.width * scale).rounded())),
            pixelHeight: max(1, Int((targetPointSize.height * scale).rounded()))
        )
    }

    var body: some View {
        ZStack {
            Color(.tertiarySystemFill)

            if let image, loadedKey == requestKey {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: mediaKind == .video ? "video.fill" : "photo.fill")
                    .font(.body)
                    .foregroundStyle(.secondary.opacity(0.6))
            }
        }
        .clipped()
        .task(id: requestKey) {
            let key = requestKey
            guard let provider = thumbnailProvider else {
                image = nil
                loadedKey = nil
                return
            }
            let targetPixels = CGSize(width: key.pixelWidth, height: key.pixelHeight)
            let loaded = await provider.thumbnail(for: key.assetID, targetPixelSize: targetPixels)
            guard !Task.isCancelled else { return }
            loadedKey = key
            image = loaded
        }
    }
}

private struct ThumbnailRequestKey: Hashable {
    let assetID: String
    let pixelWidth: Int
    let pixelHeight: Int
}
