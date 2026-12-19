import SwiftUI

struct LimitedAccessBanner: View {
    let isPresentingPicker: Bool
    let onManageSelection: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "person.badge.shield.checkmark")
                .font(.title3)
                .foregroundStyle(.orange)

            Text("permission.limited.banner")
                .font(.footnote)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                onManageSelection()
            } label: {
                if isPresentingPicker {
                    ProgressView()
                } else {
                    Text("permission.limited.manage")
                        .font(.footnote.weight(.semibold))
                }
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .disabled(isPresentingPicker)
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}
