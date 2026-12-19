import PesoFotosCore
import SwiftUI

struct DeleteQueueSheet: View {
    let summary: DeleteQueueSummary
    let isDeleting: Bool
    let errorMessage: String?
    let onRemoveItem: (String) -> Void
    let onClearQueue: () -> Void
    let onConfirmDelete: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if summary.isEmpty {
                    ContentUnavailableView {
                        Label("Cola vacía", systemImage: "trash.slash")
                    } description: {
                        Text("Desliza elementos hacia la izquierda en la lista o usa Seleccionar para añadirlos.")
                    }
                } else {
                    List {
                        Section {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(MediaFormatting.bytes(summary.totalLocalBytes))
                                    .font(.title.bold().monospacedDigit())
                                Text("Se moverán \(summary.count) elementos a Eliminados hace poco en un solo diálogo de iOS.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)

                            if let errorMessage {
                                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                    .font(.footnote)
                                    .foregroundStyle(.orange)
                            }
                        }

                        Section("Elementos en cola") {
                            ForEach(summary.items) { item in
                                HStack(spacing: 12) {
                                    MediaThumbnailView(
                                        assetID: item.id,
                                        mediaKind: item.mediaKind,
                                        targetPointSize: CGSize(width: 48, height: 48)
                                    )
                                    .frame(width: 48, height: 48)
                                    .clipShape(.rect(cornerRadius: 8))

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.filename ?? (item.mediaKind == .video ? "Video" : "Foto"))
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(MediaFormatting.shortDate(item.creationDate) ?? "Sin fecha")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Text(MediaFormatting.bytes(item.localBytes))
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        onRemoveItem(item.id)
                                    } label: {
                                        Label(String(localized: "queue.action.remove"), systemImage: "minus.circle")
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)

                    VStack(spacing: 10) {
                        Button(role: .destructive) {
                            onConfirmDelete()
                        } label: {
                            Group {
                                if isDeleting {
                                    ProgressView()
                                        .frame(maxWidth: .infinity)
                                } else {
                                    Text(
                                        String.localizedStringWithFormat(
                                            String(localized: "queue.action.confirm_delete"),
                                            Int64(summary.count)
                                        )
                                    )
                                    .fontWeight(.semibold)
                                    .frame(maxWidth: .infinity)
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(.red)
                        .controlSize(.large)
                        .disabled(isDeleting)

                        Text("Los archivos se conservan 30 días en Eliminados hace poco hasta vaciar ese álbum en Fotos.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(16)
                    .background(.bar)
                }
            }
            .navigationTitle(String(localized: "queue.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") {
                        dismiss()
                    }
                }
                if !summary.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(String(localized: "queue.action.clear")) {
                            onClearQueue()
                        }
                        .disabled(isDeleting)
                    }
                }
            }
        }
    }
}
