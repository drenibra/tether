import Foundation

extension Board {
    /// Applies one Claude hook event to the board.
    ///
    /// A task is created the first time a session receives a prompt. After that the
    /// session's events move the task between working / needs-you / finished.
    @discardableResult
    public mutating func apply(_ e: HookEvent) -> BoardEffect {
        if unlinkedSessions.contains(e.sessionID) { return .none }
        let found = tasks.firstIndex { $0.sessionID == e.sessionID }

        if e.name == "UserPromptSubmit" {
            let i: Int
            if let found {
                i = found
            } else {
                guard autoLink else { return .none }
                tasks.append(TaskItem(title: Board.title(from: e.prompt ?? ""), sessionID: e.sessionID, now: e.date))
                i = tasks.count - 1
            }
            // A new prompt re-opens a task that was ticked off: there is work in flight again.
            tasks[i].completedAt = nil
            noteContext(i, e)
            if !tasks[i].titleEdited, let title = e.sessionTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                tasks[i].title = Board.clip(title, 80)
            }
            if !tasks[i].steps.isEmpty, tasks[i].steps.allSatisfy({ $0.state == .done }) {
                tasks[i].steps = []
            }
            tasks[i].pendingAsk = nil
            tasks[i].pendingBlocked = false
            transition(i, .working, detail: nil, at: e.date)
            return .none
        }

        // Every other event only updates a task that is already on the board and still open.
        guard let i = found, tasks[i].completedAt == nil else { return .none }
        noteContext(i, e)
        let isSubagent = e.agentID != nil
        let tool = e.toolName ?? ""

