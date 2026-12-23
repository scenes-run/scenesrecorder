import StudioRecorderCore
import SwiftUI

/// The takes of all sessions, the ones that still need an upload first.
struct TakesView: View {
    @Bindable var model: AppModel

    var body: some View {
        let store = model.store
        let takes = store.takes
            .filter { $0.status != .discarded }
            .sorted { a, b in
                a.isOutstanding != b.isOutstanding ? a.isOutstanding : a.createdAt > b.createdAt
            }
        VStack(spacing: 0) {
            HStack {
                Text("Takes").stageText(12.5, weight: .semibold)
                Spacer()
                if store.failedCount > 0 {
                    Button("Retry") { store.retryNow() }
                        .buttonStyle(PrimaryButtonStyle(tint: Theme.accent, filled: false, compact: true))
                        .fixedSize()
                }
                SyncButton(model: model)
                BarButton(symbol: "folder", label: "Show in Finder") {
                    NSWorkspace.shared.open(Folders.recordings)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            if let error = model.syncError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .stageText(10.5, color: Theme.record)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            if takes.isEmpty {
                Image(systemName: "film.stack")
                    .font(.system(size: 22))
                    .foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(takes) { take in
                            TakeRow(take: take, store: store)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(width: 340, height: (takes.isEmpty ? 162 : min(420, CGFloat(takes.count) * 46 + 52)) + (model.syncError == nil ? 0 : 36))
        .background(Theme.stage)
    }
}

/// Reads the approvals and reviews from Studio again.
private struct SyncButton: View {
    let model: AppModel

    var body: some View {
        if model.syncing {
            ProgressView().controlSize(.small).frame(width: 28, height: 26)
        } else {
            BarButton(
                symbol: "arrow.triangle.2.circlepath", label: "Sync with Studio",
                tint: model.syncError == nil ? Theme.muted : Theme.record
            ) {
                Task { await model.syncStudio() }
            }
            .disabled(model.projectID == nil)
        }
    }
}

private struct TakeRow: View {
    let take: Take
    let store: TakeStore
    @State private var hover = false

    var body: some View {
        HStack(spacing: 9) {
            TakeStatusIcon(take: take, uploading: store.uploadingID == take.id)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(take.lineCode).font(Theme.mono(10.5, weight: .semibold)).foregroundStyle(Theme.text)
                    if take.takeNumber > 1 {
                        Text("take \(take.takeNumber)").stageText(10.5, color: Theme.faint)
                    }
                    Spacer(minLength: 4)
                    if take.hasVoice == true {
                        Image(systemName: "mic.fill").font(.system(size: 9)).foregroundStyle(Theme.faint)
                            .accessibilityLabel("Microphone")
                    }
                    Text(formatSpan(take.durationS)).font(Theme.rounded(10.5, weight: .medium)).foregroundStyle(Theme.faint)
                }
                Text(take.lastError.map { $0 } ?? take.lineTitle)
                    .stageText(10.5, color: take.lastError == nil ? Theme.muted : Theme.record)
                    .lineLimit(1)
                    .help(take.lastError ?? take.lineTitle)
            }
            if hover {
                BarButton(symbol: "magnifyingglass", label: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([store.url(of: take)])
                }
                if take.status == .pending || take.status == .failed || take.status == .refused {
                    BarButton(symbol: "trash", label: "Discard") { store.discard(take.id) }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(hover ? Theme.raised : .clear)
        .onHover { hover = $0 }
    }
}

struct TakeStatusIcon: View {
    let take: Take
    var uploading = false

    var body: some View {
        Group {
            switch take.status {
            case .uploaded:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good)
            case .uploading:
                ProgressView().controlSize(.mini).tint(Theme.accent)
            case .pending, .recording:
                Image(systemName: "arrow.up.circle").foregroundStyle(Theme.accent)
            case .failed:
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.accent)
            case .refused:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.record)
            case .discarded:
                Image(systemName: "xmark.circle").foregroundStyle(Theme.faint)
            }
        }
        .font(.system(size: 13))
        .frame(width: 16, height: 16)
    }
}
