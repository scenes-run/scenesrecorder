import Carbon.HIToolbox
import ScenesRecorderCore
import SwiftUI

/// Over this many seconds past the slot, the clock turns red.
private let overLimitS = 3.0

struct SessionView: View {
    @Bindable var model: AppModel
    @Bindable var session: Session
    @AppStorage("textScale") private var scale = 1.0

    var body: some View {
        VStack(spacing: 0) {
            SessionBar(model: model, session: session)
            LineStrip(session: session, store: model.store)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            if session.phase == .done {
                DoneView(model: model, session: session)
            } else if let line = session.line {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        CurrentLine(session: session, line: line, scale: scale)
                        UpcomingLines(lines: session.upcoming, session: session, scale: scale)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.never)
                ActionBar(model: model, session: session)
            }
        }
        .background(SessionKeys(model: model, session: session, scale: $scale))
    }
}

// MARK: - Top bar

private struct SessionBar: View {
    @Bindable var model: AppModel
    @Bindable var session: Session

    var body: some View {
        HStack(spacing: 8) {
            StatusPill(session: session).fixedSize()
            VStack(alignment: .leading, spacing: 0) {
                Text(session.scriptTitle).stageText(11.5, weight: .semibold).lineLimit(1)
                Text(session.project.title).stageText(10, color: Theme.faint).lineLimit(1)
            }
            Spacer(minLength: 4)
            SourceButton(model: model, session: session)
            TakesButton(model: model)
            Menu {
                Button("Back to Setup") { Task { await model.endSession() } }
                    .keyboardShortcut(.escape, modifiers: [])
                    .disabled(session.isBusy)
                Button("Restart Script") { session.restart() }
                    .disabled(session.isBusy)
                Toggle("Skip Approved and In Review", isOn: $session.skipCovered)
                Divider()
                Button("Settings…") { model.showSettings = true }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.leading, 78)
        .padding(.trailing, 10)
        .frame(height: 40)
    }
}

private struct StatusPill: View {
    let session: Session

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1, paused: session.takeStart == nil)) { context in
            HStack(spacing: 5) {
                switch session.phase {
                case .recording(let since), .closing(let since, _):
                    Circle().fill(Theme.record).frame(width: 7, height: 7)
                        .opacity(Int(context.date.timeIntervalSince(since) * 2) % 2 == 0 ? 1 : 0.45)
                    Text(formatClock(context.date.timeIntervalSince(since)))
                        .font(Theme.rounded(11.5))
                        .foregroundStyle(Theme.record)
                case .starting, .saving:
                    ProgressView().controlSize(.mini).tint(Theme.muted)
                default:
                    Text("\(min(session.index + 1, session.lines.count))")
                        .font(Theme.rounded(11.5)).foregroundStyle(Theme.text)
                        + Text(" / \(session.lines.count)")
                        .font(Theme.rounded(11.5, weight: .medium)).foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(session.takeStart == nil ? Theme.raised : Theme.record.opacity(0.14)))
        }
    }
}

/// The recorded window and its size; opens the frame and the source list.
private struct SourceButton: View {
    @Bindable var model: AppModel
    let session: Session
    @State private var hover = false

    var body: some View {
        Button { model.showSource.toggle() } label: {
            HStack(spacing: 5) {
                SourceIcon(source: session.source).scaleEffect(0.8).frame(width: 15, height: 15)
                if let size = model.sourceFrame?.size {
                    Text(verbatim: "\(Int(size.width))×\(Int(size.height))")
                        .font(Theme.rounded(10.5, weight: .medium))
                        .foregroundStyle(hover ? Theme.text : Theme.muted)
                }
            }
            .fixedSize()
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Theme.raisedHover : Theme.raised))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(session.sourceProblem == nil ? .clear : Theme.record, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(session.source.subtitle.isEmpty ? session.source.title : "\(session.source.title) · \(session.source.subtitle)")
        .disabled(session.isBusy)
        .onHover { hover = $0 }
        .popover(isPresented: $model.showSource, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                FrameField(model: model)
                    .padding(14)
                    .onChange(of: model.videoHeight) { session.changeSource(session.source) }
                Rectangle().fill(Theme.line).frame(height: 1)
                SourcePicker(model: model, current: session.source) { source in
                    model.choose(source)
                    session.changeSource(source)
                    model.showSource = false
                }
            }
            .frame(width: 520)
            .background(Theme.stage)
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            model.trackSourceFrame()
        }
    }
}

