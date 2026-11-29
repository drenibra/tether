import AppKit
import SwiftUI
import TetherCore

enum Theme {
    static let width: CGFloat = 308
    static let maxListHeight: CGFloat = 430

    // Colour is reserved for state, so a glance is enough to read the board.
    static let working = Color(red: 0.45, green: 0.68, blue: 1.0)
    static let needs = Color(red: 1.0, green: 0.71, blue: 0.26)
    static let done = Color(red: 0.38, green: 0.84, blue: 0.63)
    static let text = Color.white.opacity(0.93)
    static let muted = Color.white.opacity(0.52)
    static let faint = Color.white.opacity(0.28)
    static let rowFill = Color.white.opacity(0.065)
}

extension TaskStatus {
    var color: Color {
        switch self {
        case .working: return Theme.working
        case .needsInput: return Theme.needs
        case .finished: return Theme.done
        case .idle, .paused: return Theme.muted
        }
    }
}

// MARK: - Root

struct OverlayRoot: View {
    @EnvironmentObject var store: BoardStore
    var onSize: (CGSize) -> Void

    var body: some View {
        Group {
            if store.collapsed { PillView() } else { BoardView() }
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct BoardView: View {
    @EnvironmentObject var store: BoardStore
    @State private var listHeight: CGFloat = 0

    var body: some View {
        let tasks = store.openTasks
        VStack(spacing: 0) {
            HeaderView()
            if !store.hooksInstalled { ConnectBanner() }
            if tasks.isEmpty {
                EmptyState()
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(tasks) { task in
                            TaskRow(task: task)
                                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 2)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .frame(height: min(max(listHeight, 1), Theme.maxListHeight))
            }
            AddTaskField()
            FooterView()
        }
        .frame(width: Theme.width)
        .background(Color.black.opacity(0.30))
        .overlay {
            if store.count(.needsInput) > 0 { AttentionBorder() }
        }
        .animation(.snappy(duration: 0.28), value: tasks.map(\.id))
    }
}

/// A slow amber outline around the whole panel while something is waiting on the user.
struct AttentionBorder: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bright = false

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Theme.needs, lineWidth: 1.5)
            .allowsHitTesting(false)
            // Scoped to opacity: a resize landing in the same frame must not start pulsing too.
            .animation(reduceMotion ? nil : .easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                $0.opacity(bright || reduceMotion ? 0.95 : 0.4)
            }
            .onAppear { bright = true }
    }
}

// MARK: - Header and collapsed pill

struct HeaderView: View {
    @EnvironmentObject var store: BoardStore

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                SummaryChips()
                Spacer(minLength: 0)
            }
            .padding(.leading, 14)
            .padding(.trailing, 40)
            DragHandle()
            HStack {
                Spacer()
                IconButton(symbol: "chevron.up", help: "Collapse") { store.collapsed = true }
            }
            .padding(.trailing, 8)
        }
        .frame(height: 38)
    }
}

struct SummaryChips: View {
    @EnvironmentObject var store: BoardStore
    var compact = false

    var body: some View {
        let needs = store.count(.needsInput)
        let working = store.count(.working)
        let finished = store.count(.finished)
        HStack(spacing: compact ? 8 : 10) {
            if needs + working + finished == 0 {
                let open = store.openTasks.count
                Text(open == 0 ? "Tether" : "\(open) to do")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.muted)
            }
            if needs > 0 { chip(needs, compact ? nil : (needs == 1 ? "needs you" : "need you"), Theme.needs) }
            if working > 0 { chip(working, compact ? nil : "working", Theme.working) }
            if finished > 0 { chip(finished, compact ? nil : "finished", Theme.done) }
        }
        .lineLimit(1)
    }

    private func chip(_ count: Int, _ word: String?, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(word.map { "\(count) \($0)" } ?? "\(count)")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(color)
        }
    }
}

/// The collapsed form: counts plus the one line most worth seeing. Click to open, drag to move.
struct PillView: View {
    @EnvironmentObject var store: BoardStore

    var body: some View {
        let tasks = store.openTasks
        let needing = tasks.first { $0.status == .needsInput }
        let headline = needing ?? tasks.first { $0.isFocus }
        HStack(spacing: 9) {
            SummaryChips(compact: true)
            if let headline {
                Text(clip(headline.title, 30))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(needing != nil ? Theme.needs : Theme.text)
                    .lineLimit(1)
            }
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.faint)
        }
        .padding(.horizontal, 13)
        .frame(height: 34)
        .background(Color.black.opacity(0.30))
        .overlay {
            if needing != nil { AttentionBorder() }
        }
        .overlay(DragHandle(onClick: { store.collapsed = false }))
    }

    private func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? text.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…" : text
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(hovering ? Theme.text : Theme.muted)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.14 : 0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

