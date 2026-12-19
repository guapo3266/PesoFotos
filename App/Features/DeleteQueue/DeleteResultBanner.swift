import PesoFotosCore
import SwiftUI

struct DeleteResultBanner: View {
    let result: BatchDeleteResult
    let onDismiss: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var openPhotosFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.green)

                VStack(alignment: .leading, spacing: 3) {
                    Text(headerText)
                        .font(.subheadline.weight(.semibold))

                    if !result.alreadyMissingIDs.isEmpty {
                        Text("\(result.alreadyMissingIDs.count) ya no existían en la fototeca.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Text("queue.recently_deleted.notice")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Cerrar aviso")
            }

            HStack(spacing: 10) {
                Button {
                    guard let url = URL(string: "photos-redirect://") else {
                        openPhotosFailed = true
                        return
                    }
                    openURL(url) { accepted in
                        if !accepted {
                            Task { @MainActor in
                                openPhotosFailed = true
                            }
                        }
                    }
                } label: {
                    Text("queue.open_photos")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                if openPhotosFailed {
                    Text("No se pudo abrir Fotos automáticamente.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(12)
        .background(Color.green.opacity(0.11), in: .rect(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.green.opacity(0.28), lineWidth: 1)
        )
    }

    private var headerText: String {
        let count = result.deletedIDs.count
        let sizeText = MediaFormatting.bytes(result.estimatedBytesMovedToRecentlyDeleted)
        return "\(count) eliminados · ~\(sizeText)"
    }
}
