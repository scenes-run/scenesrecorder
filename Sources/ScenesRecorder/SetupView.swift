import ScenesRecorderCore
import SwiftUI

struct SetupView: View {
    @Bindable var model: AppModel
    @State private var pickingSource = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if let account = model.account {
                    Button { model.showSettings = true } label: {
                        Label(account.workspace, systemImage: "person.crop.circle")
                            .stageText(11.5, weight: .medium, color: Theme.muted)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help(account.user)
                }
                Spacer()
                if model.account?.canUpload == true { TakesButton(model: model) }
                BarButton(symbol: "gearshape", label: "Settings") { model.showSettings = true }
            }
            .padding(.leading, 78)
            .padding(.trailing, 10)
            .frame(height: 40)

            if model.account?.canUpload == true {
                recordingSetup
            } else {
                signIn
            }
        }
        .task {
            if model.account == nil && model.loginError == nil { await model.connect() }
        }
    }

    private var signIn: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 80, height: 80)
                .accessibilityHidden(true)
            Text("ScenesRecorder").stageText(19, weight: .semibold)
            if model.connecting {
                ProgressView().controlSize(.small)
                if model.browserLogin != nil {
                    Button("Cancel") { model.cancelSignIn() }
                        .buttonStyle(QuietButtonStyle())
                        .keyboardShortcut(.cancelAction)
                }
            } else if let account = model.account {
                Text("Takes for \(account.workspace) need Writer access.")
                    .stageText(12, color: Theme.muted)
                Button { Task { await model.signInAgain() } } label: {
                    Label("Sign In Again", systemImage: "arrow.up.right")
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                Button("Sign Out") { Task { await model.signOut() } }
                    .buttonStyle(QuietButtonStyle())
            } else {
                if let message = model.loginError {
                    Text(message).stageText(12, color: Theme.muted)
                }
                Button {
                    Task { await model.connect(interactive: !model.restoreFailed) }
                } label: {
                    Label(model.restoreFailed ? "Try Again" : "Sign In with Scenes.run",
                          systemImage: model.restoreFailed ? "arrow.clockwise" : "arrow.up.right")
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                if model.restoreFailed {
                    Button("Sign Out") { Task { await model.signOut() } }
                        .buttonStyle(QuietButtonStyle())
                }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 250)
        .padding(.bottom, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var recordingSetup: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !model.screenRecordingAllowed || !model.accessibilityAllowed {
                        PermissionRows(model: model)
                    }
                    ScriptField(model: model)
                    FieldRow(label: "Source") {
                        SourceCard(model: model) { pickingSource = true }
                            .popover(isPresented: $pickingSource, arrowEdge: .trailing) {
                                SourcePicker(model: model) { source in
                                    model.choose(source)
                                    pickingSource = false
                                }
                            }
                    }
                    FrameField(model: model)
                    if let error = model.startError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .stageText(11.5, color: Theme.record)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.never)

            HStack(spacing: 8) {
                MicrophoneButton(model: model)
                Button {
                    Task { await model.start() }
                } label: {
                    HStack(spacing: 7) {
                        if model.starting { ProgressView().controlSize(.small).tint(Theme.stage) }
                        Text("Start")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!model.canStart)
                .opacity(model.canStart ? 1 : 0.45)
            }
            .padding(14)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
        .task {
            async let projects: Void = model.loadProjects()
            async let sources: Void = model.loadSources()
            _ = await (projects, sources)
            if !Task.isCancelled { Task { await model.autostartIfAsked() } }
        }
    }
}

// MARK: - Permissions

private struct PermissionRows: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 6) {
            if !model.screenRecordingAllowed {
                row("Screen Recording", symbol: "rectangle.dashed.badge.record") {
                    Permissions.requestScreenRecording()
                }
            }
            if !model.accessibilityAllowed {
                row("Accessibility", symbol: "keyboard") { Permissions.requestAccessibility() }
            }
        }
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            let before = model.screenRecordingAllowed
            model.refreshPermissions()
            if !before, model.screenRecordingAllowed { Task { await model.loadSources() } }
        }
    }

    private func row(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Theme.accent).frame(width: 18)
            Text(title).stageText(12.5, weight: .medium)
            Spacer()
            Button("Allow", action: action)
                .buttonStyle(PrimaryButtonStyle(compact: true))
                .fixedSize()
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.accent.opacity(0.08)))
    }
}

// MARK: - Script

private struct ScriptField: View {
    @Bindable var model: AppModel

    var body: some View {
        FieldRow(label: "Script") {
            VStack(alignment: .leading, spacing: 6) {
                projectMenu
                scriptMenu
                summary
            }
        }
    }

