import PesoFotosCore
import SwiftUI

struct StorageSummaryHeader: View {
    let totalLocalBytes: Int64
    let totalLocalCount: Int
    let queuedBytes: Int64
    let queuedCount: Int
    let progress: ScanProgress
    let scanScope: ScanScope
    let hasCachedItems: Bool
    let oldestCachedDate: Date?
    let needsRefreshNotice: Bool
    let isColdStartScan: Bool
    let onCancelScan: () -> Void
    let onRescan: () -> Void
    let onClearCacheAndRescan: () -> Void
    let onRunDiagnostics: (() -> Void)?
    let onToggleVideosOnly: (Bool) -> Void
    let onDismissRefreshNotice: () -> Void

    @State private var isConfirmingColdStart = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(MediaFormatting.bytes(totalLocalBytes))
                        .font(.title2.bold())
                        .monospacedDigit()
                        .contentTransition(.numericText())

                    Text("\(totalLocalCount) elementos locales detectados")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if queuedCount > 0 {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(MediaFormatting.bytes(queuedBytes))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                            .monospacedDigit()
                        Text("\(queuedCount) en cola")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.1), in: .rect(cornerRadius: 10))
                }
            }

            if progress.phase.isRunning {
                VStack(alignment: .leading, spacing: 6) {
                    if progress.totalCount > 0 {
                        ProgressView(value: progress.fractionCompleted)
                            .tint(.accentColor)
                    }

                    HStack(spacing: 8) {
                        if progress.phase == .enumerating || progress.totalCount == 0 {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(phaseLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if progress.elapsedSeconds > 0 {
                            Text(MediaFormatting.elapsed(progress.elapsedSeconds))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .contentTransition(.numericText())
                        }
                        Spacer()
                        if progress.totalCount > 0 {
                            Text("\(progress.scannedCount) de \(progress.totalCount)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Preparando…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else if case .failed(let message) = progress.phase {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if progress.phase == .completed {
                Label(completionSummary, systemImage: isColdStartScan ? "stopwatch.fill" : "checkmark.circle.fill")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.green)
            } else if progress.phase == .cancelled {
                Label("Escaneo cancelado. Se conservan los resultados medidos.", systemImage: "pause.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                Toggle(
                    isOn: Binding(
                        get: { scanScope == .videosOnly },
                        set: { onToggleVideosOnly($0) }
                    )
                ) {
                    Text("scan.mode.videosOnly")
                        .font(.caption.weight(.medium))
                }
                .toggleStyle(.button)
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                if progress.phase.isRunning {
                    Button(role: .cancel) {
                        onCancelScan()
                    } label: {
                        Label {
                            Text("scan.action.cancel")
                        } icon: {
                            Image(systemName: "stop.circle")
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button {
                        isConfirmingColdStart = true
                    } label: {
                        Image(systemName: "stopwatch")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Borrar caché y medir la velocidad desde cero")

                    Button {
                        onRescan()
                    } label: {
                        Label {
                            Text("scan.action.rescan")
                        } icon: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            honestyBadges

            if needsRefreshNotice {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.caption)
                        .foregroundStyle(.blue)
                    Text("Hubo cambios recientes en tu fototeca.")
                        .font(.caption)
                        .foregroundStyle(.primary)
                    Spacer()
                    Button("Actualizar") {
                        onRescan()
                    }
                    .font(.caption.weight(.semibold))
                    Button {
                        onDismissRefreshNotice()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Descartar aviso")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.blue.opacity(0.1), in: .rect(cornerRadius: 10))
            }
        }
        .padding(14)
        .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 16))
        .confirmationDialog(
            "Prueba de velocidad",
            isPresented: $isConfirmingColdStart,
            titleVisibility: .visible
        ) {
            Button("Borrar caché y medir desde cero", role: .destructive) {
                onClearCacheAndRescan()
            }
            if let onRunDiagnostics {
                Button("Diagnóstico (no borra nada)") {
                    onRunDiagnostics()
                }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("«Desde cero» olvida las mediciones guardadas y analiza toda la fototeca como en el primer uso. El diagnóstico cronometra cada paso con una muestra. Ninguno borra fotos ni videos.")
        }
    }

    /// "Desde cero en 8,4 s · 12.345 elementos · 1.470 por segundo".
    private var completionSummary: String {
        let time = MediaFormatting.elapsed(progress.elapsedSeconds)
        var text = isColdStartScan ? "Desde cero en \(time)" : "Escaneo completado en \(time)"
        text += " · \(progress.scannedCount.formatted()) elementos"
        if progress.elapsedSeconds >= 0.05, progress.scannedCount > 0 {
            let perSecond = Int((Double(progress.scannedCount) / progress.elapsedSeconds).rounded())
            text += " · \(perSecond.formatted()) por segundo"
        }
        return text
    }

    private var phaseLabel: String {
        switch progress.phase {
        case .idle:
            return "Listo para escanear"
        case .enumerating:
            return "Enumerando fototeca…"
        case .scanningVideos:
            return "Analizando videos…"
        case .scanningPhotos:
            return "Analizando fotos y Live Photos…"
        case .completed:
            return "Escaneo completado"
        case .cancelled:
            return "Escaneo cancelado"
        case .failed:
            return "Error al escanear"
        }
    }

    @ViewBuilder
    private var honestyBadges: some View {
        let showSkipped = progress.skippedCloudCount > 0
        let showPartial = progress.partialAssetCount > 0
        let showErrors = progress.errorCount > 0
        let showCached = hasCachedItems

        if showSkipped || showPartial || showErrors || showCached {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    if showSkipped {
                        infoChip(
                            icon: "icloud.slash",
                            text: String.localizedStringWithFormat(
                                String(localized: "scan.skipped_cloud"),
                                Int64(progress.skippedCloudCount)
                            ),
                            tint: .secondary
                        )
                    }
                    if showPartial {
                        infoChip(
                            icon: "circle.lefthalf.filled",
                            text: "Parciales: \(progress.partialAssetCount)",
                            tint: .orange
                        )
                    }
                    if showCached {
                        let dateText = MediaFormatting.shortDate(oldestCachedDate)
                        let label = dateText.map { "En caché (\($0))" } ?? String(localized: "browser.badge.cached")
                        infoChip(
                            icon: "clock.arrow.circlepath",
                            text: label,
                            tint: .blue
                        )
                    }
                    if showErrors {
                        infoChip(
                            icon: "exclamationmark.circle",
                            text: "No verificados: \(progress.errorCount)",
                            tint: .red
                        )
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func infoChip(icon: String, text: String, tint: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.12), in: .capsule)
    }
}
