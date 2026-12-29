import ScenesRecorderCore
import SwiftUI

/// The project field. `projectList` shows its list.
struct ProjectField: View {
    let title: String?
    let open: () -> Void

    var body: some View {
        Button(action: open) { FieldLabel(title: title ?? "Project") }
            .buttonStyle(.plain)
            .accessibilityLabel("Project")
            .accessibilityValue(title ?? "")
            .anchorPreference(key: ProjectFieldBounds.self, value: .bounds) { $0 }
    }
}

private struct ProjectFieldBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// Show the projects over this view, under the project field. The list is in
    /// the window itself: a popover of a panel does not get the keys.
    func projectList(
        _ projects: [StudioProject], selected: String?, isPresented: Binding<Bool>,
        choose: @escaping (String) -> Void
    ) -> some View {
        overlayPreferenceValue(ProjectFieldBounds.self) { bounds in
            GeometryReader { geometry in
                if isPresented.wrappedValue, let bounds {
                    let field = geometry[bounds]
                    Color.black.opacity(0.35)
                        .contentShape(Rectangle())
                        .onTapGesture { isPresented.wrappedValue = false }
                        .accessibilityHidden(true)
                    ProjectList(
                        projects: projects, selected: selected,
                        maxHeight: geometry.size.height - field.minY - 12
                    ) { id in
                        isPresented.wrappedValue = false
                        if let id, id != selected { choose(id) }
                    }
                    .frame(width: field.width)
                    .offset(x: field.minX, y: field.minY)
                }
            }
        }
    }
}

private struct ProjectList: View {
    let projects: [StudioProject]
    let selected: String?
    let maxHeight: CGFloat
    /// Called with nil when the person closes the list.
    let choose: (String?) -> Void
    @State private var search = ""
    /// The row that Return chooses.
    @State private var current: String?
    /// The row that an arrow key reached. The pointer does not scroll the list.
    @State private var reached: String?
    /// Where the pointer rests: a row that moves under it is not a choice.
    @State private var pointer = NSEvent.mouseLocation
    @FocusState private var searching: Bool

    private static let rowHeight: CGFloat = 30
    private static let searchHeight: CGFloat = 34

    private var found: [StudioProject] { projects.filter { $0.matches(search) } }

    var body: some View {
        let found = found
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.faint)
                    .accessibilityHidden(true)
                TextField("Search", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .tint(Theme.accent)
                    .focused($searching)
                    .onSubmit { if let current { choose(current) } }
                    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                        move(press.key == .upArrow ? -1 : 1)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        choose(nil)
                        return .handled
                    }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.searchHeight)
            Rectangle().fill(Theme.line).frame(height: 1)
            if found.isEmpty {
                Text("No projects").stageText(12.5, color: Theme.faint).frame(height: 62)
            } else {
                list(found)
            }
        }
        .background(Theme.raisedHover)
        .background(Theme.stage)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 18, y: 8)
        .onAppear {
            current = selected ?? projects.first?.id
            searching = true
        }
        .onChange(of: search) { current = self.found.first?.id }
    }

    private func list(_ found: [StudioProject]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(found) { project in
                        Button { choose(project.id) } label: { row(project) }
                            .buttonStyle(.plain)
                            .onHover { if $0, NSEvent.mouseLocation != pointer { current = project.id } }
                            .accessibilityAddTraits(project.id == selected ? .isSelected : [])
                    }
                }
                .padding(4)
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(
                CGFloat(found.count) * Self.rowHeight + 8, Self.rowHeight * 9.5, maxHeight - Self.searchHeight - 1))
            .onAppear { if let selected { scroll.scrollTo(selected, anchor: .center) } }
            .onChange(of: search) { if let first = self.found.first { scroll.scrollTo(first.id) } }
            .onChange(of: reached) { if let reached { scroll.scrollTo(reached) } }
        }
    }

    private func row(_ project: StudioProject) -> some View {
        HStack(spacing: 8) {
            Text(project.title).stageText(12.5, weight: .medium).lineLimit(1)
            Spacer(minLength: 0)
            if project.id == selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: Self.rowHeight)
        .background(RoundedRectangle(cornerRadius: 6).fill(project.id == current ? Theme.raisedHover : .clear))
        .contentShape(Rectangle())
    }

    private func move(_ step: Int) {
        let found = found
        guard !found.isEmpty else { return }
        let index = found.firstIndex { $0.id == current } ?? (step > 0 ? -1 : found.count)
        current = found[min(max(index + step, 0), found.count - 1)].id
        reached = current
        pointer = NSEvent.mouseLocation
    }
}