    @ViewBuilder private var projectMenu: some View {
        switch model.projects {
        case .idle, .loading:
            placeholder("Projects")
        case .failed(let message):
            failure(message) { Task { await model.loadProjects() } }
        case .loaded(let projects) where projects.isEmpty:
            HStack {
                Text("No projects").stageText(12, color: Theme.muted)
                Link("Open Scenes.run", destination: URL(string: "https://app.scenes.run")!)
                    .stageText(12.5, color: Theme.accent)
                Spacer()
                BarButton(symbol: "arrow.clockwise", label: "Refresh Projects") {
                    Task { await model.loadProjects() }
                }
            }
        case .loaded(let projects):
            FieldMenu(title: model.project?.title ?? "Project") {
                let recording = projects.filter { $0.kind == "custom" }
                let other = projects.filter { $0.kind != "custom" }
                if recording.isEmpty || other.isEmpty {
                    items(projects)
                } else {
                    Section("Custom") { items(recording) }
                    Section("Other") { items(other) }
                }
            }
        }
    }

    private func items(_ projects: [StudioProject]) -> some View {
        ForEach(projects) { project in
            Button(project.title) { Task { await model.selectProject(project.id) } }
        }
    }

    @ViewBuilder private var scriptMenu: some View {
        if let local = model.localScript {
            FieldMenu(title: local.name, detail: "File") { scriptItems }
        } else {
            switch model.bundle {
            case .idle:
                EmptyView()
            case .loading:
                placeholder("Scripts")
            case .failed(let message):
                failure(message) {
                    if let id = model.projectID { Task { await model.selectProject(id) } }
                }
            case .loaded(let bundle):
                if let script = model.script {
                    FieldMenu(title: script.label, detail: "v\(script.version)", dot: statusColor(script.status)) {
                        scriptItems
                    }
                } else if bundle.scripts.isEmpty {
                    Button { model.openScriptFile() } label: {
                        Label("Open Script File…", systemImage: "doc.text")
                    }
                    .buttonStyle(PrimaryButtonStyle(filled: false))
                } else {
                    FieldMenu(title: "Script") { scriptItems }
                }
            }
        }
    }

    @ViewBuilder private var scriptItems: some View {
        ForEach(model.bundle.value?.scripts ?? []) { script in
            Button("\(script.label) · v\(script.version)") { model.selectScript(script.id) }
        }
        Divider()
        Button("Open File…") { model.openScriptFile() }
    }

    @ViewBuilder private var summary: some View {
        let lines = model.lines
        if !lines.isEmpty {
            let total = lines.reduce(0) { $0 + $1.plannedS }
            let voiced = lines.filter(\.timedByVoice).count
            let open = zip(lines, model.lineStates).filter { line, base in
                !model.store.state(of: line, project: model.projectID ?? "", base: base, readAt: model.bundle.value?.readAt).isCovered
            }.count
            HStack(spacing: 10) {
                Label("\(lines.count)", systemImage: "list.bullet")
                if open < lines.count {
                    Label("\(open) to record", systemImage: "record.circle")
                }
                Label(formatClock(total), systemImage: "clock")
                if voiced > 0 {
                    Label(voiced == lines.count ? "Voice" : "Voice \(voiced)/\(lines.count)", systemImage: "waveform")
                }
            }
            .labelStyle(CompactLabel())
            .padding(.leading, 2)
            .padding(.top, 2)
        } else if model.script != nil || model.localScript != nil {
            Text("No timed lines").stageText(11.5, color: Theme.faint).padding(.leading, 2)
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "approved": Theme.good
        case "review": Theme.accent
        default: Theme.faint
        }
    }

    private func placeholder(_ title: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini).tint(Theme.muted)
            Text(title).stageText(12.5, color: Theme.faint)
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.raised))
    }

    private func failure(_ message: String, retry: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.record)
            Text(message).stageText(11.5, color: Theme.muted).lineLimit(2)
            Spacer()
            BarButton(symbol: "arrow.clockwise", label: "Retry", action: retry)
        }
        .padding(.leading, 10)
        .padding(.trailing, 2)
        .frame(minHeight: 30)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.raised))
    }
}

private struct CompactLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 9.5, weight: .semibold))
            configuration.title.font(Theme.rounded(11, weight: .medium))
        }
        .foregroundStyle(Theme.faint)
    }
}

// MARK: - Source

private struct SourceCard: View {
    @Bindable var model: AppModel
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                Color.black.opacity(0.35)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        if let source = model.source, let image = model.thumbnails[source.id] {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).padding(6)
                        } else {
                            Image(systemName: "macwindow").font(.system(size: 22)).foregroundStyle(Theme.faint)
                        }
                    }
                    .clipped()
                HStack(spacing: 7) {
                    SourceIcon(source: model.source)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model.source?.title ?? "Choose a window").stageText(12, weight: .medium).lineLimit(1)
                        if let subtitle = model.source?.subtitle, !subtitle.isEmpty {
                            Text(subtitle).stageText(10.5, color: Theme.faint).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.faint)
                }
                .padding(.horizontal, 10)
                .frame(height: 38)
            }
            .background(hover ? Theme.raisedHover : Theme.raised)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct SourceIcon: View {
    let source: CaptureSource?

    var body: some View {
        if let icon = source?.icon {
            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
        } else {
            Image(systemName: source?.window == nil && source != nil ? "display" : "macwindow")
                .font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 18, height: 18)
        }
    }
}

