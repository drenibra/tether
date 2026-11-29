import Foundation

/// What a task is doing right now, from the user's point of view.
public enum TaskStatus: String, Codable, Sendable {
    /// A plain to-do, or a linked session with nothing happening.
    case idle
    /// Claude is working.
    case working
    /// Claude is blocked until the user answers or approves something.
    case needsInput
    /// Claude finished its turn.
    case finished
    /// Work stopped part-way: the user interrupted, or the session closed.
    case paused
}

/// One item of Claude's own task list for a session; drives the progress bar.
public struct Step: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case pending, active, done }
    public var id: String
    public var title: String
    public var state: State

    public init(id: String, title: String, state: State) {
        self.id = id
        self.title = title
        self.state = state
    }
}

/// Where a session is running, so a task can take the user back to it.
public struct SessionOrigin: Codable, Equatable, Sendable {
    /// The Claude Code process that ran the hook.
    public var claudePID: Int32?
    /// "claude-desktop" for the Claude app, "cli" for a terminal.
    public var entrypoint: String?
    /// The Claude app's own id for the session ("local_…"); its session links use this.
    public var hostSessionID: String?
    /// The app the session was started from: the Claude app, or a terminal.
    public var bundleID: String?
    /// The running app that owns the session, found by walking up from `claudePID`.
    public var appPID: Int32?
    /// For the Claude app: the profile folder of the instance that holds the session.
    /// It survives an app restart, unlike `appPID`.
    public var dataDir: String?

    public init() {}

    public var isEmpty: Bool { self == SessionOrigin() }

    /// Takes every value `other` knows, keeping what it does not.
    public mutating func merge(_ other: SessionOrigin) {
        if let v = other.claudePID { claudePID = v }
        if let v = other.entrypoint, !v.isEmpty { entrypoint = v }
        if let v = other.hostSessionID, !v.isEmpty { hostSessionID = v }
        if let v = other.bundleID, !v.isEmpty { bundleID = v }
        if let v = other.appPID { appPID = v }
        if let v = other.dataDir, !v.isEmpty { dataDir = v }
    }

    /// Reads the header line the hook script puts in front of each event.
    public init(header: String) {
        for field in header.split(separator: "\t") {
            guard let eq = field.firstIndex(of: "=") else { continue }
            let value = String(field[field.index(after: eq)...])
            guard !value.isEmpty else { continue }
            switch field[..<eq] {
            case "ppid": claudePID = Int32(value)
            case "entry": entrypoint = value
            case "host": hostSessionID = value
            case "bundle": bundleID = value
            default: break
            }
        }
    }
}

public struct TaskItem: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    public var title: String
    /// True once the user renamed the task; Claude's own session title no longer replaces it.
    public var titleEdited = false
    /// The Claude session this task follows. `nil` for a plain to-do or an unlinked task.
    public var sessionID: String?
    public var cwd: String?
    public var transcriptPath: String?
    public var status: TaskStatus = .idle
    /// One line of context for the status ("Wants to run: npm test").
    public var detail: String?
    public var steps: [Step] = []
    /// The tool Claude is waiting on permission for, while `status == .needsInput`.
    public var waitingTool: String?
    /// A question Claude attached to the end of its turn.
    public var pendingAsk: String?
    public var pendingBlocked = false
    public var createdAt: Date
    public var statusSince: Date
    public var lastEventAt: Date
    /// Set when the user ticks the task off; ticked tasks are hidden.
    public var completedAt: Date?
    public var isFocus = false
    /// Where the session runs. Optional so boards saved before this existed still load.
    public var origin: SessionOrigin?

    public init(title: String, sessionID: String? = nil, now: Date = Date()) {
        self.title = title
        self.sessionID = sessionID
        self.createdAt = now
        self.statusSince = now
        self.lastEventAt = now
    }

    public var isLinked: Bool { sessionID != nil }
    public var isOpen: Bool { completedAt == nil }

    /// A short project name taken from the session's folder.
    public var project: String? {
        guard let cwd, !cwd.isEmpty, !cwd.contains("/scratch-workspaces/") else { return nil }
        let parts = cwd.split(separator: "/").map(String.init)
        if let w = parts.firstIndex(of: "worktrees"), w >= 2, parts[w - 1] == ".claude" {
            return parts[w - 2]
        }
        return parts.last
    }

    public var progress: (done: Int, total: Int)? {
        guard !steps.isEmpty else { return nil }
        return (steps.filter { $0.state == .done }.count, steps.count)
    }

    public var activeStep: String? {
        steps.first { $0.state == .active }?.title
    }
}

public enum TetherID {
    /// The app's bundle identifier, also the prefix for the names below.
    public static let bundle = "io.github.drenibra.tether"
    /// Posted by `Tether --open <session>` to ask the running overlay to open a session.
    public static let openRequest = bundle + ".open"
}

public struct Board: Codable, Equatable, Sendable {
    public var tasks: [TaskItem] = []
    /// Sessions the user unlinked. Their events are ignored from then on.
    public var unlinkedSessions: [String] = []
    /// When off, new Claude sessions are not added automatically.
    public var autoLink = true

    public init() {}
}

public enum BoardEffect: Equatable, Sendable {
    case none
    case needsInput(UUID)
    case finished(UUID)
}

/// One Claude Code hook invocation, as delivered on the hook's stdin.
public struct HookEvent: @unchecked Sendable {
    public var name: String
    public var sessionID: String
    public var date: Date
    public var cwd: String?
    public var transcriptPath: String?
    public var prompt: String?
    /// The session's own title, when Claude Code has one.
    public var sessionTitle: String?
    public var toolName: String?
    public var toolInput: [String: Any]?
    public var toolResponse: Any?
    public var message: String?
    public var notificationType: String?
    public var reason: String?
    /// Present when the event comes from a subagent rather than the main session.
    public var agentID: String?
    /// Where the session is running, from the hook script's header line.
    public var origin = SessionOrigin()

    public init(
        name: String, sessionID: String, date: Date = Date(), cwd: String? = nil,
        transcriptPath: String? = nil, prompt: String? = nil, sessionTitle: String? = nil, toolName: String? = nil,
        toolInput: [String: Any]? = nil, toolResponse: Any? = nil, message: String? = nil,
        notificationType: String? = nil, reason: String? = nil, agentID: String? = nil
    ) {
        self.name = name
        self.sessionID = sessionID
        self.date = date
        self.cwd = cwd
        self.transcriptPath = transcriptPath
        self.prompt = prompt
        self.sessionTitle = sessionTitle
        self.toolName = toolName
        self.toolInput = toolInput
        self.toolResponse = toolResponse
        self.message = message
        self.notificationType = notificationType
        self.reason = reason
        self.agentID = agentID
    }

    public init?(data: Data, date: Date) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = obj["hook_event_name"] as? String,
              let sid = obj["session_id"] as? String, !sid.isEmpty
        else { return nil }
        self.init(
            name: name, sessionID: sid, date: date,
            cwd: obj["cwd"] as? String,
            transcriptPath: obj["transcript_path"] as? String,
            prompt: obj["prompt"] as? String,
            sessionTitle: obj["session_title"] as? String,
            toolName: obj["tool_name"] as? String,
            toolInput: obj["tool_input"] as? [String: Any],
            toolResponse: obj["tool_response"],
            message: obj["message"] as? String,
            notificationType: obj["notification_type"] as? String,
            reason: obj["reason"] as? String,
            agentID: obj["agent_id"] as? String
        )
    }
}
