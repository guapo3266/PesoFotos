import PesoFotosCore
import SwiftUI

struct MediaInspectorSheet: View {
    let item: MediaAssetItem
    let isQueued: Bool
    let onToggleQueue: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Resumen") {
                    LabeledContent("Tamaño local total", value: MediaFormatting.bytes(item.localBytes))
                    LabeledContent("Disponibilidad", value: availabilityLabel)
                    LabeledContent("Método de medición", value: sizeMethodLabel)
                    if item.isFromCache {
                        LabeledContent("Origen del dato", value: "En caché")
                    }
                    LabeledContent("Medido", value: MediaFormatting.fullDate(item.measuredAt) ?? "Sin fecha")
                }

                Section("Metadatos") {
                    if let filename = item.filename, !filename.isEmpty {
                        LabeledContent("Archivo", value: filename)
                    }
                    LabeledContent("Tipo", value: typeSummary)
                    if let codec = item.codecDisplayName ?? item.videoCodecFourCC {
                        LabeledContent("Códec", value: codec)
                    }
                    if let resolution = MediaFormatting.resolution(width: item.pixelWidth, height: item.pixelHeight) {
                        LabeledContent("Resolución", value: resolution)
                    }
                    if item.mediaKind == .video, item.duration > 0 {
                        LabeledContent("Duración", value: MediaFormatting.duration(item.duration))
                    }
                    if let dateText = MediaFormatting.fullDate(item.creationDate) {
                        LabeledContent("Fecha", value: dateText)
                    }
                    if item.hasAdjustments {
                        LabeledContent("Ediciones", value: "Sí (original + ajustes)")
                    }
                }

                if !item.resourceBreakdown.isEmpty {
                    Section("Desglose de recursos locales") {
                        ForEach(Array(item.resourceBreakdown.enumerated()), id: \.offset) { _, part in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(part.filename ?? part.typeLabel)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Text(MediaFormatting.bytes(part.localBytes))
                                        .font(.subheadline.monospacedDigit())
                                }
                                HStack(spacing: 8) {
                                    Text(part.typeLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(part.utIdentifier)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    if part.availability != .local {
                                        Text(partAvailabilityLabel(part.availability))
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section {
                    Button(role: isQueued ? .cancel : .destructive) {
                        onToggleQueue()
                    } label: {
                        Label(
                            isQueued ? String(localized: "queue.action.remove") : String(localized: "queue.action.add"),
                            systemImage: isQueued ? "arrow.uturn.backward" : "trash"
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(String(localized: "preview.inspector.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Cerrar") {
                        dismiss()
                    }
                }
            }
        }
    }

    private var availabilityLabel: String {
        switch item.availability {
        case .local:
            return "Completa en iPhone"
        case .partialLocal:
            return "Parcial (algunos recursos en iCloud)"
        case .cloudOnly:
            return "Solo en iCloud"
        case .unverifiable:
            return "No verificable"
        }
    }

    private func partAvailabilityLabel(_ availability: LocalAvailability) -> String {
        switch availability {
        case .local: return "Local"
        case .partialLocal: return "Parcial"
        case .cloudOnly: return "iCloud"
        case .unverifiable: return "Error"
        }
    }

    private var sizeMethodLabel: String {
        switch item.sizeMethod {
        case .avURLAssetTotalAllocated:
            return "Bloques APFS totales"
        case .avURLAssetAllocated:
            return "Bloques APFS asignados"
        case .avURLAssetFileSize:
            return "Tamaño lógico de archivo"
        case .resourceStreamByteCount:
            return "Conteo real de bytes locales"
        case .resourceMetadataFileSize:
            return "Tamaño de archivo (metadatos de Fotos)"
        case .assetOriginalMetadata:
            return "Tamaño del original (ficha del elemento en Fotos)"
        }
    }

    private var typeSummary: String {
        var tags: [String] = [item.mediaKind == .video ? "Video" : "Foto"]
        if item.categories.contains(.livePhotos) { tags.append("Live Photo") }
        if item.categories.contains(.screenshots) { tags.append("Captura") }
        if item.isProRes { tags.append("ProRes") }
        if item.isRAW { tags.append("RAW") }
        return tags.joined(separator: " · ")
    }
}
