import PesoFotosCore
import SwiftUI

struct MediaListView<Header: View, EmptyState: View>: View {
    let items: [MediaAssetItem]
    let maxBytes: Int64
    let isSelecting: Bool
    let selectedIDs: Set<String>
    let queuedIDs: Set<String>
    let onTapItem: (MediaAssetItem) -> Void
    let onToggleQueue: (MediaAssetItem) -> Void
    let onSelectionChange: (Set<String>) -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let emptyState: () -> EmptyState

    @Environment(\.thumbnailProvider) private var thumbnailProvider
    @Environment(\.displayScale) private var displayScale
    @State private var cachedIDs: Set<String> = []
    @State private var dragSession = DragSelectionSession()

    private let thumbnailPointSize = CGSize(width: 60, height: 60)

    private var thumbnailPixelSize: CGSize {
        let scale = max(1, displayScale)
        return CGSize(
            width: max(1, (thumbnailPointSize.width * scale).rounded()),
            height: max(1, (thumbnailPointSize.height * scale).rounded())
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                header()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)

                emptyState()
                    .padding(.horizontal, 16)

                LazyVStack(spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let isSelected = selectedIDs.contains(item.id)
                        let isQueued = queuedIDs.contains(item.id)

                        MediaListRow(
                            item: item,
                            maxBytes: maxBytes,
                            thumbnailPointSize: thumbnailPointSize,
                            isSelecting: isSelecting,
                            isSelected: isSelected,
                            isQueued: isQueued
                        )
                        .contentShape(.rect(cornerRadius: 14))
                        .onTapGesture {
                            onTapItem(item)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            // Horizontal drags select while in selection mode.
                            if !isSelecting {
                                Button(role: isQueued ? .cancel : .destructive) {
                                    onToggleQueue(item)
                                } label: {
                                    Label(
                                        isQueued ? String(localized: "queue.action.remove") : String(localized: "queue.action.add"),
                                        systemImage: isQueued ? "arrow.uturn.backward" : "trash"
                                    )
                                }
                            }
                        }
                        .contextMenu {
                            Button {
                                onToggleQueue(item)
                            } label: {
                                Label(
                                    isQueued ? String(localized: "queue.action.remove") : String(localized: "queue.action.add"),
                                    systemImage: isQueued ? "arrow.uturn.backward" : "trash"
                                )
                            }
                            Button {
                                onTapItem(item)
                            } label: {
                                Label("Ver detalles", systemImage: "info.circle")
                            }
                        }
                        .padding(.horizontal, 16)
                        .onAppear {
                            updatePrefetchWindow(around: index)
                        }
                        .dragSelectionFrame(id: item.id, in: dragSession)
                    }
                }
                .dragToSelect(
                    isActive: isSelecting,
                    session: dragSession,
                    items: items,
                    selectedIDs: selectedIDs,
                    onSelectionChange: onSelectionChange
                )
            }
            .padding(.top, 4)
            .padding(.bottom, 20)
        }
        .swipeActionsContainer()
        .scrollEdgeEffectStyle(.soft, for: .all)
        .onDisappear {
            resetPrefetchCache()
        }
        .onChange(of: items.first?.id) { _, _ in
            resetPrefetchCache()
        }
    }

    private func updatePrefetchWindow(around index: Int) {
        guard let provider = thumbnailProvider, !items.isEmpty, index >= 0, index < items.count else { return }
        let lower = max(0, index - 8)
        let upper = min(items.count - 1, index + 24)
        guard lower <= upper else { return }
        let desiredIDs = Set(items[lower...upper].map(\.id))

        let toStart = Array(desiredIDs.subtracting(cachedIDs))
        let toStop = Array(cachedIDs.subtracting(desiredIDs))
        let pixelSize = thumbnailPixelSize

        if !toStop.isEmpty {
            provider.stopCaching(assetIDs: toStop, targetPixelSize: pixelSize)
        }
        if !toStart.isEmpty {
            provider.startCaching(assetIDs: toStart, targetPixelSize: pixelSize)
        }
        cachedIDs = desiredIDs
    }

    private func resetPrefetchCache() {
        guard let provider = thumbnailProvider, !cachedIDs.isEmpty else {
            cachedIDs.removeAll()
            return
        }
        provider.stopCaching(assetIDs: Array(cachedIDs), targetPixelSize: thumbnailPixelSize)
        cachedIDs.removeAll()
    }
}

