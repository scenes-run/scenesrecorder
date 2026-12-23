import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var next = Settings.nextShortcut
    @State private var redo = Settings.redoShortcut
    @State private var microphone = Settings.microphoneShortcut
    @State private var codec = Settings.codec
    @State private var frameRate = Settings.frameRate
    @State private var studiotools = Settings.studiotoolsURL.path

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Settings").stageText(13, weight: .semibold)
                Spacer()
                BarButton(symbol: "xmark", label: "Close") { model.showSettings = false }
            }
            FieldRow(label: "Shortcuts") {
                VStack(spacing: 6) {
                    shortcutRow("Record, stop and next", $next) { Settings.nextShortcut = $0 }
                    shortcutRow("Redo, previous line", $redo) { Settings.redoShortcut = $0 }
                    shortcutRow("Microphone", $microphone) { Settings.microphoneShortcut = $0 }
                    if HotkeyCenter.shared.needsAccessibility {
                        HStack {
                            Label("fn needs Accessibility", systemImage: "exclamationmark.triangle.fill")
                                .stageText(11.5, color: Theme.accent)
                            Spacer()
                            Button("Allow") { Permissions.requestAccessibility() }
                                .buttonStyle(PrimaryButtonStyle(compact: true)).fixedSize()
                        }
                    }
                }
            }
            FieldRow(label: "Microphone") {
                FieldMenu(title: model.microphone.device?.name ?? "No microphone") {
                    MicrophoneDevices(model: model)
                }
            }
            FieldRow(label: "Video") {
                HStack(spacing: 8) {
                    Picker("", selection: $codec) {
                        ForEach(VideoCodec.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("", selection: $frameRate) {
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: codec) { Settings.codec = codec }
                .onChange(of: frameRate) { Settings.frameRate = frameRate }
            }
            FieldRow(label: "studiotools") {
                HStack(spacing: 6) {
                    Text(studiotools)
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Choose…") { chooseStudiotools() }.buttonStyle(QuietButtonStyle()).fixedSize()
                }
            }
        }
        .padding(16)
        .frame(width: 340)
        .background(Theme.stage)
    }

    private func shortcutRow(_ title: String, _ value: Binding<Shortcut>, save: @escaping (Shortcut) -> Void) -> some View {
        HStack {
            Text(title).stageText(12, color: Theme.muted)
            Spacer()
            ShortcutRecorder(shortcut: value) {
                save($0)
                HotkeyCenter.shared.reload()
            }
        }
    }

    private func chooseStudiotools() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = Settings.studiotoolsURL
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Settings.studiotoolsURL = url
        studiotools = url.path
        Task { await model.loadProjects() }
    }
}

/// A keycap button; a click waits for the next key and its modifiers.
struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut
    let onChange: (Shortcut) -> Void
    @State private var listening = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            listening ? stop() : listen()
        } label: {
            Group {
                if listening {
                    Text("Press keys").stageText(11, weight: .medium, color: Theme.accent)
                } else {
                    Keycaps(shortcut: shortcut, tint: Theme.text)
                }
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 86, minHeight: 26)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Theme.raised)
                    .strokeBorder(listening ? Theme.accent : Theme.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .onDisappear { stop() }
    }

    private func listen() {
        listening = true
        HotkeyCenter.shared.setPaused(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                stop()
                return nil
            }
            let value = Shortcut(event: event)
            // A shortcut needs a modifier, so that typing never fires it.
            guard value.fn || value.control || value.option || value.command else { return nil }
            shortcut = value
            onChange(value)
            stop()
            return nil
        }
    }

    private func stop() {
        listening = false
        HotkeyCenter.shared.setPaused(false)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
