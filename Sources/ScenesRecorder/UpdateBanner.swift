import ScenesRecorderCore
import SwiftUI

/// Offers a new version and shows its progress. Hidden without one.
struct UpdateBanner: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let updater = model.updater
        VStack(spacing: 0) {
            if let release = updater.release {
                HStack(spacing: 9) {
                    icon(updater.phase).frame(width: 16, height: 16)
                    Text(title(updater.phase, version: release.version))
                        .stageText(12.5, weight: .medium)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    action(updater, release)
                    if updater.phase != .installing {
                        BarButton(symbol: "xmark", label: updater.isUpdating ? "Cancel" : "Not Now") { updater.dismiss() }
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.accent.opacity(0.12)))
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .padding(.bottom, 12)
                .accessibilityElement(children: .contain)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .clipped()
        .animation(.snappy(duration: 0.3), value: updater.release)
    }

    private func title(_ phase: Updater.Phase, version: AppVersion) -> String {
        switch phase {
        case .available: "Version \(version) is available"
        case .downloading, .installing: "Updating to \(version)…"
        case .failed(let error): error.message
        }
    }

    @ViewBuilder private func icon(_ phase: Updater.Phase) -> some View {
        switch phase {
        case .available:
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 15)).foregroundStyle(Theme.accent)
        case .downloading(let fraction) where fraction > 0:
            ProgressRing(fraction: fraction)
        case .downloading, .installing:
            ProgressView().controlSize(.mini).tint(Theme.accent)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(Theme.record)
        }
    }

    @ViewBuilder private func action(_ updater: Updater, _ release: AppRelease) -> some View {
        switch updater.phase {
        case .available: button("Update") { updater.update() }
        case .failed(.download), .failed(.invalid): button("Try Again") { updater.update() }
        case .failed(.replace): button("Download") { NSWorkspace.shared.open(release.diskImage) }
        case .downloading, .installing, .failed(.system): EmptyView()
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(PrimaryButtonStyle(compact: true))
            .fixedSize()
            .disabled(model.starting)
    }
}