// MARK: - Task row

struct TaskRow: View {
    @EnvironmentObject var store: BoardStore
    let task: TaskItem
    @State private var checking = false
    @State private var editing = false
    @State private var draft = ""
    @State private var openFailed = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            checkbox.padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                if task.isFocus {
                    Text("NOW")
                        .font(.system(size: 9, weight: .heavy))
                        .tracking(1.2)
                        .foregroundStyle(Theme.text)
                }
                title
                // A plain to-do is just its title and checkbox.
                if task.isLinked || task.status != .idle { StatusLine(task: task) }
                if let detail = task.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(task.status == .needsInput ? Theme.text : Theme.muted)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if openFailed {
                    // A click that does nothing is worse than one that says why.
                    Text("Couldn't find this session. It may have been deleted, or its app isn't running.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.needs)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let progress = task.progress {
                    ProgressLine(done: progress.done, total: progress.total,
                                 step: task.status == .working ? task.activeStep : nil,
                                 color: task.status == .finished ? Theme.done : Theme.working)
                        .padding(.top, 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Clicking a linked task takes you to its Claude session.
            .contentShape(Rectangle())
            .onTapGesture(perform: openSession)
            .help(task.isLinked ? "Open this Claude session" : "")
            menu
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 9)
        .background(background)
        .contextMenu { actions }
    }

    private var title: some View {
        Group {
            if editing {
                TextField("Title", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($titleFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { editing = false; store.releaseKeyboard?() }
                    .onAppear { titleFocused = true }
            } else {
                Text(task.title)
                    .strikethrough(checking, color: Theme.muted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(checking ? Theme.muted : Theme.text)
    }

    private var checkbox: some View {
        Button {
            guard !checking else { return }
            withAnimation(.snappy(duration: 0.18)) { checking = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { store.complete(task.id) }
        } label: {
            ZStack {
                Circle().strokeBorder(checking ? Theme.done : Color.white.opacity(0.42), lineWidth: 1.5)
                if checking {
                    Circle().fill(Theme.done)
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Color.black.opacity(0.75))
                }
            }
            .frame(width: 18, height: 18)
            .contentShape(Rectangle().inset(by: -5))
        }
        .buttonStyle(.plain)
        .help("Done: remove from view")
    }

    private var menu: some View {
        Menu { actions } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.faint)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func openSession() {
        guard task.isLinked, !editing else { return }
        if store.open(task.id) {
            openFailed = false
        } else {
            withAnimation(.snappy(duration: 0.2)) { openFailed = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                withAnimation(.snappy(duration: 0.2)) { openFailed = false }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if task.isLinked {
            Button("Open Claude session", action: openSession)
            Divider()
        }
        Button(task.isFocus ? "Stop focusing on this" : "Focus on this now") { store.toggleFocus(task.id) }
        Button("Rename…", action: beginRename)
        if task.isLinked {
            Divider()
            Button("Unlink from Claude session") { store.unlink(task.id) }
        }
        Divider()
        Button("Remove", role: .destructive) { store.remove(task.id) }
    }

    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return ZStack {
            if task.status == .needsInput {
                shape.fill(Theme.needs.opacity(0.17))
                shape.strokeBorder(Theme.needs.opacity(0.5), lineWidth: 1)
            } else if task.isFocus {
                shape.fill(Color.white.opacity(0.13))
                shape.strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
            } else {
                shape.fill(Theme.rowFill)
            }
        }
    }

    private func beginRename() {
        draft = task.title
        editing = true
        OverlayPanel.shared?.makeKey()
    }

    private func commitRename() {
        store.rename(task.id, to: draft)
        editing = false
        store.releaseKeyboard?()
    }
}

/// The one line that says what Claude is doing with this task.
struct StatusLine: View {
    let task: TaskItem

    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            let now = context.date
            let quiet = task.status == .working && now.timeIntervalSince(task.lastEventAt) > 600
            HStack(spacing: 5) {
                icon(quiet: quiet)
                Text(label(now: now, quiet: quiet))
                    .font(.system(size: 11, weight: task.status == .needsInput ? .bold : .medium))
                    .foregroundStyle(quiet ? Theme.muted : task.status.color)
                    .lineLimit(1)
                if let project = task.project {
                    Text("·").foregroundStyle(Theme.faint)
                    Text(project)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    @ViewBuilder private func icon(quiet: Bool) -> some View {
        switch task.status {
        case .working:
            if quiet { symbol("moon.zzz.fill", Theme.muted) } else { WorkingSpinner() }
        case .needsInput: symbol("hand.raised.fill", Theme.needs)
        case .finished: symbol("checkmark.circle.fill", Theme.done)
        case .paused: symbol("pause.circle.fill", Theme.muted)
        case .idle: symbol(task.isLinked ? "link" : "circle.dashed", Theme.muted)
        }
    }

    private func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).font(.system(size: 10, weight: .semibold)).foregroundStyle(color)
    }

    private func label(now: Date, quiet: Bool) -> String {
        let since = elapsed(from: task.statusSince, to: now)
        switch task.status {
        case .working:
            if quiet { return "Quiet for \(elapsed(from: task.lastEventAt, to: now) ?? "a while")" }
            return since.map { "Claude is working · \($0)" } ?? "Claude is working"
        case .needsInput:
            return since.map { "Claude needs you · \($0)" } ?? "Claude needs you"
        case .finished:
            return since.map { "Claude finished · \($0) ago" } ?? "Claude finished"
        case .paused:
            return "Paused"
        case .idle:
            return task.isLinked ? "Linked to Claude" : "To do"
        }
    }

    /// "3m", "1h 20m". Nil in the first minute, when a number would only flicker.
    private func elapsed(from: Date, to: Date) -> String? {
        let seconds = Int(to.timeIntervalSince(from))
        guard seconds >= 60 else { return nil }
        if seconds < 3600 { return "\(seconds / 60)m" }
        return "\(seconds / 3600)h \((seconds % 3600) / 60)m"
    }
}

struct WorkingSpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spin = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.72)
            .stroke(Theme.working, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            .frame(width: 10, height: 10)
            .animation(reduceMotion ? nil : .linear(duration: 1.1).repeatForever(autoreverses: false)) {
                $0.rotationEffect(.degrees(spin ? 360 : 0))
            }
            .onAppear { spin = true }
    }
}

struct ProgressBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(color).frame(width: max(geo.size.width * min(max(fraction, 0), 1), fraction > 0 ? 4 : 0))
            }
        }
        .frame(height: 4)
        .animation(.snappy(duration: 0.3), value: fraction)
    }
}

/// Claude's own step list for the session, as a bar: "3/5" and the step in hand.
struct ProgressLine: View {
    let done: Int
    let total: Int
    let step: String?
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                ProgressBar(fraction: Double(done) / Double(max(total, 1)), color: color)
                Text("\(done)/\(total)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.muted)
            }
            if let step, !step.isEmpty {
                Text(step)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
        }
    }
}

