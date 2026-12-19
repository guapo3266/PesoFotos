import PesoFotosCore
import SwiftUI

/// "Delete everything heavier than X": picks a size threshold and sends every matching item of the
/// current filter to the delete queue (or just selects them to fine-tune by hand).
struct SizeThresholdSheet: View {
    let items: [MediaAssetItem]
    let filterTitle: String
    let onQueue: (Set<String>) -> Void
    let onSelect: (Set<String>) -> Void

    @Environment(\.dismiss) private var dismiss
    /// Decimal megabytes, matching how `ByteCountFormatStyle(.file)` prints sizes.
    @AppStorage("sizeThreshold.megabytes") private var thresholdMB: Double = 100

    private static let bytesPerMB: Double = 1_000_000
    private static let presetsMB: [Double] = [10, 50, 100, 250, 500, 1_000, 2_000]
    private static let minimumMB: Double = 1

    private var thresholdBytes: Int64 {
        Int64(thresholdMB * Self.bytesPerMB)
    }

    private var matches: [MediaAssetItem] {
        MediaQueryEngine.items(items, heavierThan: thresholdBytes)
    }

    private var maximumMB: Double {
        let largest = items.reduce(Int64(0)) { max($0, $1.localBytes) }
        return max(Self.presetsMB.last ?? 2_000, (Double(largest) / Self.bytesPerMB).rounded(.up))
    }

    /// Logarithmic slider: small thresholds stay precise while multi-GB videos remain reachable.
    private var sliderBinding: Binding<Double> {
        Binding(
            get: { log10(min(max(thresholdMB, Self.minimumMB), maximumMB)) },
            set: { thresholdMB = Self.niceRounded(pow(10, $0)) }
        )
    }

    var body: some View {
        let matching = matches
        let matchingBytes = matching.reduce(Int64(0)) { $0 + max(0, $1.localBytes) }
        let matchingIDs = Set(matching.map(\.id))

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Más de \(MediaFormatting.bytes(thresholdBytes))")
                            .font(.largeTitle.bold().monospacedDigit())
                            .contentTransition(.numericText())
                        Text("Filtro actual: \(filterTitle)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    Slider(value: sliderBinding, in: log10(Self.minimumMB)...log10(maximumMB)) {
                        Text("Tamaño mínimo")
                    } minimumValueLabel: {
                        Text(MediaFormatting.bytes(Int64(Self.minimumMB * Self.bytesPerMB)))
                            .font(.caption2)
                    } maximumValueLabel: {
                        Text(MediaFormatting.bytes(Int64(maximumMB * Self.bytesPerMB)))
                            .font(.caption2)
                    }

                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(Self.presetsMB, id: \.self) { preset in
                                Button {
                                    thresholdMB = preset
                                } label: {
                                    Text(MediaFormatting.bytes(Int64(preset * Self.bytesPerMB)))
                                        .font(.subheadline.weight(.medium))
                                        .padding(.horizontal, 4)
                                }
                                .buttonStyle(.glass)
                                .tint(thresholdMB == preset ? Color.accentColor : nil)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)

                    HStack(spacing: 12) {
                        Image(systemName: matching.isEmpty ? "checkmark.circle" : "scalemass.fill")
                            .font(.title)
                            .foregroundStyle(matching.isEmpty ? Color.green : Color.red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(matching.isEmpty ? "Nada pesa tanto" : "\(matching.count) elementos")
                                .font(.headline)
                                .contentTransition(.numericText())
                            Text(matching.isEmpty ? "Baja el umbral para ver más." : "\(MediaFormatting.bytes(matchingBytes)) en total")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .glassEffect(.regular, in: .rect(cornerRadius: 18))

                    Text("Se añaden a la cola de borrado para que los revises. Al confirmar, Fotos pide permiso y los mueve a «Eliminados hace poco» durante 30 días.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .animation(.snappy(duration: 0.2), value: thresholdMB)
            }
            .safeAreaBar(edge: .bottom) {
                VStack(spacing: 10) {
                    Button(role: .destructive) {
                        onQueue(matchingIDs)
                        dismiss()
                    } label: {
                        Label(
                            matching.isEmpty ? "Añadir a la cola de borrado" : "Añadir \(matching.count) a la cola de borrado",
                            systemImage: "trash"
                        )
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.red)
                    .controlSize(.large)
                    .disabled(matching.isEmpty)

                    Button {
                        onSelect(matchingIDs)
                        dismiss()
                    } label: {
                        Text("Solo seleccionarlos")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .disabled(matching.isEmpty)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            }
            .navigationTitle("Por tamaño")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") {
                        dismiss()
                    }
                }
            }
        }
    }

    /// Rounds to two significant digits (e.g. 137 → 140, 1 234 → 1 200) so the slider lands on readable sizes.
    private static func niceRounded(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return minimumMB }
        let magnitude = pow(10, floor(log10(value)) - 1)
        return max(minimumMB, (value / magnitude).rounded() * magnitude)
    }
}