struct TakesButton: View {
    @Bindable var model: AppModel

    var body: some View {
        let store = model.store
        let failed = store.failedCount + store.unpaired(project: model.project?.id).count
        let waiting = store.outstanding.count
        // The connection ended during a session: the uploads wait.
        let alert = failed > 0 || model.loginError != nil
        BarButton(
            symbol: alert ? "exclamationmark.icloud" : (waiting > 0 ? "icloud.and.arrow.up" : "checkmark.icloud"),
            label: "Takes",
            tint: alert ? Theme.record : Theme.muted,
            badge: failed > 0 ? failed : waiting,
            badgeColor: alert ? Theme.record : Theme.accent
        ) { model.showTakes.toggle() }
            .popover(isPresented: $model.showTakes, arrowEdge: .bottom) {
                TakesView(model: model)
            }
    }
}

// MARK: - Line strip

/// The script as segments, as wide as each slot: past lines filled, the
/// current line marked, a red mark where an upload needs attention.
private struct LineStrip: View {
    let session: Session
    let store: TakeStore

    var body: some View {
        let gap: CGFloat = session.lines.count > 40 ? 1 : 2
        let total = session.lines.reduce(0) { $0 + max($1.plannedS, 0.5) }
        GeometryReader { geometry in
            let room = geometry.size.width - gap * CGFloat(max(session.lines.count - 1, 0))
            HStack(spacing: gap) {
                ForEach(session.lines) { line in
                    let takes = store.takes(project: session.project.id, line: line.code)
                    let current = line.index == session.index && session.phase != .done
                    Button {
                        session.move(to: line.index)
                    } label: {
                        Capsule()
                            .fill(color(line: line, takes: takes, current: current))
                            .frame(height: current ? 6 : 4)
                            .frame(maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: max(room * CGFloat(max(line.plannedS, 0.5) / max(total, 1)), 1))
                    .help("\(line.code) · \(line.title)")
                }
            }
        }
        .frame(height: 10)
    }

    private func color(line: LinePlan, takes: [Take], current: Bool) -> Color {
        if current { return session.takeStart == nil ? Theme.accent : Theme.record }
        if takes.contains(where: { $0.status == .refused || $0.status == .failed }) { return Theme.record.opacity(0.8) }
        switch session.state(of: line) {
        case .approved: return Theme.good.opacity(0.7)
        case .inReview: return Theme.accent.opacity(0.45)
        case .open: break
        }
        return Theme.text.opacity(0.14)
    }
}

// MARK: - Current line

private struct CurrentLine: View {
    let session: Session
    let line: LinePlan
    let scale: Double