// MARK: - Empty state, connect, add, footer

struct EmptyState: View {
    @EnvironmentObject var store: BoardStore

    var body: some View {
        VStack(spacing: 4) {
            Text("Nothing on your plate")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.text)
            Text(store.hooksInstalled
                 ? "Start a task in Claude and it shows up here."
                 : "Add something below to keep it in view.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 18)
    }
}

struct ConnectBanner: View {
    @EnvironmentObject var store: BoardStore

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Claude isn't connected")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("Connect to track sessions here.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            Button("Connect") { store.requestConnect?() }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.black.opacity(0.85))
                .padding(.horizontal, 11)
                .frame(height: 24)
                .background(Capsule().fill(Color.white.opacity(0.92)))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }
}

struct AddTaskField: View {
    @EnvironmentObject var store: BoardStore
    @State private var text = ""

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.muted)
            TextField("Add something to remember", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.text)
                .onSubmit {
                    store.addManual(text)
                    text = ""
                    store.releaseKeyboard?()
                }
                .onExitCommand {
                    text = ""
                    store.releaseKeyboard?()
                }
        }
        .padding(.horizontal, 11)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.05)))
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

/// Today's tally. Ticking things off should feel like it adds up to something.
struct FooterView: View {
    @EnvironmentObject var store: BoardStore

    var body: some View {
        let done = store.doneToday
        let open = store.openTasks.count
        if done > 0 || store.undoID != nil {
            VStack(spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.done)
                    Text("\(done) done today")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                    if store.undoID != nil {
                        Button("Undo") { store.undoComplete() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.text)
                    }
                }
                ProgressBar(fraction: Double(done) / Double(max(done + open, 1)), color: Theme.done)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
    }
}
