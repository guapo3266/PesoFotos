import PesoFotosCore
import SwiftUI

struct FilterChipsBar: View {
    let selectedFilter: MediaCategoryFilter
    let stats: [MediaCategoryFilter: FilterStats]
    let onSelect: (MediaCategoryFilter) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(MediaCategoryFilter.allCases) { filter in
                    let filterStat = stats[filter] ?? FilterStats()
                    let isSelected = filter == selectedFilter

                    Button {
                        onSelect(filter)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(MediaFormatting.filterTitle(filter))
                                    .font(.caption.weight(.semibold))
                                Text("\(filterStat.count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(isSelected ? .white.opacity(0.9) : .secondary)
                            }
                            Text(MediaFormatting.bytes(filterStat.totalLocalBytes))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(isSelected ? .white : .primary)
                        .background(
                            isSelected ? Color.accentColor : Color(.tertiarySystemFill),
                            in: .capsule
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        "\(MediaFormatting.filterTitle(filter)), \(filterStat.count) elementos, \(MediaFormatting.bytes(filterStat.totalLocalBytes))"
                    )
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }
}
