import PesoFotosCore
import SwiftUI

struct MediaGridView<Header: View, EmptyState: View>: View {
    let items: [MediaAssetItem]
    let isSelecting: Bool
    let selectedIDs: Set<String>
    let queuedIDs: Set<String>
    let onTapItem: (MediaAssetItem) -> Void
    let onToggleQueue: (MediaAssetItem) -> Void
    let onEnterSelectionAndSelect: (MediaAssetItem) -> Void
    let onSelectionChange: (Set<String>) -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let emptyState: () -> EmptyState

    @Environment(\.thumbnailProvider) private var thumbnailProvider
    @Environment(\.displayScale) private var displayScale
    @State private var cachedIDs: Set<String> = []
    @State private var dragSession = DragSelectionSession()

    private let columns = [
        GridItem(.adaptive(minimum: 108, maximum: 160), spacing: 3)
    ]
    private let thumbnailPointSize = CGSize(width: 120, height: 120)

    private var thumbnailPixelSize: CGSize {
        let scale = max(1, displayScale)
        return CGSize(
            width: max(1, (thumbnailPointSize.width * scale).rounded()),
            height: max(1, (thumbnailPointSize.height * scale).rounded())
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                header()
                    .padding(.horizontal, 16)

                emptyState()
                    .padding(.horizontal, 16)

                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let isSelected = selectedIDs.contains(item.id)
                        let isQueued = queuedIDs.contains(item.id)

                        MediaGridCell(
                            item: item,
                            thumbnailPointSize: thumbnailPointSize,
                            isSelecting: isSelecting,
                            isSelected: isSelected,
                            isQueued: isQueued
                        )
                        .onTapGesture {
                            onTapItem(item)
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
                            if !isSelecting {
                                Button {
                                    onEnterSelectionAndSelect(item)
                                } label: {
                                    Label(String(localized: "browser.select"), systemImage: "checkmark.circle")
                                }
                            }
                            Button {
                                onTapItem(item)
                            } label: {
                                Label("Ver detalles", systemImage: "info.circle")
                            }
                        }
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
                .padding(.horizontal, 3)
            }
            .padding(.top, 4)
            .padding(.bottom, 20)
        }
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
        let lower = max(0, index - 12)
        let upper = min(items.count - 1, index + 36)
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

private struct MediaGridCell: View {
    let item: MediaAssetItem
    let thumbnailPointSize: CGSize
    let isSelecting: Bool
    let isSelected: Bool
    let isQueued: Bool

    var body: some View {
        ZStack {
            MediaThumbnailView(
                assetID: item.id,
                mediaKind: item.mediaKind,
                targetPointSize: thumbnailPointSize
            )

            VStack {
                HStack(alignment: .top, spacing: 4) {
                    typeBadge
                    Spacer(minLength: 2)
                    statusBadge
                }
                Spacer()
                HStack(alignment: .bottom, spacing: 4) {
                    Text(MediaFormatting.bytes(item.localBytes))
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.72), in: .capsule)

                    Spacer(minLength: 2)

                    if item.mediaKind == .video, item.duration > 0 {
                        Text(MediaFormatting.duration(item.duration))
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.72), in: .capsule)
                    }
                }
            }
            .padding(5)

            if isQueued || isSelected {
                Rectangle()
                    .strokeBorder(isQueued ? Color.red : Color.accentColor, lineWidth: 3)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    @ViewBuilder
    private var typeBadge: some View {
        if item.isProRes {
            pillBadge("ProRes", tint: .purple)
        } else if item.isRAW {
            pillBadge("RAW", tint: .indigo)
        } else if item.categories.contains(.livePhotos) {
            Image(systemName: "livephoto")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(4)
                .background(.black.opacity(0.65), in: .circle)
        } else if item.categories.contains(.screenshots) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(4)
                .background(.black.opacity(0.65), in: .circle)
        } else if item.availability == .partialLocal {
            pillBadge("Parcial", tint: .orange)
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        if isSelecting {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isSelected ? Color.accentColor : Color.white)
                .background(Color.black.opacity(0.35), in: .circle)
        } else if isQueued {
            Image(systemName: "trash.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(.white, .red)
        } else if item.availability == .partialLocal {
            Image(systemName: "circle.lefthalf.filled")
                .font(.system(size: 14))
                .foregroundStyle(.orange)
                .padding(3)
                .background(.black.opacity(0.65), in: .circle)
        }
    }

    private func pillBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(tint.opacity(0.88), in: .capsule)
    }

    private var accessibilitySummary: String {
        var parts: [String] = [
            item.mediaKind == .video ? "Video" : "Foto",
            MediaFormatting.bytes(item.localBytes)
        ]
        if item.isProRes { parts.append("ProRes") }
        if item.isRAW { parts.append("RAW") }
        if item.categories.contains(.livePhotos) { parts.append("Live Photo") }
        if item.availability == .partialLocal { parts.append("copia parcial local") }
        if isQueued { parts.append("en cola de borrado") }
        if isSelected { parts.append("seleccionado") }
        return parts.joined(separator: ", ")
    }
}
