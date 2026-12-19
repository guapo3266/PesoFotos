import PesoFotosCore
import SwiftUI
import UIKit

struct PermissionView: View {
    @Environment(AppStore.self) private var appStore
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(.systemGroupedBackground),
                    Color(.secondarySystemGroupedBackground)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            switch appStore.authorizationState {
            case .notDetermined:
                notDeterminedContent
            case .denied:
                deniedContent
            case .restricted:
                restrictedContent
            case .authorized, .limited:
                EmptyView()
            }
        }
    }

    private var notDeterminedContent: some View {
        VStack(spacing: 24) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 96, height: 96)
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(.tint)
            }

            VStack(spacing: 10) {
                Text("permission.title")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                Text("permission.subtitle")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)

            VStack(alignment: .leading, spacing: 12) {
                permissionPoint(
                    icon: "icloud.slash",
                    text: "Nunca descarga archivos guardados solo en iCloud."
                )
                permissionPoint(
                    icon: "arrow.up.arrow.down",
                    text: "Ordena tus videos y fotos reales de mayor a menor tamaño."
                )
                permissionPoint(
                    icon: "trash",
                    text: "Agrupa lo que elijas en una cola antes del único diálogo de borrado de iOS."
                )
            }
            .padding(18)
            .frame(maxWidth: 420, alignment: .leading)
            .background(.regularMaterial, in: .rect(cornerRadius: 20))
            .padding(.horizontal, 20)

            Spacer()

            Button {
                Task {
                    await appStore.requestAuthorization()
                }
            } label: {
                Group {
                    if appStore.isRequestingPermission {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("permission.allow")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(appStore.isRequestingPermission)
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
        }
    }

    private var deniedContent: some View {
        ContentUnavailableView {
            Label {
                Text("permission.denied.title")
            } icon: {
                Image(systemName: "photo.badge.exclamationmark")
            }
        } description: {
            Text("permission.denied.body")
        } actions: {
            Button {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                openURL(url)
            } label: {
                Text("permission.open_settings")
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
        }
        .padding()
    }

    private var restrictedContent: some View {
        ContentUnavailableView {
            Label {
                Text("permission.restricted.title")
            } icon: {
                Image(systemName: "lock.shield")
            }
        } description: {
            Text("permission.restricted.body")
        }
        .padding()
    }

    private func permissionPoint(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: 24)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
        }
    }
}

#Preview("No determinado") {
    let deps = AppDependencies.preview()
    PermissionView()
        .environment(AppStore(library: deps.library, limitedPickerPresenter: deps.limitedPickerPresenter))
}
