import SwiftUI
import UIKit

/// Runs `ScanDiagnosticsRunner` and shows where a cold scan spends its time on this device.
struct ScanDiagnosticsSheet: View {
    let runner: ScanDiagnosticsRunner

    @Environment(\.dismiss) private var dismiss
    @State private var step = "Preparando…"
    @State private var report: ScanDiagnosticsReport?
    @State private var didCopy = false

    var body: some View {
        NavigationStack {
            List {
                if let report {
                    reportSections(report)
                } else {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(step)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("Tarda unos segundos. No borra nada ni cambia tus resultados guardados.")
                    }
                }
            }
            .navigationTitle("Diagnóstico de velocidad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") {
                        dismiss()
                    }
                }
                if let report {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: report.text) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Compartir informe")
                    }
                }
            }
        }
        .task {
            for await event in runner.run() {
                switch event {
                case .step(let message):
                    step = message
                case .finished(let finished):
                    report = finished
                }
            }
        }
    }

    @ViewBuilder
    private func reportSections(_ report: ScanDiagnosticsReport) -> some View {
        Section("Conclusiones") {
            ForEach(report.conclusions, id: \.self) { line in
                Text(line)
                    .font(.subheadline)
            }
            Button {
                UIPasteboard.general.string = report.text
                didCopy = true
            } label: {
                Label(didCopy ? "Informe copiado" : "Copiar informe", systemImage: didCopy ? "checkmark" : "doc.on.doc")
            }
        }

        if report.hintValidated > 0 {
            Section("Ruta rápida (\(report.hintValidated) comparados con la medición exacta)") {
                LabeledContent("Solo iCloud sin consulta", value: "\(report.hintCloudSkips) · fallos \(report.hintCloudWrong)")
                LabeledContent("Tamaño del original sin consulta", value: "\(report.hintLocalShortcuts) · fallos \(report.hintLocalWrong)")
                LabeledContent("Necesitan la consulta", value: "\(report.hintNeedsResources)")
                if let hintMs = report.hintMsPerAsset {
                    row("Coste por elemento", milliseconds: hintMs)
                }
            }
        }

        if !report.batchNotes.isEmpty {
            Section("Consulta en lote (privada)") {
                ForEach(report.batchNotes, id: \.self) { note in
                    Text(note)
                        .font(.footnote)
                }
            }
        }

        Section("Peticiones a la vez") {
            let fastest = report.bestConcurrency?.itemsPerSecond ?? 0
            ForEach(report.concurrency) { sample in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(sample.level) a la vez")
                        Spacer()
                        Text("\(ScanDiagnosticsReport.decimal(sample.itemsPerSecond, 0)) por segundo")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                    ProgressView(value: fastest > 0 ? sample.itemsPerSecond / fastest : 0)
                        .tint(sample.itemsPerSecond == fastest ? .green : .accentColor)
                }
            }
        }

        Section("Por elemento, en serie (\(report.sampleCount) de muestra)") {
            row("Lista de archivos (iOS)", milliseconds: report.resourceListMs)
            row("Metadatos de tamaño", milliseconds: report.metadataMs)
            row("Tipos de archivo", milliseconds: report.typeInfoMs)
            row("Buscar elemento", milliseconds: report.assetLookupMs)
            row("Total", milliseconds: report.perAssetMs)
                .fontWeight(.semibold)
        }

        if !report.propertyCosts.isEmpty {
            Section("Recorrer la fototeca (ms por 1000 elementos)") {
                LabeledContent("Base (crear elementos)", value: ScanDiagnosticsReport.decimal(report.baseMsPerThousand, 0))
                    .monospacedDigit()
                ForEach(report.propertyCosts) { cost in
                    LabeledContent(cost.name, value: "+" + ScanDiagnosticsReport.decimal(cost.msPerThousand, 0))
                        .monospacedDigit()
                        .foregroundStyle(cost.usedByScan ? .primary : .secondary)
                }
            }
        }

        if let sequential = report.sequentialResourceMs, let random = report.randomResourceMs {
            Section("Lista de archivos") {
                row("En el orden de la fototeca", milliseconds: sequential)
                row("Al azar", milliseconds: random)
                if let local = report.localResourceMs {
                    row("Elementos locales", milliseconds: local)
                }
                if let cloud = report.cloudResourceMs {
                    row("Solo en iCloud (\(report.sampleCloudOnly) de \(report.sampleEntries))", milliseconds: cloud)
                }
            }
        }

        Section("Fototeca y caché") {
            LabeledContent("Elementos", value: "\(report.libraryCount) (\(report.videoCount) videos)")
            LabeledContent("Recorrer fototeca", value: "\(ScanDiagnosticsReport.decimal(report.enumerationSeconds, 2)) s")
            LabeledContent("Leer caché", value: "\(ScanDiagnosticsReport.decimal(report.cacheLoadSeconds, 2)) s")
            LabeledContent("Escribir caché", value: "\(ScanDiagnosticsReport.decimal(report.cacheWriteMsPerRecord, 3)) ms/registro")
            LabeledContent("Archivos al método lento", value: "\(report.slowResourceCount) de \(report.resourceCount)")
            LabeledContent("Videos abiertos (ProRes)", value: "\(report.proResCandidateCount) de \(report.sampledVideoCount)")
        }

        Section {
            LabeledContent("Dispositivo", value: report.device)
            LabeledContent("Sistema", value: report.systemVersion)
            LabeledContent("Duración", value: "\(ScanDiagnosticsReport.decimal(report.totalSeconds, 1)) s")
        } footer: {
            if !report.keyProbes.isEmpty || !report.runtimeNotes.isEmpty {
                Text("El informe copiado incluye además \(report.keyProbes.count) propiedades internas de Fotos probadas y sus API disponibles.")
            }
        }
    }

    private func row(_ title: String, milliseconds: Double) -> some View {
        LabeledContent(title, value: "\(ScanDiagnosticsReport.decimal(milliseconds, 3)) ms")
            .monospacedDigit()
    }
}
