import PesoFotosCore
import SwiftUI

struct MediaPreviewCover: View {
    let item: MediaAssetItem
    let isQueued: Bool
    let onToggleQueue: () -> Void

    @Environment(PreviewStore.self) private var previewStore
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        @Bindable var previewStore = previewStore

        GeometryReader { proxy in
            let longest = max(proxy.size.width, proxy.size.height)
            let maxPixel = longest > 0 ? min(2048, longest * max(1, displayScale)) : 2048

            NavigationStack {
                ZStack {
                    Color.black.ignoresSafeArea()

                    previewBody
                }
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cerrar") {
                            previewStore.dismiss()
                        }
                    }

                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text(MediaFormatting.bytes(item.localBytes))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                            if let subtitle = previewSubtitle {
                                Text(subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.75))
                                    .lineLimit(1)
                            }
                        }
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            previewStore.showInspector = true
                        } label: {
                            Image(systemName: "info.circle")
                        }
                        .accessibilityLabel(String(localized: "preview.inspector.title"))
                    }
                }
                .safeAreaBar(edge: .bottom) {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                previewStore.showInspector = true
                            } label: {
                                Label("Detalles", systemImage: "doc.text.magnifyingglass")
                                    .font(.subheadline.weight(.medium))
                            }
                            .buttonStyle(.glass)
                            .controlSize(.large)

                            Button(role: isQueued ? .cancel : .destructive) {
                                onToggleQueue()
                            } label: {
                                Label(
                                    isQueued
                                        ? String(localized: "queue.action.remove")
                                        : String(localized: "queue.action.add"),
                                    systemImage: isQueued ? "arrow.uturn.backward" : "trash"
                                )
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glassProminent)
                            .tint(isQueued ? .gray : .red)
                            .controlSize(.large)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                }
                .task(id: item.id) {
                    previewStore.loadContent(maxPixelDimension: maxPixel)
                }
                .sheet(isPresented: $previewStore.showInspector) {
                    MediaInspectorSheet(
                        item: item,
                        isQueued: isQueued,
                        onToggleQueue: onToggleQueue
                    )
                    .presentationDetents([.medium, .large])
                }
            }
        }
    }

    @ViewBuilder
    private var previewBody: some View {
        switch previewStore.loadState {
        case .idle, .loading:
            VStack(spacing: 12) {
                ProgressView()
                    .tint(.white)
                Text("Cargando copia local…")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
            }

        case .image(let uiImage):
            ZoomableImageView(image: uiImage)
                .ignoresSafeArea()

        case .video(let player):
            LocalVideoPlayerView(player: player)

        case .cloudUnavailable:
            ContentUnavailableView {
                Label {
                    Text("No disponible localmente")
                } icon: {
                    Image(systemName: "icloud.slash")
                }
            } description: {
                Text("preview.cloud_unavailable")
            }
            .foregroundStyle(.white)
            .padding()

        case .assetNotFound:
            ContentUnavailableView {
                Label("Archivo no encontrado", systemImage: "questionmark.folder")
            } description: {
                Text("Este elemento pudo haberse eliminado o restringido desde Fotos.")
            }
            .foregroundStyle(.white)
            .padding()

        case .failed(let message):
            ContentUnavailableView {
                Label("No se pudo abrir", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            }
            .foregroundStyle(.white)
            .padding()
        }
    }

    private var previewSubtitle: String? {
        var parts: [String] = []
        if let codec = item.codecDisplayName {
            parts.append(codec)
        } else if item.isRAW {
            parts.append("RAW")
        }
        if let resolution = MediaFormatting.resolution(width: item.pixelWidth, height: item.pixelHeight) {
            parts.append(resolution)
        }
        if item.availability == .partialLocal {
            parts.append(String(localized: "browser.badge.partial"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
