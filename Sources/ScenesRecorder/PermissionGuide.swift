import SwiftUI

/// The steps to give one macOS permission, and what the app does with it.
struct PermissionGuide: View {
    let model: AppModel
    let permission: Permission
    /// False in `Previews`, which gives the grant.
    private let follows: Bool
    @State private var grant: Grant

    /// What macOS gave to the app.
    enum Grant {
        case none
        /// Access to other apps, but not to this one.
        case otherApps
        /// The running app cannot use the grant.
        case afterReopen
        case full

        var isGiven: Bool { self == .afterReopen || self == .full }
    }

    init(model: AppModel, permission: Permission, preview: Grant? = nil) {
        self.model = model
        self.permission = permission
        follows = preview == nil
        _grant = State(initialValue: preview ?? .none)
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
                actions
            }
            .frame(maxWidth: 312)
            .padding(.horizontal, 24)
            .padding(.top, 36)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .task { if follows { await follow() } }
    }

    // MARK: Why

    private var reasons: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch permission {
            case .screenRecording:
                reason("macwindow", "Record the window that you choose")
                reason("speaker.wave.2.fill", "Record the system sound")
            case .resize(let app):
                reason("macwindow", "Set the size of \(app.name) windows")
            case .microphone:
                reason("waveform", "Record your voice on its own track")
            }
        }
    }

    private func reason(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.muted)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(text).stageText(13, color: Theme.muted)
        }
    }

    // MARK: How

    private var steps: some View {
        VStack(spacing: 0) {
            step(1) { Text("Open **System Settings**") }
            divider
            if case .resize(let app) = permission, Permission.hasAppChoice {
                if grant == .otherApps {
                    step(2) {
                        Text("Click")
                        Image(systemName: "info.circle").foregroundStyle(Theme.muted)
                        Text("next to")
                        recorder
                    }
                    divider
                    step(3) { add(app) }
                    divider
                    step(4) { always }
                } else {
                    step(2) { add("ScenesRecorder", NSApp.applicationIconImage) }
                    divider
                    step(3) {
                        Text("Click")
                        SettingsButton { Text("Choose Apps") }
                    }
                    divider
                    step(4) { add(app) }
                    divider
                    step(5) { always }
                }
            } else {
                step(2) {
                    Text("Turn on")
                    recorder
                    Spacer(minLength: 4)
                    SettingsSwitch(isOn: grant.isGiven)
                }
            }
            if permission == .screenRecording {
                divider
                step(3, done: grant == .full) {
                    if grant == .afterReopen {
                        Text("Reopen **ScenesRecorder**")
                    } else {
                        Text("Click **Quit & Reopen**")
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.raised))
    }

    /// The + button of a list, and the app to choose there.
    @ViewBuilder private func add(_ name: String, _ icon: NSImage?) -> some View {
        Text("Click")
        SettingsButton { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) }
        Text("then")
        appName(name, icon)
    }

    /// System Settings starts in Applications. Web apps of Chrome, for example,
    /// are in a folder of the person: from Finder, the app can go to the panel.
    @ViewBuilder private func add(_ app: TargetApp) -> some View {
        add(app.name, app.icon)
        if let url = app.url, !["/Applications/", "/System/Applications/"].contains(where: url.path.hasPrefix) {
            Spacer(minLength: 0)
            BarButton(symbol: "folder", label: "Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            .frame(height: 22)
        }
    }

    /// macOS sets a new app to Ask First, which gives no access.
    @ViewBuilder private var always: some View {
        Text("Set it to")
        SettingsButton {
            HStack(spacing: 5) {
                Text("Always")
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold))
            }
        }
    }

    private var recorder: some View { appName("ScenesRecorder", NSApp.applicationIconImage) }

    private func appName(_ name: String, _ icon: NSImage?) -> some View {
        HStack(spacing: 4) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 22, height: 22)
                    .overlay(RoundedRectangle(cornerRadius: 4.5).strokeBorder(Theme.line, lineWidth: 1).padding(2))
                    .accessibilityHidden(true)
            }
            Text(name).fontWeight(.bold).lineLimit(1)
        }
    }

    private var divider: some View {
        Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 44)
    }

    private func step(_ number: Int, done: Bool? = nil, @ViewBuilder content: () -> some View) -> some View {
        let done = done ?? grant.isGiven
        return HStack(spacing: 12) {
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
            HStack(spacing: 5) { content() }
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

    private var actions: some View {
        VStack(spacing: 8) {
            if !grant.isGiven {
                Button("Open System Settings") { permission.request() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            HStack(spacing: 8) {
                if permission != .screenRecording, !grant.isGiven {
                    Button { model.skipPendingPermission() } label: { Text("Not Now").frame(maxWidth: .infinity) }
                        .buttonStyle(QuietButtonStyle())
                        .keyboardShortcut(.cancelAction)
                }
                Button(grant == .afterReopen ? "Reopen ScenesRecorder" : "Continue", action: advance)
                    .buttonStyle(PrimaryButtonStyle(filled: grant.isGiven))
                    .keyboardShortcut(grant.isGiven ? .defaultAction : nil)
                    .disabled(!grant.isGiven)
                    .opacity(grant.isGiven ? 1 : 0.45)
            }
        }
    }

    private func advance() {
        if grant == .afterReopen { NSApp.reopen() } else { model.finishPermission() }
    }

    /// Follow the changes in System Settings while the steps show.
    private func follow() async {
        while !Task.isCancelled {
            model.refreshPermissions()
            let new = await currentGrant()
            if new != grant, !Task.isCancelled {
                grant = new
                if new.isGiven { NSApp.activate() }
            }
            try? await Task.sleep(for: .seconds(1.5))
        }
    }

    private func currentGrant() async -> Grant {
        if permission.isAllowed { return .full }
        if await PermissionCheck.allowedAfterReopen(permission) { return .afterReopen }
        if case .resize = permission, AXIsProcessTrusted() { return .otherApps }
        return .none
    }
}

/// A button of System Settings.
private struct SettingsButton<Label: View>: View {
    @ViewBuilder let label: Label

    var body: some View {
        label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 8)
            .frame(minWidth: 24, minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.text.opacity(0.16)))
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
        case .resize: "Window Resizing"
        case .microphone: "Microphone"
        }
    }

    var symbol: String {
        switch self {
        case .screenRecording: "rectangle.dashed.badge.record"
        case .resize: "arrow.up.left.and.arrow.down.right"
        case .microphone: "mic.fill"
        }
    }
}