private struct MediaListRow: View {
    let item: MediaAssetItem
    let maxBytes: Int64
    let thumbnailPointSize: CGSize
    let isSelecting: Bool
    let isSelected: Bool
    let isQueued: Bool

    private var relativeFraction: Double {
        guard maxBytes > 0, item.localBytes > 0 else { return 0 }
        return min(1.0, max(0.04, Double(item.localBytes) / Double(maxBytes)))
    }

    private var displayTitle: String {
        if let filename = item.filename, !filename.isEmpty {
            return filename
        }
        return item.mediaKind == .video ? "Video" : "Foto"
    }

    private var typeLabel: String {
        if item.isProRes {
            return item.codecDisplayName ?? "ProRes"
        }
        if item.isRAW {
            return "RAW"
        }
        if item.categories.contains(.livePhotos) {
            return "Live Photo"
        }
        if item.categories.contains(.screenshots) {
            return "Captura"
        }
        if item.mediaKind == .video {
            return item.codecDisplayName ?? "Video"
        }
        return "Foto"
    }

    var body: some View {
        HStack(spacing: 12) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }

            ZStack(alignment: .bottomTrailing) {
                MediaThumbnailView(
                    assetID: item.id,
                    mediaKind: item.mediaKind,
                    targetPointSize: thumbnailPointSize
                )
                .frame(width: thumbnailPointSize.width, height: thumbnailPointSize.height)
                .clipShape(.rect(cornerRadius: 10))

                if item.mediaKind == .video, item.duration > 0 {
                    Text(MediaFormatting.duration(item.duration))
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.black.opacity(0.68), in: .rect(cornerRadius: 4))
                        .padding(3)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 4)

                    Text(MediaFormatting.bytes(item.localBytes))
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(isQueued ? .red : .primary)
                }

                HStack(spacing: 6) {
                    Text(typeLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let dateText = MediaFormatting.shortDate(item.creationDate) {
                        Text("· \(dateText)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    if item.availability == .partialLocal {
                        Text("browser.badge.partial")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: .capsule)
                    }

                    if item.isFromCache {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                            .accessibilityLabel(String(localized: "browser.badge.cached"))
                    }

                    if isQueued {
                        Image(systemName: "trash.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .accessibilityLabel("En cola de borrado")
                    }
                }

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color(.tertiarySystemFill))
                        Capsule()
                            .fill(isQueued ? Color.red.opacity(0.8) : Color.accentColor.opacity(0.82))
                            .frame(width: max(0, proxy.size.width * relativeFraction))
                    }
                }
                .frame(height: 5)
            }
        }
        .padding(10)
        .background(
            isQueued
                ? Color.red.opacity(0.08)
                : (isSelected ? Color.accentColor.opacity(0.1) : Color(.secondarySystemGroupedBackground)),
            in: .rect(cornerRadius: 14)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        var parts: [String] = [
            typeLabel,
            displayTitle,
            MediaFormatting.bytes(item.localBytes)
        ]
        if let dateText = MediaFormatting.shortDate(item.creationDate) {
            parts.append(dateText)
        }
        if item.availability == .partialLocal {
            parts.append("copia parcial local")
        }
        if item.isFromCache {
            parts.append("dato en caché")
        }
        if isQueued {
            parts.append("en cola de borrado")
        }
        if isSelected {
            parts.append("seleccionado")
        }
        return parts.joined(separator: ", ")
    }
}
