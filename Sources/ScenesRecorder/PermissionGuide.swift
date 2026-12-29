import SwiftUI

/// The steps to give one macOS permission, and what the app does with it.
struct PermissionGuide: View {
    let model: AppModel
    let permission: Permission
    @State private var requested: Bool
    /// macOS has the grant, but the running app cannot use it.
    @State private var needsReopen = false

    init(model: AppModel, permission: Permission) {
        self.model = model
        self.permission = permission
        _requested = State(initialValue: permission.wasRequested)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image(systemName: permission.symbol)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 56, height: 56)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Theme.accent.opacity(0.12)))
                    .accessibilityHidden(true)
                Text("Allow \(permission.name)").stageText(19, weight: .semibold)
                reasons
                steps
                VStack(spacing: 8) {
                    Button(action: advance) { Text(actionTitle) }
                        .buttonStyle(PrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                    if permission != .screenRecording {
                        Button("Not Now") { model.skipPendingPermission() }
                            .buttonStyle(QuietButtonStyle())
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
            .frame(maxWidth: 312)
            .padding(.horizontal, 24)
            .padding(.top, 36)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .task { await follow() }
    }

    // MARK: Why

    private var reasons: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch permission {
            case .screenRecording:
                reason("macwindow", "Record the window that you choose")
                reason("speaker.wave.2.fill", "Record the system sound")
            case .accessibility:
                reason("keyboard", "Start and stop takes from any app") {
                    Keycaps(shortcut: Settings.nextShortcut)
                }
                reason("arrow.up.left.and.arrow.down.right", "Set the size of the recorded window")
            case .microphone:
                reason("waveform", "Record your voice on its own track")
            }
        }
    }

    private func reason(
        _ symbol: String, _ text: String, @ViewBuilder detail: () -> some View = { EmptyView() }
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.muted)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(text).stageText(13, color: Theme.muted)
            detail()
        }
    }

    // MARK: How

    private var steps: some View {
        VStack(spacing: 0) {
            step(1, done: needsReopen) {
                if requested {
                    Text("Open **System Settings**")
                } else {
                    Text("Select **Open System Settings** in the macOS message")
                }
            }
            divider
            step(2, done: needsReopen) {
                HStack(spacing: 6) {
                    Text("Turn on")
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 22, height: 22)
                        .overlay(RoundedRectangle(cornerRadius: 4.5).strokeBorder(Theme.line, lineWidth: 1).padding(2))
                        .accessibilityHidden(true)
                    Text("**ScenesRecorder**")
                    Spacer(minLength: 4)
                    SettingsSwitch(isOn: needsReopen)
                }
            }
            if permission == .screenRecording {
                divider
                step(3, done: false) {
                    if needsReopen {
                        Text("Reopen **ScenesRecorder**")
                    } else {
                        Text("Select **Quit & Reopen**")
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.raised))
    }

    private var divider: some View {
        Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 44)
    }

    private func step(_ number: Int, done: Bool, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 12) {
            Group {
                if done {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                } else {
                    Text("\(number)").font(Theme.rounded(11.5))
                }
            }
            .foregroundStyle(done ? Theme.good : Theme.accent)
            .frame(width: 20, height: 20)
            .background(Circle().fill((done ? Theme.good : Theme.accent).opacity(0.14)))
            content()
                .stageText(13, color: done ? Theme.muted : Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : "")
    }

    // MARK: Actions

    private var actionTitle: String {
        if needsReopen { return "Reopen ScenesRecorder" }
        return requested ? "Open System Settings" : "Continue"
    }

    private func advance() {
        if needsReopen { return NSApp.reopen() }
        permission.request()
        requested = true
    }

    /// Follow the switch in System Settings while the steps show.
    private func follow() async {
        while !Task.isCancelled {
            model.refreshPermissions()
            if permission.isAllowed { return NSApp.activate() }
            if permission == .screenRecording, requested, !needsReopen,
               await ScreenRecordingCheck.allowedAfterReopen() {
                needsReopen = true
                NSApp.activate()
            }
            try? await Task.sleep(for: .seconds(1.5))
        }
    }
}

/// The switch of System Settings. It turns on again and again until it is on.
private struct SettingsSwitch: View {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if isOn || reduceMotion {
            knob(on: true)
        } else {
            PhaseAnimator([false, true]) { on in
                knob(on: on)
            } animation: { on in
                .snappy(duration: 0.3).delay(on ? 0.7 : 1.6)
            }
        }
    }

    private func knob(on: Bool) -> some View {
        Capsule()
            .fill(on ? Color(nsColor: .controlAccentColor) : Theme.text.opacity(0.2))
            .frame(width: 32, height: 18)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(.white).padding(2)
            }
            .accessibilityHidden(true)
    }
}

private extension Permission {
    var name: String {
        switch self {
        case .screenRecording: "Screen Recording"
        case .accessibility: "Accessibility"
        case .microphone: "Microphone"
        }
    }

    var symbol: String {
        switch self {
        case .screenRecording: "rectangle.dashed.badge.record"
        case .accessibility: "accessibility"
        case .microphone: "mic.fill"
        }
    }
}