        switch e.name {
        case "PreToolUse":
            if !isSubagent, tool == "AskUserQuestion" {
                let question = (e.toolInput?["questions"] as? [[String: Any]])?.first?["question"] as? String
                return needsInput(i, detail: question ?? "Claude has a question for you", tool: tool, at: e.date)
            }
            if !isSubagent, tool == "ExitPlanMode" {
                return needsInput(i, detail: "The plan is ready for your approval", tool: tool, at: e.date)
            }
            // Tool calls made in the same batch as a permission request must not hide it.
            if tasks[i].status == .needsInput, e.date.timeIntervalSince(tasks[i].statusSince) < 2 {
                return .none
            }
            transition(i, .working, detail: nil, at: e.date)

        case "PostToolUse":
            if !isSubagent { applyProgress(i, e) }
            if tasks[i].status == .needsInput, let waiting = tasks[i].waitingTool, waiting != tool {
                return .none
            }
            transition(i, .working, detail: nil, at: e.date)

        case "PermissionRequest":
            return needsInput(i, detail: Board.describePermission(tool: tool, input: e.toolInput), tool: tool, at: e.date)

        case "Notification":
            let message = e.message ?? ""
            let lower = message.lowercased()
            let asksPermission = e.notificationType == "permission_prompt"
                || (e.notificationType == nil && lower.contains("permission"))
            if asksPermission {
                // Keep the more specific line a PermissionRequest already gave us.
                if tasks[i].status == .needsInput, tasks[i].detail != nil { return .none }
                return needsInput(i, detail: message.isEmpty ? "Waiting for your approval" : message, tool: nil, at: e.date)
            }
            if ["elicitation_dialog", "elicitation_url_dialog", "agent_needs_input"].contains(e.notificationType ?? "") {
                return needsInput(i, detail: message.isEmpty ? "Claude has a question for you" : message, tool: nil, at: e.date)
            }
            // "idle_prompt" and the rest say nothing new about the task.

        case "Stop":
            if tasks[i].pendingBlocked, let ask = tasks[i].pendingAsk {
                return needsInput(i, detail: ask, tool: nil, at: e.date)
            }
            let changed = transition(i, .finished, detail: tasks[i].pendingAsk.map { "Asks: \($0)" }, at: e.date)
            return changed ? .finished(tasks[i].id) : .none

        case "StopFailure":
            transition(i, .paused, detail: "Stopped on an error", at: e.date)

        case "SessionEnd":
            if tasks[i].status == .working || tasks[i].status == .needsInput {
                transition(i, .paused, detail: "Session closed", at: e.date)
            }

        default:
            break
        }
        return .none
    }

    // MARK: - Status

    private mutating func noteContext(_ i: Int, _ e: HookEvent) {
        tasks[i].lastEventAt = e.date
        if let cwd = e.cwd, !cwd.isEmpty { tasks[i].cwd = cwd }
        if let path = e.transcriptPath, !path.isEmpty { tasks[i].transcriptPath = path }
        if !e.origin.isEmpty {
            var origin = tasks[i].origin ?? SessionOrigin()
            origin.merge(e.origin)
            tasks[i].origin = origin
        }
    }

    @discardableResult
    private mutating func transition(_ i: Int, _ status: TaskStatus, detail: String?, at date: Date) -> Bool {
        let changed = tasks[i].status != status
        if changed { tasks[i].statusSince = date }
        tasks[i].status = status
        tasks[i].detail = detail
        if status != .needsInput { tasks[i].waitingTool = nil }
        return changed
    }

    private mutating func needsInput(_ i: Int, detail: String, tool: String?, at date: Date) -> BoardEffect {
        let changed = transition(i, .needsInput, detail: Board.clip(detail, 140), at: date)
        tasks[i].waitingTool = tool
        return changed ? .needsInput(tasks[i].id) : .none
    }

    /// Marks a working task as paused. Used when the transcript shows the user interrupted.
    public mutating func markInterrupted(_ id: UUID, at date: Date = Date()) {
        guard let i = tasks.firstIndex(where: { $0.id == id }), tasks[i].status == .working else { return }
        transition(i, .paused, detail: "You interrupted it", at: date)
    }

    // MARK: - Progress

    /// Follows Claude's own task list so the task can show a progress bar.
    private mutating func applyProgress(_ i: Int, _ e: HookEvent) {
        let tool = e.toolName ?? ""
        let input = e.toolInput ?? [:]

        if tool == "TodoWrite", let todos = input["todos"] as? [[String: Any]] {
            tasks[i].steps = todos.enumerated().map { n, todo in
                let state = Board.stepState(todo["status"] as? String)
                let title = (state == .active ? todo["activeForm"] as? String : nil) ?? todo["content"] as? String ?? "Step \(n + 1)"
                return Step(id: String(n + 1), title: title, state: state)
            }
            return
        }

        if tool.hasSuffix("update_plan") {
            if let items = input["items"] as? [[String: Any]] {
                tasks[i].steps = items.enumerated().map { n, item in
                    Step(id: String(n + 1), title: item["content"] as? String ?? "Step \(n + 1)",
                         state: Board.stepState(item["status"] as? String))
                }
            }
            if input["advance"] as? Bool == true {
                if let a = tasks[i].steps.firstIndex(where: { $0.state == .active }) { tasks[i].steps[a].state = .done }
                if let p = tasks[i].steps.firstIndex(where: { $0.state == .pending }) { tasks[i].steps[p].state = .active }
            }
            // Step numbers are 1-based and come from the model, so anything out of range is ignored.
            let steps = tasks[i].steps.count
            for n in (input["done"] as? [Any] ?? []).compactMap(Board.int) where n >= 1 && n <= steps {
                tasks[i].steps[n - 1].state = .done
            }
            if let n = Board.int(input["start"]), n >= 1, n <= steps {
                tasks[i].steps[n - 1].state = .active
            }
            return
        }

        if tool.hasSuffix("wrap_up") {
            for s in tasks[i].steps.indices { tasks[i].steps[s].state = .done }
            let ask = (input["ask"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            tasks[i].pendingAsk = (ask?.isEmpty == false) ? ask : nil
            tasks[i].pendingBlocked = input["blocked"] as? Bool == true
            return
        }

        if tool == "TaskCreate" {
            let id = Board.taskID(in: e.toolResponse) ?? String(tasks[i].steps.count + 1)
            let title = input["subject"] as? String ?? input["description"] as? String ?? "Step \(id)"
            if !tasks[i].steps.contains(where: { $0.id == id }) {
                tasks[i].steps.append(Step(id: id, title: title, state: .pending))
            }
            return
        }

        if tool == "TaskUpdate", let id = Board.string(input["taskId"]) ?? Board.string(input["id"]) {
            guard let s = tasks[i].steps.firstIndex(where: { $0.id == id }) else { return }
            if let subject = input["subject"] as? String, !subject.isEmpty { tasks[i].steps[s].title = subject }
            switch input["status"] as? String {
            case "deleted": tasks[i].steps.remove(at: s)
            case let status?: tasks[i].steps[s].state = Board.stepState(status)
            case nil: break
            }
        }
    }

    private static func stepState(_ raw: String?) -> Step.State {
        switch raw {
        case "completed", "done": return .done
        case "in_progress", "active": return .active
        default: return .pending
        }
    }

    private static func int(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        // `Int(exactly:)` rather than `Int(_:)`: a huge or fractional number must not crash.
        if let d = value as? Double { return Int(exactly: d) }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func string(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = int(value) { return String(n) }
        return nil
    }

    /// Finds the id of a newly created task in a TaskCreate tool response, whatever its shape.
    private static func taskID(in response: Any?) -> String? {
        if let dict = response as? [String: Any] {
            if let task = dict["task"] as? [String: Any], let id = string(task["id"]) { return id }
            if let id = string(dict["id"]) ?? string(dict["taskId"]) { return id }
            for value in dict.values { if let id = taskID(in: value) { return id } }
            return nil
        }
        if let list = response as? [Any] {
            for value in list { if let id = taskID(in: value) { return id } }
            return nil
        }
        if let text = response as? String, let range = text.range(of: #"#(\d+)"#, options: .regularExpression) {
            return String(text[range].dropFirst())
        }
        return nil
    }

    // MARK: - Wording

    /// Turns a prompt into a short task title: its first real line, tidied up.
    public static func title(from prompt: String) -> String {
        let line = prompt.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("<") } ?? ""
        let tidy = line.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard !tidy.isEmpty else { return "Claude session" }
        let clipped = clip(tidy, 80)
        return clipped.prefix(1).uppercased() + clipped.dropFirst()
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard flat.count > limit else { return flat }
        return flat.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }

    static func describePermission(tool: String, input: [String: Any]?) -> String {
        switch tool {
        case "Bash":
            if let d = input?["description"] as? String, !d.isEmpty { return "Wants to run: \(d)" }
            if let c = input?["command"] as? String, !c.isEmpty { return "Wants to run: \(clip(c, 70))" }
        case "Edit", "Write", "MultiEdit", "NotebookEdit":
            if let p = input?["file_path"] as? String ?? input?["notebook_path"] as? String {
                return "Wants to edit \((p as NSString).lastPathComponent)"
            }
        case "WebFetch":
            if let u = input?["url"] as? String, let host = URL(string: u)?.host { return "Wants to open \(host)" }
        default:
            break
        }
        guard !tool.isEmpty else { return "Waiting for your approval" }
        return "Wants to use \(prettyTool(tool))"
    }

    static func prettyTool(_ tool: String) -> String {
        guard tool.hasPrefix("mcp__") else { return tool }
        let name = tool.components(separatedBy: "__").last ?? tool
        return name.replacingOccurrences(of: "_", with: " ")
    }
}