/// The windows and displays to record, as thumbnails.
struct SourcePicker: View {
    @Bindable var model: AppModel
    var current: CaptureSource?
    let pick: (CaptureSource) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 12) {
                ForEach(model.sources) { source in
                    Button {
                        pick(source)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.35))
                                if let image = model.thumbnails[source.id] {
                                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).padding(4)
                                }
                            }
                            .aspectRatio(16 / 10, contentMode: .fit)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(source == (current ?? model.source) ? Theme.accent : .clear, lineWidth: 2))
                            HStack(spacing: 5) {
                                SourceIcon(source: source)
                                Text(source.title).stageText(11, weight: .medium).lineLimit(1)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
        }
        .frame(minWidth: 420, idealWidth: 520, minHeight: 260, idealHeight: 420)
        .background(Theme.stage)
        .task { await model.loadSources() }
    }
}

// MARK: - Microphone

/// The input devices as menu items.
struct MicrophoneDevices: View {
    let model: AppModel

    var body: some View {
        let microphone = model.microphone
        item("Automatic", id: nil)
        Divider()
        ForEach(microphone.devices) { item($0.name, id: $0.id) }
    }

    private func item(_ name: String, id: String?) -> some View {
        Toggle(name, isOn: Binding(
            get: { model.microphone.chosenID == id },
            set: { _ in model.chooseMicrophone(id) }))
    }
}

/// Turns the microphone on and off. While a session listens to it, the icon
/// fills with the level of the voice.
struct MicrophoneButton: View {
    let model: AppModel
    var showsKeys = true

    var body: some View {
        let microphone = model.microphone
        Button { model.toggleMicrophone() } label: {
            HStack(spacing: 6) {
                icon(on: microphone.isOn, level: microphone.level ?? 1)
                if showsKeys {
                    Keycaps(shortcut: Settings.microphoneShortcut, tint: microphone.isOn ? Theme.accent : Theme.faint)
                }
            }
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(microphone.isOn ? Theme.accent.opacity(0.12) : Theme.raised))
            .contentShape(Rectangle())
        }
        .buttonStyle(SteadyButtonStyle())
        .contextMenu { MicrophoneDevices(model: model) }
        .help(microphone.isOn ? "Microphone on · \(microphone.device?.name ?? "None")" : "Microphone off")
        .accessibilityLabel("Microphone")
        .accessibilityValue(microphone.isOn ? "On" : "Off")
    }

    private func icon(on: Bool, level: Double) -> some View {
        Image(systemName: on ? "mic.fill" : "mic.slash.fill")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(on ? Theme.accent.opacity(0.45) : Theme.faint)
            .overlay {
                if on {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .mask(alignment: .bottom) {
                            GeometryReader { geometry in
                                Rectangle()
                                    .frame(height: geometry.size.height * level)
                                    .frame(maxHeight: .infinity, alignment: .bottom)
                            }
                        }
                        .animation(.linear(duration: 0.06), value: level)
                }
            }
            .frame(width: 16)
    }
}

/// Keeps its colours when disabled: the level still shows during a take.
private struct SteadyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

// MARK: - Frame

/// The window size (live, resized at once) and the video height.
struct FrameField: View {
    @Bindable var model: AppModel

    var body: some View {
        FieldRow(label: "Frame") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if model.source?.window != nil {
                        FieldMenu(title: sizeLabel, detail: "pt") {
                            ForEach(sizes) { size in
                                Button {
                                    model.resizeSource(to: size)
                                } label: {
                                    if size.size == model.sourceFrame?.size {
                                        Label(size.label, systemImage: "checkmark")
                                    } else {
                                        Text(size.label)
                                    }
                                }
                            }
                        }
                    }
                    FieldMenu(title: model.videoHeight.label) {
                        ForEach(VideoHeight.allCases) { height in
                            Button(height.label) { model.videoHeight = height }
                        }
                    }
                    .frame(maxWidth: model.source?.window != nil ? 96 : .infinity)
                }
                if let error = model.frameError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .stageText(11, color: Theme.record)
                        .padding(.leading, 2)
                } else if let pixels {
                    Text(verbatim: "\(Int(pixels.width)) × \(Int(pixels.height)) · \(Settings.codec.label) · \(Settings.frameRate) fps · Sound\(model.microphone.isOn ? " + Mic" : "")")
                        .font(Theme.rounded(11, weight: .medium))
                        .foregroundStyle(Theme.faint)
                        .padding(.leading, 2)
                }
            }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            model.trackSourceFrame()
        }
    }

    private var sizeLabel: String {
        guard let size = model.sourceFrame?.size else { return "Window" }
        return "\(Int(size.width)) × \(Int(size.height))"
    }

    private var sizes: [WindowSize] {
        guard let window = model.source?.window else { return WindowSize.presets }
        return WindowSizer.fittingSizes(for: window)
    }

    /// The pixel size of the takes for the frame of the source now.
    private var pixels: CGSize? {
        guard let frame = model.sourceFrame else { return nil }
        return outputSize(points: frame.size, scale: WindowSizer.scale(at: frame), height: model.videoHeight)
    }
}