    var body: some View {
        // The timeline runs on each frame of a take: parse the texts outside it.
        let show = line.show.isEmpty ? nil : markdown(line.show)
        let sentences = line.sentences.isEmpty
            ? [Sentence(text: plainText(line.say), startS: 0, durationS: line.plannedS, mediaID: nil)]
            : line.sentences
        TimelineView(.animation(paused: session.takeStart == nil)) { context in
            let elapsed = session.takeStart.map { context.date.timeIntervalSince($0) }
            VStack(alignment: .leading, spacing: 12) {
                if let problem = session.sourceProblem {
                    Label(problem, systemImage: "eye.slash.fill")
                        .font(.system(size: 12.5 * scale, weight: .semibold))
                        .foregroundStyle(Theme.stage)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.record))
                }
                let state = session.state(of: line)
                if line.chapter != nil || state.isCovered {
                    HStack(spacing: 8) {
                        Text((line.chapter ?? "").uppercased())
                            .font(.system(size: 9.5 * scale, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Theme.faint)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        StateBadge(state: state)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(line.code)
                        .font(Theme.mono(10.5 * scale, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text(line.title)
                        .font(.system(size: 14 * scale, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    LineClockText(line: line, elapsed: elapsed, closing: session.phase.isClosing)
                }
                LineClock(line: line, elapsed: elapsed)
                if let show {
                    Text(show)
                        .font(.system(size: 15 * scale, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .tint(Theme.accent)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ReadingText(line: line, sentences: sentences, elapsed: elapsed,
                            scale: elapsed == nil ? scale : scale * 1.08)
                if let error = session.error, error != session.sourceProblem {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .stageText(11.5, color: Theme.record)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.raised))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(session.takeStart == nil ? Theme.line : Theme.record.opacity(0.55), lineWidth: 1))
        }
    }
}

/// `Approved · S01` or `In review · B1-L3`.
struct StateBadge: View {
    let state: LineState

    var body: some View {
        switch state {
        case .open:
            EmptyView()
        case .approved(let shot):
            badge("Approved", shot, Theme.good)
        case .inReview(let shot):
            badge("In review", shot, Theme.accent)
        }
    }

    private func badge(_ title: String, _ shot: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(title).font(.system(size: 10, weight: .semibold))
            Text(shot).font(Theme.mono(9.5, weight: .semibold)).opacity(0.7)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(Capsule().fill(color.opacity(0.12)))
        .fixedSize()
    }
}

extension Session.Phase {
    var isClosing: Bool {
        if case .closing = self { return true }
        return false
    }
}

/// The time of the take against its slot: `0:07 / 16s`, then `+3s` past it.
private struct LineClockText: View {
    let line: LinePlan
    let elapsed: Double?
    let closing: Bool

    var body: some View {
        if let elapsed {
            let over = elapsed - line.plannedS
            if over > 0 {
                Text("+\(formatSpan(over))")
                    .font(Theme.rounded(12))
                    .foregroundStyle(over > overLimitS ? Theme.record : Theme.accent)
            } else {
                Text(closing ? "\(formatSpan(line.minimumS - elapsed))" : formatClock(elapsed))
                    .font(Theme.rounded(12))
                    .foregroundStyle(closing ? Theme.accent : Theme.text)
                    + Text(" / \(formatSpan(line.plannedS))")
                    .font(Theme.rounded(12, weight: .medium))
                    .foregroundStyle(Theme.faint)
            }
        } else {
            Text(formatSpan(line.plannedS))
                .font(Theme.rounded(12, weight: .medium))
                .foregroundStyle(Theme.muted)
        }
    }
}

/// The slot of the line: the spoken sentences as blocks, the take filling it.
private struct LineClock: View {
    let line: LinePlan
    let elapsed: Double?

    var body: some View {
        GeometryReader { geometry in
            let total = max(line.plannedS, elapsed ?? 0, 0.1)
            let width = geometry.size.width
            let x = { (seconds: Double) in CGFloat(seconds / total) * width }
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line).frame(height: 4)
                ForEach(Array(line.sentences.enumerated()), id: \.offset) { _, sentence in
                    Capsule()
                        .fill(Theme.text.opacity(0.16))
                        .frame(width: max(x(sentence.durationS) - 2, 2), height: 4)
                        .offset(x: x(sentence.startS))
                }
                if let elapsed {
                    Capsule()
                        .fill(fill(elapsed))
                        .frame(width: min(x(elapsed), width), height: 4)
                }
                // The end of the voice: the take never stops before it.
                Rectangle()
                    .fill(Theme.text.opacity(0.5))
                    .frame(width: 1.5, height: 10)
                    .offset(x: min(x(line.minimumS), width - 1.5))
            }
            .frame(height: 10)
        }
        .frame(height: 10)
    }

    private func fill(_ elapsed: Double) -> Color {
        if elapsed > line.plannedS + overLimitS { return Theme.record }
        if elapsed > line.plannedS { return Theme.accent }
        return Theme.text.opacity(0.85)
    }
}

/// The voice-over text with the reading cursor: read words bright, the
/// word being read in the accent colour, the rest muted.
private struct ReadingText: View {
    let line: LinePlan
    let sentences: [Sentence]
    let elapsed: Double?
    let scale: Double

    var body: some View {
        Text(attributed)
            .font(.system(size: 13.5 * scale))
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var attributed: AttributedString {
        guard let elapsed else {
            return AttributedString(
                sentences.map(\.text).joined(separator: " "), attributes: .init([.foregroundColor: NSColor(Theme.muted)]))
        }
        let position = line.position(at: elapsed)
        var result = AttributedString()
        for (index, sentence) in sentences.enumerated() {
            if index > 0 { result += AttributedString(" ") }
            let text = sentence.text
            if index < position.sentence {
                result += styled(text, Theme.text.opacity(0.92))
            } else if index > position.sentence {
                result += styled(text, Theme.faint)
            } else {
                let characters = Array(text)
                let readEnd = min(position.characters, characters.count)
                var wordEnd = readEnd
                if !position.pausing {
                    while wordEnd < characters.count, !characters[wordEnd].isWhitespace { wordEnd += 1 }
                }
                result += styled(String(characters[..<readEnd]), Theme.text)
                result += styled(String(characters[readEnd..<wordEnd]), Theme.accent, underline: true)
                result += styled(String(characters[wordEnd...]), Theme.faint)
            }
        }
        return result
    }

    private func styled(_ text: String, _ color: Color, underline: Bool = false) -> AttributedString {
        var value = AttributedString(text)
        value.foregroundColor = color
        if underline {
            value.underlineStyle = .single
            value.underlineColor = NSColor(Theme.accent.opacity(0.6))
        }
        return value
    }
}

private struct UpcomingLines: View {
    let lines: [LinePlan]
    let session: Session
    let scale: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(lines) { line in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(line.code)
                            .font(Theme.mono(9.5 * scale, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                        Text(line.title)
                            .font(.system(size: 12 * scale, weight: .medium))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        switch session.state(of: line) {
                        case .approved:
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 10 * scale)).foregroundStyle(Theme.good)
                        case .inReview:
                            Image(systemName: "circle.dotted").font(.system(size: 10 * scale)).foregroundStyle(Theme.accent)
                        case .open:
                            EmptyView()
                        }
                        Text(formatSpan(line.plannedS))
                            .font(Theme.rounded(10.5 * scale, weight: .medium))
                            .foregroundStyle(Theme.faint)
                    }
                    if !line.show.isEmpty {
                        Text(plainText(line.show))
                            .font(.system(size: 11.5 * scale))
                            .foregroundStyle(Theme.faint)
                            .lineLimit(2)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }
}

// MARK: - Actions

private struct ActionBar: View {
    let model: AppModel
    let session: Session

    var body: some View {
        // A take keeps its tracks: the microphone key does nothing then.
        ViewThatFits(in: .horizontal) {
            if session.takeStart == nil { controls(microphoneKeys: true) }
            controls(microphoneKeys: false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.stage)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func controls(microphoneKeys: Bool) -> some View {
        let next = Settings.nextShortcut
        let redo = Settings.redoShortcut
        return HStack(spacing: 8) {
            Button { session.redo() } label: {
                HStack(spacing: 6) {
                    Image(systemName: session.takeStart == nil ? "chevron.left" : "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .semibold))
                    Keycaps(shortcut: redo, tint: Theme.faint)
                }
            }
            .buttonStyle(QuietButtonStyle())
            .help(session.takeStart == nil ? "Previous line" : "Redo this take")
            .disabled(session.phase == .starting || session.phase == .saving || (session.takeStart == nil && session.index == 0))

            MicrophoneButton(model: model, showsKeys: microphoneKeys)
                .disabled(session.isBusy)

            Button { session.next() } label: {
                HStack(spacing: 8) {
                    Image(systemName: primarySymbol).font(.system(size: 11, weight: .bold))
                    Text(primaryLabel).lineLimit(1)
                    Spacer(minLength: 0)
                    Keycaps(shortcut: next, tint: session.takeStart == nil ? Theme.stage.opacity(0.7) : Theme.record)
                }
            }
            .buttonStyle(PrimaryButtonStyle(tint: session.takeStart == nil ? Theme.accent : Theme.record,
                                            filled: session.takeStart == nil))
            .disabled(session.phase == .starting || session.phase == .saving || session.phase.isClosing)
        }
    }

    private var primaryLabel: String {
        switch session.phase {
        case .ready: "Record"
        case .starting: "Starting"
        case .recording: "Stop and next"
        case .closing: "Stops after voice"
        case .saving: "Saving"
        case .done: "Done"
        }
    }

    private var primarySymbol: String {
        switch session.phase {
        case .ready: "record.circle"
        case .recording, .closing: "stop.fill"
        default: "ellipsis"
        }
    }
}

// MARK: - Done

private struct DoneView: View {
    @Bindable var model: AppModel
    let session: Session

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(session.lines) { line in
                        let take = model.store.takes(project: session.project.id, line: line.code).last
                        HStack(spacing: 8) {
                            Text(line.code)
                                .font(Theme.mono(10, weight: .semibold))
                                .foregroundStyle(Theme.faint)
                                .frame(width: 52, alignment: .leading)
                            Text(line.title).stageText(12, color: Theme.muted).lineLimit(1)
                            Spacer(minLength: 4)
                            if take == nil, session.state(of: line).isCovered {
                                StateBadge(state: session.state(of: line))
                            } else if let take {
                                Text(formatSpan(take.durationS))
                                    .font(Theme.rounded(11, weight: .medium))
                                    .foregroundStyle(take.durationS > line.plannedS + overLimitS ? Theme.accent : Theme.muted)
                                TakeStatusIcon(take: take)
                            } else {
                                Text("—").stageText(11, color: Theme.faint)
                            }
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                        .onTapGesture { session.move(to: line.index) }
                    }
                }
                .padding(.horizontal, 6)
            }
            HStack(spacing: 8) {
                Button("Restart") { session.restart() }.buttonStyle(QuietButtonStyle())
                Button("End Session") { Task { await model.endSession() } }.buttonStyle(PrimaryButtonStyle())
            }
            .padding(14)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
    }
}

// MARK: - Keys of the window

/// Keys while the recorder window is the key window: `Space` and `Return` do
/// the main shortcut, `Esc` drops the running take or goes back to setup,
/// the arrows move between lines, `+` and `-` change the text size. A local
/// monitor sees them without a focused view.
private struct SessionKeys: View {
    let model: AppModel
    let session: Session
    @Binding var scale: Double
    @State private var monitor: Any?

    var body: some View {
        Color.clear
            .onAppear {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    handle(event) ? nil : event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.window is RecorderPanel,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        else { return false }
        if model.showTakes || model.showSource {
            guard event.keyCode == kVK_Escape else { return false }
            model.showTakes = false
            model.showSource = false
            return true
        }
        switch Int(event.keyCode) {
        case kVK_Space, kVK_Return:
            if !event.isARepeat { session.next() }
        case kVK_Escape:
            guard !event.isARepeat else { return true }
            if session.takeStart != nil {
                session.redo()
            } else if !session.isBusy {
                Task { await model.endSession() }
            }
        case kVK_RightArrow, kVK_DownArrow:
            session.move(to: session.index + 1)
        case kVK_LeftArrow, kVK_UpArrow:
            session.move(to: session.index - 1)
        default:
            guard let key = event.charactersIgnoringModifiers, ["+", "=", "-"].contains(key) else { return false }
            let step = key == "-" ? -0.1 : 0.1
            scale = min(max(((scale + step) * 10).rounded() / 10, 0.7), 1.8)
        }
        return true
    }
}

func markdown(_ text: String) -> AttributedString {
    (try? AttributedString(
        markdown: text,
        options: .init(allowsExtendedAttributes: true, interpretedSyntax: .inlineOnlyPreservingWhitespace,
                       failurePolicy: .returnPartiallyParsedIfPossible)))
        ?? AttributedString(text)
}
