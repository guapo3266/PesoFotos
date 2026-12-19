import SwiftUI

struct FloatingQueueBar: View {
    let queuedCount: Int
    let queuedBytes: Int64
    let isSelecting: Bool
    let selectedCount: Int
    let onAddSelectedToQueue: () -> Void
    let onClearSelection: () -> Void
    let onReviewQueue: () -> Void

    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glassNamespace

    private var shouldShow: Bool {
        queuedCount > 0 || isSelecting
    }

    var body: some View {
        if shouldShow {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    if isSelecting {
                        selectionControls
                    } else {
                        queueSummaryPill
                        reviewButton
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .opacity(appearsActive ? 1.0 : 0.72)
            .animation(reduceMotion ? .none : .snappy(duration: 0.25), value: isSelecting)
            .animation(reduceMotion ? .none : .snappy(duration: 0.25), value: queuedCount)
        }
    }

    private var queueSummaryPill: some View {
        HStack(spacing: 8) {
            Image(systemName: "trash.circle.fill")
                .font(.title3)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(queuedCount) en cola")
                    .font(.subheadline.weight(.semibold))
                Text(MediaFormatting.bytes(queuedBytes))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("queueSummary", in: glassNamespace)
        .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
    }

    private var reviewButton: some View {
        Button {
            onReviewQueue()
        } label: {
            Text("queue.action.review")
                .fontWeight(.semibold)
                .padding(.horizontal, 6)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .glassEffectID("primaryAction", in: glassNamespace)
        .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
    }

    private var selectionControls: some View {
        HStack(spacing: 10) {
            Button {
                onClearSelection()
            } label: {
                Text("Limpiar")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .disabled(selectedCount == 0)
            .glassEffectID("secondaryAction", in: glassNamespace)

            Button {
                onAddSelectedToQueue()
            } label: {
                Text(selectedCount > 0 ? "Añadir \(selectedCount) a cola" : "Selecciona elementos")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(selectedCount == 0)
            .glassEffectID("primaryAction", in: glassNamespace)

            if queuedCount > 0 {
                Button {
                    onReviewQueue()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .accessibilityLabel("Revisar cola de borrado (\(queuedCount))")
                .glassEffectID("queueBadge", in: glassNamespace)
            }
        }
    }
}
