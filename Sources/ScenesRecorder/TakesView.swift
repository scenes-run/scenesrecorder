import ScenesRecorderCore
import SwiftUI

/// The takes of all sessions, the ones that still need an upload first.
struct TakesView: View {
    @Bindable var model: AppModel

    var body: some View {
        let store = model.store
        let takes = (store.currentTakes + store.unpaired(project: model.project?.id))
            .filter { $0.status != .discarded }
            .sorted { a, b in
                a.isOutstanding != b.isOutstanding ? a.isOutstanding : a.createdAt > b.createdAt
            }
        VStack(spacing: 0) {
            HStack {
                Text("Takes").stageText(12.5, weight: .semibold)
                Spacer()
                if store.currentTakes.contains(where: { $0.status == .failed }) {
                    Button("Retry") { store.retryFailed() }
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
                            TakeRow(take: take, model: model)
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

/// Reads the approvals and reviews from Scenes again.
private struct SyncButton: View {
    let model: AppModel

    var body: some View {
        if model.syncing {
            ProgressView().controlSize(.small).frame(width: 28, height: 26)
        } else {
            BarButton(
                symbol: "arrow.triangle.2.circlepath", label: "Sync with Scenes.run",
                tint: model.syncError == nil ? Theme.muted : Theme.record
            ) {
                Task { await model.syncScenes() }
            }
            .disabled(model.projectID == nil)
        }
    }
}

private struct TakeRow: View {
    let take: Take
    let model: AppModel
    private var store: TakeStore { model.store }
    @State private var confirmUpload = false
    @State private var uploadError: String?
    @State private var hover = false

    private var progress: UploadProgress? { store.uploadingID == take.id ? store.uploadProgress : nil }

    var body: some View {
        HStack(spacing: 9) {
            TakeStatusIcon(take: take, progress: progress)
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
                HStack(spacing: 5) {
                    Text(take.lastError ?? take.lineTitle)
                        .stageText(10.5, color: take.lastError == nil ? Theme.muted : Theme.record)
                        .lineLimit(1)
                        .help(take.lastError ?? take.lineTitle)
                    if let progress {
                        Spacer(minLength: 4)
                        Text(progress.fraction, format: .percent.precision(.fractionLength(0)).rounded(rule: .down))
                            .font(Theme.rounded(10.5, weight: .medium)).monospacedDigit()
                            .foregroundStyle(Theme.accent)
                            .fixedSize()
                            .help("\(progress.sent.formatted(.byteCount(style: .file))) of \(progress.total.formatted(.byteCount(style: .file)))")
                    }
                }
            }
            if take.owner == nil || take.status == .refused {
                Button("Upload…") { confirmUpload = true }
                    .buttonStyle(QuietButtonStyle())
                    .fixedSize()
                    .alert("Upload this take to \(model.account?.workspace ?? "Scenes.run")?", isPresented: $confirmUpload) {
                        Button("Cancel", role: .cancel) {}
                        Button("Upload") {
                            do {
                                try store.confirmUpload(take, project: model.project?.id)
                            } catch {
                                uploadError = error.localizedDescription
                            }
                        }
                    } message: {
                        Text("\(take.projectSlug) · \(take.lineCode) · Take \(take.takeNumber)")
                        if let reason = take.lastError { Text(reason) }
                    }
                    .alert("Could not queue this take.", isPresented: Binding(
                        get: { uploadError != nil }, set: { if !$0 { uploadError = nil } }
                    )) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text(uploadError ?? "")
                    }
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
    var progress: UploadProgress?

    var body: some View {
        Group {
            switch take.status {
            case .uploaded:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good)
            case .uploading:
                // Scenes stores the file after its last byte: the spinner is back.
                if let progress, progress.sent < progress.total {
                    ProgressRing(fraction: progress.fraction)
                } else {
                    ProgressView().controlSize(.mini).tint(Theme.accent)
                }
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

struct ProgressRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(Theme.accent.opacity(0.22), lineWidth: 2)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 12, height: 12)
        .animation(.linear(duration: 0.25), value: fraction)
        .accessibilityHidden(true)
    }
}
