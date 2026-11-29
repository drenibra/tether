import AppKit
import Combine
import TetherCore

/// The board the overlay shows, plus everything the user can do to it.
@MainActor
final class BoardStore: ObservableObject {
    @Published private(set) var board: Board
    @Published var collapsed: Bool { didSet { defaults.set(collapsed, forKey: "collapsed") } }
    /// The task that was just ticked off, while "Undo" is on offer.
    @Published private(set) var undoID: UUID?
    @Published private(set) var hooksInstalled = false

    let paths: TetherPaths
    let installer: HookInstaller
    var onEffect: ((BoardEffect) -> Void)?
    /// Asks the user whether to connect Claude Code. Set by the app delegate.
    var requestConnect: (() -> Void)?
    /// Gives the keyboard back to whatever app the user was in.
    var releaseKeyboard: (() -> Void)?

    private let defaults = UserDefaults.standard
    private let persists: Bool
    private var saveWork: DispatchWorkItem?
    private var undoWork: DispatchWorkItem?
    private var probeTimer: Timer?

    init(paths: TetherPaths, board: Board? = nil, persists: Bool = true) {
        self.paths = paths
        self.installer = HookInstaller(paths: paths)
        self.persists = persists
        self.collapsed = persists && UserDefaults.standard.bool(forKey: "collapsed")
        var loaded = board ?? BoardFile.load(paths)
        // Ticked-off tasks are only kept for the "done today" count.
        let cutoff = Date().addingTimeInterval(-2 * 24 * 3600)
        loaded.tasks.removeAll { ($0.completedAt ?? .distantFuture) < cutoff }
        self.board = loaded
        guard persists else { return }
        refreshHooksInstalled()
        probeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.probeInterrupted() }
        }
    }

    // MARK: - Reading

    /// Open tasks in display order: the focused one, then anything that needs the user,
    /// then the rest in the order they were added. The order stays put otherwise.
    var openTasks: [TaskItem] {
        func rank(_ t: TaskItem) -> Int { t.isFocus ? 0 : (t.status == .needsInput ? 1 : 2) }
        return board.tasks.enumerated()
            .filter { $0.element.isOpen }
            .sorted { a, b in
                rank(a.element) != rank(b.element) ? rank(a.element) < rank(b.element) : a.offset < b.offset
            }
            .map(\.element)
    }

    func count(_ status: TaskStatus) -> Int {
        board.tasks.filter { $0.isOpen && $0.status == status }.count
    }

    var doneToday: Int {
        board.tasks.filter { $0.completedAt.map(Calendar.current.isDateInToday) ?? false }.count
    }

    // MARK: - Claude events

    func ingest(_ events: [HookEvent]) {
        guard !events.isEmpty else { return }
        var next = board
        var effects: [BoardEffect] = []
        for event in events {
            let effect = next.apply(event)
            if effect != .none { effects.append(effect) }
            // While the hook's Claude process is alive, note which app it runs inside.
            if let claudePID = event.origin.claudePID, let appPID = SessionOpener.owningAppPID(of: claudePID),
               let i = next.tasks.firstIndex(where: { $0.sessionID == event.sessionID }) {
                next.tasks[i].origin?.appPID = appPID
                if let dataDir = SessionOpener.claudeDataDir(ofApp: appPID) {
                    next.tasks[i].origin?.dataDir = dataDir
                }
            }
        }
        guard next != board else { return }
        board = next
        scheduleSave()
        effects.forEach { onEffect?($0) }
    }

    /// Claude Code sends no event when the user interrupts, so a task would stay "working".
    /// The transcript does record it; check there for tasks that have gone quiet.
    private func probeInterrupted() {
        let now = Date()
        for task in board.tasks where task.isOpen && task.status == .working {
            guard now.timeIntervalSince(task.lastEventAt) > 4, let path = task.transcriptPath else { continue }
            if TranscriptProbe.wasInterrupted(transcriptPath: path) {
                mutate { $0.markInterrupted(task.id, at: now) }
            }
        }
    }

    // MARK: - User actions

    /// Brings up the Claude session behind a task. False when the session cannot be found.
    @discardableResult
    func open(_ id: UUID) -> Bool {
        guard let task = board.tasks.first(where: { $0.id == id }), task.isLinked,
              let origin = SessionOpener.open(task)
        else { return false }
        // Remember anything that had to be looked up, so the next click is instant.
        mutate { board in
            guard let i = board.tasks.firstIndex(where: { $0.id == id }) else { return }
            board.tasks[i].origin = origin
        }
        return true
    }

    /// Same, by Claude session id. Used by `Tether --open`.
    func open(sessionID: String) {
        guard let task = board.tasks.first(where: { $0.sessionID == sessionID }) else { return }
        open(task.id)
    }

    func addManual(_ title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        mutate { $0.tasks.append(TaskItem(title: clean)) }
    }

    func complete(_ id: UUID) {
        mutate { board in
            guard let i = board.tasks.firstIndex(where: { $0.id == id }) else { return }
            board.tasks[i].completedAt = Date()
            board.tasks[i].isFocus = false
        }
        undoID = id
        undoWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.undoID = nil }
        undoWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    func undoComplete() {
        guard let id = undoID else { return }
        undoID = nil
        mutate { board in
            guard let i = board.tasks.firstIndex(where: { $0.id == id }) else { return }
            board.tasks[i].completedAt = nil
        }
    }

    /// Stops following the session but keeps the item as a plain to-do.
    func unlink(_ id: UUID) {
        mutate { board in
            guard let i = board.tasks.firstIndex(where: { $0.id == id }), let session = board.tasks[i].sessionID else { return }
            Self.forget(session, in: &board)
            board.tasks[i].sessionID = nil
            board.tasks[i].origin = nil
            board.tasks[i].cwd = nil
            board.tasks[i].transcriptPath = nil
            board.tasks[i].status = .idle
            board.tasks[i].detail = nil
            board.tasks[i].steps = []
            board.tasks[i].waitingTool = nil
            board.tasks[i].pendingAsk = nil
            board.tasks[i].pendingBlocked = false
        }
    }

    /// Deletes the item. A linked session is unlinked too, so it does not come straight back.
    func remove(_ id: UUID) {
        mutate { board in
            guard let i = board.tasks.firstIndex(where: { $0.id == id }) else { return }
            if let session = board.tasks[i].sessionID { Self.forget(session, in: &board) }
            board.tasks.remove(at: i)
        }
    }

    private static func forget(_ session: String, in board: inout Board) {
        board.unlinkedSessions.append(session)
        if board.unlinkedSessions.count > 500 { board.unlinkedSessions.removeFirst(board.unlinkedSessions.count - 500) }
    }

    func rename(_ id: UUID, to title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        mutate { board in
            guard let i = board.tasks.firstIndex(where: { $0.id == id }) else { return }
            board.tasks[i].title = clean
            board.tasks[i].titleEdited = true
        }
    }

    /// One task at a time can be "now". Choosing it again clears it.
    func toggleFocus(_ id: UUID) {
        mutate { board in
            for i in board.tasks.indices {
                board.tasks[i].isFocus = board.tasks[i].id == id ? !board.tasks[i].isFocus : false
            }
        }
    }

    func setAutoLink(_ on: Bool) {
        mutate { $0.autoLink = on }
    }

    // MARK: - Claude Code connection

    func refreshHooksInstalled() {
        hooksInstalled = installer.isInstalled()
        // Keep the script current with this build while connected.
        if hooksInstalled { try? installer.writeScript() }
    }

    func connect() throws {
        try installer.install()
        refreshHooksInstalled()
    }

    func disconnect() throws {
        try installer.uninstall()
        refreshHooksInstalled()
    }

    // MARK: - Saving

    private func mutate(_ change: (inout Board) -> Void) {
        var next = board
        change(&next)
        guard next != board else { return }
        board = next
        scheduleSave()
    }

    private func scheduleSave() {
        guard persists else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func saveNow() {
        guard persists else { return }
        saveWork?.cancel()
        BoardFile.save(board, paths)
    }
}

/// Watches the events folder and hands new Claude events to the store as they arrive.
@MainActor
final class SpoolWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private let paths: TetherPaths
    private let onEvents: ([HookEvent]) -> Void

    init(paths: TetherPaths, onEvents: @escaping ([HookEvent]) -> Void) {
        self.paths = paths
        self.onEvents = onEvents

        let fd = open(paths.events.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.drain() }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            self.source = source
        }
        // A slow fallback in case a folder notification is ever missed.
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.drain() }
        }
        drain()
    }

    private func drain() {
        let events = EventSpool.drain(paths)
        if !events.isEmpty { onEvents(events) }
    }
}
